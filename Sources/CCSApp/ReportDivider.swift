import AppKit

/// AppKit tracks the native divider. Resizing the whole window preserves the
/// preferred split, even after the panes temporarily reach their minimums.
final class ReportDivider: NSSplitView, NSSplitViewDelegate {
    private var fraction: CGFloat = 0.6
    private var positioning = false
    var onChange: ((CGFloat) -> Void)?
    private var available: CGFloat { max(0, bounds.width - dividerThickness) }
    private var minimum: CGFloat { min(320, floor(available / 2)) }

    func install(report: NSView, sidebar: NSView, fraction: CGFloat) {
        isVertical = true
        dividerStyle = .thin
        delegate = self
        addSubview(report)
        addSubview(sidebar)
        self.fraction = fraction.isFinite && (0...1).contains(fraction) ? fraction : 0.6
        arrange()
    }

    override var dividerThickness: CGFloat { reportVisible ? 9 : 0 }
    override func drawDivider(in rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.midX - 1.5, y: rect.midY - 18, width: 3, height: 36), xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard reportVisible else { return }
        if event.clickCount == 2 { balance() }
        else { super.mouseDown(with: event) }
    }

    private(set) var reportVisible = true
    func setReportVisible(_ visible: Bool) {
        guard visible != reportVisible else { return }
        reportVisible = visible
        subviews.first?.isHidden = !visible
        arrange()
    }
    func balance() { setPosition(round(available / 2), ofDividerAt: 0) }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { minimum }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { available - minimum }
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { arrange() }

    private var preferredWidth: CGFloat { max(minimum, min(available - minimum, round(available * fraction))) }

    private func arrange() {
        guard subviews.count == 2, !positioning else { return }
        positioning = true
        let width = reportVisible ? preferredWidth : 0
        // Hidden AppKit viewers still enforce their minimum content width.
        if reportVisible { subviews[0].frame = NSRect(x: 0, y: 0, width: width, height: bounds.height) }
        subviews[1].frame = NSRect(x: width + dividerThickness, y: 0, width: available - width, height: bounds.height)
        positioning = false
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard reportVisible, !positioning, subviews.count == 2, available > 0 else { return }
        let width = subviews[0].frame.width
        guard abs(width - preferredWidth) >= 0.5 else { return }
        fraction = width / available
        onChange?(fraction)
    }
}
