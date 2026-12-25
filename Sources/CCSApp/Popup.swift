@preconcurrency import CCSAskUni
import AppKit
import PDFKit
import CCSCore

final class Popup: NSObject, NSPopoverDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let panel: PickerPanel
    let engine: Engine
    let artifactBrowser: ArtifactBrowser
    private let drafts = VisibleDrafts()
    var embeddedDrafts: () -> Set<String> = { [] }
    private var displayedDrafts = Set<String>()
    private let historySearch = PaletteHistorySearch()
    private var scopeFilter: PaletteScope = .all
    private let resultTypes = NSSegmentedControl(labels: PaletteScope.allCases.map(\.rawValue),
                                                 trackingMode: .selectOne, target: nil, action: nil)
    var paletteQuery: PaletteQuery { PaletteQuery(search.stringValue, filter: scopeFilter, compact: compact) }
    private let reportSearch: ReportSearch
    private var evidence = [String: [ReportReference]]()
    private let filters = SessionFilters()
    var settings: Settings { filters.settings }
    var onSettings: (() -> Void)?
    var onAutoDismiss: (() -> Void)?
    var onProviderSetup: (() -> Void)?
    private var uni: UniController?
    private let background = PickerSurface()
    private let askPrompt = PlainButton()
    private let askButton = NSButton(title: "Ask", target: nil, action: nil)
    var askShortcutAvailable = true {
        didSet { updateAskButton() }
    }
    private func updateAskButton() {
        let shortcut = askShortcutAvailable ? "  ⌥⇧Space" : ""
        let label = launcherSelection == nil ? "Ask" : "Ask about selection"
        let title = NSMutableAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
        title.append(NSAttributedString(string: shortcut, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor
        ]))
        askButton.attributedTitle = title
        askButton.toolTip = launcherSelection.map { "Review selected text from " + $0.origin + " before sending" }
            ?? "Review this question before sending" + shortcut
    }
    private let attachButton = PlainButton(title: "Attach selection", target: nil, action: nil)
    private let captureButton = PlainButton()
    private let quickButton = PlainButton()
    private let browseButton = PlainButton()
    private let fileDivider = NSBox()
    private let bar = NSStackView()
    private var sectionHeading: NSStackView!
    private var expanded = false
    private var paletteScreen: NSScreen?
    private var compact: Bool { uni != nil && !expanded }
    private var composing: Bool { panel.contentView !== background }
    private var lookup: Task<Void, Never>?
    private var askAfterLookup = false
    private var searchPress: TimeInterval?
    private var launcherSelection: (text: String, origin: String)? {
        didSet { updateAskButton() }
    }
    private var missedSelectionIn: String?
    private var googleDocument: GoogleDocsTarget?
    private var searchSource: NSRunningApplication?
    var readExternalSelection: (NSRunningApplication) async -> SelectionResult = {
        await UniController.menuSelection(from: $0)
    }
    var terminalWindow: () -> NSWindow? = { NSApp.keyWindow ?? NSApp.mainWindow }

    private func clearLauncherSelection() {
        lookup?.cancel(); lookup = nil
        askAfterLookup = false
        if launcherSelection != nil { launcherSelection = nil }
        missedSelectionIn = nil
        googleDocument = nil
        searchSource = nil
    }
    private var quickExpanded = false
    private var allowAttachment = false
    private var fileOpenError: URL?
    var selectedArtifact: SessionArtifact? { selectedRow?.artifact }
    private var placeholder: String { uni == nil ? "Search sessions, topics and files" : "Search CCS…" }
    private var selectedRow: PaletteRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }
    var onFocus: ((Session) -> Bool)?
    var onOpenWorkspace: ((WorkspaceLaunch, NSScreen?) -> Void)?
    var onSave: ((Settings) throws -> Void)?
    private let topicHint = NSTextField(labelWithString: "↵ Browse topic")
    private var exactTopic: SessionTopic?
    private let search = NSSearchField(), table = FileTableView(), scroll = NSScrollView()
    private let scopeButton = NSButton()
    private let createButton = NSButton(title: "Create topic", target: nil, action: nil)
    private let topics = PickerTopics()
    private let topicDivider = NSBox()
    private let compactTopics = NSPopUpButton()
    private var filingSession: Session?
    private(set) var chooser: TopicChooser?
    private(set) var topicCreation: TopicCreationForm?
    private var topicPopover: NSPopover?
    private var creatingTopic = false
    private var canCreateTopic: Bool {
        !creatingTopic && topicCatalog != nil && topicCatalog?.discoveryIssue == nil
    }
    private var suggestionSession: Session?
    private var suggestionFolders: [SessionTopic] = []
    private var feedback = ""
    private var undoAction: (session: Session, choice: PickerTopics.Choice)?
    private var noticeTimer: Timer?
    private let undo = PlainButton(title: "Undo", target: nil, action: nil)
    private let newButton = NSButton(title: "New session", target: nil, action: nil)
    private var suggested: SessionTopic?
    private var suggestionRequest: Operation?
    private var filingBusy = false
    private var preview: FilePreview?
    private var previousQuery = ""
    private var previousSelection: String?
    var onTopicChange: ((Session, TopicCatalog) -> Void)?
    private var topicScope: SessionTopic? {
        didSet { if topicScope != oldValue { updateNewSessionHelp() } }
    }
    private var topicCatalog: TopicCatalog?
    private var fileScope: NSButton { artifactBrowser.scopeButton }
    private var explicitFolder = false
    private var artifactWidth: NSLayoutConstraint!
    private let shortcuts = PlainButton(title: "Shortcuts", target: nil, action: nil)
    private var shortcutsPopover: NSPopover?
    private let count = NSTextField(labelWithString: ""), message = NSTextField(labelWithString: "")
    private let empty = SessionEmptyState(hasStatus: false)
    private(set) var sessions = [Session]()
    private var rows = [PaletteRow](), timer: Timer?, monitor: Any?
    private var generation = 0, loading = false, asking = false
    // History requests survive closing the picker. Focus changes do not.
    private var presentation = 0
    private var reloading = false
    private var rowStatus = [String: Bool]()
    private var displayedRecent: Bool?
    private var displayedMinute = -1
    private var wantsFileFocus = false
    private var hasLoaded = false
    private var finishedKeys = Set<String>()
    func resetContentSearch() {
        artifactBrowser.resetContentSearch()
        if panel.isVisible && !composing { reload() }
    }
    func updateFinished(_ keys: Set<String>) {
        let changed = finishedKeys.symmetricDifference(keys)
        finishedKeys = keys
        if uni != nil && panel.isVisible && !composing && !changed.isEmpty { reload() }
        // Filtered results may keep the same rows and position when only a checkmark changes.
        reloadIndicators(changed)
    }
    private func updateDrafts() {
        let changed = displayedDrafts.symmetricDifference(drafts.keys)
        displayedDrafts = drafts.keys
        reloadIndicators(changed)
    }
    private func reloadIndicators(_ changed: Set<String>) {
        guard panel.isVisible, !changed.isEmpty else { return }
        let affected = IndexSet(rows.indices.filter { rows[$0].session.map { changed.contains($0.key) } == true })
        table.reloadData(forRowIndexes: affected, columnIndexes: IndexSet(integer: 0))
    }
    func target(for key: String) -> TerminalSwitchTarget? { terminalTargets?[key] }
    private var terminalTargets: [String: TerminalSwitchTarget]?
    private var terminalStatusCurrent = false
    private var terminalInventoryComplete = false
    private var refreshError: String?
    private let loadHistory: (@escaping (Result<HistorySnapshot, Error>) -> Void) -> Void
    private var launching = false, issues = [Provider: String]()
    private var installedProviders: [Provider]?
    private(set) var previousApplication: NSRunningApplication?
    private var recent: Bool { compact || filters.recent }
    init(engine: Engine, settings: Settings,
         loadHistory: ((@escaping (Result<HistorySnapshot, Error>) -> Void) -> Void)? = nil,
         artifactBrowser: ArtifactBrowser? = nil, reportLoader: ReportSearch.Loader? = nil) {
        self.engine = engine
        self.artifactBrowser = artifactBrowser ?? ArtifactBrowser(sharedSearch: true)
        self.reportSearch = ReportSearch(load: reportLoader ?? engine.loadReportReferences)
        self.loadHistory = loadHistory ?? engine.loadHistory
        filters.apply(settings)
        panel = PickerPanel(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 594), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        drafts.onUpdate = { [weak self] in self?.updateDrafts() }
        reportSearch.onUpdate = { [weak self] in self?.reload() }
        panel.autorecalculatesKeyViewLoop = true
        panel.delegate = self; panel.isReleasedWhenClosed = false
        panel.level = .floating; panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = false; panel.title = "CCS session picker"
        background.wantsLayer = true; background.layer?.cornerRadius = 14; background.layer?.masksToBounds = true
        panel.contentView = background
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; background.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: background.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -16)])
        search.delegate = self
        search.setAccessibilityLabel("Search sessions, topics and artifact filenames")
        fileScope.target = self; fileScope.action = #selector(toggleFileScope)
        fileScope.controlSize = .small; fileScope.isHidden = true
        fileScope.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Switch file scope")
        fileScope.imagePosition = .imageOnly
        scopeButton.target = self; scopeButton.action = #selector(leaveTopic); scopeButton.controlSize = .small
        scopeButton.isHidden = true; scopeButton.toolTip = "Back to search results"
        createButton.toolTip = "Create a topic with the name in the search field"
        createButton.controlSize = .small; createButton.target = self; createButton.action = #selector(createFromSearch)
        createButton.isHidden = true
        filters.onSave = { [weak self] value in try self?.onSave?(value) }
        filters.onChange = { [weak self] in
            self?.updateNewSessionHelp()
            self?.reload()
        }
        newButton.target = self
        newButton.action = #selector(newInScope)
        topicHint.font = .systemFont(ofSize: 11, weight: .medium)
        topicHint.textColor = .controlAccentColor
        topicHint.isHidden = true
        let searchRow = filters.searchRow(search, new: newButton, prefix: [scopeButton], suffix: [topicHint, createButton])
        askButton.isHidden = true
        askButton.bezelStyle = .rounded
        askButton.target = self; askButton.action = #selector(askQuery)
        askButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        askButton.toolTip = "Open a question with the current text"
        resultTypes.controlSize = .small
        resultTypes.font = .systemFont(ofSize: 11)
        resultTypes.identifier = .init("paletteScopes")
        resultTypes.setAccessibilityLabel("Search in")
        resultTypes.toolTip = "Limit search results   ·   chat:    ask:    topic:    file:"
        resultTypes.target = self; resultTypes.action = #selector(changeScope)
        resultTypes.isHidden = true
        resultTypes.setContentCompressionResistancePriority(.required, for: .horizontal)
        searchRow.addArrangedSubview(resultTypes)
        searchRow.addArrangedSubview(askButton)
        stack.addArrangedSubview(searchRow)
        searchRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        bar.spacing = 8
        count.font = .systemFont(ofSize: 11); count.textColor = .secondaryLabelColor
        compactTopics.controlSize = .small; compactTopics.setAccessibilityLabel("Browse topic")
        compactTopics.autoenablesItems = false
        compactTopics.target = self; compactTopics.action = #selector(chooseCompactTopic); compactTopics.isHidden = true
        bar.addArrangedSubview(compactTopics)
        for control in filters.toolbarItems { bar.addArrangedSubview(control) }
        let toolbarSpace = NSView()
        toolbarSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(toolbarSpace)
        stack.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session")))
        table.menuForRow = { [weak self] row in
            guard let self, self.rows.indices.contains(row), let file = self.rows[row].artifact else { return nil }
            return self.artifactBrowser.fileMenu(file)
        }
        table.headerView = nil; table.backgroundColor = .clear; table.style = .fullWidth
        table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(browseSessionFiles); table.doubleAction = #selector(clicked)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle; table.intercellSpacing = NSSize(width: 0, height: 2)
        table.setAccessibilityLabel("Claude Code and Codex sessions")
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        let sectionTitle = NSTextField(labelWithString: "Sessions")
        sectionTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        let headingSpace = NSView(); headingSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sectionHeading = NSStackView(views: [sectionTitle, count, headingSpace]); sectionHeading.spacing = 8
        sectionTitle.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)
        sectionHeading.heightAnchor.constraint(equalToConstant: 24).isActive = true
        topics.onPick = { [weak self] choice in
            if let topic = choice.topic { self?.openTopic(topic) }
            else if choice == .all { self?.leaveTopic() }
        }
        topics.onNavigate = { [weak self] in self?.followHighlightedTopic() }
        topics.newTopicButton.target = self
        topics.newTopicButton.action = #selector(beginTopicCreation(_:))
        let left = NSStackView(views: [sectionHeading, scroll]); left.orientation = .vertical; left.alignment = .leading; left.spacing = 8
        sectionHeading.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        topicDivider.boxType = .separator
        topicDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        fileDivider.boxType = .separator
        fileDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        let body = NSStackView(views: [topics, topicDivider, left, fileDivider, self.artifactBrowser]); body.orientation = .horizontal; body.alignment = .top; body.spacing = 10
        stack.addArrangedSubview(body); body.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        body.heightAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        left.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        topicDivider.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        fileDivider.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        topics.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        let topicWidth = topics.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.17)
        topicWidth.isActive = true
        artifactWidth = self.artifactBrowser.widthAnchor.constraint(equalToConstant: 280)
        artifactWidth.isActive = true
        self.artifactBrowser.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        self.artifactBrowser.onBack = { [weak self] in guard let self else { return }; self.panel.makeFirstResponder(self.table) }
        self.artifactBrowser.onPreview = { [weak self] in self?.showPreview($0) }
        self.artifactBrowser.onOpened = { [weak self] in self?.hide(restoreFocus: false) }
        self.artifactBrowser.onLoaded = { [weak self] _ in
            guard let self else { return }
            if self.compact, self.panel.isVisible, !self.composing {
                // Empty progress updates need no history search or table rebuild.
                if self.artifactBrowser.files.isEmpty && !self.rows.contains(where: { $0.artifact != nil })
                    && (self.paletteQuery.scope != .files || self.artifactBrowser.searchingFiles) {
                    self.updateFooter()
                } else { self.reload() }
                return
            }
            guard self.wantsFileFocus else { return }
            self.wantsFileFocus = false; _ = self.artifactBrowser.focusFiles()
        }
        empty.install(in: background, over: scroll)
        askPrompt.isHidden = true
        askPrompt.target = self; askPrompt.action = #selector(askQuery)
        askPrompt.title = "Review question   ↵"
        askPrompt.font = .systemFont(ofSize: 14, weight: .medium)
        askPrompt.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        askPrompt.imagePosition = .imageLeading
        askPrompt.restingTint = .controlAccentColor
        askPrompt.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(askPrompt)
        NSLayoutConstraint.activate([
            askPrompt.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            askPrompt.centerXAnchor.constraint(equalTo: scroll.centerXAnchor)
        ])
        empty.onAction = { [weak self] mode in self?.recoverSessions(mode) }
        message.font = .systemFont(ofSize: 11); message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail; message.setAccessibilityLabel("Session status")
        let footer = NSStackView(); footer.spacing = 8
        message.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        footer.addArrangedSubview(message)
        undo.restingTint = .controlAccentColor
        undo.toolTip = "Undo topic assignment"
        undo.target = self; undo.action = #selector(undoLastFiling); undo.isHidden = true
        footer.addArrangedSubview(undo)
        updateNewSessionHelp()
        shortcuts.target = self; shortcuts.action = #selector(showShortcuts)
        shortcuts.font = .systemFont(ofSize: 10)
        shortcuts.toolTip = "All keyboard shortcuts (⌘/)"; shortcuts.setAccessibilityLabel("Keyboard shortcuts")
        let footerSpace = NSView(); footerSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(footerSpace)
        for (button, name, symbol, hint, action) in [
            (captureButton, "Capture", "viewfinder", "Select an area  ⇧⌥4", #selector(captureArea)),
            (browseButton, "Browse", "sidebar.left", "Topics, files and filters  ⌘B", #selector(toggleBrowse)),
            (quickButton, "Quick asks", "timer", "Show quick asks", #selector(toggleQuick)),
            (attachButton, "Attach selection", "paperclip", "Add to the selected conversation for review", #selector(attachSelection))
        ] {
            button.title = name
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.target = self; button.action = action
            button.toolTip = hint; button.setAccessibilityLabel(name)
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.isHidden = true
            footer.addArrangedSubview(button)
        }
        attachButton.restingTint = .controlAccentColor
        footer.addArrangedSubview(shortcuts)
        let gear = PlainButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!, target: self, action: #selector(settingsClicked)); gear.toolTip = "Settings (⌘,)"
        footer.addArrangedSubview(gear)
        let footerDivider = NSBox(); footerDivider.boxType = .separator
        stack.addArrangedSubview(footerDivider); footerDivider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(footer); footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        panel.onFocusChange = { [weak self] in
            guard let self else { return }
            self.updateSearchTarget()
            self.artifactBrowser.redrawSelection()
            self.updateFooter()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, !self.asking else { return event }

            if self.topicPopover?.isShown == true {
                if event.keyCode == 53 {
                    if self.chooser?.cancelCreation() != true { self.dismissTopicPopover() }
                    return nil
                }
                return event
            }
            if self.shortcutsPopover?.isShown == true {
                if event.keyCode == 53 || (event.keyCode == 44 && event.modifierFlags.contains(.command)) {
                    self.shortcutsPopover?.close(); return nil
                }
                return event
            }
            guard event.window === self.panel else { return event }
            return self.handle(event) ? nil : event
        }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) }; timer?.invalidate() }
    func apply(_ settings: Settings, refreshHistory: Bool = true) {
        let sourcesChanged = self.settings.enabledProviders != settings.enabledProviders || self.settings.topicsDirectory != settings.topicsDirectory
        if sourcesChanged { historySearch.invalidate(); dismissTopicPopover(); generation += 1; terminalTargets = nil; terminalStatusCurrent = false }
        filters.apply(settings)
        search.placeholderString = topicScope.map { "Search in " + $0.name } ?? placeholder
        table.setAccessibilityLabel(settings.enabledProviders.map(\.title).joined(separator: " and ") + " sessions")
        updateNewSessionHelp()
        shortcutsPopover?.close()
        if panel.isVisible { reload() }
        if sourcesChanged && refreshHistory { refresh() }
    }
    private func updateCompactTopics() {
        let topics = topicCatalog?.topics ?? []
        let names = ["All sessions"] + topics.map(\.name)
        if compactTopics.itemTitles != names + ["", "New topic…"] {
            compactTopics.removeAllItems(); compactTopics.addItems(withTitles: names)
            compactTopics.menu?.addItem(.separator())
            compactTopics.menu?.addItem(NSMenuItem(title: "New topic…", action: nil, keyEquivalent: ""))
        }
        compactTopics.lastItem?.isEnabled = canCreateTopic
        compactTopics.selectItem(at: topicScope.flatMap { topics.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
    }
    @objc private func chooseCompactTopic() {
        if compactTopics.selectedItem === compactTopics.lastItem {
            updateCompactTopics()
            beginTopicCreation(compactTopics)
            return
        }
        let index = compactTopics.indexOfSelectedItem - 1
        if let topics = topicCatalog?.topics, topics.indices.contains(index) { openTopic(topics[index]) }
        else { leaveTopic() }
    }
    private func updateNewSessionHelp() {
        let label = "New " + settings.newProvider.title + " session in " + (topicScope?.name ?? "a new dated folder")
        newButton.setAccessibilityLabel(label)
        newButton.toolTip = label
    }
    func install(_ controller: UniController, registerHotKey: Bool = true) {
        uni = controller
        controller.onPresent = { [weak self] height in self?.showComposer(height: height) }
        controller.onDismiss = { [weak self] in self?.hide(restoreFocus: false) }
        controller.onSuspendForCapture = { [weak self] in self?.hide(restoreFocus: false, preservingCapture: true) }
        controller.onBack = { [weak self] in self?.returnToList() }
        controller.onChange = { [weak self] in
            guard let self, self.panel.isVisible, !self.composing else { return }
            self.historySearch.invalidate()
            self.reload()
            self.refresh()
        }
        search.setAccessibilityLabel("Search chats, asks, topics and files")
        search.placeholderString = placeholder
        updateAskButton()
        askButton.isHidden = false
        browseButton.isHidden = false
        captureButton.isHidden = false
        panel.title = "CCS"
        controller.start(in: panel, registerHotKey: registerHotKey)
    }

    var isPresentingPalette: Bool { panel.isVisible || lookup != nil }

    /// Search is immediate. Only a second physical press within the double-click
    /// interval starts a dated session. Menu actions supply no timestamp.
    func invokeShortcut(from source: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
                        at time: TimeInterval? = ProcessInfo.processInfo.systemUptime) {
        guard !launching, !asking, panel.attachedSheet == nil else { searchPress = nil; return }
        if let time, let first = searchPress, (0...NSEvent.doubleClickInterval).contains(time - first) {
            searchPress = nil
            newSession()
            return
        }
        defer { searchPress = time }
        if panel.isVisible && !composing { hide(); return }
        guard !panel.isVisible else { show(); return }
        // Keep Search instant. Snapshot CCS cells before focusing the search
        // field, and defer external access until the user actually chooses Ask.
        let local = localSelection(from: source)
        let external = source?.processIdentifier != ProcessInfo.processInfo.processIdentifier
        show(activate: !external)
        guard panel.isVisible, !composing else { return }
        launcherSelection = local
        if external, let source {
            searchSource = source
            previousApplication = source
        }
    }

    /// Keep a typed search as the question, separate from the selection.
    func invokeAsk(origin: String? = nil, menuSource: NSRunningApplication? = nil,
                   readSelection: (() async -> String?)? = nil) {
        searchPress = nil
        guard !launching, !asking, panel.attachedSheet == nil else { return }
        if panel.isVisible {
            if composing { panel.makeKeyAndOrderFront(nil) }
            else { askQuery() }
            return
        }
        uni?.cancelDocsCopy()
        lookup?.cancel()
        readContext(ask: true, origin: origin, menuSource: menuSource, readSelection: readSelection)
    }

    /// Both icons toggle the same picker immediately. A selection can change
    /// the Ask button, never the active mode, search text or current row.
    func invokePalette(origin: String? = nil, readSelection: (() async -> String?)? = nil) {
        searchPress = nil
        guard !launching, !asking, panel.attachedSheet == nil else { return }
        if isPresentingPalette { hide(); return }
        readContext(ask: false, origin: origin, readSelection: readSelection)
    }

    private func localSelection(from source: NSRunningApplication?) -> (text: String, origin: String)? {
        guard source?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              let window = terminalWindow() else { return nil }
        if let text = ReportEmbeddedTerminal.selectedText(in: window) { return (text, "CCS Terminal") }
        guard let view = window.firstResponder as? NSView, !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let editor = view as? NSTextView, !editor.isFieldEditor,
           let range = Range(editor.selectedRange(), in: editor.string), !range.isEmpty {
            return (String(editor.string[range]), "CCS")
        }
        var ancestor: NSView? = view
        while let current = ancestor {
            if let pdf = current as? PDFView, let text = pdf.currentSelection?.string, !text.isEmpty {
                return (text, "CCS PDF")
            }
            ancestor = current.superview
        }
        return nil
    }

    private func readContext(ask: Bool, origin: String?, menuSource: NSRunningApplication? = nil,
                             readSelection: (() async -> String?)?) {
        guard let uni else { show(); return }
        let source = NSWorkspace.shared.frontmostApplication
        let target = menuSource ?? source
        let sourceName = origin ?? target?.localizedName ?? "the active app"
        // Taking focus can change the first responder. Snapshot the selected
        // cells now and never consult a background workspace for another app.
        let local = readSelection == nil && !panel.isVisible ? localSelection(from: target) : nil
        if !ask && !panel.isVisible { show(activate: false) }
        if let local {
            if ask { uni.compose("", selection: local.text, origin: local.origin) }
            else { launcherSelection = local }
            return
        }
        let readExternal = readExternalSelection
        lookup = Task { @MainActor [weak self] in
            let captured: SelectionResult
            if let readSelection { captured = SelectionResult(text: await readSelection()) }
            else if let target { captured = await readExternal(target) }
            else { captured = SelectionResult() }
            let text = captured.text
            guard !Task.isCancelled, let self else { return }
            self.lookup = nil
            let stillCurrent = source?.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard !self.launching, !self.composing else { return }
            if !ask {
                guard self.panel.isVisible else { return }
                if stillCurrent, let text, !text.isEmpty { self.launcherSelection = (text, sourceName) }
                else {
                    self.missedSelectionIn = sourceName
                    self.googleDocument = stillCurrent ? captured.docs : nil
                }
                if self.askAfterLookup { self.askQuery() }
                return
            }
            guard stillCurrent, !self.panel.isVisible else { return }
            if let text, !text.isEmpty { uni.compose("", selection: text, origin: sourceName) }
            else if let docs = captured.docs { uni.composeWithDocs("", target: docs) }
            else { uni.compose("", missedSelectionIn: sourceName) }
            if let menuSource, menuSource.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self.previousApplication = menuSource
            }
        }
    }

    private func beginCompactPresentation() {
        clearLauncherSelection()
        guard !panel.isVisible else { return }
        expanded = false; scopeFilter = .all
        filters.resetOpenOnly()
        topicScope = nil; scopeButton.isHidden = true
        previousQuery = ""; previousSelection = nil
        search.stringValue = ""; explicitFolder = false
        search.placeholderString = placeholder
        quickExpanded = uni?.expandQuickAsks ?? false
        paletteScreen = nil
    }

    private func place(width: CGFloat, height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        if paletteScreen == nil {
            paletteScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        }
        guard let f = paletteScreen?.visibleFrame else { return }
        let w = min(width, f.width - 32), h = min(height, f.height - 42)
        let frame = NSRect(x: f.midX - w / 2, y: max(f.minY + 16, f.maxY - f.height * 0.18 - h), width: w, height: h).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func showComposer(height: CGFloat) {
        searchPress = nil
        guard let uni else { return }
        clearLauncherSelection()
        if !composing {
            historySearch.invalidate()
            if !panel.isVisible {
                beginCompactPresentation()
                let front = NSWorkspace.shared.frontmostApplication
                previousApplication = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            }
            closePreview(); dismissTopicPopover(); shortcutsPopover?.close()
            timer?.invalidate(); timer = nil
            artifactBrowser.cancel(); reportSearch.stop(); suggestionRequest?.cancel()
            panel.makeFirstResponder(nil)
            panel.contentView = uni.content
        }
        // Keep the permission pane at the picker's floating level. The handoff
        // orders it out before opening a system prompt or another application.
        place(width: 554, height: height)
        if !panel.isVisible || !panel.isKeyWindow {
            if uni.showingPermissions && !NSApp.isActive { panel.orderFrontRegardless() }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func returnToList() {
        guard panel.isVisible else { show(); return }
        uni?.didHide()
        allowAttachment = true
        panel.makeFirstResponder(nil)
        layoutPicker()
        reload()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        search.selectText(nil)
        startRefresh()
    }

    private func startRefresh() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func layoutPicker() {
        let simple = compact
        panel.level = .floating
        bar.isHidden = simple; sectionHeading.isHidden = simple
        fileDivider.isHidden = simple; artifactBrowser.isHidden = simple
        newButton.isHidden = simple; shortcuts.isHidden = simple
        browseButton.title = simple ? "Browse" : "Collapse"
        browseButton.setAccessibilityLabel(browseButton.title)
        search.font = .systemFont(ofSize: simple ? 17 : 15)
        background.layer?.cornerRadius = simple ? 19 : 14
        if simple {
            topics.isHidden = true; topicDivider.isHidden = true
            filters.layout(for: 638, providerMinimum: 10000)
        }
        if composing { panel.contentView = background }
        place(width: simple ? 638 : 1080, height: simple ? 494 : 594)
        if !simple { filters.layout(for: panel.frame.width, providerMinimum: 820) }
        let narrow = panel.frame.width < 820
        topics.isHidden = simple || narrow; topicDivider.isHidden = simple || narrow
        compactTopics.isHidden = simple || !narrow
        if !simple && narrow { updateCompactTopics() }
        if simple { artifactBrowser.cancel(); wantsFileFocus = false }
        let selectedIndex = table.selectedRow
        reloading = true
        table.reloadData()
        if rows.indices.contains(selectedIndex) { select(selectedIndex) }
        reloading = false
    }

    @objc func toggleBrowse() {
        guard uni != nil, !composing else { return }
        dismissTopicPopover(); closePreview()
        if compact {
            search.stringValue = paletteQuery.text
            scopeFilter = .all
            resultTypes.isHidden = true
        }
        expanded.toggle()
        layoutPicker()
        reload()
        panel.makeFirstResponder(search)
    }
    @objc func toggleQuick() { quickExpanded.toggle(); reload() }
    @objc func askQuery() {
        if lookup != nil { askAfterLookup = true; return }
        if let source = searchSource {
            searchSource = nil
            askAfterLookup = true
            readContext(ask: false, origin: nil, menuSource: source, readSelection: nil)
            return
        }
        let query = paletteQuery.text
        if let selection = launcherSelection {
            uni?.compose(query, selection: selection.text, origin: selection.origin)
        } else if let docs = googleDocument {
            uni?.composeWithDocs(query, target: docs)
        } else {
            uni?.compose(query, missedSelectionIn: missedSelectionIn)
        }
    }
    @objc private func captureArea() { uni?.area() }
    @objc private func attachSelection() {
        guard allowAttachment, let id = selectedRow?.entry?.id, uni?.canAttach(to: id) == true else { return }
        uni?.openThread(id, query: paletteQuery.text, attaching: true)
    }

    func show(browse: Bool = false, activate: Bool = true) {
        searchPress = nil
        guard !launching else { return }
        uni?.cancelDocsCopy()
        clearLauncherSelection()
        if panel.isVisible {
            if composing { returnToList() }
            else { panel.makeKeyAndOrderFront(nil) }
            if browse && compact { toggleBrowse() }
            return
        }
        if composing { panel.contentView = background }
        expanded = browse; scopeFilter = .all
        paletteScreen = nil
        allowAttachment = false
        quickExpanded = uni?.expandQuickAsks ?? false
        uni?.expireQuickAsks()
        // Keep the last snapshot searchable while fresh metadata is collected.
        // Cached conversation metadata does not establish that its tab is still open.
        presentation += 1
        terminalStatusCurrent = false
        filters.resetOpenOnly()
        topicScope = nil; scopeButton.isHidden = true; previousQuery = ""; previousSelection = nil
        search.placeholderString = placeholder; explicitFolder = false
        search.stringValue = ""; reload()
        layoutPicker()
        let front = NSWorkspace.shared.frontmostApplication
        previousApplication = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        // The nonactivating panel keeps the clicked bubble in place and the
        // original app's selection available until the AX lookup completes.
        if activate { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(search)
        updateArtifacts(refresh: true)
        startRefresh()
    }
    func dismissFromOutside() {
        if panel.isVisible, !asking, panel.attachedSheet == nil { onAutoDismiss?() }
        hide(restoreFocus: false)
    }

    func hide(restoreFocus: Bool = true, preservingCapture: Bool = false) {
        searchPress = nil
        clearLauncherSelection()
        guard panel.isVisible, !asking, panel.attachedSheet == nil else { return }
        historySearch.invalidate()
        if composing { uni?.didHide() }
        if !preservingCapture { uni?.endPresentation() }
        allowAttachment = false
        let wasActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        shortcutsPopover?.close()
        closePreview(); dismissTopicPopover()
        panel.orderOut(nil); timer?.invalidate(); timer = nil
        if composing { layoutPicker() }
        paletteScreen = nil
        artifactBrowser.cancel(); reportSearch.stop(); drafts.clear(); displayedDrafts.removeAll()
        suggestionRequest?.cancel(); suggestionSession = nil; suggested = nil
        clearNotice(); fileOpenError = nil
        if restoreFocus && wasActive {
            if let previousApplication { previousApplication.activate(options: []) }
            else if uni == nil { NSApp.hide(nil) }
        }
        previousApplication = nil
        wantsFileFocus = false
    }
    func showFiles(for session: Session) {
        dismissTopicPopover(); closePreview()
        topicScope = nil; scopeButton.isHidden = true; search.placeholderString = placeholder
        if !sessions.contains(where: { $0.key == session.key }) { sessions.append(session) }
        if !settings.providerFilter.includes(session.provider) {
            var value = settings
            value.providerFilter = ProviderFilter(rawValue: session.provider.rawValue) ?? .all
            filters.apply(value)
        }
        show(browse: true); search.stringValue = ""; reload()
        if let row = rows.firstIndex(where: { $0.session?.key == session.key }) { select(row) }
        wantsFileFocus = true
        artifactBrowser.show(folder: session.cwd, refresh: true)
    }
    func owns(_ window: NSWindow) -> Bool {
        window === panel || window.sheetParent === panel || window.parent === panel || window === shortcutsPopover?.contentViewController?.view.window || window === topicPopover?.contentViewController?.view.window
    }
    func windowDidResignKey(_ notification: Notification) {
        if !composing && shortcutsPopover?.isShown != true && topicPopover == nil {
            // A key-window transition can dismiss the panel between taps.
            // Outside clicks and explicit dismissals cancel the gesture.
            let press = searchPress
            dismissFromOutside()
            searchPress = press
        }
    }
    func terminalExited() {
        // Removing the local row may have started a scan before the PTY
        // exited. Let refresh discard that result and request a new one.
        if loading { generation += 1 }
        else if panel.isVisible { refresh() }
    }

    func refresh() {
        guard !loading else { return }; loading = true
        refreshError = nil
        let request = generation
        loadHistory { [weak self] result in
            guard let self else { return }; self.loading = false
            guard request == self.generation else {
                self.refresh(); return
            }
            switch result {
            case .success(let payload):
                if self.sessions != payload.sessions { self.historySearch.invalidate(keepResults: true) }
                self.sessions = payload.sessions; self.issues = payload.issues
                if let target = self.filingSession,
                   payload.topicCatalog?.topics != self.topicCatalog?.topics ||
                    payload.sessions.first(where: { $0.key == target.key }).map({ $0.topic != target.topic }) ?? true {
                    self.dismissTopicPopover()
                }
                self.topicCatalog = payload.topicCatalog
                if let form = self.topicCreation {
                    if let catalog = self.topicCatalog, catalog.discoveryIssue == nil {
                        form.update(existingNames: catalog.topics.map(\.name))
                    } else { self.dismissTopicPopover() }
                }
                if let scope = self.topicScope, let catalog = payload.topicCatalog, !catalog.topics.contains(scope) {
                    self.topicScope = nil; self.scopeButton.isHidden = true
                    self.search.placeholderString = self.placeholder
                }
                self.terminalTargets = payload.terminalTargets
                self.terminalStatusCurrent = payload.terminalTargets != nil
                self.terminalInventoryComplete = payload.terminalInventoryComplete
                self.installedProviders = payload.installedProviders; self.hasLoaded = true
            case .failure(let error): self.refreshError = error.localizedDescription; self.terminalTargets = nil; self.terminalStatusCurrent = false
            }
            if self.panel.isVisible {
                self.drafts.check(self.terminalTargets.map { Array($0.values) } ?? [], embedded: self.embeddedDrafts())
                self.updateDrafts()
            }
            // Finishing while hidden still warms the next opening.
            self.reload()
            if self.panel.isVisible { self.updateArtifacts(refresh: true) }
        }
    }
    func reload() {
        reloading = true
        defer { reloading = false; if panel.isVisible { updateArtifacts() } }
        let keep = selectedRow?.key
        let previousRows = rows, previousEvidence = evidence
        filters.topicScope = topicScope != nil
        // Filters are only visible in Browse. The compact list always includes both
        // enabled providers, so a saved filter cannot hide an alert or a search hit.
        let selection = compact
            ? SessionFilters.Selection(providers: settings.enabledProviders, provider: .all, cutoff: 0, openOnly: false)
            : filters.selection
        let spec = paletteQuery
        if topicScope == nil {
            let hint = spec.scope == .all ? placeholder : "Search " + spec.scope.rawValue.lowercased() + "…"
            if search.placeholderString != hint { search.placeholderString = hint }
        }
        let query = spec.text
        let providers = selection.providers.filter(selection.provider.includes)
        // Linked provider sessions supply live status even in Asks. Only Ask
        // conversations can produce a search hit in that scope.
        let scoped = spec.asks ? sessions.filter {
            selection.includes($0, open: isOpen($0)) && (topicScope == nil || $0.topic == topicScope)
        } : []
        let entries: [PaletteEntry]
        var base: [SessionRow]
        if compact, let uni, spec.asks, !query.isEmpty, panel.isVisible, !composing {
            let hits = historySearch.search(query, sessions: scoped, providers: providers,
                                            topic: topicScope, includeChats: spec.chats, snapshot: uni.paletteHistory()) { [weak self] in
                guard let self, self.panel.isVisible, !self.composing else { return }
                self.reload()
            }
            entries = hits.local
            base = hits.native
        } else {
            historySearch.invalidate()
            entries = spec.asks ? uni?.historyEntries(query, providers: providers, topic: topicScope) ?? [] : []
            let candidates = spec.chats ? scoped.filter { selection.inRange($0.mtime, open: isOpen($0)) } : []
            base = sessionRows(candidates, query: query, recent: recent, tree: false, includeTopicNames: false)
        }
        let quickCount = selection.openOnly ? 0 : entries.filter(\.quick).count
        quickButton.isHidden = quickCount == 0 || spec.active
        quickButton.title = (quickExpanded ? "Hide quick asks" : "Quick asks") + " (\(quickCount))"
        quickButton.toolTip = quickExpanded ? "Collapse quick asks" : "Show quick asks"
        quickButton.setAccessibilityLabel(quickButton.title)
        if spec.chats, !query.isEmpty, selection.cutoff > 0 {
            let earlier = sessionRows(scoped.filter { !selection.inRange($0.mtime, open: isOpen($0)) },
                                      query: query, recent: recent, tree: false, includeTopicNames: false)
            if !earlier.isEmpty {
                base.append(SessionRow(label: "Earlier"))
                base += earlier
            }
        }
        evidence.removeAll(keepingCapacity: true)
        if panel.isVisible, !composing, spec.chats, !query.isEmpty {
            reportSearch.search(scoped)
            let ordinary = Set(base.compactMap { $0.session?.key })
            var related = [(session: Session, action: ReportReference.Action)]()
            for session in scoped {
                var hits = reportSearch.matches(query, for: session)
                if !query.contains("/"), let topic = session.topic, topic.name.localizedStandardContains(query) {
                    hits = hits.filter { !$0.path.hasPrefix(topic.folder + "/") || String($0.path.dropFirst(topic.folder.count)).localizedStandardContains(query) }
                }
                guard let best = hits.first else { continue }
                evidence[session.key] = hits
                if !ordinary.contains(session.key) { related.append((session, best.action)) }
            }
            if !related.isEmpty {
                base.append(SessionRow(label: "Sessions referencing matching files · all dates"))
                related.sort {
                    $0.action == $1.action ? $0.session.mtime > $1.session.mtime : $0.action.rawValue < $1.action.rawValue
                }
                base += related.map { SessionRow(session: $0.session) }
            }
        } else { reportSearch.stop() }
        let openKeys = Set(scoped.filter(isOpen).map(\.key))
        let visible = entries.filter { item in
            let active = item.running || item.failed || item.unread || item.draft || openKeys.contains(item.nativeKey ?? "")
            if selection.openOnly && !item.running && !openKeys.contains(item.nativeKey ?? "") { return false }
            // All includes read Asks too. Keep them out of the workspace browser
            // and the unfiltered Chats list until explicitly promoted.
            if item.asksOnly && !active && query.isEmpty && (!compact || spec.scope == .chats) { return false }
            if item.quick { return quickExpanded || spec.active }
            return !query.isEmpty || item.pinned || selection.inRange(item.date.timeIntervalSince1970, open: active)
        }
        if uni == nil {
            rows = base.map { PaletteRow(session: $0.session, label: $0.label) }
        } else {
            rows = PaletteRow.combined(base, sessions: scoped, entries: visible, recent: recent,
                                       searching: !query.isEmpty, finished: finishedKeys)
        }
        let sessionCount = rows.filter(\.selectable).count
        exactTopic = topicScope == nil && !query.isEmpty ? topicCatalog?.named(query) : nil
        let matches = (topicCatalog?.topics ?? []).filter {
            topicScope != nil || query.isEmpty || $0 == exactTopic || $0.name.localizedStandardContains(query)
        }
        resultTypes.isHidden = !compact
        resultTypes.selectedSegment = PaletteScope.allCases.firstIndex(of: spec.scope) ?? 0
        if compact, panel.isVisible, !composing, spec.active {
            let shownTopics = spec.topics && topicScope == nil ? matches : []
            if spec.files {
                let folders = selection.artifactFolders(sessions: sessions, topics: topicCatalog?.topics ?? [],
                    allSessions: topicScope == nil, topic: topicScope, folder: nil)
                artifactBrowser.showSearch(query: query, folders: folders, topic: topicScope?.name,
                                           allowEmpty: spec.scope == .files)
            } else if artifactBrowser.isGlobalSearch { artifactBrowser.cancel() }
            let files = spec.files ? artifactBrowser.files : []
            rows = PaletteRow.searchResults(rows, query: query, topics: shownTopics, files: files,
                                            contentMatches: artifactBrowser.contentMatches, asksOnly: spec.scope == .asks)
        } else if compact && artifactBrowser.isGlobalSearch {
            artifactBrowser.cancel()
        }
        if !compactTopics.isHidden { updateCompactTopics() }
        let choices: [PickerTopics.Choice] = [.all] + matches.map { .topic($0, detail: "") }
        topics.display(choices, filing: false, highlight: topicScope ?? exactTopic,
                       selectFirst: topicScope == nil && !query.isEmpty && sessionCount == 0)
        topics.newTopicButton.isEnabled = canCreateTopic
        topics.newTopicButton.toolTip = topicCatalog?.discoveryIssue ?? "Create a topic folder without attaching a session"
        createButton.isHidden = compact || !canCreateTopic || topicScope != nil || !TopicLibrary.isValidName(query) || !matches.isEmpty || sessionCount > 0
        let nextStatus = Dictionary(rows.compactMap { row -> (String, Bool)? in
            guard let s = row.session, let status = terminalOpen(for: s) else { return nil }
            return (s.key, status)
        }, uniquingKeysWith: { first, _ in first })
        let minute = Int(Date().timeIntervalSince1970 / 60)
        let samePositions = rows.count == previousRows.count && zip(previousRows, rows).allSatisfy {
            $0.key == $1.key && $0.label == $1.label
        }
        if !samePositions || displayedRecent != recent {
            table.reloadData()
        } else {
            let changed = IndexSet(rows.indices.filter { i in
                guard let key = rows[i].key else { return false }
                let ageChanged = minute != displayedMinute && rows[i].session.map {
                    ageString($0.mtime) != ageString($0.mtime, now: Double(displayedMinute * 60))
                } == true
                return previousRows[i] != rows[i] || ageChanged || nextStatus[key] != rowStatus[key] || previousEvidence[key] != evidence[key]
            })
            if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: [0]) }
        }
        rowStatus = nextStatus; displayedMinute = minute; displayedRecent = recent
        count.stringValue = String(sessionCount)
        let hasHits = rows.contains(where: \.selectable)
        askPrompt.isHidden = !compact || !spec.active || hasHits || historySearch.searching
        askPrompt.isEnabled = spec.scope == .all
        askPrompt.title = spec.scope == .all ? "Review question   ↵" : "No matching " + spec.scope.rawValue.lowercased()
        if spec.scope == .asks && query.isEmpty { askPrompt.title = "No asks yet" }
        askPrompt.image = spec.scope == .all ? NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) : nil
        if spec.scope == .files && artifactBrowser.searchingFiles { askPrompt.isHidden = true }
        if hasHits || (compact && spec.active) { empty.show(nil) }
        else if refreshError != nil { empty.show(.retry) }
        else if !hasLoaded { empty.show(.loading) }
        else {
            let hasSessions = !scoped.isEmpty || sessions.contains {
                selection.providers.contains($0.provider) && (topicScope == nil || $0.topic == topicScope)
            }
            empty.show(.resolve(filters: filters, installed: installedProviders, query: query, hasSessions: hasSessions,
                                matchesProvider: !scoped.isEmpty, scoped: topicScope != nil, searchingFiles: reportSearch.searching))
        }
        let selectedRow = keep.flatMap { key in rows.firstIndex { $0.key == key } } ?? rows.firstIndex { $0.selectable }
        if let selectedRow, table.selectedRow != selectedRow { select(selectedRow) }
        if selectedRow == nil { table.deselectAll(nil) }
        updateSearchTarget()
        updateSuggestion()
        updateFooter()
    }

    private func recoverSessions(_ mode: SessionEmptyState.Mode) {
        switch mode {
        case .setup:
            hide(restoreFocus: false)
            (onProviderSetup ?? onSettings)?()
            return
        case .first: newInScope(); return
        case .search, .searchingFiles: updateQuery("")
        case .allSessions: leaveTopic()
        case .saved: filters.toggleOpenOnly()
        case .providers: filters.selectProvider(.all)
        case .dates: filters.showAllDates()
        case .retry: refresh()
        case .loading: return
        }
        panel.makeFirstResponder(search)
    }

    private func updateArtifacts(refresh: Bool = false) {
        guard !compact && !composing else { return }
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preview == nil else { return }
        if let topic = topicScope {
            fileScope.isHidden = selected?.cwd == nil || selected?.cwd == topic.folder
            fileScope.toolTip = explicitFolder ? "Show topic files" : "Show session files"
            if explicitFolder, let session = selected { artifactBrowser.show(folder: session.cwd, refresh: refresh) }
            else {
                let folders = topic.artifactFolders(sessions: sessions)
                if folders.count == 1 && query.isEmpty { artifactBrowser.show(folder: topic.folder, refresh: refresh) }
                else {
                    if refresh { artifactBrowser.invalidateSearch() }
                    artifactBrowser.showSearch(query: query, folders: folders, topic: topic.name)
                }
            }
            return
        }
        fileScope.isHidden = query.isEmpty || selected == nil
        let globalSearch = !query.isEmpty && (selected == nil || !explicitFolder)
        fileScope.toolTip = globalSearch ? "Show session files" : "Search files across sessions"
        artifactWidth.constant = min(globalSearch ? 330 : 280, max(180, panel.frame.width * 0.29))
        if !globalSearch { artifactBrowser.show(folder: selected?.cwd, refresh: refresh) }
        else {
            // Date filters apply to conversation history. Global file search
            // includes all known folders for the selected providers.
            let folders = sessions.filter { settings.enabledProviders.contains($0.provider) && settings.providerFilter.includes($0.provider) }
                .sorted { $0.mtime > $1.mtime }.map(\.cwd)
            artifactBrowser.showSearch(query: query, folders: folders + (topicCatalog?.topics.map(\.folder) ?? []))
        }
    }
    private var searchFocused: Bool {
        guard let responder = panel.firstResponder else { return false }
        return responder === search || responder === search.currentEditor()
    }

    private var searchTarget: SessionTopic? {
        guard !compact, searchFocused, filingSession == nil else { return nil }
        return exactTopic ?? selectedTopic
    }

    private func updateSearchTarget() {
        let target = searchTarget
        topicHint.isHidden = target == nil
        if let target { topicHint.setAccessibilityLabel("Press Return to browse topic " + target.name) }
        topics.isSearchTarget = target != nil
        topics.redrawSelection()
        table.selectedRowIndexes.forEach { table.rowView(atRow: $0, makeIfNecessary: false)?.needsDisplay = true }
    }

    var selectedTopic: SessionTopic? { compact ? selectedRow?.topic : (topicScope == nil && selectedRow == nil && filingSession == nil ? topics.selected?.topic : nil) }
    var selected: Session? { table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].session : nil }
    func select(_ row: Int) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row) }
    func move(_ delta: Int) {
        if searchTarget != nil, selected != nil {
            panel.makeFirstResponder(table)
            if abs(delta) == 1 { return }
        }
        if let row = SessionNavigation.row(from: table.selectedRow, by: delta, count: rows.count, selectable: { rows[$0].selectable }) {
            select(row)
        }
    }
    func handle(_ event: NSEvent) -> Bool {
        searchPress = nil
        if composing { return uni?.handle(event) ?? false }
        if event.keyCode == 53, panel.attachedSheet != nil || (panel.firstResponder as? NSTextView)?.hasMarkedText() == true {
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if uni != nil && preview == nil && modifiers == .command {
            switch event.keyCode {
            case 11: toggleBrowse(); return true
            case 45: if !event.isARepeat { uni?.compose("") }; return true
            case 36, 76:
                if let file = selectedArtifact { openFile(file) }
                else if !attachButton.isHidden { attachSelection() }
                else if let s = selected { activateNative(s, fresh: false) }
                else { askQuery() }
                return true
            default: break
            }
        }
        let command = event.modifierFlags.contains(.command)
        let control = event.modifierFlags.contains(.control)
        let responder = panel.firstResponder
        let inSearch = responder === search || (responder != nil && responder === search.currentEditor())
        let navigatingSessions = responder === table || inSearch
        let plainArrow = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        var paneArrow: Bool { plainArrow && (responder === table || (inSearch && search.stringValue.isEmpty)) }
        if let preview {
            if let reader = preview.textReader {
                if command, event.keyCode == 3 { reader.findOnPage(); return true }
                if reader.finding, (responder as? NSTextView)?.isFieldEditor == true { return false }
            }
            if event.keyCode == 53 || event.keyCode == 49 { closePreview(); return true }
            if event.keyCode == 123 || event.keyCode == 124 {
                preview.move(event.keyCode == 123 ? -1 : 1); return true
            }
            return false
        }
        if compact && modifiers == [.shift, .command] && event.keyCode == 45 { toggleBrowse() }
        if filters.handle(event) {
            if compact { toggleBrowse() }
            return true
        }
        // Other controls retain their native arrows, Return, Tab and Shift-Tab.
        if [36, 76, 125, 126, 121, 116, 115, 119].contains(event.keyCode), (!navigatingSessions || !event.modifierFlags.intersection([.control, .option, .command]).isEmpty) { return false }
        switch event.keyCode {
        case 53:
            hide()
        case 17 where command: if let selected { beginFiling(selected) }
        case 36, 76:
            if !event.modifierFlags.contains(.shift), let searchTarget {
                openTopic(searchTarget); return true
            }
            if selectedRow == nil && uni != nil && inSearch && !search.stringValue.isEmpty && compact {
                if paletteQuery.scope == .all && !historySearch.searching { askQuery() }
                return true
            }
            if !compact, selectedRow == nil, selectedTopic == nil, artifactBrowser.isGlobalSearch, !event.modifierFlags.contains(.shift) { artifactBrowser.openSelected() }
            else { activateSelected(fresh: event.modifierFlags.contains(.shift)) }
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1
            if !compact && selectedTopic != nil {
                if !topics.isHidden { topics.focus() }
                topics.move(step)
                if topics.isListFocused { followHighlightedTopic() } else { updateArtifacts() }
            } else if selectedRow != nil {
                move(step)
                panel.makeFirstResponder(table)
            } else if !compact && step > 0 && artifactBrowser.isGlobalSearch { return artifactBrowser.focusFiles() }
        case 49 where compact && responder === table && plainArrow:
            guard let file = selectedArtifact else { return false }
            showPreview(file)
        case 123 where paneArrow:
            if compact { toggleBrowse() }
            if topics.isHidden { return panel.makeFirstResponder(compactTopics) }
            guard topics.focus() else { return false }
            followHighlightedTopic()
            return true
        case 124 where plainArrow && (topics.isListFocused || responder === compactTopics):
            return panel.makeFirstResponder(table)
        case 124 where paneArrow:
            if compact { toggleBrowse() }
            return artifactBrowser.focusFiles()
        case 121: move(10)
        case 116: move(-10)
        case 115: move(-rows.count)
        case 119: move(rows.count)
        case 45 where command && !control && !event.modifierFlags.contains(.shift):
            if !event.isARepeat { newInScope() }
        case 15 where command: reportSearch.stop(); artifactBrowser.invalidateSearch(); refresh()
        case 3 where command: panel.makeFirstResponder(search); search.selectText(nil)
        case 43 where command: settingsClicked()
        case 44 where command: showShortcuts()
        default: return false
        }
        return true
    }
    @objc func toggleFileScope() {
        if topicScope != nil { explicitFolder.toggle() }
        else {
            explicitFolder = artifactBrowser.isGlobalSearch
        }
        updateArtifacts()
        panel.makeFirstResponder(search)
    }
    func controlTextDidChange(_ obj: Notification) { updateQuery(search.stringValue) }
    @objc private func changeScope() {
        let index = resultTypes.selectedSegment
        if PaletteScope.allCases.indices.contains(index) { selectScope(PaletteScope.allCases[index]) }
    }
    func selectScope(_ scope: PaletteScope) {
        let text = paletteQuery.text
        updateQuery(text, scope: scope)
        panel.makeFirstResponder(search)
        if let editor = search.currentEditor() {
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        }
    }
    func updateQuery(_ query: String, scope: PaletteScope? = nil) {
        let parsed = PaletteQuery(query)
        if let scope { scopeFilter = scope }
        else if parsed.prefixed || parsed.text.isEmpty { scopeFilter = .all }
        search.stringValue = query; explicitFolder = false; fileOpenError = nil
        if filingSession == nil {
            reloading = true; table.deselectAll(nil); reloading = false
        }
        reload()
    }
    func selectFilter(_ filter: ProviderFilter) { filters.selectProvider(filter) }
    @objc private func browseSessionFiles() {
        if compact, table.clickedRow >= 0 {
            if NSApp.currentEvent?.type == .leftMouseUp { clicked() }
            return
        }
        guard table.clickedRow >= 0, selected != nil, topicScope == nil, filingSession == nil else { return }
        explicitFolder = true; updateArtifacts()
    }
    @objc func clicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), rows[row].selectable else { return }
        select(row); activateSelected(fresh: NSEvent.modifierFlags.contains(.shift))
    }
    @objc func showShortcuts() {
        if shortcutsPopover?.isShown == true { shortcutsPopover?.close(); return }
        guard panel.isVisible else { return }
        var reference: [(String, String)] = [
            (settings.hotkeyLabel, "Search · press twice quickly for a new dated session"),
            ("⌘K", "Toggle Sessions in the workspace"),
            ("⌘B", "Show topics, filters and files"),
            ("⌘↩", "Expand an answer in the workspace"),
            ("⌥⇥ / ⌥⇧⇥", "Cycle active Terminal sessions; release Option to switch"),
            ("⌘F", "Return to search"),
            ("↑ / ↓", "Select a topic, file or conversation"),
            ("Page Up / Down", "Move ten sessions"),
            ("Home / End", "First / last session"),
            ("↵", "Open selected session"),
            ("← / →", "Move between lists or edit the search text"),
            ("Space", "Preview the selected file"),
            ("⇧↵", topicScope == nil ? "Start clean in the selected folder" : "Start in this topic"),
            ("⌃⇥", "Switch Recent / Folders"),
            ("⇧⌘O", "Show only open sessions"),
            ("⇥ / ⇧⇥", "Move keyboard focus"),
            ("⌘← / ⌘→", "Change date range"),
            ("⌘N", "New question")
        ]
        if uni?.areaShortcutAvailable == true { reference.insert(("⇧⌥4", "Capture a screen area"), at: 1) }
        if askShortcutAvailable { reference.insert(("⌥⇧Space", "Ask about a selection or the current search"), at: 1) }
        if settings.enabledProviders.count > 1 {
            reference += [("⌘1 / ⌘2 / ⌘3", "All / Claude / Codex filter"), ("⌘⇧N", "Choose provider for new sessions")]
        }
        reference += [("⌘R", "Refresh sessions"), ("⎋", "Close picker or cancel dialog"),
                      ("⌘T", "File selected session in a topic"), ("⌘,", "Settings"), ("⌘/", "Show / hide shortcuts"), ("⌘Q", "Quit CCS")]
        let title = NSTextField(labelWithString: "Keyboard shortcuts")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let cells = reference.map { key, action -> [NSView] in
            let keyLabel = NSTextField(labelWithString: key), label = NSTextField(labelWithString: action)
            keyLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            return [keyLabel, label]
        }
        let grid = NSGridView(views: cells); grid.columnSpacing = 14; grid.rowSpacing = 7
        grid.column(at: 0).xPlacement = .trailing
        let stack = NSStackView(views: [title, grid]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        let controller = NSViewController(); controller.view = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false; controller.view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor, constant: -14)])
        controller.view.setFrameSize(NSSize(width: stack.fittingSize.width + 32, height: stack.fittingSize.height + 28))
        let popover = NSPopover(); popover.contentViewController = controller
        popover.behavior = .transient; popover.animates = false; shortcutsPopover = popover
        let anchor = compact ? browseButton : shortcuts
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
    @objc func settingsClicked() { onSettings?() }
    func activateSelected(fresh: Bool) {
        if let file = selectedArtifact { openFile(file); return }
        if let topic = selectedTopic { openTopic(topic); return }
        if fresh, topicScope != nil { startTopic(); return }
        if !fresh, let entry = selectedRow?.entry, let uni {
            if let native = selected, uni.ownsSession(native.key) && !entry.failed && !entry.unread && !entry.draft {
                activateNative(native, fresh: false)
            } else {
                uni.openThread(entry.id, query: paletteQuery.text)
            }
            return
        }
        guard let s = selected else { return }
        activateNative(s, fresh: fresh)
    }
    private func activateNative(_ s: Session, fresh: Bool) {
        if !fresh, onFocus?(s) == true { if !composing { hide(restoreFocus: false) }; return }
        if openInternally(fresh ? .new(.fresh(s)) : .resume(s)) { return }
        confirmActivation(s, fresh: fresh, inPicker: true) { [weak self] fresh in self?.activate(s, fresh: fresh) }
    }
    private func openInternally(_ request: WorkspaceLaunch) -> Bool {
        guard settings.defaultTerminalID == nil, let onOpenWorkspace else { return false }
        let screen = panel.isVisible ? panel.screen : NSScreen.main
        // The second shortcut hands focus straight to the workspace. Animating
        // orderOut here can block the main thread for roughly 300 ms.
        let animation = panel.animationBehavior
        if case .new(.dated) = request { panel.animationBehavior = .none }
        hide(restoreFocus: false)
        panel.animationBehavior = animation
        onOpenWorkspace(request, screen)
        return true
    }
    func resumeFromReport(_ session: Session, completion: ((Bool) -> Void)? = nil) {
        confirmActivation(session, fresh: false, inPicker: false, offerFresh: completion == nil, onCancel: { completion?(false) }) { [weak self] fresh in
            self?.engine.perform({ service, _ in try service.activate(session, fresh: fresh) }) {
                if case .failure(let error) = $0 { showError(error); completion?(false) }
                else { completion?(!fresh) }
            }
        }
    }
    private func confirmActivation(_ s: Session, fresh: Bool, inPicker: Bool, offerFresh: Bool = true, onCancel: (() -> Void)? = nil, activate: @escaping (Bool) -> Void) {
        if s.isLarge && !fresh {
            asking = true
            let alert = NSAlert(); alert.messageText = "Resume a large session?"
            alert.informativeText = "\(s.turns) prompts\(s.cost.map { " · $\(formattedCost($0)) recorded" } ?? ""). Resuming includes the saved conversation in future prompts."
            if offerFresh { alert.informativeText += " A clean session starts empty in \(shortPath(s.cwd))." }
            alert.addButton(withTitle: "Resume")
            if offerFresh { alert.addButton(withTitle: "Start clean here") }
            alert.addButton(withTitle: "Cancel")
            alert.buttons.last?.keyEquivalent = "\u{1b}"
            let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                guard let self else { return }; self.asking = false
                if response == .alertFirstButtonReturn { activate(false) }
                else if offerFresh && response == .alertSecondButtonReturn { activate(true) }
                else { onCancel?(); if inPicker { self.panel.makeFirstResponder(self.search) } }
            }
            if inPicker { alert.beginSheetModal(for: panel, completionHandler: respond) }
            else { NSApp.activate(ignoringOtherApps: true); respond(alert.runModal()) }
        } else { activate(fresh) }
    }
    func activate(_ s: Session, fresh: Bool) {
        let target = terminalTargets?[s.key], candidates = sessions
        hide(restoreFocus: fresh || target == nil)
        engine.perform({ service, _ in
            if !fresh, let target { try service.activate(s, target: target, sessions: candidates) }
            else { try service.activate(s, fresh: fresh) }
        }) { if case .failure(let error) = $0 { showError(error) } }
    }
    @objc private func newInScope() {
        guard !asking, !launching else { return }
        if topicScope != nil { startTopic() } else { newSession() }
    }
    func newSession() {
        guard !asking, !launching else { return }
        if openInternally(.new(.dated(settings.newProvider))) { return }
        launching = true; hide()
        let preferences = settings
        let cli = AppInstallation.cli.path
        engine.perform({ service, env in try NewSessions(service: service, settings: preferences, environment: env).start(cliPath: cli) }) { [weak self] result in
            self?.launching = false
            if case .failure(let error) = result { showError(error) }
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !reloading, let filingSession, selected?.key != filingSession.key { dismissTopicPopover() }
        if !reloading, panel.isVisible {
            explicitFolder = topicScope == nil && selected != nil
            updateArtifacts(); updateSuggestion(); updateFooter()
        }
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].selectable }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { !rows[row].selectable }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].selectable ? 48 : 26 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = PickerRow()
        view.activeSelection = { [weak self] in
            guard let self else { return false }
            return self.panel.firstResponder === self.table || (self.searchFocused && self.searchTarget == nil)
        }
        return view
    }
    private func isOpen(_ session: Session) -> Bool {
        terminalOpen(for: session) == true || (session.provider == .claude && session.live != nil)
    }

    private func terminalOpen(for session: Session) -> Bool? {
        let matched = terminalTargets?[session.key] != nil
        return terminalStatusCurrent && (matched || terminalInventoryComplete) ? matched : nil
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = rows[row]
        if record.selectable && (compact || record.entry != nil || record.topic != nil) {
            let s = record.session
            return PaletteCell(record, finished: s.map { finishedKeys.contains($0.key) } == true,
                               open: s.map(isOpen) == true)
        }
        if let s = rows[row].session {
            let open = terminalOpen(for: s)
            let cell = SessionCell(session: s, recent: recent, terminalOpen: open, unattended: finishedKeys.contains(s.key), references: evidence[s.key] ?? [], possibleDraft: open == true && drafts.keys.contains(s.key),
                                   topicActions: true, suggested: suggestionSession?.key == s.key ? suggested : nil)
            if let topic = s.topic { cell.onOpenTopic = { [weak self] in self?.openTopic(topic) } }
            cell.onManageTopic = { [weak self] button in self?.beginFiling(s, anchor: button) }
            if suggestionSession?.key == s.key, let suggested {
                cell.onAcceptSuggestion = { [weak self] in self?.performFiling(.topic(suggested, detail: ""), for: s) }
            }
            return cell
        }
        let label = NSTextField(labelWithString: rows[row].label); label.font = .systemFont(ofSize: 11, weight: .semibold); label.textColor = .secondaryLabelColor; label.lineBreakMode = .byTruncatingMiddle
        return label
    }
}

