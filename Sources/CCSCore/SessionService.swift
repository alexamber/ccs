import Foundation

public final class SessionService {
    public let index: SessionIndex
    public let runner: CommandRunner
    public let terminals: TerminalRegistry
    public let codex: CodexProvider
    public let topicLibrary: TopicLibrary
    private let claudeSessionsDirectory: URL
    private let arguments: (Int32) -> [String]?
    private var terminalSnapshot: (sessions: [Session], providers: [Provider], date: Date)?
    public var cachedTerminalMetadata: (sessions: [Session], updatedAt: Date)? {
        terminalSnapshot.map { ($0.sessions, $0.date) }
    }
    func processArguments(_ pid: Int32) -> [String]? { arguments(pid) }
    public private(set) var issues = [Provider: String]()
    public private(set) var historyFailures = Set<Provider>()
    public init(index: SessionIndex = SessionIndex(), runner: @escaping CommandRunner = ProcessRunner().command,
                codex: CodexProvider = CodexProvider(), terminals: TerminalRegistry? = nil, arguments: @escaping (Int32) -> [String]? = ProcessArguments.read,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.topicLibrary = TopicLibrary(environment: environment)
        self.claudeSessionsDirectory = CCSPaths.claudeConfiguration(in: environment).appendingPathComponent("sessions")
        self.terminals = terminals ?? TerminalRegistry.system(runner: runner)
        self.index = index; self.runner = runner; self.codex = codex; self.arguments = arguments
    }

    public func liveSessions(includingBackgroundWork: Bool = false) -> [String: LiveSession]? {
        guard let result = try? runner("/usr/bin/env", ["claude", "agents", "--json"], nil, 15), result.code == 0,
              let records = try? JSONDecoder().decode([LiveSession].self, from: Data(result.out.utf8)),
              records.allSatisfy({ !$0.sessionId.isEmpty }) else { return nil }
        return Dictionary(records.map { ($0.sessionId, includingBackgroundWork ? $0 : foregroundSession($0)) }, uniquingKeysWith: { _, new in new })
    }

    private func foregroundSession(_ listed: LiveSession) -> LiveSession {
        // Claude 2.1.328 folds the presence record's shell-only state into "busy"
        // in agents --json. Use the narrower signal only for the same live process.
        if listed.status != "shell" {
            guard listed.status == "busy", let pid = listed.pid, pid > 0, let start = listed.startedAt else { return listed }
            let file = claudeSessionsDirectory.appendingPathComponent("\(pid).json")
            guard let data = try? Data(contentsOf: file),
                  let presence = try? JSONDecoder().decode(LiveSession.self, from: data),
                  presence.sessionId == listed.sessionId, presence.pid == pid, presence.startedAt == start,
                  presence.status == "shell" else { return listed }
        }
        var session = listed
        session.status = "idle"
        return session
    }

    public func collect(days: Int, provider: ProviderFilter = .claude, enabledProviders: [Provider] = Provider.allCases) throws -> [Session] {
        var sessions = [Session]()
        if provider.includes(.claude), enabledProviders.contains(.claude) {
            do {
                sessions += try collectClaude(days: days)
                if index.isComplete { historyFailures.remove(.claude) } else {
                    historyFailures.insert(.claude)
                    issues[.claude] = "Some Claude history is incomplete or unreadable. Check ~/.claude/projects, then refresh."
                }
            }
            catch {
                historyFailures.insert(.claude)
                issues[.claude] = "Claude history unavailable. Check access to ~/.claude/projects, then refresh."
                if provider == .claude { throw error }
            }
        }
        if provider.includes(.codex), enabledProviders.contains(.codex) {
            sessions += codex.collect(days: days)
            issues[.codex] = codex.issue
            if codex.historyAvailable { historyFailures.remove(.codex) } else { historyFailures.insert(.codex) }
        }
        if let catalog = try? topicLibrary.load() {
            // Shell-only threads can be absent from thread/list even after they close.
            if provider.includes(.codex), enabledProviders.contains(.codex), codex.historyAvailable {
                let known = Set(sessions.map(\.key))
                for key in catalog.members.keys where key.hasPrefix("codex:") && !known.contains(key) && catalog.activeMembership(key) != nil {
                    if let thread = try? codex.current(String(key.dropFirst("codex:".count))),
                       days == 0 || thread.isLive || thread.mtime >= Date().timeIntervalSince1970 - Double(days) * 86400 {
                        sessions.append(thread)
                    }
                }
            }
            sessions = sessions.map(catalog.applying)
        }
        let sorted = sessions.sorted { $0.mtime == $1.mtime ? $0.key < $1.key : $0.mtime > $1.mtime }
        if days == 0, provider == .all { terminalSnapshot = (sorted, enabledProviders, Date()) }
        return sorted
    }
    /// Reuse the picker's recent metadata, but always inspect current processes.
    /// Refresh on a miss so a newly started session need not wait for cache expiry.
    public func session(inTerminalTab tab: TerminalTabSnapshot, enabledProviders: [Provider]) throws -> Session? {
        if let cached = terminalSnapshot, cached.providers == enabledProviders,
           Date().timeIntervalSince(cached.date) < 10,
           let match = session(inTerminalTab: tab, sessions: cached.sessions) { return match }
        let sessions = try collect(days: 0, provider: .all, enabledProviders: enabledProviders)
        return session(inTerminalTab: tab, sessions: sessions)
    }
    private func collectClaude(days: Int) throws -> [Session] {
        var sessions = try index.load(days: days)
        if let running = liveSessions() {
            issues[.claude] = nil
            for (id, live) in running {
                var s = sessions[id] ?? Session(id: id, cwd: live.cwd ?? "", mtime: (live.startedAt ?? 0) / 1000)
                s.live = live; s.status = cleanText(live.status).nonempty ?? "open"
                s.name = live.name?.nonempty ?? s.name
                sessions[id] = s
            }
        } else {
            issues[.claude] = "Claude live status unavailable; resume is disabled. Start clean or refresh."
            for id in Array(sessions.keys) { sessions[id]?.status = "unknown" }
        }
        return sessions.values.sorted { $0.mtime > $1.mtime }
    }

