import XCTest
import SwiftUI
@testable import CCSAskUni

final class WorkspaceTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var archive: Archive { Archive(directory: dir) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    @MainActor func testPanelHidesBeforePermissionPromptAndStaysHiddenUntilReopened() async {
        _ = NSApplication.shared
        let w = Workspace(archive: archive)
        let panel = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 40, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        w.onClose = { panel.orderOut(nil) }
        w.draft.question = "Keep this draft"
        w.setAccessVisible(true)
        w.presented()
        XCTAssertTrue(panel.isVisible)
        let prompt = expectation(description: "System prompt")
        w.handOffPermission {
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(w.isVisible)
            prompt.fulfill()
        }
        XCTAssertFalse(panel.isVisible)
        w.handOffPermission { XCTFail("Duplicate permission request") }
        await fulfillment(of: [prompt], timeout: 1)
        XCTAssertFalse(panel.isVisible)
        w.presented()
        XCTAssertTrue(w.showingAccess)
        XCTAssertEqual(w.draft.question, "Keep this draft")
    }

    @MainActor func testThreadRestartSearchFollowUpAndDelete() async throws {
        let first = Workspace(archive: archive) { previous, question, context, image, web, format in
            XCTAssertTrue(previous.isEmpty)
            XCTAssertFalse(web)
            XCTAssertEqual(question, "Summarize this")
            XCTAssertEqual(image, Data([3]))
            return Answer(summary: "Stay at ten percent.", sections: [SectionText(heading: "Criterion", body: "Wait thirty minutes.")])
        }
        first.newQuestion(context: "MOB-214 @ noon", origin: "Test", image: Data([3]))
        first.draft.question = "Summarize this"
        first.draft.webChoice = .off
        first.submit()
        await first.jobs[first.current]?.value
        XCTAssertNil(first.draft.webChoice)
        XCTAssertNil(first.draft.image)
        let id = first.current
        let restored = Workspace(archive: archive) { previous, question, _, image, web, _ in
            XCTAssertEqual(previous.count, 1)
            XCTAssertEqual(previous.first?.answer.summary, "Stay at ten percent.")
            XCTAssertEqual(question, "Make it shorter")
            XCTAssertNil(image)
            XCTAssertFalse(web)
            return Answer(summary: "At least until 12:30.")
        }
        let query = "mob-214 THIRTY"
        let firstResult = try XCTUnwrap(restored.historyEntries(query, providers: [.codex], topic: nil).first)
        XCTAssertEqual(firstResult.id, id)
        restored.openFromPalette(firstResult.id, query: query)
        XCTAssertEqual(restored.current, id)
        restored.draft.question = "Make it shorter"
        restored.submit()
        await restored.jobs[id]?.value
        let conversation = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(conversation.turns.count, 2)
        let hit = try XCTUnwrap(restored.historyEntries("ten percent", providers: [.codex], topic: nil).first)
        restored.openFromPalette(hit.id, query: "ten percent")
        XCTAssertEqual(restored.matchTurn, conversation.turns.first?.id)
        restored.deleteCurrent()
        XCTAssertTrue(try archive.load().isEmpty)
    }

    @MainActor func testMultipleJobsDraftCancellationAndUnread() async throws {
        let w = Workspace(archive: archive) { _, question, _, _, _, _ in
            try await Task.sleep(for: .milliseconds(36))
            return Answer(summary: question + " answered")
        }
        w.isVisible = true
        w.draft.question = "Proofread"
        let one = w.current
        w.submit()
        w.newQuestion()
        w.draft.question = "Translate"
        let two = w.current
        w.submit()
        w.cancel()
        XCTAssertFalse(w.busy)
        await w.jobs[one]?.value
        XCTAssertEqual(w.current, two)
        XCTAssertEqual(w.draft.question, "Translate")
        XCTAssertTrue(w.unread.contains(one))
        let rows = w.historyEntries("", providers: [.codex], topic: nil)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter(\.unread).map(\.id), [one])
        XCTAssertEqual(rows.filter(\.draft).map(\.id), [two])
        w.openFromPalette(one)
        XCTAssertTrue(w.unread.isEmpty)
        XCTAssertEqual(w.thread?.turns.first?.answer.summary, "Proofread answered")
        XCTAssertEqual(try archive.load().count, 1)
    }

    @MainActor func testRetryKeepsContext() async {
        let w = Workspace(archive: archive) { _, _, _, _, _, _ in throw Provider.Failure.network }
        w.newQuestion(context: "Selected text", origin: "Notes")
        w.draft.question = "Fix grammar"
        w.submit()
        await w.jobs[w.current]?.value
        XCTAssertEqual(w.warning, Provider.Failure.network.localizedDescription)
        XCTAssertEqual(w.draft.question, "Fix grammar")
        XCTAssertEqual(w.draft.context, "Selected text")
        XCTAssertNil(w.thread)
        XCTAssertTrue(w.draft.ready)
    }

    @MainActor func testNativePanel() async throws {
        _ = NSApplication.shared
        let w = Workspace(archive: archive) { _, _, _, _, _, _ in
            Answer(summary: "Keep Android at 10% for now. Timeouts reached 2.4%, above the 1% limit. Check the last 30 minutes again before noon.",
                   sections: [SectionText(heading: "Release checklist", body: "Confirm the latest measurement.")])
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 554, height: 245), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PanelView(model: w))
        host.sizingOptions = []
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        w.isVisible = true
        func snapshot(_ name: String) async throws {
            panel.setContentSize(NSSize(width: 554, height: w.panelHeight))
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            guard let path = ProcessInfo.processInfo.environment["ASK_UNI_TEST_SNAPSHOTS"] else { return }
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name+".png"))
        }
        try await snapshot("start")
        w.setAccessVisible(true)
        try await snapshot("permissions")
        w.escape()
        XCTAssertFalse(w.showingAccess)
        w.newQuestion(context: "Are we good to ramp at noon? Timeouts at 2.4% vs a 1% limit.", origin: "Slack")
        try await snapshot("suggest")
        w.draft.question = "Summarize this selection"
        w.setAccessVisible(true)
        w.setAccessVisible(false)
        XCTAssertEqual(w.draft.question, "Summarize this selection")
        try await snapshot("selection")
        w.submit()
        await w.jobs[w.current]?.value
        XCTAssertEqual(w.thread?.retention, .quick)
        XCTAssertTrue(w.isVisible)
        try await snapshot("answer")
        w.newQuestion()
        w.draft.question = "Another draft"
        try await snapshot("draft")
        XCTAssertEqual(w.historyEntries("", providers: [.codex], topic: nil).count, 2)
        panel.orderOut(nil)
    }
}

