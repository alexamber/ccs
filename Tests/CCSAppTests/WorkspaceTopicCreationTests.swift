import AppKit
import XCTest
@testable import CCSApp

final class WorkspaceTopicCreationTests: XCTestCase {
    private func newTopicButton(_ browser: WorkspaceBrowser) throws -> NSButton {
        let buttons = browser.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        return try XCTUnwrap(buttons.first { $0.title == "New topic" })
    }

    private func topics(_ names: [String] = ["Travel"]) -> [WorkspaceBrowser.Entry] {
        [WorkspaceBrowser.Entry(title: "No topic", url: nil, symbol: "folder")] + names.map {
            let url = URL(fileURLWithPath: "/topics/" + $0)
            return WorkspaceBrowser.Entry(title: $0, url: url, symbol: "tag", topicAction: .attach(url))
        }
    }

    private func type(_ text: String, in form: TopicCreationForm) {
        form.nameField.stringValue = text
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: form.nameField))
    }

    func testVisibleNewTopicOffersExplicitCreationAndKeyboardCancel() throws {
        _ = NSApplication.shared
        let browser = WorkspaceBrowser()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 252, height: 360),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = browser
        panel.orderBack(nil)
        defer { panel.close() }
        var names = [String]()
        browser.onTopicAction = { action, _ in
            guard case .create(let name) = action else { return XCTFail("Expected creation") }
            names.append(name)
        }
        browser.updateTopics(topics(), selected: nil, root: "/topics", issue: nil, mode: .attach, sessionKey: "codex:first")
        browser.present(.topics)
        let button = try newTopicButton(browser)
        let search = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        let capture = ProcessInfo.processInfo.environment["CCS_TEST_SIDEBAR_TOPIC_CAPTURE"]
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(button.isBordered)
        XCTAssertNotNil(button.image)
        XCTAssertTrue(search.stringValue.isEmpty)
        if let capture { captureWindow(panel, to: capture) }
        button.performClick(nil)
        let first = try XCTUnwrap(browser.subviews.compactMap { $0 as? TopicCreationForm }.first)
        XCTAssertTrue(search.isHidden)
        XCTAssertTrue(first.nameField.stringValue.isEmpty)
        XCTAssertEqual(first.confirm.title, "Create & Attach")
        XCTAssertFalse(first.confirm.isEnabled)
        type("travel", in: first)
        browser.attachSelected()
        XCTAssertTrue(names.isEmpty)
        type("New/Folder", in: first)
        XCTAssertFalse(first.confirm.isEnabled)
        browser.cancelOperation(nil)
        XCTAssertNil(first.superview)
        XCTAssertFalse(search.isHidden)
        XCTAssertFalse(browser.isHidden)
        XCTAssertTrue(names.isEmpty)

        button.performClick(nil)
        let second = try XCTUnwrap(browser.subviews.compactMap { $0 as? TopicCreationForm }.first)
        type("  Summer plans  ", in: second)
        XCTAssertTrue(second.confirm.isEnabled)
        if let capture { captureWindow(panel, to: capture + ".form.png") }
        XCTAssertTrue(second.control(second.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(names, ["Summer plans"])
        XCTAssertNil(second.superview)
        XCTAssertFalse(browser.isHidden)
    }

    func testEmptySearchCreatesStandaloneWithoutReassigningTheCurrentSession() throws {
        _ = NSApplication.shared
        let browser = WorkspaceBrowser()
        var created = [String]()
        browser.onCreateStandaloneTopic = { created.append($0) }
        browser.onTopicAction = { _, _ in XCTFail("Should not modify the active session") }
        let existing = URL(fileURLWithPath: "/topics/Travel")
        browser.present(.topics)
        let field = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        let table = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSTableView)
        func search(_ text: String) {
            field.stringValue = text
            browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        search("Travel")
        browser.updateTopics(topics(), selected: existing, root: "/topics", issue: nil,
                             mode: .manage("Remove from topic"), sessionKey: "codex:first")
        XCTAssertEqual(field.stringValue, "Travel")
        XCTAssertEqual(table.numberOfRows, 1)
        search("Invalid/name")
        XCTAssertEqual(table.numberOfRows, 0)
        search("  Field notes  ")
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertTrue(browser.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(created, ["Field notes"])
        browser.updateTopics([], selected: nil, root: nil, issue: "Unavailable", mode: .unavailable("Unavailable"))
        search("New topic")
        XCTAssertEqual(table.numberOfRows, 0)
    }

    func testTopicDraftRevalidatesOnRefreshAndCannotSwitchSessions() throws {
        _ = NSApplication.shared
        let browser = WorkspaceBrowser()
        browser.frame = NSRect(x: 0, y: 0, width: 216, height: 360)
        browser.onTopicAction = { _, _ in XCTFail("A stale draft must not submit") }
        browser.updateTopics(topics(), selected: nil, root: "/topics", issue: nil, mode: .attach, sessionKey: "codex:first")
        browser.present(.topics)
        let button = try newTopicButton(browser)
        let search = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        search.stringValue = "Notes"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        button.performClick(nil)
        let form = try XCTUnwrap(browser.subviews.compactMap { $0 as? TopicCreationForm }.first)
        XCTAssertEqual(form.nameField.stringValue, "Notes")
        XCTAssertTrue(form.confirm.isEnabled)
        type("Research", in: form)
        browser.updateTopics(topics(["Research"]), selected: nil, root: "/topics", issue: nil, mode: .attach, sessionKey: "codex:first")
        XCTAssertEqual(form.nameField.stringValue, "Research")
        XCTAssertFalse(form.confirm.isEnabled)
        form.cancel.performClick(nil)
        XCTAssertEqual(search.stringValue, "Notes")
        button.performClick(nil)
        let draft = try XCTUnwrap(browser.subviews.compactMap { $0 as? TopicCreationForm }.first)
        browser.updateTopics(topics(), selected: nil, root: "/topics", issue: nil, mode: .attach, sessionKey: "codex:next")
        XCTAssertNil(draft.superview)
        draft.submit()
        browser.updateTopics(topics(), selected: nil, root: "/topics", issue: nil, mode: .manage("Remove from topic"))
        XCTAssertTrue(button.isHidden)
        browser.updateTopics(topics(), selected: nil, root: "/topics", issue: nil, mode: .unavailable("No session"))
        XCTAssertTrue(button.isHidden)
        browser.present(.artifacts)
        XCTAssertTrue(button.isHidden)
        browser.present(.files)
        XCTAssertTrue(button.isHidden)
    }
}
