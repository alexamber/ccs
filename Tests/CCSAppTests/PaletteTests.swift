import AppKit
import XCTest
import SwiftTerm
import CCSCore
@testable import CCSAskUni
@testable import CCSApp

final class PaletteTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    func testNativeIdentityJoinsOnceAndKeepsUnrelatedProvidersSeparate() {
        let session = Session(id: "abc", cwd: "/tmp", provider: .codex)
        let other = Session(id: "abc", cwd: "/tmp", provider: .claude)
        let local = PaletteEntry(id: UUID(), title: "From Slack", snippet: "Earlier answer", date: Date(), nativeKey: session.key)
        for recent in [true, false] {
            let input = sessionRows([session, other], query: "", recent: recent, tree: false)
            let rows = PaletteRow.combined(input, sessions: [session, other], entries: [local], recent: recent, searching: false, finished: [])
            XCTAssertEqual(rows.filter(\.selectable).count, 2)
            XCTAssertEqual(rows.first(where: { $0.session == session })?.entry, local)
            XCTAssertNil(rows.first(where: { $0.session == other })?.entry)
            let answerHit = PaletteRow.combined([], sessions: [session, other], entries: [local], recent: recent, searching: true, finished: [])
            XCTAssertEqual(answerHit.compactMap(\.session), [session])
        }
    }

    @MainActor private func fixture(browser: ArtifactBrowser? = nil, topics: TopicCatalog? = nil) throws -> (Popup, UniController, Conversation) {
        _ = NSApplication.shared
        let now = Date()
        let id = UUID().uuidString
        let item = Conversation(turns: [Turn(question: "Android rollout", context: "Check MOB-214",
            answer: Answer(summary: "Pause the rollout until timeouts recover."))],
            updated: now.addingTimeInterval(-240), kind: .saved, provider: .codex, sessionID: id, directory: dir.path)
        let quick = Conversation(turns: [Turn(question: "Proofread", context: "Check the spelling",
            answer: Answer(summary: "Reimbursement"))], updated: now, kind: .quick, provider: .claude)
        let archiveURL = dir.appendingPathComponent("Ask")
        let archive = Archive(directory: archiveURL)
        try archive.save(item); try archive.save(quick)
        let uni = UniController(archiveDirectory: archiveURL)
        var settings = Settings()
        settings.enabledProviders = [.claude, .codex]
        settings.providerFilter = .all; settings.folders = false
        uni.configure(settings)
        var sessions = [
            Session(id: "one", cwd: dir.path, mtime: now.timeIntervalSince1970 - 120, title: "Prepare release notes", last: "Approve the changelog before publishing."),
            Session(id: id, cwd: dir.path, mtime: now.timeIntervalSince1970 - 240, title: "Android rollout", provider: .codex),
            Session(id: "two", cwd: dir.path, mtime: now.timeIntervalSince1970 - 3700, title: "Update onboarding checklist", last: "Added account setup and team introductions."),
            Session(id: "three", cwd: dir.path, mtime: now.timeIntervalSince1970 - 7600, title: "Checkout latency analysis", last: "The slowest requests are in the payment step.", provider: .codex)
        ]
        sessions[0].status = "waiting"
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: {
            $0(.success(HistorySnapshot(sessions: sessions, issues: [:], installedProviders: [.claude, .codex], topicCatalog: topics)))
        }, artifactBrowser: browser, reportLoader: { _, _, done in done(.success([])) })
        popup.onFocus = { _ in XCTFail("Unexpected workspace activation"); return true }
        popup.install(uni, registerHotKey: false)
        popup.panel.alphaValue = 0
        return (popup, uni, item)
    }

    @MainActor func testPermissionsFloatUntilHandoffAndReturnAboveNormalWindows() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        uni.compose("Keep this draft")
        XCTAssertEqual(popup.panel.level, .floating)
        uni.permissions()
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertEqual(popup.panel.level, .floating)
        let handedOff = expectation(description: "System dialog can take focus")
        uni.model.handOffPermission {
            XCTAssertFalse(popup.panel.isVisible)
            handedOff.fulfill()
        }
        await fulfillment(of: [handedOff], timeout: 1)
        XCTAssertFalse(popup.panel.isVisible)
        uni.permissions()
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertEqual(popup.panel.level, .floating)
        XCTAssertEqual(uni.model.draft.question, "Keep this draft")
    }

    @MainActor func testTerminalExitRequiresFreshPaletteHistory() throws {
        _ = NSApplication.shared
        var callbacks = [(Result<HistorySnapshot, Error>) -> Void]()
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(),
                          loadHistory: { callbacks.append($0) })
        popup.refresh()
        popup.terminalExited()
        popup.terminalExited()
        XCTAssertEqual(callbacks.count, 1)
        let empty = HistorySnapshot(sessions: [], issues: [:], installedProviders: [.claude])
        callbacks.first?(.success(empty))
        XCTAssertEqual(callbacks.count, 2)
        callbacks.last?(.success(empty))
        XCTAssertEqual(callbacks.count, 2)
    }

    @MainActor private func key(_ code: UInt16, _ text: String, _ popup: Popup, flags: NSEvent.ModifierFlags = []) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: popup.panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code))
        XCTAssertTrue(popup.handle(event))
    }

    @MainActor private func snapshot(_ name: String, _ view: NSView) async throws {
        guard let folder = ProcessInfo.processInfo.environment["ASK_UNI_TEST_SNAPSHOTS"] else { return }
        try await Task.sleep(for: .milliseconds(120))
        view.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    @MainActor func testSingleWindowNavigationAndPrivateQuickSearch() async throws {
        let (popup, uni, item) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        let picker = try XCTUnwrap(popup.panel.contentView)
        let panelID = popup.panel.windowNumber
        let table = NSTableView()
        XCTAssertEqual(popup.numberOfRows(in: table), 6)
        XCTAssertEqual(popup.selected?.id, "one")
        try await snapshot("palette", picker)
        popup.toggleQuick()
        XCTAssertEqual(popup.numberOfRows(in: table), 7)
        popup.toggleQuick()
        popup.updateQuery("reimbursement")
        XCTAssertEqual(popup.numberOfRows(in: table), 2)
        try await snapshot("palette-search", picker)
        try key(36, "\r", popup)
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertEqual(uni.model.thread?.retention, .quick)
        try key(40, "k", popup, flags: .command)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertTrue(popup.panel.contentView === picker)
        XCTAssertEqual(popup.panel.windowNumber, panelID)
        popup.updateQuery("timeouts recover")
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.current, item.id)
        try await snapshot("palette-answer", uni.content)
        var requested: String?
        uni.onOpen = { session, _ in requested = session?.key; return true }
        try key(36, "\r", popup, flags: .command)
        XCTAssertEqual(requested, item.nativeKey)
        XCTAssertFalse(popup.panel.isVisible)
    }

    @MainActor func testSelectionIsReviewedAndMovedOnlyOnRequest() async throws {
        let (popup, uni, item) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.invokePalette(origin: "Slack") { "Is the rollout ready?" }
        XCTAssertTrue(popup.panel.isVisible)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(popup.panel.contentView === uni.content)
        XCTAssertFalse(uni.model.draft.hasCapture)
        try await snapshot("palette-click", XCTUnwrap(popup.panel.contentView))
        popup.askQuery()
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertEqual(uni.model.draft.context, "Is the rollout ready?")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        try await snapshot("palette-selection", uni.content)
        try key(40, "k", popup, flags: .command)
        XCTAssertTrue(popup.panel.isVisible)
        uni.ownsSession = { $0 == item.nativeKey }
        XCTAssertFalse(uni.canAttach(to: item.id))
        uni.ownsSession = { _ in false }
        popup.updateQuery("MOB-214")
        try key(36, "\r", popup, flags: .command)
        XCTAssertEqual(uni.model.current, item.id)
        XCTAssertEqual(uni.model.draft.context, "Is the rollout ready?")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        try key(45, "n", popup, flags: .command)
        XCTAssertFalse(uni.model.draft.ready)
        XCTAssertNil(uni.model.thread)
    }

    @MainActor func testQueryReviewAndBrowseShareSearchAndWindow() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        let picker = try XCTUnwrap(popup.panel.contentView)
        let size = popup.panel.frame.size
        popup.toggleBrowse()
        XCTAssertTrue(popup.panel.contentView === picker)
        XCTAssertGreaterThanOrEqual(popup.panel.frame.width, size.width)
        try await snapshot("palette-browse", picker)
        popup.toggleBrowse()
        XCTAssertEqual(popup.panel.frame.size, size)
        popup.updateQuery("Draft a reply to this new ticket")
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.draft.question, "Draft a reply to this new ticket")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        try key(53, "\u{1B}", popup)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertFalse(uni.model.isVisible)
        XCTAssertEqual(uni.model.draft.question, "Draft a reply to this new ticket")
    }

    @MainActor func testWorkspaceAskClosesImmediatelyAndHistoryOpensTheSameSession() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        var started = [Session](), opened = [String]()
        uni.startSession = { ask in
            let session = Session(id: UUID().uuidString, cwd: ask.directory.path, title: ask.title, provider: ask.provider)
            started.append(session)
            return session
        }
        uni.onOpen = { session, _ in
            guard let session else { return false }
            opened.append(session.key)
            return true
        }
        uni.compose("Find action items in Slack from the last 3 days", selection: "Dragonfruit", submit: true)
        XCTAssertFalse(popup.panel.isVisible)
        await uni.model.jobs[uni.model.current]?.value
        XCTAssertEqual(started.count, 1)
        XCTAssertTrue(opened.isEmpty)
        popup.show()
        popup.updateQuery("ask: dragonfruit")
        try key(36, "\r", popup)
        XCTAssertEqual(opened, started.map(\.key))
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertTrue(uni.model.pending.isEmpty)
        XCTAssertEqual(started.count, 1)
    }

    @MainActor func testEscapeClosesAskAndAnswerWithoutShowingSearch() throws {
        let (popup, uni, item) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }

        uni.compose("", selection: "Selected text", origin: "CCS Terminal")
        XCTAssertTrue(popup.panel.isVisible)
        try key(53, "\u{1B}", popup)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertFalse(uni.model.isVisible)

        uni.openThread(item.id)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertEqual(uni.model.thread?.id, item.id)
        uni.model.confirmingDelete = true
        try key(53, "\u{1B}", popup)
        XCTAssertFalse(uni.model.confirmingDelete)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertTrue(popup.panel.contentView === uni.content)
        try key(53, "\u{1B}", popup)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertFalse(uni.model.isVisible)
        XCTAssertEqual(uni.model.thread?.id, item.id)
    }

    @MainActor func testClickTogglesAndDelayedSelectionCannotReplaceSearch() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.invokePalette { nil }
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertFalse(popup.panel.contentView === uni.content)
        popup.invokePalette { nil }
        XCTAssertFalse(popup.panel.isVisible)
        popup.invokePalette {
            try? await Task.sleep(for: .milliseconds(60))
            return "Stale selection"
        }
        await Task.yield()
        popup.show()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(popup.panel.contentView === uni.content)
        try key(45, "n", popup, flags: .command)
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertFalse(uni.model.draft.ready)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testSearchOpensSynchronouslyAndSecondPressStartsDatedSession() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        var settings = popup.settings
        settings.newProvider = .codex
        popup.apply(settings)
        var launches = [WorkspaceLaunch]()
        popup.onOpenWorkspace = { action, _ in launches.append(action) }
        popup.invokeShortcut(at: 10)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertFalse(popup.panel.contentView === uni.content)
        XCTAssertTrue(launches.isEmpty)
        popup.openTopic(try TopicLibrary(environment: ["HOME": dir.path]).create("Atlas"))
        popup.invokeShortcut(at: 10.05)
        XCTAssertEqual(launches, [.new(.dated(.codex))])
        XCTAssertFalse(popup.isPresentingPalette)
        popup.invokeShortcut(at: 11)
        popup.invokeShortcut(at: 11.05)
        XCTAssertEqual(launches, [.new(.dated(.codex)), .new(.dated(.codex))])
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testDatedSessionNeedsTwoQuickSearchPressesEvenAcrossPanelTransitions() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        var launches = [WorkspaceLaunch]()
        popup.onOpenWorkspace = { action, _ in launches.append(action) }

        popup.invokeShortcut(from: .current, at: 10)
        popup.invokeShortcut(from: .current, at: 10 + NSEvent.doubleClickInterval + 1)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertTrue(launches.isEmpty)

        popup.invokeShortcut(from: .current, at: 20)
        popup.invokeAsk()
        popup.invokeShortcut(from: .current, at: 20.05)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertTrue(launches.isEmpty)
        popup.dismissFromOutside()
        popup.invokeShortcut(from: .current, at: 20.1)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertTrue(launches.isEmpty)

        popup.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: popup.panel))
        XCTAssertFalse(popup.panel.isVisible)
        popup.invokeShortcut(from: .current, at: 20.15)
        XCTAssertEqual(launches, [.new(.dated(popup.settings.newProvider))])
        XCTAssertFalse(popup.panel.isVisible)
    }

    @MainActor func testAskReadsFocusedTerminalBeforeChangingWindowsAndUserCanMoveSelection() async throws {
        let (popup, uni, _) = try fixture()
        let frame = NSRect(x: 0, y: 0, width: 660, height: 320)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let terminal = SwiftTerm.TerminalView(frame: frame)
        window.contentView = terminal
        window.alphaValue = 0
        defer { popup.hide(restoreFocus: false); uni.stop(); window.close() }
        XCTAssertTrue(window.makeFirstResponder(terminal))
        popup.terminalWindow = { window }
        terminal.feed(text: "left Explain this right")
        terminal.setSelectionRange(start: Position(col: 5, row: 0), end: Position(col: 17, row: 0))
        popup.invokeAsk(menuSource: NSRunningApplication.current)
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertEqual(uni.model.draft.origin, "CCS Terminal")
        XCTAssertEqual(uni.model.draft.requestContext, "Explain this")
        XCTAssertEqual(uni.model.draft.question, "")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        try await snapshot("palette-terminal", uni.content)
        uni.model.draft.question = "Existing task"
        uni.model.useSelectionAsQuestion()
        XCTAssertEqual(uni.model.draft.question, "Existing task")
        uni.model.draft.question = ""
        uni.model.editing = true
        uni.model.useSelectionAsQuestion()
        XCTAssertFalse(uni.model.editing)
        XCTAssertFalse(uni.model.draft.hasCapture)
        XCTAssertEqual(uni.model.draft.question, "Explain this")
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testAskWithOrWithoutSelectionAndFromSearchNeverSends() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.onOpenWorkspace = { _, _ in XCTFail("Opening Ask cannot launch a session") }
        popup.invokeAsk(origin: "Slack") { "Selected message" }
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertEqual(uni.model.draft.context, "Selected message")
        popup.invokeShortcut()
        XCTAssertFalse(popup.panel.contentView === uni.content)
        popup.updateQuery("Android rollout")
        popup.invokeAsk { XCTFail("Search already has focus"); return nil }
        XCTAssertEqual(uni.model.draft.question, "Android rollout")
        XCTAssertFalse(uni.model.draft.hasCapture)
        popup.hide(restoreFocus: false)
        popup.invokeAsk { nil }
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(popup.panel.contentView === uni.content)
        XCTAssertFalse(uni.model.draft.ready)
        XCTAssertNotNil(uni.model.draft.missedSelectionIn)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testAskDuringPendingMouseSelectionWaitsAndNeverSubmits() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.invokePalette(origin: "Slack") {
            try? await Task.sleep(for: .milliseconds(45))
            return "PAY-123"
        }
        XCTAssertTrue(popup.panel.isVisible)
        popup.updateQuery("Check this")
        popup.invokeAsk()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(uni.model.draft.question, "Check this")
        XCTAssertEqual(uni.model.draft.context, "PAY-123")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        popup.hide(restoreFocus: false)
        popup.invokeAsk(origin: "Slack") { nil }
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(uni.model.draft.missedSelectionIn, "Slack")
        XCTAssertFalse(uni.model.draft.hasCapture)
        uni.model.access = true
        try await snapshot("palette-missed", uni.content)
    }

    @MainActor func testExternalSearchReadsOnlyOnAskAndKeepsTheQuestion() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        let external = try XCTUnwrap(NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        })
        var reads = 0
        popup.readExternalSelection = { source in
            reads += 1
            XCTAssertEqual(source.processIdentifier, external.processIdentifier)
            try? await Task.sleep(for: .milliseconds(20))
            return SelectionResult(text: "Highlighted passage")
        }
        popup.invokeShortcut(from: external)
        popup.updateQuery("topic: rollout")
        await Task.yield()
        XCTAssertEqual(reads, 0)
        popup.invokeAsk()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(uni.model.draft.question, "rollout")
        XCTAssertEqual(uni.model.draft.requestContext, "Highlighted passage")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        popup.hide(restoreFocus: false)
        popup.invokeShortcut(from: external)
        popup.invokeAsk()
        await Task.yield()
        popup.hide(restoreFocus: false)
        popup.invokeShortcut(from: nil)
        popup.updateQuery("New draft")
        popup.invokeAsk()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(uni.model.draft.question, "New draft")
        XCTAssertFalse(uni.model.draft.hasCapture)
    }

    @MainActor func testDocsOfferIsScopedToCurrentAskAndNeverSentBySearch() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        let target = GoogleDocsTarget(pid: 2_000_000, document: try XCTUnwrap(URL(string: "https://docs.google.com/document/d/fixture/edit")))
        popup.readExternalSelection = { _ in SelectionResult(docs: target) }
        popup.invokePalette(origin: "Chrome")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(uni.model.onDocsCopy)
        popup.updateQuery("Summarize")
        popup.invokeAsk()
        XCTAssertEqual(uni.model.draft.question, "Summarize")
        XCTAssertEqual(uni.model.draft.missedSelectionIn, "Google Docs")
        XCTAssertNotNil(uni.model.onDocsCopy)
        XCTAssertFalse(uni.model.draft.hasCapture)
        XCTAssertTrue(uni.model.jobs.isEmpty)
        uni.model.access = true
        try await snapshot("palette-docs", uni.content)
        popup.hide(restoreFocus: false)
        XCTAssertNil(uni.model.onDocsCopy)
    }

    @MainActor func testSearchCancelsPendingAskInsteadOfLaunchingASession() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.onOpenWorkspace = { _, _ in XCTFail("Unexpected new session") }
        popup.invokeAsk {
            try? await Task.sleep(for: .milliseconds(50))
            return "Stale selection"
        }
        await Task.yield()
        popup.invokeShortcut()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertFalse(popup.panel.contentView === uni.content)
        XCTAssertFalse(uni.model.draft.hasCapture)
    }

    @MainActor private func mouse(_ type: NSEvent.EventType, in window: NSWindow, at point: NSPoint,
                                  flags: NSEvent.ModifierFlags = []) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApp.sendEvent(event)
    }

    @MainActor func testFloatingClickDismissesOnDownWithoutReopeningOnRelease() async throws {
        let (popup, uni, _) = try fixture()
        let launcher = TerminalSessionPopup()
        let dismissal = TransientUIDismissal(popup: popup, menu: NSMenu())
        defer { dismissal.stop(); launcher.hide(); popup.hide(restoreFocus: false); uni.stop() }
        popup.onOpenWorkspace = { _, _ in XCTFail("A click cannot start a dated session") }
        var actions = 0
        launcher.onPalette = {
            actions += 1
            if !dismissal.consumeLauncherDismissal() { popup.invokePalette { nil } }
        }
        launcher.configureFloating(enabled: true, allSpaces: true)
        let buttons = try XCTUnwrap(launcher.panel.contentView).subviews.compactMap { $0 as? NSButton }
        let icon = try XCTUnwrap(buttons.first { $0.image != nil })
        let point = icon.convert(NSPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
        popup.show()
        try mouse(.leftMouseDown, in: launcher.panel, at: point)
        XCTAssertFalse(popup.panel.isVisible)
        try mouse(.leftMouseUp, in: launcher.panel, at: point)
        XCTAssertEqual(actions, 1)
        XCTAssertFalse(popup.isPresentingPalette)
        try mouse(.leftMouseDown, in: launcher.panel, at: point)
        try mouse(.leftMouseUp, in: launcher.panel, at: point)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(actions, 2)
        XCTAssertTrue(popup.panel.isVisible)
    }

    // Let the real event monitors run without entering AppKit's modal menu tracking.
    private final class MenuTarget: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
    }

    @MainActor func testStatusPressAfterResignOnlyClosesAndNextIndependentClickOpens() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        var clicks = StatusItemClicks()
        let icon = NSRect(x: 200, y: 1, width: 28, height: 24)
        let point = NSPoint(x: 214, y: 10)
        popup.onAutoDismiss = { clicks.noteDismissal(at: point, in: icon, time: 8.0, source: .current) }
        popup.show()
        popup.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: popup.panel))
        XCTAssertFalse(popup.isPresentingPalette)
        XCTAssertEqual(clicks.press(at: point, time: 8.01, context: false, interval: 0.4), .close(.current))
        XCTAssertEqual(clicks.press(at: point, time: 9, context: false, interval: 0.4), .toggle)
        XCTAssertEqual(clicks.press(at: point, time: 9.2, context: false, interval: 0.4), .firstSession)
        XCTAssertEqual(clicks.press(at: point, time: 9.3, context: false, interval: 0.4), .toggle)
        XCTAssertEqual(clicks.press(at: point, time: 9.4, context: true, interval: 0.4), .menu)
        clicks.noteDismissal(at: .zero, in: icon, time: 10)
        XCTAssertEqual(clicks.press(at: point, time: 10.1, context: false, interval: 0.4), .toggle)
        clicks.noteDismissal(at: point, in: icon, time: 11)
        XCTAssertEqual(clicks.press(at: point, time: 14, context: false, interval: 0.4), .toggle)
        clicks.noteDismissal(at: point, in: icon, time: 14.1)
        XCTAssertEqual(clicks.press(at: point, time: 14.2, context: false, interval: 0.4), .firstSession)
    }

    @MainActor func testMenuLevelClickConsumesOnlyPlainLeftPressEvenAfterResigningKey() throws {
        let (popup, uni, _) = try fixture()
        let dismissal = TransientUIDismissal(popup: popup, menu: NSMenu())
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = MenuTarget()
        window.level = .popUpMenu
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { dismissal.stop(); window.orderOut(nil); popup.hide(restoreFocus: false); uni.stop() }
        let point = NSPoint(x: 20, y: 20)
        popup.show()
        try mouse(.leftMouseDown, in: window, at: point)
        popup.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: popup.panel))
        try mouse(.leftMouseUp, in: window, at: point)
        XCTAssertTrue(dismissal.consumeLauncherDismissal())
        XCTAssertFalse(dismissal.consumeLauncherDismissal())
        XCTAssertFalse(popup.isPresentingPalette)
        popup.show()
        try mouse(.leftMouseDown, in: window, at: point, flags: .control)
        try mouse(.leftMouseUp, in: window, at: point, flags: .control)
        XCTAssertFalse(dismissal.consumeLauncherDismissal())
        try mouse(.rightMouseDown, in: window, at: point)
        try mouse(.rightMouseUp, in: window, at: point)
        XCTAssertFalse(dismissal.consumeLauncherDismissal())
    }

    @MainActor func testSuspendingToAddRegionKeepsTextUntilDismissed() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        uni.compose("", selection: "Prior selection", origin: "Slack")
        uni.didHide()
        uni.onSuspendForCapture()
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertEqual(uni.model.draft.context, "Prior selection")
        uni.model.presented()
        popup.hide(restoreFocus: false)
        XCTAssertFalse(uni.model.draft.hasCapture)
    }

    @MainActor func testAskPreferencesUseExistingSettingsWindow() async throws {
        let (_, uni, _) = try fixture()
        let prefs = Preferences(settings: Settings(), engine: Engine(environment: { [:] }))
        defer { prefs.window.orderOut(nil); uni.stop() }
        prefs.installAsk(uni.settingsContent)
        prefs.select(.ask)
        let content = try XCTUnwrap(prefs.window.contentView)
        XCTAssertEqual(prefs.selectedPage, .ask)
        XCTAssertTrue(uni.settingsContent.window === prefs.window)
        XCTAssertGreaterThan(uni.settingsContent.bounds.width, 360)
        try await snapshot("palette-settings", content)
        prefs.select(.picker)
        XCTAssertNil(uni.settingsContent.window)
    }

    @MainActor func testHiddenBrowseFiltersDoNotHideOtherProvidersInCompactSearch() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        var settings = popup.settings
        settings.providerFilter = .claude
        settings.folders = true
        popup.apply(settings)
        popup.show()
        popup.updateQuery("timeouts recover")
        let table = NSTableView()
        XCTAssertEqual(popup.numberOfRows(in: table), 2)
        popup.toggleBrowse()
        XCTAssertEqual(popup.numberOfRows(in: table), 0)
        popup.toggleBrowse()
        XCTAssertEqual(popup.numberOfRows(in: table), 2)
        XCTAssertEqual(popup.settings.providerFilter, .claude)
        popup.hide(restoreFocus: false)
        popup.show(browse: true)
        popup.updateQuery("timeouts recover")
        XCTAssertEqual(popup.numberOfRows(in: table), 0)
    }

    @MainActor func testCompactSearchOpensFilesAlongsideTopicsAndChats() async throws {
        let library = TopicLibrary(environment: ["HOME": dir.path])
        let topic = try library.create("Rollout")
        let topicPath = URL(fileURLWithPath: topic.folder).standardizedFileURL.path
        let name = "Rollout checklist.md"
        let report = SessionArtifact(url: URL(fileURLWithPath: "/Projects/Mobile/" + name),
                                     relativePath: name, modifiedAt: Date().addingTimeInterval(-3600))
        let second = SessionArtifact(url: URL(fileURLWithPath: "/Projects/Release/Rollout notes.html"),
                                     relativePath: "Rollout notes.html", modifiedAt: Date().addingTimeInterval(-7200))
        var roots = [String](), opened = [URL]()
        let browser = ArtifactBrowser(sharedSearch: true, loader: { folder, done in
            roots.append(folder)
            done(ArtifactSnapshot(files: folder == topicPath ? [report, second] : [report]))
        }, opener: { opened.append($0.url); return true })
        let (popup, uni, _) = try fixture(browser: browser, topics: library.load())
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        XCTAssertTrue(roots.isEmpty)
        popup.updateQuery("rollout")
        XCTAssertEqual(popup.selectedTopic, topic)
        for _ in 0..<90 where browser.searchingFiles { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(Set(roots), [topicPath, dir.standardizedFileURL.path])
        XCTAssertEqual(browser.files.count, 2)
        XCTAssertEqual(popup.selectedTopic, topic)
        XCTAssertEqual(popup.numberOfRows(in: NSTableView()), 7)
        try await snapshot("palette-global", XCTUnwrap(popup.panel.contentView))
        try key(125, "", popup)
        XCTAssertEqual(popup.selectedArtifact?.url, report.url)
        try key(125, "", popup)
        XCTAssertEqual(popup.selectedArtifact?.url, second.url)
        try key(125, "", popup)
        XCTAssertEqual(popup.selected?.title, "Android rollout")
        try key(126, "", popup)
        try key(36, "\r", popup)
        XCTAssertEqual(opened, [second.url])
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testCompactFilesIgnoreStaleResultsAndKeepChatSelection() async throws {
        var requests = [(ArtifactSnapshot) -> Void]()
        let file = SessionArtifact(url: URL(fileURLWithPath: "/Projects/Android rollout.html"),
                                   relativePath: "Android rollout.html", modifiedAt: Date())
        let browser = ArtifactBrowser(loader: { _, done in requests.append(done) },
                                      opener: { _ in XCTFail("No file should open"); return false })
        let (popup, uni, _) = try fixture(browser: browser)
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        popup.updateQuery("rollout")
        let original = try XCTUnwrap(popup.selected)
        for _ in 0..<90 where requests.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
        let finish = try XCTUnwrap(requests.first)
        finish(ArtifactSnapshot(files: [file]))
        XCTAssertEqual(popup.selected?.key, original.key)
        try key(126, "", popup)
        XCTAssertEqual(popup.selectedArtifact?.url, file.url)
        try key(3, "f", popup, flags: .command)
        popup.updateQuery("new question with no results")
        XCTAssertNil(popup.selectedArtifact)
        XCTAssertEqual(popup.numberOfRows(in: NSTableView()), 0)
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.draft.question, "new question with no results")
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testCompactFileOnlySearchAndPreviewReturnsFocusToVisibleTable() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("inventory.md")
        try "Inventory".write(to: url, atomically: true, encoding: .utf8)
        let file = SessionArtifact(url: url, relativePath: "inventory.md", modifiedAt: Date())
        let browser = ArtifactBrowser(loader: { _, done in done(ArtifactSnapshot(files: [file])) }, opener: { _ in false })
        let (popup, uni, _) = try fixture(browser: browser)
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        popup.updateQuery("inventory")
        for _ in 0..<90 where browser.searchingFiles { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(popup.selectedArtifact?.url, url)
        try key(125, "", popup)
        let list = try XCTUnwrap(popup.panel.firstResponder as? NSTableView)
        try key(49, " ", popup)
        XCTAssertFalse(popup.panel.firstResponder === list)
        try key(53, "\u{1B}", popup)
        XCTAssertTrue(popup.panel.firstResponder === list)
        XCTAssertEqual(popup.selectedArtifact?.url, url)
        try key(36, "\r", popup)
        XCTAssertTrue(popup.panel.isVisible, "A missing report must leave the search open")
        popup.updateQuery("")
        XCTAssertNil(popup.selectedArtifact)
        XCTAssertFalse(browser.searchingFiles)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    func testNamesOutrankFolderOnlyMatchesAndEveryHitIsReachable() {
        let paths = ["/Atlas/notes.txt", "/Atlas/todos.md", "/Atlas/links.md", "/Research/atlas.html"]
        let files = paths.enumerated().map { index, path in
            SessionArtifact(url: URL(fileURLWithPath: path), relativePath: path, modifiedAt: Date(timeIntervalSince1970: 100 - Double(index)))
        }
        let chats = [PaletteRow(label: "Conversations"), PaletteRow(session: Session(id: "1", cwd: "/tmp"))]
        let rows = PaletteRow.searchResults(chats, query: "atlas", topics: [], files: files)
        XCTAssertEqual(rows.compactMap(\.artifact).first?.name, "atlas.html")
        XCTAssertEqual(Set(rows.compactMap(\.key)).count, paths.count + 1)
        XCTAssertEqual(rows.compactMap(\.artifact).count, paths.count)
    }

    @MainActor func testSimpleEditStaysInAllAndAsksWithoutStartingATerminal() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        let table = NSTableView()
        popup.show()
        let count = popup.numberOfRows(in: table)
        uni.model.native = { request in
            XCTAssertFalse(request.durable)
            return UniResponse(answer: Answer(summary: "Unique traceability result"), sessionID: nil,
                               usage: UniUsage(milliseconds: 3))
        }
        uni.compose("fix typos")
        let id = uni.model.current
        uni.model.submit()
        await uni.model.jobs[id]?.value
        try key(40, "k", popup, flags: .command)
        XCTAssertEqual(popup.numberOfRows(in: table), count)
        popup.selectScope(.chats)
        XCTAssertEqual(popup.numberOfRows(in: table), count + 1)
        popup.selectScope(.asks)
        XCTAssertEqual(popup.numberOfRows(in: table), 4)
        popup.selectScope(.all)
        XCTAssertEqual(popup.numberOfRows(in: table), count)
        popup.hide(restoreFocus: false)
        popup.show()
        XCTAssertEqual(popup.numberOfRows(in: table), count)
        popup.selectScope(.all)
        popup.updateQuery("traceability")
        XCTAssertEqual(popup.numberOfRows(in: table), 2)
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.current, id)
        XCTAssertEqual(uni.model.thread?.retention, .quick)
    }

    @MainActor func testAsksIncludesQuickAndSavedOnceAndSearchesOnlyAskHistory() async throws {
        let (popup, uni, saved) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        let table = NSTableView()
        popup.show()
        popup.selectScope(.asks)
        XCTAssertEqual(popup.paletteQuery, PaletteQuery("", filter: .asks))
        XCTAssertEqual(popup.numberOfRows(in: table), 3, "One heading, one quick Ask, one saved Ask")
        try await snapshot("palette-asks", XCTUnwrap(popup.panel.contentView))
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.thread?.retention, .quick)
        try key(40, "k", popup, flags: .command)
        XCTAssertEqual(popup.paletteQuery.scope, .asks)

        popup.updateQuery("  Ask: timeouts recover  ")
        XCTAssertEqual(popup.selected?.key, saved.nativeKey)
        XCTAssertEqual(popup.numberOfRows(in: table), 2)
        try key(36, "\r", popup)
        XCTAssertEqual(uni.model.current, saved.id)
        XCTAssertEqual(uni.model.query, "timeouts recover")
        try key(40, "k", popup, flags: .command)
        popup.updateQuery("ask: reimbursement")
        XCTAssertEqual(popup.numberOfRows(in: table), 2)

        // Switching filters with unchanged words must not reuse a Chats-only hit.
        popup.updateQuery("chat: release notes")
        XCTAssertEqual(popup.selected?.id, "one")
        popup.selectScope(.asks)
        XCTAssertEqual(popup.numberOfRows(in: table), 0)
        XCTAssertNil(popup.selected)
        try key(36, "\r", popup)
        XCTAssertFalse(uni.model.isVisible)
        popup.selectScope(.chats)
        XCTAssertEqual(popup.selected?.id, "one")
        popup.updateQuery("ask: draft new reply")
        popup.invokeAsk()
        XCTAssertEqual(uni.model.draft.question, "draft new reply")
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testPaletteActivityMatchesWorkspaceAndSeparatesUnseenResultsFromAction() throws {
        _ = NSApplication.shared
        func row(_ status: String, running: Bool = false, unread: Bool = false, failed: Bool = false) -> PaletteRow {
            var session = Session(id: UUID().uuidString, cwd: "/tmp", title: "Test")
            session.status = status
            let entry = PaletteEntry(id: UUID(), title: "Ask", snippet: "", date: Date(), nativeKey: session.key,
                                     running: running, unread: unread, failed: failed)
            return PaletteRow(session: session, entry: entry)
        }
        let ready = row("ready"), busy = row("running"), unseen = row("ready", unread: true)
        let failed = row("idle", unread: true, failed: true)
        let cases: [(PaletteRow, Bool, NSColor, String)] = [
            (ready, false, .systemGreen, "Ready"),
            (busy, true, .systemYellow, "Working"),
            (row("ready", running: true, unread: true), false, .systemYellow, "Working"),
            (unseen, false, .systemPurple, "Finished while away"),
            (ready, true, .systemPurple, "Finished while away"),
            (failed, false, .systemPurple, "Ask needs attention"),
            (row("waiting_input"), false, .systemPurple, "Waiting for input"),
            (row("unknown"), false, .secondaryLabelColor, "Open · Status unavailable")
        ]
        for (row, finished, color, label) in cases {
            let cell = PaletteCell(row, finished: finished, open: true)
            let stack = try XCTUnwrap(cell.subviews.first as? NSStackView)
            let icon = try XCTUnwrap(stack.arrangedSubviews.first as? NSImageView)
            XCTAssertEqual(icon.contentTintColor, color, label)
            XCTAssertEqual(icon.toolTip, label)
            XCTAssertTrue(cell.accessibilityLabel()?.contains(label) == true)
        }
        let items = [busy, unseen, failed]
        let all = PaletteRow.combined([], sessions: items.compactMap(\.session), entries: items.compactMap(\.entry),
                                      recent: true, searching: false, finished: [try XCTUnwrap(busy.session?.key)])
        XCTAssertEqual(all.filter { !$0.selectable }.map(\.label), ["Needs attention", "Finished while away", "Recent"])
        XCTAssertEqual(all.compactMap(\.key), [failed.key, unseen.key, busy.key].compactMap { $0 })
    }

    @MainActor func testEscapeClosesSearchInOnePressEvenWithTextOrFilters() throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        for query in ["", "rollout", "chat: rollout", "topic: mobile"] {
            popup.show()
            XCTAssertEqual(popup.paletteQuery, PaletteQuery(""))
            popup.updateQuery(query)
            try key(53, "\u{1B}", popup)
            XCTAssertFalse(popup.panel.isVisible, query)
        }
        popup.show(browse: true)
        popup.updateQuery("rollout")
        try key(53, "\u{1B}", popup)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    @MainActor func testSearchScopesPreserveTextAndDoNotSendPrefixesToAsk() async throws {
        let library = TopicLibrary(environment: ["HOME": dir.path])
        let topic = try library.create("Rollout")
        let browser = ArtifactBrowser(sharedSearch: true, loader: { _, done in done(ArtifactSnapshot(files: [])) })
        let (popup, uni, _) = try fixture(browser: browser, topics: library.load())
        defer { popup.hide(restoreFocus: false); uni.stop() }
        // A scope-only test must not depend on the app in front of XCTest.
        popup.invokeShortcut(from: nil)
        popup.updateQuery("  TOPIC: rollout ")
        XCTAssertEqual(popup.selectedTopic, topic)
        XCTAssertNil(popup.selected)
        XCTAssertFalse(browser.searchingFiles)
        popup.selectScope(.all)
        XCTAssertEqual(popup.paletteQuery, PaletteQuery("rollout"))
        XCTAssertEqual(popup.selectedTopic, topic)
        popup.selectScope(.chats)
        XCTAssertEqual(popup.selected?.title, "Android rollout")
        XCTAssertFalse(browser.searchingFiles)
        XCTAssertEqual(popup.paletteQuery.scope, .chats)
        popup.updateQuery("")
        XCTAssertEqual(popup.paletteQuery.scope, .all)
        popup.updateQuery("chat:")
        XCTAssertNil(popup.selectedTopic)
        XCTAssertFalse(browser.searchingFiles)
        popup.updateQuery("file: rollout")
        XCTAssertNil(popup.selected)
        XCTAssertNil(popup.selectedTopic)
        try key(36, "\r", popup)
        XCTAssertTrue(uni.model.draft.question.isEmpty)
        popup.invokeAsk { XCTFail("Search must not read the selection"); return nil }
        XCTAssertEqual(uni.model.draft.question, "rollout")
        XCTAssertTrue(uni.model.jobs.isEmpty)
        XCTAssertEqual(PaletteQuery("https://example.test/a").scope, .all)
        XCTAssertEqual(PaletteQuery("file: x", compact: false).text, "file: x")
    }

    @MainActor func testContentOnlyHitIsRemovedWhenSearchIsDisabled() async throws {
        let root = dir.appendingPathComponent("Research")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Release decision.md")
        try "Pause the rollout while we watch the payment timeout rate for an hour.".write(to: file, atomically: true, encoding: .utf8)
        let doc = SessionArtifact(url: file, relativePath: "Research/" + file.lastPathComponent, modifiedAt: Date())
        let browser = ArtifactBrowser(sharedSearch: true, loader: { _, done in done(ArtifactSnapshot(files: [doc])) })
        browser.searchFileContents = { true }
        let (popup, uni, _) = try fixture(browser: browser)
        defer { popup.hide(restoreFocus: false); uni.stop() }
        popup.show()
        popup.updateQuery("file: payment timeout")
        for _ in 0..<120 where browser.searchingFiles { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(popup.selectedArtifact?.url, file)
        XCTAssertTrue(browser.contentMatches[file.path]?.contains("payment timeout") == true)
        try await snapshot("palette-contents", XCTUnwrap(popup.panel.contentView))
        browser.searchFileContents = { false }
        popup.resetContentSearch()
        XCTAssertTrue(browser.contentMatches.isEmpty)
        XCTAssertNil(popup.selectedArtifact)
        for _ in 0..<120 where browser.searchingFiles { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertNil(popup.selectedArtifact)
        popup.updateQuery("file:")
        for _ in 0..<120 where browser.searchingFiles { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(popup.selectedArtifact?.url, file)
        popup.toggleBrowse()
        XCTAssertEqual(popup.paletteQuery, PaletteQuery(""))
    }

    func testExactChatPrecedesPartialNamesAndExcerptsAreShownForBodyMatches() {
        let exact = Session(id: "exact", cwd: "/tmp", title: "Rollout")
        let other = Session(id: "secondary", cwd: "/tmp", title: "Rollout timeline")
        let doc = SessionArtifact(url: URL(fileURLWithPath: "/tmp/decision.md"), relativePath: "decision.md", modifiedAt: Date())
        let rows = PaletteRow.searchResults([PaletteRow(session: other), PaletteRow(session: exact)],
                                            query: "rollout", topics: [], files: [doc],
                                            contentMatches: [doc.url.path: "Delay rollout for a day"])
        XCTAssertEqual(rows.compactMap(\.key).first, exact.key)
        XCTAssertEqual(rows.last?.excerpt, "Delay rollout for a day")
    }

    @MainActor func testLargeHistoryOnlyPublishesTheLatestQuery() async throws {
        let (popup, uni, _) = try fixture()
        defer { popup.hide(restoreFocus: false); uni.stop() }
        let search = PaletteHistorySearch()
        let sessions = (0..<120).map { Session(id: String($0), cwd: "/tmp", title: "Record \($0)") }
        let first = search.search("record", sessions: sessions, providers: [.codex, .claude], topic: nil,
                                  snapshot: uni.paletteHistory()) { XCTFail("Stale search published") }
        XCTAssertTrue(first.native.isEmpty)
        XCTAssertTrue(search.searching)
        var published = false
        _ = search.search("Record 103", sessions: sessions, providers: [.codex, .claude], topic: nil,
                          snapshot: uni.paletteHistory()) { published = true }
        for _ in 0..<80 where !published { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(published)
        let final = search.search("Record 103", sessions: sessions, providers: [.codex, .claude], topic: nil,
                                  snapshot: uni.paletteHistory()) { XCTFail("Repeated search should use its cached result") }
        XCTAssertFalse(search.searching)
        XCTAssertEqual(final.native.compactMap { $0.session?.id }, ["103"])
        search.invalidate()
        XCTAssertFalse(search.searching)
    }

    @MainActor func testHeaderSeparatesDocumentFromActiveSession() async throws {
        _ = NSApplication.shared
        let header = WorkspaceHeader()
        header.topic.title = "Mobile"
        header.artifact.title = "Rollout checklist.md"
        header.updateBrowser(section: nil, topicPath: nil, topicHelp: "", document: URL(fileURLWithPath: "/Rollout checklist.md"), visible: true)
        header.updateSession(title: "Android rollout", status: .init(status: "idle", finished: false), open: false, starting: false, canHide: true)
        let dock = WorkspaceTitleButton(image: BrandIcon.image(size: 26), target: nil, action: nil)
        dock.widthAnchor.constraint(equalToConstant: 32).isActive = true
        dock.heightAnchor.constraint(equalToConstant: 26).isActive = true
        header.addArrangedSubview(dock)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        let background = PickerSurface(frame: window.contentLayoutRect)
        background.wantsLayer = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = background
        header.frame = background.bounds
        background.addSubview(header)
        header.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(header.session.frame.minX, header.bounds.midX)
        XCTAssertEqual(header.topic.contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(header.artifact.contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(header.session.contentTintColor, .secondaryLabelColor)
        try await snapshot("palette-header", background)
        header.artifact.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        header.artifact.title = "Ask-Uni-workflows.html"
        header.updateBrowser(section: .files, topicPath: nil, topicHelp: "", document: URL(fileURLWithPath: "/Ask-Uni-workflows.html"), visible: true)
        header.updateSession(title: "Build screen-selection agent", status: .init(status: "idle", finished: false),
                             open: true, starting: false, canHide: true)
        XCTAssertEqual(header.artifact.contentTintColor, .labelColor)
        XCTAssertEqual(header.session.contentTintColor, .labelColor)
        XCTAssertEqual(header.topic.contentTintColor, .secondaryLabelColor)
        header.layoutSubtreeIfNeeded()
        try await snapshot("palette-header-open", background)
        let frame = header.artifact.frame
        func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        }
        header.artifact.mouseEntered(with: try pointer(.mouseEntered))
        try await snapshot("palette-header-hover", background)
        XCTAssertEqual(header.artifact.frame, frame)
        header.artifact.mouseExited(with: try pointer(.mouseExited))
        XCTAssertEqual(header.artifact.contentTintColor, .labelColor)
        window.appearance = NSAppearance(named: .aqua)
        header.updateSession(title: "Build screen-selection agent", status: .init(status: "working", finished: false),
                             open: false, starting: false, canHide: true)
        XCTAssertEqual(header.session.contentTintColor, .secondaryLabelColor)
        try await snapshot("palette-header-light", background)
    }
}
