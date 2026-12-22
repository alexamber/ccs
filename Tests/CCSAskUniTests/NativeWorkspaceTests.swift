import SwiftUI
import XCTest
import CCSCore
@testable import CCSAskUni

final class NativeWorkspaceTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var archive: Archive { Archive(directory: dir) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    @MainActor func testEveryFreeFormAskHasOneProviderThreadAndOnlyAppearsInAsksUntilOpened() async throws {
        for engine in [CCSCore.Provider.claude, .codex] {
            let model = Workspace(archive: archive)
            model.preferred = engine == .codex ? .codex : .claude
            let sessionID = UUID().uuidString.lowercased()
            let id = model.current
            var requestCount = 0
            let marker = try archive.sessionDirectory(id).appendingPathComponent(UniSessionVisibility.markerName)
            model.native = { request in
                requestCount += 1
                XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
                XCTAssertTrue(request.durable)
                XCTAssertEqual(request.provider, engine)
                XCTAssertEqual(request.effort, "low")
                XCTAssertNil(request.sessionID)
                return UniResponse(answer: Answer(summary: "Fixed"), sessionID: sessionID, usage: UniUsage(milliseconds: 4))
            }
            model.draft = Draft(question: "Fix typos", context: "Investigate the issue in Jira")
            model.submit()
            await model.jobs[id]?.value
            XCTAssertEqual(requestCount, 1)
            XCTAssertTrue(try XCTUnwrap(model.thread).asksOnly)
            let restored = Workspace(archive: archive)
            restored.openFromPalette(id)
            XCTAssertEqual(restored.historyEntries("Fixed", providers: [engine], topic: nil).count, 1)
            restored.native = { request in
                requestCount += 1
                XCTAssertEqual(request.sessionID, sessionID)
                XCTAssertTrue(request.turns.isEmpty)
                XCTAssertFalse(request.web)
                XCTAssertFalse(request.allowAgents)
                return UniResponse(answer: Answer(summary: "Checked"), sessionID: sessionID, usage: UniUsage(milliseconds: 8))
            }
            restored.preferences.allowAgents = false
            restored.draft = Draft(question: "Now check the PR", webChoice: .off)
            restored.submit()
            await restored.jobs[id]?.value
            XCTAssertEqual(requestCount, 2)
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
            var opened: Session?
            restored.onOpen = { session, url in
                XCTAssertNil(url)
                opened = session
                return true
            }
            restored.openInCCS()
            XCTAssertEqual(opened?.key, engine.rawValue + ":" + sessionID)
            XCTAssertEqual(opened?.cwd, marker.deletingLastPathComponent().path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertEqual(try archive.load().first { $0.id == id }?.asksOnly, false)
            XCTAssertEqual(requestCount, 2)
        }
    }

    @MainActor func testBoundedShortcutsAndExplicitHistoryAreIndependentOfTypedIntent() {
        let defaults = UniPreferences()
        for name in ["Proofread", "Translate", "Explain", "Draft reply"] {
            let action = Draft(question: "Proofread", context: "Open a Jira ticket", quickAction: name)
            XCTAssertEqual(UniPlan(action, thread: nil, preferences: defaults).retention, .quick)
        }
        let investigate = Draft(question: "Look further", quickAction: "Investigate")
        XCTAssertTrue(UniPlan(investigate, thread: nil, preferences: defaults).asksOnly)
        for question in ["", "?", "What's going on here?", "fix grammer", "проверь", "czy działa?"] {
            let input = Draft(question: question, context: "Use Slack")
            let plan = UniPlan(input, thread: nil, preferences: defaults)
            XCTAssertTrue(plan.asksOnly)
            XCTAssertEqual(plan.retention, .saved)
        }
        XCTAssertFalse(UniPlan(Draft(question: "Check", retention: .saved), thread: nil, preferences: defaults).asksOnly)
        XCTAssertFalse(UniPlan(Draft(question: "Check", retention: .temporary), thread: nil, preferences: defaults).automaticWeb)
        XCTAssertFalse(UniPlan(Draft(question: "Check, selection only"), thread: nil, preferences: defaults).automaticWeb)
    }

