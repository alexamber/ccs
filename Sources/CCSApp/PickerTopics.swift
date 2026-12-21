import AppKit
import CCSCore

private final class TopicTable: NSTableView {
    var onOpen: (() -> Void)?
    var onEscape: (() -> Void)?
    var onNavigate: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onEscape { onEscape() }
        else if [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onOpen?()
        } else {
            let previous = selectedRow
            super.keyDown(with: event)
            if selectedRow != previous { onNavigate?() }
        }
    }
}

/// Shared keyboard-accessible list for the sidebar and row chooser.
final class PickerTopics: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    enum Choice: Equatable {
        case topic(SessionTopic, detail: String)
        case all
        case create(String)
        case remove(String)

        var topic: SessionTopic? {
            if case .topic(let topic, _) = self { return topic }
            return nil
        }
    }

    private let heading = NSTextField(labelWithString: "Topics")
    private let table = TopicTable()
    fileprivate let scroll = NSScrollView()
    let newTopicButton = PickerTopics.creationButton()
    private var choices: [Choice] = []
    private(set) var filing = false
    var isSearchTarget = false
    var onPick: ((Choice) -> Void)?
    var onNavigate: (() -> Void)? {
        didSet { table.onNavigate = onNavigate }
    }
    var isListFocused: Bool { window?.firstResponder === table }
    @discardableResult func focus(onEscape: (() -> Void)? = nil) -> Bool {
        table.onEscape = onEscape
        return window?.makeFirstResponder(table) == true
    }
    func redrawSelection() {
        guard table.selectedRow >= 0 else { return }
        table.rowView(atRow: table.selectedRow, makeIfNecessary: false)?.needsDisplay = true
    }
    var selected: Choice? { choices.indices.contains(table.selectedRow) ? choices[table.selectedRow] : nil }

    fileprivate static func creationButton() -> PlainButton {
        let button = PlainButton(title: "New topic", target: nil, action: nil)
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        button.imagePosition = .imageLeading
        button.restingTint = .controlAccentColor
        button.setAccessibilityLabel("New topic")
        button.toolTip = "Create a topic folder"
        return button
    }

    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 8
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        let headingRow = NSStackView(views: [heading, NSView(), newTopicButton])
        headingRow.alignment = .centerY
        headingRow.spacing = 4
        addArrangedSubview(headingRow)
        headingRow.heightAnchor.constraint(equalToConstant: 24).isActive = true
        headingRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        table.headerView = nil; table.style = .plain; table.backgroundColor = .clear
        table.addTableColumn(NSTableColumn(identifier: .init("topic")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 28; table.delegate = self; table.dataSource = self
        table.target = self; table.action = #selector(pickClick); table.onOpen = { [weak self] in self?.pickSelected() }
        table.setAccessibilityLabel("Topics")
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func display(_ next: [Choice], filing: Bool, highlight: SessionTopic?, selectFirst: Bool) {
        let changed = next != choices || self.filing != filing
        let keep = self.filing == filing ? selected : nil
        self.filing = filing; heading.stringValue = filing ? "File in topic" : "Topics"
        if changed { choices = next; table.reloadData() }
        let index: Int?
        if !filing, isListFocused, let keep, let current = choices.firstIndex(of: keep) { index = current }
        else if let highlight { index = choices.firstIndex { $0.topic == highlight } }
        else if selectFirst {
            index = keep.flatMap { choices.firstIndex(of: $0) }.flatMap { choices[$0] == .all ? nil : $0 }
                ?? choices.firstIndex { $0 != .all }
        } else { index = choices.firstIndex(of: .all) }
        arrangedSubviews.first?.isHidden = filing
        if let index {
            if table.selectedRow != index { table.selectRowIndexes([index], byExtendingSelection: false); table.scrollRowToVisible(index) }
        } else if table.selectedRow >= 0 { table.deselectAll(nil) }
    }
    func move(_ delta: Int) {
        guard !choices.isEmpty else { return }
        let index = max(0, min(choices.count - 1, table.selectedRow + delta))
        table.selectRowIndexes([index], byExtendingSelection: false); table.scrollRowToVisible(index)
    }
    @objc func pickSelected() { if let selected { onPick?(selected) } }
    @objc private func pickClick() { if table.clickedRow >= 0 { pickSelected() } }
    func numberOfRows(in tableView: NSTableView) -> Int { choices.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = PickerRow()
        view.activeSelection = { [weak self] in
            guard let self else { return false }
            return self.filing || self.isSearchTarget || self.isListFocused
        }
        return view
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let title: String, detail: String, symbol: String
        switch choices[row] {
        case .all: title = "All sessions"; detail = ""; symbol = "rectangle.stack"
        case .topic(let topic, let hint): title = topic.name; detail = hint; symbol = "folder"
        case .remove(let action): title = action; detail = ""; symbol = "minus.circle"
        case .create(let name): title = "Create “" + name + "”"; detail = ""; symbol = "plus"
        }
        let label = NSTextField(labelWithString: title); label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        let count = NSTextField(labelWithString: detail); count.font = .systemFont(ofSize: 10); count.textColor = .secondaryLabelColor
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [icon, label, count]); stack.spacing = 5
        stack.toolTip = choices[row].topic?.folder ?? title
        stack.setAccessibilityLabel([title, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        return stack
    }
}

final class TopicChooser: NSViewController, NSSearchFieldDelegate {
    let field = NSSearchField()
    let list = PickerTopics()
    let creation = TopicCreationForm(attaching: true)
    let newTopicButton = PickerTopics.creationButton()
    private let header = NSStackView()
    private let catalog: TopicCatalog
    private let session: Session
    private let undoTitle: String?
    private let showCurrent: Bool
    private let suggestion: SessionTopic?
    var onCancel: (() -> Void)?
    var onResize: ((NSSize) -> Void)?

    init(session: Session, catalog: TopicCatalog, showCurrent: Bool = false, suggestion: SessionTopic? = nil) {
        self.session = session
        self.catalog = catalog
        self.undoTitle = catalog.undoTitle(for: session)
        self.showCurrent = showCurrent
        self.suggestion = suggestion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var canCreate: Bool {
        session.topic == nil && undoTitle == nil &&
            catalog.discoveryIssue == nil && !session.key.hasPrefix("codex:local-")
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        field.placeholderString = "Find a topic"
        field.setAccessibilityLabel("Find or create a topic for " + session.displayTitle)
        field.delegate = self; field.sendsSearchStringImmediately = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.isHidden = session.topic != nil || undoTitle != nil
        newTopicButton.isHidden = !canCreate
        newTopicButton.toolTip = "Create a new topic and attach this session"
        newTopicButton.target = self
        newTopicButton.action = #selector(beginCreation)
        header.alignment = .centerY
        header.addArrangedSubview(field)
        header.addArrangedSubview(newTopicButton)
        stack.addArrangedSubview(header); stack.addArrangedSubview(list)
        for control in [header, list] {
            let width = showCurrent ? control.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16)
                                    : control.widthAnchor.constraint(equalToConstant: TopicCreationForm.preferredWidth)
            width.isActive = true
        }
        header.isHidden = field.isHidden
        list.addArrangedSubview(creation)
        creation.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        creation.isHidden = true
        creation.onCancel = { [weak self] in self?.cancelCreation() }
        creation.onCreate = { [weak self] name in
            guard let self, self.canCreate, !self.creation.isHidden else { return }
            self.list.onPick?(.create(name))
        }
        view = stack
        reload()
    }

    @objc private func beginCreation() {
        guard canCreate, creation.isHidden else { return }
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        creation.prepare(existingNames: catalog.topics.map(\.name), suggestedName: catalog.named(query) == nil ? query : "")
        header.isHidden = true
        list.scroll.isHidden = true
        creation.isHidden = false
        preferredContentSize = NSSize(width: 244, height: 18 + TopicCreationForm.preferredHeight)
        onResize?(preferredContentSize)
        creation.focus()
    }

    @discardableResult func cancelCreation() -> Bool {
        guard !creation.isHidden else { return false }
        creation.isHidden = true
        list.scroll.isHidden = false
        header.isHidden = false
        reload()
        view.window?.makeFirstResponder(field)
        return true
    }

    func reload() {
        guard creation.isHidden else { return }
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var choices: [PickerTopics.Choice]
        if let undo = undoTitle {
            choices = []
            if showCurrent, let current = session.topic { choices.append(.topic(current, detail: "Open topic")) }
            choices.append(.remove(undo))
        }
        else {
            choices = catalog.topics.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                .map { .topic($0, detail: "") }
            if let suggestion, let index = choices.firstIndex(where: { $0.topic == suggestion }) {
                choices.remove(at: index)
                choices.insert(.topic(suggestion, detail: "Suggested"), at: 0)
            } else if showCurrent, query.isEmpty, let recent = UserDefaults.standard.string(forKey: "lastFiledTopic"),
                      let index = choices.firstIndex(where: { $0.topic?.folder == recent }) {
                choices.insert(choices.remove(at: index), at: 0)
            }
            if canCreate, TopicLibrary.isValidName(query), catalog.named(query) == nil { choices.append(.create(query)) }
        }
        list.display(choices, filing: true, highlight: nil, selectFirst: true)
        preferredContentSize = NSSize(width: 244, height: 18 + (field.isHidden ? 0 : 28) + CGFloat(max(1, min(6, choices.count))) * 31)
        onResize?(preferredContentSize)
    }
    func controlTextDidChange(_ obj: Notification) { reload() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): list.move(1)
        case #selector(NSResponder.moveUp(_:)): list.move(-1)
        case #selector(NSResponder.insertNewline(_:)): list.pickSelected()
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }
}
