import AppKit
import Carbon
import CCSCore

/// A transient companion to one native tab. Terminal retains its original frame and first responder.
final class TerminalPeek {
    private struct Request {
        let tty: String
        let window: Int32?
        let pid: pid_t
        let files: [SessionArtifact]
        let index: Int
    }
    var onDismiss: (() -> Void)?
    private var request: Request?
    private var panel: NSPanel?
    private let escape = HotKey(id: 4)
    private var expiry: DispatchWorkItem?

    func request(file: SessionArtifact, files: [SessionArtifact], tty: String, window: Int32?) -> Bool {
        guard let index = files.firstIndex(of: file),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first?.processIdentifier,
              let values = try? file.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        dismiss()
        request = Request(tty: tty, window: window, pid: pid, files: files, index: index)
        let expiry = DispatchWorkItem { [weak self] in self?.dismiss() }
        self.expiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: expiry)
        return true
    }

    func observe(_ tab: TerminalTabSnapshot?) {
        guard let request else { return }
        guard let tab, tab.tty == request.tty, let id = tab.windowID, request.window == nil || request.window == id,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == request.pid,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], .zero) as? [[String: Any]],
              windows.contains(where: { $0[kCGWindowNumber as String] as? Int32 == id && $0[kCGWindowOwnerPID as String] as? pid_t == request.pid }),
              let primary = NSScreen.screens.first else { dismiss(); return }
        let terminal = NSRect(x: tab.bounds.minX, y: primary.frame.maxY - tab.bounds.maxY, width: tab.bounds.width, height: tab.bounds.height)
        let area: (NSScreen) -> CGFloat = { screen in
            let rect = terminal.intersection(screen.frame)
            return rect.isNull ? 0 : rect.width * rect.height
        }
        guard let screen = NSScreen.screens.max(by: { area($0) < area($1) }), area(screen) > 0 else { dismiss(); return }
        let frame = Self.frame(terminal: terminal, visible: screen.visibleFrame)
        if let panel {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            (panel.contentView as? FilePreview)?.refresh()
            return
        }
        expiry?.cancel(); expiry = nil
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "CCS Peek"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        panel.isMovable = false; panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating; panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
        let preview = FilePreview(files: request.files, index: request.index, interactive: true)
        preview.onClose = { [weak self] in self?.dismiss() }
        preview.onOpen = { file in _ = ArtifactService.shared.open(file) }
        panel.contentView = preview
        panel.setFrame(frame, display: false)
        self.panel = panel
        panel.orderFrontRegardless()
        escape.onPress = { [weak self] in self?.dismiss() }
        try? escape.register(code: UInt32(kVK_Escape), modifiers: 0)
    }

    static func frame(terminal: CGRect, visible: CGRect) -> CGRect {
        let usable = visible.insetBy(dx: 6, dy: 6)
        let preferred = min(540, max(360, usable.width * 0.4))
        let room = usable.maxX - terminal.maxX - 6
        let beside = room >= 340
        let width = min(usable.width, beside ? min(preferred, room) : preferred)
        let height = min(usable.height, max(260, terminal.height))
        let x = beside ? terminal.maxX + 6 : terminal.maxX - width - 6
        return CGRect(x: max(usable.minX, min(x, usable.maxX - width)),
                      y: max(usable.minY, min(terminal.maxY - height, usable.maxY - height)),
                      width: width, height: height).integral
    }

    func dismiss() {
        let wasRequested = request != nil
        expiry?.cancel(); expiry = nil; request = nil
        escape.unregister(); panel?.orderOut(nil); panel = nil
        if wasRequested { onDismiss?() }
    }
}

#if DEBUG
/// Opens an isolated preview without acquiring CCS's shortcuts or starting provider sessions.
final class TerminalPeekDemo {
    private let peek = TerminalPeek()
    private var monitor: TerminalSessionMonitor?

    func open(_ url: URL, tty: String, window: Int32) {
        NSApp.setActivationPolicy(.accessory)
        let terminal = "com.apple.Terminal"
        monitor = TerminalSessionMonitor(frontmost: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == terminal },
            readTab: { completion in
                DispatchQueue.global(qos: .userInitiated).async {
                    let tab = TerminalTabSnapshot.read()
                    DispatchQueue.main.async { completion(tab) }
                }
            }, loadSession: { _, done in done(nil) }, show: { _, _ in }, hide: { [weak self] reason in
                if reason != .tabChanged { self?.peek.dismiss() }
            })
        monitor?.onObservedTab = { [weak self] in self?.peek.observe($0) }
        monitor?.configure(enabled: true)
        peek.onDismiss = { NSApp.terminate(nil) }
        ArtifactService.shared.load(folder: url.deletingLastPathComponent().path) { [weak self] snapshot in
            guard let self, let file = snapshot.files.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }),
                  self.peek.request(file: file, files: snapshot.files, tty: tty, window: window) else { NSApp.terminate(nil); return }
        }
    }
}
#endif
