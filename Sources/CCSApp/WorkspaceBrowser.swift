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
    var onRefreshTopics: (() -> Void)?
    private var topicRoot: String?
    private var topicIssue: String?
    private var topicMode = TopicMode.unavailable("Loading topics…")
    private let topicHint = NSTextField(wrappingLabelWithString: "")
    private lazy var collapseHint = topicHint.heightAnchor.constraint(equalToConstant: 0)
    private let tree = WorkspaceFileTree()
    private var workspaceRoot: URL?
    private var treeMessage: String?
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "")
    private let browse = PlainButton(), refresh = PlainButton()
    private let actions = NSStackView()
    var hasFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder === search.currentEditor() || (responder as? NSView)?.isDescendant(of: self) == true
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
            let entries = nodes.map { node in
                let symbol = node.isFolder ? "folder.fill" : WorkspaceControls.fileSymbol(node.url)
                return Entry(title: node.url.lastPathComponent, url: node.url, symbol: symbol, depth: node.depth, folder: node.isFolder)
            }
            self.update(.files, entries: entries, selected: self.current[.artifacts])
        }
        search.delegate = self
        search.sendsSearchStringImmediately = true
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
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        empty.textColor = .secondaryLabelColor
        topicHint.font = .systemFont(ofSize: 11)
        topicHint.textColor = .secondaryLabelColor
        topicHint.maximumNumberOfLines = 3
        topicHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        topicHint.isHidden = true
        WorkspaceControls.icon(refresh, "arrow.clockwise", "Refresh files")
        refresh.target = self
        refresh.action = #selector(refreshSection)
        browse.alignment = .left
        browse.font = .systemFont(ofSize: 12, weight: .medium)
        browse.cell?.lineBreakMode = .byTruncatingMiddle
        browse.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.addArrangedSubview(browse)
        actions.addArrangedSubview(NSView())
        actions.addArrangedSubview(refresh)
        actions.spacing = 4
        browse.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        browse.imagePosition = .imageLeading
        browse.target = self
        browse.action = #selector(chooseFile)
        browse.toolTip = "Open another file (⌘O)"
        let edge = NSBox()
        edge.boxType = .separator
        for item in [search, scroll, topicHint, empty, actions, edge] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actions.heightAnchor.constraint(equalToConstant: 24),
            actions.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            actions.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            refresh.widthAnchor.constraint(equalToConstant: 26),
            scroll.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: topicHint.topAnchor, constant: -4),
            topicHint.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            topicHint.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            topicHint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            collapseHint,
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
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

    override func cancelOperation(_ sender: Any?) {
        guard !search.stringValue.isEmpty else { onDismiss?(); return }
        search.stringValue = ""
        reload()
        window?.makeFirstResponder(search)
    }

    func setFileRoot(_ url: URL?) {
        guard url != workspaceRoot else { return }
        workspaceRoot = url
        loadTree(url)
    }

    private func loadTree(_ url: URL?) {
        tree.setRoot(url)
        if section == .files && !isHidden { refreshFiles() }
    }

    @objc private func refreshSection() {
        if section == .topics { onRefreshTopics?() }
        else { refreshFiles() }
    }

    private func refreshFiles() {
        browse.title = tree.root.map { $0.lastPathComponent + "…" } ?? "Choose folder…"
        browse.setAccessibilityLabel("Choose folder")
        refresh.isEnabled = tree.root != nil
        browse.toolTip = (tree.root?.path ?? "") + "\nChoose a different root folder"
        tree.refresh()
    }

    func updateTopics(_ entries: [Entry], selected: URL?, root: String?, issue: String?, mode: TopicMode) {
        topicRoot = root
        topicIssue = issue
        topicMode = mode
        if section == .topics && !isHidden { configureTopics() }
        update(.topics, entries: entries, selected: selected)
    }

    private func configureTopics() {
        search.placeholderString = "Filter topics"
        switch topicMode {
        case .attach:
            search.placeholderString = "Find or create a topic"
            topicHint.stringValue = "↵ Browse   ·   ⌘↵ Attach\n" + TopicMode.moveHint
        case .manage(let undo):
            topicHint.stringValue = "↵ Browse   ·   ⌘↵ Manage\nTo switch, first choose “" + undo + "”."
        case .unavailable(let reason):
            topicHint.stringValue = reason
        }
        search.setAccessibilityLabel(search.placeholderString)
        topicHint.toolTip = topicMode.help
        browse.title = topicRoot.map { shortPath($0) } ?? "Topics"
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
        if !isHidden && self.section == section { reload(preserveSelection: true) }
    }

    func present(_ section: Section) {
        self.section = section
        topicHint.isHidden = section != .topics
        collapseHint.isActive = topicHint.isHidden
        let name = section.title.lowercased()
        search.placeholderString = "Filter " + name
        search.setAccessibilityLabel("Filter " + name)
        table.setAccessibilityLabel("Workspace " + name)
        search.stringValue = ""
        browse.isEnabled = true
        refresh.isHidden = section == .artifacts
        refresh.setAccessibilityLabel("Refresh files")
        browse.image = NSImage(systemSymbolName: section == .files ? "folder" : "doc.badge.plus", accessibilityDescription: nil)
        if section == .topics {
            configureTopics()
        } else if section == .files {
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
            let depth = rows[index].depth
            if !search.stringValue.isEmpty { search.stringValue = "" }
            tree.toggle(directory, depth: depth)
            return
        }
        onSelect?(section, rows[index].url)
    }

    @objc private func topicButton(_ sender: NSButton) {
        performTopicAction(table.row(for: sender), anchor: sender)
    }

    func attachSelected() {
        guard section == .topics else { return }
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

    func clearTopicFilter() {
        guard section == .topics else { return }
        search.stringValue = ""
        reload()
    }

    private func reload(preserveSelection: Bool = false) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let prior = preserveSelection && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        rows = (lists[section] ?? []).filter {
            query.isEmpty || $0.title.localizedStandardContains(query) || $0.detail?.localizedStandardContains(query) == true
        }
        if section == .topics, case .attach = topicMode, TopicLibrary.isValidName(query),
           !rows.contains(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame }) {
            rows.append(Entry(title: "Create & attach “" + query + "”", url: nil, symbol: "plus",
                              topicAction: .create(query)))
        }
        // Filtered rows lose their surrounding folders. Keep their relative
        // paths visible so two files with the same name remain distinguishable.
        if section == .files, !query.isEmpty {
            for index in rows.indices where rows[index].depth > 0 {
                guard let url = rows[index].url else { continue }
                let parents = url.pathComponents.dropLast().suffix(rows[index].depth)
                rows[index].detail = parents.joined(separator: "/")
            }
        }
        table.reloadData()
        empty.stringValue = section == .files ? (treeMessage ?? "No visible files") :
            (section == .topics ? "No matching topics" : "No matching artifacts")
        if section == .files {
            if !query.isEmpty { empty.stringValue = "No matches in expanded folders" }
            else if tree.root == nil { empty.stringValue = "Choose a folder to browse files" }
            refresh.toolTip = treeMessage ?? "Refresh files"
        }
        empty.isHidden = !rows.isEmpty
        guard !rows.isEmpty else { return }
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

    func controlTextDidChange(_ obj: Notification) { reload() }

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
        rows[row].detail == nil ? (section == .files ? 26 : 30) : 44
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("workspaceEntry")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? EntryCell ?? EntryCell()
        cell.identifier = id
        let entry = rows[row]
        cell.configure(entry, current: entry.url == current[section] && !entry.createsTopic, tree: section == .files,
                       expanded: entry.folder && entry.url.map(tree.expanded.contains) == true)
        cell.actionButton.target = self
        cell.actionButton.action = #selector(topicButton(_:))
        return cell
    }

    private final class EntryCell: NSTableCellView {
        let actionButton = PlainButton()
        private var indent: NSLayoutConstraint!
        private let disclosure = NSImageView(), icon = NSImageView(), check = NSImageView()
        private let name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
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

        func configure(_ entry: Entry, current: Bool, tree: Bool, expanded: Bool) {
            indent.constant = tree ? (entry.detail == nil ? 14 * CGFloat(min(entry.depth, 7)) : 0) : 4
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
                actionButton.isHidden = true
            }
            check.isHidden = !current
            toolTip = entry.url?.path
            setAccessibilityLabel([entry.title, entry.detail, entry.folder ? (expanded ? "Expanded" : "Collapsed") : nil, current ? "Current" : nil].compactMap { $0 }.joined(separator: ", "))
        }
    }
}
