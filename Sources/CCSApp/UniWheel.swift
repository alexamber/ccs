import AppKit

/// The buttons dispatch the same menu items as the docked launcher, keeping
/// the selection source captured before the panel took focus.
final class UniWheel: NSPanel, NSViewToolTipOwner {
    enum Choice: String, CaseIterable {
        case ask = "Ask", search = "Search", look = "Look"

        var identifier: NSUserInterfaceItemIdentifier { .init("Uni." + rawValue) }
        var symbol: String {
            switch self {
            case .ask: return "questionmark.bubble"
            case .search: return "magnifyingglass"
            case .look: return "eye"
            }
        }
    }

    struct Layout {
        let origin: NSPoint
        let points: [NSPoint]

        /// Snap toward the usable screen center in eighth turns. At a corner
        /// the two outside actions run parallel to the adjacent screen edges.
        init(center: NSPoint, radius: CGFloat, visible: NSRect) {
            let dx = (visible.midX - center.x) / visible.width
            let dy = (visible.midY - center.y) / visible.height
            let step = CGFloat.pi / 4
            let axis = hypot(dx, dy) < 0.06 ? step * 2 : (atan2(dy, dx) / step).rounded() * step
            func point(_ angle: CGFloat, distance: CGFloat) -> NSPoint {
                NSPoint(x: round(center.x + distance * cos(angle)), y: round(center.y + distance * sin(angle)))
            }
            origin = point(axis, distance: radius)
            let reach = max(61, radius + 36)
            // Read Ask, Search, Look from top to bottom or left to right.
            var arc = [axis - step, axis, axis + step].map { point($0, distance: reach) }
            let start = arc[0], end = arc[2]
            if abs(start.y - end.y) < 1 ? start.x > end.x : start.y < end.y { arc.reverse() }
            points = arc
        }
    }

    private let commands: PaletteMenu
    private let buttons: [ActionButton]
    private let bubble: NSRect
    private let origin: NSPoint
    private var local: Any?, outside: Any?
    private var selected: ActionButton?
    private var keyboardFocus = false
    private var didDrag = false
    private var trackingPress = true
    private weak var anchor: NSView?
    var onDismiss: (() -> Void)?

    init?(menu: PaletteMenu, anchor: NSView, radius: CGFloat) {
        guard let host = anchor.window, let visible = host.screen?.visibleFrame else { return nil }
        let rect = host.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let layout = Layout(center: center, radius: radius, visible: visible)
        let frame = layout.points.reduce(rect) { $0.union(NSRect(origin: $1, size: .zero)) }
            .insetBy(dx: -28, dy: -28).integral
        origin = NSPoint(x: layout.origin.x - frame.minX, y: layout.origin.y - frame.minY)
        bubble = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        commands = menu
        guard Choice.allCases.allSatisfy({ choice in menu.items.contains { $0.identifier == choice.identifier } }) else { return nil }
        buttons = Choice.allCases.map(ActionButton.init)
        self.anchor = anchor
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Follow the launcher's appearance. A nil override tracks the app.
        appearance = host.appearance
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.transient, .fullScreenAuxiliary]
        contentView?.addToolTip(convertFromScreen(bubble), owner: self, userData: nil)
        for (button, point) in zip(buttons, layout.points) {
            button.setFrameOrigin(NSPoint(x: point.x - frame.minX - button.bounds.midX,
                                          y: point.y - frame.minY - button.bounds.midY))
            button.target = self
            button.action = #selector(choose(_:))
            contentView?.addSubview(button)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                    userData: UnsafeMutableRawPointer?) -> String {
        "Right-click Uni again for the full menu"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for button in buttons { button.reveal(from: origin) }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outside = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.dismiss() }
        // AppKit still sends the initial drag and release to the original bubble.
        local = NSEvent.addLocalMonitorForEvents(matching: clicks.union([.leftMouseDragged, .rightMouseDragged,
            .leftMouseUp, .rightMouseUp, .mouseMoved])) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window else { return false }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        let point = convertPoint(fromScreen: screenPoint)
        let button = buttons.first { $0.contains(point) }
        let overUni = (window === self || window === anchor?.window) &&
            hypot(screenPoint.x - bubble.midX, screenPoint.y - bubble.midY) <= bubble.width / 2
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            trackingPress = false
            let context = event.type == .rightMouseDown ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            if context && overUni { showMore(); return true }
            if window === self, event.type == .leftMouseDown, button != nil { return false }
            dismiss()
            return window === self || overUni
        case .rightMouseUp, .leftMouseUp:
            guard trackingPress else { return false }
            trackingPress = false
            if let button { choose(button) }
            else if didDrag { dismiss() }
            return true
        case .mouseMoved, .rightMouseDragged, .leftMouseDragged:
            if trackingPress, event.type != .mouseMoved, !overUni { didDrag = true }
            select(button)
            return trackingPress && event.type != .mouseMoved
        default: return false
        }
    }

    private func select(_ button: ActionButton?, keyboard: Bool = false) {
        guard selected !== button || keyboard != keyboardFocus else { return }
        selected?.emphasize(false)
        selected = button
        keyboardFocus = keyboard
        button?.emphasize(true, keyboard: keyboard)
    }

    fileprivate func pointerLeft(_ button: ActionButton) {
        if !keyboardFocus && selected === button { select(nil) }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: dismiss()
        case 36, 76, 49: if let selected { choose(selected) }
        case 123...126, 48:
            let back = [123, 126].contains(event.keyCode) || event.modifierFlags.contains(.shift)
            let current = selected.flatMap { buttons.firstIndex(of: $0) } ?? (back ? 0 : -1)
            select(buttons[(current + (back ? -1 : 1) + buttons.count) % buttons.count], keyboard: true)
        default: super.keyDown(with: event)
        }
    }

    @objc private func choose(_ sender: ActionButton) {
        guard let index = commands.items.firstIndex(where: { $0.identifier == sender.choice.identifier }) else { return }
        dismiss()
        commands.performActionForItem(at: index)
    }

    private func showMore() {
        dismiss()
        guard let anchor else { return }
        commands.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY), in: anchor)
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    func dismiss() {
        guard let onDismiss else { return }
        self.onDismiss = nil
        if let local { NSEvent.removeMonitor(local) }
        if let outside { NSEvent.removeMonitor(outside) }
        orderOut(nil)
        onDismiss()
    }
}

