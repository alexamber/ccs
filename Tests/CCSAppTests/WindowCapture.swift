import AppKit
import ScreenCaptureKit
import XCTest

extension XCTestCase {
    /// Opt-in visual check. Capture only the test process's own window.
    func captureWindow(_ window: NSWindow, to path: String) {
        guard #available(macOS 14.4, *) else { return }
        if !window.styleMask.contains(.fullScreen) { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        let done = expectation(description: "Capture isolated workspace")
        Task { @MainActor in
            defer { done.fulfill() }
            do {
                let content = try await SCShareableContent.currentProcess
                let target = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let config = SCStreamConfiguration()
                config.showsCursor = false; config.ignoreShadowsSingleWindow = true
                config.width = Int(target.frame.width); config.height = Int(target.frame.height)
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path))
            } catch { XCTFail("Visual capture failed: \(error)") }
        }
        wait(for: [done], timeout: 8)
    }
}