    public func activate(id: String, fresh: Bool = false, provider: ProviderFilter = .all, enabledProviders: [Provider] = Provider.allCases) throws {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        let qualified = parts.count == 2 && Provider(rawValue: parts[0]) != nil ? ProviderFilter(rawValue: parts[0]) : nil
        let scope = qualified ?? provider
        let rawID = qualified == nil ? id : parts[1]
        let matches = try collect(days: 0, provider: scope, enabledProviders: qualified == nil ? enabledProviders : Provider.allCases).filter { $0.id == rawID }
        if scope == .codex && !codex.historyAvailable { throw CCSError.message(codex.issue ?? "Codex history unavailable.") }
        guard matches.count <= 1 else { throw CCSError.message("This ID exists in both providers. Use claude:ID or codex:ID.") }
        guard let s = matches.first else {
            throw CCSError.message("No session with id \(id).")
        }
        try activate(s, fresh: fresh)
    }
    /// Picker rows retain the confirmed pane from their history snapshot. Only a
    /// stale/missing match falls through to the usual focus-or-resume decision.
    public func activate(_ session: Session, target: TerminalSwitchTarget, sessions: [Session]) throws {
        if target.session?.key == session.key {
            if session.provider == .codex {
                // A newly loaded same-title thread can make the previous unique
                // match ambiguous. Check live identities without paging history.
                if let loaded = try? codex.loadedSessions(includeTurns: false),
                   let current = loaded.first(where: { $0.key == session.key && $0.isLive }),
                   try focusVerifiedPane(target, candidates: loaded + sessions.filter { $0.provider != .codex },
                                         expectedSession: current) { return }
            } else if try focusIfCurrent(target, sessions: sessions) { return }
        }
        try activate(session)
    }

    public func activate(_ s: Session, fresh: Bool = false) throws {
        if s.provider == .codex { return try activateCodex(s, fresh: fresh) }
        if fresh { try openTerminal("cd \(shellQuote(s.cwd)) && claude", title: s.folderTitle); return }
        // Always refresh at activation time. A stale screen must not authorize a duplicate resume.
        guard let running = liveSessions() else {
            throw CCSError.message("Cannot tell whether this session is still open (claude agents --json failed), so it was not resumed.")
        }
        if let live = running[s.id] {
            let ttys = (try? candidateTTYs(s, live: live)) ?? []
            if !ttys.isEmpty, try terminals.focusViewer(ttys: ttys.map { "/dev/" + $0 }, title: s.terminalTitle) { return }
            if live.kind == "interactive" {
                throw CCSError.message("Couldn’t find the session in a supported terminal.")
            }
            try openTerminal("claude attach \(shellQuote(live.name?.nonempty ?? s.id))", title: s.terminalTitle)
        } else {
            let command = s.topic == nil ? "claude" : Self.claudeTopicLaunch(cli: AppInstallation.cli.path)
            let access = s.topic.map { " --add-dir " + shellQuote($0.folder) } ?? ""
            try openTerminal("cd \(shellQuote(s.cwd)) && \(command)\(access) --resume \(shellQuote(s.id))", title: s.terminalTitle)
        }
    }

