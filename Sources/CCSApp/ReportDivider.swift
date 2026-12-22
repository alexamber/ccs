import AppKit

/// AppKit sends resize notifications for divider drags, pane visibility,
/// terminal replacement and window resizes alike. Only a divider interaction
/// should update the preferred geometry.
class WorkspaceSplitView: NSSplitView {
    private(set) var adjustingDivider = false

    override func mouseDown(with event: NSEvent) {
        adjustingDivider = true
        defer { adjustingDivider = false }
        super.mouseDown(with: event)
    }

    override func setPosition(_ position: CGFloat, ofDividerAt index: Int) {
        let wasAdjusting = adjustingDivider
        adjustingDivider = true
        defer { adjustingDivider = wasAdjusting }
        super.setPosition(position, ofDividerAt: index)
    }
}

/// AppKit tracks the native divider. Resizing the whole window preserves the
/// preferred split, even after the panes temporarily reach their minimums.
final class ReportDivider: WorkspaceSplitView, NSSplitViewDelegate {
    private(set) var fraction: CGFloat = 0.6
    private var positioning = false
    var onChange: ((CGFloat) -> Void)?
    private var available: CGFloat { max(0, bounds.width - dividerThickness) }
    // Give the extra pane its own proportions. Closing Sessions restores
    // the document split exactly, including after a resize or divider drag.
    private var sessionsVisible = false
    private var sideVisible = true
    private weak var listOnly: WorkspaceSessionPane?
    private var divided: Bool { reportVisible && sideVisible }

    func setSide(visible: Bool, split: Bool) {
        let pane = subviews.last as? WorkspaceSessionPane
        let list = visible && !split && pane?.hasChooser == true ? pane : nil
        guard visible != sideVisible || split != sessionsVisible || list !== listOnly else { return }
        listOnly = list
        sideVisible = visible
        sessionsVisible = split
        subviews.last?.isHidden = !visible
        arrange()
    }
    private var columns: Bool { sessionsVisible && available >= 1100 }
    private(set) var pairedFraction: CGFloat?
    private(set) var stackedFraction: CGFloat?
    private var minimum: CGFloat {
        if listOnly != nil { return min(320, ceil(available * 0.53)) }
        return min(320, floor(available * (sessionsVisible ? 0.42 : 0.5)))
    }
    private var maximum: CGFloat {
        if listOnly != nil { return available - min(310, floor(available * 0.47)) }
        if columns { return available - WorkspaceSessionPane.columnThreshold }
        if sessionsVisible { return max(minimum, available - min(410, max(302, floor(available / 2)))) }
        return available - minimum
    }

    func install(report: NSView, sidebar: NSView, fraction: CGFloat) {
        isVertical = true
        dividerStyle = .thin
        delegate = self
        addSubview(report)
        addSubview(sidebar)
        self.fraction = fraction.isFinite && (0...1).contains(fraction) ? fraction : 0.6
        arrange()
    }

    override var dividerThickness: CGFloat { divided ? 9 : 0 }
    override func drawDivider(in rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.midX - 1.5, y: rect.midY - 18, width: 3, height: 36), xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard divided else { return }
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
    func balance() {
        if let listOnly {
            listOnly.setColumnWidth(nil)
            arrange()
        } else if sessionsVisible {
            if columns { pairedFraction = nil } else { stackedFraction = nil }
            arrange()
        } else { setPosition(round(available / 2), ofDividerAt: 0) }
    }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { minimum }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { maximum }
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { arrange() }

    private var preferredWidth: CGFloat {
        if let listOnly {
            return max(minimum, min(maximum, available - listOnly.preferredColumnWidth))
        }
        let proportion: CGFloat
        if columns { proportion = pairedFraction ?? 0.35 }
        else if sessionsVisible { proportion = stackedFraction ?? 0.50 }
        else { proportion = fraction }
        return max(minimum, min(maximum, round(available * proportion)))
    }

    func restore(_ layout: TopicWorkspaceHistory.Layout) {
        fraction = (0...1).contains(layout.documentWidth) ? layout.documentWidth : 0.6
        pairedFraction = layout.pairedWidth.flatMap { (0...1).contains($0) ? $0 : nil }
        stackedFraction = layout.stackedWidth.flatMap { (0...1).contains($0) ? $0 : nil }
        arrange()
    }

    private func arrange() {
        guard subviews.count == 2, !positioning else { return }
        positioning = true
        let width = divided ? preferredWidth : (reportVisible ? available : 0)
        // Hidden AppKit viewers still enforce their minimum content width.
        if reportVisible { subviews[0].frame = NSRect(x: 0, y: 0, width: width, height: bounds.height) }
        if sideVisible {
            subviews[1].frame = NSRect(x: width + dividerThickness, y: 0, width: available - width, height: bounds.height)
        }
        positioning = false
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard divided, !positioning, subviews.count == 2, available > 0 else { return }
        let width = subviews[0].frame.width
        guard abs(width - preferredWidth) >= 0.5 else { return }
        guard adjustingDivider else { arrange(); return }
        if let listOnly { listOnly.setColumnWidth(available - width) }
        else if columns { pairedFraction = width / available }
        else if sessionsVisible { stackedFraction = width / available }
        else {
            fraction = width / available
            onChange?(fraction)
        }
    }
}
