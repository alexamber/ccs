import AppKit
import CCSCore
import Foundation

struct HistorySnapshot {
    var sessions: [Session]
    let issues: [Provider: String]
    let installedProviders: [Provider]
    var terminalTargets: [String: TerminalSwitchTarget]? = nil
    var terminalInventoryComplete = true
    var topicCatalog: TopicCatalog? = nil
}

final class Engine {
    // Each lane owns its service and RPC connection. A history refresh cannot
    // queue ahead of opening a session, and concurrent RPC reads never interleave.
    private final class Lane {
        let queue: DispatchQueue
        var service: SessionService?
        init(_ name: String, qos: DispatchQoS) { queue = DispatchQueue(label: "io.github.alexamber.ccs." + name, qos: qos) }
    }
    private let foreground = Lane("actions", qos: .userInitiated)
    private let background = Lane("history", qos: .utility)
    private let switchOrigin = Lane("switch-origin", qos: .userInitiated)
    private let reports = Lane("report-history", qos: .utility)
    private let activity = Lane("activity", qos: .utility)
    var embeddedTargets: () -> [TerminalSwitchTarget] = { [] }
    private var activitySessions = [Session]()
    // Main-thread snapshots; provider connections remain confined to their lane.
    private var originGeneration = 0
    private var originRequest: DispatchWorkItem?
    private var historySessions = [Session]()
    private var historyCompletions = [Bool: [(Result<HistorySnapshot, Error>) -> Void]]()
    private var rescanReportHistory = false
    private let makeService: ([String: String]) -> SessionService
    private let bootstrap = DispatchQueue(label: "io.github.alexamber.ccs.environment")
    private var environment = [String: String]()
    init(environment: @escaping () -> [String: String] = ProcessRunner.loginEnvironment,
         makeService: @escaping ([String: String]) -> SessionService = {
             SessionService(runner: ProcessRunner(environment: $0).command, codex: CodexProvider(environment: $0), environment: $0)
         }) {
        self.makeService = makeService
        bootstrap.async { self.environment = environment() }
    }

    func loadHistory(completion: @escaping (Result<HistorySnapshot, Error>) -> Void) {
        loadHistory(includingTerminals: true, completion: completion)
    }

    /// Report sessions attach through the provider. Viewing files should
    /// never require enumerating another application's tabs.
    func loadReportHistory(afterClientExit: Bool = false, completion: @escaping (Result<HistorySnapshot, Error>) -> Void) {
        if afterClientExit && historyCompletions[false] != nil { rescanReportHistory = true }
        loadHistory(includingTerminals: false, completion: completion)
    }

    private func loadHistory(includingTerminals: Bool, completion: @escaping (Result<HistorySnapshot, Error>) -> Void) {
        historyCompletions[includingTerminals, default: []].append(completion)
        guard historyCompletions[includingTerminals]?.count == 1 else { return }
        scanHistory(includingTerminals: includingTerminals)
    }

    private func scanHistory(includingTerminals: Bool) {
        perform(background: true, { service, env in
            let enabled = Settings.load().resolvingProviders(environment: env).enabledProviders
            let sessions = try service.collect(days: 0, provider: .all, enabledProviders: enabled)
            let context = includingTerminals ? try? service.terminalSwitchContext(sessions: sessions, includeUnconfirmedCodex: false) : nil
            return HistorySnapshot(sessions: sessions, issues: service.issues,
                                   installedProviders: enabled.filter { $0.isInstalled(environment: env) },
                                   terminalTargets: context.map { Dictionary(uniqueKeysWithValues: $0.targets.map { ($0.key, $0) }) },
                                   terminalInventoryComplete: context?.isComplete == true, topicCatalog: try? service.topicLibrary.load())
        }) { result in
            // A scan started before a PTY exited can still list it as live.
            // Keep all waiters together and discard that snapshot.
            if !includingTerminals && self.rescanReportHistory {
                self.rescanReportHistory = false
                self.scanHistory(includingTerminals: false)
                return
            }
            let callbacks = self.historyCompletions.removeValue(forKey: includingTerminals) ?? []
            let merged = result.map { history -> HistorySnapshot in
                guard includingTerminals else { return history }
                let embedded = self.embeddedTargets().filter { target in
                    target.session.map { history.installedProviders.contains($0.provider) } == true
                }
                guard !embedded.isEmpty else { return history }
                let context = TerminalSwitchContext(targets: Array(history.terminalTargets?.values ?? [:].values),
                                                    currentKey: nil, isComplete: history.terminalInventoryComplete)
                    .includingEmbedded(embedded, metadata: history.sessions)
                let keys = Set(history.sessions.map(\.key))
                return HistorySnapshot(sessions: history.sessions + embedded.compactMap(\.session).filter { !keys.contains($0.key) },
                    issues: history.issues, installedProviders: history.installedProviders,
                    terminalTargets: Dictionary(uniqueKeysWithValues: context.targets.map { ($0.key, $0) }),
                    terminalInventoryComplete: context.isComplete, topicCatalog: history.topicCatalog)
            }
            callbacks.forEach { $0(merged) }
        }
    }

