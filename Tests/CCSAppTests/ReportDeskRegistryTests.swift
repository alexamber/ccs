import AppKit
import CCSCore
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

    @MainActor func testQuitWaitsForAskEvenWhenNoTerminalIsOpen() async {
        let registry = ReportDeskRegistry { XCTFail("No workspace needed"); return Desk() }
        let finished = expectation(description: "Quit replied after cancellation")
        var completed = false
        let job = Task<Void, Never> {
            try? await Task.sleep(for: .milliseconds(50))
            completed = true
        }
        XCTAssertTrue(registry.prepareForTermination(asks: [job]) {
            XCTAssertTrue(completed)
            finished.fulfill()
        })
        XCTAssertTrue(registry.sessions.terminating)
        await fulfillment(of: [finished], timeout: 2)
    }

    func testAskContinuationFollowsOnlyTheReservedSessionWithoutCreatingADraft() throws {
        _ = NSApplication.shared
        let registry = ReportDeskRegistry { XCTFail("Already opening"); return Desk() }
        let store = registry.sessions
        defer { store.stopAll() }
        let session = Session(id: "handoff", cwd: "/tmp", provider: .claude)
        let other = Session(id: session.id, cwd: session.cwd, provider: .codex)
        let live = Session(id: "live", cwd: session.cwd, provider: .codex)
        for record in [session, other, live] {
            XCTAssertTrue(store.reserve(record.key))
            XCTAssertTrue(registry.openSession(record, screen: nil, attachHere: record.key == live.key, continuingAsk: true))
        }
        store.cancel(other.key)
        XCTAssertTrue(store.reserve(other.key))
        let footer = SessionFooter(frame: .zero)
        let label = try XCTUnwrap(footer.subviews.compactMap { $0 as? NSTextField }.first)
        for record in [session, other, live] {
            let item = ReportRunningSession(key: record.key, title: "Test", folder: record.cwd,
                                            provider: record.provider.rawValue, report: nil)
            try store.start(item, command: "exec /bin/cat", environment: [:])
            XCTAssertEqual(item.showsAskContinuationHint, record.key == session.key)
            footer.display(item, record: record)
            XCTAssertEqual(label.stringValue.contains("continue"), record.key == session.key)
            XCTAssertFalse(item.hasDraft)
            item.showsAskContinuationHint = false
            footer.display(item, record: record)
            XCTAssertFalse(label.stringValue.contains("continue"))
        }
    }

    func testRestoreAndAskCannotClaimTheSamePendingSession() {
        let store = ReportSessionStore()
        let key = "codex:" + UUID().uuidString
        XCTAssertTrue(store.reserve(key))
        XCTAssertFalse(store.reserve(key))
        store.cancel(key)
        XCTAssertTrue(store.reserve(key))
        store.cancel(key)
    }

    func testOpeningABackgroundSessionUsesItsExistingTerminalAndPreservesOtherWork() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh"]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(index: SessionIndex(projects: home.appendingPathComponent("projects"),
                                               cache: home.appendingPathComponent("cache")),
                           runner: { _, _, _, _ in CommandResult(out: "[]") },
                           codex: CodexProvider(environment: e, enabled: false), environment: e)
        })
        let desk = ReportDesk(engine: engine, defaults: defaults)
        let registry = ReportDeskRegistry { desk }
        defer { desk.header.window?.close(); registry.sessions.stopAll() }
        let request = Session(id: UUID().uuidString, cwd: home.path, title: "Investigate", provider: .claude)
        let first = ReportRunningSession(key: "codex:other", title: "Another session", folder: home.path,
                                         provider: "Codex", report: nil)
        XCTAssertTrue(registry.sessions.reserve(first.key))
        try registry.sessions.start(first, command: "exec /bin/cat", environment: env)
        XCTAssertTrue(registry.focusEmbedded(sessionKey: first.key))
        let item = ReportRunningSession(key: request.key, title: request.title, folder: home.path,
                                        provider: request.provider.title, report: nil)
        XCTAssertTrue(registry.sessions.reserve(item.key))
        try registry.sessions.start(item, command: "exec /bin/cat", environment: env)
        registry.sessions.changed()
        let client = try XCTUnwrap(item.terminal.terminal)
        XCTAssertTrue(desk.displayedSession === first)
        XCTAssertNil(client.window)
        XCTAssertTrue(registry.openSession(request, screen: screen))
        XCTAssertTrue(desk.displayedSession?.terminal.terminal === client)
        XCTAssertFalse(item.showsAskContinuationHint)
        desk.choose(first.key)
        XCTAssertTrue(desk.displayedSession === first)
        desk.choose(item.key)
        XCTAssertTrue(desk.displayedSession?.terminal.terminal === client)
        XCTAssertTrue(registry.sessions.pending.isEmpty)
        XCTAssertEqual(registry.sessions.running.map(\.key), [item.key, first.key])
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
