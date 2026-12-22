import AppKit

/// A status item can take focus before its mouse event reaches the app. In
/// that case AppKit has already closed Search when the button action arrives.
/// Only a dismissal *at this icon* can consume the pending press.
struct StatusItemClicks {
    enum Action: Equatable { case toggle, close(NSRunningApplication?), firstSession, menu }
    private var autoDismissed: (time: TimeInterval, source: NSRunningApplication?)?
    private var previous: (time: TimeInterval, point: NSPoint)?

    mutating func noteDismissal(at point: NSPoint, in frame: NSRect, time: TimeInterval,
                                source: NSRunningApplication? = nil) {
        autoDismissed = frame.contains(point) ? (time, source) : nil
    }
    mutating func press(at point: NSPoint, time: TimeInterval, context: Bool,
                        interval: TimeInterval = NSEvent.doubleClickInterval) -> Action {
        defer { autoDismissed = nil }
        if context { previous = nil; return .menu }
        if let first = previous, time >= first.time, time - first.time <= interval,
           hypot(point.x - first.point.x, point.y - first.point.y) <= 8 {
            previous = nil
            return .firstSession
        }
        previous = (time, point)
        if let hidden = autoDismissed, abs(time - hidden.time) <= interval { return .close(hidden.source) }
        return .toggle
    }
}

/// Owns dismissal for the picker and status menu without consuming outside clicks.
final class TransientUIDismissal {
    private weak var popup: Popup?
    private weak var menu: NSMenu?
    private var menuIsOpen = false
    private var dismissingPress = false
    private var dismissedSource: NSRunningApplication?
    private var globalMonitor: Any?, localMonitor: Any?, activationObserver: NSObjectProtocol?

    init(popup: Popup, menu: NSMenu) {
        self.popup = popup; self.menu = menu
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.beginPress(event)
            self?.dismiss()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self else { return event }
            self.beginPress(event)
            // AppKit's menu windows handle their own tracking and item selection.
            if let window = event.window, window.level < .popUpMenu {
                if self.menuIsOpen { self.menu?.cancelTracking() }
                if let popup = self.popup, !popup.owns(window) { popup.dismissFromOutside() }
            }
            return event
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.dismiss() }
        }
    }
    func clearLauncherPress() {
        dismissingPress = false
        dismissedSource = nil
    }
    // The dock button's action can arrive on mouse-up, after dismissal.
    private func beginPress(_ event: NSEvent) {
        clearLauncherPress()
        guard event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
              let popup, popup.isPresentingPalette else { return }
        if let window = event.window, popup.owns(window) { return }
        dismissingPress = true
        dismissedSource = popup.previousApplication
    }
    func consumeLauncherDismissal(restoreFocus: Bool = true) -> Bool {
        guard dismissingPress else { return false }
        dismissingPress = false
        defer { dismissedSource = nil }
        // Outside-click handling can hide the palette on mouse-down. Restore
        // focus only after mouse-up confirms that this was a launcher click.
        if popup?.isPresentingPalette == true { popup?.hide(restoreFocus: restoreFocus) }
        else if restoreFocus, NSApp.isActive, let dismissedSource, !dismissedSource.isTerminated {
            dismissedSource.activate(options: [])
        }
        return true
    }

    func menuWillOpen() { popup?.hide(restoreFocus: false); menuIsOpen = true }
    func menuDidClose() { menuIsOpen = false }
    private func dismiss() {
        if menuIsOpen { menu?.cancelTracking() }
        popup?.dismissFromOutside()
    }
    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }; activationObserver = nil
    }
}
