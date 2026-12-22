import AppKit

/// Native button tracking and keyboard activation, without a hover bezel.
class PlainButton: NSButton {
    // Let AppKit handle dragging out, cancellation, and keyboard presses.
    private final class Cell: NSButtonCell {
        override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) {
            super.highlight(flag, withFrame: frame, in: view)
            (view as? PlainButton)?.pressed = flag
        }
    }

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set { super.cellClass = newValue }
    }

    var restingTint: NSColor = .secondaryLabelColor {
        didSet { if restingTint != oldValue { updateTint() } }
    }
    var restingOpacity: CGFloat = 1 {
        didSet { updateOpacity() }
    }
    private var pressed = false {
        didSet { updateOpacity() }
    }
    private(set) var hovered = false {
        didSet { if hovered != oldValue { updateTint() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        contentTintColor = restingTint
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            updateTint()
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidHide() { super.viewDidHide(); hovered = false; pressed = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
        pressed = false
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        // AppKit can still report isHighlighted while the action changes the selected pane.
        pressed = false
        return super.sendAction(action, to: target)
    }

    private func updateOpacity() {
        let opacity: CGFloat = pressed ? 0.55 : (hovered && isEnabled ? 1 : restingOpacity)
        if alphaValue != opacity { alphaValue = opacity }
    }

    private func updateTint() {
        updateOpacity()
        let tint: NSColor
        if !hovered || !isEnabled {
            tint = restingTint
        } else if restingTint == .secondaryLabelColor {
            tint = .labelColor
        } else {
            tint = NSColor(name: nil) { [restingTint] appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return restingTint.blended(withFraction: 0.3, of: dark ? .white : .black) ?? .labelColor
            }
        }
        if contentTintColor != tint { contentTintColor = tint }
    }
}

enum WorkspaceControls {
    static func documentFormat(_ label: String) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: ["Preview", "Source"], trackingMode: .selectOne, target: nil, action: nil)
        control.controlSize = .small
        control.setAccessibilityLabel(label)
        control.setToolTip("Show rendered document", forSegment: 0)
        control.setToolTip("View source code", forSegment: 1)
        return control
    }

    static func icon(_ button: PlainButton, _ symbol: String, _ label: String) {
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }

    static func fileSymbol(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "sh", "bash", "zsh", "fish": return "terminal"
        case "json", "jsonl", "yaml", "yml", "toml", "ini", "conf": return "curlybraces"
        case "md", "markdown", "txt", "log", "pdf": return "doc.text"
        case "csv", "tsv", "sql": return "tablecells"
        case "png", "jpg", "jpeg", "webp", "svg", "gif", "heic": return "photo"
        case "swift": return "swift"
        case let ext where SourceHighlight.extensions.contains(ext): return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }

    static func tint(_ symbol: String) -> NSColor {
        switch symbol {
        case "folder.fill", "tag": return .controlAccentColor
        case "terminal", "tablecells", "globe": return .systemTeal
        case "curlybraces", "swift": return .systemOrange
        case "chevron.left.forwardslash.chevron.right", "photo": return .systemPurple
        default: return .secondaryLabelColor
        }
    }
}
