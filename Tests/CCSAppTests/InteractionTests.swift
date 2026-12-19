import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class InteractionTests: XCTestCase {
    func testBorderlessButtonFeedbackPreservesSelectionAndLayout() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let button = PlainButton(title: "Topic", target: nil, action: nil)
        button.frame = window.contentLayoutRect
        window.contentView?.addSubview(button)
        let size = button.intrinsicContentSize
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        }
        XCTAssertFalse(button.isBordered)
        XCTAssertEqual(button.contentTintColor, .secondaryLabelColor)
        button.mouseEntered(with: try event(.mouseEntered))
        XCTAssertEqual(button.contentTintColor, .labelColor)
        button.highlight(true)
        XCTAssertLessThan(button.alphaValue, 1)
        button.highlight(false)
        XCTAssertEqual(button.alphaValue, 1)
        button.restingTint = .controlAccentColor
        XCTAssertNotEqual(button.contentTintColor, .controlAccentColor)
        XCTAssertEqual(button.intrinsicContentSize, size)
        button.mouseExited(with: try event(.mouseExited))
        XCTAssertEqual(button.contentTintColor, .controlAccentColor)
        button.isEnabled = false
        button.mouseEntered(with: try event(.mouseEntered))
        XCTAssertEqual(button.contentTintColor, .controlAccentColor)
    }

    private func target(_ session: Session) -> TerminalSwitchTarget {
        TerminalSwitchTarget(session: session, tab: TerminalTabSnapshot(output: "/dev/ttys001\n0\n0\n800\n600")!)
    }
    func testTopicSearchShowsFiledSessionsAcrossDatesAndRestoresQuery() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let topic = try library.create("Field notes")
        var old = Session(id: "filed", cwd: topic.folder, mtime: 1)
        old.topic = topic
        let recent = Session(id: "recent", cwd: "/tmp", mtime: Date().timeIntervalSince1970)
        let snapshot = HistorySnapshot(sessions: [recent, old], issues: [:], installedProviders: [.claude],
                                       topicCatalog: try library.load())
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(), loadHistory: { $0(.success(snapshot)) })
        popup.refresh()
        popup.updateQuery("Field")
        XCTAssertEqual(popup.selectedTopic, topic)
        popup.activateSelected(fresh: false)
        XCTAssertEqual(popup.selected?.id, old.id)
        popup.leaveTopic()
        XCTAssertEqual(popup.selectedTopic, topic)
        popup.updateQuery("")
        XCTAssertEqual(popup.selected?.id, recent.id)
    }

    func testArrowNavigationFromSearchThroughSessionsAndTopics() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let topic = try library.create("Atlas")
        let empty = try library.create("Empty topic")
        let catalog = try library.load()
        let stamp = Date().timeIntervalSince1970
        let recent = Session(id: "recent", cwd: "/tmp", mtime: stamp, title: "Work today")
        let filed = catalog.applying(to: Session(id: "filed", cwd: topic.folder, mtime: stamp - 1, title: "Work notes"))
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(), loadHistory: {
            $0(.success(HistorySnapshot(sessions: [recent, filed], issues: [:], installedProviders: [.claude], topicCatalog: catalog)))
        })
        popup.show(); defer { popup.hide(restoreFocus: false) }
        func arrow(_ code: UInt16, _ character: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: 0, windowNumber: popup.panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        let left = try arrow(123, "\u{f702}"), right = try arrow(124, "\u{f703}"), down = try arrow(125, "\u{f701}")
        let up = try arrow(126, "\u{f700}")
        popup.updateQuery("Work")
        XCTAssertFalse(popup.handle(left), "Left edits a nonempty search field")
        NSApp.sendEvent(down)
        let sessions = try XCTUnwrap(popup.panel.firstResponder as? NSTableView)
        XCTAssertEqual(popup.selected?.id, "filed")
        NSApp.sendEvent(left)
        XCTAssertFalse(popup.panel.firstResponder === sessions)
        NSApp.sendEvent(right)
        XCTAssertTrue(popup.panel.firstResponder === sessions)
        XCTAssertEqual(popup.selected?.id, "filed")
        popup.updateQuery("")
        NSApp.sendEvent(left)
        let sidebar = try XCTUnwrap(popup.panel.firstResponder as? NSTableView)
        XCTAssertFalse(sidebar === sessions)
        NSApp.sendEvent(down)
        XCTAssertEqual(sidebar.selectedRow, 1)
        XCTAssertTrue(popup.panel.firstResponder === sidebar)
        XCTAssertEqual(popup.selected?.id, "filed")
        XCTAssertEqual(popup.artifactBrowser.folder, topic.folder)
        popup.reload()
        XCTAssertEqual(sidebar.selectedRow, 1)
        NSApp.sendEvent(down)
        XCTAssertNil(popup.selected)
        XCTAssertEqual(popup.artifactBrowser.folder, empty.folder)
        XCTAssertTrue(popup.panel.firstResponder === sidebar)
        NSApp.sendEvent(up)
        NSApp.sendEvent(up)
        XCTAssertEqual(sidebar.selectedRow, 0)
        XCTAssertEqual(popup.selected?.id, "recent")
        NSApp.sendEvent(down)
        NSApp.sendEvent(right)
        XCTAssertTrue(popup.panel.firstResponder === sessions)
        popup.move(-1)
        XCTAssertEqual(popup.selected?.id, "filed")
    }

    func testPickerFilingAndUniBrowseAndUndoUseSameSession() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path, "PATH": "/usr/bin"]
        let library = TopicLibrary(environment: env)
        let project = home.appendingPathComponent("projects/one")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let suggested = try library.create("Suggested place")
        let notes = URL(fileURLWithPath: suggested.folder).appendingPathComponent("notes.md")
        try Data().write(to: notes)
        let transcript = project.appendingPathComponent("fixture.jsonl")
        var session = Session(id: "fixture", cwd: home.path, mtime: Date().timeIntervalSince1970, title: "Test conversation")
        session.transcriptURL = transcript
        let records: [[String: Any]] = [
            ["type": "user", "cwd": home.path, "message": ["content": "Test conversation"]],
            ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Write", "id": "write",
                                                            "input": ["file_path": notes.path]]]]],
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "write"]]]]
        ]
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try lines.joined(separator: "\n").write(to: transcript, atomically: true, encoding: .utf8)
        let engine = Engine(environment: { env }, makeService: { _ in
            SessionService(index: SessionIndex(projects: project.deletingLastPathComponent(), cache: home.appendingPathComponent("index")),
                           runner: { _, _, _, _ in CommandResult(out: "[]") }, codex: CodexProvider(environment: env, enabled: false), environment: env)
        })
        let popup = Popup(engine: engine, settings: Settings(), loadHistory: { done in
            done(Result { let catalog = try library.load()
                return HistorySnapshot(sessions: [catalog.applying(to: session)], issues: [:], installedProviders: [.claude], topicCatalog: catalog) })
        })
        func descendant<T: NSView>(_ view: NSView, _ type: T.Type, where accept: (T) -> Bool = { _ in true }) -> T? {
            if let match = view as? T, accept(match) { return match }
            for child in view.subviews { if let match = descendant(child, type, where: accept) { return match } }
            return nil
        }
        popup.show(); defer { popup.hide(restoreFocus: false) }; popup.updateQuery("Test conversation")
        let filed = expectation(description: "picker filed")
        popup.onTopicChange = { _, _ in filed.fulfill() }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: popup.panel.windowNumber, context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
        let column = try XCTUnwrap(descendant(popup.panel.contentView!, PickerTopics.self))
        XCTAssertTrue(popup.handle(event)); XCTAssertNotNil(popup.chooser)
        XCTAssertFalse(column.filing)
        popup.leaveTopic(); XCTAssertNil(popup.chooser)
        popup.panel.contentView?.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendant(popup.panel.contentView!, NSTableView.self, where: { $0.tableColumns.first?.identifier.rawValue == "session" }))
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
        let tag = try XCTUnwrap(descendant(cell, NSButton.self, where: { $0.toolTip == "File in topic (⌘T)" }))
        tag.performClick(nil)
        let chooser = try XCTUnwrap(popup.chooser)
        popup.refresh()
        XCTAssertTrue(chooser === popup.chooser)
        chooser.field.stringValue = "Fixture topic"; chooser.reload()
        XCTAssertEqual(chooser.list.selected, .create("Fixture topic"))
        XCTAssertEqual(popup.selected?.key, session.key)
        chooser.list.pickSelected()
        wait(for: [filed], timeout: 5)
        let catalog = try library.load(), topic = try XCTUnwrap(catalog.topic(for: session))
        XCTAssertEqual(popup.selected?.key, session.key)
        XCTAssertEqual(popup.selected?.topic, topic)

        try XCTUnwrap(descendant(try XCTUnwrap(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true)),
            NSButton.self, where: { $0.toolTip == "Manage topic · Fixture topic" })).performClick(nil)
        XCTAssertEqual(popup.chooser?.list.selected, .remove("Remove from topic"))
        popup.leaveTopic()

        let uni = TerminalSessionPopup()
        defer { uni.hide() }
        uni.filing.engine = engine
        uni.show(session, tab: target(session).tab); uni.expand()
        uni.reflectTopic(session, catalog: catalog)
        var browsed: SessionTopic?
        uni.filing.onBrowse = { browsed = $0 }
        let button = uni.filing
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            uni.panel.frame.size == uni.filePopover.contentSize
        }, object: nil)
        wait(for: [expanded], timeout: 3)
        uni.panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.title, topic.name)
        XCTAssertGreaterThan(button.bounds.width, 36)
        XCTAssertGreaterThanOrEqual(button.bounds.height, 30)
        let parent = try XCTUnwrap(button.superview)
        XCTAssertTrue(parent.hitTest(parent.convert(NSPoint(x: button.frame.minX + 6, y: button.frame.midY), to: parent.superview)) === button)
        func screenFrame() -> NSRect { uni.panel.convertToScreen(button.convert(button.bounds, to: nil)) }
        let frame = screenFrame()
        button.performClick(nil)
        let actions = try XCTUnwrap(button.chooser)
        XCTAssertEqual(actions.list.selected, .topic(topic, detail: "Open topic"))
        actions.list.pickSelected()
        XCTAssertEqual(browsed, topic)
        let undone = expectation(description: "Uni undid filing")
        uni.filing.onChange = { _, _ in undone.fulfill() }
        button.performClick(nil)
        let removal = try XCTUnwrap(button.chooser)
        removal.list.move(1)
        XCTAssertEqual(removal.list.selected, .remove("Remove from topic"))
        removal.list.pickSelected()
        wait(for: [undone], timeout: 5)
        XCTAssertNil(try library.load().topic(for: session))
        XCTAssertEqual(button.title, "")
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertNotNil(button.image)
        uni.panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(screenFrame().maxX, frame.maxX)
        XCTAssertEqual(screenFrame().midY, frame.midY)
        XCTAssertGreaterThanOrEqual(button.bounds.width, 36)
        XCTAssertLessThan(button.bounds.width, frame.width)
        button.performClick(nil)
        XCTAssertFalse(try XCTUnwrap(button.chooser).field.isHidden)
        XCTAssertNil(try library.load().topic(for: session))
        uni.hide()
        popup.show(); popup.refresh()
        func suggestionButton() -> NSButton? {
            guard table.selectedRow >= 0, let cell = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true) else { return nil }
            return descendant(cell, NSButton.self, where: { $0.title == "File in " + suggested.name })
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in suggestionButton() != nil }, object: nil)
        wait(for: [ready], timeout: 5)
        let accepted = expectation(description: "one-click suggestion filed")
        popup.onTopicChange = { _, _ in accepted.fulfill() }
        try XCTUnwrap(suggestionButton()).performClick(nil)
        wait(for: [accepted], timeout: 5)
        XCTAssertEqual(try library.load().topic(for: session), suggested)
        let reversed = expectation(description: "footer undo applied")
        popup.onTopicChange = { _, _ in reversed.fulfill() }
        try XCTUnwrap(descendant(popup.panel.contentView!, NSButton.self, where: { !$0.isHidden && $0.title == "Undo" })).performClick(nil)
        wait(for: [reversed], timeout: 5)
        XCTAssertNil(try library.load().topic(for: session))

    }

    func testTopicSuggestionRequiresAUniqueFolderBoundary() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let first = try library.create("Atlas"), second = try library.create("Atlas Research")
        let catalog = try library.load()
        try Data().write(to: URL(fileURLWithPath: second.folder + "/notes.md"))
        let matched = ReportReference(path: second.folder + "/notes.md", action: .edited)
        XCTAssertEqual(catalog.suggestedTopic(for: [matched]), second)
        XCTAssertNil(catalog.suggestedTopic(for: [.init(path: matched.path, action: .mentioned),
                                                   .init(path: matched.path, action: .read),
                                                   .init(path: first.brief.path, action: .edited)]))
        XCTAssertEqual(catalog.suggestedTopic(for: [matched, .init(path: first.brief.path, action: .read)]), second)
        let other = URL(fileURLWithPath: first.folder).appendingPathComponent("plan.md")
        try Data().write(to: other)
        XCTAssertNil(catalog.suggestedTopic(for: [matched, .init(path: other.path, action: .created)]))
        let sibling = URL(fileURLWithPath: first.folder + "-backup")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let outside = sibling.appendingPathComponent("notes.md")
        try Data().write(to: outside)
        XCTAssertNil(catalog.suggestedTopic(for: [.init(path: outside.path, action: .wrote)]))
    }

    func testClosedTerminalLosesGreenStatusAndOldLoadedHistoryRespectsDateRange() throws {
        _ = NSApplication.shared
        var session = Session(id: "loaded", cwd: "/tmp", mtime: Date().timeIntervalSince1970, provider: .codex)
        session.status = "idle"
        var snapshot = HistorySnapshot(sessions: [session], issues: [:], installedProviders: [.codex], terminalTargets: [session.key: target(session)])
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(), loadHistory: { $0(.success(snapshot)) })
        func icon<T: NSView>(_ type: T.Type) throws -> T {
            let cell = try XCTUnwrap(popup.tableView(NSTableView(), viewFor: nil, row: 0))
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? T }.first)
        }
        popup.refresh()
        XCTAssertEqual(try icon(StatusDot.self).color, .systemGreen)
        var working = session; working.status = "active"
        snapshot = HistorySnapshot(sessions: [working], issues: [:], installedProviders: [.codex], terminalTargets: [session.key: target(session)])
        popup.refresh()
        XCTAssertEqual(try icon(StatusDot.self).color, .systemYellow, "An open working session must not keep its idle green indicator")
        snapshot.terminalInventoryComplete = false
        popup.refresh()
        XCTAssertEqual(try icon(StatusDot.self).color, .systemYellow, "A partial scan still confirms a matched tab")
        snapshot.terminalTargets = [:]
        popup.refresh()
        XCTAssertEqual(try icon(NSImageView.self).toolTip, "Terminal status unavailable")
        snapshot.terminalInventoryComplete = true
        popup.refresh()
        XCTAssertEqual(try icon(NSImageView.self).contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(try icon(NSImageView.self).toolTip, "No confirmed Terminal tab")
        snapshot.terminalTargets = nil
        popup.refresh()
        XCTAssertEqual(try icon(NSImageView.self).toolTip, "Terminal status unavailable")
        var old = session; old.mtime = 1
        snapshot = HistorySnapshot(sessions: [old], issues: [:], installedProviders: [.codex], terminalTargets: [:])
        popup.refresh()
        XCTAssertNil(popup.selected, "A daemon-loaded conversation must not bypass the date filter")
    }

    func testHistoryLoadsWhileHiddenAndSurvivesRapidReopening() {
        _ = NSApplication.shared
        var requests = [(Result<HistorySnapshot, Error>) -> Void]()
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(),
                          loadHistory: { requests.append($0) })
        let session = Session(id: "cached", cwd: "/tmp", mtime: Date().timeIntervalSince1970)
        popup.refresh()
        XCTAssertFalse(popup.panel.isVisible)
        requests[0](.success(HistorySnapshot(sessions: [session], issues: [:], installedProviders: [.claude])))
        XCTAssertEqual(popup.selected?.id, "cached")

        popup.show()
        defer { popup.hide(restoreFocus: false) }
        XCTAssertEqual(requests.count, 2)
        // The new provider request has not completed; cached rows are already usable.
        XCTAssertEqual(popup.selected?.id, "cached")
        popup.hide(restoreFocus: false)
        popup.show()
        XCTAssertEqual(popup.selected?.id, "cached")
        XCTAssertEqual(requests.count, 2, "Reopening must reuse the in-flight refresh")
        popup.hide(restoreFocus: false)
        let updated = Session(id: "updated", cwd: "/tmp", mtime: Date().timeIntervalSince1970)
        requests[1](.success(HistorySnapshot(sessions: [updated], issues: [:], installedProviders: [.claude])))
        popup.show()
        XCTAssertEqual(popup.selected?.id, "updated", "Results received while hidden must be retained")
        requests[2](.failure(CCSError.message("Offline")))
        XCTAssertEqual(popup.selected?.id, "updated", "A failed refresh must not erase the previous snapshot")
    }

    func testProviderChangesDiscardAnObsoleteInFlightSnapshot() {
        _ = NSApplication.shared
        var requests = [(Result<HistorySnapshot, Error>) -> Void]()
        var settings = Settings(); settings.enabledProviders = [.claude]
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings,
                          loadHistory: { requests.append($0) })
        popup.refresh()
        settings.enabledProviders = [.codex]
        popup.apply(settings)
        let old = Session(id: "old", cwd: "/tmp", mtime: Date().timeIntervalSince1970)
        requests[0](.success(HistorySnapshot(sessions: [old], issues: [:], installedProviders: [.claude])))
        XCTAssertNil(popup.selected)
        XCTAssertEqual(requests.count, 2)
        let current = Session(id: "current", cwd: "/tmp", mtime: Date().timeIntervalSince1970, provider: .codex)
        requests[1](.success(HistorySnapshot(sessions: [current], issues: [:], installedProviders: [.codex])))
        XCTAssertEqual(popup.selected?.id, "current")
    }

    func testNativeFocusKeysAreNotConsumedByThePicker() throws {
        _ = NSApplication.shared
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings())
        let control = NSTextView(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        popup.panel.contentView!.addSubview(control)
        XCTAssertTrue(popup.panel.makeFirstResponder(control))
        func event(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                             windowNumber: popup.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        XCTAssertFalse(popup.handle(event(48)))
        XCTAssertFalse(popup.handle(event(48, .shift)))
        for key: UInt16 in [36, 76, 125, 126, 115, 119] { XCTAssertFalse(popup.handle(event(key))) }
        XCTAssertTrue(popup.handle(event(48, .control)))
        XCTAssertTrue(popup.panel.firstResponder === control)
    }

    func testSwitcherDoesNotWaitForHistoryOrActionQueueAndDoesNotCollectHistory() {
        let release = DispatchSemaphore(value: 0)
        let started = expectation(description: "slow lanes blocked"); started.expectedFulfillmentCount = 2
        let loaded = expectation(description: "switcher completed independently")
        let refreshed = expectation(description: "optional refresh completed")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let engine = Engine(environment: { [:] }, makeService: { _ in
            SessionService(index: SessionIndex(projects: root.appendingPathComponent("missing"), cache: root.appendingPathComponent("cache")), runner: { path, _, script, _ in
                if path == "/usr/bin/env" { return CommandResult(out: "[{\"sessionId\":\"claude-session\",\"pid\":124,\"cwd\":\"/tmp/project\"}]") }
                if path == "/bin/ps" { return CommandResult(out: "123 1 ttys001 codex\n124 1 ttys002 claude") }
                XCTAssertEqual(script, SessionService.switchTabsScript, "Switching must not invoke provider history or live-status commands")
                return CommandResult(out: #"{"selectedTTY":"/dev/ttys001","complete":true,"tabs":[{"tty":"/dev/ttys001","title":"Topic"},{"tty":"/dev/ttys002","title":"Claude"}]}"#)
            }, codex: CodexProvider(enabled: false), arguments: { [$0 == 123 ? "codex" : "claude"] })
        })
        let seeded = expectation(description: "metadata cached")
        engine.perform(background: true, { service, _ in
            try service.collect(days: 0, provider: .all, enabledProviders: [.claude])
        }) { _ in seeded.fulfill() }
        wait(for: [seeded], timeout: 2)
        for background in [true, false] {
            engine.perform(background: background, { _, _ in
                started.fulfill(); _ = release.wait(timeout: .now() + 5)
            }) { _ in }
        }
        wait(for: [started], timeout: 2)
        // Keep the optional label refresh pending on the blocked history queue.
        engine.loadHistory { _ in refreshed.fulfill() }
        engine.loadTerminalActivity(enabledProviders: [.claude, .codex]) { result in
            let context = try? result.get().context
            XCTAssertEqual(context?.targets.count, 2)
            XCTAssertEqual(context?.targets.first?.title, "Codex tab · Topic")
            XCTAssertEqual(context?.targets.last?.session?.id, "claude-session", "The fast lane reuses completed metadata")
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 1)
        release.signal(); release.signal()
        wait(for: [refreshed], timeout: 2)
    }

    func testForegroundActionDoesNotWaitForBlockedHistoryRefresh() {
        let engine = Engine(environment: { ["PATH": "/usr/bin:/bin"] })
        let started = expectation(description: "history started"), opened = expectation(description: "foreground completed")
        let release = DispatchSemaphore(value: 0)
        engine.perform(background: true, { _, _ in
            started.fulfill(); _ = release.wait(timeout: .now() + 5)
        }) { _ in }
        wait(for: [started], timeout: 2)
        defer { release.signal() }
        engine.perform({ _, _ in true }) { result in
            XCTAssertEqual(try? result.get(), true); opened.fulfill()
        }
        wait(for: [opened], timeout: 2)
    }
}