    /// With the floating UI off, only check clients owned by this app. No
    /// terminal automation, history, topic scans, or Codex metadata subprocess.
    func loadEmbeddedActivity(enabledProviders: [Provider], completion: @escaping (Result<TerminalActivitySnapshot, Error>) -> Void) {
        let embedded = embeddedTargets()
        perform(on: activity, { service, _ in
            let checkClaude = enabledProviders.contains(.claude) && embedded.contains { $0.session?.provider == .claude }
            let claude = checkClaude ? service.liveSessions() : nil
            var unavailable: [Provider] = checkClaude && claude == nil ? [.claude] : []
            let targets = embedded.map { target -> TerminalSwitchTarget in
                guard var session = target.session else { return target }
                session.status = "unknown"
                session.activityTurn = nil
                if session.provider == .claude {
                    if let live = claude?[session.id] { session.status = live.status ?? "unknown" }
                } else if enabledProviders.contains(.codex), !unavailable.contains(.codex) {
                    do {
                        let current = try service.codex.current(session.id, allowMetadata: false)
                        if current.isLive { session.status = current.status }
                    } catch { unavailable.append(.codex) }
                }
                return TerminalSwitchTarget(session: session, tab: target.tab, processID: target.processID)
            }
            return TerminalActivitySnapshot(context: TerminalSwitchContext(targets: targets, currentKey: nil, isComplete: false),
                                            unavailableProviders: unavailable)
        }, completion: completion)
    }

