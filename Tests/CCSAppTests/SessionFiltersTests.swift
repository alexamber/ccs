import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class SessionFiltersTests: XCTestCase {
    func testOpenOnlyTracksCurrentClientsAndDoesNotPersistAsProviderChoice() throws {
        _ = NSApplication.shared
        let now = Date().timeIntervalSince1970
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = TopicLibrary(environment: ["HOME": home.path])
        defer { try? FileManager.default.removeItem(at: home) }
        let topic = try library.create("Release planning")
        let catalog = try library.load()
        let folder = URL(fileURLWithPath: topic.folder)
        try "Check keyboard navigation.".write(to: folder.appendingPathComponent("Checklist.md"), atomically: true, encoding: .utf8)
        let saved = catalog.applying(to: Session(id: "old", cwd: topic.folder, mtime: now, title: "Review keyboard navigation", provider: .codex))
        var live = catalog.applying(to: Session(id: "active", cwd: topic.folder, mtime: 1, title: "Prepare the release notes", provider: .claude))
        live.status = "active"
        let tab = TerminalTabSnapshot(terminalID: ReportRunningSession.hostID, paneID: live.key, tty: "/dev/ttys122", bounds: .zero, title: "Notes")
        var history = HistorySnapshot(sessions: [saved, live], issues: [:], installedProviders: [.claude, .codex],
                                      terminalTargets: [live.key: TerminalSwitchTarget(session: live, tab: tab)], topicCatalog: catalog)
        var settings = Settings()
        settings.defaultDays = 1
        settings.enabledProviders = [.claude, .codex]
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: { $0(.success(history)) })
        defer { popup.hide(restoreFocus: false) }
        var saves = [Settings]()
        popup.onSave = { saves.append($0) }
        popup.show()
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: popup.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        let only = try key(31, [.command, .shift])
        XCTAssertEqual(popup.numberOfRows(in: NSTableView()), 2)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_LAUNCHER_CAPTURE"] {
            captureWindow(popup.panel, to: path)
        }
        XCTAssertTrue(popup.handle(only))
        XCTAssertEqual(popup.selected?.key, live.key)
        XCTAssertEqual(popup.numberOfRows(in: NSTableView()), 1)
        history.terminalTargets = [:]
        popup.refresh()
        XCTAssertNil(popup.selected)
        XCTAssertTrue(popup.handle(try key(53)))
        XCTAssertFalse(popup.panel.isVisible)
        popup.show()
        XCTAssertEqual(popup.selected?.key, saved.key)
        XCTAssertTrue(saves.isEmpty)
        popup.selectFilter(.claude)
        XCTAssertEqual(saves.first?.defaultDays, 1)
        XCTAssertEqual(saves.first?.enabledProviders, settings.enabledProviders)
        XCTAssertEqual(saves.first?.providerFilter, .claude)
    }

    func testWorkspaceOpenOnlyNeverLetsASavedFileReferenceThrough() throws {
        _ = NSApplication.shared
        let picker = ReportSessionPicker()
        let view = picker.view
        let table = try XCTUnwrap(view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let field = try XCTUnwrap(view.subviews.compactMap { ($0 as? NSStackView)?.arrangedSubviews.first as? NSSearchField }.first)
        let live = Session(id: "active", cwd: "/tmp", title: "Open notes")
        let saved = Session(id: "saved", cwd: "/tmp", title: "Saved notes")
        picker.references = { session, _ in session.id == "saved" ? [ReportReference(path: "/tmp/notes", action: .created)] : [] }
        picker.update(open: [(live, "")], saved: [(saved, "")], active: nil, remembered: nil, searching: false, selecting: false)
        picker.filters.toggleOpenOnly()
        XCTAssertEqual(table.numberOfRows, 1)
        field.stringValue = "notes"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(table.numberOfRows, 1)
        picker.reset()
        XCTAssertFalse(picker.filters.openOnly)
        XCTAssertTrue(picker.filters.ranges.isEnabled)
    }

    func testArrowNavigationSkipsHeadersWithoutWalkingHistory() {
        var visits = 0
        func row(_ step: Int) -> Int? {
            SessionNavigation.row(from: 9, by: step, count: 10000) { visits += 1; return $0 % 10 != 0 }
        }
        XCTAssertEqual(row(1), 11)
        XCTAssertEqual(visits, 2)
        XCTAssertEqual(row(-1), 8)
        XCTAssertEqual(row(-10000), 1)
        XCTAssertEqual(row(10000), 9999)
        XCTAssertNil(SessionNavigation.row(from: -1, by: 1, count: 1, selectable: { _ in false }))
    }
}
