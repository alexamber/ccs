import Foundation

public final class CodexProvider {
    public let environment: [String: String]
    private let home: URL
    private let enabled: Bool
    private var connection: CodexConnection?
    private let connector: (() throws -> CodexConnection)?
    private var socketPath: String?
    public var sharedSocketPath: String? { socketPath }
    private var lastSharedProbe = Date.distantPast
    public private(set) var issue: String?
    public private(set) var historyAvailable = true
    public var hasSavedData: Bool { enabled && FileManager.default.fileExists(atPath: home.path) }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, enabled: Bool = true) {
        home = Self.dataDirectory(environment)
        self.environment = environment.merging(["CODEX_HOME": home.path]) { _, value in value }
        self.enabled = enabled; connector = nil
    }
    init(environment: [String: String] = ProcessInfo.processInfo.environment, connector: @escaping () throws -> CodexConnection) {
        home = Self.dataDirectory(environment)
        self.environment = environment.merging(["CODEX_HOME": home.path]) { _, value in value }
        enabled = true; self.connector = connector
    }
    package static func dataDirectory(_ env: [String: String]) -> URL {
        let userHome = env["HOME"] ?? CCSPaths.home
        var path = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? userHome + "/.codex"
        if path == "~" { path = userHome }
        else if path.hasPrefix("~/") { path = userHome + path.dropFirst() }
        return URL(fileURLWithPath: path)
    }
    // A sandbox may allow inspecting the daemon symlink while denying access to its target.
    private func socketMayExist(at path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || errno == EPERM || errno == EACCES
    }
    func client(allowMetadata: Bool = true) throws -> CodexConnection {
        if let connection {
            let defaultSocket = home.appendingPathComponent("app-server-control/app-server-control.sock").path
            if !connection.isShared && (socketMayExist(at: defaultSocket) || Date().timeIntervalSince(lastSharedProbe) >= 30) {
                invalidate()
            } else if allowMetadata || connection.isShared { return connection }
            else { invalidate() }
        }
        lastSharedProbe = Date()
        if let connector { let value = try connector(); connection = value; return value }
        var path = home.appendingPathComponent("app-server-control/app-server-control.sock").path
        if !socketMayExist(at: path),
           let result = try? ProcessRunner(environment: environment).run("/usr/bin/env", ["codex", "app-server", "daemon", "version"], timeout: 3), result.code == 0,
           let version = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any],
           version["status"] as? String == "running", let actual = version["socketPath"] as? String, actual.hasPrefix("/") { path = actual }
        var denied: CodexSocketAccessDenied?
        if socketMayExist(at: path) {
            do {
                let shared = try CodexRPCConnection.shared(socketPath: path)
                socketPath = path; connection = shared; return shared
            } catch let error as CodexSocketAccessDenied { denied = error }
            catch { /* An offline daemon may still have readable history. */ }
        }
        socketPath = nil
        guard allowMetadata else {
            if let denied { throw denied }
            throw CCSError.message("Codex live status unavailable.")
        }
        do {
            let metadata = try CodexRPCConnection.localProcess(environment: environment)
            connection = metadata; return metadata
        } catch {
            if let denied { throw denied }
            throw error
        }
    }
    private func invalidate() { connection?.close(); connection = nil; socketPath = nil }
    deinit { invalidate() }

    public func collect(days: Int = 0) -> [Session] {
        guard enabled, hasSavedData || connector != nil else { historyAvailable = true; issue = nil; return [] }
        do {
            let client = try client()
            let records = try list(client, archived: false, allSources: false)
            let cutoff = days == 0 ? 0 : Date().timeIntervalSince1970 - Double(days) * 86400
            let parsed = try records.map { try Self.session($0, authoritative: client.isShared) }
            let sessions = Dictionary(parsed.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.mtime >= b.mtime ? a : b }).values
            historyAvailable = true
            issue = client.isShared ? nil : "Codex live status unavailable; resume directly in Codex."
            return sessions.filter { $0.isLive || $0.mtime >= cutoff }.sorted { $0.mtime == $1.mtime ? $0.key < $1.key : $0.mtime > $1.mtime }
        } catch {
            invalidate(); historyAvailable = false; issue = "Codex history unavailable. Check that Codex is installed, then refresh."
            return []
        }
    }
    /// Cleanup includes archived chats and subagents, even though the picker hides them.
    public func savedWorkingDirectories(excluding id: String? = nil) throws -> Set<String> {
        guard enabled, hasSavedData || connector != nil else { return [] }
        do {
            let client = try client()
            var paths = Set<String>()
            for archived in [false, true] {
                for record in try list(client, archived: archived, allSources: true) {
                    let session = try Self.session(record, authoritative: client.isShared)
                    if session.id != id { paths.insert(session.cwd) }
                }
            }
            return paths
        } catch { invalidate(); throw error }
    }
    static func isAgent(_ record: [String: Any], environment: [String: String]) -> Bool {
        if (record["source"] as? [String: Any])?["subAgent"] != nil || record["threadSource"] as? String == "subagent" {
            return true
        }
        guard record["source"] as? String == "exec", let id = record["id"] as? String else { return false }
        return CodexAgents(environment: environment).parent(of: id) != nil
    }

    private func readSession(_ id: String, from client: CodexConnection) throws -> Session? {
        let reply = try client.request("thread/read", ["threadId": id, "includeTurns": false])
        guard let thread = reply["thread"] as? [String: Any], thread["id"] as? String == id else {
            throw CCSError.message("Codex returned a different conversation; nothing was opened.")
        }
        guard !Self.isAgent(thread, environment: environment) else { return nil }
        return try Self.session(thread, authoritative: client.isShared)
    }

    package func current(_ id: String, allowMetadata: Bool = true) throws -> Session {
        do {
            let client = try client(allowMetadata: allowMetadata)
            guard allowMetadata || client.isShared else { throw CCSError.message("Codex live status unavailable.") }
            guard let session = try readSession(id, from: client) else {
                throw CCSError.message("View this read-only agent from its parent session.")
            }
            return session
        } catch { invalidate(); throw error }
    }
    func readyToMove(_ id: String) throws -> Bool {
        guard try current(id).status == "idle" else { return false }
        let connection = try client(allowMetadata: false)
        let result = try connection.request("thread/backgroundTerminals/list", ["threadId": id, "limit": 1])
        guard let terminals = result["data"] as? [[String: Any]] else { throw CCSError.message("Cannot verify Codex background terminals.") }
        guard terminals.isEmpty else { return false }
        // Check support before making the old filesystem path disappear.
        _ = try connection.request("thread/settings/update", ["threadId": id])
        return true
    }

    func updateTopicDirectory(_ id: String, path: String) throws {
        let connection = try client(allowMetadata: false)
        guard connection.isShared else { throw CCSError.message("Cannot update a live Codex session through a history reader.") }
        _ = try connection.request("thread/settings/update", ["threadId": id, "cwd": path])
    }

    func prepareTopicResume(_ session: Session, in topic: SessionTopic) throws {
        let connection = try client(allowMetadata: false)
        guard connection.isShared else { throw CCSError.message("Cannot prepare the saved topic conversation.") }
        let result = try connection.request("thread/resume", ["threadId": session.id, "cwd": session.cwd])
        guard let thread = result["thread"] as? [String: Any], thread["id"] as? String == session.id,
              result["cwd"] as? String == session.cwd else { throw CCSError.message("Codex did not resume in the filed directory.") }
        try supplyTopic(topic, to: session.id)
    }

    func supplyTopic(_ topic: SessionTopic, to id: String) throws {
        let connection = try client(allowMetadata: false)
        guard connection.isShared else { throw CCSError.message("Cannot reach the live Codex session.") }
        try Self.injectContext("CCS topic context supplied on filing or resume.\n" + (try topic.context()), into: id, using: connection)
    }

    private static func injectContext(_ text: String, into id: String, using connection: CodexConnection) throws {
        let item: [String: Any] = ["type": "message", "role": "user", "content": [
            ["type": "input_text", "text": text]
        ]]
        _ = try connection.request("thread/inject_items", ["threadId": id, "items": [item]])
    }

    // A fresh dated folder belongs to a single launch. Let the interactive
    // client start its own thread so it can render and accept input during
    // provider initialization. Observe on a separate connection opened first.
    package func datedClient(directory: String, context: String, transcript: CodexTranscript) -> DatedClient? {
        guard let shared = try? client(allowMetadata: false), shared.isShared, let socket = socketPath,
              let observer = try? CodexRPCConnection.shared(socketPath: socket) else { return nil }
        let command = embeddedLaunchCommand(transcript) + " --remote " + shellQuote("unix://" + socket)
            + " --cd " + shellQuote(directory)
        return DatedClient(command: command, directory: directory, context: context, observer: observer)
    }

    package final class DatedClient {
        package let command: String
        private let directory: String
        private let context: String
        private let observer: CodexRPCConnection

        fileprivate init(command: String, directory: String, context: String, observer: CodexRPCConnection) {
            self.command = command
            self.directory = physicalPath(directory)
            self.context = context
            self.observer = observer
        }

        package func waitForSession(untilCancelled request: Operation) throws -> Session? {
            defer { observer.close() }
            // The remote TUI reports its source as vscode on some versions.
            // Match only the newly allocated directory, never the latest thread.
            while !request.isCancelled {
                guard let event = try observer.nextNotification(),
                      event["method"] as? String == "thread/started",
                      let params = event["params"] as? [String: Any],
                      let record = params["thread"] as? [String: Any],
                      let source = record["source"] as? String, ["cli", "vscode"].contains(source),
                      let session = try? CodexProvider.session(record, authoritative: true),
                      UUID(uuidString: session.id) != nil, physicalPath(session.cwd) == directory,
                      !request.isCancelled else { continue }
                // Codex assigns the path before creating the transcript. Save
                // the normal directory context only for an unused terminal.
                if session.status == "idle", session.prompts.isEmpty,
                   let path = session.transcriptURL?.path, !FileManager.default.fileExists(atPath: path) {
                    try? CodexProvider.injectContext(context, into: session.id, using: observer)
                }
                return session
            }
            return nil
        }
    }

    func reportReferences(for session: Session, cancelled: () -> Bool) throws -> ReportReferences {
        var refs = ReportReferences(), seen = Set<String>(), cursor: String?
        let client = try client()
        repeat {
            if cancelled() { throw CancellationError() }
            var params: [String: Any] = ["threadId": session.id, "limit": 1, "itemsView": "full", "sortDirection": "asc"]
            if let cursor { params["cursor"] = cursor }
            let page: [String: Any]
            do { page = try client.request("thread/turns/list", params) }
            catch { invalidate(); throw error }
            guard let turns = page["data"] as? [[String: Any]] else { throw CCSError.message("Invalid turn history.") }
            for turn in turns {
                guard let items = turn["items"] as? [[String: Any]] else { throw CCSError.message("Missing turn items.") }
                for item in items { refs.codex(item, cwd: session.cwd) }
            }
            cursor = page["nextCursor"] as? String
            if let cursor, !seen.insert(cursor).inserted { throw CCSError.message("Repeated turn cursor.") }
        } while cursor != nil
        return refs
    }
    /// Only loaded threads. The latest turn's status catches short tasks between
    /// samples; itemsView:notLoaded excludes messages and tool payloads.
    func loadedSessions(includeTurns: Bool = true) throws -> [Session] {
        guard enabled, hasSavedData || connector != nil else { return [] }
        do { return try readLoadedSessions(includeTurns: includeTurns) }
        catch { invalidate(); throw error }
    }
    private func readLoadedSessions(includeTurns: Bool) throws -> [Session] {
        let client = try client(allowMetadata: false)
        guard client.isShared else { throw CCSError.message("Codex live status unavailable.") }
        var ids = Set<String>(), cursor: String?, cursors = Set<String>()
        let deadline = Date().addingTimeInterval(15)
        repeat {
            guard Date() < deadline, ids.count < 1000 else { throw CCSError.message("Codex live status timed out.") }
            var params: [String: Any] = ["limit": 100]
            if let cursor { params["cursor"] = cursor }
            let result = try client.request("thread/loaded/list", params)
            guard let page = result["data"] as? [String] else { throw CCSError.message("Codex returned invalid live status.") }
            ids.formUnion(page)
            cursor = result["nextCursor"] as? String
            if let cursor, !cursors.insert(cursor).inserted { throw CCSError.message("Codex returned a repeated live cursor.") }
        } while cursor != nil
        var turnReadFailed = false
        let sessions = try ids.sorted().compactMap { id -> Session? in
            guard Date() < deadline else { throw CCSError.message("Codex live status timed out.") }
            guard var session = try readSession(id, from: client) else { return nil }
            guard includeTurns else { return session }
            do {
                let result = try client.request("thread/turns/list", ["threadId": id, "limit": 1,
                    "sortDirection": "desc", "itemsView": "notLoaded"])
                guard let turns = result["data"] as? [[String: Any]] else { throw CCSError.message("Invalid turn status.") }
                if let turn = turns.first, let turnID = turn["id"] as? String, !turnID.isEmpty,
                   let status = turn["status"] as? String {
                    session.activityTurn = SessionActivityTurn(id: turnID, status: status)
                }
            } catch is CodexRequestError {
                // A server can reject the optional latest-turn request on a healthy connection.
            } catch {
                turnReadFailed = true
            }
            return session
        }
        if turnReadFailed {
            // Reconnect on the next request, but retain the verified socket path
            // for matching the remote Terminal clients in this completed poll.
            connection?.close(); connection = nil
        }
        return sessions
    }
    /// Prepare a named conversation on the shared server before opening its TUI.
    /// Injecting local context does not submit a model turn.
    package func newEmbeddedSession(directory: String, context: String, transcript: CodexTranscript = .folded) throws -> (key: String?, command: String) {
        guard let shared = try? client(allowMetadata: false), shared.isShared, let socket = socketPath else {
            return (nil, embeddedLaunchCommand(transcript))
        }
        let id = try prepareThread(directory: directory, context: context, using: shared)
        return ("codex:" + id, embeddedAttachCommand(id: id, socket: socket, transcript: transcript))
    }

    /// The Ask link needs a real ID even without a shared server. Prepare
    /// context only. The interactive CLI owns the first turn and all approvals.
    package func prepareAsk(directory: String, context: String, transcript: CodexTranscript) throws -> (key: String, command: String) {
        let session = try newEmbeddedSession(directory: directory, context: context, transcript: transcript)
        if let key = session.key { return (key, session.command) }
        let local = try CodexRPCConnection.localProcess(environment: environment, preparingSession: true)
        defer { local.close() }
        let id = try prepareThread(directory: directory, context: context, using: local)
        let result = try local.request("thread/read", ["threadId": id])
        guard let thread = result["thread"] as? [String: Any], thread["id"] as? String == id,
              let path = thread["path"] as? String, FileManager.default.fileExists(atPath: path) else {
            throw CCSError.message("Couldn’t save the Codex session. The request hasn’t been sent.")
        }
        return ("codex:" + id, session.command + " resume " + shellQuote(id))
    }

    private func prepareThread(directory: String, context: String, using shared: CodexConnection) throws -> String {
        let created = try shared.request("thread/start", ["cwd": directory])
        guard let thread = created["thread"] as? [String: Any], let id = thread["id"] as? String, !id.isEmpty else {
            throw CCSError.message("Codex did not return a conversation ID.")
        }
        do {
            try Self.injectContext(context, into: id, using: shared)
        } catch {
            // Only discard the untouched thread created by this request.
            _ = try? shared.request("thread/archive", ["threadId": id])
            throw error
        }
        return id
    }

    public var launchCommand: String { "env CODEX_HOME=" + shellQuote(home.path) + " codex" }
    public var cleanupEnvironment: String { "env CODEX_HOME=" + shellQuote(home.path) }
    private func embeddedLaunchCommand(_ transcript: CodexTranscript) -> String {
        // Codex needs a redrawable screen to group running commands. Inline
        // sessions instead keep their history in SwiftTerm's scrollback.
        let mode = transcript == .folded
            ? "-c tui.alternate_screen=always -c tui.collapse_turn_details=true"
            : "--no-alt-screen"
        // SwiftTerm brackets real pastes. Don't delay ordinary keystrokes.
        return launchCommand + " " + mode + " -c disable_paste_burst=true"
    }

    func embeddedAttachCommand(id: String, socket: String, transcript: CodexTranscript) -> String {
        embeddedLaunchCommand(transcript) + " --remote " + shellQuote("unix://" + socket) + " resume " + shellQuote(id)
    }

    func resumeCommand(_ session: Session, transcript: CodexTranscript? = nil) -> String {
        let launch = transcript.map(embeddedLaunchCommand) ?? launchCommand
        let remote = socketPath.map { " --remote " + shellQuote("unix://" + $0) } ?? ""
        let access = session.topic.map { " --add-dir " + shellQuote($0.folder) } ?? ""
        return "\(launch)\(remote)\(access) --cd \(shellQuote(session.cwd)) resume \(shellQuote(session.id))"
    }
    private func list(_ client: CodexConnection, archived: Bool, allSources: Bool) throws -> [[String: Any]] {
        // Only include headless exec records from the dedicated Uni directory.
        // Ordinary scripts and automation runs stay out of the session picker.
        let uni = UniSessionVisibility(environment: environment)
        var sources = allSources ? ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown"] : ["cli", "vscode", "appServer", "unknown"]
        if !allSources && FileManager.default.fileExists(atPath: uni.rootPath) { sources.append("exec") }
        var records = [[String: Any]](), cursor: String?, seen = Set<String>()
        let deadline = Date().addingTimeInterval(30)
        repeat {
            guard Date() < deadline, records.count < 100_000 else { throw CCSError.message("Codex history listing did not complete; folders were kept.") }
            var params: [String: Any] = ["limit": 100, "sortKey": "updated_at", "archived": archived, "sourceKinds": sources, "modelProviders": [String]()]
            if let cursor { params["cursor"] = cursor }
            let result = try client.request("thread/list", params)
            guard let page = result["data"] as? [[String: Any]] else { throw CCSError.message("Codex returned an invalid history list.") }
            if allSources { records += page }
            else {
                records += page.filter { record in
                    guard !Self.isAgent(record, environment: environment) else { return false }
                    guard record["source"] as? String == "exec" else { return true }
                    guard record["ephemeral"] as? Bool != true, let path = record["cwd"] as? String else { return false }
                    return uni.ownsDirectory(path)
                }
            }
            if let next = result["nextCursor"], !(next is NSNull) {
                guard let next = next as? String, !next.isEmpty, seen.insert(next).inserted else { throw CCSError.message("Codex returned an invalid history cursor.") }
                cursor = next
            } else { cursor = nil }
        } while cursor != nil
        return records
    }
    static func session(_ record: [String: Any], authoritative: Bool) throws -> Session {
        guard let id = record["id"] as? String, !id.isEmpty,
              let cwd = record["cwd"] as? String, cwd.hasPrefix("/"),
              let stamp = record["updatedAt"] as? NSNumber, CFGetTypeID(stamp) != CFBooleanGetTypeID(), stamp.doubleValue.isFinite,
              stamp.doubleValue >= 0, stamp.doubleValue < Double(Int.max),
              let runtime = record["status"] as? [String: Any], let type = runtime["type"] as? String,
              ["notLoaded", "idle", "active", "systemError"].contains(type),
              let preview = record["preview"] as? String else { throw CCSError.message("Codex returned incomplete conversation metadata.") }
        let opening = String(cleanText(preview).prefix(4000))
        let title = cleanText(record["name"]).nonempty ?? String(opening.prefix(300))
        var session = Session(id: id, cwd: cwd, mtime: stamp.doubleValue, title: title, prompts: opening, provider: .codex)
        if let path = record["path"] as? String, path.hasPrefix("/"), path.hasSuffix("-" + id + ".jsonl") {
            session.transcriptURL = URL(fileURLWithPath: path)
        }
        if authoritative {
            switch type {
            case "idle": session.status = "idle"
            case "active":
                let flags = runtime["activeFlags"] as? [String] ?? []
                session.status = flags.contains("waitingOnApproval") ? "waiting" : flags.contains("waitingOnUserInput") ? "waiting_input" : "active"
            case "systemError": session.status = "error"
            default: session.status = "saved"
            }
        } else { session.status = "unknown" }
        return session
    }
    struct TerminalProcess {
        let pid: Int32
        let directory: String?
        let launchSessionID: String?
        let remote: String?

        func canMatchSession(localSocketPath: String?) -> Bool {
            // `codex resume` keeps the same argv after choosing a conversation.
            // Its current title and folder, not the absence of a launch ID,
            // determine whether a live conversation can be identified.
            guard let remote else { return true }
            guard let localSocketPath else { return false }
            return remote == "unix://" || remote == "unix://" + localSocketPath
        }
    }

    static func terminalProcess(tty: String, processList: String,
                                arguments: @escaping (Int32) -> [String]? = ProcessArguments.read) -> TerminalProcess? {
        TerminalProcesses(processList, devices: [tty], arguments: arguments).codexProcess(on: tty)
    }

    /// Launch IDs are corroborating evidence only. A client can change
    /// conversations without changing its arguments.
    static func terminalProcess(pid: Int32, words: [String]) -> TerminalProcess? {
        guard let first = words.first, URL(fileURLWithPath: first).lastPathComponent == "codex" else { return nil }
        let valued = Set(["-C", "--cd", "-c", "--config", "--remote", "--remote-auth-token-env", "-m", "--model", "-p", "--profile", "-s", "--sandbox", "-a", "--ask-for-approval", "--add-dir"])
        let flags = Set(["--no-alt-screen", "--full-auto", "--search", "--dangerously-bypass-approvals-and-sandbox"])
        var index = 1, resume = false, remote: String?, directory: String?, launchID: String?
        while index < words.count {
            let word = words[index], parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if flags.contains(word) { index += 1; continue }
            if word == "resume", !resume { resume = true; index += 1; continue }
            if !word.hasPrefix("-"), resume, launchID == nil {
                launchID = word; index += 1; continue
            }
            if resume, ["--last", "--all"].contains(word) { index += 1; continue }
            guard let option = parts.first, valued.contains(option) else { return nil }
            let value: String
            if parts.count == 2 { value = parts[1] }
            else {
                index += 1
                guard index < words.count else { return nil }
                value = words[index]
            }
            guard !value.isEmpty else { return nil }
            if option == "--remote" { remote = value }
            if option == "--cd" || option == "-C" { directory = value }
            index += 1
        }
        return TerminalProcess(pid: pid, directory: directory, launchSessionID: launchID, remote: remote)
    }

    static func normalizedTerminalTitle(_ nativeTitle: String) -> String {
        var title = cleanText(nativeTitle)
        let activity = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏●")
        while true {
            let previous = title
            if let first = title.first, activity.contains(first), title.dropFirst().first == " " {
                title = String(title.dropFirst(2))
            }
            for prefix in ["[ ! ] Action Required", "[ . ] Action Required"] {
                if title == prefix { return "" }
                // Codex joins the action marker, thread name, and project with
                // " | ". Keep legacy space-only titles working as well.
                if title.hasPrefix(prefix + " | ") { title = String(title.dropFirst(prefix.count + 3)); break }
                if title.hasPrefix(prefix + " ") { title = String(title.dropFirst(prefix.count + 1)); break }
            }
            if title == previous { break }
        }
        return title
    }

    static func terminalTitle(_ nativeTitle: String, matches sessionTitle: String) -> Bool {
        let name = cleanText(sessionTitle)
        guard !name.isEmpty else { return false }
        let title = normalizedTerminalTitle(nativeTitle)
        // Codex's default title uses the thread name (at most 48 graphemes)
        // followed by " | " and the project. Require a whole title component.
        let compact = name.count > 48 ? String(name.prefix(45)) + "..." : name
        return [name, compact].contains { title == $0 || title.hasPrefix($0 + " | ") }
    }
}
