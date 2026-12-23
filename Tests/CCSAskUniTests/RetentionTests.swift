import CCSCore
import Foundation
import XCTest
@testable import CCSAskUni

final class RetentionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var archive: Archive { Archive(directory: root.appendingPathComponent("Ask Uni")) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    @MainActor private func workspace() -> Workspace {
        let model = Workspace(archive: archive)
        model.environment = ["HOME": root.path, "PATH": ""]
        model.isVisible = true
        model.native = { _ in throw CCSError.message("Unexpected provider invocation") }
        return model
    }

    /// Replace only the final boundary to the installed model clients.
    @MainActor private func ask(_ model: Workspace, _ question: String) async throws -> UniRequest {
        var sent: UniRequest?
        model.native = { request in
            sent = request
            XCTAssertFalse(request.durable)
            return UniResponse(answer: Answer(summary: "Answer to " + request.question),
                               usage: UniUsage(milliseconds: 35, input: 12, output: 4, effort: request.effort))
        }
        model.draft.question = question
        model.submit()
        let job = try XCTUnwrap(model.jobs[model.current])
        await job.value
        XCTAssertNil(model.warning)
        return try XCTUnwrap(sent)
    }

    private static func session(_ ask: TerminalAsk) -> Session {
        Session(id: ask.sessionID ?? UUID().uuidString.lowercased(), cwd: ask.directory.path,
                title: ask.title, provider: ask.provider)
    }

    @MainActor private func start(_ model: Workspace, _ question: String) async throws -> TerminalAsk {
        var requests = [TerminalAsk]()
        model.native = { _ in
            XCTFail("Terminal work must skip the inline provider")
            throw CCSError.message("Unexpected inline request")
        }
        model.startSession = { ask in
            requests.append(ask)
            return Self.session(ask)
        }
        model.draft.question = question
        model.submit()
        XCTAssertFalse(model.isVisible)
        let job = try XCTUnwrap(model.jobs[model.current])
        await job.value
        XCTAssertNil(model.warning)
        XCTAssertEqual(requests.count, 1)
        return try XCTUnwrap(requests.first)
    }

    @MainActor func testRepeatedEditsHandOffOnceWithPriorTextThenReopenTheSameSession() async throws {
        for provider in [CCSCore.Provider.codex, .claude] {
            let model = workspace()
            model.preferred = provider == .codex ? .codex : .claude
            model.newQuestion(context: "Investigate MOB-214 in Jira and post a message", origin: "Slack", image: Data([1]))
            let localID = model.current
            model.draft.effort = .medium
            model.draft.retention = .quick
            let initial = try await ask(model, "Fix typos")
            XCTAssertEqual(initial.provider, provider)
            XCTAssertFalse(initial.durable)
            XCTAssertTrue(initial.turns.isEmpty)
            XCTAssertFalse(initial.web)
            XCTAssertEqual(initial.effort, "medium")
            XCTAssertFalse(FileManager.default.fileExists(atPath: initial.directory.path))

            for index in 1...9 {
                model.attach("Edit sample \(index)", origin: "Notes")
                let edit = try await ask(model, "Make it shorter")
                XCTAssertFalse(edit.durable)
                XCTAssertEqual(edit.effort, "low")
                XCTAssertNil(edit.image)
            }
            let quick = try XCTUnwrap(model.thread)
            XCTAssertEqual(quick.retention, .quick)
            XCTAssertEqual(quick.turns.count, 10)
            XCTAssertNil(quick.nativeKey)
            XCTAssertNil(quick.directory)

            let question = "Verify this against Jira and draft a reply"
            let request = try await start(model, question)
            XCTAssertNil(request.sessionID)
            XCTAssertNil(request.image)
            XCTAssertEqual(request.provider, provider)
            XCTAssertEqual(request.effort, "high")
            XCTAssertTrue(request.text.contains(question))
            XCTAssertTrue(request.text.contains("MOB-214"))
            XCTAssertTrue(request.text.contains("Answer to Fix typos"))
            for index in 1...9 { XCTAssertTrue(request.text.contains("Edit sample \(index)")) }
            XCTAssertEqual(model.current, localID)
            let saved = try XCTUnwrap(model.thread)
            XCTAssertEqual(saved.retention, .saved)
            XCTAssertNotNil(saved.sessionID)
            XCTAssertEqual(saved.directory, request.directory.path)
            XCTAssertEqual(saved.turns, quick.turns)
            XCTAssertEqual(saved.workspaceRequest?.question, question)
            XCTAssertEqual(saved.workspaceRequest?.pending, false)
            XCTAssertTrue(model.pending.isEmpty)
            XCTAssertFalse(model.draft.ready)

            let reopened = workspace()
            reopened.preferred = provider == .codex ? .claude : .codex
            let matches = reopened.historyEntries("MOB-214 verify", providers: [provider], topic: nil)
            XCTAssertEqual(matches.map(\.id), [localID])
            XCTAssertEqual(matches.first?.nativeKey, saved.nativeKey)
            var opened: Session?
            reopened.onOpen = { session, url in
                XCTAssertNil(url)
                opened = session
                return true
            }
            reopened.startSession = { _ in
                XCTFail("Reopening must never replay the request")
                throw CCSError.message("Unexpected start")
            }
            XCTAssertTrue(reopened.openSession(localID))
            XCTAssertEqual(opened?.key, saved.nativeKey)
            XCTAssertEqual(opened?.cwd, saved.directory)
            XCTAssertEqual(reopened.conversations[localID]?.turns, quick.turns)
        }
    }

