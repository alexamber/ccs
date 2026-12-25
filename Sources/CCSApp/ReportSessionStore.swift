import AppKit
import CCSCore

/// The app owns the process and its scrollback. A desk only hosts its view.
final class ReportRunningSession {
    let terminal: ReportEmbeddedTerminal
    private(set) var attachesToClaude = false
    var showsAskContinuationHint = false
    var recoveredDraft: String?
    var hasDraft: Bool { terminal.hasDraft || recoveredDraft != nil }
    let notes = ReviewNotes()
    fileprivate(set) var key: String
    let folder: String, provider: String
    private let initialTitle: String
    var metadata: Session?
    private(set) var claudeStatus: ClaudeWorkspaceStatus?
    var cleanup: (() -> Void)?
    var startedFromAsk = false
    fileprivate var awaitingThread: Operation?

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

    convenience init(launch: WorkspaceLaunch.Prepared, report: URL?, terminal: ReportEmbeddedTerminal = ReportEmbeddedTerminal()) {
        self.init(key: launch.key, title: launch.title, folder: launch.folder, provider: launch.provider, report: report, terminal: terminal)
        // The launch rechecks ownership, so cached row metadata can be stale.
        attachesToClaude = launch.command.hasPrefix("claude attach ")
        claudeStatus = launch.status
        claudeStatus?.listen()
    }

    init(key: String, title: String, folder: String, provider: String, report: URL?,
         terminal: ReportEmbeddedTerminal = ReportEmbeddedTerminal()) {
        self.terminal = terminal
        self.key = key; self.initialTitle = title; self.folder = folder
        self.provider = provider; self.report = report
    }
}

/// Accessed on the main thread. Reserve a provider-qualified ID before any
/// asynchronous provider check so a repeated selection cannot resume it twice.
final class ReportSessionStore {
    static let externalChanged = Notification.Name("ReportExternalSessionsChanged")
    static let clientExited = Notification.Name("ReportSessionClientExited")
    private(set) var externalKeys = Set<String>()
    static let changed = Notification.Name("ReportSessionStoreChanged")
    // Only the application store persists history. Temporary desks and tests
    // must not write to the user's list.
    var history: WorkspaceSessionHistory?
    var reviewRecovery: ReviewNoteRecovery?
    var draftRecovery: PromptDraftRecovery?

    private func saveDraft(_ item: ReportRunningSession) {
        guard let draftRecovery, let text = item.terminal.recoverableDraft else { return }
        do { try draftRecovery.save(text, for: item.key) }
        catch { NSLog("CCS could not save an unfinished prompt.") }
    }

    func discardDraft(_ item: ReportRunningSession) throws {
        guard session(item.key) === item, item.recoveredDraft != nil else { return }
        try draftRecovery?.save(nil, for: item.key)
        item.recoveredDraft = nil
        item.owner?.updateFooter()
        item.owner?.draftChanged()
        changed()
    }
    var onAskExit: ((String, Int32) -> Void)?
    var onAskUpdate: ((Session, SessionActivity) -> Void)?
    var onTerminalNotice: ((TerminalSwitchTarget, String) -> Void)?
    private(set) var finished = Set<String>()
    private(set) var running = [ReportRunningSession]()
    var draftKeys: Set<String> { Set(running.lazy.filter(\.hasDraft).map(\.key)) }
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
    private var pendingAskContinuations = Set<String>()
    private var restoring = Set<String>()
    private var restoreFocus: (key: String, activate: () -> Void)?
    private var closing = Set<String>()
    private let reaping = DispatchGroup()
    private var afterClose = [String: () -> Void]()
    private var associations = [String: String]()
    private(set) var terminating = false

    func session(_ key: String) -> ReportRunningSession? { running.first { $0.key == key } }
    func remembered(for report: URL) -> String? { associations[report.standardizedFileURL.path] }
    func remember(_ item: ReportRunningSession, for report: URL) {
        item.report = report
        associations[report.standardizedFileURL.path] = item.key
    }

    func clearReport(_ item: ReportRunningSession) {
        associations = associations.filter { $0.value != item.key }
        item.report = nil
        item.artifactVisible = false
    }

    func reserve(_ key: String) -> Bool {
        !terminating && session(key) == nil && pending.insert(key).inserted
    }

    /// Keep the hint with this client, including when its launch is already in flight.
    func markAskContinuation(_ key: String) {
        if let item = session(key) {
            item.showsAskContinuationHint = true
            item.owner?.updateFooter()
        } else if pending.contains(key), !closing.contains(key) {
            pendingAskContinuations.insert(key)
        }
    }

    func cancel(_ key: String) {
        pending.remove(key)
        pendingAskContinuations.remove(key)
        restoring.remove(key)
        if restoreFocus?.key == key { restoreFocus = nil }
    }

