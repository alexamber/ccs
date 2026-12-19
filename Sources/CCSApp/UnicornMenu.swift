import AppKit

/// The floating launcher expands into the card. Toolbar and menu-bar anchors
/// present the same content in a native popover.
final class UnicornMenu: NSObject, NSPopoverDelegate {
    final class Card: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.withAlphaComponent(1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        }
    }
    // Only the header makes room for the unicorn in an expanded card.
    static let headerIconSize: CGFloat = 24
    static let headerClearance = headerIconSize + 12

    private let fallback = NSPopover()
    private weak var host: TerminalSessionPopup?
    var onClose: (() -> Void)?
    var contentViewController: NSViewController?
    var contentSize: NSSize = .zero {
        didSet {
            guard oldValue != contentSize else { return }
            if let host { host.resizeMenu(self) }
            else if fallback.isShown { fallback.contentSize = contentSize }
        }
    }
    var isShown: Bool { host != nil || fallback.isShown }

    override init() {
        super.init()
        fallback.behavior = .transient; fallback.animates = false; fallback.delegate = self
    }

    func showFromUnicorn(_ anchor: NSView) {
        if let launcher = anchor.window?.delegate as? TerminalSessionPopup, contentViewController != nil {
            host = launcher
            launcher.presentMenu(self)
        } else {
            // A Space change can interrupt the floating card's fade-in.
            contentViewController?.view.alphaValue = 1
            fallback.contentViewController = contentViewController
            fallback.contentSize = contentSize
            NSApp.activate(ignoringOtherApps: true)
            fallback.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    func close() {
        if let host {
            self.host = nil
            host.dismissMenu(self)
            onClose?()
        } else if fallback.isShown { fallback.performClose(nil) }
    }
    func popoverDidClose(_ notification: Notification) { fallback.contentViewController = nil; onClose?() }
}