    @MainActor func testAskDecisionSurvivesDismissAndIgnoresStaleClicks() async throws {
        let model = Workspace(archive: archive)
        let id = model.current
        let first = expectation(description: "approval")
        let next = expectation(description: "question")
        var count = 0
        model.onStatus = {
            if model.prompt != nil {
                if count == 0 { first.fulfill() }
                if model.prompt?.isApproval == false && count == 1 { next.fulfill() }
                count = model.prompt?.isApproval == true ? 1 : 2
            }
        }
        let nativeID = UUID().uuidString
        model.native = { request in
            await request.interaction.started(nativeID)
            await request.interaction.progress("Slack")
            await request.interaction.preview("I’m checking the thread and the linked issue.")
            let allowed = await request.interaction.approve(title: "Slack · Send message",
                detail: "Channel  #release\n\nThe change is ready for review. Please check the latest build.")
            XCTAssertTrue(allowed)
            let answer = await request.interaction.ask(title: "What should I check next?", detail: "", options: ["PR", "Ticket"])
            XCTAssertEqual(answer, "PR")
            return UniResponse(answer: Answer(summary: "Done"), sessionID: nativeID, usage: UniUsage(milliseconds: 7))
        }
        model.draft.question = "Send the draft"
        model.submit()
        let job = try XCTUnwrap(model.jobs[id])
        await fulfillment(of: [first], timeout: 2)
        let prompt = try XCTUnwrap(model.prompt)
        XCTAssertEqual(model.pending, [id])
        XCTAssertEqual(model.currentProgress, "Slack")
        XCTAssertEqual(model.currentPreview?.text, "I’m checking the thread and the linked issue.")
        XCTAssertTrue(try XCTUnwrap(model.historyEntries("", providers: [.codex], topic: nil).first).failed)
        model.close()
        model.newQuestion()
        XCTAssertNil(model.prompt)
        XCTAssertNil(model.currentPreview)
        model.openFromPalette(id)
        XCTAssertEqual(model.prompt?.id, prompt.id)
        try await capture(model, "native-approval")
        model.resolvePrompt(prompt.id, thread: id, answer: "allow")
        await fulfillment(of: [next], timeout: 2)
        model.resolvePrompt(prompt.id, thread: id, answer: "allow")
        let follow = try XCTUnwrap(model.prompt)
        XCTAssertFalse(follow.isApproval)
        try await capture(model, "native-question")
        model.resolvePrompt(follow.id, thread: id, answer: "PR")
        await job.value
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertNil(model.currentProgress)
        XCTAssertNil(model.currentPreview)
        XCTAssertEqual(model.thread?.sessionID, nativeID)
        XCTAssertTrue(try XCTUnwrap(model.thread).asksOnly)
        model.togglePin()
        XCTAssertFalse(try XCTUnwrap(model.thread).asksOnly)
        let folder = try archive.sessionDirectory(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(UniSessionVisibility.markerName).path))
    }

    @MainActor func testPreviewIsTransientUntilTheProviderFinishes() async throws {
        let model = Workspace(archive: archive)
        model.isVisible = true
        let update = expectation(description: "Public progress before final result")
        let message = "I found a linked pull request. I’m checking the build and the rollout status."
        model.native = { request in
            await request.interaction.progress("GitHub")
            await request.interaction.preview(message)
            update.fulfill()
            try await Task.sleep(for: .seconds(5))
            throw CancellationError()
        }
        model.draft.question = "Can we release today?"
        let id = model.current
        model.submit()
        let job = try XCTUnwrap(model.jobs[id])
        await fulfillment(of: [update], timeout: 2)
        XCTAssertEqual(model.currentPreview?.text, message)
        XCTAssertTrue(model.busy)
        XCTAssertTrue(try archive.load().isEmpty)
        XCTAssertTrue(model.historyEntries("rollout", providers: [.codex], topic: nil).isEmpty)
        try await capture(model, "all-progress")
        model.cancel()
        await job.value
        XCTAssertNil(model.currentPreview)
    }

    @MainActor func testStopDeclinesPromptAndLeavesExactSessionAvailableWithoutReplay() async throws {
        let model = Workspace(archive: archive)
        let nativeID = UUID().uuidString
        let waiting = expectation(description: "waiting")
        model.onStatus = { if model.prompt != nil { waiting.fulfill() } }
        model.native = { request in
            await request.interaction.started(nativeID)
            await request.interaction.preview("Sample")
            let allowed = await request.interaction.approve(title: "Create ticket?", detail: "Sample")
            XCTAssertFalse(allowed)
            throw CancellationError()
        }
        model.draft.question = "File a ticket"
        model.submit()
        let job = try XCTUnwrap(model.jobs[model.current])
        await fulfillment(of: [waiting], timeout: 2)
        model.cancel()
        await job.value
        XCTAssertNil(model.prompt)
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.currentPreview)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.interruptedSession?.id, nativeID)
        var opened: Session?
        model.onOpen = { session, _ in opened = session; return true }
        model.openInCCS()
        XCTAssertEqual(opened?.id, nativeID)
    }

    @MainActor private func capture(_ model: Workspace, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["ASK_UNI_TEST_SNAPSHOTS"] else { return }
        _ = NSApplication.shared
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
            .write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
