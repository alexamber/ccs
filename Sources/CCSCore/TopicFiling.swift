import Darwin
import Foundation

public enum TopicFilingResult {
    case joined, waiting(String)
}

extension SessionService {
    public func filingSession(key: String) throws -> Session {
        let parts = key.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let provider = Provider(rawValue: String(parts[0])) else {
            throw CCSError.message("Use a provider-qualified session ID.")
        }
        if provider == .codex {
            let session = try codex.current(String(parts[1]))
            return try topicLibrary.load().applying(to: session)
        }
        guard let session = try collect(days: 0, provider: .claude).first(where: { $0.key == key }) else {
            throw CCSError.message("Could not find session " + key)
        }
        return session
    }

    public func startTopic(_ topic: SessionTopic, provider: Provider) throws {
        guard provider.isInstalled(environment: codex.environment) else {
            throw CCSError.message("The \(provider.command) command is unavailable.")
        }
        let topic = try topicLibrary.create(topic.folder)
        let command = provider == .codex ? codex.launchCommand : Self.claudeTopicLaunch(cli: AppInstallation.cli.path)
        try openTerminal("cd \(shellQuote(topic.folder)) && \(command)", title: topic.name)
    }

    package static func claudeTopicSettings(cli: String) -> [String: Any] {
        let hook = ["type": "command", "command": shellQuote(cli) + " topic prompt-hook"]
        return ["hooks": ["UserPromptSubmit": [["hooks": [hook]]]]]
    }

    package static func claudeTopicLaunch(cli: String) -> String {
        let settings = claudeTopicSettings(cli: cli)
        guard let data = try? JSONSerialization.data(withJSONObject: settings) else { return "claude" }
        return "claude --settings " + shellQuote(String(decoding: data, as: UTF8.self))
    }