extension Popup {
    private func followHighlightedTopic() {
        guard let choice = topics.selected, choice.topic != topicScope else { return }
        setTopicScope(choice.topic)
    }
    func openTopic(_ topic: SessionTopic) {
        setTopicScope(topic)
        panel.makeFirstResponder(search)
    }
    @objc func leaveTopic() {
        setTopicScope(nil)
        panel.makeFirstResponder(search)
    }
    private func setTopicScope(_ topic: SessionTopic?) {
        dismissTopicPopover()
        if let topic {
            if topicScope == nil {
                previousQuery = search.stringValue
                previousSelection = selected?.key
            }
            topicScope = topic; scopeButton.title = topic.name + " ×"; scopeButton.isHidden = false
            search.placeholderString = "Search in " + topic.name
            updateQuery("")
            return
        }
        guard topicScope != nil else { updateQuery(""); return }
        topicScope = nil; scopeButton.isHidden = true
        search.placeholderString = placeholder
        updateQuery(previousQuery)
        if let previousSelection, let i = rows.firstIndex(where: { $0.session?.key == previousSelection }) { select(i) }
    }
    func topicChanged(_ session: Session, catalog: TopicCatalog) {
        historySearch.invalidate()
        topicCatalog = catalog
        if let i = sessions.firstIndex(where: { $0.key == session.key }) { sessions[i] = catalog.applying(to: sessions[i]) }
        generation += 1; reload(); refresh()
    }
    @objc private func startTopic() {
        guard let topic = topicScope else { return }
        let provider = settings.newProvider
        if openInternally(.new(.topic(topic, provider))) { return }
        hide()
        engine.perform({ service, _ in try service.startTopic(topic, provider: provider) }) {
            if case .failure(let error) = $0 { showError(error) }
        }
    }
    @objc private func beginTopicCreation(_ anchor: NSView) {
        guard canCreateTopic, let catalog = topicCatalog else { return }
        dismissTopicPopover()
        let form = TopicCreationForm(attaching: false)
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggest = topicScope == nil && TopicLibrary.isValidName(query) && catalog.named(query) == nil
        form.prepare(existingNames: catalog.topics.map(\.name), suggestedName: suggest ? query : "")
        form.onCreate = { [weak self, weak form] name in
            guard let self, let form, self.topicCreation === form else { return }
            self.dismissTopicPopover()
            self.createTopic(named: name)
        }
        form.onCancel = { [weak self, weak form] in
            guard let self, let form, self.topicCreation === form else { return }
            self.dismissTopicPopover()
        }
        let controller = NSViewController()
        let stack = NSStackView(views: [form])
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        form.widthAnchor.constraint(equalToConstant: TopicCreationForm.preferredWidth).isActive = true
        controller.view = stack
        controller.preferredContentSize = stack.fittingSize
        topicCreation = form
        showTopicPopover(controller, relativeTo: anchor.bounds, of: anchor)
        form.focus()
    }

