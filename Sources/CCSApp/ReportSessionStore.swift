import AppKit
import CCSCore

/// The app owns the process and its scrollback. A desk only hosts its view.
final class ReportRunningSession {
    let terminal: ReportEmbeddedTerminal
    let notes = ReviewNotes()
    let key: String, folder: String, provider: String
    private let initialTitle: String
    var metadata: Session?
    private(set) var cleanup: (() -> Void)?

    func scheduleCleanup(environment: [String: String]) {
        let cli = AppInstallation.cli
        guard cli.lastPathComponent == "ccs" else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            NewSessions.schedulePrune(directory.deletingLastPathComponent(), stale: true, cliPath: cli.path, environment: environment)
        }
        cleanup = { NewSessions.schedulePrune(directory, stale: false, cliPath: cli.path, environment: environment) }
    }

    var title: String { metadata.flatMap { $0.title.isEmpty ? nil : $0.title } ?? initialTitle }
    static let hostID = "ccs.embedded"
    private let started = Date()
    var report: URL?
    var artifactVisible = true
    var target: TerminalSwitchTarget {
        let type = Provider(rawValue: provider.lowercased()) ?? .codex
        let id = String(key.dropFirst(type.rawValue.count + 1))
        var record = Session(id: id, cwd: folder, mtime: started.timeIntervalSince1970, title: title, provider: type)
        record.status = "unknown"
        if let metadata { record = metadata }
        let tab = TerminalTabSnapshot(terminalID: Self.hostID, paneID: key, tty: terminal.tty ?? key,
                                      bounds: owner?.terminalBounds ?? .zero, title: title)
        return TerminalSwitchTarget(session: record, tab: tab)
    }
    weak var owner: ReportDesk?

    init(key: String, title: String, folder: String, provider: String, report: URL?,
         terminal: ReportEmbeddedTerminal = ReportEmbeddedTerminal()) {
        self.terminal = terminal
        self.key = key; self.initialTitle = title; self.folder = folder
        self.provider = provider; self.report = report
    }
}

/// Accessed on the main thread. Reserve a provider-qualified ID before any
/// asynchronous provider check so two desktops can't resume it concurrently.
final class ReportSessionStore {
    static let externalChanged = Notification.Name("ReportExternalSessionsChanged")
    private(set) var externalKeys = Set<String>()
    static let changed = Notification.Name("ReportSessionStoreChanged")
    // Only the application store persists history. Temporary desks and tests
    // must not write to the user's list.
    var history: WorkspaceSessionHistory?
    var onTerminalNotice: ((TerminalSwitchTarget, String) -> Void)?
    private(set) var finished = Set<String>()
    private(set) var running = [ReportRunningSession]()
    var promptStyle: TerminalPromptStyle = .uni {
        didSet {
            guard promptStyle != oldValue else { return }
            for item in running { item.terminal.promptStyle = promptStyle }
        }
    }
    var backgroundColor: NSColor? {
        didSet {
            guard backgroundColor != oldValue else { return }
            for item in running { item.terminal.backgroundColor = backgroundColor }
        }
    }
    private(set) var pending = Set<String>()
    private var closing = Set<String>()
    private var afterClose = [String: () -> Void]()
    private var associations = [String: String]()
    private(set) var terminating = false

    func session(_ key: String) -> ReportRunningSession? { running.first { $0.key == key } }
    func remembered(for report: URL) -> String? { associations[report.standardizedFileURL.path] }
    func remember(_ item: ReportRunningSession, for report: URL) {
        item.report = report
        associations[report.standardizedFileURL.path] = item.key
    }

    func reserve(_ key: String) -> Bool {
        !terminating && session(key) == nil && pending.insert(key).inserted
    }
    func cancel(_ key: String) { pending.remove(key) }

    func start(_ item: ReportRunningSession, command: String, environment: [String: String]) throws {
        guard !terminating, pending.remove(item.key) != nil, session(item.key) == nil else {
            throw CCSError.message("This session is already opening in another window.")
        }
        item.terminal.onNotification = { [weak self, weak item] message in
            guard let self, let item, self.session(item.key) === item else { return }
            self.onTerminalNotice?(item.target, message)
        }
        item.terminal.onExit = { [weak self, weak item] status in
            DispatchQueue.main.async {
                guard let self, let item, self.session(item.key) === item else { return }
                self.remove(item, status: status)
                item.cleanup?()
            }
        }
        item.terminal.backgroundColor = backgroundColor
        item.terminal.promptStyle = promptStyle
        try item.terminal.start(command: command, directory: item.folder, environment: environment)
        item.terminal.timeline.codexHome = CodexProvider.dataDirectory(environment)
        item.terminal.timeline.session = item.target.session
        running.insert(item, at: 0)
        history?.opened(item.key)
    }

    private func remove(_ item: ReportRunningSession, status: Int32) {
        history?.closed(item.key)
        running.removeAll { $0 === item }
        associations = associations.filter { $0.value != item.key }
        finished.remove(item.key)
        item.owner?.sessionEnded(item, status: status)
        changed()
    }

