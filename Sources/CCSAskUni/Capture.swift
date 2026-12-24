import AppKit
import ApplicationServices
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

@MainActor
enum Capture {
    static var hasAccess: Bool { AXIsProcessTrusted() }
    static var hasScreenAccess: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccess() {
        guard !hasAccess else { return }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    static func requestScreenAccess() {
        if !hasScreenAccess { _ = CGRequestScreenCaptureAccess() }
    }

    /// Ask just the frontmost app's focused control, before presenting Uni.
    /// This step is read-only, even for an editor that handles Copy itself.
    static func selection(menuSource: NSRunningApplication? = nil) async -> SelectionResult {
        guard hasAccess, let front = NSWorkspace.shared.frontmostApplication else { return SelectionResult() }
        // Tracking the status menu activates CCS. Only use the pre-menu app
        // for the explicit Ask action and only while CCS still owns focus.
        let source = menuSource ?? front
        guard !source.isTerminated,
              source == front || front.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return SelectionResult() }
        let pid = source.processIdentifier
        let chrome = source.bundleIdentifier == "com.google.Chrome"
        let selection = await Task.detached(priority: .userInitiated) {
            AccessibilitySelection.read(pid: pid, chrome: chrome)
        }.value
        guard !Task.isCancelled, !source.isTerminated, NSWorkspace.shared.frontmostApplication == front else { return SelectionResult() }
        let docs = selection.googleDocument.map { GoogleDocsTarget(pid: pid, document: $0) }
        return SelectionResult(text: selection.text, docs: docs)
    }

    enum Failure: LocalizedError {
        case access, unavailable, encoding

        var errorDescription: String? {
            switch self {
            case .access:
                return "Allow CCS in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen CCS."
            case .unavailable:
                return "The selected screen is no longer available. Try selecting the area again."
            case .encoding:
                return "Couldn’t prepare this crop. Try selecting a smaller area."
            }
        }
    }

    /// Capture one display region in memory only, after the drag completes.
    static func region() async throws -> (text: String, image: Data)? {
        // The overlay only tracks a drag. Wait for a selection before asking
        // macOS about access or enumerating screen content.
        guard let (screen, rect) = await RegionPicker().pick() else { return nil }
        try Task.checkCancellation()
        guard hasScreenAccess else { throw Failure.access }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == id }),
              display.width == Int(screen.frame.width), display.height == Int(screen.frame.height)
        else { throw Failure.unavailable }

        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int(rect.width * screen.backingScaleFactor)
        config.height = Int(rect.height * screen.backingScaleFactor)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config
        )
        try Task.checkCancellation()
        let result = try await process(image, scale: screen.backingScaleFactor)
        try Task.checkCancellation()
        return result
    }

    /// Use the same shape for the drag overlay and the pixels passed to OCR and Codex.
    nonisolated static func outline(_ rect: CGRect, scale: CGFloat = 1, outset: CGFloat = 0) -> CGPath {
        let radius = min(20 * scale, rect.width / 2, rect.height / 2) + outset
        return CGPath(roundedRect: rect.insetBy(dx: -outset, dy: -outset),
                      cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    nonisolated static func roundedCrop(_ source: CGImage, scale: CGFloat) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        guard let bitmap = CGContext(data: nil, width: source.width, height: source.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.encoding }
        bitmap.clear(bounds)
        bitmap.addPath(outline(bounds, scale: scale))
        bitmap.clip()
        bitmap.draw(source, in: bounds)
        guard let image = bitmap.makeImage() else { throw Failure.encoding }
        return image
    }

    nonisolated static func process(_ source: CGImage, scale: CGFloat = 1) async throws -> (text: String, image: Data) {
        let image = try roundedCrop(source, scale: scale)
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.encoding
        }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw Failure.encoding }

        // Vision can take seconds to initialize. Let the user inspect the crop
        // without waiting for OCR if the recognizer hasn't warmed up yet.
        let (lines, result) = AsyncStream<String>.makeStream()
        let recognition = Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let text = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            result.yield(text.joined(separator: "\n"))
            result.finish()
        }
        let timeout = Task {
            try await Task.sleep(for: .milliseconds(1200))
            result.finish()
        }
        defer { recognition.cancel(); timeout.cancel() }
        var iterator = lines.makeAsyncIterator()
        return (await iterator.next() ?? "", data as Data)
    }

    /// Flipped overlay view coordinates are already display-local, top-left first.
    nonisolated static func area(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect? {
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
            .standardized.intersection(bounds)
        guard !rect.isNull else { return nil }
        // Round inward so adjacent pixels never enter the request.
        let inside = CGRect(x: ceil(rect.minX), y: ceil(rect.minY),
                            width: floor(rect.maxX) - ceil(rect.minX),
                            height: floor(rect.maxY) - ceil(rect.minY))
        return inside.width >= 2 && inside.height >= 2 ? inside : nil
    }
}

