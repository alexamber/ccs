import CCSCore
import XCTest
@testable import CCSAskUni

final class PaletteHistoryTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var archive: Archive { Archive(directory: directory) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    @MainActor func testSingleRowSearchAcrossAnswerDraftAndTopic() async throws {
        let topic = try JSONDecoder().decode(SessionTopic.self, from: Data(#"{"name":"App","folder":"/topics/App"}"#.utf8))
        let turn = Turn(question: "Investigate the release", context: "MOB-214",
                        answer: Answer(summary: "Pilot delayed.",
                                       sections: [SectionText(heading: "Date", body: "Try again Friday.")]))
        let saved = Conversation(turns: [turn], kind: .saved, provider: .claude, sessionID: "abc", topicFolder: topic.folder)
        try archive.save(saved)
        try archive.save(Conversation(turns: [turn], kind: .quick, provider: .claude))
        let model = Workspace(archive: archive)
        model.openFromPalette(saved.id)
        model.draft.question = "Notify the team"
        model.draft.context = "Café de Paris"
        model.newQuestion(context: "Unrelated capture", origin: "Notes", image: Data([9]))
        let current = model.current
        let capture = model.draft
        let hits = model.historyEntries("FRIDAY cafe", providers: [.claude], topic: topic)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hits.map(\.id), [saved.id])
        XCTAssertEqual(hit.nativeKey, "claude:abc")
        XCTAssertEqual(hit.provider, .claude)
        XCTAssertEqual(hit.title, saved.title)
        XCTAssertEqual(hit.snippet, "Café de Paris")
        XCTAssertTrue(hit.draft)
        XCTAssertEqual(model.historyEntries("mob-214", providers: [.claude], topic: topic).map(\.id), [saved.id])
        XCTAssertTrue(model.historyEntries("", providers: [.codex], topic: topic).isEmpty)
        XCTAssertEqual(model.historyEntries("", providers: [.claude], topic: nil).count, 2)
        XCTAssertEqual(model.current, current)
        XCTAssertEqual(model.draft, capture)
        XCTAssertEqual(model.conversations[saved.id], saved)
        XCTAssertTrue(model.canAttach(to: hit.id))
        model.openFromPalette(hit.id)
        XCTAssertNil(model.draft.image)
        XCTAssertEqual(model.draft.context, "Café de Paris")
        XCTAssertTrue(model.jobs.isEmpty)
        model.openFromPalette(current)
        XCTAssertEqual(model.draft, capture)
    }

    @MainActor func testUnsentDraftProviderAndNoImplicitImageReplacement() async throws {
        let saved = Conversation(turns: [Turn(question: "Image A", context: "", answer: Answer(summary: "Looks good."))],
                                 provider: .claude)
        try archive.save(saved)
        let model = Workspace(archive: archive)
        model.openFromPalette(saved.id)
        model.draft.image = Data([1])
        model.preferred = .claude
        model.newQuestion(context: "Check tomorrow", origin: "Calendar", image: Data([2]))
        let draftID = model.current
        let rows = model.historyEntries("calendar", providers: [.claude], topic: nil)
        XCTAssertEqual(rows.map(\.id), [draftID])
        XCTAssertEqual(rows.first?.draft, true)
        XCTAssertEqual(rows.first?.snippet, "Calendar")
        model.draft.provider = .codex
        XCTAssertTrue(model.historyEntries("tomorrow", providers: [.claude], topic: nil).isEmpty)
        XCTAssertEqual(model.historyEntries("tomorrow", providers: [.codex], topic: nil).map(\.id), [draftID])
        XCTAssertFalse(model.canAttach(to: saved.id))
        model.openFromPalette(saved.id, attaching: true)
        XCTAssertEqual(model.current, draftID)
        XCTAssertEqual(model.draft.image, Data([2]))
        model.openFromPalette(saved.id)
        XCTAssertEqual(model.draft.image, Data([1]))
    }

