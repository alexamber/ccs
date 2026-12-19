import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class TopicCreationTests: XCTestCase {
    func testChooserRequiresAnAvailableNameAndCancelReturnsToSearch() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let original = try library.create("Atlas")
        let catalog = try library.load()
        let session = Session(id: "fixture", cwd: home.path, mtime: 1, title: "Design review")
        let chooser = TopicChooser(session: session, catalog: catalog, showCurrent: true)
        var choices = [PickerTopics.Choice]()
        chooser.list.onPick = { choices.append($0) }
        let window = NSPanel(contentViewController: chooser)
        defer { window.orderOut(nil) }
        window.setContentSize(chooser.preferredContentSize)
        let capture = ProcessInfo.processInfo.environment["CCS_TEST_TOPIC_CREATE_CAPTURE"]
        if let capture { captureWindow(window, to: capture + ".chooser.png") }
        XCTAssertFalse(chooser.newTopicButton.isHiddenOrHasHiddenAncestor)
        chooser.newTopicButton.performClick(nil)
        let form = chooser.creation
        XCTAssertFalse(form.isHidden)
        XCTAssertEqual(form.confirm.title, "Create & Attach")
        for invalid in ["", "  ", " ATLAS ", ".hidden", "a/b", "a:b", String(repeating: "a", count: 161)] {
            form.nameField.stringValue = invalid
            form.submit()
            XCTAssertFalse(form.confirm.isEnabled)
        }
        let text = NSTextView()
        XCTAssertTrue(form.control(form.nameField, textView: text, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertTrue(form.isHidden)
        XCTAssertTrue(choices.isEmpty)
        chooser.field.stringValue = "Notes"
        chooser.reload()
        XCTAssertEqual(chooser.list.selected, .create("Notes"))
        chooser.newTopicButton.performClick(nil)
        XCTAssertEqual(form.nameField.stringValue, "Notes")
        window.setContentSize(chooser.preferredContentSize)
        if let capture { captureWindow(window, to: capture + ".attach.png") }
        XCTAssertTrue(form.control(form.nameField, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        form.submit()
        XCTAssertEqual(choices, [.create("Notes")])

        let filed = Session(id: "filed", cwd: original.folder, mtime: 1, title: "Filed")
        let assigned = TopicChooser(session: catalog.applying(to: filed), catalog: catalog)
        _ = assigned.view
        XCTAssertTrue(assigned.newTopicButton.isHidden)
        XCTAssertEqual(assigned.list.selected, .remove("Remove from topic"))
        let unsaved = Session(id: "local-1", cwd: home.path, mtime: 1, title: "New", provider: .codex)
        let temporary = TopicChooser(session: unsaved, catalog: catalog)
        _ = temporary.view
        temporary.field.stringValue = "Nothing yet"
        temporary.reload()
        XCTAssertTrue(temporary.newTopicButton.isHidden)
        XCTAssertNil(temporary.list.selected)
    }

    func testLauncherCreatesStandaloneTopicWithoutFilingSelectedSession() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path, "PATH": "/usr/bin"]
        let library = TopicLibrary(environment: env)
        let session = Session(id: "standalone", cwd: home.path, mtime: Date().timeIntervalSince1970, title: "Design review")
        let created = expectation(description: "New topic discovered")
        let popup = Popup(engine: Engine(environment: { env }), settings: Settings(), loadHistory: { done in
            done(Result {
                let catalog = try library.load()
                if catalog.named("Design") != nil { created.fulfill() }
                return HistorySnapshot(sessions: [session], issues: [:], installedProviders: [.claude], topicCatalog: catalog)
            })
        })
        popup.show()
        defer { popup.hide(restoreFocus: false) }
        func sidebar(in view: NSView) -> PickerTopics? {
            if let topics = view as? PickerTopics { return topics }
            return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
        }
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TOPIC_CREATE_CAPTURE"] {
            captureWindow(popup.panel, to: path)
        }
        let button = try XCTUnwrap(sidebar(in: try XCTUnwrap(popup.panel.contentView))?.newTopicButton)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(popup.selected?.key, session.key)
        button.performClick(nil)
        let cancelled = try XCTUnwrap(popup.topicCreation)
        XCTAssertTrue(cancelled.nameField.stringValue.isEmpty)
        cancelled.nameField.stringValue = "Dismissed"
        cancelled.cancel.performClick(nil)
        XCTAssertNil(popup.topicCreation)
        XCTAssertEqual(popup.selected?.key, session.key)
        button.performClick(nil)
        let creation = try XCTUnwrap(popup.topicCreation)
        XCTAssertEqual(creation.confirm.title, "Create")
        creation.nameField.stringValue = "  Design  "
        creation.submit()
        wait(for: [created], timeout: 4)
        let catalog = try library.load()
        XCTAssertEqual(catalog.topics.map(\.name), ["Design"])
        XCTAssertNil(catalog.topic(for: session))
        XCTAssertEqual(popup.artifactBrowser.folder, catalog.named("Design")?.folder)
    }
}
