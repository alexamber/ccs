import AppKit
import CCSCore

/// Keep all three destinations reachable while the list is collapsed.
final class WorkspaceRail: NSView {
    typealias Section = WorkspaceBrowser.Section
    var onToggle: ((Section) -> Void)?
    private var buttons = [Section: PlainButton]()
    private(set) var selected: Section?

    init() {
        super.init(frame: .zero)
        widthAnchor.constraint(equalToConstant: 42).isActive = true
        var top = topAnchor
        for section in Section.allCases {
            let button = PlainButton()
            WorkspaceControls.icon(button, section.symbol, section.title)
            button.focusRingType = .none
            button.tag = section.rawValue
            button.target = self
            button.action = #selector(toggle(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: centerXAnchor),
                button.topAnchor.constraint(equalTo: top, constant: 6),
                button.widthAnchor.constraint(equalToConstant: 32),
                button.heightAnchor.constraint(equalToConstant: 32)
            ])
            top = button.bottomAnchor
            buttons[section] = button
        }
        select(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle(_ sender: NSButton) {
        if let section = Section(rawValue: sender.tag) { onToggle?(section) }
    }

    func select(_ selection: Section?) {
        selected = selection
        for (section, button) in buttons {
            let active = section == selection
            let symbol = section.symbol + (active ? ".fill" : "")
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
            button.restingTint = active ? .controlAccentColor : .secondaryLabelColor
            button.setAccessibilityExpanded(active)
            button.toolTip = (active ? "Hide " : "Show ") + section.title + (section == .files ? " (⇧⌘E)" : "")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// The left sidebar stays open while navigating folders, documents and sessions.
final class WorkspaceBrowser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Section: Int, CaseIterable {
        case topics, artifacts, files
        var title: String {
            switch self {
            case .topics: return "Topics"
            case .artifacts: return "Artifacts"
            case .files: return "Files"
            }
        }
        var symbol: String {
            switch self {
            case .topics: return "tag"
            case .artifacts: return "doc.on.doc"
            case .files: return "folder"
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
        var topicAction: TopicAction?
        var createsTopic: Bool {
            if case .create = topicAction { return true }
            return false
        }
    }

    var onSelect: ((Section, URL?) -> Void)?
    var onDismiss: (() -> Void)?
    var onBrowse: (() -> Void)?
    var onTopicAction: ((TopicAction, NSView) -> Void)?
    var onCreateStandaloneTopic: ((String) -> Void)?
    var onRefreshTopics: (() -> Void)?
    private var topicRoot: String?
    private var topicIssue: String?
    private var topicSessionKey: String?
    private var topicMode = TopicMode.unavailable("Loading topics…")
    private let newTopic = PlainButton()
    private var topicForm: TopicCreationForm?
    private let heading = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private lazy var collapseHint = hint.heightAnchor.constraint(equalToConstant: 0)
    private let tree = WorkspaceFileTree()
    private let fileSearch = WorkspaceFileSearch()
    private var visibleNodes = [WorkspaceFileTree.Node]()
    private var fileResults: [Entry]?
    private var searching = false
    private var pendingReveal: URL?
    private var workspaceRoot: URL?
    private var treeMessage: String?
    private let search = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private lazy var listTop = scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6)
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let browse = PlainButton(), refresh = PlainButton()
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

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        clipsToBounds = true
        tree.onChange = { [weak self] nodes, error in
            guard let self else { return }
            self.treeMessage = error
            self.visibleNodes = nodes
            let entries = nodes.map { Self.fileEntry($0) }
            self.update(.files, entries: entries, selected: self.current[.artifacts])
            if !self.tree.isRefreshing { self.pendingReveal = nil }
        }
        search.delegate = self
        search.sendsSearchStringImmediately = true
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.setContentCompressionResistancePriority(.required, for: .horizontal)
        table.addTableColumn(NSTableColumn(identifier: .init("entry")))
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .inset
        table.backgroundColor = .clear
        table.dataSource = self
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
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
        WorkspaceControls.icon(refresh, "arrow.clockwise", "Refresh files")
        for button in [browse, refresh] { button.focusRingType = .none }
        refresh.target = self
        refresh.action = #selector(refreshSection)
        newTopic.title = "New topic"
        newTopic.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        newTopic.imagePosition = .imageLeading
        newTopic.alignment = .left
        newTopic.font = .systemFont(ofSize: 12, weight: .medium)
        newTopic.restingTint = .controlAccentColor
        newTopic.focusRingType = .none
        newTopic.setAccessibilityLabel(newTopic.title)
        newTopic.target = self
        newTopic.action = #selector(beginTopicCreation)
        newTopic.isHidden = true
        browse.alignment = .right
        browse.font = .systemFont(ofSize: 12, weight: .medium)
        browse.cell?.lineBreakMode = .byTruncatingMiddle
        browse.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.addArrangedSubview(heading)
        actions.addArrangedSubview(NSView())
        actions.addArrangedSubview(browse)
        actions.addArrangedSubview(refresh)
        actions.spacing = 4
        browse.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        browse.imagePosition = .imageLeading
        browse.target = self
        browse.action = #selector(chooseFile)
        browse.toolTip = "Open another file (⌘O)"
        let edge = NSBox()
        edge.boxType = .separator
        for item in [search, newTopic, scroll, hint, empty, actions, edge] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        NSLayoutConstraint.activate([
            actions.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            actions.heightAnchor.constraint(equalToConstant: 24),
            actions.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            refresh.widthAnchor.constraint(equalToConstant: 24),
            search.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 6),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            newTopic.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 4),
            newTopic.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            newTopic.heightAnchor.constraint(equalToConstant: 24),
            listTop,
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -4),
            hint.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            collapseHint,
            empty.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 18),
            edge.widthAnchor.constraint(equalToConstant: 1),
            edge.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    override func viewDidHide() {
        super.viewDidHide()
        fileSearch.cancel(discardIndex: true)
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
        return Entry(title: title, url: node.url, symbol: node.isFolder ? "folder.fill" : WorkspaceControls.fileSymbol(node.url),
                     detail: folder, depth: node.depth, folder: node.isFolder)
    }

    private var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func findFiles() {
        guard let root = tree.root, !query.isEmpty else { showInTree(table.selectedRow); return }
        pendingReveal = nil
        searching = true
        fileResults = fileSearch.immediate(query, visible: visibleNodes).map { Self.fileEntry($0, result: true) }
        showHint(fileResults?.isEmpty == true ? nil : "Searching folders…")
        reload()
        fileSearch.find(query, in: root) { [weak self] result in
            guard let self, self.section == .files, !self.isHidden else { return }
            self.searching = false
            self.fileResults = result.nodes.map { Self.fileEntry($0, result: true) }
            if result.partial {
                self.showHint("Some folders were skipped. Choose a smaller folder to search it directly.")
            } else if result.count > result.nodes.count {
                self.showHint("Showing \(result.nodes.count) of \(result.count) matches. Try a more specific path.")
            } else if result.count > 0 {
                self.showHint((result.count == 1 ? "1 match" : "\(result.count) matches") + "   ·   Esc to show in tree")
            } else {
                self.showHint(nil)
            }
            self.reload(preserveSelection: true)
        }
    }

    private func showInTree(_ row: Int) {
        let entry = rows.indices.contains(row) ? rows[row] : nil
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

    private func loadTree(_ url: URL?) {
        fileSearch.cancel(discardIndex: true)
        fileResults = nil
        pendingReveal = nil
        tree.setRoot(url)
        if section == .files && !isHidden { refreshFiles() }
    }

    @objc private func refreshSection() {
        if section == .topics { onRefreshTopics?() }
        else { refreshFiles() }
    }

    private func refreshFiles() {
        fileSearch.cancel(discardIndex: true)
        browse.title = tree.root?.lastPathComponent ?? "Choose folder…"
        browse.setAccessibilityLabel("Choose folder")
        refresh.isEnabled = tree.root != nil
        browse.toolTip = tree.root.map { $0.path + "\nChoose another folder" } ?? "Choose a folder"
        if !query.isEmpty, tree.root != nil { findFiles() }
        else { showHint(nil) }
        tree.refresh(revealing: current[.files])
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
        topicSessionKey = sessionKey
        topicRoot = root
        topicIssue = issue
        topicMode = mode
        if changed || wasAttaching != attaching || !canCreateTopic { endTopicCreation(focusSearch: hasFocus) }
        if section == .topics && !isHidden { configureTopics() }
        update(.topics, entries: entries, selected: selected)
        topicForm?.update(existingNames: topicNames)
    }

    private func configureTopics() {
        let editing = topicForm != nil
        heading.stringValue = editing ? "New topic" : Section.topics.title
        search.isHidden = editing
        scroll.isHidden = editing
        empty.isHidden = editing || !rows.isEmpty
        newTopic.isHidden = editing || !canCreateTopic
        newTopic.toolTip = attaching ? "Create a topic and attach this session" : "Create a topic without changing sessions"
        listTop.constant = newTopic.isHidden ? 6 : 32
        search.placeholderString = "Filter topics"
        switch topicMode {
        case .attach:
            search.placeholderString = "Find or create a topic"
            let keys = editing ? "↵ Create & Attach   ·   Esc Cancel" : "↵ Browse   ·   ⌘↵ Attach"
            showHint(keys + "\n" + TopicMode.moveHint, help: topicMode.help)
        case .manage(let undo):
            showHint("↵ Browse   ·   ⌘↵ Manage\nTo switch, first choose “" + undo + "”.", help: topicMode.help)
        case .unavailable(let reason):
            showHint(reason, help: topicMode.help)
        }
        if editing && !attaching { showHint("↵ Create   ·   Esc Cancel\nExisting assignments stay unchanged.") }
        search.setAccessibilityLabel(search.placeholderString)
        browse.title = topicRoot.map { shortPath($0) } ?? ""
        browse.isEnabled = topicRoot != nil && topicIssue == nil
        browse.setAccessibilityLabel("Show topics folder in Finder")
        browse.image = NSImage(systemSymbolName: topicIssue == nil ? "folder" : "exclamationmark.triangle", accessibilityDescription: nil)
        browse.toolTip = [topicRoot, topicIssue].compactMap { $0 }.joined(separator: "\n")
        refresh.toolTip = "Refresh topics"
        refresh.setAccessibilityLabel("Refresh topics")
        refresh.isEnabled = true
    }

    func update(_ section: Section, entries: [Entry], selected: URL?) {
        lists[section] = entries
        current[section] = selected
        if section == .artifacts {
            current[.files] = selected
            if !isHidden && self.section == .files { table.reloadData() }
        }
        if !isHidden && self.section == section && !(section == .files && fileResults != nil) { reload(preserveSelection: true) }
    }

    func present(_ section: Section) {
        endTopicCreation(focusSearch: false)
        newTopic.isHidden = true
        listTop.constant = 6
        fileSearch.cancel(discardIndex: true)
        fileResults = nil
        pendingReveal = nil
        searching = false
        self.section = section
        heading.stringValue = section.title
        showHint(nil)
        let name = section.title.lowercased()
        search.placeholderString = section == .files ? "Find files or paths" : "Filter " + name
        search.setAccessibilityLabel(search.placeholderString)
        search.toolTip = section == .files ? "Search by name or relative path, including closed folders. Generated folders are skipped." : nil
        table.setAccessibilityLabel("Workspace " + name)
        search.stringValue = ""
        browse.isEnabled = true
        refresh.isHidden = section == .artifacts
        refresh.setAccessibilityLabel("Refresh files")
        browse.image = NSImage(systemSymbolName: section == .files ? "folder" : "doc.badge.plus", accessibilityDescription: nil)
        if section == .topics {
            configureTopics()
        } else if section == .files {
            pendingReveal = current[.files]
            refreshFiles()
        } else {
            browse.title = "Choose file…"
            browse.setAccessibilityLabel("Choose file")
            browse.toolTip = "Open another file (⌘O)"
        }
        isHidden = false
        superview?.layoutSubtreeIfNeeded()
        reload()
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
        guard section == .files, let window else { onBrowse?(); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = tree.root
        panel.prompt = "Browse folder"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.loadTree(url) }
        }
    }
    @objc private func clicked() { choose(table.clickedRow) }
    private func choose(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        if rows[index].createsTopic {
            performTopicAction(index, anchor: search)
            return
        }
        if rows[index].folder, let directory = rows[index].url {
            if fileResults != nil { showInTree(index) }
            else { tree.toggle(directory, depth: rows[index].depth) }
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
        onTopicAction?(action, anchor)
    }

    func clearTopicFilter(revealing topic: URL? = nil) {
        guard section == .topics else { return }
        search.stringValue = ""
        pendingReveal = topic
        reload()
    }

    private func reload(preserveSelection: Bool = false) {
        let query = self.query
        let prior = preserveSelection && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        let all = lists[section] ?? []
        if section == .files {
            rows = fileResults ?? all
        } else if query.isEmpty {
            rows = all
        } else {
            rows = all.filter { $0.title.localizedStandardContains(query) || $0.detail?.localizedStandardContains(query) == true }
        }
        if canCreateTopic, attaching, TopicLibrary.isValidName(query),
           !rows.contains(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame }) {
            rows.append(Entry(title: "Create & attach “" + query + "”", url: nil, symbol: "plus",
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
        case .artifacts:
            empty.stringValue = query.isEmpty ? "No artifacts yet" : "No matching artifacts"
            let noFiles = !all.contains { $0.url != nil }
            showHint(noFiles && query.isEmpty ? "Choose a file or browse Files to open a preview." : nil)
        case .topics:
            empty.stringValue = query.isEmpty ? (topicIssue ?? "No topics yet") : "No matching topics"
        }
        empty.isHidden = topicForm != nil || !rows.isEmpty
        guard !rows.isEmpty else { return }
        if let pendingReveal, let index = rows.firstIndex(where: { $0.url?.path == pendingReveal.path }) {
            self.pendingReveal = nil
            highlight(index)
            return
        }
        let exact = section == .topics && !query.isEmpty
            ? rows.firstIndex { $0.url != nil && $0.title.caseInsensitiveCompare(query) == .orderedSame } : nil
        let index = prior.flatMap { entry in rows.firstIndex { $0.url == entry.url && $0.title == entry.title } }
            ?? exact ?? (query.isEmpty ? rows.firstIndex { $0.url == current[section] } : nil) ?? 0
        highlight(index)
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
        switch command {
        case #selector(moveDown(_:)): highlight(table.selectedRow + 1)
        case #selector(moveUp(_:)): highlight(table.selectedRow - 1)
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard section != .topics, rows.indices.contains(row),
              let url = rows[row].url, url.isFileURL else { return nil }
        return url as NSURL
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].detail == nil ? (section == .files ? 26 : 30) : 40
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("workspaceEntry")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? EntryCell ?? EntryCell()
        cell.identifier = id
        let entry = rows[row]
        cell.configure(entry, current: entry.url == current[section] && !entry.createsTopic,
                       tree: section == .files && fileResults == nil, result: section == .files && fileResults != nil,
                       expanded: entry.folder && entry.url.map(tree.expanded.contains) == true)
        cell.actionButton.target = self
        cell.actionButton.action = #selector(rowAction(_:))
        return cell
    }

    private final class EntryCell: NSTableCellView {
        let actionButton = PlainButton()
        private var indent: NSLayoutConstraint!
        private let disclosure = NSImageView(), icon = NSImageView(), check = NSImageView()
        private let name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            actionButton.focusRingType = .none
            check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Current")
            check.contentTintColor = .controlAccentColor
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
            let row = NSStackView(views: [disclosure, icon, labels, check, actionButton])
            row.spacing = 6
            row.setCustomSpacing(3, after: disclosure)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            indent = row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
            NSLayoutConstraint.activate([
                disclosure.widthAnchor.constraint(equalToConstant: 11),
                icon.widthAnchor.constraint(equalToConstant: 18),
                check.widthAnchor.constraint(equalToConstant: 16),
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
            name.font = .systemFont(ofSize: 13, weight: current ? .semibold : .regular)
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
            check.isHidden = !current
            toolTip = entry.url?.path
            let state = entry.folder ? (tree ? (expanded ? "Expanded" : "Collapsed") : "Folder") : nil
            setAccessibilityLabel([entry.title, entry.detail, state, current ? "Current" : nil].compactMap { $0 }.joined(separator: ", "))
        }
    }
}
