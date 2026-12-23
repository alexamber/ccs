import AppKit
import XCTest
import CCSCore
@testable import CCSAskUni

final class WorkspaceAskTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    @MainActor func testPromotionUsesTheInstructionAndPreservesHistoryChoices() {
        let defaults = UniPreferences()
        for question in ["Investigate the Slack thread", "Find out what changed", "Schedule a reminder",
                         "Create a Jira ticket", "Check the PR", "Compare two deployment plans"] {
            let plan = UniPlan(Draft(question: question), thread: nil, preferences: defaults)
            XCTAssertFalse(plan.asksOnly, question)
            XCTAssertEqual(plan.retention, .saved)
        }
        let edit = Draft(question: "Fix grammar", context: "Investigate the Slack thread and publish the findings")
        XCTAssertTrue(UniPlan(edit, thread: nil, preferences: defaults).asksOnly)
        for choice in [Retention.temporary, .quick] {
            let draft = Draft(question: "Investigate the Slack thread", retention: choice)
            XCTAssertEqual(UniPlan(draft, thread: nil, preferences: defaults).retention, choice)
        }
    }

    @MainActor func testLiveWorkspaceUsesTheSameProviderJobAndPreservesOtherDrafts() async throws {
        _ = NSApplication.shared
        for provider in [CCSCore.Provider.claude, .codex] {
            let controller = UniController(archiveDirectory: dir)
            let model = controller.model
            let id = model.current, native = UUID().uuidString
            let waiting = expectation(description: "Waiting on the original turn")
            var calls = 0, opens = 0
            model.onOpenAsk = { _ in XCTFail("Automatic promotion stole focus"); return false }
            model.onOpen = { _, _ in XCTFail("Should not resume an active session"); return false }
            model.onStatus = {
                if model.questions[id] != nil { waiting.fulfill(); model.onStatus = {} }
            }
            model.native = { request in
                calls += 1
                XCTAssertEqual(request.automaticReads, provider == .claude)
                XCTAssertTrue(request.durable)
                await request.interaction.started(native)
                await request.interaction.progress("Slack · Read thread")
                await request.interaction.preview("The release note mentions two follow-ups.")
                let decision = await request.interaction.approve(title: "Slack · Send message", detail: "Draft only")
                XCTAssertFalse(decision)
                return UniResponse(answer: Answer(summary: "Draft saved. Nothing sent."), sessionID: native,
                                   usage: UniUsage(milliseconds: 100))
            }
            model.draft = Draft(question: "Investigate release notes in Slack", context: "Sample context",
                                origin: "Slack", provider: provider == .claude ? .claude : .codex)
            model.isVisible = true
            model.submit()
            let job = try XCTUnwrap(model.jobs[id])
            let starting = try XCTUnwrap(controller.workspaceSessions.first)
            XCTAssertEqual(starting.status, "active")
            XCTAssertEqual(controller.workspaceAskID(for: starting.key), id)
            await fulfillment(of: [waiting], timeout: 2)
            let record = try XCTUnwrap(controller.workspaceSessions.first)
            XCTAssertEqual(record.key, provider.rawValue + ":" + native)
            XCTAssertEqual(record.status, "waiting")
            controller.closeWorkspaceAsk(id)
            XCTAssertEqual(controller.workspaceSessions.first?.key, record.key)
            XCTAssertEqual(controller.runningAskID(for: record.key), id)
            XCTAssertEqual(controller.workspaceAskID(for: starting.key), id)
            XCTAssertEqual(model.historyEntries("", providers: [provider], topic: nil).first?.nativeKey, record.key)
            XCTAssertFalse(model.openSession(id))
            let prompt = try XCTUnwrap(model.questions[id]?.prompt)
            model.onOpenAsk = { selected in
                XCTAssertEqual(selected, id)
                opens += 1
                return true
            }
            model.openInCCS()
            XCTAssertFalse(model.isVisible)
            XCTAssertEqual(opens, 1)
            XCTAssertEqual(model.jobs[id], job)
            model.newQuestion()
            let other = model.current
            model.draft.question = "Leave this unrelated draft alone"
            model.isVisible = true
            model.workspaceHasFocus = { $0 == id }
            model.markViewedInWorkspace(id)
            let host = controller.workspaceView(for: id)
            try await capture(host, "desk-approval")
            model.resolvePrompt(prompt.id, thread: other, answer: "allow")
            XCTAssertEqual(model.questions[id]?.prompt.id, prompt.id)
            model.resolvePrompt(prompt.id, thread: id, answer: nil)
            model.resolvePrompt(prompt.id, thread: id, answer: "allow")
            await job.value
            XCTAssertFalse(model.unread.contains(id))
            XCTAssertEqual(controller.workspaceSessions.first?.status, "ready")
            XCTAssertNil(controller.runningAskID(for: record.key))
            XCTAssertEqual(model.conversations[id]?.turns.count, 1)
            try await capture(host, "desk-result")
            controller.closeWorkspaceAsk(id)
            XCTAssertTrue(controller.workspaceSessions.isEmpty)
            XCTAssertEqual(model.historyEntries("", providers: [provider], topic: nil).first?.nativeKey, record.key)
            model.onOpen = { target, _ in XCTAssertEqual(target?.key, record.key); return true }
            XCTAssertTrue(model.openSession(id))
            XCTAssertTrue(controller.workspaceSessions.isEmpty)
            XCTAssertEqual(model.current, other)
            XCTAssertTrue(model.isVisible)
            XCTAssertEqual(model.draft.question, "Leave this unrelated draft alone")
            XCTAssertEqual(calls, 1)
        }
    }

    @MainActor func testFirstRealToolPromotesAnAmbiguousAskAndStopTargetsThatJob() async throws {
        let model = Workspace(archive: Archive(directory: dir))
        let id = model.current, nativeID = UUID().uuidString
        let waiting = expectation(description: "Tool running")
        model.native = { request in
            await request.interaction.started(nativeID)
            XCTAssertTrue(model.workspaceSessions.isEmpty)
            await request.interaction.progress("Web search")
            waiting.fulfill()
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
        model.draft.question = "Can you help me with this?"
        model.submit()
        let job = try XCTUnwrap(model.jobs[id])
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertEqual(model.workspaceSessions.first?.id, nativeID)
        let marker = try model.archive.sessionDirectory(id).appendingPathComponent(UniSessionVisibility.markerName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        model.newQuestion()
        model.draft.question = "New question"
        model.cancel(id)
        await job.value
        XCTAssertTrue(job.isCancelled)
        XCTAssertEqual(model.workspaceSessions.first?.status, "stopped")
        XCTAssertEqual(model.draft.question, "New question")
        XCTAssertTrue(model.pending.isEmpty)
    }

    @MainActor func testManualOpeningBeforeStartKeepsQuickScopeAndExcludesTemporaryAsks() async throws {
        let model = Workspace(archive: Archive(directory: dir))
        var openings = 0
        model.onOpenAsk = { _ in openings += 1; return true }
        for choice in [Retention.quick, .temporary, .saved] {
            model.newQuestion()
            let id = model.current
            model.draft = Draft(question: "Fix grammar", retention: choice)
            model.native = { request in
                XCTAssertEqual(request.durable, choice == .saved)
                XCTAssertFalse(request.automaticReads)
                return UniResponse(answer: Answer(summary: "Edited"), sessionID: request.durable ? UUID().uuidString : nil,
                                   usage: UniUsage(milliseconds: 1))
            }
            model.submit()
            let job = try XCTUnwrap(model.jobs[id])
            XCTAssertEqual(model.canOpenInCCS, choice != .temporary)
            model.openInCCS()
            await job.value
            XCTAssertEqual(model.thread?.retention, choice == .temporary ? .temporary : .saved)
            XCTAssertEqual(model.thread?.sessionID != nil, choice == .saved)
            XCTAssertEqual(model.workspaceSessions.count, choice == .saved ? 2 : 1)
        }
        XCTAssertEqual(openings, 2)
        XCTAssertEqual(try model.archive.load().count, 2)
    }

    @MainActor private func capture(_ view: NSView, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["ASK_UNI_TEST_SNAPSHOTS"] else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 515),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        try await Task.sleep(for: .milliseconds(120))
        view.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        panel.contentView = nil
    }
}
