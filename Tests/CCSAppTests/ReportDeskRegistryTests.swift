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

    func testRestoreCannotClaimAConversationWhileAskOwnsTheTurn() throws {
        _ = NSApplication.shared
        let store = ReportSessionStore()
        defer { store.stopAll() }
        let key = "codex:" + UUID().uuidString
        let id = UUID()
        let item = ReportRunningSession(key: key, title: "Test", folder: NSTemporaryDirectory(),
                                        provider: "Codex", report: nil)
        XCTAssertTrue(store.reserve(key))
        store.runningAskID = { $0 == key ? id : nil }
        // The Ask started after restore reserved the key.
        XCTAssertThrowsError(try store.start(item, command: "exec /bin/cat", environment: [:]))
        XCTAssertTrue(store.running.isEmpty)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertFalse(store.reserve(key))
        store.runningAskID = { _ in nil }
        XCTAssertTrue(store.reserve(key))
        store.cancel(key)
    }

    func testAskFollowsItsNativeIDAndSwitchesWithoutLaunchingOrStoppingTerminals() throws {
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
        let id = UUID()
        var ask = Session(id: "pending", cwd: home.path, title: "Investigate", provider: .claude)
        ask.status = "active"
        let view = NSView()
        var presentations = 0
        desk.workspaceAsks = { [ask] }
        desk.askID = { $0 == ask.key ? id : nil }
        registry.sessions.runningAskID = { $0 == ask.key && ask.status != "ready" ? id : nil }
        desk.makeAskView = { selected in
            XCTAssertEqual(selected, id)
            presentations += 1
            return view
        }
        XCTAssertFalse(registry.openAsk(UUID(), screen: screen))
        XCTAssertFalse(registry.hasWorkspace)
        XCTAssertTrue(registry.openAsk(id, screen: screen))
        XCTAssertTrue(registry.hasWorkspace)
        XCTAssertEqual(desk.displayedAskID, id)
        XCTAssertNil(desk.displayedSession)
        XCTAssertNotNil(view.window)
        XCTAssertTrue(registry.sessions.running.isEmpty)
        ask.id = UUID().uuidString
        ask.status = "waiting"
        ask.title = "Check references"
        desk.refreshActivity()
        XCTAssertEqual(desk.header.session.title, ask.title)
        XCTAssertTrue(desk.header.session.toolTip?.contains("Needs attention") == true)
        XCTAssertTrue(registry.openAsk(id, screen: screen))
        XCTAssertEqual(presentations, 1)
        // A direct resume (e.g. from a report) should focus this Ask too.
        XCTAssertTrue(registry.openSession(ask, screen: screen))
        XCTAssertEqual(presentations, 1)
        XCTAssertEqual(desk.displayedAskID, id)
        XCTAssertTrue(registry.sessions.pending.isEmpty)

        let item = ReportRunningSession(key: "codex:other", title: "Another session", folder: home.path,
                                        provider: "Codex", report: nil)
        XCTAssertTrue(registry.sessions.reserve(item.key))
        try registry.sessions.start(item, command: "exec /bin/cat", environment: env)
        let client = try XCTUnwrap(item.terminal.terminal)
        XCTAssertTrue(registry.focusEmbedded(sessionKey: item.key))
        XCTAssertTrue(desk.displayedSession === item)
        XCTAssertNil(view.window)
        desk.refreshActivity()
        XCTAssertTrue(desk.displayedSession === item, "Automatic updates cannot take over a terminal")
        desk.choose(ask.key)
        XCTAssertEqual(desk.displayedAskID, id)
        XCTAssertNil(client.window)
        var closedAsk: UUID?
        desk.onAskClosed = { closedAsk = $0 }
        desk.closeSessionOrWorkspace()
        XCTAssertEqual(closedAsk, id)
        XCTAssertNil(desk.displayedAskID)
        XCTAssertNil(view.window)
        XCTAssertTrue(registry.hasWorkspace)
        desk.choose(item.key)
        XCTAssertTrue(desk.displayedSession?.terminal.terminal === client)
        XCTAssertEqual(registry.sessions.running.map(\.key), [item.key])
        // A previously selected history row can also reach the desk without
        // going through the registry. It must not open another Claude client.
        desk.openTerminal(folder: home, screen: screen, destination: .launch(.resume(ask), attachHere: true))
        XCTAssertEqual(desk.displayedAskID, id)
        XCTAssertTrue(registry.sessions.pending.isEmpty)
        XCTAssertEqual(registry.sessions.running.map(\.key), [item.key])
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