    @MainActor func testTemporarySkipsStorageAndDisappearsOnLeaving() async throws {
        let model = workspace()
        model.preferences.retention = .saved
        model.draft.retention = .temporary
        let first = try await ask(model, "Investigate this")
        let follow = try await ask(model, "What changed?")
        XCTAssertFalse(first.durable)
        XCTAssertFalse(follow.durable)
        XCTAssertNil(follow.sessionID)
        XCTAssertEqual(follow.turns.map(\.question), ["Investigate this"])
        XCTAssertTrue(try archive.load().isEmpty)
        let id = model.current
        XCTAssertTrue(model.historyEntries("", providers: [.codex], topic: nil).isEmpty)
        XCTAssertTrue(model.historyEntries("Investigate", providers: [.codex], topic: nil).isEmpty)
        model.newQuestion()
        XCTAssertNil(model.conversations[id])
        let fresh = try await start(model, "Fix typos")
        XCTAssertNil(fresh.sessionID)
        XCTAssertFalse(fresh.text.contains("Investigate this"))
        XCTAssertFalse(fresh.text.contains("What changed?"))
        XCTAssertTrue(try XCTUnwrap(model.thread).turns.isEmpty)
        XCTAssertEqual(try archive.load().map(\.id), [model.current])
    }

    @MainActor func testQuickAsksRemainSearchableAndPinningSurvivesRestart() async throws {
        let model = workspace()
        model.newQuestion(context: "Unique needle", origin: "Notes")
        let quickID = model.current
        model.draft.retention = .quick
        _ = try await ask(model, "Proofread")
        model.newQuestion()
        _ = try await start(model, "Research the rollout")
        let savedID = model.current
        let entries = model.historyEntries("", providers: [.codex], topic: nil)
        XCTAssertEqual(entries.filter(\.quick).map(\.id), [quickID])
        XCTAssertEqual(entries.filter { !$0.quick }.map(\.id), [savedID])
        XCTAssertEqual(model.historyEntries("needle", providers: [.codex], topic: nil).map(\.id), [quickID])
        XCTAssertTrue(model.historyEntries("needle", providers: [.claude], topic: nil).isEmpty)

        model.openFromPalette(quickID)
        model.togglePin()
        let restored = workspace()
        let pinned = restored.historyEntries("", providers: [.codex], topic: nil)
        XCTAssertFalse(pinned.contains(where: \.quick))
        XCTAssertEqual(pinned.first?.id, quickID)
        XCTAssertEqual(pinned.first?.pinned, true)
        restored.openFromPalette(quickID)
        restored.togglePin()
        XCTAssertEqual(restored.thread?.retention, .saved)
    }

