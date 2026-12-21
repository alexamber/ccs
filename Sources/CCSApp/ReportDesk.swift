import AppKit
import CCSCore
import UniformTypeIdentifiers

private final class ReportWindow: NSWindow {
    var shortcut: ((NSEvent) -> Bool)?
    var onScroll: ((NSPoint, NSEvent) -> Bool)?
    var onPointerMove: ((NSPoint) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if isKeyWindow, event.type == .mouseMoved || event.type == .leftMouseDown {
            onPointerMove?(event.locationInWindow)
        } else if event.type == .scrollWheel, event.scrollingDeltaY != 0 {
            let point = event.locationInWindow
            let location = event.window == nil ? convertPoint(fromScreen: point) : point
            if acceptsMouseMovedEvents && isKeyWindow && event.momentumPhase.isEmpty { onPointerMove?(location) }
            if onScroll?(location, event) == true { return }
        }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// All panes belong to one ordinary AppKit window. Spaces, full screen,
/// window tiling, minimization and display changes are all handled by macOS.
final class ReportDesk: NSObject, NSWindowDelegate {
    private var inFullScreen = false
    private var pendingFocus: DispatchWorkItem?
    private var refreshPanel: FullScreenRefreshPanel?
    private let engine: Engine
    private let search: ReportSearch
    private let defaults: UserDefaults
    private let window = ReportWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
    private var web: ReportDocumentView?
    private let artifactPane = NSView()
    private let documentPreview = ArtifactDocumentPreview()
    // Keep at most one detached text selection during a round trip through a
    // terminal-only session. It supplies neither context nor a document title.
    private var parkedReader: (file: URL, source: Bool)?
    private var keepSessionsOpen = false
    let header = WorkspaceHeader()
    private let divider = ReportDivider(), sidebar = WorkspaceSessionPane()
    private let picker = ReportSessionPicker()
    private var footer: SessionFooter { sidebar.footer }
    private var topicPopover: NSPopover?
    private var filing = false
    var onTopicChange: ((Session, TopicCatalog) -> Void)?
    var onSaveSettings: ((Settings) throws -> Void)?
    var onProviderSetup: (() -> Void)? {
        didSet { picker.onProviderSetup = onProviderSetup }
    }
    var newProvider: Provider { picker.filters.settings.newProvider }
    func applySettings(_ value: Settings) {
        let changedRoot = picker.filters.settings.topicsDirectory != value.topicsDirectory
        let changedProvider = newProvider != value.newProvider
        picker.apply(value)
        if changedProvider && isOpen { updateNewSessionLabel(topic: workspaceTopic) }
        if changedRoot {
            catalog = nil
            topicPopover?.close()
            if isOpen {
                populateTopics()
                reloadTopics()
                if showingPicker { loadHistory() }
            }
        }
    }
    private var inspectedSession: Session?
    private var inspectedFolder: URL? { inspectedSession.map { URL(fileURLWithPath: $0.cwd, isDirectory: true) } }
    private var inspectingOtherSession: Bool {
        guard let inspectedSession else { return false }
        return inspectedSession.key != active?.key
    }
    private var previewSession: Session?
    private var temporaryPreview: Bool { previewSession != nil }
    private var keyMonitor: Any?
    private var active: ReportRunningSession?
    private var showingPicker: Bool { sidebar.hasChooser }
    private var origins = [URL: String]()
    private var folder: URL?
    private var document: URL?
    private var candidates = [URL]()
    private lazy var artifacts = WorkspaceArtifacts(defaults: defaults)
    private var deliveries = [WorkspaceArtifacts.Link]()
    private var artifactItems = [WorkspaceArtifacts.Item]()
    private struct DeliveryStamp: Equatable {
        let modified: Double
        let transcript: ArtifactStamp?
    }
    private final class DeliveryScan {
        let operation = Operation()
        var links = [WorkspaceArtifacts.Link]()
        var failed = false
        var stamps = [String: DeliveryStamp]()
    }
    private var deliveryRequest: DeliveryScan?
    private var deliveryStamps = [String: DeliveryStamp]()
    private var lastDeliveryCheck = Date.distantPast
    private var linkedTopic: SessionTopic?
    private var artifactScope: String { scope(for: inspectedSession) }

    private func scope(for owner: Session?) -> String {
        if let owner {
            return URL(fileURLWithPath: owner.topic?.folder ?? owner.cwd, isDirectory: true)
                .standardizedFileURL.path
        }
        guard !scratch, let folder else { return "" }
        return workspaceTopic.map { URL(fileURLWithPath: $0.folder, isDirectory: true) }?.standardizedFileURL.path
            ?? folder.standardizedFileURL.path
    }

    private var artifactURLs: [URL] { artifactItems.filter { !$0.searchOnly }.map(\.url) }
    private var history: WorkspaceSessionCatalog?
    private var timer: Timer?
    private var generation = 0
    private var lastHistoryRead = Date.distantPast
    private var pendingLaunch: (key: String, request: Operation)?
    private var selecting: Bool { pendingLaunch != nil }
    private var searchPaused = false
    private var outputRequest: Operation?
    private var sessionHistory: SessionReadingHistory { SessionReadingHistory(defaults: defaults) }
    var sessions: ReportSessionStore
    private var reviewPopover: NSPopover?
    private var showingSource = false
    private let browser = WorkspaceBrowser()
    private var browserReturnPane: WorkspacePane?
    private var browserLeading: NSLayoutConstraint!
    private var browserCollapsed: NSLayoutConstraint!
    private var catalog: TopicCatalog?
    private var catalogRevision = 0
    private var initialFolder: URL?
    private var sharedRoot: String?
    private var scratch = false
    private enum Pane { case terminal, artifact }
    private var lastPane: Pane = .artifact
    private var terminalZoom: CGFloat { zoomLevel("workspaceTerminalZoom") }
    private var artifactZoom: CGFloat { zoomLevel("workspaceArtifactZoom") }
    private func zoomLevel(_ key: String) -> CGFloat {
        min(3, max(0.6, defaults.object(forKey: key) as? Double ?? 1))
    }
    private struct Visit {
        let place: TopicReadingHistory.Place?
        let session: String?
        let terminalVisible: Bool
        let sessionsVisible: Bool
    }
    private var visited = [String: Visit]()
    private var readingHistory: TopicReadingHistory { TopicReadingHistory(defaults: defaults) }

    private var currentPlace: TopicReadingHistory.Place? {
        guard let document, !temporaryPreview else { return nil }
        return .init(document: document, source: showingSource, visible: artifactVisible,
                     bookmark: documentPreview.reader?.readingBookmark)
    }

    @discardableResult
    func rememberTopicDocument() -> TopicReadingHistory.Place? {
        guard let place = currentPlace else { return nil }
        if let topic = workspaceTopic { readingHistory.remember(place, in: topic.folder) }
        return place
    }

    func saveReadingPosition() {
        rememberTopicDocument()
        if let active, let place = currentPlace, active.report == place.document {
            sessionHistory.remember(place, for: active)
        }
    }

    private func rememberVisit() {
        guard isOpen, let key = workspacePath else { return }
        visited[key] = Visit(place: rememberTopicDocument(), session: active?.key,
                             terminalVisible: displayedSession != nil, sessionsVisible: showingPicker)
    }

    private var workspacePath: String? { workspaceTopic?.folder ?? folder.map { physicalPath($0.path) } }
    private var workspaceTopic: SessionTopic? {
        // Linked conversations can live in a shared folder outside the topic.
        if let record = active?.target.session {
            if let catalog {
                return catalog.topic(for: record)
            } else { return record.topic }
        }
        guard !scratch, let path = folder.map({ physicalPath($0.path) }) else { return nil }
        return catalog?.topics.first { $0.folder == sharedRoot } ??
            catalog?.topics.first { path == $0.folder || path.hasPrefix($0.folder + "/") }
    }
    var onClose: (() -> Void)?
    var isOpen: Bool { folder != nil }
    var displayedSession: ReportRunningSession? { sidebar.showsTerminal ? active : nil }
    var focusedSession: ReportRunningSession? {
        NSApp.isActive && window.isMainWindow && window.isOnActiveSpace && !window.isMiniaturized ? displayedSession : nil
    }
    var terminalBounds: CGRect {
        guard let primary = NSScreen.screens.first else { return .zero }
        let r = window.frame
        return CGRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    var isOnActiveSpace: Bool { window.isOnActiveSpace }
    var artifactVisible: Bool { divider.reportVisible }
    var workspaceScreen: NSScreen? { window.screen }

    init(engine: Engine, defaults: UserDefaults = .standard, sessions: ReportSessionStore = ReportSessionStore()) {
        self.engine = engine; self.defaults = defaults; self.sessions = sessions
        search = ReportSearch(load: engine.loadReportReferences)
        super.init()
        window.delegate = self; window.isReleasedWhenClosed = false
        // Keep the title for Mission Control and the Window menu.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.onPointerMove = { [weak self] point in
            self?.displayedSession?.terminal.timeline.pointerMoved(to: point)
        }
        window.tabbingMode = .disallowed; window.collectionBehavior = [.fullScreenPrimary]
        window.contentMinSize = NSSize(width: 650, height: 320)
        sidebar.onLayoutChange = { [weak self] visible, split in
            self?.divider.setSide(visible: visible, split: split)
        }
        picker.onChangeScope = { [weak self] in
            guard let self else { return }
            if self.picker.allSessions {
                self.searchHistory()
                if Date().timeIntervalSince(self.lastHistoryRead) > 10 { self.loadHistory() }
            } else { self.searchHistory() }
            self.updateChoices()
        }
        documentPreview.canComment = { [weak self] in self?.active != nil }
        documentPreview.onComment = { [weak self] selection, anchor in
            self?.showComments(selection, anchor: anchor)
        }
        documentPreview.onMarker = { [weak self] index in
            guard let self, self.displayedSession != nil else { return }
            self.showComments(nil, anchor: self.footer.comments, index: index)
        }
        footer.comments.target = self
        footer.comments.action = #selector(reviewComments)
        picker.filters.onSave = { [weak self] value in try self?.onSaveSettings?(value) }
        picker.onManageTopic = { [weak self] session, anchor in self?.manageTopic(session, anchor: anchor) }
        picker.onFiles = { [weak self] session in self?.browseFiles(for: session) }
        picker.onRefresh = { [weak self] in self?.search.stop(); self?.reloadTopics(); self?.loadHistory() }
        picker.onNewInFolder = { [weak self] session in
            guard let self, !self.selecting else { return }
            self.launch(.new(.fresh(session)))
        }
        picker.references = { [weak self] session, query in self?.search.matches(query, for: session) ?? [] }
        picker.onQueryChange = { [weak self] in
            // Reference discovery indexes file paths independently of the
            // typed text. Only starting or clearing a query changes its scope.
            guard let self, self.picker.query.isEmpty || !self.search.hasScope else { return }
            self.searchHistory()
        }
        picker.onChoose = { [weak self] key in self?.choose(key) }
        picker.onCancel = { [weak self] in
            guard let self, !self.selecting else { return }
            if self.displayedSession != nil || self.artifactVisible { self.toggleChooser() }
            else if self.active != nil { self.toggleTerminal() }
            else { self.window.performClose(nil) }
        }
        documentPreview.onLocalLink = { [weak self] url in
            guard let self, let folder = self.workspacePath, Self.supported(url) else { return false }
            let within = physicalPath(url.path).hasPrefix(folder + "/")
            guard within || self.candidate(for: url) != nil else { return false }
            let selected = self.candidate(for: url) ?? url
            if !self.candidates.contains(selected) { self.candidates.append(selected) }
            self.recordOpen(selected, owner: self.previewSession)
            self.showDocument(selected, preview: self.previewSession)
            return true
        }
        for (button, section) in [(header.topic, WorkspaceBrowser.Section.topics), (header.artifact, .artifacts)] {
            button.tag = section.rawValue
            button.target = self
            button.action = #selector(browseSection(_:))
        }
        header.previewToggle.target = self
        header.previewToggle.action = #selector(toggleArtifact)
        header.session.target = self
        header.session.action = #selector(toggleChooser)
        configureHeaderMenus()
        browser.onSection = { [weak self] section in self?.openBrowser(section) }
        browser.configureFileMenu = { [weak self] menu in self?.configureArtifactMenu(menu, owner: self?.inspectedSession) }
        header.artifact.configureFileMenu = { [weak self] menu in self?.configureArtifactMenu(menu, owner: self?.previewSession) }
        browser.onRefreshTopics = { [weak self] in self?.reloadTopics() }
        browser.onRefreshArtifacts = { [weak self] in self?.refreshLinkedFiles(force: true) }
        browser.onTopicAction = { [weak self] action, anchor in
            guard let self, let catalog = self.catalog, let record = self.displayedSession?.target.session,
                  self.topicUnavailable(for: record, issue: catalog.discoveryIssue) == nil else { return }
            let session = catalog.applying(to: record)
            switch action {
            case .manage:
                self.manageTopic(session, anchor: anchor)
            case .attach(let url):
                guard session.topic == nil, let topic = catalog.named(url.path) else { return }
                self.file(.topic(topic, detail: ""), session: session)
            case .create(let name):
                guard session.topic == nil, catalog.named(name) == nil else { return }
                self.file(.create(name), session: session)
            }
        }
        browser.onDismiss = { [weak self] in self?.dismissBrowser() }
        browser.onBrowse = { [weak self] in self?.browseArtifact() }
        browser.onSelect = { [weak self] section, url in
            guard let self else { return }
            switch section {
            case .topics: self.changeTopic(url)
            case .artifacts:
                self.changeFile(url)
            case .files:
                guard let url, ArtifactStamp(url) != nil else { return }
                self.recordOpen(url)
                if !self.candidates.contains(url) { self.candidates.append(url) }
                self.showDocument(url, source: true)
                self.lastPane = .artifact
            }
        }
        let root = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        for view in [header, divider, browser] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        browserLeading = browser.leadingAnchor.constraint(equalTo: root.leadingAnchor)
        browserCollapsed = browser.trailingAnchor.constraint(equalTo: root.leadingAnchor)
        let browserWidth = browser.widthAnchor.constraint(equalToConstant: 252)
        browserWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            browserCollapsed, browserWidth,
            browser.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.30),
            browser.topAnchor.constraint(equalTo: divider.topAnchor),
            browser.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor), header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            divider.leadingAnchor.constraint(equalTo: browser.trailingAnchor), divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor), divider.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        divider.install(report: artifactPane, sidebar: sidebar, fraction: defaults.object(forKey: "reportDeskSplit") as? Double ?? 0.6)
        divider.onChange = { [weak self] value in self?.defaults.set(value, forKey: "reportDeskSplit") }
        search.onUpdate = { [weak self] in self?.refreshActivity() }
        for name in [ReportSessionStore.changed, ReportSessionStore.externalChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(sessionsChanged), name: name, object: nil)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshEnvironmentChanged), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshEnvironmentChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        window.onScroll = { [weak self] point, event in
            guard let self else { return false }
            if self.showingPicker && self.picker.view.bounds.contains(self.picker.view.convert(point, from: nil)) {
                self.picker.noteWheel(at: point)
                return false
            }
            guard let pane = self.displayedSession?.terminal,
                  pane.terminalArea.contains(pane.convert(point, from: nil)), self.window.attachedSheet == nil,
                  self.reviewPopover?.isShown != true, self.topicPopover?.isShown != true,
                  (self.window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
            if self.showingPicker { self.picker.deferBackgroundRefresh() }
            if self.window.isKeyWindow && event.momentumPhase.isEmpty {
                self.lastPane = .terminal
                pane.focus()
            }
            // Downward momentum must stop at the last visible row, before
            // SwiftTerm scrolls into the blank part of the PTY grid.
            return event.scrollingDeltaY < 0 && pane.atPromptEdge
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isOpen, event.window === self.window else { return event }
            if event.type == .keyDown {
                if self.lastPane == .terminal, self.window.isKeyWindow,
                   self.window.firstResponder == nil || self.window.firstResponder === self.window {
                    self.focusPrompt()
                }
                if self.showingPicker, let terminal = self.displayedSession?.terminal.terminal,
                   self.window.firstResponder === terminal {
                    self.picker.deferBackgroundRefresh()
                }
                self.displayedSession?.terminal.prepareForInput(event)
                if let item = self.displayedSession, item.notes.count > 0,
                   item.terminal.attachNotes(item.notes, for: event) {
                    self.reviewPopover?.close()
                    self.refreshMarkers()
                    self.updateFooter()
                }
                if self.showingPicker && !self.browser.hasFocus && self.picker.handle(event) { return nil }
                return event
            }
            let point = event.locationInWindow
            if self.artifactVisible && self.artifactPane.bounds.contains(self.artifactPane.convert(point, from: nil)) { self.lastPane = .artifact }
            else if let terminal = self.displayedSession?.terminal, terminal.bounds.contains(terminal.convert(point, from: nil)) {
                self.lastPane = .terminal
                terminal.focus()
            }
            return event
        }
        window.shortcut = { [weak self] event in
            guard let self, self.isOpen else { return false }
            if event.keyCode == 53 && !self.browser.isHidden && self.browser.hasFocus {
                self.browser.cancelOperation(nil)
                return true
            }
            if self.showingPicker && !self.browser.hasFocus && self.picker.handle(event) { return true }
            if event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
               event.charactersIgnoringModifiers?.lowercased() == "w" { self.window.performClose(nil); return true }
            if event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
               event.charactersIgnoringModifiers?.lowercased() == "e" {
                if !event.isARepeat { self.toggleFiles() }
                return true
            }
            if self.handleZoom(event) { return true }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() {
                if key == "m", self.canAddComment {
                    if !event.isARepeat { self.addComment() }
                    return true
                }
                if key == "j", self.canReviewComments {
                    if !event.isARepeat { self.reviewComments() }
                    return true
                }
            }
            if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "l", self.displayedSession != nil {
                if !event.isARepeat { self.toggleTimeline() }
                return true
            }
            if flags == [.command, .option], event.keyCode == 17, self.displayedSession != nil {
                if !event.isARepeat { self.manageCurrentTopic() }
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "t" {
                if flags == .command { if !event.isARepeat { self.newSessionHere() }; return true }
                if flags == [.command, .shift] { if !event.isARepeat { self.reopenLastSession() }; return true }
            }
            if (flags == .command || flags == [.command, .shift]), event.charactersIgnoringModifiers?.lowercased() == "g",
               self.artifactVisible, let reader = self.documentPreview.reader, self.lastPane == .artifact || reader.finding {
                reader.find(previous: flags.contains(.shift)); return true
            }
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                  let key = event.charactersIgnoringModifiers else { return false }
            if [36, 76].contains(event.keyCode), self.browser.hasFocus, self.browser.section == .topics {
                self.browser.attachSelected()
                return true
            }
            if key == "w" {
                if !event.isARepeat { self.closeSessionOrWorkspace() }
                return true
            }
            if key.lowercased() == "c", self.browser.copyHighlightedFile() { return true }
            if key.lowercased() == "f", self.browser.hasFocus {
                self.browser.focusSearch()
                return true
            }
            if key == "f", self.artifactVisible, self.documentPreview.superview === self.artifactPane, let reader = self.documentPreview.reader {
                self.lastPane = .artifact; reader.findOnPage(); return true
            }
            if key == "o" { self.browseArtifact(); return true }
            if let pane = WorkspacePane.allCases.first(where: { $0.key == key.lowercased() }) {
                if !event.isARepeat { _ = self.perform(pane.action) }
                return true
            }
            if key == "n" {
                if !event.isARepeat { self.newSessionHere() }
                return true
            }
            if let number = Int(key), (1...9).contains(number) {
                if self.artifactItems.isEmpty { self.rebuildArtifacts() }
                let files = self.artifactURLs
                guard files.indices.contains(number - 1) else { return false }
                self.changeFile(files[number - 1])
                return true
            }
            return false
        }
    }

    private func handleZoom(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers, ["+", "=", "-"].contains(key) else { return false }
        let preview = artifactVisible && (lastPane == .artifact || displayedSession == nil)
        guard preview || displayedSession != nil else { return false }
        let keyName = preview ? "workspaceArtifactZoom" : "workspaceTerminalZoom"
        let current = zoomLevel(keyName)
        let next = min(3, max(0.6, ((current + (key == "-" ? -0.1 : 0.1)) * 10).rounded() / 10))
        defaults.set(Double(next), forKey: keyName)
        if preview {
            web?.pageZoom = next
            documentPreview.setZoom(next)
        } else { active?.terminal.setZoom(next) }
        return true
    }

    @objc func newSessionHere() {
        // A fast launch can finish between the two clicks of a double-click.
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        choose("new")
    }

    // New Session and its shortcuts use the workspace context. Only
    // Shift-Return explicitly reuses a selected session's working directory.
    private func newSessionStart(topic: SessionTopic?) -> WorkspaceStart {
        if let topic { return .topic(topic, newProvider) }
        if !scratch, document != nil, let folder { return .folder(folder.path, newProvider) }
        return .dated(newProvider)
    }

    private func updateNewSessionLabel(topic: SessionTopic?) {
        let start = newSessionStart(topic: topic)
        let destination = start.directory.map { shortPath($0.path) } ?? "a new dated folder"
        let label = "New " + start.provider.title + " session in " + destination
        let help = label + " (⌘T or ⌘N)"
        picker.setNewSessionLabel(label, help: help)
    }

    @objc func reopenLastSession() {
        guard !selecting, isOpen else { return }
        let revision = generation
        let queued = sessions.reopenLast(engine: engine, settings: picker.filters.settings) { [weak self, weak previous = active] item in
            guard let self, self.isOpen, self.generation == revision, !self.selecting,
                  self.active === previous, let screen = self.window.screen else { return }
            guard let item else {
                showError(CCSError.message("Couldn’t reopen the saved conversation. Check that its provider and folder are available."), window: self.window)
                return
            }
            if item.folder == self.folder?.path {
                self.display(item)
            } else {
                self.openTerminal(folder: URL(fileURLWithPath: item.folder, isDirectory: true), screen: screen, destination: .running(item))
            }
        }
        if !queued { NSSound.beep() }
    }

    deinit {
        timer?.invalidate()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    static func supported(_ url: URL) -> Bool {
        guard url.isFileURL, ArtifactDocumentPreview.supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        // Reopening a detached workspace must check the path again. Foundation URLs
        // from the file enumerator can retain their old regular-file metadata.
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func candidate(for url: URL) -> URL? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return candidates.first { $0 == url || $0.resolvingSymlinksInPath().standardizedFileURL.path == path }
    }

    @discardableResult
    func open(_ url: URL, nearby: [URL], sharedFolder: String? = nil, origin: String? = nil, screen: NSScreen? = nil) -> Bool {
        guard !sessions.terminating, Self.supported(url), let target = screen ?? NSScreen.main ?? NSScreen.screens.first else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if isOpen, let active, origin == active.key, candidate(for: url) == nil {
            if Self.supported(url) { candidates.append(url) }
        }
        if isOpen, let match = candidate(for: url) {
            if let origin {
                origins[match] = origin
                if active?.key != origin, let item = sessions.session(origin) {
                    cancelLaunch()
                    display(item, opening: match)
                } else if let active, active.key != origin {
                    rememberVisit()
                    releaseSession(); showChooser(focus: false); loadHistory()
                }
            }
            addFiles(nearby, beside: match, sharedFolder: sharedFolder)
            let changed = document != match || showingSource
            recordOpen(match)
            showDocument(match)
            if changed && showingPicker && !selecting { picker.reset() }
            loadNearby(match)
            bringForward()
            return true
        }
        if !isOpen {
            let frame = target.visibleFrame.insetBy(dx: 12, dy: 12)
            window.setFrame(frame, display: false)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        rememberVisit()
        generation += 1
        cancelLaunch()
        releaseSession()
        history = nil; search.stop()
        origins = [:]; origins[url] = origin; candidates = [url]
        sharedRoot = sharedFolder
        addFiles(nearby, beside: url, sharedFolder: sharedFolder)
        folder = url.deletingLastPathComponent()
        browser.setFileRoot(folder)
        initialFolder = folder
        scratch = false
        picker.useRelatedScope()
        reloadTopics()
        recordOpen(url)
        showDocument(url)
        lastHistoryRead = Date()
        bringForward()
        if let key = origin ?? sessions.remembered(for: url), let item = sessions.session(key), item.owner == nil {
            display(item, opening: url)
        } else {
            showChooser()
            loadHistory()
        }
        loadNearby(url)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.2
        return true
    }

    enum TerminalDestination {
        case chooser
        case running(ReportRunningSession)
        case launch(WorkspaceLaunch, attachHere: Bool)
    }

    func openTerminal(folder directory: URL, screen: NSScreen, destination: TerminalDestination = .chooser,
                      showFirstArtifact: Bool = false, scratch: Bool = false) {
        if case .launch(.new, _) = destination, selecting { bringForward(); return }
        if !isOpen { window.setFrame(screen.visibleFrame.insetBy(dx: 12, dy: 12), display: false) }
        rememberVisit()
        generation += 1; cancelLaunch(); search.stop(); releaseSession()
        folder = directory; initialFolder = directory
        sharedRoot = nil
        self.scratch = scratch
        browser.setFileRoot(scratch ? nil : directory)
        if scratch { picker.useAllSessionsScope() } else { picker.useRelatedScope() }
        reloadTopics()
        candidates = []; origins = [:]; history = nil
        resetDocument()
        window.title = directory.lastPathComponent
        lastHistoryRead = Date()
        switch destination {
        case .running(let item): bringForward(); display(item)
        case .chooser: bringForward(); showChooser(); loadHistory()
        case .launch(let action, let attachHere):
            // Only a cancellable confirmation needs a chooser behind it.
            if action.session?.isLarge == true {
                showChooser()
                bringForward()
                select(action, attachHere: attachHere)
            } else {
                launch(action, attachHere: attachHere, direct: true)
                bringForward()
            }
        }
        let revision = generation
        let restore: (ArtifactSnapshot) -> Void = { [weak self] snapshot in
            guard let self, self.generation == revision else { return }
            for file in snapshot.files where Self.supported(file.url) && !self.candidates.contains(file.url) {
                self.candidates.append(file.url)
            }
            self.populateFiles()
            if showFirstArtifact, self.document == nil {
                guard !self.selecting, self.active == nil, !self.picker.hasInteracted else { return }
                let prior = self.visited[physicalPath(directory.path)]
                if let prior, let key = prior.session, let item = self.sessions.session(key), item.owner == nil,
                   let record = self.record(for: item),
                   (record.topic?.folder ?? physicalPath(record.cwd)) == physicalPath(directory.path) {
                    self.display(item, reveal: prior.terminalVisible)
                    return
                }
                let saved = prior == nil && !scratch
                    ? self.readingHistory.place(in: directory.path, candidates: self.candidates) : nil
                let place = prior?.place ?? saved
                // A topic visit is never permission to reopen a different topic's document.
                let first = place.flatMap {
                    Self.supported($0.document) && physicalPath($0.document.path).hasPrefix(physicalPath(directory.path) + "/")
                        ? $0.document : nil
                } ?? (prior == nil ? self.candidates.first {
                    ArtifactIndex.isAutomaticCandidate($0) && self.artifacts.isKept($0, scope: directory.standardizedFileURL.path)
                } : nil)
                if let first {
                    if self.candidate(for: first) == nil { self.candidates.append(first) }
                    self.showDocument(self.candidate(for: first) ?? first, source: place?.source ?? false,
                                      restoring: place?.bookmark, chosen: false)
                    if place?.visible == false { self.setArtifactVisible(false) }
                }
                if let prior, !prior.terminalVisible, !prior.sessionsVisible, !self.keepSessionsOpen,
                   self.artifactVisible, self.showingPicker {
                    self.toggleChooser()
                }
            }
        }
        if scratch { restore(ArtifactSnapshot()) }
        else { ArtifactService.shared.load(folder: directory.path, completion: restore) }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.2
    }

    private func reloadTopics() {
        let revision = generation
        catalogRevision += 1
        let request = catalogRevision
        engine.perform({ service, _ in try service.topicLibrary.load() }) { [weak self] result in
            guard let self, self.generation == revision, self.catalogRevision == request else { return }
            do {
                self.catalog = try result.get()
                self.populateTopics()
            } catch {
                self.catalog = nil
                self.populateTopics(issue: error.localizedDescription)
            }
            self.updateChoices()
            if let topic = self.workspaceTopic, let document = self.document {
                ArtifactService.shared.load(folder: topic.folder) { [weak self] snapshot in
                    guard let self, self.generation == revision, self.workspaceTopic == topic else { return }
                    self.addFiles(snapshot.files.map(\.url), beside: document, sharedFolder: topic.folder)
                    self.populateFiles()
                }
            }
        }
    }

    private func updateFileRoot(_ item: ReportRunningSession, resolved: Session?) {
        let path = resolved?.cwd ?? item.folder
        let live = item.terminal.browsingDirectory
        let original = item.target.session?.cwd ?? item.folder
        // Filing a dated workspace can move the session without a new OSC 7.
        let stale = original != path && live?.standardizedFileURL.path == URL(fileURLWithPath: original, isDirectory: true).standardizedFileURL.path
        browser.setFileRoot((stale ? nil : live) ?? URL(fileURLWithPath: path, isDirectory: true))
    }

    private func populateTopics(issue: String? = nil) {
        let current = workspaceTopic
        header.topic.title = current?.name ?? "No topic"
        updateNewSessionLabel(topic: current)
        let activeRecord = active?.target.session.map { catalog?.applying(to: $0) ?? $0 }
        let record = displayedSession == nil ? nil : activeRecord
        if let active { updateFileRoot(active, resolved: activeRecord) }
        let assigned = record?.topic
        let problem = issue ?? catalog?.discoveryIssue
        let mode: WorkspaceBrowser.TopicMode
        if let reason = topicUnavailable(for: record, issue: problem) {
            mode = .unavailable(reason)
        } else if let record, let undo = catalog?.undoTitle(for: record) {
            mode = .manage(undo)
        } else {
            mode = .attach
        }
        var entries = [WorkspaceBrowser.Entry(title: "No topic", url: nil, symbol: "folder", detail: problem)]
        let recent = readingHistory.lastDocumentNames
        for topic in catalog?.topics ?? [] {
            let url = URL(fileURLWithPath: topic.folder, isDirectory: true)
            var entry = WorkspaceBrowser.Entry(title: topic.name, url: url, symbol: "tag")
            if case .attach = mode { entry.topicAction = .attach(url) }
            if assigned == topic, let record {
                if case .manage = mode { entry.topicAction = .manage }
                entry.detail = catalog?.filingStatus(record.key)
            }
            if entry.detail == nil, let filename = recent[topic.folder] {
                entry.detail = "Last opened · " + filename
            }
            entries.append(entry)
        }
        browser.onCreateStandaloneTopic = nil
        if catalog != nil, problem == nil, !filing, !selecting {
            browser.onCreateStandaloneTopic = { [weak self] name in self?.createStandaloneTopic(name) }
        }
        browser.updateTopics(entries, selected: current.map { URL(fileURLWithPath: $0.folder, isDirectory: true) },
                             root: catalog?.rootPath, issue: problem, mode: mode, sessionKey: record?.key)
        updateBrowserButtons()
        refreshLinkedFiles()
    }

    private func changeTopic(_ selection: URL?) {
        guard let screen = window.screen else { return }
        if selection?.path == workspaceTopic?.folder {
            if selection != nil && !selecting {
                picker.useRelatedScope()
                showChooser()
                loadHistory()
            }
            return
        }
        let original = initialFolder
        let outside = original.flatMap { directory -> URL? in
            let path = physicalPath(directory.path)
            return catalog?.topics.contains { path == $0.folder || path.hasPrefix($0.folder + "/") } == true ? nil : directory
        }
        let neutral = selection == nil && (outside == nil || outside == FileManager.default.homeDirectoryForCurrentUser)
        let directory = selection ?? outside ?? FileManager.default.homeDirectoryForCurrentUser
        openTerminal(folder: directory, screen: screen, showFirstArtifact: true, scratch: neutral)
        initialFolder = original
        populateTopics()
    }

    private func setArtifactVisible(_ visible: Bool) {
        let hadFocus = containsFocus(artifactPane)
        divider.setReportVisible(visible)
        window.title = visible ? (document?.lastPathComponent ?? "Workspace") : (active?.title ?? (scratch ? "Workspace" : folder?.lastPathComponent ?? "Workspace"))
        if visible {
            lastPane = .artifact
            web?.refreshIfChanged()
            documentPreview.checkForChanges()
        } else {
            lastPane = .terminal
            if hadFocus || (!showingPicker && !browser.hasFocus) { focusVisiblePane() }
        }
        updateBrowserButtons()
        updateSessionButton()
    }

    private var canSwitchHTML: Bool {
        artifactVisible && ["html", "htm"].contains(document?.pathExtension.lowercased() ?? "")
    }

    @objc func changeHTMLFormat() {
        guard let document, canSwitchHTML else { return }
        showDocument(document, source: !showingSource, preview: previewSession)
    }

    @objc func toggleArtifact() {
        guard disabledReason(.document) == nil, let document else { return }
        // In reading-only mode, give the space back to the existing
        // terminal or to Sessions. Never leave an empty workspace.
        if artifactVisible && !showingPicker && !sidebar.showsTerminal {
            if active != nil { toggleTerminal() }
            else { openSessions(keepOpen: false) }
        }
        if !temporaryPreview { selectDocument(document) }
        setArtifactVisible(!divider.reportVisible)
        if !temporaryPreview { active?.artifactVisible = artifactVisible }
        guard artifactVisible else { return }
        focusDocument()
    }

    @objc func browseArtifact() {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.allowedContentTypes = ArtifactDocumentPreview.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url, Self.supported(url) else { return }
            if self.candidate(for: url) == nil { self.candidates.append(url) }
            self.recordOpen(url)
            self.showDocument(url)
        }
    }

    func bringForward() {
        pendingFocus?.cancel()
        pendingFocus = nil
        let offSpace = !window.isOnActiveSpace
        let previous = NSApp.keyWindow
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.isVisible { window.orderFrontRegardless() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        focusPrompt()
        // Mission Control may ignore the first request while another window
        // is entering full screen. Retry once after that transition settles.
        guard offSpace else { return }
        let retry = DispatchWorkItem { [weak self, weak previous] in
            guard let self, self.isOpen, NSApp.isActive, !self.window.isMiniaturized,
                  !self.window.isOnActiveSpace, self.window.attachedSheet == nil,
                  NSApp.keyWindow == nil || NSApp.keyWindow === previous || NSApp.keyWindow === self.window else { return }
            self.window.makeKeyAndOrderFront(nil)
        }
        pendingFocus = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: retry)
    }

    private func focusPrompt() {
        guard let item = displayedSession, window.attachedSheet == nil,
              reviewPopover?.isShown != true, topicPopover?.isShown != true else { return }
        // Keep deliberate edits in the sidebar and Find fields intact.
        if let field = window.firstResponder as? NSTextView, field.isEditable { return }
        lastPane = .terminal
        item.terminal.focus()
    }

    private func loadNearby(_ url: URL) {
        let revision = generation
        ArtifactService.shared.load(folder: url.deletingLastPathComponent().path) { [weak self] snapshot in
            guard let self, self.generation == revision else { return }
            self.addFiles(snapshot.files.map(\.url), beside: url)
            self.populateFiles()
        }
    }

    private func addFiles(_ urls: [URL], beside url: URL, sharedFolder: String? = nil) {
        let folder = url.deletingLastPathComponent().standardizedFileURL
        let prefix = sharedFolder.map { URL(fileURLWithPath: $0).standardizedFileURL.path + "/" }
        var seen = Set(candidates.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        for other in urls {
            let inScope = other.deletingLastPathComponent().standardizedFileURL == folder ||
                prefix.map { other.standardizedFileURL.path.hasPrefix($0) } == true
            if inScope && Self.supported(other) && seen.insert(other.resolvingSymlinksInPath().standardizedFileURL.path).inserted { candidates.append(other) }
        }
    }
    func showArtifactMenu() {
        if inspectedFolder != nil { endArtifactInspection() }
        populateFiles()
        presentBrowser(.artifacts)
        refreshLinkedFiles()
        if (history == nil || Date().timeIntervalSince(lastHistoryRead) > 30) && (workspaceTopic != nil || catalog == nil) {
            loadHistory()
        }
    }

    private func configureArtifactMenu(_ menu: FileContextMenu, owner: Session?) {
        let scope = scope(for: owner)
        guard !scope.isEmpty, ArtifactStamp(menu.url) != nil else { return }
        let session = owner?.key ?? active?.key
        let listed = scope == artifactScope && artifactItems.contains { $0.url.standardizedFileURL.path == menu.url.standardizedFileURL.path }
        menu.addArtifactActions(kept: artifacts.isKept(menu.url, scope: scope), listed: listed) { [weak self] url, keep in
            guard let self else { return }
            self.artifacts.setKept(keep, url: url, scope: scope, session: session)
            if self.artifactScope == scope { self.rebuildArtifacts() }
        }
    }

    private func recordOpen(_ url: URL, owner: Session? = nil, reviewed: Bool = false) {
        guard reviewed || document != url || !artifactVisible else { return }
        let scope = scope(for: owner)
        artifacts.opened(url, scope: scope, session: owner?.key ?? active?.key, reviewed: reviewed)
        if scope == artifactScope { rebuildArtifacts() }
    }

    private func rebuildArtifacts() {
        artifactItems = artifacts.items(scope: artifactScope, active: inspectedSession?.key ?? active?.key,
                                        inspecting: inspectedSession?.key, links: deliveries)
        updateFileEntries()
    }

    // Only the explicit Artifacts view reads linked sessions. Issue one
    // request at a time so switching sessions can preempt a long topic.
    private func refreshLinkedFiles(force: Bool = false) {
        let topic = workspaceTopic
        if linkedTopic != topic {
            linkedTopic = topic
            if inspectedSession == nil { endArtifactInspection(reset: true) }
        }
        guard !browser.isHidden, browser.section == .artifacts else { return }
        var records = [Session]()
        let label: String
        if let inspectedSession {
            records = [inspectedSession]
            label = "Session · " + inspectedSession.displayTitle
        } else {
            if let active, let record = record(for: active) { records.append(record) }
            if let topic {
                label = "Topic · " + topic.name
                let linked = sessions.running.compactMap { record(for: $0) } + (history?.sessions ?? [])
                records += linked.filter { $0.topic == topic }.sorted { $0.mtime > $1.mtime }
            } else {
                label = scratch ? "Workspace" : folder?.lastPathComponent ?? "Workspace"
            }
        }
        var seen = Set<String>()
        records = records.filter { !$0.key.hasPrefix("codex:local-") && seen.insert($0.key).inserted }
        let request = DeliveryScan()
        let current = inspectedSession?.key ?? active?.key
        for record in records {
            request.stamps[record.key] = DeliveryStamp(modified: record.mtime,
                transcript: record.key == current ? record.transcriptURL.flatMap(ArtifactStamp.init) : nil)
        }
        lastDeliveryCheck = Date()
        if !force && deliveryRequest?.stamps == request.stamps { return }
        deliveryRequest?.operation.cancel()
        deliveryRequest = request
        let scope = artifactScope
        let path: String? = scope.isEmpty ? nil : scope
        if !force {
            let unchanged = Set(records.filter { deliveryStamps[$0.key] == request.stamps[$0.key] }.map(\.key))
            records.removeAll { unchanged.contains($0.key) }
            request.links = deliveries.filter { unchanged.contains($0.session) }
        }
        if !records.isEmpty {
            browser.setArtifactScope(label, path: path, loading: true)
            rebuildArtifacts()
        }
        loadDeliveries(records[...], request: request, label: label, path: path, reload: force ? current : nil)
    }

    private func loadDeliveries(_ records: ArraySlice<Session>, request: DeliveryScan, label: String, path: String?,
                                reload: String?) {
        guard let session = records.first else {
            deliveryRequest = nil
            deliveryStamps = request.stamps
            deliveries = request.links
            browser.setArtifactScope(label, path: path, issue: request.failed ? "Some session links couldn’t be checked." : nil)
            rebuildArtifacts()
            return
        }
        engine.loadDeliveries(session, requireWrite: false, reload: reload == session.key,
                              operation: request.operation) { [weak self] result in
            guard let self, self.deliveryRequest === request, !request.operation.isCancelled else { return }
            if let urls = try? result.get() {
                request.links += urls.map { WorkspaceArtifacts.Link(url: $0, session: session.key, date: session.mtime) }
                if self.deliveries.isEmpty && !urls.isEmpty && records.count > 1 {
                    self.deliveries = request.links
                    self.rebuildArtifacts()
                }
            } else {
                request.stamps[session.key] = nil
                request.failed = true
            }
            self.loadDeliveries(records.dropFirst(), request: request, label: label, path: path, reload: reload)
        }
    }

    private func checkCurrentDeliveries() {
        guard !browser.isHidden, browser.section == .artifacts, deliveryRequest == nil,
              Date().timeIntervalSince(lastDeliveryCheck) >= 4,
              let session = inspectedSession ?? active.flatMap({ record(for: $0) }),
              let previous = deliveryStamps[session.key] else { return }
        lastDeliveryCheck = Date()
        if previous.modified != session.mtime || previous.transcript != session.transcriptURL.flatMap(ArtifactStamp.init) {
            refreshLinkedFiles()
        }
    }

    private func endArtifactInspection(reset: Bool = false) {
        deliveryRequest?.operation.cancel()
        deliveryRequest = nil
        deliveryStamps.removeAll()
        if reset || inspectedSession != nil {
            deliveries.removeAll()
            artifactItems.removeAll()
            browser.resetPosition(.artifacts)
        }
        inspectedSession = nil
    }

    private func browseFiles(for session: Session) {
        endArtifactInspection(reset: true)
        inspectedSession = catalog?.applying(to: session) ?? session
        presentBrowser(.artifacts)
        refreshLinkedFiles()
    }

    private func topicUnavailable(for session: Session?, issue: String?) -> String? {
        if let issue { return issue }
        if filing { return "Updating topic…" }
        if selecting { return "Opening session…" }
        guard let session else { return "Select a session in the list and press ⌥⌘T to assign a topic." }
        if session.key.hasPrefix("codex:local-") {
            return "No Codex session ID yet. Assign the saved session from ⌘K."
        }
        return catalog == nil ? "Loading topics…" : nil
    }

    private func manageTopic(_ session: Session, anchor: NSView) {
        if let reason = topicUnavailable(for: session, issue: catalog?.discoveryIssue) {
            if showingPicker { picker.showFilingResult(reason) }
            else if browser.isHidden || browser.section != .topics { presentBrowser(.topics) }
            return
        }
        guard let catalog else { return }
        topicPopover?.close()
        let current = catalog.applying(to: session)
        let controller = TopicChooser(session: current, catalog: catalog, showCurrent: true)
        // The shortcut can open this chooser without the Topics pane, so the
        // folder policy must remain visible here while the user searches.
        if current.topic == nil {
            let hint = NSTextField(labelWithString: WorkspaceBrowser.TopicMode.moveHint)
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .secondaryLabelColor
            controller.list.addArrangedSubview(hint)
            let extraHeight = hint.fittingSize.height + controller.list.spacing
            controller.onResize = { [weak controller] size in
                controller?.preferredContentSize = NSSize(width: size.width, height: size.height + extraHeight)
            }
        }
        let popover = NSPopover()
        popover.behavior = .transient; popover.animates = false
        popover.contentViewController = controller
        topicPopover = popover
        controller.onCancel = { [weak popover] in popover?.close() }
        controller.list.onPick = { [weak self, weak popover] choice in
            guard let self, !self.filing, popover?.isShown == true else { return }
            popover?.close()
            if let topic = choice.topic, topic == current.topic {
                self.changeTopic(URL(fileURLWithPath: topic.folder, isDirectory: true))
                return
            }
            self.file(choice, session: current)
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        if controller.field.isHidden { controller.list.focus { [weak popover] in popover?.close() } }
        else { controller.view.window?.makeFirstResponder(controller.field) }
    }

    private func createStandaloneTopic(_ name: String) {
        guard !filing, !selecting, let catalog, catalog.discoveryIssue == nil, catalog.named(name) == nil else { return }
        let revision = generation
        filing = true
        populateTopics()
        engine.perform({ service, _ in try service.topicLibrary.create(name) }) { [weak self] result in
            guard let self else { return }
            self.filing = false
            self.populateTopics()
            switch result {
            case .success(let topic):
                if self.generation == revision, !self.browser.isHidden {
                    self.browser.clearTopicFilter(revealing: URL(fileURLWithPath: topic.folder, isDirectory: true))
                }
                self.reloadTopics()
            case .failure(let error):
                showError(error, window: self.window)
            }
        }
    }

    private func file(_ choice: PickerTopics.Choice, session: Session) {
        guard !filing else { return }
        filing = true
        populateTopics()
        engine.perform({ service, _ in try service.applyTopicChoice(choice, to: session) }) { [weak self] result in
            guard let self else { return }
            self.filing = false
            do {
                let updated = try result.get()
                self.onTopicChange?(session, updated)
                self.reflectTopics(updated, changed: session)
                if self.showingPicker {
                    self.picker.showFilingResult(updated.filingSummary(for: session))
                } else if self.displayedSession?.key == session.key, self.browser.section == .topics, !self.browser.isHidden {
                    self.browser.clearTopicFilter()
                    self.lastPane = .terminal
                    self.displayedSession?.terminal.focus()
                }
            } catch {
                self.populateTopics()
                showError(error, window: self.window)
            }
        }
    }

    func reflectTopics(_ catalog: TopicCatalog, changed session: Session) {
        catalogRevision += 1
        self.catalog = catalog
        history?.apply(catalog, to: session.key)
        populateTopics()
        updateChoices()
        if showingPicker { loadHistory() }
    }

    @objc private func browseSection(_ button: NSButton) {
        if let section = WorkspaceBrowser.Section(rawValue: button.tag) { toggleBrowser(section) }
    }

    @objc func toggleSidebar() { toggleBrowser(browser.section) }

    private func toggleBrowser(_ section: WorkspaceBrowser.Section) {
        if !browser.isHidden && browser.section == section { dismissBrowser() }
        else { openBrowser(section) }
    }

    private func openBrowser(_ section: WorkspaceBrowser.Section) {
        if section == .artifacts { showArtifactMenu() }
        else { presentBrowser(section) }
    }

    private func updateBrowserButtons() {
        header.updateBrowser(section: browser.isHidden ? nil : browser.section, topicPath: workspaceTopic?.folder,
                             topicHelp: browser.topicMode.help, document: document, visible: artifactVisible)
    }

    private func presentBrowser(_ section: WorkspaceBrowser.Section) {
        if browser.isHidden || !browser.hasFocus {
            if showingPicker && picker.hasFocus { browserReturnPane = .sessions }
            else if artifactVisible && containsFocus(artifactPane) { browserReturnPane = .document }
            else { browserReturnPane = .terminal }
        }
        if section != .artifacts { endArtifactInspection() }
        if section == .topics { reloadTopics() }
        browserCollapsed.isActive = false
        browserLeading.isActive = true
        browser.present(section)
        updateBrowserButtons()
    }

    private func dismissBrowser() {
        guard !browser.isHidden else { return }
        let restoreFocus = browser.hasFocus || window.firstResponder == nil || window.firstResponder === window
        endArtifactInspection()
        browser.isHidden = true
        updateBrowserButtons()
        browserLeading.isActive = false
        browserCollapsed.isActive = true
        window.contentView?.layoutSubtreeIfNeeded()
        if restoreFocus {
            switch browserReturnPane {
            case .sessions where showingPicker: picker.focus()
            case .document where artifactVisible: focusDocument()
            default: focusVisiblePane()
            }
        }
        browserReturnPane = nil
    }

    private func populateFiles() {
        updateNewSessionLabel(topic: workspaceTopic)
        header.artifact.fileURL = document
        header.artifact.title = document?.lastPathComponent ?? "Artifacts"
        let symbol = web == nil ? (document.map(WorkspaceControls.fileSymbol) ?? "doc") : "globe"
        header.artifact.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        updateBrowserButtons()
        updateFileEntries()
    }

    private func updateFileEntries() {
        var entries = [WorkspaceBrowser.Entry]()
        let base = inspectedFolder?.path ?? workspaceTopic?.folder ?? folder?.path
        let prefix = base.map { URL(fileURLWithPath: $0).standardizedFileURL.path + "/" }
        for item in artifactItems {
            let url = item.url
            let parent = url.deletingLastPathComponent().standardizedFileURL.path
            let path: String?
            if let prefix, parent + "/" == prefix { path = nil }
            else if let prefix, parent.hasPrefix(prefix) { path = String(parent.dropFirst(prefix.count)) }
            else { path = shortPath(parent) }
            let html = ["htm", "html"].contains(url.pathExtension.lowercased())
            let count = item.versions > 1 ? "\(item.versions) related files" : nil
            let detail = [count, path].compactMap { $0 }.joined(separator: " · ")
            let symbol = item.kept ? "pin.fill" : html ? "globe" : WorkspaceControls.fileSymbol(url)
            entries.append(.init(title: url.lastPathComponent, url: url, symbol: symbol,
                                 detail: detail.isEmpty ? nil : detail, searchOnly: item.searchOnly))
        }
        browser.update(.artifacts, entries: entries, selected: document)
    }

    private func closeWebDocument() {
        web?.stopWatching()
        web = nil
    }

    private func webDocument() -> ReportDocumentView {
        if let web { return web }
        let web = ReportDocumentView()
        web.review.canComment = documentPreview.canComment
        web.review.onComment = documentPreview.onComment
        web.onSelectArtifact = { [weak self] url in
            guard let self, let match = self.candidate(for: url) else { return false }
            self.recordOpen(match, owner: self.previewSession)
            self.showDocument(match, preview: self.previewSession)
            return true
        }
        self.web = web
        return web
    }

    private func selectDocument(_ url: URL) {
        guard let active else { return }
        sessions.remember(active, for: url)
        active.artifactVisible = true
    }

    private func showDocument(_ url: URL, source: Bool = false, restoring bookmark: TopicReadingHistory.Bookmark? = nil,
                              chosen: Bool = true, preview: Session? = nil) {
        cancelOutput()
        previewSession = preview
        if chosen && preview == nil { selectDocument(url) }
        let ext = url.pathExtension.lowercased()
        let html = ext == "html" || ext == "htm"
        let asText = (source && html) || !ArtifactDocumentPreview.supportedExtensions.contains(ext)
        if document == url, showingSource == asText, !artifactPane.subviews.isEmpty {
            setArtifactVisible(true); populateFiles(); updateChoices(); return
        }
        if document != url { cancelLaunch(returnToChooser: true) }
        showingSource = asText
        document = url; window.title = url.lastPathComponent
        let isHTML = html && !asText
        let view: NSView = isHTML ? webDocument() : documentPreview
        if view.superview !== artifactPane {
            artifactPane.subviews.forEach { $0.removeFromSuperview() }
            view.frame = artifactPane.bounds; view.autoresizingMask = [.width, .height]; artifactPane.addSubview(view)
        }
        if let web = view as? ReportDocumentView {
            documentPreview.clear()
            web.pageZoom = artifactZoom
            web.show(url: url)
        } else {
            closeWebDocument()
            documentPreview.setZoom(artifactZoom)
            if parkedReader?.file != url || parkedReader?.source != asText || documentPreview.reader == nil {
                documentPreview.show(url, asText: asText, restoring: bookmark)
            }
            refreshMarkers()
        }
        parkedReader = nil
        setArtifactVisible(true)
        populateFiles(); searchHistory(); updateChoices()
    }
    private func resetDocument(keepSelection: Bool = false) {
        cancelOutput()
        if keepSelection, let document, documentPreview.reader != nil {
            parkedReader = (document, showingSource)
        } else {
            parkedReader = nil
            documentPreview.clear()
        }
        document = nil
        previewSession = nil
        closeWebDocument()
        artifactPane.subviews.forEach { $0.removeFromSuperview() }
        setArtifactVisible(false)
        populateFiles()
    }

    @objc private func clearDocument() {
        guard document != nil, !selecting else { return }
        changeFile(nil)
    }

    private func changeFile(_ url: URL?) {
        if let url {
            let selected = candidate(for: url) ?? url
            if !inspectingOtherSession && !candidates.contains(selected) { candidates.append(selected) }
            // Looking at a different conversation's outputs must not claim
            // them for the terminal that happens to be next to the preview.
            recordOpen(selected, owner: inspectedSession)
            showDocument(selected, preview: inspectingOtherSession ? inspectedSession : nil)
            lastPane = .artifact
        } else {
            cancelLaunch(returnToChooser: true); search.stop()
            if let active, !temporaryPreview {
                sessions.clearReport(active)
                sessionHistory.remember(nil, for: active)
            }
            if let topic = workspaceTopic, !temporaryPreview { readingHistory.clear(in: topic.folder) }
            resetDocument()
            if displayedSession == nil && !showingPicker { showChooser(); loadHistory() }
            populateFiles(); updateChoices()
        }
    }

    private func loadHistory() {
        lastHistoryRead = Date()
        let revision = generation
        engine.loadReportHistory { [weak self] result in
            guard let self, self.generation == revision else { return }
            switch result {
            case .success(let snapshot):
                self.applyHistory(snapshot)
            case .failure(let error):
                self.picker.showError(error.localizedDescription)
            }
        }
    }

    func applyHistory(_ snapshot: HistorySnapshot) {
        history = WorkspaceSessionCatalog(snapshot)
        refreshLinkedFiles()
        searchHistory()
        refreshActivity()
    }

    private func searchHistory() {
        guard showingPicker, window.isOnActiveSpace, let history else { return }
        searchPaused = false
        guard !picker.query.isEmpty || (!picker.allSessions && document != nil) else { search.stop(); return }
        let folder = self.folder?.path
        let prioritized = history.sessions.filter { $0.cwd == folder }
        search.search(prioritized + history.sessions.filter { $0.cwd != folder }, delay: 0)
    }

    private func install(_ terminal: ReportEmbeddedTerminal, reveal: Bool = true) {
        reviewPopover?.close()
        let list = showingPicker && (keepSessionsOpen || (!reveal && !artifactVisible))
        sidebar.show(terminal: terminal, chooser: list ? picker.view : nil, terminalVisible: reveal)
        if showingPicker { searchHistory() }
        documentPreview.reader?.updateCommentButton()
        refreshMarkers()
    }

    private func showChooser(focus: Bool = true, keepOpen: Bool = false) {
        reviewPopover?.close()
        if !showingPicker { keepSessionsOpen = keepOpen }
        active?.terminal.timeline.hide()
        sidebar.show(terminal: active?.terminal, chooser: picker.view, terminalVisible: displayedSession != nil)
        documentPreview.reader?.updateCommentButton()
        refreshMarkers()
        populateTopics()
        picker.showError(nil)
        picker.reset(updatingRows: true)
        searchHistory()
        updateChoices()
        if focus { picker.focus() }
    }

    /// Only route the global picker shortcut into the workspace that owns
    /// keyboard focus. Other apps and Spaces keep the standalone launcher.
    func presentSessionPicker(repeatedHotkey: Bool) -> Bool {
        guard active != nil, window.isKeyWindow, window.isVisible, !window.isMiniaturized,
              window.isOnActiveSpace, window.attachedSheet == nil,
              reviewPopover?.isShown != true, topicPopover?.isShown != true else { return false }
        guard !selecting else { return true }
        if showingPicker {
            if repeatedHotkey && picker.hasFocus { newSessionHere() }
            else { picker.focus() }
        } else {
            picker.useAllSessionsScope()
            openSessions(keepOpen: false)
        }
        return true
    }

    private func containsFocus(_ view: NSView) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === view || responder.isDescendant(of: view)
    }

    private func focusVisiblePane() {
        if let item = displayedSession {
            lastPane = .terminal
            item.terminal.focus()
        } else if showingPicker {
            picker.focus()
        } else if artifactVisible {
            focusDocument()
        }
    }

    private func focusDocument() {
        lastPane = .artifact
        if let web { window.makeFirstResponder(web) }
        else if let reader = documentPreview.reader { reader.focusText() }
        else { window.makeFirstResponder(nil) }
    }

    private func paneVisible(_ pane: WorkspacePane) -> Bool {
        switch pane {
        case .sidebar: return !browser.isHidden
        case .document: return artifactVisible
        case .terminal: return sidebar.showsTerminal
        case .sessions: return showingPicker
        }
    }

    private func disabledReason(_ pane: WorkspacePane) -> String? {
        guard pane != .sidebar else { return nil }
        if selecting { return "Opening a session…" }
        if pane == .document { return document == nil ? "Choose an artifact to preview" : nil }
        if pane == .terminal && active == nil { return "Choose a session to show its terminal" }
        if paneVisible(pane) && !WorkspacePane.allCases.contains(where: {
            $0 != pane && $0 != .sidebar && paneVisible($0)
        }) { return "Show another pane before hiding " + pane.title }
        return nil
    }

    private func updateSessionButton() {
        let status = active.map { item in
            ReportSessionPicker.Status(status: item.metadata?.status ?? "unknown", finished: sessions.finished.contains(item.key),
                                       hasDraft: item.hasDraft)
        }
        header.previewToggle.isEnabled = !selecting
        header.updateSession(title: active?.title, status: status, open: showingPicker,
                             starting: selecting, canHide: disabledReason(.sessions) == nil)
    }

    @objc func toggleTerminal() {
        guard disabledReason(.terminal) == nil, let active else { return }
        let reveal = !sidebar.showsTerminal
        let moveFocus = reveal || containsFocus(active.terminal) || containsFocus(footer)
        if !reveal {
            active.terminal.timeline.hide()
            reviewPopover?.close()
        }
        sidebar.show(terminal: active.terminal, chooser: showingPicker ? picker.view : nil, terminalVisible: reveal)
        documentPreview.reader?.updateCommentButton()
        refreshMarkers()
        populateTopics()
        updateChoices()
        if reveal {
            sessions.history?.focused(active.key)
            active.terminal.timeline.refreshLog()
        }
        if moveFocus { focusVisiblePane() }
        sessions.changed()
    }

    private func openSessions(keepOpen: Bool) {
        showChooser(keepOpen: keepOpen)
        if history == nil || Date().timeIntervalSince(lastHistoryRead) > 10 { loadHistory() }
    }

    @objc func toggleChooser() {
        guard !selecting else { return }
        // The last main pane must stay visible. Make its label useful for search.
        guard disabledReason(.sessions) == nil else { picker.focus(); return }
        guard showingPicker else { openSessions(keepOpen: true); return }
        let moveFocus = picker.hasFocus || window.firstResponder === window
        keepSessionsOpen = false
        search.stop()
        sidebar.show(terminal: active?.terminal, terminalVisible: displayedSession != nil)
        updateChoices()
        if moveFocus { focusVisiblePane() }
    }

    private func configureHeaderMenus() {
        func menu(_ commands: [(String, Selector)?]) -> NSMenu {
            let menu = NSMenu()
            for command in commands {
                guard let (title, action) = command else { menu.addItem(.separator()); continue }
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            return menu
        }
        header.topic.menu = menu([
            ("Show Files", #selector(toggleFiles)), ("Manage Topic…", #selector(manageCurrentTopic))
        ])
        header.artifact.menu = menu([
            ("Show Document", #selector(toggleArtifact)), ("Show HTML Source", #selector(changeHTMLFormat)),
            ("Open File…", #selector(browseArtifact)), ("Clear Document", #selector(clearDocument))
        ])
        header.session.menu = menu([
            ("Show Terminal", #selector(toggleTerminal)), ("New Session", #selector(newSessionHere)),
            ("Reopen Closed Session", #selector(reopenLastSession)), nil,
            ("End Session…", #selector(endSession))
        ])
    }

    @objc private func sessionsChanged(_ notification: Notification) {
        if notification.object as? ReportSessionStore === sessions, showingPicker { refreshActivity() }
    }

    func draftChanged() {
        updateSessionButton()
        if showingPicker { refreshActivity() }
    }

    func refreshActivity() {
        guard showingPicker else { updateChoices(); return }
        picker.refreshWhenIdle { [weak self] in self?.updateChoices() }
    }

    private func updateChoices() {
        guard let folder = folder?.path else { return }
        updateSessionButton()
        updateFooter()
        guard showingPicker else { return }
        let topic = workspaceTopic
        picker.filters.topicScope = topic != nil && !picker.allSessions
        let remembered = document.flatMap { sessions.remembered(for: $0) }
        let originKey = document.flatMap { origins[$0] }
        let path = document?.path
        let choices = (history ?? .empty).choices(folder: folder, topic: topic, allSessions: picker.allSessions,
            remembered: remembered, origin: originKey, active: active?.key,
            embeddedKeys: Set(sessions.running.map(\.key)), externalKeys: sessions.externalKeys) { session in
            path.flatMap { search.reference(for: session, path: $0, name: nil) }
        }
        let warning = history?.issues.isEmpty == false || search.failed > 0 ? "Some conversations couldn’t be searched." : nil
        picker.embeddedMetadata = Dictionary(uniqueKeysWithValues: sessions.running.compactMap { item in
            (choices.embedded[item.key] ?? item.metadata ?? item.target.session).map { record in
                var resolved = catalog?.applying(to: record) ?? record
                if let activity = item.metadata { resolved.status = activity.status; resolved.mtime = max(resolved.mtime, activity.mtime) }
                return (item.key, resolved)
            }
        })
        let embedded = sessions.running.filter { item in
            picker.allSessions || choices.relatedKeys.contains(item.key) || item.report.map(candidates.contains) == true ||
                (topic == nil ? item.folder == folder : picker.embeddedMetadata[item.key]?.topic == topic)
        }.map { ($0.key, $0.title, picker.embeddedMetadata[$0.key]?.cwd ?? $0.folder, $0.provider, $0.owner != nil && $0.owner !== self) }
        picker.finished = sessions.finished
        picker.installedProviders = history?.installedProviders
        picker.update(open: choices.open, saved: choices.saved, active: active?.key, remembered: remembered,
                      searching: history == nil || search.searching, selecting: selecting, warning: warning, embedded: embedded,
                      drafts: sessions.draftKeys, fileActions: choices.fileActions)
    }

    func choose(_ key: String) {
        guard !selecting, folder != nil else { return }
        if let item = sessions.session(key) {
            display(item, related: !picker.allSessions)
            return
        }
        if key == "new" {
            launch(.new(newSessionStart(topic: workspaceTopic)))
        } else if let session = history?.session(for: key) {
            // Foreground Claude clients cannot be attached. Ask the same
            // verified focus path as Option-Space before offering a /bg handoff.
            let needsOwner = session.provider == .claude && session.live?.kind == "interactive"
            select(.resume(session), attachHere: !needsOwner)
        } else {
            picker.showError("That session ended. Choose another session.")
            loadHistory()
        }
    }

    private func select(_ action: WorkspaceLaunch, attachHere: Bool) {
        let document = self.document
        if case .resume(let session) = action, session.isLarge {
            let alert = NSAlert()
            alert.messageText = "Resume a large session?"
            alert.informativeText = "This conversation has \(session.turns) prompts. Resuming includes the saved conversation in future prompts."
            alert.addButton(withTitle: "Resume"); alert.addButton(withTitle: "Cancel")
            let revision = generation
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, self.generation == revision, self.document == document else { return }
                if response == .alertFirstButtonReturn { self.launch(action, attachHere: attachHere) }
                else if self.history == nil { self.loadHistory() }
            }
        } else { launch(action, attachHere: attachHere) }
    }

    private func cancelLaunch(returnToChooser: Bool = false) {
        guard let pendingLaunch else { return }
        pendingLaunch.request.cancel()
        sessions.cancel(pendingLaunch.key)
        self.pendingLaunch = nil
        if active == nil { sidebar.removeTerminal() }
        if returnToChooser {
            if !showingPicker { showChooser(); loadHistory() }
            else { updateChoices(); picker.focus() }
        }
    }

    private func launch(_ action: WorkspaceLaunch, attachHere: Bool = true, direct: Bool = false) {
        cancelOutput()
        let document: URL?
        switch action {
        case .resume(let session):
            let record = catalog?.applying(to: session) ?? session
            document = sessionPlace(for: record, item: nil, related: !direct && !picker.allSessions)
                .flatMap { $0.visible ? $0.document : nil }
        case .new(let start):
            // Starting a new chat from a visible document intentionally continues that work.
            // A hidden pane or an unrelated Shift-Return directory supplies no file context.
            let sameTopic: Bool
            if case .fresh(let target) = start {
                sameTopic = (catalog?.applying(to: target) ?? target).topic == workspaceTopic
            } else { sameTopic = true }
            if sameTopic, let directory = start.directory, let current = self.document, artifactVisible,
               physicalPath(current.path).hasPrefix(physicalPath(directory.path) + "/") {
                document = current
            } else { document = nil }
        }
        let key = action.session?.key ?? "report:" + UUID().uuidString
        guard sessions.reserve(key) else {
            if !showingPicker { showChooser(); loadHistory() }
            picker.showError("This conversation is already opening.")
            return
        }
        let request = Operation()
        pendingLaunch = (key, request)
        // Mount the actual destination pane before the provider round trip.
        // The previous PTY stays in the store and cannot receive new input.
        let terminal = ReportEmbeddedTerminal()
        if action.session == nil || direct {
            search.stop()
            if active != nil || self.document != nil { rememberVisit() }
            releaseSession()
            terminal.wantsLayer = true
            terminal.layer?.backgroundColor = (sessions.backgroundColor ?? ReportEmbeddedTerminal.defaultBackground).cgColor
            terminal.setZoom(terminalZoom)
            install(terminal)
        }
        updateChoices()
        let settings = picker.filters.settings
        engine.perform({ service, env in
            try action.prepare(document: document, attachHere: attachHere, settings: settings,
                               service: service, environment: env, request: request)
        }) { [weak self, sessions] result in
            // Releasing and re-reserving the same key can happen while a
            // slow provider check is returning. Only its request can commit.
            guard let self, !sessions.terminating, self.pendingLaunch?.request === request else { return }
            self.pendingLaunch = nil
            defer { sessions.cancel(key) }
            do {
                guard let launch = try result.get() else {
                    if self.active == nil { self.sidebar.removeTerminal() }
                    if !self.showingPicker { self.showChooser(focus: false) }
                    self.loadHistory(); self.updateChoices(); return
                }
                if launch.key != key, !sessions.reserve(launch.key) {
                    throw CCSError.message("This conversation is already open in CCS.")
                }
                let item = ReportRunningSession(launch: launch, report: nil, terminal: terminal)
                item.metadata = action.session
                if terminal.superview == nil {
                    terminal.frame = self.sidebar.bounds.divided(atDistance: SessionFooter.height, from: .minYEdge).remainder
                }
                try sessions.start(item, command: "exec " + launch.command, environment: launch.environment)
                if case .new(.dated) = action, settings.cleanup { item.scheduleCleanup(environment: launch.environment) }
                self.display(item, opening: action.session == nil ? document : nil,
                             related: action.session != nil && !direct && !self.picker.allSessions,
                             startingNew: action.session == nil)
            } catch {
                if self.active == nil { self.sidebar.removeTerminal() }
                if !self.showingPicker { self.showChooser() }
                if self.history == nil { self.loadHistory() }
                self.updateChoices()
                self.picker.showError(error.localizedDescription)
                self.picker.focus()
            }
        }
    }

    func focusEmbedded(_ item: ReportRunningSession) {
        cancelLaunch()
        bringForward()
        display(item)
    }

    private func record(for item: ReportRunningSession) -> Session? {
        guard var record = history?.session(for: item.key) ?? item.target.session else { return nil }
        if let latest = item.metadata {
            record.mtime = max(record.mtime, latest.mtime)
            if let path = latest.transcriptURL { record.transcriptURL = path }
        }
        return catalog?.applying(to: record) ?? record
    }

    private func sessionPlace(for session: Session, item: ReportRunningSession?, related: Bool) -> TopicReadingHistory.Place? {
        let saved = sessionHistory.entry(for: session)
        if let saved, saved.place == nil { return nil }
        if let place = saved?.place, SessionReadingHistory.permits(place.document, for: session, catalog: catalog) {
            return place
        }
        if let url = item?.report, SessionReadingHistory.permits(url, for: session, catalog: catalog) {
            return .init(document: url, source: false, visible: item?.artifactVisible ?? true)
        }
        // A file opened from a specific session is an explicit link. Ordinary
        // search hits can be mere mentions and never supply launch context.
        if related, let place = currentPlace, place.visible, workspaceTopic == session.topic,
           origins[place.document] == session.key, ArtifactIndex.isAutomaticCandidate(place.document),
           SessionReadingHistory.permits(place.document, for: session, catalog: catalog) { return place }
        return nil
    }

    private func cancelOutput() {
        outputRequest?.cancel()
        outputRequest = nil
    }

    private func findOutput(for item: ReportRunningSession, session: Session, related: URL?) {
        guard !item.key.hasPrefix("codex:local-"), item.artifactVisible else { return }
        if let saved = sessionHistory.entry(for: session), saved.place?.visible != true { return }
        let request = Operation()
        outputRequest = request
        engine.loadDeliveries(session, requireWrite: true, operation: request) { [weak self, weak item] result in
            guard let self, self.outputRequest === request, let item, self.active === item else { return }
            self.outputRequest = nil
            guard let files = try? result.get(), self.document == nil, !self.selecting,
                  let record = self.record(for: item) else { return }
            let scope = self.scope(for: nil)
            let allowed = files.filter { !self.artifacts.isRemoved($0, scope: scope) }
            guard let url = allowed.first(where: { $0.standardizedFileURL.path == related?.standardizedFileURL.path }) ?? allowed.first,
                  SessionReadingHistory.permits(url, for: record, catalog: self.catalog) else { return }
            if self.candidate(for: url) == nil { self.candidates.append(url) }
            if self.inspectedSession == nil && self.deliveries.isEmpty {
                self.deliveries = allowed.map { WorkspaceArtifacts.Link(url: $0, session: record.key, date: record.mtime) }
                self.rebuildArtifacts()
            }
            let pane = self.lastPane
            self.showDocument(url, chosen: false)
            self.lastPane = pane
        }
    }

    private func switchContext(to session: Session) {
        let directory = URL(fileURLWithPath: session.cwd, isDirectory: true)
        let changed = scratch || folder?.path != directory.path || workspaceTopic != session.topic
        guard changed else { return }
        generation += 1
        search.stop()
        folder = directory
        sharedRoot = nil
        scratch = false
        if session.topic == nil { initialFolder = directory }
        candidates = []; origins = [:]
        browser.setFileRoot(directory)
        let revision = generation
        ArtifactService.shared.load(folder: directory.path) { [weak self] snapshot in
            guard let self, self.generation == revision else { return }
            for file in snapshot.files where Self.supported(file.url) && !self.candidates.contains(file.url) {
                self.candidates.append(file.url)
            }
            self.populateFiles()
        }
        if catalog == nil { reloadTopics() }
        if showingPicker && history == nil { loadHistory() }
    }

    private func display(_ item: ReportRunningSession, reveal: Bool = true, opening: URL? = nil,
                         related: Bool = false, startingNew: Bool = false) {
        if let previous = item.owner, previous !== self {
            previous.releaseSession()
            previous.showChooser(focus: false)
            if previous.history == nil { previous.loadHistory() }
        }
        if active !== item, let session = record(for: item) {
            let place = sessionPlace(for: session, item: item, related: related)
            let sameFolder = folder?.path == session.cwd && workspaceTopic == session.topic
            let relatedFile = related && artifactVisible && workspaceTopic == session.topic ? document : nil
            if !startingNew && (active != nil || document != nil) { rememberVisit() }
            // Look up both topics before detaching the outgoing session.
            switchContext(to: session)
            releaseSession(replacing: true)
            active = item; item.owner = self
            item.terminal.onBrowsingDirectoryChange = { [weak self, weak item] in
                guard let self, let item, self.active === item else { return }
                self.updateFileRoot(item, resolved: self.record(for: item))
            }
            if let opening {
                if candidate(for: opening) == nil { candidates.append(opening) }
                showDocument(opening, source: startingNew && showingSource)
            } else if let place {
                if candidate(for: place.document) == nil { candidates.append(place.document) }
                let explicit = item.report == place.document || sessionHistory.entry(for: session)?.place?.document == place.document
                showDocument(place.document, source: place.source, restoring: place.bookmark, chosen: explicit)
                if !place.visible { setArtifactVisible(false); item.artifactVisible = false }
            } else {
                resetDocument(keepSelection: sameFolder)
                if !startingNew { findOutput(for: item, session: session, related: relatedFile) }
            }
        }
        if reveal { sessions.history?.focused(item.key) }
        if !divider.reportVisible { window.title = item.title }
        if !keepSessionsOpen || !showingPicker { search.stop() }
        item.terminal.setZoom(terminalZoom)
        install(item.terminal, reveal: reveal)
        populateTopics()
        updateChoices()
        focusVisiblePane()
        sessions.changed()
    }

    private var canAddComment: Bool {
        artifactVisible && (web?.review.canBegin == true || documentPreview.reader?.canBeginComment == true)
    }
    private var canReviewComments: Bool { displayedSession?.notes.notes.isEmpty == false }

    @objc func addComment() {
        guard canAddComment else { return }
        if let web { web.review.begin() }
        else { _ = documentPreview.reader?.beginComment() }
    }
    @objc func reviewComments() { if canReviewComments { showComments(nil, anchor: footer.comments) } }

    private func refreshMarkers() {
        web?.review.updateButton()
        let notes = displayedSession?.notes.notes ?? []
        documentPreview.reader?.setComments(notes.map(\.selection), excluded: Set(notes.indices.filter { !notes[$0].included }))
    }

    private func showComments(_ selection: ReviewSelection?, anchor: NSView, index: Int? = nil) {
        guard let item = active else {
            showError(CCSError.message("Start or select a session to attach comments to its next prompt."), window: window)
            return
        }
        reviewPopover?.close()
        let controller = ReviewNotesPanel(notes: item.notes, selection: selection)
        controller.highlightedIndex = index
        controller.onNavigate = { [weak self, weak item] note in
            guard let self, let item, self.displayedSession === item else { return }
            if !self.candidates.contains(note.url) { self.candidates.append(note.url) }
            self.showDocument(note.url, source: note.htmlRange == nil)
            self.lastPane = .artifact
            self.web?.review.navigate(to: note)
            self.documentPreview.reader?.navigate(to: note)
        }
        controller.onChange = { [weak self] in
            guard let self else { return }
            self.refreshMarkers()
            self.updateFooter()
            if let selection {
                self.recordOpen(selection.url, owner: self.previewSession, reviewed: true)
                self.web?.review.finish()
                if self.displayedSession == nil { self.toggleTerminal() }
                self.documentPreview.reader?.finishComment()
                self.lastPane = .terminal
                self.displayedSession?.terminal.focus()
            }
        }
        let popover = NSPopover()
        controller.onDismiss = { [weak popover] in popover?.performClose(nil) }
        popover.animates = false
        popover.behavior = .transient
        popover.contentViewController = controller
        reviewPopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: selection == nil ? .maxY : .minY)
    }

    func updateFooter() {
        guard let item = displayedSession else { return }
        let record = item.metadata?.transcriptURL != nil ? item.metadata : history?.session(for: item.key)
        // Activity updates may omit runtime-only transcript metadata.
        if record?.transcriptURL != nil { item.terminal.timeline.session = record }
        footer.display(item, record: record ?? item.metadata)
    }

    private enum CloseAction: String {
        case launch = "Cancel Launch"
        case sidebar = "Hide Sidebar"
        case document = "Hide Document"
        case sessions = "Hide Sessions"
        case terminal = "End Session"
        case workspace = "Close Workspace"
    }

    private var closeAction: CloseAction {
        if selecting { return .launch }
        if !browser.isHidden && browser.hasFocus { return .sidebar }
        if showingPicker && picker.hasFocus && disabledReason(.sessions) == nil { return .sessions }
        if artifactVisible && containsFocus(artifactPane) && disabledReason(.document) == nil { return .document }
        if let item = displayedSession, containsFocus(item.terminal) { return .terminal }
        return .workspace
    }

    @objc func closeSessionOrWorkspace() {
        switch closeAction {
        case .launch: cancelLaunch(returnToChooser: true)
        case .sidebar: dismissBrowser()
        case .document: toggleArtifact()
        case .sessions: toggleChooser()
        case .workspace: window.performClose(nil)
        case .terminal:
            guard let item = displayedSession else { return }
            if item.notes.notes.isEmpty, !item.terminal.mayHaveDraft, SessionActivity(status: item.metadata?.status ?? "unknown") == .ready {
                sessions.close(item)
            } else { endSession() }
        }
    }

    @objc private func endSession() {
        guard let item = active, !selecting else { return }
        let alert = NSAlert()
        alert.messageText = "End “" + item.title + "”?"
        alert.informativeText = "Closing this terminal may interrupt work or discard unsent input. Saved conversation history stays available."
        if !item.notes.notes.isEmpty {
            alert.informativeText += item.notes.isSavedLocally
                ? " Saved comments will reopen unchecked." : " Unsent review comments may be lost."
        }
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "End Session").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self, weak item] answer in
            guard let self, let item, answer == .alertSecondButtonReturn, self.active === item else { return }
            self.sessions.close(item)
        }
    }

    private func releaseSession(replacing: Bool = false) {
        cancelOutput()
        endArtifactInspection(reset: true)
        browser.resetNavigation()
        reviewPopover?.close(); reviewPopover = nil
        if let active {
            if let place = currentPlace, active.report == place.document { sessionHistory.remember(place, for: active) }
            // The replacement is installed in one layout pass so the list
            // and its document never expand between two terminal selections.
            if !replacing { sidebar.removeTerminal() }
            active.terminal.onBrowsingDirectoryChange = nil
            active.owner = nil
            self.active = nil
        }
    }

    func sessionEnded(_ item: ReportRunningSession, status: Int32) {
        guard active === item, isOpen else { return }
        let wasVisible = displayedSession === item
        releaseSession()
        populateTopics()
        if !showingPicker && (wasVisible || !artifactVisible) { showChooser(focus: window.isKeyWindow) }
        else { updateChoices() }
        if !artifactVisible { window.title = "Workspace" }
        if status != 0 && wasVisible { picker.showError("“" + item.title + "” ended with status \(status).") }
        loadHistory()
    }

    private func refresh() {
        guard isOpen, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace else {
            if !searchPaused { search.stop(); searchPaused = true }
            return
        }
        // AppKit can finish a Space change before it reports final visibility.
        if inFullScreen && refreshPanel?.isVisible != true { updateRefresh() }
        updateFooter()
        checkCurrentDeliveries()
        if searchPaused && showingPicker { searchHistory(); updateChoices() }
        if let item = displayedSession, item.metadata?.transcriptURL == nil,
           history?.session(for: item.key)?.transcriptURL == nil,
           Date().timeIntervalSince(lastHistoryRead) > 30 { loadHistory() }
        if showingPicker && picker.allSessions && !selecting && Date().timeIntervalSince(lastHistoryRead) > 15 { loadHistory() }
        if artifactVisible {
            web?.refreshIfChanged()
            documentPreview.checkForChanges()
        }
    }

    @objc private func refreshEnvironmentChanged(_ notification: Notification) { updateRefresh() }

    private func updateRefresh() {
        guard inFullScreen, NSApp.isActive, window.isKeyWindow, window.isVisible,
              window.occlusionState.contains(.visible), window.isOnActiveSpace,
              let screen = window.screen, screen.maximumFramesPerSecond > 60,
              screen.minimumRefreshInterval < screen.maximumRefreshInterval else {
            stopRefresh()
            return
        }
        if refreshPanel == nil { refreshPanel = FullScreenRefreshPanel() }
        refreshPanel?.start(on: screen)
    }

    private func stopRefresh() {
        refreshPanel?.stop()
        refreshPanel = nil
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        inFullScreen = true
        header.layoutTitlebar(fullScreen: true)
        DispatchQueue.main.async { [weak self] in self?.updateRefresh() }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        inFullScreen = false
        header.layoutTitlebar(fullScreen: false)
        stopRefresh()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        inFullScreen = true
        header.layoutTitlebar(fullScreen: true)
        updateRefresh()
    }

    func windowDidChangeScreen(_ notification: Notification) { updateRefresh() }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateRefresh() }

    func windowDidResignKey(_ notification: Notification) {
        stopRefresh()
        displayedSession?.terminal.timeline.hide()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        updateRefresh()
        guard isOpen else { return }
        focusPrompt()
        if let item = displayedSession { sessions.history?.focused(item.key) }
        if Date().timeIntervalSince(lastHistoryRead) > 15 {
            reloadTopics()
            if showingPicker && !selecting { loadHistory() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        pendingFocus?.cancel()
        pendingFocus = nil
        inFullScreen = false
        header.layoutTitlebar(fullScreen: false)
        stopRefresh()
        dismissBrowser()
        guard isOpen else { return }
        saveReadingPosition()
        keepSessionsOpen = false
        generation += 1
        cancelLaunch()
        timer?.invalidate(); timer = nil
        search.stop(); documentPreview.clear(); closeWebDocument(); parkedReader = nil
        folder = nil; document = nil
        releaseSession()
        sessions.changed()
        onClose?()
    }

    @discardableResult
    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool {
        if isOpen { window.close() }
        return sessions.stopAll(completion: completion)
    }
}

extension ReportDesk: NSMenuItemValidation {
    @objc func toggleTimeline() { displayedSession?.terminal.timeline.toggleLog() }
    @objc func toggleFiles() { toggleBrowser(.files) }
    @objc func manageCurrentTopic() {
        guard let session = displayedSession?.target.session else { return }
        manageTopic(session, anchor: header.topic)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let pane = WorkspacePane.allCases.first(where: { $0.action == item.action }) {
            item.title = (paneVisible(pane) ? "Hide " : "Show ") + pane.title
            return isOpen && disabledReason(pane) == nil
        }
        switch item.action {
        case #selector(closeSessionOrWorkspace):
            item.title = closeAction.rawValue
        case #selector(clearDocument): return document != nil && !selecting
        case #selector(changeHTMLFormat):
            item.title = showingSource && canSwitchHTML ? "Show HTML Preview" : "Show HTML Source"
            return canSwitchHTML
        case #selector(newSessionHere), #selector(reopenLastSession): return isOpen && !selecting
        case #selector(endSession): return active != nil && !selecting
        case #selector(addComment): return canAddComment
        case #selector(reviewComments): return canReviewComments
        case #selector(toggleTimeline):
            item.title = displayedSession?.terminal.timeline.logVisible == true ? "Hide Timeline" : "Show Timeline"
            return displayedSession != nil
        case #selector(manageCurrentTopic):
            return displayedSession != nil && !filing
        case #selector(toggleFiles):
            item.title = !browser.isHidden && browser.section == .files ? "Hide Files" : "Show Files"
        default: break
        }
        return isOpen
    }
}