extension WorkspaceTests {
    @MainActor func testAttachingSelectionPreservesWebOffFromEitherDraft() async throws {
        let w = Workspace(archive: archive) { _, _, _, _, _, _ in Answer(summary: "Draft") }
        w.draft.question = "Proofread"
        let target = w.current
        w.submit()
        await w.jobs[target]?.value
        for sourceOff in [true, false] {
            w.draft.webChoice = sourceOff ? .on : .off
            w.newQuestion(context: "Selected text", origin: "Test")
            w.draft.question = "Search the web"
            w.draft.webChoice = sourceOff ? .off : .on
            XCTAssertTrue(w.canAttach(to: target))
            w.openFromPalette(target, attaching: true)
            XCTAssertEqual(w.current, target)
            XCTAssertEqual(w.draft.webChoice, .off)
            XCTAssertFalse(w.plan.web)
            XCTAssertFalse(w.plan.automaticWeb)
        }
    }

    @MainActor func testSelectionCanJoinOldThreadWithoutSubmitting() async throws {
        let w = Workspace(archive: archive) { _, _, _, _, _, _ in Answer(summary: "Pilot delayed.") }
        w.newQuestion(context: "Support coverage is limited", origin: "Slack")
        w.quick("Summarize", prompt: "Summarize this selection in a few sentences.")
        let original = w.current
        await w.jobs[original]?.value
        XCTAssertEqual(w.thread?.title, "Support coverage is limited")
        w.draft.question = "What changed?"
        w.newQuestion(context: "Two additional engineers are now available.", origin: "Notes")
        w.draft.web = true
        let target = try XCTUnwrap(w.historyEntries("Slack", providers: [.codex], topic: nil).first)
        XCTAssertEqual(target.id, original)
        XCTAssertTrue(w.canAttach(to: target.id))
        w.openFromPalette(target.id, query: "Slack", attaching: true)
        XCTAssertEqual(w.current, original)
        XCTAssertFalse(w.draft.web)
        XCTAssertEqual(w.draft.question, "What changed?")
        XCTAssertTrue(w.draft.context.contains("engineers"))
        XCTAssertEqual(w.thread?.turns.count, 1)
        XCTAssertTrue(w.jobs.isEmpty)
        XCTAssertEqual(w.historyEntries("", providers: [.codex], topic: nil).map(\.id), [original])
    }

    @MainActor func testComposerReturnSubmitsAndResultCanBeReopened() async throws {
        _ = NSApplication.shared
        let w = Workspace(archive: archive) { _, question, _, _, _, _ in Answer(summary: "Understood " + question) }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 554, height: 245), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PanelView(model: w))
        host.sizingOptions = []
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        w.isVisible = true
        func editor(_ view: NSView) -> Composer.Editor? {
            if let editor = view as? Composer.Editor { return editor }
            for child in view.subviews { if let entry = editor(child) { return entry } }
            return nil
        }
        try await Task.sleep(for: .milliseconds(90))
        host.layoutSubtreeIfNeeded()
        let input = try XCTUnwrap(editor(host))
        XCTAssertTrue(panel.makeFirstResponder(input))
        input.insertText("Fix typos", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(w.draft.question, "Fix typos")
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        input.keyDown(with: enter)
        await w.jobs[w.current]?.value
        XCTAssertEqual(w.thread?.turns.first?.answer.summary, "Understood Fix typos")
        w.newQuestion()
        let found = try XCTUnwrap(w.historyEntries("Understood", providers: [.codex], topic: nil).first)
        XCTAssertEqual(found.snippet, "Understood Fix typos")
        w.openFromPalette(found.id, query: "Understood")
        XCTAssertEqual(w.matchTurn, w.thread?.turns.first?.id)
        XCTAssertEqual(w.thread?.title, "Fix typos")
        panel.orderOut(nil)
    }
}
