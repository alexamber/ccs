import AppKit

/// On some ProMotion displays a rate request alone leaves full-screen
/// presentation stalled. Keep a tiny, independent surface changing without
/// redrawing the terminal or waiting for the next key to wake the display.
final class FullScreenRefreshPanel: NSPanel {
    private let patch = CALayer()
    private let dim = CGColor(gray: 0, alpha: 1.0 / 255)
    private let faint = CGColor(gray: 0, alpha: 2.0 / 255)
    private var alternate = false
    private var link: CADisplayLink?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        let bounds = NSRect(x: 0, y: 0, width: 2, height: 2)
        super.init(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = true
        isExcludedFromWindowsMenu = true
        isRestorable = false
        setAccessibilityElement(false)
        let view = NSView(frame: bounds)
        view.setAccessibilityElement(false)
        patch.backgroundColor = dim
        view.layer = patch
        view.wantsLayer = true
        contentView = view
    }

    func start(on screen: NSScreen) {
        let origin = NSPoint(x: screen.frame.minX, y: screen.frame.minY)
        let rate = Float(min(120, screen.maximumFramesPerSecond))
        if link != nil, frame.origin == origin, link?.preferredFrameRateRange.preferred == rate, isVisible { return }
        link?.invalidate()
        setFrameOrigin(origin)
        orderFront(nil)
        let source = displayLink(target: self, selector: #selector(tick))
        source.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        source.add(to: .main, forMode: .common)
        link = source
    }

    func stop() {
        link?.invalidate()
        link = nil
        orderOut(nil)
    }

    @objc private func tick(_ sender: CADisplayLink) {
        alternate.toggle()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        patch.backgroundColor = alternate ? faint : dim
        CATransaction.commit()
    }
}
