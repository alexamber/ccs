import XCTest
@testable import CCSApp

final class WorkspaceSessionHistoryTests: XCTestCase {
    func testTracksOpenSessionsAcrossLaunchesAndForgetsClosedOnes() throws {
        let suite = "ccs-history-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID().uuidString.lowercased()
        let codex = "codex:" + id, claude = "claude:" + id
        let history = WorkspaceSessionHistory(defaults: defaults)
        for key in [codex, claude, codex, "codex:local-" + id, "claude:bad", "shell:" + id] {
            history.opened(key)
        }
        history.focused(claude)
        let restored = WorkspaceSessionHistory(defaults: defaults)
        XCTAssertEqual(restored.sessions.map(\.key), [claude, codex])
        restored.closed(claude)
        restored.focused(claude)
        XCTAssertEqual(WorkspaceSessionHistory(defaults: defaults).sessions.map(\.key), [codex])
        restored.closed(codex)
        let nextLaunch = WorkspaceSessionHistory(defaults: defaults)
        XCTAssertTrue(nextLaunch.sessions.isEmpty)
        XCTAssertEqual(nextLaunch.recentlyClosed.map(\.key), [codex, claude])
        nextLaunch.opened(codex)
        XCTAssertEqual(WorkspaceSessionHistory(defaults: defaults).recentlyClosed.map(\.key), [claude])
    }
}