    /// Only the latest selection should raise a window. An interactive launch
    /// already has a destination, whereas a restored client may start offscreen.
    func deferFocusIfPending(_ key: String, activate: @escaping () -> Void) -> Bool {
        restoreFocus = restoring.contains(key) ? (key, activate) : nil
        return pending.contains(key)
    }

    func start(_ item: ReportRunningSession, launch: WorkspaceLaunch.Prepared) throws {
        try start(item, command: "exec " + launch.command, environment: launch.terminalEnvironment)
        guard let client = launch.datedClient else { return }
        let request = Operation()
        item.awaitingThread = request
        DispatchQueue.global(qos: .utility).async { [weak self, weak item] in
            guard let session = try? client.waitForSession(untilCancelled: request) else { return }
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item, !self.terminating, self.session(item.key) === item,
                      item.key.hasPrefix("codex:local-"), !self.pending.contains(session.key),
                      self.session(session.key) == nil else { return }
                item.awaitingThread = nil
                let previous = item.key
                item.key = session.key
                item.metadata = session
                self.associations = self.associations.mapValues { $0 == previous ? session.key : $0 }
                self.registerSession(item)
                if item.owner?.displayedSession === item { self.history?.focused(item.key) }
                item.owner?.refreshActivity()
                self.changed()
            }
        }
    }

    func start(_ item: ReportRunningSession, command: String, environment: [String: String]) throws {
        guard !terminating, pending.remove(item.key) != nil, session(item.key) == nil else {
            throw CCSError.message("This session is already opening.")
        }
        item.showsAskContinuationHint = pendingAskContinuations.remove(item.key) != nil
        item.terminal.onNotification = { [weak self, weak item] message in
            guard let self, let item, self.session(item.key) === item else { return }
            self.onTerminalNotice?(item.target, message)
        }
        item.terminal.onDraftChange = { [weak self, weak item] in
            guard let self, let item, self.session(item.key) === item else { return }
            self.running.lazy.compactMap(\.owner).first?.draftChanged()
        }
        item.terminal.onExit = { [weak self, weak item] status in
            DispatchQueue.main.async {
                guard let self, let item, self.session(item.key) === item else { return }
                let failedInBackground = item.startedFromAsk && item.owner == nil && status != 0
                self.remove(item, status: status)
                if failedInBackground { self.onAskExit?(item.key, status) }
                item.cleanup?()
                self.clientDidExit()
            }
        }
        item.terminal.backgroundColor = backgroundColor
        item.terminal.promptStyle = promptStyle
        try item.terminal.start(command: command, directory: item.folder, environment: environment)
        item.terminal.timeline.codexHome = CodexProvider.dataDirectory(environment)
        running.insert(item, at: 0)
        registerSession(item)
    }

    private func registerSession(_ item: ReportRunningSession) {
        item.terminal.timeline.session = item.target.session
        if let reviewRecovery {
            item.notes.recover(using: reviewRecovery, key: item.key, provider: item.provider) { [weak item] in
                item?.owner?.updateFooter()
            }
        }
        item.recoveredDraft = try? draftRecovery?.load(item.key)
        history?.opened(item.key)
    }

    private func remove(_ item: ReportRunningSession, status: Int32) {
        item.awaitingThread?.cancel()
        history?.closed(item.key)
        running.removeAll { $0 === item }
        associations = associations.filter { $0.value != item.key }
        finished.remove(item.key)
        item.owner?.sessionEnded(item, status: status)
        changed()
    }

    private func clientDidExit() {
        guard !terminating else { return }
        NotificationCenter.default.post(name: Self.clientExited, object: self)
    }

    /// Keep the key reserved until SwiftTerm has reaped this client.
    func close(_ item: ReportRunningSession) {
        guard session(item.key) === item, pending.insert(item.key).inserted else { return }
        saveDraft(item)
        closing.insert(item.key)
        reaping.enter()
        item.terminal.onExit = nil
        remove(item, status: 0)
        item.terminal.stop { [weak self, reaping = self.reaping] in
            defer { reaping.leave() }
            item.cleanup?()
            self?.cancel(item.key)
            self?.closing.remove(item.key)
            self?.afterClose.removeValue(forKey: item.key)?()
            self?.clientDidExit()
        }
    }

    func reopenLast(engine: Engine, settings: Settings, completion: @escaping (ReportRunningSession?) -> Void) -> Bool {
        guard !terminating,
              let candidates = history?.recentlyClosed.filter({ settings.enabledProviders.contains($0.provider) }),
              let first = candidates.first, afterClose[first.key] == nil,
              !pending.contains(first.key) || closing.contains(first.key) else { return false }
        reopen(candidates[...], engine: engine, settings: settings, completion: completion)
        return true
    }

    // A deleted transcript or an empty Claude session may have no saved history.
    // Try one at a time and keep unavailable references in case the provider recovers.
    private func reopen(_ candidates: ArraySlice<WorkspaceSessionHistory.Reference>, engine: Engine, settings: Settings,
                        completion: @escaping (ReportRunningSession?) -> Void) {
        guard let ref = candidates.first else { completion(nil); return }
        // A quick ⌘W followed by ⇧⌘T can arrive before SwiftTerm reaps the old client.
        if closing.contains(ref.key), afterClose[ref.key] == nil {
            afterClose[ref.key] = { [weak self] in
                self?.reopen(candidates, engine: engine, settings: settings, completion: completion)
            }
            return
        }
        restore([ref], engine: engine, settings: settings) { [weak self] item in
            if let item { completion(item) }
            else { self?.reopen(candidates.dropFirst(), engine: engine, settings: settings, completion: completion) }
        }
    }

    /// Reserve all keys up front, then enqueue one provider check at a time so
    /// interactive launches can use the engine between background restores.
    func restore(_ references: [WorkspaceSessionHistory.Reference], engine: Engine, settings: Settings,
                 onFirst: @escaping (ReportRunningSession?) -> Void) {
        let requested = references.filter { settings.enabledProviders.contains($0.provider) && reserve($0.key) }
        let keys = Set(requested.map(\.key))
        restoring.formUnion(keys)
        weak var first: ReportRunningSession?
        var presented = false
        var iterator = requested.makeIterator()
        func restoreNext() {
            guard let ref = iterator.next() else {
                if !presented { onFirst(first) }
                return
            }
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
                defer { if !self.terminating { restoreNext() } }
                guard self.pending.contains(ref.key) else { return }
                do {
                    let (session, launch) = try result.get()
                    let item = ReportRunningSession(launch: launch, report: nil)
                    item.metadata = session
                    try self.start(item, launch: launch)
                    self.restoring.remove(ref.key)
                    if let focus = self.restoreFocus, focus.key == ref.key {
                        self.restoreFocus = nil
                        focus.activate()
                    }
                    if !presented {
                        // Avoid opening the default window over a selection
                        // made before the first provider check finished.
                        if first == nil { first = item }
                        if self.restoreFocus.map({ keys.contains($0.key) }) != true {
                            presented = true
                            onFirst(first)
                        }
                    }
                    self.changed()
                } catch {
                    self.cancel(ref.key)
                    self.changed()
                    // A temporarily offline provider must not erase the user's list.
                    NSLog("CCS could not restore a %@ session: %@", ref.provider.title, error.localizedDescription)
                }
            }
        }
        restoreNext()
    }

    /// A local poll only establishes readiness. Preserve titles, topics and
    /// verified native tabs. A failed poll invalidates any prior ready status.
    func reflectEmbedded(_ snapshot: TerminalActivitySnapshot?) {
        let targets = snapshot?.context.targets ?? []
        let statuses = Dictionary(targets.compactMap { target in
            target.session.map { (target.key, $0.status) }
        }, uniquingKeysWith: { _, latest in latest })
        var dirty = !finished.isEmpty
        finished.removeAll()
        for item in running {
            guard var record = item.metadata ?? item.target.session else { continue }
            let status = statuses[item.key] ?? "unknown"
            guard record.status != status || record.activityTurn != nil else { continue }
            let previous = SessionActivity(status: record.status)
            record.status = status
            record.activityTurn = nil
            item.metadata = record
            let current = SessionActivity(status: status)
            if item.startedFromAsk, current != previous,
               current == .attention || (current == .ready && previous == .busy) {
                onAskUpdate?(record, current)
            }
            dirty = true
        }
        if dirty { running.compactMap(\.owner).forEach { $0.refreshActivity() } }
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
    func stopAll(asks: [Task<Void, Never>] = [], completion: @escaping () -> Void = {}) -> Bool {
        // Quitting the app leaves history intact. Only individual exits remove keys.
        guard !terminating else { return false }
        terminating = true
        reviewRecovery?.flush()
        afterClose.removeAll()
        restoring.removeAll()
        pendingAskContinuations.removeAll()
        restoreFocus = nil
        pending.removeAll(); associations.removeAll()
        let clients = running
        running.removeAll()
        // A terminal closed just before Quit can still be draining its PTY.
        guard !clients.isEmpty || !closing.isEmpty || !asks.isEmpty else { return false }
        let group = reaping
        if !asks.isEmpty {
            group.enter()
            Task.detached {
                for job in asks { await job.value }
                group.leave()
            }
        }
        for item in clients {
            item.awaitingThread?.cancel()
            saveDraft(item)
            group.enter()
            item.terminal.onExit = nil
            item.terminal.stop { item.cleanup?(); group.leave() }
        }
        // Bound both local PTY shutdown and acknowledgement of Ask cancellations.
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
        DispatchQueue.global().asyncAfter(deadline: .now() + (asks.isEmpty ? 2 : 5), execute: notify)
        return true
    }
}
