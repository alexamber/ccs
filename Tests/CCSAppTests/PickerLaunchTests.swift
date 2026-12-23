import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class PickerLaunchTests: XCTestCase {
    func testDefaultTerminalRoundTripAndLegacyChoice() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let preferences = Preferences(settings: Settings(), engine: Engine(environment: { [:] }))
        defer { preferences.window.close() }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let menu = try XCTUnwrap(views(try XCTUnwrap(preferences.window.contentView)).compactMap { $0 as? NSPopUpButton }
            .first { $0.itemTitles.contains("CCS (internal)") })
        XCTAssertEqual(menu.titleOfSelectedItem, "CCS (internal)")
        preferences.onSave = { try $0.save(to: url) }
        menu.selectItem(withTitle: "Apple Terminal")
        XCTAssertTrue(menu.sendAction(menu.action, to: menu.target))
        let external = Settings.load(from: url)
        XCTAssertEqual(external.defaultTerminalID, "com.apple.Terminal")
        preferences.apply(external)
        XCTAssertEqual(menu.titleOfSelectedItem, "Apple Terminal")
        menu.selectItem(at: 0)
        XCTAssertTrue(menu.sendAction(menu.action, to: menu.target))
        XCTAssertNil(Settings.load(from: url).defaultTerminalID)
        XCTAssertEqual(external.codexTranscript, .folded)
        preferences.select(.sessions)
        let transcript = try XCTUnwrap(views(try XCTUnwrap(preferences.window.contentView)).compactMap { $0 as? NSSegmentedControl }
            .first { $0.label(forSegment: 0) == "Fold commands" })
        XCTAssertEqual(transcript.selectedSegment, 0)
        transcript.selectedSegment = 1
        XCTAssertTrue(transcript.sendAction(transcript.action, to: transcript.target))
        XCTAssertEqual(Settings.load(from: url).codexTranscript, .scrollback)
    }

    func testExplicitTerminalChoiceRoutesToAppleAdapter() throws {
        _ = NSApplication.shared
        let sent = expectation(description: "Launch through Apple Terminal")
        let engine = Engine(environment: { [:] }, makeService: { env in
            SessionService(runner: { path, args, script, _ in
                XCTAssertEqual(path, "/usr/bin/osascript")
                XCTAssertTrue(script?.contains("do script") == true)
                XCTAssertTrue(args.last?.contains("claude") == true)
                sent.fulfill()
                return CommandResult()
            }, environment: env)
        })
        var settings = Settings()
        settings.defaultTerminalID = "com.apple.Terminal"
        let row = Session(id: "picked", cwd: "/tmp", mtime: Date().timeIntervalSince1970)
        let popup = Popup(engine: engine, settings: settings, loadHistory: {
            $0(.success(HistorySnapshot(sessions: [row], issues: [:], installedProviders: [.claude])))
        })
        popup.onOpenWorkspace = { _, _ in XCTFail("The user selected Apple Terminal") }
        popup.refresh()
        popup.activateSelected(fresh: true)
        wait(for: [sent], timeout: 3)
    }

    func testQuickAndTopicStartsUseDifferentDirectoriesAndNoStaleReport() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let topic = home.appendingPathComponent("ccs-topics/Notes")
        try FileManager.default.createDirectory(at: topic, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent("claude").path, withDestinationPath: "/bin/cat")
        let env = ["PATH": home.path, "HOME": home.path, "CCS_NEW_DIR": home.appendingPathComponent("quick").path,
                   "CCS_REPORT_PATH": "/old", "CCS_TOPIC_BRIEF": "/old/BRIEF.md"]
        let service = SessionService(environment: env)
        let selected = try XCTUnwrap(service.topicLibrary.load().named("Notes"))
        func launch(_ start: WorkspaceStart) throws -> WorkspaceLaunch.Prepared {
            try XCTUnwrap(WorkspaceLaunch.new(start).prepare(document: nil, attachHere: false, settings: Settings(),
                                                             service: service, environment: env, request: Operation()))
        }
        XCTAssertEqual(WorkspaceStart.newSession(in: nil, provider: .codex), .dated(.codex))
        XCTAssertEqual(WorkspaceStart.newSession(in: selected, provider: .codex), .topic(selected, .codex))
        let quick = try launch(.newSession(in: selected, provider: .claude, repeatedHotkey: true))
        XCTAssertNil(quick.environment["CCS_REPORT_PATH"])
        XCTAssertNil(quick.environment["CCS_TOPIC_BRIEF"])
        XCTAssertEqual(URL(fileURLWithPath: quick.folder).deletingLastPathComponent().path, env["CCS_NEW_DIR"])
        let scoped = try launch(.topic(selected, .claude))
        XCTAssertEqual(scoped.folder, selected.folder)
        XCTAssertEqual(scoped.environment["CCS_TOPIC_BRIEF"], selected.brief.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: selected.brief.path))
        XCTAssertNil(scoped.environment["CCS_REPORT_PATH"])
    }

    func testExactTopicOwnsReturnAndDownSelectsFirstSessionWithoutSkipping() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        _ = try library.create("Atlas")
        let now = Date().timeIntervalSince1970
        let first = Session(id: "first", cwd: home.path, mtime: now, title: "Atlas capacity")
        let next = Session(id: "next", cwd: home.path, mtime: now - 1, title: "Atlas design")
        let old = Session(id: "old", cwd: home.path, mtime: 1, title: "Capacity forecast")
        let history = HistorySnapshot(sessions: [first, next, old], issues: [:], installedProviders: [.claude],
                                      topicCatalog: try library.load())
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(), loadHistory: { $0(.success(history)) })
        popup.show()
        defer { popup.hide(restoreFocus: false) }
        popup.updateQuery(" aTLAs ")
        let row = try XCTUnwrap(popup.tableView(NSTableView(), rowViewForRow: 0) as? PickerRow)
        XCTAssertEqual(row.activeSelection?(), false)
        popup.move(1)
        XCTAssertEqual(row.activeSelection?(), true)
        XCTAssertEqual(popup.selected?.key, first.key)
        popup.move(1)
        XCTAssertEqual(popup.selected?.key, next.key)
        popup.updateQuery("forecast")
        XCTAssertEqual(popup.selected?.key, old.key)
        popup.updateQuery("")
        XCTAssertEqual(popup.numberOfRows(in: NSTableView()), 2)
    }

    func testNewButtonAndCommandNUseTopicButRepeatedHotkeyStartsDated() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let topic = try library.create("Atlas")
        let catalog = try library.load()
        var settings = Settings()
        settings.newProvider = .codex
        let row = catalog.applying(to: Session(id: "picked", cwd: topic.folder, mtime: Date().timeIntervalSince1970))
        let history = HistorySnapshot(sessions: [row], issues: [:], installedProviders: [.claude, .codex], topicCatalog: catalog)
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: { $0(.success(history)) })
        defer { popup.hide(restoreFocus: false) }
        var requests = [WorkspaceLaunch]()
        popup.onOpenWorkspace = { action, _ in requests.append(action) }
        popup.show()
        popup.openTopic(topic)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let content = views(try XCTUnwrap(popup.panel.contentView))
        let status = try XCTUnwrap(content.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "Session status" })
        XCTAssertTrue(status.stringValue.contains("Double-click or ↵ to open"))
        let new = try XCTUnwrap(content.compactMap { $0 as? NSButton }.first { $0.title == "New session" })
        XCTAssertTrue(new.toolTip?.contains("Codex session in Atlas") == true)
        new.performClick(nil)
        popup.show()
        popup.openTopic(topic)
        let commandN = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: popup.panel.windowNumber, context: nil, characters: "n",
            charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45))
        XCTAssertTrue(popup.handle(commandN))
        popup.invokeShortcut(at: 1)
        popup.openTopic(topic)
        popup.invokeShortcut(at: 1.05)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertEqual(requests, [.new(.topic(topic, .codex)), .new(.topic(topic, .codex)), .new(.dated(.codex))])
    }

    func testFirstPressPicksSecondStartsDatedAndLiveOwnersWin() throws {
        _ = NSApplication.shared
        var settings = Settings()
        settings.newProvider = .codex
        let row = Session(id: "picked", cwd: "/tmp", mtime: Date().timeIntervalSince1970, provider: .claude)
        let history = HistorySnapshot(sessions: [row], issues: [:], installedProviders: [.claude, .codex])
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: { $0(.success(history)) })
        defer { popup.hide(restoreFocus: false) }
        var requests = [WorkspaceLaunch]()
        popup.onOpenWorkspace = { action, _ in requests.append(action) }
        popup.invokeShortcut(at: 2)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertTrue(requests.isEmpty)
        popup.invokeShortcut(at: 2.05)
        XCTAssertFalse(popup.panel.isVisible)
        popup.show()
        popup.activateSelected(fresh: false)
        popup.show()
        popup.activateSelected(fresh: true)
        XCTAssertEqual(requests, [.new(.dated(.codex)), .resume(row), .new(.fresh(row))])
        var focused = [Session]()
        popup.onFocus = { focused.append($0); return true }
        for terminal in [nil, "com.apple.Terminal"] {
            settings.defaultTerminalID = terminal
            popup.apply(settings)
            popup.show()
            popup.activateSelected(fresh: false)
        }
        XCTAssertEqual(focused, [row, row])
        XCTAssertEqual(requests.count, 3)
    }
}
