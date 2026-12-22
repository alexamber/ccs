import AppKit
import CCSCore
import XCTest
@testable import SwiftTerm
@testable import CCSAskUni
@testable import CCSApp

final class TerminalSelectionTests: XCTestCase {
    // Capture what would reach the PTY, without starting a process.
    @MainActor private final class Reports: TerminalViewDelegate {
        private var bytes = [UInt8]()
        func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        func take() async -> String {
            // SwiftTerm dispatches terminal output onto the main queue.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            defer { bytes.removeAll() }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    @MainActor private func foldedTerminal() -> (NSWindow, ReportEmbeddedTerminal.SessionView, Reports) {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let terminal = ReportEmbeddedTerminal.SessionView(frame: frame)
        let reports = Reports()
        terminal.terminalDelegate = reports
        window.contentView = terminal
        window.makeKeyAndOrderFront(nil)
        terminal.layoutSubtreeIfNeeded()
        terminal.feed(text: "\u{1b}[?1049h\u{1b}[?1002h\u{1b}[?1006h\u{1b}[2;1Hleft deploy right")
        XCTAssertEqual(terminal.terminalInputStateSnapshot()?.isAlternateBuffer, true)
        XCTAssertEqual(terminal.terminalInputStateSnapshot()?.mouseMode, .buttonEventTracking)
        return (window, terminal, reports)
    }

    @MainActor private func mouse(_ view: TerminalView, _ type: NSEvent.EventType, _ col: CGFloat,
                                  flags: NSEvent.ModifierFlags = []) throws {
        let point = NSPoint(x: (col + 0.5) * view.cellDimension.width, y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: XCTFail("Unexpected pointer event")
        }
    }

    @MainActor func testFoldedDragSurvivesAskShortcut() async throws {
        let (window, terminal, reports) = foldedTerminal()
        defer { terminal.closeRenderer(); window.close() }
        try mouse(terminal, .leftMouseDown, 5)
        try mouse(terminal, .leftMouseDragged, 8)
        try mouse(terminal, .leftMouseDragged, 11)
        try mouse(terminal, .leftMouseUp, 11)
        let output = await reports.take()
        XCTAssertEqual(output, "")
        XCTAssertTrue(window.firstResponder === terminal)
        XCTAssertEqual(terminal.getSelection(), "deploy")

        // Carbon consumes Space itself. SwiftTerm still sees the modifiers.
        let modifiers: [(UInt16, NSEvent.ModifierFlags)] = [(58, .option), (56, [.option, .shift])]
        for (code, flags) in modifiers {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            terminal.flagsChanged(with: event)
        }
        let uni = UniController(archiveDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings())
        popup.install(uni, registerHotKey: false)
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.terminalWindow = { window }
        popup.invokeAsk(menuSource: NSRunningApplication.current)
        XCTAssertEqual(uni.model.draft.requestContext, "deploy")
        XCTAssertEqual(uni.model.draft.origin, "CCS Terminal")
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testSearchHandsTerminalSelectionToAskWithoutChangingTheClipboard() async throws {
        let (window, terminal, reports) = foldedTerminal()
        defer { terminal.closeRenderer(); window.close() }
        let uni = UniController(archiveDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings())
        popup.install(uni, registerHotKey: false)
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.terminalWindow = { window }
        try mouse(terminal, .leftMouseDown, 5)
        try mouse(terminal, .leftMouseDragged, 11)
        try mouse(terminal, .leftMouseUp, 11)
        let output = await reports.take()
        XCTAssertTrue(output.isEmpty)
        let board = NSPasteboard.general.changeCount
        popup.invokeShortcut(from: .current)
        XCTAssertFalse(popup.panel.contentView === uni.content)
        popup.updateQuery("Summarize")
        popup.invokeAsk()
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertEqual(uni.model.draft.requestContext, "deploy")
        XCTAssertEqual(uni.model.draft.origin, "CCS Terminal")
        XCTAssertEqual(uni.model.draft.question, "Summarize")
        XCTAssertEqual(NSPasteboard.general.changeCount, board)
        XCTAssertTrue(uni.model.jobs.isEmpty)
        popup.hide(restoreFocus: false)
        // The same terminal is still highlighted but the source is no longer CCS.
        popup.invokeShortcut(from: nil)
        popup.updateQuery("Separate question")
        popup.invokeAsk()
        XCTAssertEqual(uni.model.draft.requestContext, "")
        XCTAssertEqual(uni.model.draft.question, "Separate question")
    }

    @MainActor func testFoldedClickAndWheelReachTerminalAfterLocalDrag() async throws {
        let (window, terminal, reports) = foldedTerminal()
        defer { terminal.closeRenderer(); window.close() }
        try mouse(terminal, .leftMouseDown, 5)
        try mouse(terminal, .leftMouseUp, 11) // A fast drag can coalesce into the release.
        XCTAssertEqual(terminal.getSelection(), "deploy")
        XCTAssertTrue(terminal.allowMouseReporting)
        try mouse(terminal, .leftMouseDown, 5)
        try mouse(terminal, .leftMouseDragged, 5.05) // Sub-point mouse jitter is still a click.
        try mouse(terminal, .leftMouseUp, 5)
        let click = await reports.take()
        XCTAssertEqual(click, "\u{1b}[<0;6;2M\u{1b}[<0;6;2m")
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: window))
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        wheel.flags = []
        terminal.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        let scroll = await reports.take()
        XCTAssertTrue(scroll.hasPrefix("\u{1b}[<64;"))
    }