    @MainActor func testExpiryRemovesOnlyQuickAsksAndTheirBriefsAtSevenDays() async throws {
        let turn = Turn(question: "Fix this", context: "Text", answer: Answer(summary: "Fixed."))
        let now = Date()
        let quick = Conversation(turns: [turn], updated: now, kind: .quick)
        let legacy = Conversation(updated: .distantPast)
        let pinned = Conversation(updated: .distantPast, kind: .quick, pinned: true)
        let filed = Conversation(updated: .distantPast, kind: .quick, topicFolder: "/example/topic")
        let native = Conversation(updated: .distantPast, kind: .quick, provider: .codex, sessionID: UUID().uuidString)
        let protected = [legacy, pinned, filed, native]
        for item in protected + [quick] { try archive.save(item) }
        let brief = try archive.brief(for: turn)
        let model = workspace()
        let deadline = now.addingTimeInterval(7 * 86400)
        model.expire(now: deadline.addingTimeInterval(-1))
        XCTAssertNotNil(model.conversations[quick.id])
        model.expire(now: deadline)
        XCTAssertFalse(FileManager.default.fileExists(atPath: brief.path))
        XCTAssertEqual(Set(model.conversations.keys), Set(protected.map(\.id)))
        XCTAssertEqual(Set(try archive.load().map(\.id)), Set(protected.map(\.id)))
    }

    @MainActor func testManualKeepAndPendingDraftProtectShortLivedConversations() async throws {
        let model = workspace()
        model.preferences.quickDays = 1
        model.draft.retention = .quick
        _ = try await ask(model, "Fix typos")
        let follow = try await ask(model, "Shorter")
        XCTAssertFalse(follow.durable)
        model.draft.question = "Unsent follow-up"
        model.close()
        let future = Date().addingTimeInterval(2 * 86400)
        model.expire(now: future)
        XCTAssertEqual(model.thread?.retention, .quick)
        model.keep()
        model.draft.question = ""
        model.expire(now: future)
        XCTAssertEqual(model.thread?.retention, .saved)
        XCTAssertEqual(try archive.load().first?.retention, .saved)
    }

    @MainActor func testFailedLaunchKeepsTheOriginalExchangeForRetry() async throws {
        let model = workspace()
        model.draft.retention = .quick
        _ = try await ask(model, "Fix typos")
        let original = try XCTUnwrap(model.thread)
        model.startSession = { _ in throw CCSError.message("Simulation unavailable") }
        model.draft.question = "Verify with Jira"
        model.submit()
        await model.jobs[original.id]?.value
        XCTAssertEqual(model.pending, [original.id])
        XCTAssertEqual(try archive.load(), [original])
        let entry = try XCTUnwrap(model.historyEntries("", providers: [.codex], topic: nil).first)
        XCTAssertTrue(entry.failed)
        XCTAssertFalse(entry.quick)
        XCTAssertEqual(entry.id, original.id)
        model.openFromPalette(entry.id)
        XCTAssertEqual(model.pending, [original.id])
        XCTAssertEqual(model.draft.question, "Verify with Jira")
        let retry = try await start(model, model.draft.question)
        XCTAssertTrue(retry.text.contains("Answer to Fix typos"))
        XCTAssertEqual(model.thread?.turns, original.turns)
        XCTAssertTrue(model.pending.isEmpty)
        let key = try XCTUnwrap(model.thread?.nativeKey)
        model.ownsSession = { $0 == key }
        var reopened: String?
        model.onOpen = { session, _ in reopened = session?.key; return true }
        model.submit()
        XCTAssertFalse(model.busy)
        XCTAssertEqual(reopened, key)
        XCTAssertNil(model.warning)
        XCTAssertEqual(model.thread?.turns, original.turns)
    }

    @MainActor func testExpandQuickAskPreparesReviewAndSavedSessionOpensExactProviderID() async throws {
        let model = workspace()
        model.newQuestion(context: "Example text", origin: "Test")
        model.draft.retention = .quick
        _ = try await ask(model, "Fix typos")
        var openedSession: Session?
        var handoff: URL?
        model.onOpen = { session, url in
            openedSession = session
            handoff = url
            return true
        }
        model.openInCCS()
        XCTAssertEqual(model.thread?.retention, .saved)
        XCTAssertNil(openedSession)
        let review = try String(contentsOf: XCTUnwrap(handoff), encoding: .utf8)
        XCTAssertTrue(review.contains("Example text"))
        XCTAssertTrue(review.contains("Answer to Fix typos"))
        XCTAssertFalse(model.busy)
        model.isVisible = true
        let request = try await start(model, "Check current public documentation")
        XCTAssertTrue(request.text.contains("Answer to Fix typos"))
        let key = try XCTUnwrap(model.thread?.nativeKey)
        model.openInCCS()
        XCTAssertNil(handoff)
        XCTAssertEqual(openedSession?.key, key)
        XCTAssertEqual(openedSession?.cwd, model.thread?.directory)
    }

