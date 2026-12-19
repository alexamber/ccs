import AppKit
import XCTest
@testable import CCSApp

final class ReportDeskRegistryTests: XCTestCase {
    private final class Desk: ReportWorkspace {
        var isOpen = false, isOnActiveSpace = true
        var lastFocused = ContinuousClock.now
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

    func testOpenWorkspaceReturnsToLastFocusedDeskAcrossSpaces() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var created = [Desk]()
        let registry = ReportDeskRegistry { let desk = Desk(); created.append(desk); return desk }
        var changes = [Bool]()
        registry.onWorkspacePresenceChange = { changes.append($0) }
        let url = URL(fileURLWithPath: "/tmp/example.html")
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        let first = try XCTUnwrap(created.first)
        first.isOnActiveSpace = false
        registry.openWorkspace(on: screen)
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(first.focusCount, 1)
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        let second = try XCTUnwrap(created.last)
        first.lastFocused = second.lastFocused.advanced(by: .seconds(1))
        registry.openWorkspace(on: screen)
        XCTAssertEqual(first.focusCount, 2)
        XCTAssertEqual(first.opens, 1)
        XCTAssertEqual(second.focusCount, 0)
        first.onClose?()
        registry.openWorkspace(on: screen)
        XCTAssertEqual(second.focusCount, 1)
        XCTAssertEqual(created.count, 2)
        XCTAssertTrue(registry.hasWorkspace)
        XCTAssertEqual(changes, [true])
        second.onClose?()
        XCTAssertFalse(registry.hasWorkspace)
        XCTAssertEqual(changes, [true, false])
    }

    func testDesktopsHaveIndependentWindowsAndShareOneSessionStore() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var created = [Desk]()
        let registry = ReportDeskRegistry { let desk = Desk(); created.append(desk); return desk }
        let url = URL(fileURLWithPath: "/tmp/example.html")
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        let first = try XCTUnwrap(created.first)
        first.isOnActiveSpace = false
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        XCTAssertEqual(created.count, 2)
        let second = created[1]
        XCTAssertTrue(first.sessions === second.sessions)
        XCTAssertTrue(first.sessions.reserve("codex:abc"))
        XCTAssertFalse(second.sessions.reserve("codex:abc"))
        second.isOnActiveSpace = false; first.isOnActiveSpace = true
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        XCTAssertEqual(first.opens, 2)
        first.onClose?()
        XCTAssertTrue(registry.open(url, nearby: [], screen: screen))
        XCTAssertTrue(created.last?.sessions === registry.sessions)
        XCTAssertFalse(registry.prepareForTermination {})
        XCTAssertFalse(first.sessions.reserve("claude:abc"))
    }
}
