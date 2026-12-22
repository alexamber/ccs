import AppKit
import CCSCore

/// The left sidebar stays open while navigating folders, documents and sessions.
final class WorkspaceBrowser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Section: Int, CaseIterable {
        case topics, files
        var title: String {
            switch self {
            case .topics: return "Topics"
            case .files: return "Files"
            }
        }
    }
    enum TopicAction {
        case attach(URL), create(String), manage
    }

    enum TopicMode {
        case attach, manage(String), unavailable(String)

        static let moveHint = "Only single-session dated folders move."

        var help: String {
            switch self {
            case .attach: return "Assign a topic to this session (⌥⌘T)"
            case .manage(let undo): return "Manage this session’s topic (⌥⌘T)\nChoose “" + undo + "” before switching topics."
            case .unavailable(let reason): return reason
            }
        }
    }

    struct Entry {
        let title: String
        let url: URL?
        let symbol: String
        var detail: String? = nil
        var depth = 0
        var folder = false
        var opaque = false
        var pinned = false
        var heading = false
        var topicAction: TopicAction?
        var createsTopic: Bool {
            if case .create = topicAction { return true }
            return false
        }
    }

    var onSelect: ((Section, URL?) -> Void)?
    var onDismiss: (() -> Void)?
    var onBrowse: (() -> Void)?
    var onReturnToSession: (() -> Void)?
    var inspectionTitle: String?
    var pinnedFiles: (() -> [URL])?
    private var pinned = [Entry]()
    var onTopicAction: ((TopicAction, NSView) -> Void)?
    var onCreateStandaloneTopic: ((String) -> Void)?
    var onRefreshTopics: (() -> Void)?
    var configureFileMenu: ((FileContextMenu) -> Void)?
    private var topicRoot: String?
    private var topicIssue: String?
    private var topicSessionKey: String?
    private(set) var topicMode = TopicMode.unavailable("Loading topics…")
    private let newTopic = PlainButton()
    private var topicForm: TopicCreationForm?
    var onSection: ((Section) -> Void)?
    private let sections = NSSegmentedControl(labels: Section.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)

    @objc private func changeSection() {
        guard let next = Section(rawValue: sections.selectedSegment) else { return }
        if next == section { focusSearch() }
        else { onSection?(next) }
    }

    private let hint = NSTextField(wrappingLabelWithString: "")
    private lazy var collapseHint = hint.heightAnchor.constraint(equalToConstant: 0)
    private let tree = WorkspaceFileTree()
    var fileRoot: URL? { tree.root }
    private let fileSearch = WorkspaceFileSearch()
    private var visibleNodes = [WorkspaceFileTree.Node]()
    private var fileResults: [Entry]?
    private var searching = false
    private var filesChanged = false
    private var pendingReveal: URL?
    private var workspaceRoot: URL?
    private var temporaryRoot = false
    private var treeMessage: String?
    private let search = NSSearchField()
    private let table = BrowserTable()
    private let scroll = NSScrollView()
    private let edge = ResizeHandle()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let browse = PlainButton(), more = PlainButton()
    private let refresh = NSMenuItem()
    private let folderAction = NSMenuItem()
    private let openFile = NSMenuItem()
    private let returnToSession = NSMenuItem()
    private let actions = NSStackView()
    var hasFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder === search.currentEditor() || responder === topicForm?.nameField.currentEditor() ||
            (responder as? NSView)?.isDescendant(of: self) == true
    }
    private var lists = [Section: [Entry]]()
    private var current = [Section: URL]()
    private var rows = [Entry]()
    private(set) var section = Section.files

    // One table serves both tabs. A keyboard highlight can differ from
    // the open document, and neither has to be in the visible part of the list.
    private struct Position {
        let filter: String
        let highlighted: Entry?
        let opened: URL?
        let offset: NSPoint
        let results: [Entry]?
    }
    private var positions = [Section: Position]()

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        clipsToBounds = true
        tree.onDirectoryChange = { [weak self] in
            guard let self, self.section == .files, !self.isHidden else { return }
            self.filesChanged = true
            self.refreshChangedFiles()
        }
        tree.onChange = { [weak self] nodes, error in
            guard let self else { return }
            self.treeMessage = error
            self.visibleNodes = nodes
            let entries = nodes.map { Self.fileEntry($0) }
            self.update(.files, entries: entries, selected: self.current[.files])
            if self.section == .files && !self.tree.isRefreshing { self.pendingReveal = nil }
            self.refreshChangedFiles()
        }
        search.delegate = self
        search.sendsSearchStringImmediately = true
        sections.identifier = .init("sidebarSections")
        sections.setAccessibilityLabel("Sidebar content")
        sections.controlSize = .small
        sections.segmentDistribution = .fillEqually
        sections.target = self
        sections.action = #selector(changeSection)
        sections.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        table.addTableColumn(NSTableColumn(identifier: .init("entry")))
        table.browser = self
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .inset
        table.backgroundColor = .clear
        table.dataSource = self
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.menuForRow = { [weak self] row in
            guard let self, self.section != .topics, self.rows.indices.contains(row) else { return nil }
            let entry = self.rows[row]
            guard let menu = FileContextMenu(url: entry.url, folder: entry.folder) else { return nil }
            if entry.pinned {
                menu.addRevealInFiles { [weak self] url in self?.revealInFiles(url) }
            }
            if !entry.folder && !entry.opaque { self.configureFileMenu?(menu) }
            return menu
        }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 12)
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 3
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.isHidden = true
        WorkspaceControls.icon(more, "ellipsis", "Sidebar actions")
        more.identifier = .init("sidebarActions")
        more.target = self
        more.action = #selector(showActions)
        let menu = NSMenu()
        menu.autoenablesItems = false
        folderAction.target = self
        folderAction.action = #selector(chooseFile)
        returnToSession.title = "Return to Session Folder"
        returnToSession.target = self
        returnToSession.action = #selector(returnToSessionFolder)
        returnToSession.isHidden = true
        menu.addItem(returnToSession)
        menu.addItem(folderAction)
        openFile.title = "Open File…"
        openFile.target = self
        openFile.action = #selector(openDocument)
        menu.addItem(openFile)
        refresh.target = self
        refresh.action = #selector(refreshSection)
        menu.addItem(refresh)
        more.menu = menu
        newTopic.title = "New topic"
        WorkspaceControls.icon(newTopic, "plus", newTopic.title)
        newTopic.target = self
        newTopic.action = #selector(beginTopicCreation)
        newTopic.isHidden = true
        for button in [newTopic, more] {
            button.focusRingType = .none
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        browse.alignment = .left
        browse.focusRingType = .none
        browse.font = .systemFont(ofSize: 11.5)
        browse.cell?.lineBreakMode = .byTruncatingMiddle
        browse.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.addArrangedSubview(browse)
        actions.addArrangedSubview(newTopic)
        actions.addArrangedSubview(more)
        actions.spacing = 2
        browse.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        browse.heightAnchor.constraint(equalToConstant: 24).isActive = true
        browse.setContentHuggingPriority(.init(240), for: .horizontal)
        browse.imagePosition = .imageLeading
        browse.target = self
        browse.action = #selector(chooseFile)
        edge.toolTip = "Drag to resize the sidebar. Double-click to reset."
        edge.setAccessibilityElement(true)
        edge.setAccessibilityRole(.splitter)
        edge.setAccessibilityLabel("Sidebar width")
        edge.setAccessibilityOrientation(.vertical)
        for item in [sections, search, scroll, hint, empty, actions, edge] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        NSLayoutConstraint.activate([
            sections.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            sections.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            sections.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            search.topAnchor.constraint(equalTo: sections.bottomAnchor, constant: 9),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actions.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 5),
            actions.heightAnchor.constraint(equalToConstant: 24),
            actions.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: edge.leadingAnchor),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -4),
            hint.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            collapseHint,
            empty.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 18),
            edge.widthAnchor.constraint(equalToConstant: 10),
            edge.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // Keep the original responsive width until a drag. A smaller window
    // can temporarily constrain the sidebar without losing the chosen width.
    func installWidth(in container: NSView) {
        let standard: CGFloat = 252
        let preferred = widthAnchor.constraint(equalToConstant: standard)
        preferred.priority = .dragThatCannotResizeWindow
        let defaultLimit = widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.30)
        // Reserve 260 pt for the main workspace and let Files take up to
        // half of the rest. At the minimum window width this leaves the
        // original 195 pt sidebar, even with all four panes open.
        let limit = widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.5, constant: -130)
        NSLayoutConstraint.activate([preferred, defaultLimit, limit])
        edge.onResize = { [weak container] requested in
            guard let container else { return }
            defaultLimit.isActive = requested == nil
            let maximum = floor(container.bounds.width * limit.multiplier + limit.constant)
            preferred.constant = requested.map { min(maximum, max(190, $0.rounded())) } ?? standard
            container.layoutSubtreeIfNeeded()
        }
    }

    private final class ResizeHandle: NSView {
        var onResize: ((CGFloat?) -> Void)?
        private var dragOffset: CGFloat?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(visibleRect, cursor: .resizeLeftRight)
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
            NSColor.tertiaryLabelColor.setFill()
            let grip = NSRect(x: bounds.midX - 1.5, y: bounds.midY - 18, width: 3, height: 36)
            NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
        }

        override func mouseDown(with event: NSEvent) {
            guard let superview else { return }
            if event.clickCount == 2 {
                dragOffset = nil
                onResize?(nil)
            } else {
                dragOffset = superview.bounds.width - event.locationInWindow.x
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragOffset else { return }
            onResize?(event.locationInWindow.x + dragOffset)
        }

        override func mouseUp(with event: NSEvent) { dragOffset = nil }

        override func accessibilityValue() -> Any? { superview?.bounds.width }
        override func accessibilityPerformIncrement() -> Bool { adjust(by: 20) }
        override func accessibilityPerformDecrement() -> Bool { adjust(by: -20) }

        private func adjust(by delta: CGFloat) -> Bool {
            guard let superview, let onResize else { return false }
            let width = superview.bounds.width
            onResize(width + delta)
            return superview.bounds.width != width
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        tree.watching = section == .files
    }

    override func viewDidHide() {
        super.viewDidHide()
        tree.watching = false
        if isHidden { rememberPosition() }
        fileSearch.cancel(discardIndex: true)
        if temporaryRoot { loadTree(workspaceRoot) }
        endTopicCreation(focusSearch: false)
    }

    override func cancelOperation(_ sender: Any?) {
        if topicForm != nil { endTopicCreation(focusSearch: true); return }
        guard !search.stringValue.isEmpty else { onDismiss?(); return }
        if section == .files { showInTree(table.selectedRow) }
        else { search.stringValue = ""; reload() }
        window?.makeFirstResponder(search)
    }

    private func showHint(_ text: String?, help: String? = nil) {
        hint.stringValue = text ?? ""
        hint.toolTip = help ?? text
        hint.isHidden = text == nil
        collapseHint.isActive = hint.isHidden
    }

    private static func fileEntry(_ node: WorkspaceFileTree.Node, result: Bool = false) -> Entry {
        let title = node.url.lastPathComponent
        let folder = result && node.depth > 0 ? String(node.relativePath.dropLast(title.count + 1)) : nil
        let symbol = node.isLink ? "link" : node.isPackage ? "shippingbox" :
            node.isFolder ? "folder.fill" : WorkspaceControls.fileSymbol(node.url)
        return Entry(title: title, url: node.url, symbol: symbol, detail: folder, depth: node.depth,
                     folder: node.isFolder, opaque: !node.isRegularFile && !node.isFolder)
    }

    private var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func findFiles(resuming results: [Entry]? = nil) {
        guard let root = tree.root, !query.isEmpty else { showInTree(table.selectedRow); return }
        pendingReveal = nil
        searching = true
        // Keep deep matches visible until the background scan catches up.
        fileResults = results ?? fileSearch.immediate(query, visible: visibleNodes).map { Self.fileEntry($0, result: true) }
        showHint(fileResults?.isEmpty == true ? nil : "Searching folders…")
        reload(preserveSelection: results != nil)
        fileSearch.find(query, in: root) { [weak self] result in
            guard let self, self.section == .files, !self.isHidden else { return }
            self.searching = false
            self.fileResults = result.nodes.map { Self.fileEntry($0, result: true) }
            if result.partial {
                self.showHint("Some folders were skipped. Choose a smaller folder to search it directly.")
            } else if result.count > result.nodes.count {
                self.showHint("Showing \(result.nodes.count) of \(result.count) matches. Try a more specific path.")
            } else if result.count > 0 || !self.pinned.isEmpty {
                let count = self.fileRows(self.fileResults ?? []).count
                self.showHint(count == 0 ? nil : (count == 1 ? "1 match" : "\(count) matches") + "   ·   Esc to show in tree")
            } else {
                self.showHint(nil)
            }
            self.reload(preserveSelection: true)
            self.refreshChangedFiles()
        }
    }

    private func showInTree(_ row: Int) {
        let entry = rows.indices.contains(row) ? rows[row] : nil
        if let entry, entry.pinned, let url = entry.url { revealInFiles(url); return }
        fileSearch.cancel()
        searching = false
        fileResults = nil
        search.stringValue = ""
        showHint(nil)
        pendingReveal = entry?.url
        reload()
        if let entry, let url = entry.url, entry.folder || pendingReveal != nil {
            tree.refresh(revealing: url, expandFolder: entry.folder)
        }
    }

    func setFileRoot(_ url: URL?) {
        guard url != workspaceRoot else { return }
        workspaceRoot = url
        loadTree(url)
    }

    private func loadTree(_ url: URL?, temporary: Bool = false) {
        filesChanged = false
        temporaryRoot = temporary
        resetPosition(.files)
        tree.setRoot(url)
        if section == .files && !isHidden {
            pendingReveal = current[.files]
            refreshFiles()
        }
    }

    @objc private func returnToSessionFolder() {
        guard section == .files else { return }
        if inspectionTitle != nil { onReturnToSession?() }
        else { loadTree(workspaceRoot) }
    }

    @objc private func openDocument() { onBrowse?() }

    @objc private func showActions() {
        more.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    @objc private func refreshSection() {
        switch section {
        case .topics: onRefreshTopics?()
        case .files: refreshFiles()
        }
    }

    /// Header navigation reveals the open file. Show in Tree always goes
    /// to the physical row, even when the same URL is also pinned.
    func revealInFiles(_ url: URL, preferPin: Bool = false) {
        guard section == .files else { return }
        resetPosition(.files)
        let path = url.standardizedFileURL
        if preferPin, let row = rows.firstIndex(where: { $0.pinned && $0.url?.standardizedFileURL.path == path.path }) {
            highlight(row)
            return
        }
        if tree.root.map({ path.pathComponents.starts(with: $0.standardizedFileURL.pathComponents) }) != true {
            loadTree(url.deletingLastPathComponent(), temporary: true)
        }
        pendingReveal = url
        tree.refresh(revealing: url)
        if !preferPin { window?.makeFirstResponder(table) }
    }

    private func readPins() {
        let urls = pinnedFiles?() ?? []
        let names = Dictionary(grouping: urls, by: \.lastPathComponent)
        pinned = urls.map { url in
            let parent = url.deletingLastPathComponent().standardizedFileURL
            let detail = parent.path != tree.root?.standardizedFileURL.path || (names[url.lastPathComponent]?.count ?? 0) > 1
                ? shortPath(parent.path) : nil
            return Entry(title: url.lastPathComponent, url: url, symbol: "pin.fill", detail: detail, pinned: true)
        }
    }

    func refreshPins() {
        guard section == .files, !isHidden else { return }
        readPins()
        reload(preserveSelection: true)
    }

    private func fileRows(_ entries: [Entry]) -> [Entry] {
        guard !pinned.isEmpty else { return entries }
        if !query.isEmpty {
            let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
            let matches = pinned.filter { entry in
                let path = [entry.detail, entry.title].compactMap { $0 }.joined(separator: "/")
                return terms.allSatisfy { path.localizedStandardContains($0) }
            }
            let paths = Set(matches.compactMap { $0.url?.standardizedFileURL.path })
            return matches + entries.filter { !paths.contains($0.url?.standardizedFileURL.path ?? "") }
        }
        var result = [Entry(title: "Pinned", url: nil, symbol: "", heading: true)] + pinned
        if !entries.isEmpty {
            result.append(Entry(title: "Files", url: nil, symbol: "", heading: true))
            result += entries
        }
        return result
    }

    func focusSearch() {
        guard topicForm == nil else { return }
        window?.makeFirstResponder(search)
        search.selectText(nil)
    }

    // A build can keep changing the tree for minutes. Let each scan finish
    // and publish its results before picking up any intervening changes.
    private func refreshChangedFiles() {
        guard filesChanged, !tree.isRefreshing, !searching, !isHidden, section == .files else { return }
        refreshFiles(resuming: fileResults)
    }

    private func refreshFiles(resuming results: [Entry]? = nil) {
        filesChanged = false
        fileSearch.cancel(discardIndex: true)
        readPins()
        returnToSession.title = inspectionTitle == nil ? "Return to Session Folder" : "Return to Active Session"
        returnToSession.isHidden = inspectionTitle == nil && (workspaceRoot == nil || tree.root == workspaceRoot)
        let path = tree.root.map { shortPath($0.path) } ?? "Choose folder…"
        browse.title = inspectionTitle.map { $0 + " · " + path } ?? path
        browse.setAccessibilityLabel("Choose folder")
        refresh.isEnabled = tree.root != nil
        browse.toolTip = [inspectionTitle, tree.root?.path, "Choose another folder"].compactMap { $0 }.joined(separator: "\n")
        if !query.isEmpty, tree.root != nil { findFiles(resuming: results) }
        else { showHint(nil) }
        tree.refresh(revealing: pendingReveal)
    }

    private var attaching: Bool {
        if case .attach = topicMode { return true }
        return false
    }

    private var canCreateTopic: Bool {
        section == .topics && topicIssue == nil && (attaching || onCreateStandaloneTopic != nil)
    }

    private var topicNames: [String] {
        (lists[.topics] ?? []).compactMap { $0.url == nil ? nil : $0.title }
    }

    @objc private func beginTopicCreation() {
        guard canCreateTopic, !isHidden, topicForm == nil else { return }
        let form = TopicCreationForm(attaching: attaching)
        form.prepare(existingNames: topicNames, suggestedName: query)
        form.onCancel = { [weak self, weak form] in
            guard let self, self.topicForm === form else { return }
            self.endTopicCreation(focusSearch: true)
        }
        form.onCreate = { [weak self, weak form] name in
            guard let self, let form, self.topicForm === form, self.canCreateTopic else { return }
            self.endTopicCreation(focusSearch: true)
            if self.attaching { self.onTopicAction?(.create(name), self.newTopic) }
            else { self.onCreateStandaloneTopic?(name) }
        }
        topicForm = form
        form.translatesAutoresizingMaskIntoConstraints = false
        addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: search.topAnchor),
            form.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: search.trailingAnchor)
        ])
        configureTopics()
        layoutSubtreeIfNeeded()
        form.focus()
    }

    private func endTopicCreation(focusSearch: Bool) {
        guard let form = topicForm else { return }
        topicForm = nil
        form.removeFromSuperview()
        configureTopics()
        if focusSearch { window?.makeFirstResponder(search) }
    }

    func updateTopics(_ entries: [Entry], selected: URL?, root: String?, issue: String?, mode: TopicMode,
                      sessionKey: String? = nil) {
        let wasAttaching = attaching
        let changed = topicSessionKey != sessionKey || topicRoot != root
        // The first catalog may arrive after the user has started typing.
        if topicRoot != nil && (topicRoot != root || current[.topics] != selected) { resetPosition(.topics) }
        topicSessionKey = sessionKey
        topicRoot = root
        topicIssue = issue
        topicMode = mode
        if changed || wasAttaching != attaching || !canCreateTopic { endTopicCreation(focusSearch: hasFocus) }
        if section == .topics && !isHidden { configureTopics() }
        update(.topics, entries: entries, selected: selected)
        topicForm?.update(existingNames: topicNames)
    }

    private func updateTopicHint() {
        let editing = topicForm != nil
        if editing || (rows.count == 1 && rows[0].createsTopic) {
            let action = attaching ? "Create & Attach" : "Create"
            let detail = attaching ? TopicMode.moveHint : "Existing assignments stay unchanged."
            showHint("↵ " + action + (editing ? "   ·   Esc Cancel" : "   ·   Esc Clear") + "\n" + detail)
            return
        }
        switch topicMode {
        case .attach:
            showHint("↵ Browse   ·   ⌘↵ Attach\n" + TopicMode.moveHint, help: topicMode.help)
        case .manage(let undo):
            showHint("↵ Browse   ·   ⌘↵ Manage\nTo switch, first choose “" + undo + "”.", help: topicMode.help)
        case .unavailable(let reason):
            showHint(reason, help: topicMode.help)
        }
    }

    private func configureTopics() {
        let editing = topicForm != nil
        sections.isEnabled = !editing
        search.isHidden = editing
        actions.isHidden = editing
        scroll.isHidden = editing
        empty.isHidden = editing || !rows.isEmpty
        newTopic.isHidden = editing || !canCreateTopic
        newTopic.toolTip = attaching ? "Create a topic and attach this session" : "Create a topic without changing sessions"
        search.placeholderString = attaching ? "Find or create a topic" : "Find topics"
        updateTopicHint()
        search.setAccessibilityLabel(search.placeholderString)
        browse.title = topicRoot.map { shortPath($0) } ?? ""
        browse.isEnabled = topicRoot != nil && topicIssue == nil
        folderAction.title = "Show Topics Folder in Finder"
        folderAction.isEnabled = browse.isEnabled
        browse.setAccessibilityLabel(folderAction.title)
        browse.image = NSImage(systemSymbolName: topicIssue == nil ? "folder" : "exclamationmark.triangle", accessibilityDescription: nil)
        browse.toolTip = [topicRoot, topicIssue].compactMap { $0 }.joined(separator: "\n")
        refresh.isEnabled = true
    }

    func update(_ section: Section, entries: [Entry], selected: URL?) {
        let changed = current[section] != selected
        lists[section] = entries
        current[section] = selected
        if !isHidden && self.section == section && !(section == .files && fileResults != nil) {
            reload(preserveSelection: !changed)
        }
    }

    func selectDocument(_ url: URL?) {
        guard current[.files] != url else { return }
        current[.files] = url
        guard !isHidden && section == .files else { return }
        // Keep a clicked shortcut selected instead of jumping to its twin in the tree.
        let row = table.selectedRow
        if let url, rows.indices.contains(row), rows[row].url?.standardizedFileURL.path == url.standardizedFileURL.path {
            pendingReveal = nil
            reload(preserveSelection: true)
        } else {
            pendingReveal = fileResults == nil ? url : nil
            reload(followDocument: true)
            if let pendingReveal { tree.refresh(revealing: pendingReveal) }
        }
    }

    private func rememberPosition() {
        let highlighted = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        positions[section] = Position(filter: search.stringValue, highlighted: highlighted, opened: current[section],
                                      offset: scroll.contentView.bounds.origin, results: fileResults)
    }

    func resetPosition(_ tab: Section) {
        positions[tab] = nil
        if tab == .files {
            filesChanged = false
            fileSearch.cancel(discardIndex: true)
            fileResults = nil
            searching = false
        }
        guard section == tab else { return }
        pendingReveal = nil
        search.stringValue = ""
        if !isHidden {
            showHint(nil)
            table.scroll(.zero)
            reload()
        }
    }

    func resetNavigation() {
        endTopicCreation(focusSearch: false)
        resetPosition(.topics)
        resetFileNavigation()
    }

    func resetFileNavigation() {
        resetPosition(.files)
        // A folder override belongs only to the session that requested it.
        if tree.root != workspaceRoot { loadTree(workspaceRoot) }
        else if section == .files && !isHidden { refreshFiles() }
    }

    func present(_ section: Section) {
        if !isHidden { rememberPosition() }
        endTopicCreation(focusSearch: false)
        newTopic.isHidden = true
        fileSearch.cancel(discardIndex: true)
        fileResults = nil
        pendingReveal = nil
        searching = false
        let leavingTemporaryRoot = self.section == .files && temporaryRoot
        self.section = section
        tree.watching = section == .files
        returnToSession.isHidden = true
        if leavingTemporaryRoot { loadTree(workspaceRoot) }
        // A newly opened document takes priority over an old filter that
        // might hide it in the other list.
        let position = positions.removeValue(forKey: section)
        let restoring = position?.opened == current[section] ? position : nil
        sections.selectedSegment = section.rawValue
        for tab in Section.allCases {
            sections.setToolTip(tab == section ? "Focus search (⌘F)" : nil, forSegment: tab.rawValue)
        }
        sections.isEnabled = true
        showHint(nil)
        let name = section.title.lowercased()
        if section != .topics {
            search.placeholderString = "Find " + name + " or paths"
            search.setAccessibilityLabel(search.placeholderString)
        }
        search.toolTip = section == .files ? "Search by name or relative path, including closed folders." : nil
        table.setAccessibilityLabel("Workspace " + name)
        search.stringValue = restoring?.filter ?? ""
        let label = section.title + " actions"
        more.toolTip = label
        more.setAccessibilityLabel(label)
        refresh.title = "Refresh " + section.title
        refresh.toolTip = nil
        folderAction.isEnabled = true
        openFile.isHidden = section != .files
        browse.isEnabled = true
        switch section {
        case .topics:
            configureTopics()
        case .files:
            folderAction.title = "Choose Folder…"
            browse.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            if restoring == nil { pendingReveal = current[.files] }
            refreshFiles(resuming: restoring?.results)
        }
        isHidden = false
        superview?.layoutSubtreeIfNeeded()
        table.scroll(.zero)
        reload(restoring: restoring)
        if let restoring {
            layoutSubtreeIfNeeded()
            table.scroll(restoring.offset)
        }
        window?.makeFirstResponder(search)
    }

    @objc private func chooseFile() {
        if section == .topics {
            var directory: ObjCBool = false
            guard let topicRoot, FileManager.default.fileExists(atPath: topicRoot, isDirectory: &directory),
                  directory.boolValue else { onRefreshTopics?(); return }
            NSWorkspace.shared.open(URL(fileURLWithPath: topicRoot, isDirectory: true))
            return
        }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = tree.root
        panel.prompt = "Browse folder"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.loadTree(url) }
        }
    }
    @objc private func clicked() {
        let row = table.clickedRow
        if section != .topics, rows.indices.contains(row), rows[row].url != nil { window?.makeFirstResponder(table) }
        choose(row)
    }

    /// Arrow navigation keeps the search field active. Preserve normal text
    /// copy whenever it has a selection or an input method is composing text.
    func copyHighlightedFile() -> Bool {
        guard !isHidden, section != .topics, let window else { return false }
        if window.firstResponder !== table {
            guard let editor = search.currentEditor() as? NSTextView, window.firstResponder === editor,
                  editor.selectedRange().length == 0, !editor.hasMarkedText() else { return false }
        }
        guard table.selectedRow >= 0, let menu = table.menuForRow?(table.selectedRow) else { return false }
        menu.copyFile()
        return true
    }
    private func choose(_ index: Int) {
        guard rows.indices.contains(index), !rows[index].heading else { return }
        pendingReveal = nil
        if rows[index].createsTopic {
            performTopicAction(index, anchor: search)
            return
        }
        if rows[index].folder, let directory = rows[index].url {
            if fileResults != nil { showInTree(index) }
            else { tree.toggle(directory, depth: rows[index].depth) }
            return
        }
        guard !rows[index].opaque else {
            showHint("Use Reveal in Finder to inspect this item.")
            return
        }
        onSelect?(section, rows[index].url)
    }

    @objc private func rowAction(_ sender: NSButton) {
        let row = table.row(for: sender)
        if section == .files && fileResults != nil { showInTree(row) }
        else { performTopicAction(row, anchor: sender) }
    }

    func attachSelected() {
        guard section == .topics else { return }
        if let topicForm { topicForm.submit(); return }
        switch topicMode {
        case .attach:
            if rows.indices.contains(table.selectedRow), rows[table.selectedRow].topicAction != nil {
                performTopicAction(table.selectedRow, anchor: search)
            } else {
                onTopicAction?(.manage, search)
            }
        case .manage:
            // A different highlighted row is a browsing destination. A
            // filing must be explicitly undone before it can be changed.
            onTopicAction?(.manage, search)
        case .unavailable: break
        }
    }

    private func performTopicAction(_ row: Int, anchor: NSView) {
        guard section == .topics, rows.indices.contains(row), let action = rows[row].topicAction else { return }
        if case .create(let name) = action, !attaching {
            onCreateStandaloneTopic?(name)
        } else {
            onTopicAction?(action, anchor)
        }
    }

    func clearTopicFilter(revealing topic: URL? = nil) {
        guard section == .topics else { return }
        search.stringValue = ""
        pendingReveal = topic
        reload()
    }

    private func reload(preserveSelection: Bool = false, followDocument: Bool = false, restoring: Position? = nil) {
        let query = self.query
        let prior = preserveSelection && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : restoring?.highlighted
        let all = lists[section] ?? []
        if section == .files {
            rows = fileRows(fileResults ?? (query.isEmpty ? all : []))
        } else if query.isEmpty {
            rows = all
        } else {
            rows = all.filter { $0.title.localizedStandardContains(query) || $0.detail?.localizedStandardContains(query) == true }
        }
        if canCreateTopic, (attaching || rows.isEmpty), TopicLibrary.isValidName(query),
           !rows.contains(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame }) {
            let action = attaching ? "Create & attach" : "Create topic"
            rows.append(Entry(title: action + " “" + query + "”", url: nil, symbol: "plus",
                              topicAction: .create(query)))
        }
        table.reloadData()
        switch section {
        case .files:
            if tree.root == nil { empty.stringValue = "Choose a folder to browse files." }
            else if searching { empty.stringValue = "Searching folders…" }
            else if !query.isEmpty { empty.stringValue = "No matching files or folders" }
            else if tree.isRefreshing { empty.stringValue = "Loading files…" }
            else { empty.stringValue = treeMessage ?? "No files in this folder" }
            refresh.toolTip = treeMessage ?? "Refresh files"
        case .topics:
            updateTopicHint()
            empty.stringValue = query.isEmpty ? (topicIssue ?? "No topics yet") : "No matching topics"
        }
        empty.isHidden = topicForm != nil || !rows.isEmpty
        guard !rows.isEmpty else { return }
        if let pendingReveal, let index = rows.firstIndex(where: { !$0.pinned && $0.url?.standardizedFileURL.path == pendingReveal.standardizedFileURL.path }) {
            self.pendingReveal = nil
            highlight(index)
            return
        }
        let exact = section == .topics && !query.isEmpty
            ? rows.firstIndex { $0.url != nil && $0.title.caseInsensitiveCompare(query) == .orderedSame } : nil
        let previous = prior.flatMap { entry in
            let same: (Entry) -> Bool = { $0.url?.standardizedFileURL.path == entry.url?.standardizedFileURL.path && $0.title == entry.title }
            return rows.firstIndex { $0.pinned == entry.pinned && same($0) } ?? rows.firstIndex(where: same)
        }
        let selected = current[section]?.standardizedFileURL.path
        let opened = rows.firstIndex { $0.url?.standardizedFileURL.path == selected && !$0.createsTopic && !$0.heading }
        // A passive refresh should neither scroll nor retarget a keyboard choice.
        // An unfiltered list without an open file starts with no selection.
        if let previous {
            table.selectRowIndexes([previous], byExtendingSelection: false)
        } else if let index = exact ?? ((query.isEmpty || followDocument) ? opened : nil) {
            highlight(index)
        } else if section == .topics || !query.isEmpty && !followDocument && prior == nil {
            highlight(0)
        } else {
            table.deselectAll(nil)
        }
    }

    private func highlight(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func controlTextDidChange(_ obj: Notification) {
        if section == .files, tree.root != nil { findFiles() }
        else { reload() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        return navigate(command)
    }

    private func navigate(_ command: Selector) -> Bool {
        switch command {
        case #selector(moveDown(_:)), #selector(moveUp(_:)):
            let step = command == #selector(moveDown(_:)) ? 1 : -1
            var next = table.selectedRow + step
            while rows.indices.contains(next) && rows[next].heading { next += step }
            highlight(next)
        case #selector(insertNewline(_:)): choose(table.selectedRow)
        case #selector(moveRight(_:)), #selector(moveLeft(_:)):
            let row = table.selectedRow
            guard section == .files, search.stringValue.isEmpty, rows.indices.contains(row), let url = rows[row].url else { return false }
            if command == #selector(moveRight(_:)) {
                if rows[row].folder && !tree.expanded.contains(url) { choose(row) }
                else if rows.indices.contains(row + 1), rows[row + 1].depth > rows[row].depth { highlight(row + 1) }
            } else if tree.expanded.contains(url) { choose(row) }
            else if let parent = rows[..<row].lastIndex(where: { $0.depth < rows[row].depth }) { highlight(parent) }
        case #selector(cancelOperation(_:)): cancelOperation(nil)
        default: return false
        }
        return true
    }

    private final class BrowserTable: FileTableView {
        weak var browser: WorkspaceBrowser?

        override func keyDown(with event: NSEvent) {
            guard let browser, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            switch event.keyCode {
            case 36, 76: browser.choose(selectedRow)
            case 53: browser.cancelOperation(nil)
            case 123 where browser.navigate(#selector(moveLeft(_:))): break
            case 124 where browser.navigate(#selector(moveRight(_:))): break
            default: super.keyDown(with: event)
            }
        }
    }

    private final class BrowserRow: NSTableRowView {
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override func drawSelection(in dirtyRect: NSRect) {
            let color = NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.26 : 0.17)
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 0.5), xRadius: 6, yRadius: 6)
            color.setFill()
            path.fill()
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                NSColor.controlAccentColor.setStroke()
                path.stroke()
            }
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("browserRow")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? BrowserRow ?? BrowserRow()
        view.identifier = id
        return view
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard section != .topics, rows.indices.contains(row),
              let url = rows[row].url, url.isFileURL else { return nil }
        return url as NSURL
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && !rows[row].heading
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].heading }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if rows[row].heading { return 25 }
        return rows[row].detail == nil ? (section == .files ? 27 : 30) : 42
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if rows[row].heading {
            let label = NSTextField(labelWithString: rows[row].title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            let group = NSTableCellView()
            group.addSubview(label)
            group.textField = label
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 4),
                                         label.centerYAnchor.constraint(equalTo: group.centerYAnchor)])
            return group
        }
        let id = NSUserInterfaceItemIdentifier("workspaceEntry")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? EntryCell ?? EntryCell()
        cell.identifier = id
        let entry = rows[row]
        cell.configure(entry, current: entry.url?.standardizedFileURL.path == current[section]?.standardizedFileURL.path && !entry.createsTopic,
                       tree: section == .files && fileResults == nil, result: section == .files && fileResults != nil,
                       expanded: entry.folder && entry.url.map(tree.expanded.contains) == true)
        cell.actionButton.target = self
        cell.actionButton.action = #selector(rowAction(_:))
        return cell
    }

    private final class EntryCell: NSTableCellView {
        let actionButton = PlainButton()
        private var indent: NSLayoutConstraint!
        private let disclosure = NSImageView(), icon = NSImageView()
        private let name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            actionButton.focusRingType = .none
            icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
            disclosure.contentTintColor = .secondaryLabelColor
            disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            name.lineBreakMode = .byTruncatingMiddle
            detail.lineBreakMode = .byTruncatingMiddle
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            let labels = NSStackView(views: [name, detail])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 1
            let row = NSStackView(views: [disclosure, icon, labels, actionButton])
            row.spacing = 6
            row.setCustomSpacing(3, after: disclosure)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            indent = row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
            NSLayoutConstraint.activate([
                disclosure.widthAnchor.constraint(equalToConstant: 11),
                icon.widthAnchor.constraint(equalToConstant: 18),
                actionButton.widthAnchor.constraint(equalToConstant: 28),
                actionButton.heightAnchor.constraint(equalToConstant: 24),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                indent,
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
            ])
        }

        required init?(coder: NSCoder) { fatalError() }

        func configure(_ entry: Entry, current: Bool, tree: Bool, result: Bool, expanded: Bool) {
            indent.constant = tree ? 12 * CGFloat(min(entry.depth, 6)) : 4
            disclosure.isHidden = !tree
            disclosure.image = entry.folder ? NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil) : nil
            icon.contentTintColor = WorkspaceControls.tint(entry.symbol)
            name.font = .systemFont(ofSize: 13, weight: current ? .medium : .regular)
            icon.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)
            name.stringValue = entry.title
            detail.stringValue = entry.detail ?? ""
            detail.isHidden = entry.detail == nil
            actionButton.isHidden = false
            switch entry.topicAction {
            case .attach:
                WorkspaceControls.icon(actionButton, "link", "Attach this session to " + entry.title)
                actionButton.toolTip = "Attach this session to " + entry.title + " (⌘Return)\n" + TopicMode.moveHint
            case .manage:
                WorkspaceControls.icon(actionButton, "ellipsis", "Manage session topic")
                actionButton.toolTip = "Manage this session’s topic (⌥⌘T)"
            default:
                if result && !entry.folder {
                    WorkspaceControls.icon(actionButton, "scope", "Show in Tree")
                    actionButton.toolTip = "Show “" + entry.title + "” in the file tree (Esc)"
                } else {
                    actionButton.isHidden = true
                }
            }
            toolTip = entry.url?.path
            let state = entry.folder ? (tree ? (expanded ? "Expanded" : "Collapsed") : "Folder") : nil
            setAccessibilityLabel([entry.title, entry.detail, state, current ? "Current" : nil].compactMap { $0 }.joined(separator: ", "))
        }
    }
}
