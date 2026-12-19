import Foundation
import CoreGraphics

/// Terminal's bounds use global screen coordinates with the origin at the top left.
public struct TerminalTabSnapshot: Equatable {
    public let terminalID: String
    public let windowID: Int32?
    public let paneID: String
    public let tty: String
    public let bounds: CGRect
    public let title: String
    /// Ignore the provider's activity spinner when detecting a topic change.
    public var matchingTitle: String { CodexProvider.normalizedTerminalTitle(title) }

    public init(terminalID: String, paneID: String, tty: String, bounds: CGRect, title: String, windowID: Int32? = nil) {
        self.windowID = windowID
        self.terminalID = terminalID
        self.paneID = paneID
        self.tty = tty
        self.bounds = bounds
        self.title = title
    }
}

/// Scoped to a single ps result. Keep the whole parent chain, but inspect
/// arguments only for processes on the requested devices, once per PID.
struct TerminalProcesses {
    private var parents = [Int: (parent: Int, tty: String)]()
    private var viewers = [(tty: String, target: String)]()
    private var clients = [String: [CodexProvider.TerminalProcess]]()

    init(_ listing: String, devices: Set<String>?, arguments: ((Int32) -> [String]?)?) {
        for line in listing.split(separator: "\n") {
            let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard fields.count >= 3, let pid = Int(fields[0]), let parent = Int(fields[1]) else { continue }
            let tty = String(fields[2])
            parents[pid] = (parent, tty)
            guard tty != "??", devices?.contains(tty) != false else { continue }
            if let arguments {
                guard let pid = Int32(exactly: pid), let words = arguments(pid) else { continue }
                if words.count >= 3, words[1] == "attach", URL(fileURLWithPath: words[0]).lastPathComponent == "claude" {
                    viewers.append((tty, words[2]))
                } else if fields.count == 4, let process = CodexProvider.terminalProcess(pid: pid, words: words) {
                    clients[tty, default: []].append(process)
                }
            } else if fields.count == 4, let range = fields[3].range(of: #"(?:^|/)claude attach "#, options: .regularExpression) {
                // Only callers without an argv reader use the textual fallback.
                let target = String(fields[3][range.upperBound...])
                viewers.append((tty, target))
                if let first = shellWords(target).first, first != target { viewers.append((tty, first)) }
            }
        }
    }

    func codexProcess(on device: String) -> CodexProvider.TerminalProcess? {
        guard let processes = clients[device], processes.count == 1 else { return nil }
        return processes[0]
    }

    func candidateTTYs(_ session: Session, live: LiveSession) -> [String] {
        let keys = Set([session.id, live.id, live.name].compactMap { $0 })
        var ttys = viewers.compactMap { keys.contains($0.target) ? $0.tty : nil }
        var pid = live.pid, seen = Set<Int>()
        while let current = pid, seen.insert(current).inserted, let process = parents[current] {
            ttys.append(process.tty)
            pid = process.parent
        }
        var unique = Set<String>()
        return ttys.filter { !$0.isEmpty && $0 != "??" && unique.insert($0).inserted }
    }

    func claudeSessionsByTTY(_ sessions: [Session]) -> [String: [Session]] {
        var matches = [String: [Session]]()
        for session in sessions where session.provider == .claude {
            guard let live = session.live else { continue }
            for tty in candidateTTYs(session, live: live) { matches[tty, default: []].append(session) }
        }
        return matches
    }
}

extension SessionService {
    /// Resolve only an unambiguous match. In particular, shared ancestor TTYs
    /// must not label a tab with an arbitrarily chosen background conversation.
    public func session(inTerminalTTY tty: String, sessions: [Session]) -> Session? {
        terminalSession(tty: tty, title: "", sessions: sessions)
    }
    public func session(inTerminalTab tab: TerminalTabSnapshot, sessions: [Session]) -> Session? {
        terminalSession(tty: tab.tty, title: tab.title, sessions: sessions)
    }

    private func terminalSession(tty: String, title: String, sessions: [Session]) -> Session? {
        guard tty.hasPrefix("/dev/tty"),
              let processes = try? runner("/bin/ps", ["-axo", "pid=,ppid=,tty=,command="], nil, 5), processes.code == 0 else { return nil }
        let device = String(tty.dropFirst(5))
        let snapshot = TerminalProcesses(processes.out, devices: [device], arguments: processArguments)
        return terminalSession(title: title, sessions: sessions, claude: snapshot.claudeSessionsByTTY(sessions)[device],
                               process: snapshot.codexProcess(on: device))
    }

    func terminalSession(title: String, sessions: [Session], claude: [Session]?,
                         process: CodexProvider.TerminalProcess?, codexSocketPath: String? = nil) -> Session? {
        if let claude { return claude.count == 1 && process == nil ? claude[0] : nil }
        guard let process else { return nil }
        // Every Codex label needs a unique live topic + folder match. A resume
        // argument alone must not label or activate a conversation changed in-app.
        let topics = sessions.filter {
            $0.provider == .codex && $0.isLive && CodexProvider.terminalTitle(title, matches: $0.title)
        }
        // Generic tab focus requires no folder inspection or metadata lookup.
        guard !topics.isEmpty, process.canMatchSession(localSocketPath: codexSocketPath ?? codex.sharedSocketPath),
              let cwdResult = try? runner("/usr/sbin/lsof", ["-a", "-p", String(process.pid), "-d", "cwd", "-Fn"], nil, 3), cwdResult.code == 0 else { return nil }
        let paths = cwdResult.out.split(separator: "\n").filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
        guard paths.count == 1 else { return nil }
        let cwd = process.directory.map {
            URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: paths[0], isDirectory: true)).standardizedFileURL.path
        } ?? paths[0]
        let directory = physicalPath(cwd)
        let candidates = topics.filter { physicalPath($0.cwd) == directory }
        guard candidates.count == 1 else { return nil }
        let candidate = candidates[0]
        if let launchID = process.launchSessionID, launchID != candidate.id { return nil }
        return candidate
    }
}
