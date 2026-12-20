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

/// Both panes belong to one ordinary AppKit window. Spaces, full screen,
/// window tiling, minimization and display changes are all handled by macOS.
final class ReportDesk: NSObject, NSWindowDelegate {
    private var inFullScreen = false
    private var refreshPanel: FullScreenRefreshPanel?
    private let engine: Engine
    private let search: ReportSearch
    private let defaults: UserDefaults
    private let window = ReportWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
    private var web: ReportDocumentView?
    private let artifactPane = NSView()
    private let documentPreview = ArtifactDocumentPreview()
    private let visibility = PlainButton()
    private let files = PlainButton()
    private let create = PlainButton()
    private let sessionButton = PlainButton()
    private let closePicker = PlainButton()
    let header = NSStackView()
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
    private var fileRequest: UUID?
    private var keyMonitor: Any?
    private var active: ReportRunningSession?
    private var showingPicker: Bool { picker.view.superview === sidebar }
    private var origins = [URL: String]()
    private var folder: URL?
    private var document: URL?
    private var candidates = [URL]()
    private let linkedSearch = ArtifactSearch()
    private var linkedFiles = [URL]()
    private var linkedTopic: SessionTopic?
    private var artifactURLs: [URL] {
        guard !linkedFiles.isEmpty else { return candidates }
        var known = Set(candidates.map(\.path))
        return candidates + linkedFiles.filter { known.insert($0.path).inserted }
    }
    private var history: WorkspaceSessionCatalog?
    private var timer: Timer?
    private var generation = 0
    private var lastHistoryRead = Date.distantPast
    private var pendingLaunch: (key: String, request: Operation)?
    private var selecting: Bool { pendingLaunch != nil }
    private var searchPaused = false
    private var lastChoice: [String: String] {
        defaults.dictionary(forKey: "reportDeskSessions") as? [String: String] ?? [:]
    }
    var sessions: ReportSessionStore
    private let topics = PlainButton()
    private let rail = WorkspaceRail()
    private var reviewPopover: NSPopover?
    private var showingSource = false
    private let browser = WorkspaceBrowser()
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
    private var visited = [String: (document: URL?, session: String?, visible: Bool)]()
    private var workspacePath: String? { workspaceTopic?.folder ?? folder.map { physicalPath($0.path) } }
    private var workspaceTopic: SessionTopic? {
        // Linked conversations can live in a shared folder outside the topic.
        if let record = active?.target.session {
            if let catalog {
                if let assigned = catalog.topic(for: record) { return assigned }
                // A terminal from All sessions can be attached beside a
                // different topic's document without changing that workspace.
                if record.cwd == folder?.path { return nil }
            } else if let assigned = record.topic { return assigned }
        }
        guard !scratch, let path = folder.map({ physicalPath($0.path) }) else { return nil }
        return catalog?.topics.first { $0.folder == sharedRoot } ??
            catalog?.topics.first { path == $0.folder || path.hasPrefix($0.folder + "/") }
    }
    var onClose: (() -> Void)?
    private(set) var lastFocused = ContinuousClock.now
    var isOpen: Bool { folder != nil }
    var displayedSession: ReportRunningSession? { active?.terminal.isHidden == true ? nil : active }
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
        window.onPointerMove = { [weak self] point in
            self?.displayedSession?.terminal.timeline.pointerMoved(to: point)
        }
        window.tabbingMode = .disallowed; window.collectionBehavior = [.fullScreenPrimary]
        window.contentMinSize = NSSize(width: 650, height: 320)
        sidebar.onHideFocusedTerminal = { [weak self] in self?.picker.focus() }
        picker.onChangeScope = { [weak self] in
            guard let self else { return }
            if self.picker.allSessions {
                self.searchHistory()
                if Date().timeIntervalSince(self.lastHistoryRead) > 10 { self.loadHistory() }
            } else { self.searchHistory() }
            self.updateChoices()
        }
        documentPreview.canComment = { [weak self] in self?.displayedSession != nil }
        documentPreview.onComment = { [weak self] selection, anchor in
            self?.showComments(selection, anchor: anchor)
        }
        documentPreview.onMarker = { [weak self] index in
            guard let self, self.displayedSession != nil else { return }
            self.showComments(nil, anchor: self.footer.comments, index: index)
        }
        footer.comments.target = self
        footer.comments.action = #selector(reviewComments)
        footer.close.target = self
        footer.close.action = #selector(closeSessionOrWorkspace)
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
            if let active = self.active { self.display(active) }
            else { self.window.performClose(nil) }
        }
        documentPreview.onLocalLink = { [weak self] url in
            guard let self, let folder = self.workspacePath, Self.supported(url) else { return false }
            let within = physicalPath(url.path).hasPrefix(folder + "/")
            guard within || self.candidate(for: url) != nil else { return false }
            let selected = self.candidate(for: url) ?? url
            if !self.candidates.contains(selected) { self.candidates.append(selected) }
            self.showDocument(selected)
            return true
        }
        for button in [sessionButton, create, closePicker, visibility, topics, files] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
            button.target = self
        }
        sessionButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sessionButton.title = "Sessions"; sessionButton.imagePosition = .imageLeading
        sessionButton.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: "Switch session")
        sessionButton.toolTip = "Switch session (⌘K)"; sessionButton.action = #selector(toggleChooser)
        closePicker.imagePosition = .imageOnly
        closePicker.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        closePicker.toolTip = "Close Sessions (⌘K)"
        closePicker.setAccessibilityLabel("Close Sessions pane")
        closePicker.action = #selector(toggleChooser)
        closePicker.isHidden = true
        visibility.imagePosition = .imageOnly; visibility.title = ""
        visibility.action = #selector(toggleArtifact)
        topics.title = "No topic"
        topics.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        topics.setAccessibilityLabel("Workspace topic")
        files.title = "No artifact"
        files.setAccessibilityLabel("Artifact")
        for (button, section) in [(topics, WorkspaceBrowser.Section.topics), (files, .artifacts)] {
            button.imagePosition = .imageLeading
            button.cell?.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.tag = section.rawValue
            button.action = #selector(toggleHeaderPane(_:))
        }
        create.imagePosition = .imageOnly
        create.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New session")
        create.action = #selector(newSessionHere)
        rail.onToggle = { [weak self] section in self?.toggleBrowser(section) }
        browser.onRefreshTopics = { [weak self] in self?.reloadTopics() }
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
            case .artifacts: self.changeFile(url)
            case .files:
                guard let url else { return }
                if !self.candidates.contains(url) { self.candidates.append(url) }
                self.showDocument(url, source: true)
                self.lastPane = .artifact
            }
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separator.heightAnchor.constraint(equalToConstant: 16).isActive = true
        for control in [topics, separator, files, visibility, NSView(), sessionButton, create, closePicker] {
            header.addArrangedSubview(control)
        }
        header.spacing = 4
        header.setCustomSpacing(10, after: topics)
        header.setCustomSpacing(10, after: separator)
        header.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 8)
        for button in [visibility, create, closePicker] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true
        }
        let root = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        for view in [header, divider, rail, browser] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        browserLeading = browser.leadingAnchor.constraint(equalTo: rail.trailingAnchor)
        browserCollapsed = browser.trailingAnchor.constraint(equalTo: rail.trailingAnchor)
        let browserWidth = browser.widthAnchor.constraint(equalToConstant: 252)
        browserWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rail.topAnchor.constraint(equalTo: header.bottomAnchor),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            browserCollapsed, browserWidth,
            browser.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.30),
            browser.topAnchor.constraint(equalTo: divider.topAnchor),
            browser.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            topics.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
            files.widthAnchor.constraint(lessThanOrEqualToConstant: 290),
            sessionButton.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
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
               event.charactersIgnoringModifiers?.lowercased() == "e" { self.toggleFiles(); return true }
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
            if key == "w" { self.closeSessionOrWorkspace(); return true }
            if key == "f", self.artifactVisible, self.documentPreview.superview === self.artifactPane, let reader = self.documentPreview.reader {
                self.lastPane = .artifact; reader.findOnPage(); return true
            }
            if key == "o" { self.browseArtifact(); return true }
            if key == "0" { self.toggleArtifact(); return true }
            if key == "k" { self.toggleChooser(); return true }
            if key == "n" {
                if !event.isARepeat { self.newSessionHere() }
                return true
            }
            if let number = Int(key), (1...9).contains(number), self.artifactURLs.indices.contains(number - 1) {
                self.showDocument(self.artifactURLs[number - 1])
                return true
            }
            return false
        }
    }

    private func handleZoom(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers, ["+", "=", "-"].contains(key) else { return false }
        let preview = artifactVisible && (lastPane == .artifact || showingPicker || active == nil)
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

    // Both New buttons and their shortcuts use the workspace context. Only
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
        guard create.toolTip != help else { return }
        create.setAccessibilityLabel(label)
        create.toolTip = help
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
                if let active, active.key != origin {
                    releaseSession(); showChooser(focus: false); loadHistory()
                }
            }
            addFiles(nearby, beside: match, sharedFolder: sharedFolder)
            if document == match, !showingSource { setArtifactVisible(true); populateFiles(); updateChoices() }
            else { showDocument(match); if showingPicker && !selecting { picker.reset() } }
            loadNearby(match)
            bringForward()
            return true
        }
        if !isOpen {
            let frame = target.visibleFrame.insetBy(dx: 12, dy: 12)
            window.setFrame(frame, display: false)
            window.contentView?.layoutSubtreeIfNeeded()
        }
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
        showDocument(url)
        lastHistoryRead = Date()
        bringForward()
        if let key = origin ?? sessions.remembered(for: url), let item = sessions.session(key), item.owner == nil {
            display(item)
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
        generation += 1; cancelLaunch(); search.stop(); releaseSession()
        folder = directory; initialFolder = directory
        sharedRoot = nil
        self.scratch = scratch
        browser.setFileRoot(scratch ? nil : directory)
        if scratch { picker.useAllSessionsScope() } else { picker.useRelatedScope() }
        reloadTopics()
        document = nil; candidates = []; origins = [:]; history = nil
        documentPreview.clear(); closeWebDocument(); artifactPane.subviews.forEach { $0.removeFromSuperview() }
        window.title = directory.lastPathComponent
        populateFiles(); setArtifactVisible(false)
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
                guard !self.selecting, self.active == nil else { return }
                let prior = self.visited[physicalPath(directory.path)]
                let first = prior == nil ? self.candidates.first : prior?.document.flatMap { Self.supported($0) ? $0 : nil }
                if let first {
                    if self.candidate(for: first) == nil { self.candidates.append(first) }
                    self.showDocument(self.candidate(for: first) ?? first)
                }
                if !self.picker.hasInteracted, !self.selecting, self.active == nil,
                   let key = prior?.session, let item = self.sessions.session(key), item.owner == nil {
                    self.display(item)
                    if prior?.visible == false { self.setArtifactVisible(false) }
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

    private func populateTopics(issue: String? = nil) {
        let current = workspaceTopic
        topics.title = current?.name ?? "No topic"
        updateNewSessionLabel(topic: current)
        let record = displayedSession?.target.session.map { catalog?.applying(to: $0) ?? $0 }
        if let record {
            browser.setFileRoot(URL(fileURLWithPath: record.cwd, isDirectory: true))
        }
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
        topics.toolTip = [current?.folder, "Toggle Topics", mode.help].compactMap { $0 }.joined(separator: "\n")
        var entries = [WorkspaceBrowser.Entry(title: "No topic", url: nil, symbol: "folder", detail: problem)]
        for topic in catalog?.topics ?? [] {
            let url = URL(fileURLWithPath: topic.folder, isDirectory: true)
            var entry = WorkspaceBrowser.Entry(title: topic.name, url: url, symbol: "tag")
            if case .attach = mode { entry.topicAction = .attach(url) }
            if assigned == topic, let record {
                if case .manage = mode { entry.topicAction = .manage }
                entry.detail = catalog?.filingStatus(record.key)
            }
            entries.append(entry)
        }
        browser.onCreateStandaloneTopic = nil
        if catalog != nil, problem == nil, !filing, !selecting {
            browser.onCreateStandaloneTopic = { [weak self] name in self?.createStandaloneTopic(name) }
        }
        browser.updateTopics(entries, selected: current.map { URL(fileURLWithPath: $0.folder, isDirectory: true) },
                             root: catalog?.rootPath, issue: problem, mode: mode, sessionKey: record?.key)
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
        if let key = workspacePath { visited[key] = (document, active?.key, artifactVisible) }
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
        sidebar.hasArtifact = visible
        divider.setReportVisible(visible)
        active?.artifactVisible = visible
        window.title = visible ? (document?.lastPathComponent ?? "Workspace") : (active?.title ?? (scratch ? "Workspace" : folder?.lastPathComponent ?? "Workspace"))
        visibility.image = NSImage(systemSymbolName: visible ? "eye.slash" : "eye", accessibilityDescription: nil)
        let label = visible ? "Hide artifact" : "Show artifact"
        visibility.toolTip = label + " (⌘0)"; visibility.setAccessibilityLabel(label)
        if !visible { lastPane = .terminal; if !showingPicker { active?.terminal.focus() } }
        else { lastPane = .artifact; web?.refreshIfChanged() }
        visibility.isHidden = document == nil
    }

    @objc func toggleArtifact() {
        if divider.reportVisible { setArtifactVisible(false) }
        else if document != nil { setArtifactVisible(true) }
        else if let url = candidates.first { showDocument(url) }
        else { browseArtifact() }
    }

    @objc func browseArtifact() {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.allowedContentTypes = ArtifactDocumentPreview.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url, Self.supported(url) else { return }
            if self.candidate(for: url) == nil { self.candidates.append(url) }
            self.showDocument(url)
        }
    }

    func bringForward() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.isVisible { window.orderFrontRegardless() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        focusPrompt()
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
        fileRequest = nil
        populateFiles()
        presentBrowser(.artifacts)
        refreshLinkedFiles()
        if (history == nil || Date().timeIntervalSince(lastHistoryRead) > 30) && (workspaceTopic != nil || catalog == nil) {
            loadHistory()
        }
    }

    // Linked conversations can keep their original working folders. Discover
    // those files only while browsing, without changing the launch directory.
    private func refreshLinkedFiles() {
        let current = workspaceTopic
        if linkedTopic != current {
            linkedSearch.cancel()
            linkedFiles = []
            linkedTopic = current
        }
        guard !browser.isHidden, browser.section == .artifacts, fileRequest == nil else { return }
        guard let topic = current else {
            updateFileEntries(candidates)
            return
        }
        let running = sessions.running.compactMap { $0.target.session }.map { catalog?.applying(to: $0) ?? $0 }
        let roots = topic.artifactFolders(sessions: (history?.sessions ?? []) + running)
        let revision = generation
        linkedSearch.onUpdate = { [weak self] result in
            guard let self, self.generation == revision, self.fileRequest == nil else { return }
            self.linkedFiles = result.files.map(\.url).filter { ArtifactDocumentPreview.supportedExtensions.contains($0.pathExtension.lowercased()) }
            self.updateFileEntries(self.artifactURLs)
        }
        linkedSearch.search("", folders: roots, allowEmpty: true)
    }

    private func browseFiles(for session: Session) {
        linkedSearch.cancel()
        let request = UUID()
        presentBrowser(.artifacts)
        fileRequest = request
        browser.update(.artifacts, entries: [], selected: nil)
        ArtifactService.shared.load(folder: session.cwd) { [weak self] snapshot in
            guard let self, self.fileRequest == request else { return }
            let urls = snapshot.files.map(\.url).filter(Self.supported)
            self.updateFileEntries(urls)
        }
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

    @objc private func toggleHeaderPane(_ button: NSButton) {
        if let section = WorkspaceBrowser.Section(rawValue: button.tag) { toggleBrowser(section) }
    }

    private func selectBrowser(_ section: WorkspaceBrowser.Section?) {
        rail.select(section)
        topics.setAccessibilityExpanded(section == .topics)
        files.setAccessibilityExpanded(section == .artifacts)
        topics.restingTint = section == .topics ? .controlAccentColor : .secondaryLabelColor
        files.restingTint = section == .artifacts ? .controlAccentColor : .secondaryLabelColor
    }

    private func presentBrowser(_ section: WorkspaceBrowser.Section) {
        if section != .artifacts { linkedSearch.cancel(); fileRequest = nil }
        if section == .topics { reloadTopics() }
        browserCollapsed.isActive = false
        browserLeading.isActive = true
        selectBrowser(section)
        browser.present(section)
    }

    private func toggleBrowser(_ section: WorkspaceBrowser.Section) {
        if !browser.isHidden && browser.section == section { dismissBrowser() }
        else if section == .artifacts { showArtifactMenu() }
        else { presentBrowser(section) }
    }

    private func dismissBrowser() {
        guard !browser.isHidden else { return }
        linkedSearch.cancel()
        fileRequest = nil
        browser.isHidden = true
        selectBrowser(nil)
        browserLeading.isActive = false
        browserCollapsed.isActive = true
        window.contentView?.layoutSubtreeIfNeeded()
        if showingPicker { picker.focus() }
        else { active?.terminal.focus() }
    }

    private func populateFiles() {
        updateNewSessionLabel(topic: workspaceTopic)
        files.title = document?.lastPathComponent ?? "No artifact"
        files.image = NSImage(systemSymbolName: document.map(WorkspaceControls.fileSymbol) ?? "doc", accessibilityDescription: nil)
        files.toolTip = [document?.path, "Toggle Artifacts"].compactMap { $0 }.joined(separator: "\n")
        if fileRequest == nil { updateFileEntries(artifactURLs) }
    }

    private func updateFileEntries(_ files: [URL]) {
        var entries = [WorkspaceBrowser.Entry(title: "No artifact", url: nil, symbol: "terminal")]
        let names = Dictionary(grouping: files, by: \.lastPathComponent)
        for url in files {
            let path = names[url.lastPathComponent]?.count == 1 ? nil : shortPath(url.deletingLastPathComponent().path)
            entries.append(.init(title: url.lastPathComponent, url: url, symbol: WorkspaceControls.fileSymbol(url), detail: path))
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
        web.onSelectArtifact = { [weak self] url in
            guard let self, let match = self.candidate(for: url) else { return false }
            self.showDocument(match)
            return true
        }
        self.web = web
        return web
    }

    private func showDocument(_ url: URL, source: Bool = false) {
        let ext = url.pathExtension.lowercased()
        let html = ext == "html" || ext == "htm"
        let asText = (source && html) || !ArtifactDocumentPreview.supportedExtensions.contains(ext)
        if document == url, showingSource == asText, !artifactPane.subviews.isEmpty {
            setArtifactVisible(true); return
        }
        if document != url { cancelLaunch(returnToChooser: true) }
        showingSource = asText
        document = url; window.title = url.lastPathComponent
        if let active { sessions.remember(active, for: url) }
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
            documentPreview.show(url, asText: asText)
            refreshMarkers()
        }
        setArtifactVisible(true)
        populateFiles(); searchHistory(); updateChoices()
    }
    private func changeFile(_ url: URL?) {
        if let url {
            if candidate(for: url) == nil { candidates.append(url) }
            showDocument(url)
            lastPane = .artifact
        } else {
            cancelLaunch(returnToChooser: true); search.stop()
            document = nil
            active?.report = nil
            documentPreview.clear(); closeWebDocument(); artifactPane.subviews.forEach { $0.removeFromSuperview() }
            setArtifactVisible(false)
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

    private func install(_ terminal: ReportEmbeddedTerminal) {
        reviewPopover?.close()
        sidebar.show(terminal: terminal)
        documentPreview.reader?.updateCommentButton()
        refreshMarkers()
    }

    private func showChooser(focus: Bool = true) {
        reviewPopover?.close()
        active?.terminal.timeline.hide()
        sidebar.show(terminal: active?.terminal, chooser: picker.view)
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
            toggleChooser()
        }
        return true
    }

    @objc func toggleChooser() {
        guard !selecting else { return }
        if showingPicker, let active { display(active) }
        else {
            showChooser()
            if history == nil || Date().timeIntervalSince(lastHistoryRead) > 10 { loadHistory() }
        }
    }
    @objc private func sessionsChanged(_ notification: Notification) {
        if notification.object as? ReportSessionStore === sessions, showingPicker { refreshActivity() }
    }

    func refreshActivity() {
        guard showingPicker else { updateChoices(); return }
        picker.refreshWhenIdle { [weak self] in self?.updateChoices() }
    }

    private func updateChoices() {
        guard let folder = folder?.path else { return }
        sessionButton.isEnabled = !selecting
        create.isHidden = showingPicker
        closePicker.isHidden = !showingPicker || active == nil
        closePicker.isEnabled = !selecting
        create.isEnabled = !selecting
        sessionButton.title = selecting && !showingPicker ? "Starting…" : (active?.title ?? "Sessions")
        sessionButton.cell?.lineBreakMode = .byTruncatingTail
        let action = showingPicker && active != nil ? "Close Sessions" : "Switch session"
        sessionButton.setAccessibilityLabel(action)
        sessionButton.toolTip = action + " (⌘K)"
        sessionButton.setAccessibilityExpanded(showingPicker)
        if let active {
            let status = ReportSessionPicker.Status(status: active.metadata?.status ?? "unknown",
                                                    finished: sessions.finished.contains(active.key))
            sessionButton.toolTip = [active.title, status.title, action + " (⌘K)"].joined(separator: "\n")
            sessionButton.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: status.title)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .regular).applying(.init(paletteColors: [status.color])))
        } else {
            sessionButton.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
        }
        updateFooter()
        guard showingPicker else { return }
        let topic = workspaceTopic
        picker.filters.topicScope = topic != nil && !picker.allSessions
        let remembered = document.flatMap { sessions.remembered(for: $0) ?? lastChoice[$0.path] }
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
                      searching: history == nil || search.searching, selecting: selecting, warning: warning, embedded: embedded)
    }

    func choose(_ key: String) {
        guard !selecting, folder != nil else { return }
        if let item = sessions.session(key) {
            display(item)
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
        if returnToChooser && !showingPicker { showChooser(); loadHistory() }
    }

    private func launch(_ action: WorkspaceLaunch, attachHere: Bool = true, direct: Bool = false) {
        let document = self.document
        let key = action.session?.key ?? "report:" + UUID().uuidString
        guard sessions.reserve(key) else {
            if !showingPicker { showChooser(); loadHistory() }
            picker.showError("This conversation is already opening in another window.")
            return
        }
        let request = Operation()
        pendingLaunch = (key, request)
        // Mount the actual destination pane before the provider round trip.
        // The previous PTY stays in the store and cannot receive new input.
        let terminal = ReportEmbeddedTerminal()
        if action.session == nil || direct {
            search.stop()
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
                    if !self.showingPicker { self.showChooser(focus: false) }
                    self.loadHistory(); self.updateChoices(); return
                }
                if launch.key != key, !sessions.reserve(launch.key) {
                    throw CCSError.message("This conversation is already open in CCS.")
                }
                let item = ReportRunningSession(launch: launch, report: document, terminal: terminal)
                item.metadata = action.session
                if terminal.superview == nil {
                    terminal.frame = self.sidebar.bounds.divided(atDistance: SessionFooter.height, from: .minYEdge).remainder
                }
                try sessions.start(item, command: "exec " + launch.command, environment: launch.environment)
                if case .new(.dated) = action {
                    self.folder = URL(fileURLWithPath: item.folder, isDirectory: true)
                    if settings.cleanup { item.scheduleCleanup(environment: launch.environment) }
                }
                self.display(item)
            } catch {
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

    private func display(_ item: ReportRunningSession) {
        if let previous = item.owner, previous !== self {
            previous.releaseSession()
            previous.showChooser(focus: false)
            if previous.history == nil { previous.loadHistory() }
        }
        if active !== item { releaseSession() }
        active = item; item.owner = self
        sessions.history?.focused(item.key)
        item.artifactVisible = divider.reportVisible
        if !divider.reportVisible { window.title = item.title }
        if let document { sessions.remember(item, for: document) }
        if let document, !item.key.hasPrefix("codex:local-") {
            var choices = lastChoice
            choices[document.path] = item.key
            defaults.set(choices, forKey: "reportDeskSessions")
        }
        search.stop()
        item.terminal.setZoom(terminalZoom)
        install(item.terminal)
        populateTopics()
        lastPane = .terminal
        updateChoices()
        item.terminal.focus()
        sessions.changed()
    }

    private var canAddComment: Bool { artifactVisible && documentPreview.reader?.canBeginComment == true }
    private var canReviewComments: Bool { displayedSession?.notes.notes.isEmpty == false }

    @objc func addComment() { if canAddComment { _ = documentPreview.reader?.beginComment() } }
    @objc func reviewComments() { if canReviewComments { showComments(nil, anchor: footer.comments) } }

    private func refreshMarkers() {
        let notes = displayedSession?.notes.notes ?? []
        documentPreview.reader?.setComments(notes.map(\.selection), excluded: Set(notes.indices.filter { !notes[$0].included }))
    }

    private func showComments(_ selection: ReviewSelection?, anchor: NSView, index: Int? = nil) {
        guard let item = displayedSession else {
            showError(CCSError.message("Start or select a session to attach comments to its next prompt."), window: window)
            return
        }
        reviewPopover?.close()
        let controller = ReviewNotesPanel(notes: item.notes, selection: selection)
        controller.highlightedIndex = index
        controller.onNavigate = { [weak self, weak item] note in
            guard let self, let item, self.displayedSession === item else { return }
            if !self.candidates.contains(note.url) { self.candidates.append(note.url) }
            self.showDocument(note.url, source: true)
            self.lastPane = .artifact
            self.documentPreview.reader?.navigate(to: note)
        }
        controller.onChange = { [weak self] in
            guard let self else { return }
            self.refreshMarkers()
            self.updateFooter()
            if selection != nil {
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

    private func updateFooter() {
        guard let item = displayedSession else { return }
        let record = item.metadata?.transcriptURL != nil ? item.metadata : history?.session(for: item.key)
        // Activity updates may omit runtime-only transcript metadata.
        if record?.transcriptURL != nil { item.terminal.timeline.session = record }
        footer.display(item, record: record ?? item.metadata)
    }

    @objc func closeSessionOrWorkspace() {
        if showingPicker, active != nil, picker.hasFocus {
            if selecting { cancelLaunch() }
            toggleChooser()
            return
        }
        if selecting && !showingPicker { cancelLaunch(returnToChooser: true); return }
        guard let item = displayedSession else { window.performClose(nil); return }
        if item.notes.notes.isEmpty, SessionActivity(status: item.metadata?.status ?? "unknown") == .ready {
            sessions.close(item)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Close “" + item.title + "”?"
        alert.informativeText = "Closing this terminal may interrupt work or discard unsent input. Saved conversation history stays available."
        if !item.notes.notes.isEmpty { alert.informativeText += " Unsent review comments will be discarded." }
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Close Session").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self, weak item] answer in
            guard let self, let item, answer == .alertSecondButtonReturn, self.displayedSession === item else { return }
            self.sessions.close(item)
        }
    }

    private func releaseSession() {
        linkedSearch.cancel()
        linkedFiles = []
        fileRequest = nil
        reviewPopover?.close(); reviewPopover = nil
        if let active {
            sidebar.removeTerminal()
            active.owner = nil
            self.active = nil
        }
    }

    func sessionEnded(_ item: ReportRunningSession, status: Int32) {
        guard active === item, isOpen else { return }
        releaseSession()
        populateTopics()
        if !showingPicker { showChooser(focus: window.isKeyWindow) }
        if !artifactVisible { window.title = "Workspace" }
        if status != 0 { picker.showError("The session ended with status \(status).") }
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
        if searchPaused && showingPicker { searchHistory(); updateChoices() }
        if let item = displayedSession, item.metadata?.transcriptURL == nil,
           history?.session(for: item.key)?.transcriptURL == nil,
           Date().timeIntervalSince(lastHistoryRead) > 30 { loadHistory() }
        if showingPicker && picker.allSessions && !selecting && Date().timeIntervalSince(lastHistoryRead) > 15 { loadHistory() }
        if artifactVisible { web?.refreshIfChanged() }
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
        DispatchQueue.main.async { [weak self] in self?.updateRefresh() }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        inFullScreen = false
        stopRefresh()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        inFullScreen = true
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
        lastFocused = .now
        focusPrompt()
        if let item = displayedSession { sessions.history?.focused(item.key) }
        if Date().timeIntervalSince(lastHistoryRead) > 15 {
            reloadTopics()
            if showingPicker && !selecting { loadHistory() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        inFullScreen = false
        stopRefresh()
        dismissBrowser()
        guard isOpen else { return }
        generation += 1
        cancelLaunch()
        timer?.invalidate(); timer = nil
        search.stop(); documentPreview.clear(); closeWebDocument()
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
        manageTopic(session, anchor: topics)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(addComment): return canAddComment
        case #selector(reviewComments): return canReviewComments
        case #selector(toggleTimeline):
            item.title = displayedSession?.terminal.timeline.logVisible == true ? "Hide Timeline" : "Show Timeline"
            return displayedSession != nil
        case #selector(manageCurrentTopic):
            return displayedSession != nil && !filing
        case #selector(toggleChooser):
            item.title = showingPicker && active != nil ? "Return to Session" : "Switch Session"
            return !selecting && (!showingPicker || active != nil)
        case #selector(toggleArtifact):
            item.title = artifactVisible ? "Hide Artifact" : "Show Artifact"
        case #selector(toggleFiles):
            item.title = !browser.isHidden && browser.section == .files ? "Hide Files" : "Show Files"
        default: break
        }
        return isOpen
    }
}
