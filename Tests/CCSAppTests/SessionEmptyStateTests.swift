import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class SessionEmptyStateTests: XCTestCase {
    private func views(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views)
    }

    private func action(in view: NSView, title: String) throws -> NSButton {
        let button = try XCTUnwrap(views(view).compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "session-empty-action"
        })
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(button.title, title)
        return button
    }

    func testFirstLaunchOffersSetupOrStartsWithSelectedProvider() throws {
        _ = NSApplication.shared
        var settings = Settings()
        settings.newProvider = .codex
        var history = HistorySnapshot(sessions: [], issues: [:], installedProviders: [])
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: { $0(.success(history)) })
        defer { popup.hide(restoreFocus: false) }
        var opened = [WorkspaceLaunch](), setup = 0
        popup.onProviderSetup = { setup += 1 }
        popup.onOpenWorkspace = { launch, _ in opened.append(launch) }
        popup.show()
        XCTAssertEqual(setup, 0)
        let content = try XCTUnwrap(popup.panel.contentView)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_EMPTY_CAPTURE"] { captureWindow(popup.panel, to: path) }
        try action(in: content, title: "Open Providers").performClick(nil)
        XCTAssertEqual(setup, 1)
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertTrue(opened.isEmpty)
        history = HistorySnapshot(sessions: [], issues: [:], installedProviders: [.codex])
        popup.show()
        try action(in: content, title: "New Codex session").performClick(nil)
        XCTAssertEqual(opened, [.new(.dated(.codex))])
        XCTAssertFalse(popup.panel.isVisible)
    }

    func testWorkspaceRecoversOnlyTheActiveRestrictionAndKeepsSearchEditable() throws {
        _ = NSApplication.shared
        let picker = ReportSessionPicker()
        var settings = Settings()
        settings.providerFilter = .claude
        settings.defaultDays = 1
        let view = picker.view
        let table = try XCTUnwrap(views(view).compactMap { $0 as? NSTableView }.first)
        let field = try XCTUnwrap(views(view).compactMap { $0 as? NSSearchField }.first)
        var saves = [Settings]()
        picker.filters.onSave = { saves.append($0) }
        picker.apply(settings)
        picker.installedProviders = [.claude, .codex]
        let old = Session(id: "old", cwd: "/tmp", mtime: 1, title: "Review", provider: .codex)
        picker.update(open: [], saved: [(old, "")], active: nil, remembered: nil, searching: false, selecting: false)
        try action(in: view, title: "Show all providers").performClick(nil)
        XCTAssertEqual(saves.map(\.providerFilter), [.all])
        XCTAssertEqual(picker.filters.days, 1)
        try action(in: view, title: "Show all dates").performClick(nil)
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(picker.filters.days, 0)
        picker.filters.toggleOpenOnly()
        try action(in: view, title: "Show saved sessions").performClick(nil)
        XCTAssertEqual(table.numberOfRows, 1)
        field.stringValue = "unmatched"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        try action(in: view, title: "Clear search").performClick(nil)
        XCTAssertTrue(picker.query.isEmpty)
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(saves.count, 1)
        picker.update(open: [], saved: [], active: nil, remembered: nil, searching: false, selecting: false)
        try action(in: view, title: "Browse all sessions").performClick(nil)
        XCTAssertTrue(picker.allSessions)
        var setup = 0
        picker.onProviderSetup = { setup += 1 }
        picker.installedProviders = []
        picker.update(open: [], saved: [], active: nil, remembered: nil, searching: false, selecting: false)
        try action(in: view, title: "Open Providers").performClick(nil)
        XCTAssertEqual(setup, 1)
    }

    func testOldSessionAgeKeepsItsFullText() throws {
        _ = NSApplication.shared
        let cell = SessionCell(session: Session(id: "old", cwd: "/tmp", mtime: 1, title: "Notes"), recent: true)
        cell.frame = NSRect(x: 0, y: 0, width: 440, height: 48)
        cell.layoutSubtreeIfNeeded()
        let age = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == ageString(1) })
        XCTAssertGreaterThanOrEqual(age.frame.width, age.intrinsicContentSize.width)
    }
}