    /// Keep the key reserved until SwiftTerm has reaped this client.
    func close(_ item: ReportRunningSession) {
        guard session(item.key) === item, pending.insert(item.key).inserted else { return }
        closing.insert(item.key)
        item.terminal.onExit = nil
        remove(item, status: 0)
        item.terminal.stop { [weak self] in
            item.cleanup?()
            self?.cancel(item.key)
            self?.closing.remove(item.key)
            self?.afterClose.removeValue(forKey: item.key)?()
        }
    }

    // A quick ⌘W followed by ⇧⌘T can arrive before SwiftTerm reaps the old client.
    func reopenLast(engine: Engine, settings: Settings, completion: @escaping (ReportRunningSession?) -> Void) -> Bool {
        guard let ref = history?.recentlyClosed.first(where: { settings.enabledProviders.contains($0.provider) }),
              afterClose[ref.key] == nil, !terminating else { return false }
        if closing.contains(ref.key) {
            afterClose[ref.key] = { [weak self] in
                self?.restore([ref], engine: engine, settings: settings, onFirst: completion)
            }
        } else {
            guard !pending.contains(ref.key) else { return false }
            restore([ref], engine: engine, settings: settings, onFirst: completion)
        }
        return true
    }

    /// Reserve all keys before dispatching work. The engine resolves them in
    /// order so the first available session can appear while the rest load.
    func restore(_ references: [WorkspaceSessionHistory.Reference], engine: Engine, settings: Settings,
                 onFirst: @escaping (ReportRunningSession?) -> Void) {
        let requested = references.filter { settings.enabledProviders.contains($0.provider) && reserve($0.key) }
        guard !requested.isEmpty else { onFirst(nil); return }
        var presented = false
        var remaining = requested.count
        for ref in requested {
            engine.perform({ service, env -> (Session, WorkspaceLaunch.Prepared) in
                guard ref.provider.isInstalled(environment: env) else {
                    throw CCSError.message("The session provider is unavailable.")
                }
                let session = try service.filingSession(key: ref.key)
                guard session.key == ref.key,
                      let launch = try WorkspaceLaunch.resume(session).prepare(document: nil, attachHere: true,
                          settings: settings, service: service, environment: env, request: Operation()) else {
                    throw CCSError.message("Could not verify the saved conversation.")
                }
                return (session, launch)
            }) { [weak self] result in
                guard let self, !self.terminating else { return }
                defer {
                    remaining -= 1
                    if remaining == 0 && !presented { onFirst(nil) }
                }
                guard self.pending.contains(ref.key) else { return }
                defer { self.cancel(ref.key) }
                do {
                    let (session, launch) = try result.get()
                    let item = ReportRunningSession(key: launch.key, title: launch.title, folder: launch.folder,
                                                    provider: launch.provider, report: nil)
                    item.metadata = session
                    item.artifactVisible = false
                    try self.start(item, command: "exec " + launch.command, environment: launch.environment)
                    if !presented {
                        presented = true
                        onFirst(item)
                    }
                    self.changed()
                } catch {
                    // A temporarily offline provider must not erase the user's list.
                    NSLog("CCS could not restore a %@ session: %@", ref.provider.title, error.localizedDescription)
                }
            }
        }
    }

    func reflect(_ snapshot: TerminalActivitySnapshot, finished: Set<String>) {
        // A provider can keep a thread loaded after its terminal exits.
        // Only a verified native tab can make it an external session.
        let external = Set(snapshot.context.targets.compactMap { target in
            target.tab.terminalID == ReportRunningSession.hostID ? nil : target.session?.key
        })
        if externalKeys != external {
            externalKeys = external
            NotificationCenter.default.post(name: Self.externalChanged, object: self)
        }
        let changed = self.finished.symmetricDifference(finished)
        self.finished = finished
        var dirty = running.contains { changed.contains($0.key) }
        for target in snapshot.context.targets where target.tab.terminalID == ReportRunningSession.hostID {
            guard let item = session(target.key), item.metadata != target.session else { continue }
            item.metadata = target.session
            dirty = true
        }
        if dirty { running.compactMap(\.owner).forEach { $0.refreshActivity() } }
    }

    func changed() { NotificationCenter.default.post(name: Self.changed, object: self) }

    @discardableResult
    func stopAll(completion: @escaping () -> Void = {}) -> Bool {
        // Quitting the app leaves history intact. Only individual exits remove keys.
        terminating = true
        afterClose.removeAll()
        pending.removeAll(); associations.removeAll()
        let clients = running
        running.removeAll()
        guard !clients.isEmpty else { return false }
        let group = DispatchGroup()
        for item in clients {
            group.enter()
            item.terminal.onExit = nil
            item.terminal.stop { item.cleanup?(); group.leave() }
        }
        // Give SwiftTerm a bounded interval to reap only these local clients.
        // A quit initiated from a main-queue callback can block that queue
        // in AppKit's modal termination loop. Reply through the run loop.
        var pendingReply: (() -> Void)? = completion
        let finish = {
            let reply = pendingReply
            pendingReply = nil
            reply?()
        }
        let notify = {
            RunLoop.main.perform(inModes: [.default, .modalPanel], block: finish)
        }
        group.notify(queue: .global(), execute: notify)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: notify)
        return true
    }
}
