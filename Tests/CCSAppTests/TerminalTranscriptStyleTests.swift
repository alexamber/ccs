import AppKit
import XCTest
import SwiftTerm
@testable import CCSApp

final class TerminalTranscriptStyleTests: XCTestCase {
    func testUniFillsTheLineEvenWithOnlyOneColumn() throws {
        _ = NSApplication.shared
        for width in [8, 17] {
            let marker = TerminalPromptMarker(frame: NSRect(x: 0, y: 0, width: width, height: 17))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2,
                pixelsHigh: 34, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let previous = NSGraphicsContext.current
            defer { NSGraphicsContext.current = previous }
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: 2, y: 2)
            context.cgContext.clear(marker.bounds)
            marker.draw(marker.bounds)
            var ink = NSRect.null
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 {
                    ink = ink.union(NSRect(x: x, y: y, width: 1, height: 1))
                }
            }
            XCTAssertGreaterThan(ink.height, CGFloat(bitmap.pixelsHigh) * 0.85)
            XCTAssertGreaterThan(ink.width, CGFloat(bitmap.pixelsWide) * 0.82)
        }
    }

    func testRolesAndOrdinaryOutput() {
        for (text, role) in [(" › review this report", TerminalTranscriptRole.prompt),
                             ("• I’ll check it.", .assistant), ("▸ Read notes.md", .tool),
                             ("✔ You approved the command", .approval), ("• Completed in 2s", .completed),
                             ("• Used computer · 2 actions", .tool), ("• Using computer · 1 action", .tool),
                             ("• Updating integration checks (9m 06s • esc to interrupt)", .tool),
                             ("• Worked for 1m 44s", .completed),
                             ("• Interacted with terminal", .tool)] {
            XCTAssertEqual(TerminalTranscriptRole.classify(text), role)
        }
        XCTAssertNil(TerminalTranscriptRole.classify("Embedded › in ordinary output"))
    }

    func testNeutralTranscriptUsesVisualAccentsWithoutChangingPTYContent() throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 245))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Conversation"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false; window.contentView = pane; window.orderFrontRegardless()
        defer { pane.stop(); window.close() }
        try pane.start(command: """
            print -r -- '› Review the session switcher'
            print -r -- '• I’ll check the current implementation.'
            print -r -- '▸ Read workspace notes'
            print -r -- '✔ You approved the command'
            print -r -- '• Interacted with terminal'
            print -r -- '• Completed in 2 seconds'
            printf '▸ Original ANSI: \\033[31mred stays red\\033[0m\n'
            printf '\\033[2m▸ Dim tool result from this session\\033[0m\n'
            print -rn -- '› This prompt is longer than one terminal row, and its continuation should keep the same color while wrapping.'
            exec /bin/cat
            """, directory: "/tmp", environment: [:])
        let view = try XCTUnwrap(pane.terminal)
        let deadline = Date().addingTimeInterval(4)
        while !view.visibleRowsText(0..<9).contains(where: { $0.contains("red stays red") }), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let rows = try XCTUnwrap(view.terminalContentSnapshot(region: .viewport)).rows
        XCTAssertEqual(rows[1].text, "• I’ll check the current implementation.")
        XCTAssertTrue(TerminalTranscriptRole.accepts(rows[1].cells[0].attribute))
        let red = try XCTUnwrap(rows[6].cells.last(where: { $0.text == "d" }))
        XCTAssertFalse(TerminalTranscriptRole.accepts(red.attribute))
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        XCTAssertNil(overlay.layer?.compositingFilter)
        XCTAssertFalse(pane.layer?.sublayers?.contains { !($0.backgroundFilters ?? []).isEmpty } ?? false)
        XCTAssertNil(overlay.hitTest(NSPoint(x: 10, y: 10)))
        let marker = overlay.prompt
        while (marker.isHidden || marker.frame.isEmpty), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        XCTAssertFalse(marker.isHidden)
        XCTAssertGreaterThan(marker.frame.height, 0)
        XCTAssertEqual(view.frame, pane.bounds)
        XCTAssertEqual(marker.frame.minX, 0)
        XCTAssertEqual(marker.paper.terminalHex, view.nativeBackgroundColor.terminalHex)
        XCTAssertEqual(marker.frame.width, 2 * CGFloat(view.getWindowSize().ws_xpixel) / CGFloat(view.getWindowSize().ws_col) / window.backingScaleFactor, accuracy: 0.1)
        XCTAssertEqual(marker.frame.maxY, overlay.frame.maxY - 8 * marker.frame.height, accuracy: 1)
        XCTAssertNil(marker.hitTest(.zero))
        XCTAssertTrue(rows[8].text.hasPrefix("› This prompt"))
        XCTAssertTrue(rows[9].isWrapped)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TRANSCRIPT_CAPTURE"] {
            window.makeKeyAndOrderFront(nil)
            let until = Date().addingTimeInterval(0.35)
            while Date() < until {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.005), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                NSApp.updateWindows()
            }
            captureWindow(window, to: path)
            window.appearance = NSAppearance(named: .aqua)
            let light = URL(fileURLWithPath: path).deletingPathExtension().path + "-light.png"
            captureWindow(window, to: light)
            // XCTest can initially capture a non-activating window before the
            // application has a display-link tick. Capture the return to dark too.
            window.appearance = NSAppearance(named: .darkAqua)
            captureWindow(window, to: URL(fileURLWithPath: path).deletingPathExtension().path + "-dark.png")
        }
        pane.focus()
        XCTAssertTrue(window.firstResponder === view)
        let column = marker.frame.width / 2
        for (text, cells) in [("❯\u{1b}[44m \u{1b}[0m", 2), ("❯", 1), ("❯x", 1), (" ❯x", 2)] {
            view.feed(text: "\u{1b}[H\u{1b}[2K" + text)
            overlay.refresh()
            XCTAssertFalse(marker.isHidden)
            XCTAssertEqual(marker.frame.minX, 0)
            XCTAssertEqual(marker.frame.maxX, CGFloat(cells) * column, accuracy: 0.1)
        }
    }
}
