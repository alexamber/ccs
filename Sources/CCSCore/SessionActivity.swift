import Foundation

public struct SessionActivityTurn: Equatable {
    public let id: String
    public let status: String
    public init(id: String, status: String) { self.id = id; self.status = status }
}

public enum SessionActivity: Int, CaseIterable {
    case attention, busy, ready, unknown

    public init(status: String) {
        switch status.lowercased() {
        case "waiting", "waiting_input", "waiting_for_input", "waiting_for_approval", "needs_attention", "error": self = .attention
        case "active", "busy", "working", "running": self = .busy
        case "idle", "ready": self = .ready
        default: self = .unknown
        }
    }
    public var title: String {
        switch self {
        case .attention: return "Needs attention"
        case .busy: return "Working"
        case .ready: return "Ready"
        case .unknown: return "Status unavailable"
        }
    }
    /// Hooks can report a more precise spelling than a provider's status poll.
    /// Treat equivalent waits as the same event, rather than replaying or clearing it.
    public static func attentionReason(_ status: String?) -> String? {
        guard let status, SessionActivity(status: status) == .attention else { return nil }
        switch status.lowercased() {
        case "waiting_input", "waiting_for_input": return "input"
        case "error": return "error"
        default: return "waiting"
        }
    }
    public static func description(for session: Session?) -> String {
        guard let session else { return "Status unavailable" }
        switch session.status {
        case "waiting": return session.provider == .codex ? "Waiting for approval" : "Waiting for you"
        case "waiting_input", "waiting_for_input": return "Waiting for input"
        case "waiting_for_approval": return "Waiting for approval"
        case "error": return "Reported an error"
        default: return SessionActivity(status: session.status).title
        }
    }
    package enum Highlight: Int { case attention, finished }

    package func highlight(finished: Bool) -> Highlight? {
        switch self {
        case .attention: return .attention
        case .busy: return nil
        case .ready, .unknown: return finished ? .finished : nil
        }
    }

    public static func sorted(_ targets: [TerminalSwitchTarget], finished: Set<String> = [], drafts: Set<String> = []) -> [TerminalSwitchTarget] {
        func priority(_ target: TerminalSwitchTarget) -> Int {
            let activity = SessionActivity(status: target.session?.status ?? "unknown")
            if let highlight = activity.highlight(finished: finished.contains(target.key)) { return highlight.rawValue }
            if drafts.contains(target.key) { return 2 }
            return activity.rawValue + 2
        }
        return targets.sorted {
            let a = priority($0), b = priority($1)
            if a != b { return a < b }
            let x = $0.session?.mtime ?? 0, y = $1.session?.mtime ?? 0
            return x == y ? $0.key < $1.key : x > y
        }
    }
}

public struct TerminalActivitySnapshot {
    public let context: TerminalSwitchContext
    public let unavailableProviders: [Provider]
    public init(context: TerminalSwitchContext, unavailableProviders: [Provider] = []) {
        self.context = context; self.unavailableProviders = unavailableProviders
    }
}

extension SessionService {
    /// Status-only polling: no transcript enumeration, artifact scans, or new conversations.
    public func terminalActivity(known: [Session], enabledProviders: [Provider], embedded: [TerminalSwitchTarget] = []) throws -> TerminalActivitySnapshot {
        var sessions = [Session](), unavailable = [Provider]()
        if enabledProviders.contains(.claude) {
            if let running = liveSessions() {
                let names = Dictionary(known.filter { $0.provider == .claude }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for (id, live) in running {
                    var session = names[id] ?? Session(id: id, cwd: live.cwd ?? "", mtime: (live.startedAt ?? 0) / 1000, title: live.name ?? "")
                    session.live = live; session.status = cleanText(live.status).nonempty ?? "unknown"
                    // Claude's live list has no turn identity. A remembered Stop belongs to its hook.
                    session.activityTurn = nil
                    sessions.append(session)
                }
            } else { unavailable.append(.claude) }
        }
        if enabledProviders.contains(.codex) {
            do { sessions += try codex.loadedSessions() }
            catch { unavailable.append(.codex) }
        }
        // A failed provider stays explicitly unknown; live process/TTY checks still
        // decide whether its previously known Terminal rows can be retained.
        sessions += known.filter { unavailable.contains($0.provider) }.map {
            var session = $0; session.status = "unknown"; return session
        }
        let catalog = try? topicLibrary.load()
        for index in sessions.indices {
            // Terminal matching still needs the provider's actual working directory.
            sessions[index].topic = catalog?.applying(to: sessions[index]).topic
        }
        let local = embedded.filter { target in target.session.map { enabledProviders.contains($0.provider) } == true }
        let context: TerminalSwitchContext
        do { context = try terminalSwitchContext(sessions: sessions, includeUnconfirmedCodex: enabledProviders.contains(.codex)) }
        catch {
            guard !local.isEmpty else { throw error }
            context = TerminalSwitchContext(targets: [], currentKey: nil, isComplete: false)
        }
        let merged = context.includingEmbedded(local, metadata: sessions)
        return TerminalActivitySnapshot(context: merged, unavailableProviders: unavailable)
    }
}

extension TerminalSwitchContext {
    /// Each provider conversation gets one row. Preserve all native TTY origins for cycling.
    package func includingEmbedded(_ embedded: [TerminalSwitchTarget], metadata: [Session]) -> TerminalSwitchContext {
        let known = Dictionary(metadata.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = Set(embedded.map(\.key))
        let local = embedded.map { item -> TerminalSwitchTarget in
            var session = known[item.key] ?? item.session
            if known[item.key] == nil || session?.isSaved == true { session?.status = "unknown" }
            return TerminalSwitchTarget(session: session, tab: item.tab, processID: item.processID)
        }
        var origins = keysByTTY
        for item in local { origins[item.tab.tty] = item.key }
        return TerminalSwitchContext(targets: targets.filter { !keys.contains($0.key) } + local,
                                     currentKey: currentKey, keysByTTY: origins, isComplete: isComplete)
    }
}
