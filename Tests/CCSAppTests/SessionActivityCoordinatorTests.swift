import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class SessionActivityCoordinatorTests: XCTestCase {
    private func target(_ status: String, provider: Provider = .codex, turn: String? = nil) -> TerminalSwitchTarget {
        var session = Session(id: "topic", cwd: "/tmp/work", title: "Topic", provider: provider)
        session.status = status
        if let turn { session.activityTurn = SessionActivityTurn(id: turn, status: "completed") }
        return TerminalSwitchTarget(session: session, tab: TerminalTabSnapshot(output: "/dev/ttys001\n0\n0\n900\n600\nTopic")!)
    }
    private func snapshot(_ target: TerminalSwitchTarget) -> TerminalActivitySnapshot {
        TerminalActivitySnapshot(context: TerminalSwitchContext(targets: [target], currentKey: nil))
    }
    private func settings() -> Settings {
        var value = Settings(); value.terminalPopups = true; value.enabledProviders = [.codex]
        return value
    }

    func testHiddenLauncherPollsOnlyEmbeddedClientsAndKeepsExplicitSwitcherIndependent() {
        var full = [(SessionUpdateMonitor.ResultType) -> Void]()
        var local = [(SessionUpdateMonitor.ResultType) -> Void]()
        var statuses = [String]()
        let activity = SessionActivityCoordinator(load: { _, reply in full.append(reply) },
            loadEmbedded: { _, reply in local.append(reply) })
        defer { activity.stop() }
        activity.onEmbeddedSnapshot = { statuses.append($0?.context.targets.first?.session?.status ?? "unknown") }
        activity.onShow = { _ in XCTFail("Hidden monitoring must not present alerts") }
        var hidden = settings(); hidden.terminalPopups = false
        activity.configure(hidden)
        activity.syncEmbedded([])
        activity.syncEmbedded(["claude:disabled"])
        XCTAssertTrue(local.isEmpty)
        activity.syncEmbedded(["codex:topic"])
        activity.syncEmbedded(["codex:topic"])
        XCTAssertEqual(local.count, 1)
        XCTAssertTrue(full.isEmpty)
        local[0](.success(snapshot(target("active"))))
        XCTAssertEqual(statuses.last, "active")
        XCTAssertNil(activity.recentSnapshot, "A local-only result cannot become a global inventory")

        activity.refresh { _ in }
        XCTAssertEqual(full.count, 1)
        full[0](.failure(CCSError.message("Provider unavailable")))
        XCTAssertEqual(statuses.last, "unknown")
        activity.syncEmbedded(["codex:topic", "codex:second"])
        XCTAssertEqual(local.count, 2)
        activity.syncEmbedded([])
        local[1](.success(snapshot(target("idle"))))
        XCTAssertEqual(statuses.last, "unknown", "A result from before close cannot make a replacement client ready")
        XCTAssertEqual(local.count, 2)

        activity.syncEmbedded(["codex:topic"])
        activity.configure(settings())
        local[2](.success(snapshot(target("idle"))))
        XCTAssertEqual(statuses.last, "unknown", "Changing monitor mode invalidates in-flight workspace reads")
        XCTAssertEqual(full.count, 2)
    }

    func testEmbeddedStatusChecksSkipTerminalInventoryAndClearUnavailableClaude() {
        var calls = 0
        let engine = Engine(environment: { [:] }, makeService: { _ in
            SessionService(runner: { path, args, _, _ in
                XCTAssertEqual(path, "/usr/bin/env")
                XCTAssertEqual(args, ["claude", "agents", "--json"])
                calls += 1
                return calls == 1 ? CommandResult(out: #"[{"sessionId":"topic","status":"busy"}]"#) : CommandResult(code: 1)
            }, codex: CodexProvider(enabled: false))
        })
        let client = target("idle", provider: .claude)
        engine.embeddedTargets = { [client] }
        for expected in ["busy", "unknown"] {
            let loaded = expectation(description: expected)
            engine.loadEmbeddedActivity(enabledProviders: [.claude, .codex]) { result in
                let snapshot = try? result.get()
                XCTAssertEqual(snapshot?.context.targets.first?.session?.status, expected)
                XCTAssertEqual(snapshot?.unavailableProviders, expected == "busy" ? [] : [.claude])
                loaded.fulfill()
            }
            wait(for: [loaded], timeout: 2)
        }
        XCTAssertEqual(calls, 2)
    }

    func testPartialPollChangesOnlyLocalReadinessAndInvalidatesItOnFailure() throws {
        _ = NSApplication.shared
        let store = ReportSessionStore()
        defer { store.stopAll() }
        let external = target("active", provider: .claude)
        store.reflect(snapshot(external), finished: [])
        let local = target("idle")
        var record = try XCTUnwrap(local.session)
        let item = ReportRunningSession(key: record.key, title: "Test", folder: NSTemporaryDirectory(), provider: "Codex", report: nil)
        record.title = "Renamed during poll"
        record.status = "active"
        item.metadata = record
        XCTAssertTrue(store.reserve(record.key))
        try store.start(item, command: "exec /bin/cat", environment: [:])
        store.reflectEmbedded(snapshot(TerminalSwitchTarget(session: local.session, tab: item.target.tab)))
        XCTAssertEqual(item.metadata?.status, "idle")
        XCTAssertEqual(item.title, "Renamed during poll")
        store.reflectEmbedded(nil)
        XCTAssertEqual(item.metadata?.status, "unknown")
        XCTAssertTrue(store.externalKeys.contains(external.key))
    }

    func testClosedClientStaysClosedWhenAnOlderPollCompletes() throws {
        var reply: ((SessionUpdateMonitor.ResultType) -> Void)?
        let activity = SessionActivityCoordinator(load: { _, done in reply = done })
        defer { activity.stop() }
        let store = ReportSessionStore()
        activity.onSnapshot = { store.reflect($0, finished: $1) }
        let external = target("idle")
        let session = try XCTUnwrap(external.session)
        XCTAssertTrue(session.isLive)
        let local = TerminalSwitchTarget(session: session, tab: TerminalTabSnapshot(terminalID: ReportRunningSession.hostID,
            paneID: session.key, tty: "/dev/ttys122", bounds: .zero, title: "Test"))
        activity.configure(settings())
        activity.syncEmbedded([session.key])
        reply?(.success(snapshot(local)))
        XCTAssertEqual(activity.targets.count, 1)
        XCTAssertTrue(store.externalKeys.isEmpty)
        activity.refresh(force: true) { _ in }
        activity.syncEmbedded([])
        XCTAssertTrue(activity.targets.isEmpty)
        reply?(.success(snapshot(local)))
        XCTAssertTrue(activity.targets.isEmpty)
        XCTAssertTrue(store.externalKeys.isEmpty)
        activity.refresh(force: true) { _ in }
        reply?(.success(snapshot(external)))
        XCTAssertEqual(store.externalKeys, [session.key])
    }

    func testEmbeddedEventsBeforeDiscoveryAndTerminalNotificationDelivery() throws {
        var clock = Date(), reply: ((SessionUpdateMonitor.ResultType) -> Void)?
        let activity = SessionActivityCoordinator(load: { _, done in reply = done }, now: { clock })
        defer { activity.stop() }
        var shown = [UUID: SessionUpdate](), unread = 0
        activity.onShow = { shown[$0.id] = $0 }; activity.onUnreadChange = { unread = $0 }
        var value = settings()
        value.notifyAttention = true; value.notifyCompletion = true
        activity.configure(value)
        reply?(.success(TerminalActivitySnapshot(context: .init(targets: [], currentKey: nil))))
        let session = try XCTUnwrap(target("active").session)
        let tab = TerminalTabSnapshot(terminalID: ReportRunningSession.hostID, paneID: session.key, tty: "/dev/ttys111", bounds: .zero, title: "Test")
        let local = TerminalSwitchTarget(session: session, tab: tab)
        clock += 3
        activity.refresh(force: true) { _ in }
        clock += 0.1
        activity.ingest(session, embedded: local)
        reply?(.success(TerminalActivitySnapshot(context: .init(targets: [], currentKey: nil))))
        XCTAssertEqual(activity.targets.first?.tab.terminalID, ReportRunningSession.hostID)
        activity.ingest(try XCTUnwrap(target("idle", turn: "complete").session), embedded: local)
        activity.terminalNotice(local, message: "Duplicate completion")
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.values.first?.kind, .finished)
        XCTAssertEqual(shown.values.first?.target.tab.terminalID, ReportRunningSession.hostID)
        activity.observe(session.key); clock += 2.1; activity.tick(); activity.observe(nil)
        activity.terminalNotice(local, message: "Request from terminal")
        activity.terminalNotice(local, message: "Request from terminal")
        XCTAssertEqual(shown.count, 2)
        XCTAssertTrue(shown.values.contains { $0.kind == .terminal("Request from terminal") && $0.key == session.key })
        XCTAssertEqual(unread, 1)
        activity.observe(session.key); clock += 1.1; activity.tick()
        XCTAssertEqual(unread, 0)
        value.notifyAttention = false; activity.configure(value)
        activity.terminalNotice(local, message: "Muted")
        XCTAssertEqual(shown.count, 2)
    }

    func testMutedAlertsKeepLiveStatusAndUnmutingDoesNotReplayOldWork() {
        var clock = Date(), requests = [(SessionUpdateMonitor.ResultType) -> Void]()
        var statuses = [String](), shown = [SessionUpdate](), remembered = [String](), unread = -1
        let activity = SessionActivityCoordinator(load: { _, done in requests.append(done) },
            remember: { remembered.append($0.status) }, now: { clock })
        defer { activity.stop() }
        activity.onSnapshot = { statuses.append($0.context.targets.first!.session!.status); _ = $1 }
        activity.onShow = { shown.append($0) }; activity.onUnreadChange = { unread = $0 }
        var preferences = settings(); preferences.notifyAttention = false; preferences.notifyCompletion = false
        activity.configure(preferences)
        XCTAssertEqual(requests.count, 1, "Muting alerts must not disable monitoring")
        requests[0](.success(snapshot(target("idle", turn: "old"))))
        activity.ingest(target("active").session!)
        activity.ingest(target("waiting_input").session!)
        activity.ingest(target("idle", turn: "muted").session!)
        XCTAssertEqual(statuses, ["idle", "active", "waiting_input", "idle"])
        XCTAssertEqual(remembered, ["active", "waiting_input", "idle"])
        XCTAssertTrue(shown.isEmpty); XCTAssertEqual(unread, 0)
        preferences.notifyAttention = true; preferences.notifyCompletion = true
        activity.configure(preferences)
        clock.addTimeInterval(3); activity.refresh { _ in }
        requests[1](.success(snapshot(target("idle", turn: "muted"))))
        XCTAssertTrue(shown.isEmpty, "Unmuting must preserve the observed transition baseline")
        activity.ingest(target("active").session!)
        activity.ingest(target("idle", turn: "new").session!)
        XCTAssertEqual(shown.count, 1); XCTAssertEqual(shown.first?.kind, .finished)
        XCTAssertEqual(unread, 1)
    }

    func testClaudePollRetainsQuestionAndFirstStopAfterWaitNotifiesOnce() {
        var time = Date(), reply: ((SessionUpdateMonitor.ResultType) -> Void)?
        let activity = SessionActivityCoordinator(load: { _, done in reply = done }, now: { time })
        defer { activity.stop() }
        var preferences = settings(); preferences.enabledProviders = [.claude]
        var shown = Set<UUID>(), unread = 0
        activity.onShow = { shown.insert($0.id) }
        activity.onUnreadChange = { unread = $0 }
        activity.configure(preferences)
        reply?(.success(snapshot(target("idle", provider: .claude))))
        activity.ingest(target("waiting_input", provider: .claude).session!)
        time += 3; activity.refresh { _ in }
        reply?(.success(snapshot(target("waiting", provider: .claude))))
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(activity.targets.first?.session?.status, "waiting_input")
        activity.observe("claude:topic"); time += 1; activity.tick()
        XCTAssertEqual(activity.targets.first?.session?.status, "waiting_input")
        activity.observe(nil)
        let stop = target("idle", provider: .claude, turn: "first-stop").session!
        activity.ingest(stop); activity.ingest(stop)
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(activity.finished, ["claude:topic"]); XCTAssertEqual(unread, 1)
        activity.observe("claude:topic"); time += 1; activity.tick()
        XCTAssertEqual(unread, 0)
        activity.observe(nil)
        activity.ingest(target("active", provider: .claude).session!)
        time += 3; activity.refresh { _ in }
        reply?(.success(snapshot(target("idle", provider: .claude))))
        activity.observe("claude:topic"); time += 1; activity.tick(); activity.observe(nil)
        activity.ingest(target("idle", provider: .claude, turn: "second-stop").session!)
        XCTAssertEqual(unread, 0, "A Stop confirming an already announced idle poll must stay quiet")
    }

    func testEventBeatsSlowPollAndDirectTerminalVisitClearsUnreadButNotAttention() {
        var clock = Date(), requests = [(SessionUpdateMonitor.ResultType) -> Void]()
        var shown = Set<UUID>(), unread = -1, status: String?
        let activity = SessionActivityCoordinator(load: { _, done in requests.append(done) }, now: { clock })
        defer { activity.stop() }
        activity.onShow = { shown.insert($0.id) }; activity.onUnreadChange = { unread = $0 }
        activity.onSnapshot = { status = $0.context.targets.first?.session?.status; _ = $1 }
        activity.configure(settings()); requests[0](.success(snapshot(target("idle"))))
        clock.addTimeInterval(3); activity.refresh { _ in }
        clock.addTimeInterval(0.1); activity.ingest(target("waiting_input").session!)
        XCTAssertEqual(status, "waiting_input"); XCTAssertEqual(unread, 1)
        requests[1](.success(snapshot(target("idle"))))
        XCTAssertEqual(status, "waiting_input", "Older polling must not turn the live indicator green")
        XCTAssertEqual(shown.count, 1)
        activity.observe("codex:topic"); clock.addTimeInterval(1.1); activity.tick()
        XCTAssertEqual(unread, 0); XCTAssertEqual(status, "waiting_input")
    }

    func testMutingClearsCurrentAndQueuedAlertsWhileAcknowledgementUpdatesOverviewImmediately() {
        var clock = Date(), done: ((SessionUpdateMonitor.ResultType) -> Void)?
        var shown = Set<UUID>(), unread = -1, hides = 0, displayedFinished = Set<String>()
        let activity = SessionActivityCoordinator(load: { _, reply in done = reply }, now: { clock })
        defer { activity.stop() }
        activity.onShow = { shown.insert($0.id) }; activity.onUnreadChange = { unread = $0 }
        activity.onHide = { hides += 1 }; activity.onSnapshot = { _, finished in displayedFinished = finished }
        var preferences = settings()
        activity.configure(preferences); done?(.success(snapshot(target("active"))))
        activity.ingest(target("idle", turn: "first").session!)
        XCTAssertEqual(displayedFinished, ["codex:topic"])
        activity.observe("codex:topic"); clock.addTimeInterval(1.1); activity.tick()
        XCTAssertTrue(displayedFinished.isEmpty, "The overview must reflect acknowledgement without waiting for a poll")
        XCTAssertEqual(unread, 0)
        activity.observe(nil)
        activity.ingest(target("active").session!)
        activity.ingest(target("idle", turn: "second").session!)
        activity.ingest(target("waiting_input").session!)
        let beforeMute = shown.count, beforeHide = hides
        preferences.notifyAttention = false; preferences.notifyCompletion = false
        activity.configure(preferences)
        XCTAssertEqual(unread, 0); XCTAssertGreaterThan(hides, beforeHide)
        clock.addTimeInterval(10); activity.tick()
        XCTAssertEqual(shown.count, beforeMute, "Muted queued alerts must never reappear")
        preferences.notifyAttention = true; preferences.notifyCompletion = true
        activity.configure(preferences); activity.ingest(target("waiting_input").session!)
        XCTAssertEqual(shown.count, beforeMute, "Unchanged attention should not replay on unmute")
    }

    func testMutedCompletionStaysPurpleUntilViewedForOneSecond() throws {
        var clock = Date(), reply: ((SessionUpdateMonitor.ResultType) -> Void)?
        let activity = SessionActivityCoordinator(load: { _, done in reply = done }, now: { clock })
        defer { activity.stop() }
        var preferences = settings(); preferences.notifyCompletion = false
        activity.configure(preferences)
        reply?(.success(snapshot(target("active"))))
        let session = try XCTUnwrap(target("idle", turn: "new").session)
        activity.onShow = { _ in XCTFail("Completion alerts are muted") }
        activity.ingest(session)
        func indicator() throws -> NSColor? {
            let cell = SessionCell(session: session, recent: false, terminalOpen: true,
                                   unattended: activity.finished.contains(session.key))
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? StatusDot }.first).color
        }
        XCTAssertEqual(try indicator(), .systemPurple)
        activity.observe(session.key)
        clock += 0.5; activity.tick(); activity.observe(nil)
        XCTAssertEqual(try indicator(), .systemPurple)
        activity.observe(session.key); clock += 1; activity.tick()
        XCTAssertEqual(try indicator(), .systemGreen)
    }

    func testProviderChangeAndStopRejectInFlightSnapshotsAndDisabledProviderEvents() {
        var clock = Date(), requests = [([Provider], (SessionUpdateMonitor.ResultType) -> Void)]()
        var received = [Provider](), remembered = [Provider](), shown = 0
        let activity = SessionActivityCoordinator(load: { requests.append(($0, $1)) },
            remember: { remembered.append($0.provider) }, now: { clock })
        defer { activity.stop() }
        activity.onSnapshot = { received += $0.context.targets.compactMap { $0.session?.provider }; _ = $1 }
        activity.onShow = { _ in shown += 1 }
        var preferences = settings(); activity.configure(preferences)
        preferences.enabledProviders = [.claude]; activity.configure(preferences)
        activity.ingest(target("waiting_input").session!)
        requests[0].1(.success(snapshot(target("waiting_input"))))
        XCTAssertTrue(received.isEmpty); XCTAssertTrue(remembered.isEmpty)
        XCTAssertEqual(requests.count, 2); XCTAssertEqual(requests[1].0, [.claude])
        requests[1].1(.success(snapshot(target("active", provider: .claude))))
        XCTAssertEqual(received, [.claude]); XCTAssertEqual(shown, 0)
        clock.addTimeInterval(3); activity.refresh { _ in }
        activity.stop()
        requests[2].1(.success(snapshot(target("idle", provider: .claude, turn: "late"))))
        activity.ingest(target("waiting_input", provider: .claude).session!)
        XCTAssertEqual(received, [.claude]); XCTAssertEqual(shown, 0)
        XCTAssertTrue(activity.targets.isEmpty); XCTAssertNil(activity.recentSnapshot)
    }
}