    @objc private func createFromSearch() {
        guard !createButton.isHidden else { return }
        createTopic(named: search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func createTopic(named name: String) {
        guard canCreateTopic, TopicLibrary.isValidName(name), topicCatalog?.named(name) == nil else { return }
        let request = generation, picker = presentation, scope = topicScope, query = search.stringValue
        creatingTopic = true
        reload()
        engine.perform({ service, _ in try service.topicLibrary.create(name) }) { [weak self] result in
            guard let self else { return }
            self.creatingTopic = false
            switch result {
            case .success(let topic):
                // A slow folder creation must not steal focus from a later search.
                if self.panel.isVisible, self.presentation == picker, self.generation == request, self.topicScope == scope,
                   self.search.stringValue == query {
                    self.openTopic(topic)
                }
                self.generation += 1
                self.refresh()
            case .failure(let error): self.reload(); showError(error, window: self.panel)
            }
        }
    }
}

extension Popup {
    private func updateSuggestion() {
        let candidate = panel.isVisible && !compact && !composing ? selected.flatMap { $0.topic == nil ? $0 : nil } : nil
        let folders = topicCatalog?.topics ?? []
        guard candidate != suggestionSession || folders != suggestionFolders else { return }
        let former = suggestionSession?.key
        suggestionRequest?.cancel(); suggestionSession = candidate; suggestionFolders = folders; suggested = nil
        if let former { redrawSession(former) }
        guard let candidate, let catalog = topicCatalog, !folders.isEmpty else { return }
        let request = Operation(); suggestionRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !request.isCancelled else { return }
            self.engine.loadTopicSuggestion(candidate, catalog: catalog, operation: request) { [weak self] result in
                guard let self, !request.isCancelled, self.selected?.key == candidate.key else { return }
                self.suggested = try? result.get()
                if self.suggested != nil { self.redrawSession(candidate.key) }
            }
        }
    }

    private func redrawSession(_ key: String) {
        if let i = rows.firstIndex(where: { $0.session?.key == key }) {
            table.reloadData(forRowIndexes: [i], columnIndexes: [0])
        }
    }

    func beginFiling(_ session: Session, anchor: NSButton? = nil) {
        guard !filingBusy, let catalog = topicCatalog, let row = rows.firstIndex(where: { $0.session?.key == session.key }) else { return }
        dismissTopicPopover()
        let rect = anchor.map { table.convert($0.bounds, from: $0) } ?? table.rect(ofRow: row)
        select(row)
        let controller = TopicChooser(session: session, catalog: catalog)
        controller.list.onPick = { [weak self, weak controller] choice in
            guard let self, let controller, self.chooser === controller, self.filingSession?.key == session.key else { return }
            self.performFiling(choice, for: session)
        }
        controller.onCancel = { [weak self] in self?.dismissTopicPopover() }
        filingSession = session; chooser = controller
        showTopicPopover(controller, relativeTo: NSRect(x: rect.maxX - 24, y: rect.minY, width: 24, height: rect.height), of: table)
        if !controller.field.isHidden { controller.view.window?.makeFirstResponder(controller.field) }
    }

    private func showTopicPopover(_ controller: NSViewController, relativeTo rect: NSRect, of anchor: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient; popover.animates = false; popover.delegate = self
        topicPopover = popover
        popover.contentViewController = controller
        popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === topicPopover else { return }
        filingSession = nil; chooser = nil; topicCreation = nil; topicPopover = nil
    }
    private func dismissTopicPopover() {
        let restoreSearch = topicCreation != nil
        topicPopover?.close()
        filingSession = nil; chooser = nil; topicCreation = nil; topicPopover = nil
        if restoreSearch { panel.makeFirstResponder(search) }
    }
    private func performFiling(_ choice: PickerTopics.Choice, for session: Session, undoing: Bool = false) {
        guard !filingBusy, choice != .all else { return }
        filingBusy = true; dismissTopicPopover(); clearNotice(); updateFooter()
        engine.perform({ service, _ in
            try service.applyTopicChoice(choice, to: session)
        }) { [weak self] result in
            guard let self else { return }; self.filingBusy = false
            switch result {
            case .success(let catalog):
                let updated = catalog.applying(to: session)
                if self.panel.isVisible {
                    if undoing { self.feedback = "Filing undone" }
                    else if case .remove = choice {
                        self.feedback = "Removed from " + (session.topic?.name ?? "topic")
                        if let former = session.topic, updated.topic == nil {
                            self.undoAction = (updated, .topic(former, detail: ""))
                        }
                    } else if updated.topic != nil {
                        self.feedback = catalog.filingSummary(for: session)
                        self.undoAction = (updated, .remove("Undo filing"))
                    }
                    self.noticeTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
                        self?.clearNotice(); self?.updateFooter()
                    }
                }
                self.topicChanged(session, catalog: catalog); self.onTopicChange?(session, catalog)
            case .failure(let error): self.updateFooter(); showError(error, window: self.panel)
            }
        }
    }
    private func clearNotice() {
        noticeTimer?.invalidate(); noticeTimer = nil; feedback = ""; undoAction = nil; undo.isHidden = true
    }
    @objc private func undoLastFiling() {
        if let undoAction { performFiling(undoAction.choice, for: undoAction.session, undoing: true) }
    }
    private func updateFooter() {
        captureButton.toolTip = uni?.areaShortcutAvailable == true ? "Select an area  ⇧⌥4" : "Select an area"
        let warnings = Provider.allCases.compactMap { settings.enabledProviders.contains($0) && (compact || settings.providerFilter.includes($0)) ? issues[$0] : nil }
        let key = undoAction?.session.key ?? selected?.key
        let status = key.flatMap { topicCatalog?.filingStatus($0) }
        let hint: String
        attachButton.isHidden = !allowAttachment || !(selectedRow?.entry.map { uni?.canAttach(to: $0.id) == true } ?? false)
        if !attachButton.isHidden { hint = "⌘↵  Attach" }
        else if let file = selectedArtifact {
            if fileOpenError == file.url { hint = "Couldn’t open this file. It may have moved." }
            else { hint = panel.firstResponder === table ? "↵  Open file    Space  Preview" : "↵  Open file" }
        }
        else if compact && selectedTopic != nil { hint = "↵  Browse topic" }
        else if compact && selectedRow != nil { hint = "↵  Continue" }
        else if compact && historySearch.searching { hint = paletteQuery.scope == .asks ? "Searching asks…" : "Searching chats…" }
        else if compact && paletteQuery.scope != .all { hint = "Select All to search everywhere" }
        else if compact && !search.stringValue.isEmpty { hint = "↵  Review question" }
        else if compact { hint = "⌘N  New question" }
        else if artifactBrowser.filesFocused { hint = "Space  Preview    ↵  Open file" }
        else if topics.isListFocused { hint = "↑↓  Select topic    ↵  Browse    →  Sessions" }
        else if let searchTarget {
            hint = "↵  Browse " + searchTarget.name + (selected == nil ? "" : "    ↓  Select session")
        }
        else if selectedTopic != nil { hint = "↵  Browse topic" }
        else if let selected {
            hint = "Double-click or ↵ to open    ⌘T  " + (selected.topic == nil ? "Assign topic" : "Manage topic")
        }
        else if artifactBrowser.isGlobalSearch && !artifactBrowser.files.isEmpty { hint = "↓  Select file    ↵  Open file" }
        else { hint = "" }
        let notices = [refreshError, status, filingBusy ? "Filing…" : nil, feedback.isEmpty ? nil : feedback, warnings.first]
        message.stringValue = notices.compactMap { $0 }.first ?? hint
        if !compact && reportSearch.failed > 0 && feedback.isEmpty && warnings.isEmpty && refreshError == nil && status == nil {
            message.stringValue = "File references unavailable for " + String(reportSearch.failed) + " sessions"
        }
        if compact && paletteQuery.files && paletteQuery.active && message.stringValue == hint {
            if artifactBrowser.searchingFiles { message.stringValue += "    Searching files…" }
            else if artifactBrowser.resultsLimited { message.stringValue += "    Some files skipped" }
        }
        message.toolTip = message.stringValue
        undo.isHidden = undoAction == nil
    }

    private func openFile(_ file: SessionArtifact, external: Bool = false) {
        if !artifactBrowser.open(file, external: external) { fileOpenError = file.url; updateFooter() }
    }

    private func showPreview(_ file: SessionArtifact) {
        guard let content = panel.contentView else { return }
        closePreview()
        let files = artifactBrowser.files
        guard let index = files.firstIndex(where: { $0.url == file.url }) else { return }
        let overlay = FilePreview(files: files, index: index)
        overlay.onOpen = { [weak self] file in self?.closePreview(); self?.openFile(file, external: true) }
        overlay.onClose = { [weak self] in self?.closePreview() }
        content.addSubview(overlay); overlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([overlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: content.trailingAnchor), overlay.topAnchor.constraint(equalTo: content.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: content.bottomAnchor)])
        preview = overlay; panel.makeFirstResponder(overlay.closeButton)
    }
    private func closePreview() {
        guard let preview else { return }
        preview.removeFromSuperview(); self.preview = nil
        if compact {
            if let row = rows.firstIndex(where: { $0.artifact?.url == preview.file.url }) { select(row) }
            panel.makeFirstResponder(table)
        } else { _ = artifactBrowser.focusFiles(at: preview.file.url) }
    }
}