    private func activateCodex(_ s: Session, fresh: Bool) throws {
        if fresh { try openTerminal("cd \(shellQuote(s.cwd)) && \(codex.launchCommand)", title: s.folderTitle); return }
        let native = try codex.current(s.id)
        let current = (try? topicLibrary.load())?.applying(to: native) ?? native
        if current.isLive {
            let sessions = codex.collect(days: 0)
            guard codex.historyAvailable else { throw CCSError.message("Couldn’t verify existing Codex tabs. Refresh and try again.") }
            let context = try terminalSwitchContext(sessions: sessions)
            guard let target = context.targets.first(where: { $0.session?.key == current.key }) else {
                // A shared server keeps idle conversations loaded after their client exits.
                // Reattach only after a successful tab scan, with no unidentified client
                // that could already be displaying this conversation.
                if current.status == "idle", context.isComplete, !context.targets.contains(where: { $0.session == nil }) {
                    try openTerminal(codex.resumeCommand(current), title: current.terminalTitle)
                    return
                }
                throw CCSError.message("Couldn’t identify this conversation’s Terminal tab. Use Option-Tab to select an open Codex tab. No additional tab was opened.")
            }
            try terminals.focus(target.tab, title: current.terminalTitle)
            return
        }
        guard current.isSaved else {
            throw CCSError.message("Codex live status is unavailable. Open or resume the conversation in Codex; CCS did not open another tab.")
        }
        if let topic = current.topic { try codex.prepareTopicResume(current, in: topic) }
        try openTerminal(codex.resumeCommand(current), title: current.terminalTitle)
    }

    public func openTerminal(_ command: String, title: String = "", preferred: String? = Settings.load().defaultTerminalID) throws {
        try terminals.launch(command: command, title: cleanText(title), preferred: preferred)
    }
    public func candidateTTYs(_ s: Session, live: LiveSession) throws -> [String] {
        let result = try runner("/bin/ps", ["-axo", "pid=,ppid=,tty=,command="], nil, 5)
        guard result.code == 0 else { throw CCSError.message("Could not inspect Terminal processes.") }
        return Self.candidateTTYs(s, live: live, processList: result.out, arguments: arguments)
    }
    public static func candidateTTYs(_ s: Session, live: LiveSession, processList: String, viewerTTY: String? = nil, arguments: ((Int32) -> [String]?)? = nil) -> [String] {
        var procs = [Int: (Int, String, String)](), viewers = [String]()
        let keys = Set([s.id, live.id, live.name].compactMap { $0 })
        for line in processList.split(separator: "\n") {
            let p = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard p.count >= 3, let pid = Int(p[0]), let parent = Int(p[1]) else { continue }
            let command = p.count == 4 ? String(p[3]) : ""
            procs[pid] = (parent, String(p[2]), command)
            // Keep every parent for ancestry, but inspect attach arguments only on the requested device.
            if let viewerTTY, p[2] != viewerTTY { continue }
            if let arguments, let words = arguments(Int32(clamping: pid)) {
                if words.count >= 3, URL(fileURLWithPath: words[0]).lastPathComponent == "claude", words[1] == "attach", keys.contains(words[2]) { viewers.append(String(p[2])) }
            } else if arguments == nil, let range = command.range(of: #"(?:^|/)claude attach "#, options: .regularExpression) {
                let target = String(command[range.upperBound...])
                if keys.contains(target) || shellWords(target).first.map(keys.contains) == true { viewers.append(String(p[2])) }
            }
        }
        var pid = live.pid, seen = Set<Int>()
        while let current = pid, seen.insert(current).inserted, let p = procs[current] {
            viewers.append(p.1); pid = p.0
        }
        var unique = Set<String>()
        return viewers.filter { !$0.isEmpty && $0 != "??" && unique.insert($0).inserted }
    }
    static let titleScript = AppleTerminalAdapter.titleScript
    public static let launchScript = AppleTerminalAdapter.launchScript
    public static let focusScript = AppleTerminalAdapter.focusScript
}

// Enough shell tokenization to compare the first attach argument exactly,
// including shell-quoted names. Never execute or evaluate the process text.
func shellWords(_ text: String) -> [String] {
    var words = [String](), word = "", quote: Character?, escaped = false
    for c in text {
        if escaped { word.append(c); escaped = false; continue }
        if c == "\\" && quote != "'" { escaped = true; continue }
        if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
        if c == "'" || c == "\"" { quote = c }
        else if c.isWhitespace { if !word.isEmpty { words.append(word); word = "" } }
        else { word.append(c) }
    }
    if quote != nil || escaped { return [] }
    if !word.isEmpty { words.append(word) }; return words
}
