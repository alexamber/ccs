import AppKit

/// Both hosts stay mounted when the split changes direction. In particular,
/// resizing never replaces the PTY view or moves its first responder.
final class WorkspaceSessionPane: WorkspaceSplitView, NSSplitViewDelegate {
    static let columnThreshold: CGFloat = 740
    // A native divider drag can expose the previous terminal surface under
    // the transparent search and filter controls before the next PTY redraw.
    private final class ChooserHost: NSView {
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            dirtyRect.fill()
        }
    }

    private let terminalHost = NSView(), chooserHost = ChooserHost()
    let footer = SessionFooter()
    // The main pane hosts either SwiftTerm or the live Ask view. Both use
    // the same split dimensions, but only a real terminal owns the footer.
    private weak var terminal: NSView?
    private weak var chooser: NSView?
    private var positioning = false
    private(set) var columnWidth: CGFloat?
    private(set) var rowHeight: CGFloat?
    var preferredColumnWidth: CGFloat { columnWidth ?? 320 }
    func setColumnWidth(_ width: CGFloat?) { columnWidth = width }
    var onLayoutChange: ((_ hasContent: Bool, _ split: Bool) -> Void)?
    var hasChooser: Bool { chooser != nil }
    private(set) var showsTerminal = false
    private var split: Bool { showsTerminal && hasChooser }

    override init(frame: NSRect) {
        super.init(frame: frame)
        dividerStyle = .thin
        delegate = self
        for host in [terminalHost, chooserHost] {
            host.wantsLayer = true
            host.clipsToBounds = true
            addSubview(host)
        }
        arrange()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(terminal: NSView?, chooser: NSView? = nil, terminalVisible: Bool = true) {
        if self.terminal !== terminal {
            self.terminal?.removeFromSuperview()
            self.terminal = terminal
            if let terminal { terminalHost.addSubview(terminal) }
            if !(terminal is ReportEmbeddedTerminal) { footer.removeFromSuperview() }
        }
        if self.chooser !== chooser {
            self.chooser?.removeFromSuperview()
            self.chooser = chooser
            if let chooser { chooserHost.addSubview(chooser) }
        }
        showsTerminal = terminal != nil && terminalVisible
        onLayoutChange?(showsTerminal || hasChooser, split)
        window?.acceptsMouseMovedEvents = showsTerminal
        arrange()
        needsDisplay = true
    }

    func removeTerminal() { show(terminal: nil, chooser: chooser) }

    override var dividerThickness: CGFloat { split ? 12 : 0 }
    override func drawDivider(in rect: NSRect) {
        guard split else { return }
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        NSColor.tertiaryLabelColor.setFill()
        let size = isVertical ? NSSize(width: 3, height: 36) : NSSize(width: 36, height: 3)
        let handle = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                            width: size.width, height: size.height)
        NSBezierPath(roundedRect: handle, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard split else { return }
        if event.clickCount == 2 {
            if isVertical { columnWidth = nil } else { rowHeight = nil }
            arrange()
        } else { super.mouseDown(with: event) }
    }

    private var available: CGFloat { max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness) }
    private var minimumTerminal: CGFloat { min(isVertical ? 410 : 208, floor(available * 0.53)) }
    private var minimumChooser: CGFloat { min(isVertical ? 310 : 182, floor(available * 0.47)) }
    private var chooserSize: CGFloat {
        let preferred = isVertical
            ? preferredColumnWidth
            : rowHeight ?? min(240, round(available * 0.30))
        return min(available - minimumTerminal, max(minimumChooser, preferred))
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { minimumTerminal }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { available - minimumChooser }
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { arrange() }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !positioning, split else { return }
        let size = isVertical ? chooserHost.frame.width : chooserHost.frame.height
        if abs(size - chooserSize) >= 0.5 {
            guard adjustingDivider else { arrange(); return }
            if isVertical { columnWidth = size } else { rowHeight = size }
        }
        layoutContents()
    }

    func restore(_ layout: TopicWorkspaceHistory.Layout) {
        columnWidth = layout.listWidth
        rowHeight = layout.listHeight
        arrange()
    }

    private func arrange() {
        guard !positioning, subviews.count == 2 else { return }
        positioning = true
        defer { positioning = false }
        let columns = bounds.width >= Self.columnThreshold
        if isVertical != columns { isVertical = columns }
        terminalHost.isHidden = !showsTerminal
        chooserHost.isHidden = chooser == nil
        if split {
            let edge: CGRectEdge = columns ? .maxXEdge : .maxYEdge
            let panes = bounds.divided(atDistance: chooserSize, from: edge)
            chooserHost.frame = panes.slice
            terminalHost.frame = panes.remainder.divided(atDistance: dividerThickness, from: edge).remainder
        } else if showsTerminal {
            terminalHost.frame = bounds
        } else if chooser != nil {
            chooserHost.frame = bounds
        }
        layoutContents()
    }

    private func layoutContents() {
        if let chooser, chooser.frame != chooserHost.bounds { chooser.frame = chooserHost.bounds }
        guard showsTerminal, let terminal else { return }
        guard let terminal = terminal as? ReportEmbeddedTerminal else {
            if terminal.frame != terminalHost.bounds { terminal.frame = terminalHost.bounds }
            return
        }
        let rows = terminalHost.bounds.divided(atDistance: SessionFooter.height, from: .minYEdge)
        footer.isHidden = terminal.terminal == nil
        footer.frame = rows.slice
        if footer.superview == nil { terminalHost.addSubview(footer) }
        if terminal.frame != rows.remainder { terminal.frame = rows.remainder }
    }
}