    func loadTerminalActivity(enabledProviders: [Provider], completion: @escaping (Result<TerminalActivitySnapshot, Error>) -> Void) {
        let history = historySessions, recent = activitySessions
        let embedded = embeddedTargets()
        perform(on: activity, { service, _ in
            var known = history
            if !recent.isEmpty {
                let keys = Set(history.map(\.key))
                known.append(contentsOf: recent.filter { !keys.contains($0.key) })
            }
            return try service.terminalActivity(known: known, enabledProviders: enabledProviders, embedded: embedded)
        }) { result in
            guard case .success(let snapshot) = result else { completion(result); return }
            let previous = Dictionary(self.activitySessions.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            let targets = snapshot.context.targets.map { target -> TerminalSwitchTarget in
                guard var session = target.session, session.provider == .claude, let old = previous[session.key] else { return target }
                // Claude's live list has a start time, not a last-activity time.
                // Preserve history recency and advance it on observed state changes.
                session.mtime = max(session.mtime, old.mtime)
                if session.status != old.status, SessionActivity(status: session.status) != .unknown,
                   SessionActivity(status: old.status) != .unknown { session.mtime = Date().timeIntervalSince1970 }
                return TerminalSwitchTarget(session: session, tab: target.tab, processID: target.processID)
            }
            self.activitySessions = targets.compactMap(\.session)
            completion(.success(TerminalActivitySnapshot(context: TerminalSwitchContext(targets: targets,
                currentKey: snapshot.context.currentKey, keysByTTY: snapshot.context.keysByTTY,
                isComplete: snapshot.context.isComplete), unavailableProviders: snapshot.unavailableProviders)))
        }
    }
    func loadTopicSuggestion(_ session: Session, catalog: TopicCatalog, operation: Operation, completion: @escaping (Result<SessionTopic?, Error>) -> Void) {
        perform(on: reports, { service, _ in
            if operation.isCancelled { throw CancellationError() }
            let references = try service.reportReferences(for: session, cancelled: { operation.isCancelled })
            return catalog.suggestedTopic(for: references)
        }, completion: completion)
    }

    func loadReportReferences(_ session: Session, operation: Operation, completion: @escaping (Result<[ReportReference], Error>) -> Void) {
        perform(on: reports, { service, _ in
            if operation.isCancelled { throw CancellationError() }
            return try service.reportReferences(for: session, cancelled: { operation.isCancelled })
        }, completion: completion)
    }

    /// Assistant links qualify for browsing. To open one automatically we
    /// additionally require evidence that this same conversation wrote it.
    func loadSessionOutputs(_ session: Session, operation: Operation,
                            completion: @escaping (Result<[URL], Error>) -> Void) {
        perform(on: reports, { service, _ -> [URL] in
            guard !operation.isCancelled else { throw CancellationError() }
            let record = session.provider == .claude && session.transcriptURL == nil
                ? try service.filingSession(key: session.key) : session
            var paths = try service.reportPresentedPaths(for: record, cancelled: { operation.isCancelled })
            guard !paths.isEmpty else { return [] }
            let outputs = Set(try service.reportOutputPaths(for: record, cancelled: { operation.isCancelled }))
            paths.removeAll { !outputs.contains($0) }
            guard !paths.isEmpty, !operation.isCancelled else { return [] }
            let catalog = try service.topicLibrary.load()
            let resolved = catalog.applying(to: record)
            let roots = [resolved.cwd, resolved.topic?.folder].compactMap { $0 }
            return ArtifactService.shared.deliveredFiles(paths, roots: roots, operation: operation).filter {
                !operation.isCancelled && SessionReadingHistory.permits($0, for: resolved, catalog: catalog)
            }
        }, completion: completion)
    }

    func rememberActivity(_ session: Session) {
        activitySessions.removeAll { $0.key == session.key }; activitySessions.append(session)
    }

    func loadSwitchOrigin(terminalID: String, completion: @escaping (Result<String?, Error>) -> Void) {
        originGeneration += 1
        let generation = originGeneration
        originRequest?.cancel()
        originRequest = perform(on: switchOrigin, { service, _ in try service.selectedTerminalTTY(in: terminalID) }) { result in
            guard generation == self.originGeneration else { return }
            self.originRequest = nil; completion(result)
        }
    }

    func perform<T>(background: Bool = false, _ work: @escaping (SessionService, [String: String]) throws -> T,
                    completion: @escaping (Result<T, Error>) -> Void) {
        perform(on: background ? self.background : foreground, work, completion: completion)
    }

    @discardableResult
    private func perform<T>(on lane: Lane, _ work: @escaping (SessionService, [String: String]) throws -> T,
                            completion: @escaping (Result<T, Error>) -> Void) -> DispatchWorkItem {
        let request = DispatchWorkItem {
            let environment = self.bootstrap.sync { self.environment }
            if lane.service == nil {
                lane.service = self.makeService(environment)
            }
            let result = Result { try work(lane.service!, environment) }
            let metadata = lane === self.background ? lane.service?.cachedTerminalMetadata : nil
            DispatchQueue.main.async {
                if let metadata {
                    self.historySessions = metadata.sessions
                }
                completion(result)
            }
        }
        lane.queue.async(execute: request)
        return request
    }
}

func showError(_ error: Error, window: NSWindow? = nil) {
    let alert = NSAlert(); alert.alertStyle = .warning; alert.messageText = "CCS couldn’t complete that action"
    alert.informativeText = error.localizedDescription; alert.addButton(withTitle: "OK")
    if let window, window.isVisible { alert.beginSheetModal(for: window) }
    else { NSApp.activate(ignoringOtherApps: true); alert.runModal() }
}