private final class ActionButton: NSButton {
    let choice: UniWheel.Choice
    private let glyph = NSImageView()

    /// Use the same popover material as Uni. Keep a minimum backing under the
    /// symbol even when a bright document sits behind a dark CCS window.
    private final class Face: NSView {
        var keyboard = false
        var strength: CGFloat = 0

        override func draw(_ dirtyRect: NSRect) {
            let workspace = NSWorkspace.shared
            let contrast = workspace.accessibilityDisplayShouldIncreaseContrast
            let solid = contrast || workspace.accessibilityDisplayShouldReduceTransparency
            let disc = NSBezierPath(ovalIn: bounds)
            NSColor.windowBackgroundColor.withAlphaComponent(solid ? 1 : 0.60).setFill()
            disc.fill()
            NSColor.labelColor.withAlphaComponent(strength).setFill()
            disc.fill()

            let width: CGFloat = keyboard ? 2.5 : (contrast ? 1.5 : 0.75)
            let rim = NSBezierPath(ovalIn: bounds.insetBy(dx: width / 2, dy: width / 2))
            let edge = NSColor.labelColor.withAlphaComponent(contrast ? 0.65 : 0.18)
            (keyboard ? NSColor.keyboardFocusIndicatorColor : edge).setStroke()
            rim.lineWidth = width
            rim.stroke()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
    }

    private let face = Face()
    private var hovered = false

    init(_ choice: UniWheel.Choice) {
        self.choice = choice
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        title = ""
        isBordered = false
        wantsLayer = true
        focusRingType = .none
        switch choice {
        case .ask: toolTip = "Ask Uni a question"
        case .search: toolTip = "Search chats, topics and files"
        case .look: toolTip = "Select a screen area to ask about"
        }
        setAccessibilityLabel(choice.rawValue)
        setAccessibilityHelp(toolTip)
        glyph.frame = bounds
        glyph.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        glyph.contentTintColor = .labelColor
        glyph.setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        let frost = NSVisualEffectView(frame: bounds)
        frost.material = .popover
        frost.blendingMode = .behindWindow
        frost.state = .active
        frost.wantsLayer = true
        frost.layer?.cornerRadius = bounds.midX
        frost.layer?.masksToBounds = true
        frost.setAccessibilityElement(false)
        addSubview(frost)
        face.frame = bounds
        face.setAccessibilityElement(false)
        addSubview(face)
        // Keep the glyph outside the material's vibrancy and pressed tint.
        addSubview(glyph)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        layer?.shadowPath = CGPath(ellipseIn: bounds, transform: nil)
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func displayOptionsChanged(_ notification: Notification) { face.needsDisplay = true }

    func contains(_ point: NSPoint) -> Bool {
        hypot(point.x - frame.midX, point.y - frame.midY) <= bounds.midX
    }

    override func hitTest(_ point: NSPoint) -> NSView? { contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func reveal(from point: NSPoint) {
        guard let layer else { return }
        let start = CGPoint(x: point.x - frame.midX, y: point.y - frame.midY)
        let animation = CABasicAnimation(keyPath: "transform")
        let anchor = layer.anchorPoint
        let dx = bounds.midX - bounds.width * anchor.x, dy = bounds.midY - bounds.height * anchor.y
        let scale: CGFloat = 0.12
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                         tx: start.x + dx * (1 - scale), ty: start.y + dy * (1 - scale))
        animation.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
        animation.duration = 0.18
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.25, 1)
        layer.add(animation, forKey: "reveal")
    }

    override func mouseExited(with event: NSEvent) {
        if let panel = window as? UniWheel { panel.pointerLeft(self) }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        updateFeedback(pressed: flag)
    }

    func emphasize(_ value: Bool, keyboard: Bool = false) {
        hovered = value
        face.keyboard = value && keyboard
        updateFeedback(pressed: isHighlighted)
    }

    private func updateFeedback(pressed: Bool) {
        face.strength = pressed ? 0.20 : (hovered ? 0.10 : 0)
        face.needsDisplay = true
    }
}