    @MainActor func testFilingQuickAskPreparesExplicitLinkForFirstDurableTurn() async throws {
        let model = workspace()
        let folder = root.appendingPathComponent("ccs-topics/Mobile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = TopicLibrary(environment: model.environment)
        let topic = try XCTUnwrap(library.load().topics.first)
        model.newQuestion(context: "Mobile MOB-214", origin: "Slack")
        model.draft.retention = .quick
        _ = try await ask(model, "Fix typos")
        XCTAssertNil(model.thread?.topicFolder)
        let turn = try XCTUnwrap(model.thread?.turns.first)
        let linked = expectation(description: "Saved local association")
        model.onChanged = { [weak model] in
            model?.onChanged = {}
            linked.fulfill()
        }
        model.saveTopic(.conversation, turn: turn, topic: topic, finding: "")
        await fulfillment(of: [linked], timeout: 3)
        XCTAssertEqual(model.thread?.retention, .saved)
        XCTAssertNil(model.thread?.nativeKey)
        XCTAssertEqual(try archive.load().first?.topicFolder, topic.folder)
        let resumed = workspace()
        resumed.openFromPalette(model.current)
        let request = try await start(resumed, "Investigate this")
        XCTAssertTrue(request.text.contains(turn.answer.summary))
        XCTAssertEqual(resumed.thread?.turns, [turn])
        let session = Session(id: try XCTUnwrap(resumed.thread?.sessionID), cwd: request.directory.path, provider: request.provider)
        XCTAssertEqual(try library.load().topic(for: session), topic)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @MainActor func testBackgroundLaunchLeavesNewDraftAloneAndCreatesOneHistoryLink() async throws {
        let model = workspace()
        _ = try await ask(model, "Fix grammer")
        let first = model.current
        model.draft.question = "What caused the outage?"
        model.draft.retention = .quick
        XCTAssertTrue(model.plan.useTerminal)
        model.startSession = { Self.session($0) }
        model.submit()
        let job = try XCTUnwrap(model.jobs[first])
        model.newQuestion()
        model.isVisible = true
        model.draft.question = "Another draft"
        await job.value
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(model.draft.question, "Another draft")
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.unread.contains(first))
        XCTAssertTrue(model.pending.isEmpty)
        let rows = model.historyEntries("outage", providers: [.codex], topic: nil)
        XCTAssertEqual(rows.map(\.id), [first])
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.nativeKey, try XCTUnwrap(model.conversations[first]?.nativeKey))
        XCTAssertFalse(row.unread)
        XCTAssertFalse(row.running)
        XCTAssertFalse(row.draft)
        XCTAssertFalse(row.quick)
    }

    @MainActor func testFailedLocalSavePreservesTheRunningSessionWithoutResubmitting() async throws {
        let model = workspace()
        _ = try await ask(model, "Shorten this")
        let original = model.current
        // Block replacement of the history snapshot after launch.
        let snapshot = root.appendingPathComponent("Ask Uni/" + original.uuidString + ".json")
        try FileManager.default.moveItem(at: snapshot, to: snapshot.appendingPathExtension("backup"))
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
        var starts = 0
        model.startSession = { ask in
            starts += 1
            return Self.session(ask)
        }
        model.draft.question = "Check Jira"
        model.submit()
        await model.jobs[original]?.value
        XCTAssertNotNil(model.warning)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.draft.ready)
        XCTAssertEqual(model.thread?.turns.count, 1)
        let key = try XCTUnwrap(model.thread?.nativeKey)
        let row = try XCTUnwrap(model.historyEntries("", providers: [.codex], topic: nil).first)
        XCTAssertTrue(row.failed)
        XCTAssertEqual(row.nativeKey, key)
        var opened: String?
        model.onOpen = { session, _ in opened = session?.key; return true }
        model.submit()
        XCTAssertEqual(opened, key)
        XCTAssertEqual(starts, 1)
    }
}
