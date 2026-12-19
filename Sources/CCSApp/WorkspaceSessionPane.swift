import AppKit

/// The workspace's right side owns the terminal, its footer and the temporary
/// session chooser. Resizing here keeps SwiftTerm attached to the same window.
final class WorkspaceSessionPane: NSView {
    let footer = SessionFooter()
    private let separator = NSBox()
    private weak var terminal: ReportEmbeddedTerminal?
    private weak var chooser: NSView?
    var onHideFocusedTerminal: (() -> Void)?
    var hasArtifact = false {
        didSet { if hasArtifact != oldValue { arrange() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        separator.boxType = .separator
        separator.isHidden = true
        addSubview(separator)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(terminal: ReportEmbeddedTerminal?, chooser: NSView? = nil) {
        if self.terminal !== terminal {
            self.terminal?.removeFromSuperview()
            self.terminal = terminal
            if let terminal {
                terminal.frame = bounds.divided(atDistance: SessionFooter.height, from: .minYEdge).remainder
                addSubview(terminal)
                if footer.superview == nil { addSubview(footer) }
            } else {
                footer.removeFromSuperview()
            }
        }
        if self.chooser !== chooser {
            self.chooser?.removeFromSuperview()
            self.chooser = chooser
            if let chooser { addSubview(chooser) }
        }
        arrange()
    }

    func removeTerminal() { show(terminal: nil, chooser: chooser) }

    override func resizeSubviews(withOldSize oldSize: NSSize) { arrange() }

    private func arrange() {
        // Keep space for a readable terminal. With a document on the left,
        // the chooser uses the existing right pane instead of a third column.
        let split = chooser != nil && terminal != nil && !hasArtifact && bounds.width >= 800
        var area = bounds
        separator.isHidden = !split
        if let chooser {
            let width = split ? min(510, max(350, round(bounds.width * 0.36))) : bounds.width
            let panes = bounds.divided(atDistance: width, from: .maxXEdge)
            chooser.frame = panes.slice
            if split {
                let edge = panes.remainder.divided(atDistance: 1, from: .maxXEdge)
                separator.frame = edge.slice
                area = edge.remainder
            }
        }
        let visible = terminal != nil && (chooser == nil || split)
        window?.acceptsMouseMovedEvents = visible
        footer.isHidden = !visible || terminal?.terminal == nil
        guard let terminal else { return }
        if !visible {
            if !terminal.isHidden && window?.firstResponder === terminal.terminal { onHideFocusedTerminal?() }
            terminal.isHidden = true
            return
        }
        let rows = area.divided(atDistance: SessionFooter.height, from: .minYEdge)
        footer.frame = rows.slice
        if terminal.frame != rows.remainder { terminal.frame = rows.remainder }
        terminal.isHidden = false
    }
}
