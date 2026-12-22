import AppKit
import SwiftTerm
import XCTest
@testable import CCSApp

final class WorkspaceContinuityTests: XCTestCase {
    func testDefaultScopeFollowsTopicAndManualOverrideSurvivesRefresh() {
        _ = NSApplication.shared
        let picker = ReportSessionPicker()
        picker.useDefaultScope(hasTopic: false)
        _ = picker.view
        XCTAssertTrue(picker.allSessions)
        picker.useRelatedScope()
        picker.reset()
        XCTAssertFalse(picker.allSessions)
        picker.useAllSessionsScope()
        picker.useDefaultScope(hasTopic: true)
        XCTAssertFalse(picker.allSessions)
    }

    func testLayoutAndStableSessionAreScopedToOneTopicAcrossLaunches() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = "codex:" + UUID().uuidString.lowercased()
        let layout = TopicWorkspaceHistory.Layout(terminal: false, sessions: true, browser: 1,
            documentWidth: 0.53, pairedWidth: 0.36, stackedWidth: 0.48, listWidth: 324, listHeight: 240)
        let store = TopicWorkspaceHistory(defaults: defaults)
        store.remember(in: "/tmp/first", session: key, layout: layout)
        store.remember(in: "/tmp/second", session: "codex:local-123", layout: layout)
        let restored = TopicWorkspaceHistory(defaults: defaults)
        XCTAssertEqual(restored.entry(in: "/tmp/first")?.session, key)
        XCTAssertNil(restored.entry(in: "/tmp/second")?.session)
        XCTAssertNil(restored.entry(in: "/tmp/third"))
        let entry = try XCTUnwrap(restored.entry(in: "/tmp/first"))
        XCTAssertFalse(entry.revealTerminal(for: key, restoring: true))
        XCTAssertTrue(entry.revealTerminal(for: key, restoring: false))
        XCTAssertTrue(entry.revealTerminal(for: "claude:" + UUID().uuidString, restoring: true))
        let saved = entry.layout
        XCTAssertEqual(saved, layout)
        let divider = ReportDivider(frame: .zero), pane = WorkspaceSessionPane(frame: .zero)
        divider.restore(saved)
        pane.restore(saved)
        XCTAssertEqual(divider.fraction, 0.53)
        XCTAssertEqual(divider.pairedFraction, 0.36)
        XCTAssertEqual(divider.stackedFraction, 0.48)
        XCTAssertEqual(pane.columnWidth, 324)
        XCTAssertEqual(pane.rowHeight, 240)
    }

    func testDraftOnlyAcceptsCompleteVisiblePromptAtCaret() throws {
        _ = NSApplication.shared
        func draft(_ text: String) throws -> String? {
            let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 580, height: 280))
            view.feed(text: text)
            let live = try XCTUnwrap(view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)))
            return TerminalTranscriptOverlay.recoverableLine(live)
        }
        let start = "\u{1b}[?2004h› "
        XCTAssertEqual(try draft(start + "hello there"), "hello there")
        XCTAssertNil(try draft(start + "hello\u{1b}[2D"))
        XCTAssertNil(try draft(start + "first\r\n  second\u{1b}[1;8H"))
        XCTAssertNil(try draft(start + "\u{1b}[8mhidden"))
        XCTAssertNil(try draft(start + "\u{1b}[2msuggestion"))
        XCTAssertNil(try draft(start + "/quit"))
        XCTAssertNil(try draft("› old output"))
        XCTAssertNil(try draft("\u{1b}[?2004hPassword: secret"))
    }

    func testDraftRecoveryIsPrivateAndIsolatedByProviderAndConversation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = UUID().uuidString
        let store = PromptDraftRecovery(directory: directory)
        try store.save("unfinished", for: "codex:local-123")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        try store.save("unfinished", for: "codex:" + key)
        XCTAssertNil(try store.load("claude:" + key))
        XCTAssertNil(try store.load("codex:" + UUID().uuidString))
        XCTAssertThrowsError(try store.save("bad\nline", for: "codex:" + key))
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try store.load("codex:" + key), "unfinished")
        try store.save(nil, for: "codex:" + key)
        XCTAssertNil(try store.load("codex:" + key))
    }

    func testHTMLScrollRestoresOnlyForUnchangedDocument() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        defer { try? FileManager.default.removeItem(at: url) }
        try "<body style='height:5000px'>test".write(to: url, atomically: true, encoding: .utf8)
        let web = ReportDocumentView()
        web.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        defer { web.stopWatching() }
        func waitForOffset(_ y: CGFloat) {
            let end = Date().addingTimeInterval(6)
            while Date() < end && (web.isLoading || web.readingBookmark?.htmlScroll?.y != y) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            XCTAssertEqual(web.readingBookmark?.htmlScroll?.y, y)
        }
        web.show(url: url)
        waitForOffset(0)
        web.evaluateJavaScript("window.scrollTo(0, 620)")
        waitForOffset(620)
        let bookmark = try XCTUnwrap(web.readingBookmark)
        web.show(url: url, restoring: bookmark)
        waitForOffset(620)
        let scrolled = expectation(description: "The page actually scrolled after navigation")
        web.evaluateJavaScript("window.scrollY") { value, error in
            XCTAssertNil(error)
            XCTAssertEqual((value as? NSNumber)?.intValue, 620)
            scrolled.fulfill()
        }
        wait(for: [scrolled], timeout: 5)
        try "<body style='height:5000px'>new".write(to: url, atomically: true, encoding: .utf8)
        web.show(url: url, restoring: bookmark)
        waitForOffset(0)
        XCTAssertNil(web.window)
    }
}