    public func joinTopic(_ topic: SessionTopic, session: Session) throws -> TopicFilingResult {
        let topic = try topicLibrary.create(topic.folder)
        try topicLibrary.locked { state in
            try topic.checkFolder()
            if let previous = state.activeMembership(session.key) {
                guard state.topic(of: previous) == topic else { throw CCSError.message("This conversation already belongs to \(previous.name). Undo that filing first.") }
                return
            }
            if let implicit = state.topic(for: session), implicit != topic {
                throw CCSError.message("This conversation was started in \(implicit.name). Its workspace is shared.")
            }
            let source = physicalPath(session.cwd)
            var move: TopicMove?
            let folder = URL(fileURLWithPath: source)
            let quickRoot = Settings.load().newRoot(environment: codex.environment)
            if folder.deletingLastPathComponent().path == physicalPath(quickRoot.path),
               folder.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}-\d+$"#, options: .regularExpression) != nil,
               TopicLibrary.dedicatedCandidate(source), let identity = WorkspaceIdentity(source),
               !insideRepository(folder) {
                let destination = URL(fileURLWithPath: topic.folder).appendingPathComponent(URL(fileURLWithPath: source).lastPathComponent).path
                guard !FileManager.default.fileExists(atPath: destination) else { throw CCSError.message("A folder already exists at \(destination).") }
                move = TopicMove(source: source, destination: destination, identity: identity)
            }
            if let former = state.members[session.key]?.move, WorkspaceIdentity(former.destination) == former.identity {
                if state.restored == nil { state.restored = [:] }
                state.restored?[session.key] = former
            }
            state.members[session.key] = TopicMembership(name: topic.name, folder: topic.folder, move: move, contextDelivered: session.provider == .codex ? false : nil)
            try topicLibrary.save(state)
        }
        return try completeTopicFiling(key: session.key)
    }

    private func insideRepository(_ folder: URL) -> Bool {
        var current = folder
        while current.path.count > 1 {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) { return true }
            current = current.deletingLastPathComponent()
        }
        return false
    }

    private func hasOtherSessions(in path: String, excluding s: Session) throws -> Bool {
        func inside(_ cwd: String) -> Bool {
            let actual = physicalPath(cwd)
            return actual == path || actual.hasPrefix(path + "/")
        }
        let history = try index.load(requireComplete: true)
        if history.values.contains(where: { $0.key != s.key && inside($0.cwd) }) { return true }
        if Provider.claude.isInstalled(environment: codex.environment) {
            guard let running = liveSessions() else { throw CCSError.message("Could not verify which Claude sessions use this folder.") }
            if running.values.contains(where: { "claude:" + $0.sessionId != s.key && inside($0.cwd ?? "") }) { return true }
        }
        let saved = try codex.savedWorkingDirectories(excluding: s.provider == .codex ? s.id : nil)
        if saved.contains(where: inside) { return true }
        if codex.sharedSocketPath != nil {
            return try codex.loadedSessions(includeTurns: false).contains { $0.key != s.key && inside($0.cwd) }
        }
        return false
    }

    public func completeTopicFiling(key: String) throws -> TopicFilingResult {
        do { return try advanceTopicFiling(key: key) }
        catch {
            try? topicLibrary.locked { state in
                guard state.members[key] != nil else { return }
                state.members[key]?.failure = error.localizedDescription
                try topicLibrary.save(state)
            }
            throw error
        }
    }

    private func advanceTopicFiling(key: String) throws -> TopicFilingResult {
        try topicLibrary.locked { state in
            guard var membership = state.members[key], let topic = state.topic(of: membership) else { return .joined }
            func waiting(_ reason: String) throws -> TopicFilingResult {
                if membership.failure != reason {
                    membership.failure = reason
                    state.members[key] = membership
                    try topicLibrary.save(state)
                }
                return .waiting(reason)
            }
            try topic.checkFolder()
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let provider = Provider(rawValue: String(parts[0])) else { throw CCSError.message("Invalid session identity.") }
            let id = String(parts[1])
            guard var move = membership.move, !move.finished else {
                if provider == .codex, membership.contextDelivered != true {
                    let current = try codex.current(id)
                    if current.isLive {
                        guard current.status == "idle" else { return try waiting("Waiting to supply topic context.") }
                        try codex.supplyTopic(topic, to: id)
                    }
                    membership.contextDelivered = current.isLive ? true : nil; membership.failure = nil; state.members[key] = membership; try topicLibrary.save(state)
                }
                return .joined
            }
            var claude: LiveSession?
            var liveCodex = false
            if provider == .claude {
                guard let running = liveSessions(includingBackgroundWork: true) else { throw CCSError.message("Claude live status is unavailable. The filing can be retried.") }
                claude = running[id]
                if let claude, SessionActivity(status: claude.status ?? "") != .ready {
                    return try waiting("Waiting for the current Claude turn.")
                }
            } else {
                let current = try codex.current(id)
                guard current.isLive || current.isSaved else { throw CCSError.message("Codex live status is unavailable. Retry with its shared server running.") }
                liveCodex = current.isLive
                if liveCodex, current.status != "idle" { return try waiting("Waiting for the current Codex turn.") }
            }
            let alreadyMoved = WorkspaceIdentity(move.destination) == move.identity
            if !alreadyMoved {
                guard WorkspaceIdentity(move.source) == move.identity else { throw CCSError.message("The quick workspace changed before filing.") }
                // A second chat can start here while a busy first chat waits.
                let current = Session(id: id, cwd: move.source, provider: provider)
                if try hasOtherSessions(in: move.source, excluding: current) {
                    if membership.undoing == true {
                        var original = TopicMove(source: move.destination, destination: move.source, identity: move.identity)
                        original.finished = true
                        membership.move = original
                        membership.undoing = false
                        state.members[key] = membership
                        try topicLibrary.save(state)
                        throw CCSError.message("Another session now uses the filed folder. Its files were kept in place.")
                    }
                    membership.move = nil
                    membership.failure = nil
                    membership.contextDelivered = nil
                    if liveCodex { try codex.supplyTopic(topic, to: id); membership.contextDelivered = true }
                    state.members[key] = membership; try topicLibrary.save(state)
                    return .joined
                }
            }
            let persistedClaude = alreadyMoved && claude != nil ? try index.load()[id] : nil
            let syncedClaude = alreadyMoved && move.commandSent != nil
                && (claude.map { physicalPath($0.cwd ?? "") == move.destination } == true
                    || persistedClaude?.cwd == move.destination)
            let needsRestart = provider == .claude && !Self.supportsDirectCD(move.destination)
            var tty: String?
            if let claude, !syncedClaude {
                guard claude.kind == "interactive", let pid = claude.pid,
                      let device = try foregroundClaudeTTY(pid) else {
                    return try waiting("Waiting for the interactive Claude terminal.")
                }
                if let sent = move.commandSent {
                    let submitted = needsRestart ? "/exit" : "/cd " + move.destination
                    if try claudeComposer(tty: device, pid: pid, command: submitted, confirm: true)
                        || Date().timeIntervalSince(sent) < 10 {
                        return try waiting("Waiting for Claude to switch directories.")
                    }
                }
                guard try claudeComposer(tty: device, pid: pid, command: nil) else {
                    return try waiting("Waiting for an empty Claude prompt in Terminal.")
                }
                if needsRestart, try index.load()[id] == nil { return try waiting("Waiting for Claude to save its history.") }
                tty = device
            }
            if !alreadyMoved {
                if liveCodex, try !codex.readyToMove(id) { return try waiting("Waiting for Codex work to finish.") }
                try moveWorkspace(move.source, to: move.destination)
            }
            if let tty, let pid = claude?.pid {
                // Refuse to submit if the tab, foreground process, or composer changed.
                guard try claudeComposer(tty: tty, pid: pid, command: needsRestart ? "/exit" : "/cd " + move.destination) else {
                    return try waiting("Waiting for Claude to accept the moved directory.")
                }
                move.commandSent = Date()
                membership.move = move; state.members[key] = membership; try topicLibrary.save(state)
                return try waiting("Waiting for Claude to confirm its new directory.")
            }
            if needsRestart, claude == nil, move.commandSent != nil {
                let cli = Self.claudeTopicLaunch(cli: AppInstallation.cli.path)
                let access = membership.undoing == true ? "" : " --add-dir " + shellQuote(topic.folder)
                try openTerminal("cd " + shellQuote(move.destination) + " && " + cli + access + " --resume " + shellQuote(id), title: topic.name)
            }
            if liveCodex {
                try codex.updateTopicDirectory(id, path: move.destination)
                if membership.undoing != true { try codex.supplyTopic(topic, to: id) }
            }
            move.finished = true
            membership.move = move; membership.contextDelivered = liveCodex ? true : nil
            membership.failure = nil
            if membership.undoing == true {
                state.members.removeValue(forKey: key)
                if state.restored == nil { state.restored = [:] }
                state.restored?[key] = move
            } else { state.members[key] = membership }
            try topicLibrary.save(state)
            return .joined
        }
    }

    private func moveWorkspace(_ source: String, to destination: String) throws {
        // Atomic and exclusive: no overwrites and no partial copy across volumes.
        guard renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 else {
            throw CCSError.message("Could not move \(source) to \(destination): \(String(cString: strerror(errno))).")
        }
    }

    private static func supportsDirectCD(_ path: String) -> Bool {
        path.range(of: #"^/[\p{L}\p{M}\p{N} _./-]+$"#, options: .regularExpression) != nil
    }

    private func foregroundClaudeTTY(_ pid: Int) throws -> String? {
        let process = try runner("/bin/ps", ["-p", String(pid), "-o", "tty=,pgid=,tpgid="], nil, 2)
        let fields = process.out.split(whereSeparator: \.isWhitespace)
        guard process.code == 0, fields.count == 3, fields[0].hasPrefix("ttys"), fields[1] == fields[2] else { return nil }
        return "/dev/" + fields[0]
    }

    private func claudeComposer(tty: String, pid: Int, command: String?, confirm: Bool = false) throws -> Bool {
        guard try foregroundClaudeTTY(pid) == tty else { return false }
        let script = #"""
        function run(args) {
          const terminal = Application("com.apple.Terminal");
          if (!terminal.running()) return "wait";
          const devices = terminal.windows.tabs.tty();
          for (let w = 0; w < devices.length; w++) {
            const index = devices[w].indexOf(args[0]);
            if (index < 0) continue;
            const t = terminal.windows[w].tabs[index];
            if (t.tty() !== args[0]) return "wait";
            const lines = t.contents().split(/[\r\n]+/).map(x => x.trim()).filter(Boolean);
            const end = lines.findLastIndex(x => /^[─━]{5,}$/.test(x));
            if (end < 2 || lines.length - end > 4) return "wait";
            const top = lines.slice(0, end).findLastIndex(x => /^[─━]{5,}$/.test(x));
            if (top < 0) return "wait";
            const input = lines.slice(top + 1, end);
            if (args[2] === "confirm") {
                if (input.length !== 1 || !input[0].startsWith("❯") || input[0].replace(/^❯\s*/, "") !== args[1]) return "wait";
                terminal.doScript("", {in:t});
                return "ok";
            }
            if (input.length !== 1 || input[0] !== "❯") return "wait";
            if (args[1]) terminal.doScript(args[1], {in:t});
            return "ok";
          }
          return "wait";
        }
        """#
        let result = try runner("/usr/bin/osascript", ["-l", "JavaScript", "-", tty, command ?? "", confirm ? "confirm" : "send"], script, 4)
        return result.code == 0 && result.out.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    public func undoTopic(key: String, displayed session: Session? = nil) throws {
        // Explicit filings can be undone even when the provider is offline.
        let current: Session?
        if let session { current = session }
        else if try topicLibrary.load().activeMembership(key) == nil { current = try filingSession(key: key) }
        else { current = nil }
        try topicLibrary.locked { state in
            if let session {
                guard session.key == key, let expected = session.topic, state.topic(for: session) == expected else {
                    throw CCSError.message("This session’s topic has changed. Select it again to see its current topic.")
                }
            }
            guard let member = state.activeMembership(key) else {
                guard let current, let topic = state.topic(for: current) else { throw CCSError.message("This session has no topic.") }
                if state.excludedRoot == nil { state.excludedRoot = [:] }
                state.excludedRoot?[key] = topic.folder
                try topicLibrary.save(state)
                return
            }
            if member.undoing == true { return }
            if let move = member.move, WorkspaceIdentity(move.destination) == move.identity {
                // Reverse through the same provider-aware filing path.
                let reverse = TopicMove(source: move.destination, destination: move.source, identity: move.identity)
                var membership = member
                membership.move = reverse; membership.undoing = true
                state.members[key] = membership; try topicLibrary.save(state)
            } else {
                if let move = member.move, WorkspaceIdentity(move.source) != move.identity || move.finished {
                    throw CCSError.message("The filed folder changed. Restore it before undoing the move.")
                }
                if member.move == nil, let folder = state.topic(of: member)?.folder {
                    if state.excludedRoot == nil { state.excludedRoot = [:] }
                    state.excludedRoot?[key] = folder
                }
                state.members.removeValue(forKey: key); try topicLibrary.save(state)
            }
        }
    }
}

extension SessionService {
    public func scheduleTopicFiling(_ key: String, executable: URL = AppInstallation.cli) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["topic", "finish", key]
        process.environment = codex.environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    public func finishTopicInBackground(_ key: String) throws {
        guard key.utf8.count < 190, key.range(of: #"^(claude|codex):[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw CCSError.message("Invalid session identity.")
        }
        let lock = open(topicLibrary.directory.appendingPathComponent("filing-" + key + ".lock").path,
                        O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw CCSError.message("Cannot open the filing lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
        let started = Date()
        while case .waiting = try completeTopicFiling(key: key) {
            Thread.sleep(forTimeInterval: Date().timeIntervalSince(started) < 2 ? 0.2 : 1)
        }
    }
}