@MainActor
private final class RegionPicker: NSObject {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private final class Canvas: NSView {
        weak var owner: RegionPicker?
        var start: CGPoint?
        var box: CGRect? { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func cancelOperation(_ sender: Any?) { owner?.finish(nil) }
        override func rightMouseDown(with event: NSEvent) { owner?.finish(nil) }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { owner?.finish(nil) }
            else { super.keyDown(with: event) }
        }

        override func mouseDown(with event: NSEvent) {
            start = convert(event.locationInWindow, from: nil)
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            box = Capture.area(from: start, to: convert(event.locationInWindow, from: nil), in: bounds)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            if let screen = window?.screen, let box { owner?.finish((screen, box)) }
            else { owner?.finish(nil) }
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.23).setFill()
            bounds.fill(using: .copy)
            if start == nil {
                let hint = NSAttributedString(string: "Drag to select an area    ·    Esc to cancel", attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
                ])
                let size = hint.size()
                let origin = NSPoint(x: (bounds.width - size.width) / 2, y: 58)
                let pill = NSRect(origin: origin, size: size).insetBy(dx: -16, dy: -9)
                NSColor.black.withAlphaComponent(0.74).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 18, yRadius: 18).fill()
                hint.draw(at: origin)
            }
            guard let box, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.setBlendMode(.clear)
            context.addPath(Capture.outline(box))
            context.fillPath()
            context.setBlendMode(.normal)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1.5)
            context.addPath(Capture.outline(box, outset: 0.75))
            context.strokePath()
            context.restoreGState()
        }
    }

    private var panels = [Panel]()
    private var continuation: CheckedContinuation<(NSScreen, CGRect)?, Never>?

    func pick() async -> (NSScreen, CGRect)? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { pending in
                continuation = pending
                let screens = NSScreen.screens
                guard !Task.isCancelled, !screens.isEmpty else { finish(nil); return }
                NotificationCenter.default.addObserver(self, selector: #selector(cancel),
                    name: NSApplication.didChangeScreenParametersNotification, object: nil)
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancel),
                    name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedApp(_:)),
                    name: NSWorkspace.didActivateApplicationNotification, object: nil)
                for screen in screens {
                    let panel = Panel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
                    let canvas = Canvas(frame: NSRect(origin: .zero, size: screen.frame.size))
                    canvas.owner = self
                    panel.contentView = canvas
                    panel.level = .screenSaver
                    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
                    panel.isOpaque = false
                    panel.backgroundColor = .clear
                    panel.hasShadow = false
                    panel.hidesOnDeactivate = false
                    panel.makeFirstResponder(canvas)
                    panels.append(panel)
                    panel.orderFrontRegardless()
                }
                (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first)?.makeKey()
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
    }

    @objc private func cancel() { finish(nil) }

    @objc private func changedApp(_ notice: Notification) {
        guard let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        finish(nil)
    }

    private func finish(_ selection: (NSScreen, CGRect)?) {
        guard let pending = continuation else { return }
        continuation = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        pending.resume(returning: selection)
    }
}