    @MainActor func testTemporaryRequestOnlyWhileRunningOrNeedingAttention() async throws {
        let model = Workspace(archive: archive) { _, _, _, _, _, _ in Answer(summary: "A private answer") }
        model.isVisible = true
        model.draft.retention = .temporary
        model.draft.question = "Private request"
        let original = model.current
        func results() -> [PaletteEntry] { model.historyEntries("private", providers: [.codex], topic: nil) }
        XCTAssertTrue(results().isEmpty)
        model.submit()
        let job = try XCTUnwrap(model.jobs[original])
        XCTAssertEqual(results().map(\.id), [original])
        XCTAssertEqual(results().first?.running, true)
        XCTAssertEqual(results().first?.draft, false)
        model.newQuestion()
        await job.value
        XCTAssertEqual(results().first?.unread, true)
        model.openFromPalette(original)
        XCTAssertTrue(results().isEmpty)
        XCTAssertTrue(try archive.load().isEmpty)
    }

    @MainActor func testBackgroundFailureRefreshesFilteredHistoryAndKeepsActionAfterViewing() async throws {
        let model = Workspace(archive: archive) { _, _, _, _, _, _ in throw CCSError.message("Offline") }
        var changes = 0
        model.onChanged = { changes += 1 }
        model.draft.question = "Offline request"
        let id = model.current
        model.submit()
        await model.jobs[id]?.value
        XCTAssertEqual(changes, 2, "Publish the pending launch and then the failure")
        XCTAssertTrue(model.pending.contains(id))
        XCTAssertTrue(model.unread.contains(id))
        model.presented()
        XCTAssertFalse(model.unread.contains(id))
        XCTAssertTrue(model.pending.contains(id))
        let entry = try XCTUnwrap(model.historyEntries("offline", providers: [.codex], topic: nil).first)
        XCTAssertTrue(entry.failed)
        XCTAssertFalse(entry.running)
    }

    @MainActor func testTemporaryFailureIsRecoverableAcrossOtherDrafts() async throws {
        let model = Workspace(archive: archive) { _, _, _, _, _, _ in throw CCSError.message("Offline") }
        model.isVisible = true
        model.preferences.retention = .temporary
        model.draft.question = "Private request"
        let original = model.current
        model.submit()
        await model.jobs[original]?.value
        model.newQuestion(context: "Another selection", origin: "Mail")
        let rows = model.historyEntries("", providers: [.codex], topic: nil)
        XCTAssertEqual(rows.map(\.id), [original])
        XCTAssertEqual(rows.first?.failed, true)
        model.openFromPalette(original)
        XCTAssertEqual(model.draft.question, "Private request")
        XCTAssertEqual(model.warning, "Offline")
        model.banner(nil)
        XCTAssertTrue(model.historyEntries("", providers: [.codex], topic: nil).isEmpty)
        XCTAssertTrue(try archive.load().isEmpty)
    }

    @MainActor func testActionSearchHidesInternalPromptAndAvoidsRepeatingTitle() async throws {
        let turn = Turn(question: "INTERNAL_PROMPT", context: "Can we start?",
                        answer: Answer(summary: "Check coverage first."), origin: "Slack", quickAction: "Explain")
        let saved = Conversation(turns: [turn])
        try archive.save(saved)
        let controller = UniController(archiveDirectory: directory)
        let results = controller.historyEntries("start", providers: [.codex, .claude], topic: nil)
        XCTAssertEqual(results.first?.title, "Can we start?")
        XCTAssertEqual(results.first?.snippet, "Check coverage first.")
        XCTAssertEqual(controller.historyEntries("Explain", providers: [.claude], topic: nil).map(\.id), [saved.id])
        XCTAssertTrue(controller.historyEntries("INTERNAL_PROMPT", providers: [.codex, .claude], topic: nil).isEmpty)
    }
}
