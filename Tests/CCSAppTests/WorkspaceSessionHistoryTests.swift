import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class WorkspaceSessionHistoryTests: XCTestCase {
    private func savedConversations() throws -> (Engine, WorkspaceSessionHistory, [String]) {
        _ = NSApplication.shared
        let suite = "ccs-history-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(suite)
        let projects = root.appendingPathComponent("projects")
        let project = projects.appendingPathComponent("example")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: root) }
        let cli = root.appendingPathComponent("claude")
        try "#!/bin/sh\nexec /bin/cat\n".write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let env = ["PATH": root.path + ":/usr/bin:/bin", "HOME": root.path]
        let engine = Engine(environment: { env }, makeService: { env in
            let index = SessionIndex(projects: projects, cache: root.appendingPathComponent("cache.json"))
            return SessionService(index: index, runner: { _, _, _, _ in CommandResult(out: "[]") },
                                  codex: CodexProvider(enabled: false), environment: env)
        })
        let ids = (0..<2).map { _ in UUID().uuidString.lowercased() }
        let record: [String: Any] = ["type": "user", "cwd": root.path, "message": ["content": "Saved"]]
        for id in ids {
            try JSONSerialization.data(withJSONObject: record).write(to: project.appendingPathComponent(id + ".jsonl"))
        }
        return (engine, WorkspaceSessionHistory(defaults: defaults), ids.map { "claude:" + $0 })
    }

    func testReopenSkipsMissingTranscriptAndStartsOnlyOneClient() throws {
        let (engine, history, keys) = try savedConversations()
        let missing = "claude:" + UUID().uuidString.lowercased()
        for key in keys + [missing] {
            history.opened(key)
            history.closed(key)
        }
        let store = ReportSessionStore()
        store.history = history
        defer { store.stopAll() }
        let reopened = expectation(description: "First available conversation")
        let queued = store.reopenLast(engine: engine, settings: Settings()) { item in
            XCTAssertEqual(item?.key, keys[1])
            reopened.fulfill()
        }
        XCTAssertTrue(queued)
        wait(for: [reopened], timeout: 5)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.running.map(\.key), [keys[1]])
        XCTAssertEqual(history.recentlyClosed.map(\.key), [missing, keys[0]])
    }

    func testPendingRestoreHonorsOnlyLatestSelectionBeforeDefaultPresentation() throws {
        let (engine, history, keys) = try savedConversations()
        keys.forEach(history.opened)
        let store = ReportSessionStore()
        defer { store.stopAll() }
        let selected = expectation(description: "Explicit selection")
        let first = expectation(description: "Startup presentation")
        store.restore(history.sessions, engine: engine, settings: Settings()) { item in
            XCTAssertEqual(item?.key, keys[0])
            first.fulfill()
        }
        XCTAssertTrue(store.deferFocusIfPending(keys[0]) { XCTFail("Superseded selection stole focus") })
        XCTAssertTrue(store.deferFocusIfPending(keys[1]) {
            XCTAssertNotNil(store.session(keys[1]))
            selected.fulfill()
        })
        wait(for: [selected, first], timeout: 5, enforceOrder: true)
        XCTAssertEqual(Set(store.running.map(\.key)), Set(keys))
        XCTAssertFalse(store.deferFocusIfPending(keys[1]) { XCTFail("Running sessions focus immediately") })
    }

    func testRestoreReservesAllKeysButLetsInteractiveWorkRunBetweenChecks() throws {
        let engine = Engine(environment: { ["PATH": "/nonexistent"] })
        let store = ReportSessionStore()
        let first = try XCTUnwrap(WorkspaceSessionHistory.Reference("claude:" + UUID().uuidString))
        let second = try XCTUnwrap(WorkspaceSessionHistory.Reference("codex:" + UUID().uuidString))
        let interactive = expectation(description: "Interactive work")
        let finished = expectation(description: "All unavailable providers checked")
        store.restore([first, second, first], engine: engine, settings: Settings()) { item in
            XCTAssertNil(item)
            XCTAssertTrue(store.pending.isEmpty)
            finished.fulfill()
        }
        XCTAssertEqual(store.pending, [first.key, second.key])
        engine.perform({ _, _ in () }) { _ in
            XCTAssertEqual(store.pending, [second.key])
            interactive.fulfill()
        }
        wait(for: [interactive, finished], timeout: 5, enforceOrder: true)
    }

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
