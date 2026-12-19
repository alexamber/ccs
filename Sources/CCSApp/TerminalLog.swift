import AppKit
import SwiftTerm
import CCSCore

/// Saved messages remain readable even when SwiftTerm has discarded the
/// corresponding lines. Only matched rows offer terminal navigation.
final class TerminalLog: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let title = NSTextField(labelWithString: "Timeline")
    private let close = PlainButton()
    private let scroll = NSScrollView()
    private final class MessageTable: NSTableView {
        private(set) var trackingClick = false
        override func mouseDown(with event: NSEvent) {
            trackingClick = true
            defer { trackingClick = false }
            super.mouseDown(with: event)
        }
    }
    private let table = MessageTable()
    private let empty = NSTextField(labelWithString: "No messages yet")
    private let latest = PlainButton(title: "Jump to latest", target: nil, action: nil)
    private var entries = [TerminalTimeline.Stop]()
    private var updating = false
    var onRead: ((Int) -> Void)?
    var onJump: ((Int) -> Void)?
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        WorkspaceControls.icon(close, "xmark", "Close timeline")
        close.target = self
        close.action = #selector(dismiss)
        latest.image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)
        latest.imagePosition = .imageLeading
        latest.target = self
        latest.action = #selector(jumpToLatest)
        latest.toolTip = "Scroll to the latest terminal output"
        latest.controlSize = .small
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 12)
        empty.isHidden = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("turn")))
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(jump)
        table.setAccessibilityLabel("Conversation timeline")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        for view in [title, close, scroll, empty, latest] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 14, y: 9, width: max(0, bounds.width - 50), height: 18)
        close.frame = NSRect(x: bounds.width - 32, y: 5, width: 25, height: 25)
        scroll.frame = NSRect(x: 0, y: 34, width: bounds.width, height: max(0, bounds.height - 66))
        empty.frame = NSRect(x: 0, y: bounds.midY - 9, width: bounds.width, height: 18)
        latest.frame = NSRect(x: 10, y: bounds.height - 28, width: bounds.width - 20, height: 22)
    }

    func display(_ stops: [TerminalTimeline.Stop], selected: Int?) {
        guard entries != stops || entries.isEmpty else { return }
        let prior = table.selectedRow
        updating = true
        defer { updating = false }
        entries = stops
        title.stringValue = stops.last.map { "Timeline  ·  \($0.turn)" } ?? "Timeline"
        empty.isHidden = !entries.isEmpty
        latest.isEnabled = !entries.isEmpty
        table.reloadData()
        let row = selected ?? (prior >= 0 ? prior : entries.count - 2)
        if row >= 0, row < entries.count - 1 {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if row != prior { table.scrollRowToVisible(row) }
        }
    }

    func focusList() { window?.makeFirstResponder(table) }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    @objc private func dismiss() { onClose?() }
    @objc private func jumpToLatest() {
        table.deselectAll(nil)
        if let last = entries.indices.last { onJump?(last) }
        if table.numberOfRows > 0 { table.scrollRowToVisible(table.numberOfRows - 1) }
    }

    // Keyboard and accessibility selections need the same navigation as clicks.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, !table.trackingClick else { return }
        let browsing = window?.firstResponder === table
        jump()
        // Arrow navigation stays in the list. Mouse clicks return to the prompt.
        if browsing { focusList() }
    }

    @objc private func jump() {
        let row = table.selectedRow
        guard !updating, entries.indices.contains(row) else { return }
        onJump?(row)
    }
    @objc private func readButton(_ sender: NSButton) { onRead?(table.row(for: sender)) }

    func numberOfRows(in tableView: NSTableView) -> Int { max(0, entries.count - 1) }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("timelineEntry")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? Row ?? Row()
        cell.identifier = id
        let item = entries[row]
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let role: TerminalTranscriptRole = item.kind == .prompt ? .prompt : .assistant
        cell.number.stringValue = item.kind == .prompt ? "\(item.turn)" : "↳"
        cell.number.textColor = role.color(dark: dark)
        cell.preview.stringValue = item.summary
        cell.preview.font = .systemFont(ofSize: 12, weight: item.kind == .prompt ? .medium : .regular)
        cell.preview.textColor = item.kind == .prompt ? .labelColor : .secondaryLabelColor
        cell.read.target = self
        cell.read.action = #selector(readButton(_:))
        cell.read.isHidden = item.row == nil
        let label = (item.kind == .prompt ? "You" : "Reply") + "  ·  \(item.turn), " + item.summary
        cell.toolTip = (item.row == nil ? "Read saved message" : "Jump to terminal") + "\n" + item.summary
        cell.setAccessibilityLabel(label)
        return cell
    }

    private final class Row: NSTableCellView {
        let number = NSTextField(labelWithString: "")
        let preview = NSTextField(labelWithString: "")
        let read = PlainButton()
        override init(frame: NSRect) {
            super.init(frame: frame)
            number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            number.alignment = .right
            preview.lineBreakMode = .byTruncatingTail
            preview.maximumNumberOfLines = 1
            WorkspaceControls.icon(read, "chevron.right", "Read message")
            read.controlSize = .small
            read.image = read.image?.withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
            for view in [number, preview, read] { addSubview(view) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            number.frame = NSRect(x: 0, y: 6, width: 25, height: 16)
            preview.frame = NSRect(x: 31, y: 5, width: max(0, bounds.width - (read.isHidden ? 35 : 54)), height: 18)
            read.frame = NSRect(x: bounds.width - 21, y: 3, width: 21, height: 22)
        }
    }
}
