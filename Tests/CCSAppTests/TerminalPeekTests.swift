import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class TerminalPeekTests: XCTestCase {
    func testBesideAndOverlayOnOffsetDisplay() {
        let display = CGRect(x: -1600, y: 80, width: 1600, height: 900)
        let terminal = CGRect(x: -1550, y: 150, width: 800, height: 660)
        let beside = TerminalPeek.frame(terminal: terminal, visible: display)
        XCTAssertEqual(beside.minX, terminal.maxX + 6)
        XCTAssertEqual(beside.maxY, terminal.maxY)
        let overlay = TerminalPeek.frame(terminal: display, visible: display)
        XCTAssertTrue(display.contains(overlay))
        XCTAssertEqual(overlay.maxX, display.maxX - 6)
    }

    func testNativeTabResponseCarriesWindowIDAndRetainsTitle() throws {
        let tab = try XCTUnwrap(TerminalTabSnapshot(output: "window:492\n/dev/ttys003\n0\n33\n711\n584\nWorking"))
        XCTAssertEqual(tab.windowID, 492)
        XCTAssertEqual(tab.title, "Working")
        XCTAssertEqual(tab.tty, "/dev/ttys003")
    }
}
