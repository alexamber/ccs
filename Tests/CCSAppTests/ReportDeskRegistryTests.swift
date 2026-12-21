import AppKit
import XCTest
@testable import CCSApp

final class ReportDeskRegistryTests: XCTestCase {
    private final class Desk: ReportWorkspace {
        var isOpen = false
        var focusCount = 0
        func bringForward() { focusCount += 1 }
        var workspaceScreen: NSScreen?
        var sessions = ReportSessionStore()
        var onClose: (() -> Void)?
        var opens = 0
        var canOpen = true
        func open(_ url: URL, nearby: [URL], sharedFolder: String?, origin: String?, screen: NSScreen?) -> Bool {
            guard canOpen else { return false }
            opens += 1; isOpen = true; workspaceScreen = screen; return true
        }
    }

    func testFailedOpenRestoresMenuBarOnlyMode() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let registry = ReportDeskRegistry { let desk = Desk(); desk.canOpen = false; return desk }
        var changes = [Bool]()
        registry.onWorkspacePresenceChange = { changes.append($0) }
        XCTAssertFalse(registry.open(URL(fileURLWithPath: "/tmp/missing.html"), nearby: [], screen: screen))
        XCTAssertEqual(changes, [true, false])
        XCTAssertFalse(registry.hasWorkspace)
    }

    func testRefocusingAndOpeningFilesAlwaysUseTheSameWorkspace() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var created = [Desk]()
        let registry = ReportDeskRegistry { let desk = Desk(); created.append(desk); return desk }
        var changes = [Bool]()
        registry.onWorkspacePresenceChange = { changes.append($0) }
        let url = URL(fileURLWithPath: "/tmp/example.html")
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        let first = try XCTUnwrap(created.first)
        first.workspaceScreen = nil // a transient Space/display change
        registry.openWorkspace(on: screen)
        XCTAssertEqual(first.focusCount, 1)
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        registry.openWorkspace(on: nil)
        XCTAssertEqual(first.focusCount, 2)
        XCTAssertEqual(first.opens, 2)
        XCTAssertEqual(created.count, 1)
        first.canOpen = false
        XCTAssertFalse(registry.open(url, nearby: [], screen: screen))
        XCTAssertTrue(registry.hasWorkspace)
        XCTAssertEqual(changes, [true])
        first.onClose?()
        XCTAssertFalse(registry.hasWorkspace)
        XCTAssertEqual(changes, [true, false])
    }

    func testOnlyClosingReleasesTheWindowAndTerminalsSurvive() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var created = [Desk]()
        let registry = ReportDeskRegistry { let desk = Desk(); created.append(desk); return desk }
        let url = URL(fileURLWithPath: "/tmp/example.html")
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        let first = try XCTUnwrap(created.first)
        XCTAssertTrue(first.sessions.reserve("codex:abc"))
        first.onClose?()
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        XCTAssertEqual(created.count, 2)
        let second = try XCTUnwrap(created.last)
        XCTAssertTrue(second.sessions === first.sessions)
        XCTAssertFalse(second.sessions.reserve("codex:abc"))
        first.onClose?()
        registry.openWorkspace(on: screen)
        XCTAssertEqual(second.focusCount, 1, "A late close event must not release a replacement window")
        XCTAssertFalse(registry.prepareForTermination {})
        XCTAssertFalse(first.sessions.reserve("claude:abc"))
    }
}
