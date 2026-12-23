import AppKit
import SwiftTerm
import XCTest
@testable import CCSApp

final class TimelineRowTests: XCTestCase {
    @MainActor func testOnlyUnwrappedMarkerRowsPreserveDisplayText() throws {
        _ = NSApplication.shared
        let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 580, height: 280))
        let size = try XCTUnwrap(terminal.terminalInputStateSnapshot()?.dimensions)
        terminal.feed(text: "  › Check 你好 e\u{301}\r\n\u{1b}[3C• Done 🌱\r\nbody • ignored\r\n"
                      + String(repeating: "x", count: size.cols) + "● wrapped\r\n❯ Claude")

        let rows = try XCTUnwrap(terminal.normalRowsText(0..<size.rows, startingWith: ["›", "❯", "•", "●"],
                                                         dimensions: size))
        XCTAssertEqual(rows.map { $0.absoluteRow }, [0, 1, 5])
        XCTAssertEqual(rows.map { $0.text }, ["  › Check 你好 e\u{301}", "   • Done 🌱", "❯ Claude"])
    }

    @MainActor func testClickBeforeIndexingFinishesAndReopenAfterOutputChanges() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 720, height: 380)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let source = LocalProcessTerminalView(frame: frame)
        let strip = TerminalTimeline(frame: .zero)
        root.addSubview(source)
        root.addSubview(strip)
        strip.place(in: root.bounds)
        strip.source = source
        source.feed(text: (1...40).map { "› Prompt \($0)\r\n• Reply \($0)\r\n" }.joined())
        let point = strip.convert(NSPoint(x: strip.bounds.maxX - 28, y: 48), to: nil)
        strip.pointerMoved(to: point)
        XCTAssertTrue(root.hitTest(root.convert(point, from: nil)) === strip)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { strip.mouseDown(with: click) }
            else { strip.mouseUp(with: click) }
        }
        strip.pointerMoved(to: .zero)
        XCTAssertTrue(waitForUI { source.visibleRowsText(0..<1).first?.contains("Prompt 1") == true })
        strip.pointerMoved(to: point)
        XCTAssertEqual(strip.preview, "Prompt 1", "An unchanged transcript is available immediately")
        strip.hide()
        source.feed(text: "› Last question\r\n• Last answer\r\n")
        // Re-enter before a renderer has had time to announce a redraw.
        strip.pointerMoved(to: point)
        XCTAssertNil(strip.preview, "Must never reuse marks from an earlier parser batch")
        XCTAssertTrue(waitForUI { strip.stops.dropLast().last?.text == "Last answer" })
        XCTAssertEqual(strip.stops.last?.turn, 41)
    }

    @MainActor func testClampsToRetainedRowsAndRejectsChangedGrid() throws {
        _ = NSApplication.shared
        let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 580, height: 280))
        terminal.changeScrollback(2)
        let size = try XCTUnwrap(terminal.terminalInputStateSnapshot()?.dimensions)
        terminal.feed(text: (0..<(size.rows + 8)).map { "● line \($0)" }.joined(separator: "\r\n"))
        let snapshot = try XCTUnwrap(terminal.terminalContentSnapshot(region: .all))
        let first = try XCTUnwrap(snapshot.rows.first)
        XCTAssertGreaterThan(first.absoluteRow, 0)
        let rows = try XCTUnwrap(terminal.normalRowsText(0..<(first.absoluteRow + 1), startingWith: ["●"],
                                                         dimensions: size))
        XCTAssertEqual(rows.map { $0.absoluteRow }, [first.absoluteRow])
        XCTAssertEqual(rows.map { $0.text }, [first.text])
        let stale = TerminalDimensions(cols: size.cols + 1, rows: size.rows)
        XCTAssertNil(terminal.normalRowsText(snapshot.capturedRange, startingWith: ["●"], dimensions: stale))
        terminal.feed(text: "\u{1b}[?1049h● alternate")
        XCTAssertNil(terminal.normalRowsText(snapshot.capturedRange, startingWith: ["●"], dimensions: size))
    }
}
