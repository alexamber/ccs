import SwiftUI
import XCTest
@testable import CCSAskUni

final class RequestControlsTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    @MainActor func testAutoShowsEffectiveProviderAndConsequentialChanges() {
        let model = Workspace(archive: Archive(directory: dir))
        model.preferred = .codex
        let initial = RequestSummary(model)
        XCTAssertEqual(initial.provider, "Codex")
        XCTAssertEqual(initial.effort, "Auto")
        XCTAssertNil(initial.historyBadge)
        XCTAssertNil(initial.webBadge)
        XCTAssertNil(initial.formatBadge)
        model.draft.question = "Look up the latest version in public docs"
        let lookup = RequestSummary(model)
        XCTAssertEqual(lookup.historyBadge, "Workspace")
        XCTAssertEqual(lookup.webBadge, "Web")
        XCTAssertTrue(lookup.help.contains("Search terms"))
        model.draft.webChoice = .off
        XCTAssertEqual(RequestSummary(model).webBadge, "Web off")
        model.draft = Draft(question: "Fix typos", context: "Selected text")
        XCTAssertEqual(RequestSummary(model).historyBadge, "Quick ask")
        model.draft.retention = .saved
        XCTAssertEqual(RequestSummary(model).historyBadge, "Workspace")
    }

    @MainActor func testSelectionShowsWhereReturnWillSendBeforeSubmission() {
        let model = Workspace(archive: Archive(directory: dir))
        XCTAssertEqual(Retention.destinations, [.auto, .saved, .temporary])
        model.draft = Draft(context: "A short selection")
        XCTAssertEqual(RequestSummary(model).historyBadge, "Workspace")
        model.draft.question = "Summarize this selection"
        XCTAssertEqual(RequestSummary(model).historyBadge, "Quick ask")
        model.draft.question = "Find my Slack action items from the past three days"
        XCTAssertEqual(RequestSummary(model).historyBadge, "Workspace")
        XCTAssertTrue(model.jobs.isEmpty)
    }

    @MainActor func testResetOverridesKeepsDraftAndUserDefaults() {
        let model = Workspace(archive: Archive(directory: dir))
        model.preferences.provider = .codex
        model.preferences.effort = .medium
        let original = Draft(question: "Summarize", context: "Text", image: Data([3]), origin: "Mail")
        model.draft = original
        model.draft.provider = .claude
        model.draft.effort = .xhigh
        model.draft.format = .html
        model.draft.retention = .temporary
        model.draft.webChoice = .on
        let custom = RequestSummary(model)
        XCTAssertEqual(custom.provider, "Claude")
        XCTAssertEqual(custom.effort, "Extra high")
        XCTAssertEqual(custom.historyBadge, "Temporary")
        XCTAssertEqual(custom.webBadge, "Web")
        XCTAssertEqual(custom.formatBadge, "HTML")
        XCTAssertTrue(model.draft.hasRequestOverrides)
        model.draft.resetRequestOverrides()
        XCTAssertEqual(model.draft, original)
        XCTAssertFalse(model.draft.hasRequestOverrides)
        XCTAssertEqual(RequestSummary(model).provider, "Codex")
        XCTAssertEqual(RequestSummary(model).effort, "Medium")
    }

    @MainActor func testQuickFollowUpShowsPromotionBeforeSending() async throws {
        _ = NSApplication.shared
        let archive = Archive(directory: dir)
        let item = Conversation(turns: [Turn(question: "Fix typos", context: "Ready?", answer: Answer(summary: "Ready?"))],
                                kind: .quick, provider: .claude)
        try archive.save(item)
        let model = Workspace(archive: archive)
        model.open(item.id)
        model.draft.question = "Check Jira and compare with the latest public documentation"
        model.draft.webChoice = .on
        model.draft.effort = .xhigh
        model.draft.format = .html
        let promoted = RequestSummary(model)
        XCTAssertEqual(promoted.provider, "Claude")
        XCTAssertEqual(promoted.historyBadge, "Workspace")
        XCTAssertTrue(promoted.help.contains("earlier text"))
        XCTAssertTrue(model.jobs.isEmpty)
        if let folder = ProcessInfo.processInfo.environment["ASK_UNI_TEST_SNAPSHOTS"] {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 554, height: model.panelHeight),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: PanelView(model: model))
            host.sizingOptions = []
            panel.contentView = host
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("request-options.png"))
        }
        model.draft.retention = .quick
        XCTAssertEqual(RequestSummary(model).historyBadge, "Workspace")
        model.draft = Draft(question: "Shorter")
        XCTAssertEqual(RequestSummary(model).historyBadge, "Quick ask")
    }
}
