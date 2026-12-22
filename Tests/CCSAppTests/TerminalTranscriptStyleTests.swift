import AppKit
import CCSCore
import XCTest
import SwiftTerm
@testable import CCSApp

final class TerminalTranscriptStyleTests: XCTestCase {
    func testPromptFollowsPositionedLinesAndOnlyYieldsToSelectionOverTheArrow() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 610, height: 245))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        defer { pane.stop(); window.close() }
        try pane.start(command: "exec /bin/cat", directory: "/tmp", environment: [:])
        pane.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(pane.terminal)
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        let marker = overlay.prompt
        view.feed(text: "\u{1b}[?1049h\u{1b}[?2004hOutput\u{1b}[4;1H────────────\u{1b}[5;1H❯ draft\u{1b}[6;1H  next\u{1b}[7;1H────────────\u{1b}[6;7H")
        for style in [TerminalPromptStyle.colors, .uni] {
            pane.promptStyle = style
            XCTAssertFalse(marker.isHidden)
            let position = marker.frame
            view.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
            overlay.refresh()
            XCTAssertEqual(view.getSelection(), "Output")
            XCTAssertFalse(marker.isHidden)
            XCTAssertEqual(marker.frame, position)
            view.setSelectionRange(start: Position(col: 1, row: 4), end: Position(col: 3, row: 4))
            overlay.refresh()
            XCTAssertFalse(marker.isHidden)
            XCTAssertLessThan(marker.frame.maxX, position.maxX)
            view.setSelectionRange(start: Position(col: 0, row: 4), end: Position(col: 1, row: 4))
            overlay.refresh()
            XCTAssertTrue(marker.isHidden)
            view.selectNone()
            overlay.refresh()
            XCTAssertFalse(marker.isHidden)
        }
        let header = marker.frame
        view.feed(text: "\u{1b}[?2004l\u{1b}[6;3H› quoted text")
        overlay.refresh()
        XCTAssertFalse(marker.isHidden)
        XCTAssertEqual(marker.frame, header)
        pane.isHidden = true
        pane.promptStyle = .plain
        pane.promptStyle = .colors
        pane.isHidden = false
        let end = Date().addingTimeInterval(1)
        while marker.isHidden && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertFalse(marker.isHidden)
        view.feed(text: "\u{1b}[2J\u{1b}[H› Previous input\u{1b}[2;1H  ordinary output")
        overlay.refresh()
        XCTAssertTrue(marker.isHidden)
        // A prompt preceded by whitespace does not belong to the blank row above.
        view.feed(text: "\u{1b}[6;1H ❯ typing")
        overlay.refresh()
        XCTAssertFalse(marker.isHidden)

        // Codex can repaint an old soft wrap as the start of the composer.
        // Its absolute cursor moves and erase-line commands do not unwrap it.
        let fullLine = String(repeating: "x", count: Int(view.getWindowSize().ws_col))
        view.feed(text: "\u{1b}[H\(fullLine)› quoted text")
        overlay.refresh()
        XCTAssertTrue(marker.isHidden, "A genuine continuation is still output")
        view.feed(text: "\u{1b}[H\u{1b}[2K\u{1b}[2;1H\u{1b}[2K› draft")
        pane.promptStyle = .uni
        XCTAssertFalse(marker.isHidden, "A repainted composer still owns its arrow")
    }

    @MainActor func testUniMovesWithGrowingAndShrinkingDraftBeforeTypingDelay() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 610, height: 245))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFront(nil)
        defer { pane.stop(); window.close() }
        try pane.start(command: "exec /bin/cat", directory: "/tmp", environment: [:])
        pane.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(pane.terminal)
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        let marker = overlay.prompt
        // Explicit cursor positioning keeps the caret on row 6 across each
        // newline. The header moves up, so a cursor-only check would miss it.
        let top = "\u{1b}[?1049h\u{1b}[?2004h\u{1b}[48;5;238m"
        let one = "\u{1b}[2J\u{1b}[6;1H» hello"
        let two = "\u{1b}[2J\u{1b}[5;1H» hello\u{1b}[6;1H  world"
        view.feed(text: top + one)
        overlay.refresh()
        XCTAssertFalse(marker.isHidden)
        let original = marker.frame
        let size = view.getWindowSize()
        let rowHeight = CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / window.backingScaleFactor
        for _ in 0..<3 {
            overlay.noteInput()
            view.feed(text: two)
            pane.rangeChanged(source: view, startY: 4, endY: 5)
            XCTAssertFalse(marker.isHidden)
            XCTAssertEqual(marker.frame.midY, original.midY + rowHeight, accuracy: 0.6)
            overlay.noteInput()
            view.feed(text: "\u{1b}[2J")
            overlay.outputChanged()
            XCTAssertTrue(marker.isHidden)
            view.feed(text: one)
            overlay.outputChanged()
            XCTAssertFalse(marker.isHidden)
            XCTAssertEqual(marker.frame, original)
        }
    }

    func testCodexDoubleChevronShowsUniWithoutReplacingTerminalText() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 610, height: 245))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFront(nil)
        defer { pane.stop(); window.close() }
        try pane.start(command: "exec /bin/cat", directory: "/tmp", environment: [:])
        pane.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(pane.terminal)
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        let marker = overlay.prompt
        // A shaded Codex input with a purple double chevron and the caret before the placeholder.
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1002h\u{1b}[?2004h\u{1b}[3;1H\u{1b}[48;5;238m\u{1b}[38;5;141m» \u{1b}[2mAsk Codex to do anything\u{1b}[0m\u{1b}[3;3H")
        overlay.refresh()
        XCTAssertEqual(pane.promptStyle, .uni)
        XCTAssertFalse(marker.isHidden)
        XCTAssertGreaterThan(marker.frame.width, 0)
        let size = view.getWindowSize()
        let width = CGFloat(size.ws_xpixel) / CGFloat(size.ws_col) / window.backingScaleFactor
        XCTAssertLessThanOrEqual(marker.frame.maxX, view.frame.minX + 2 * width)
        XCTAssertFalse(pane.hasDraft)
        XCTAssertEqual(view.terminalContentSnapshot(region: .viewport)?.cursorColumn, 2)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_CHEVRON_CAPTURE"] {
            view.requestRedraw()
            if view.isUsingMetalRenderer { view.drawMetalFrameNow() }
            captureWindow(window, to: path)
        }

        view.setSelectionRange(start: Position(col: 0, row: 2), end: Position(col: 11, row: 2))
        overlay.refresh()
        XCTAssertTrue(marker.isHidden)
        XCTAssertEqual(view.getSelection(), "» Ask Codex")
        view.selectNone()
        pane.promptStyle = .plain
        XCTAssertTrue(marker.isHidden)
        pane.promptStyle = .uni
        XCTAssertFalse(marker.isHidden)
        view.feed(text: "\u{1b}[3;3H\u{1b}[Khello")
        overlay.refresh()
        XCTAssertFalse(marker.isHidden)
        XCTAssertTrue(pane.hasDraft)
        view.feed(text: "\u{1b}[4;1Hordinary output")
        overlay.refresh()
        XCTAssertTrue(marker.isHidden)
    }

    func testUniFillsTheLineWithoutStretchingAtDifferentBackingScales() throws {
        _ = NSApplication.shared
        for (width, scale) in [(16, 1), (16, 2), (17, 2), (20, 2)] {
            let marker = TerminalPromptMarker(frame: NSRect(x: 0, y: 0, width: width, height: 17))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                pixelsHigh: 17 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let previous = NSGraphicsContext.current
            defer { NSGraphicsContext.current = previous }
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.cgContext.clear(marker.bounds)
            marker.draw(marker.bounds)
            var ink = NSRect.null
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 {
                    ink = ink.union(NSRect(x: x, y: y, width: 1, height: 1))
                }
            }
            XCTAssertGreaterThan(ink.height, CGFloat(bitmap.pixelsHigh) * 0.85)
            // Check the drawn rectangle before antialiasing. On a 1× screen
            // the 40% alpha threshold can round the two axes differently.
            XCTAssertEqual(marker.iconBounds.width / marker.iconBounds.height, 0.701, accuracy: 0.001)
            XCTAssertEqual(ink.width, marker.iconBounds.width * CGFloat(scale), accuracy: 1)
            XCTAssertEqual(ink.midX, CGFloat(bitmap.pixelsWide) / 2, accuracy: 1)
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
        XCTAssertEqual(view.frame, pane.terminalArea)
        XCTAssertEqual(view.frame.maxX, pane.bounds.maxX)
        XCTAssertEqual(view.frame.minX, 8)
        XCTAssertEqual(marker.frame.minX, view.frame.minX)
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
        let icon = marker.iconBounds.size
        for (text, cells) in [("❯\u{1b}[44m \u{1b}[0m", 2), ("❯", 1), ("❯x", 1), (" ❯x", 2)] {
            view.feed(text: "\u{1b}[H\u{1b}[2K" + text)
            overlay.refresh()
            XCTAssertFalse(marker.isHidden)
            XCTAssertGreaterThanOrEqual(marker.frame.minX, 0)
            XCTAssertEqual(marker.frame.maxX, view.frame.minX + CGFloat(cells) * column, accuracy: 0.1)
            XCTAssertEqual(marker.iconBounds.size, icon)
            XCTAssertEqual(marker.iconBounds.height, marker.frame.height)
            XCTAssertLessThan(marker.iconBounds.maxX, marker.bounds.maxX - 1)
        }
        view.feed(text: "\u{1b}[2J\u{1b}[H──────────────\r\n❯yes, do it\r\n──────────────\u{1b}[2;12H")
        overlay.refresh()
        XCTAssertGreaterThan(marker.iconBounds.height, icon.height)
        XCTAssertLessThan(marker.frame.minX + marker.iconBounds.maxX, view.frame.minX + column - 0.5)
        XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("❯yes, do it"))
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_UNI_CAPTURE"] {
            view.requestRedraw()
            if view.isUsingMetalRenderer { view.drawMetalFrameNow() }
            captureWindow(window, to: path)
        }
    }
}