    @MainActor func testFoldedModifiedDragReachesTerminal() async throws {
        let (window, terminal, reports) = foldedTerminal()
        defer { terminal.closeRenderer(); window.close() }
        try mouse(terminal, .leftMouseDown, 5, flags: .control)
        try mouse(terminal, .leftMouseDragged, 11, flags: .control)
        try mouse(terminal, .leftMouseUp, 11, flags: .control)
        let output = await reports.take()
        XCTAssertEqual(output, "\u{1b}[<16;6;2M\u{1b}[<48;12;2M\u{1b}[<16;12;2m")
        XCTAssertNil(terminal.getSelection())
    }

    @MainActor private func terminalWindow() -> (NSWindow, SwiftTerm.TerminalView) {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let terminal = SwiftTerm.TerminalView(frame: frame)
        window.contentView = terminal
        XCTAssertTrue(window.makeFirstResponder(terminal))
        return (window, terminal)
    }

    @MainActor func testReadsOnlySelectedCellsAndClearingImmediatelyRemovesSelection() {
        let (window, terminal) = terminalWindow()
        defer { window.close() }
        terminal.feed(text: "Previous output\r\nleft Привіт right")
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: window))

        terminal.setSelectionRange(start: Position(col: 5, row: 1), end: Position(col: 11, row: 1))
        XCTAssertEqual(terminal.getSelection(), "Привіт")
        XCTAssertEqual(ReportEmbeddedTerminal.selectedText(in: window), "Привіт")
        XCTAssertEqual(terminal.getSelection(), "Привіт", "Asking must leave the highlight intact")

        terminal.selectNone()
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: window))
    }

    @MainActor func testUnfocusedTerminalDoesNotSupplyAStaleSelection() {
        let (window, terminal) = terminalWindow()
        defer { window.close() }
        terminal.feed(text: "stale output")
        terminal.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertEqual(terminal.getSelection(), "stale")
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: window))

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 150, height: 30))
        terminal.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: window))
    }

    @MainActor func testSelectionsBelongToTheirOwnWindows() {
        let (first, left) = terminalWindow()
        let (second, right) = terminalWindow()
        defer { first.close(); second.close() }
        left.feed(text: "alpha")
        left.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
        XCTAssertNil(ReportEmbeddedTerminal.selectedText(in: second))

        right.feed(text: "bravo")
        right.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
        XCTAssertEqual(ReportEmbeddedTerminal.selectedText(in: first), "alpha")
        XCTAssertEqual(ReportEmbeddedTerminal.selectedText(in: second), "bravo")
    }
}
