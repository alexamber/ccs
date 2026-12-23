import Foundation
import XCTest
@testable import CCSAskUni

/// A duplex stdio fixture. No Codex installation or provider account needed.
final class CodexAskSessionTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let id = "550e8400-e29b-41d4-a716-446655440000"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func fixture(_ body: String, reviewer: String = "user") throws {
        let path = folder.appendingPathComponent("codex")
        let script = """
        #!/bin/sh
        set -eu
        recv() { IFS= read -r line && printf '%s\\n' "$line" > "$1"; }
        printf '%s\\n' "$@" > arguments
        recv initialize
        echo '{"id":1,"result":{}}'
        recv initialized
        recv open
        echo '{"id":2,"result":{"thread":{"id":"\(id)"},"model":"fixture","approvalPolicy":"on-request","approvalsReviewer":"\(reviewer)","sandbox":{"type":"readOnly","networkAccess":false}}}'
        recv turn
        echo '{"id":3,"result":{"turn":{"id":"current","status":"inProgress"}}}'
        \(body)
        cat <<'END'
        {"method":"thread/tokenUsage/updated","params":{"threadId":"\(id)","turnId":"current","tokenUsage":{"total":{"inputTokens":23,"outputTokens":7}}}}
        {"method":"item/completed","params":{"threadId":"\(id)","turnId":"current","item":{"type":"agentMessage","phase":"final_answer","text":"{\\"summary\\":\\"Checked\\",\\"sections\\":[],\\"sources\\":[{\\"title\\":\\"Ticket\\",\\"url\\":\\"https://jira.example/42\\"}]}"}}}
        {"method":"item/completed","params":{"threadId":"\(id)","turnId":"old","item":{"type":"agentMessage","text":"wrong turn"}}}
        {"method":"turn/completed","params":{"threadId":"\(id)","turn":{"id":"current","status":"completed"}}}
        END
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }

    private func read(_ file: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    private func runAsk(_ ui: AskInteraction = AskInteraction(), resume: String? = nil) async throws -> UniResponse {
        let earlier = Turn(question: "Earlier", context: "Old context", answer: Answer(summary: "Original"))
        let ask = UniRequest(turns: [earlier], question: "Test request", context: "Private reference",
                             image: Data([137,80,78,71,13,10,26,10]), web: false, format: .auto,
                             provider: .codex, effort: "high", durable: true, sessionID: resume, directory: folder,
                             environment: ["PATH": "/bin:/usr/bin"], allowAgents: false, workTools: [], interaction: ui)
        return try await NativeEngine.run(ask, executable: folder.appendingPathComponent("codex"), timeout: .seconds(5))
    }

    @MainActor
    func testOnlyActiveTurnPublicMessagesAndValidatedSummaryReachPreview() async throws {
        try fixture("""
        echo '{"method":"item/completed","params":{"threadId":"\(id)","turnId":"old","item":{"type":"agentMessage","phase":"commentary","text":"Wrong turn"}}}'
        echo '{"method":"item/completed","params":{"threadId":"\(id)","turnId":"current","item":{"type":"reasoning","text":"Private"}}}'
        echo '{"method":"item/completed","params":{"threadId":"\(id)","turnId":"current","item":{"type":"agentMessage","phase":"commentary","text":"Checking the issue."}}}'
        echo '{"method":"item/completed","params":{"threadId":"\(id)","turnId":"current","item":{"type":"agentMessage","phase":"commentary","moderation":{"display":{"mode":"hide"}},"text":"Hidden"}}}'
        echo '{"method":"item/completed","params":{"threadId":"\(id)","turnId":"current","item":{"type":"agentMessage","phase":"final_answer","text":"invalid JSON"}}}'
        """)
        var updates = [AskPreview]()
        let result = try await runAsk(AskInteraction(onPreview: { updates.append($0) }))
        XCTAssertEqual(updates, [AskPreview(text: "Checking the issue.", isAnswer: false),
                                 AskPreview(text: "Checked", isAnswer: true)])
        XCTAssertEqual(result.answer.summary, "Checked")
    }

    @MainActor
    func testNativeStartAndExactResumeWithConfiguredTools() async throws {
        try fixture("""
        echo '{"method":"item/started","params":{"threadId":"\(id)","turnId":"current","item":{"type":"mcpToolCall","server":"jira","tool":"get_ticket","arguments":{"sensitive":"private"}}}}'
        echo '{"method":"turn/completed","params":{"threadId":"\(id)","turn":{"id":"old","status":"failed"}}}'
        """)
        var progress = [String](), started = [String]()
        let result = try await runAsk(AskInteraction(onStart: { started.append($0) }, onProgress: { progress.append($0) }))
        XCTAssertEqual(started, [id])
        XCTAssertEqual(progress, ["jira · get_ticket"])
        XCTAssertEqual(result.sessionID, id)
        XCTAssertEqual(result.answer.summary, "Checked")
        XCTAssertEqual(result.answer.sources.first?.title, "Ticket")
        XCTAssertEqual(result.usage.model, "fixture")
        XCTAssertEqual(result.usage.input, 23)
        XCTAssertEqual(result.usage.output, 7)
        let args = try read("arguments")
        XCTAssertTrue(args.hasPrefix("app-server\n--stdio"))
        XCTAssertTrue(args.contains("web_search=\"disabled\""))
        XCTAssertTrue(args.contains("features.multi_agent=false"))
        for flag in ["--ignore-user-config", "mcp_servers", "plugins=false", "Private reference", "Test request"] {
            XCTAssertFalse(args.contains(flag))
        }
        let open = try read("open")
        for key in ["thread/start", "developerInstructions", "on-request", "read-only", "approvalsReviewer"] {
            XCTAssertTrue(open.contains(key))
        }
        let turn = try read("turn")
        for key in ["turn/start", "outputSchema", "Private reference", "Old context", "data:image/png;base64,", "high"] {
            XCTAssertTrue(turn.contains(key))
        }
        let resumed = try await runAsk(resume: id)
        XCTAssertEqual(resumed.sessionID, id)
        XCTAssertTrue(try read("open").contains("thread/resume"))
        XCTAssertTrue(try read("open").contains(id))
        XCTAssertFalse(try read("turn").contains("Old context"))
    }

    @MainActor
    func testApprovalAndQuestionStayOnTheActiveTurnAndNeverPersist() async throws {
        // Server request id 3 is independent of our turn/start id 3.
        try fixture("""
        echo '{"id":3,"method":"mcpServer/elicitation/request","params":{"threadId":"\(id)","turnId":"current","serverName":"jira","mode":"form","message":"Approve?","_meta":{"codex_approval_kind":"mcp_tool_call","tool_name":"create_ticket","tool_params":{"title":"Specific ticket"},"persist":["session","always"]},"requestedSchema":{"type":"object","properties":{}}}}'
        recv mcp
        echo '{"id":4,"method":"item/commandExecution/requestApproval","params":{"threadId":"\(id)","turnId":"current","command":"example command"}}'
        recv command
        echo '{"id":5,"method":"item/commandExecution/requestApproval","params":{"threadId":"\(id)","turnId":"old","command":"wrong command"}}'
        recv stale
        echo '{"id":6,"method":"item/tool/requestUserInput","params":{"threadId":"\(id)","turnId":"current","questions":[{"id":"q","header":"Ask","question":"Which?","options":[{"label":"A"},{"label":"B"}]}]}}'
        recv question
        """)
        var prompts = [AskPrompt]()
        _ = try await runAsk(AskInteraction(onPrompt: {
            prompts.append($0)
            return $0.isApproval ? (prompts.count == 1 ? "allow" : nil) : "B"
        }))
        XCTAssertEqual(prompts.map(\.isApproval), [true, true, false])
        XCTAssertTrue(prompts.first?.detail.contains("Specific ticket") == true)
        XCTAssertEqual(prompts.last?.options, ["A", "B"])
        let reply = try read("mcp")
        XCTAssertTrue(reply.contains("\"accept\""))
        XCTAssertFalse(reply.contains("persist"))
        XCTAssertTrue(try read("command").contains("\"decline\""))
        XCTAssertTrue(try read("stale").contains("\"error\""))
        XCTAssertTrue(try read("question").contains("\"B\""))
    }

    func testNoPromptHandlerDeclinesAndUnsupportedFormsFailClosed() async throws {
        try fixture("""
        echo '{"id":0,"method":"mcpServer/elicitation/request","params":{"threadId":"\(id)","turnId":"current","serverName":"jira","mode":"form","message":"Approve?","requestedSchema":{"type":"object","properties":{}}}}'
        recv mcp
        echo '{"id":1,"method":"mcpServer/elicitation/request","params":{"threadId":"\(id)","turnId":"current","serverName":"jira","mode":"url","url":"https://example.com"}}'
        """)
        do {
            _ = try await runAsk()
            XCTFail("URL approval requires an interactive workspace")
        } catch { XCTAssertEqual(error as? Provider.Failure, .interaction) }
        XCTAssertTrue(try read("mcp").contains("\"decline\""))
    }

    @MainActor
    func testScreenshotAndJiraFormHandOffOneSavedTurnWithoutReplyingToTheTool() async throws {
        try fixture("""
        echo '{"id":7,"method":"mcpServer/elicitation/request","params":{"threadId":"\(id)","turnId":"current","serverName":"jira","mode":"form","message":"Choose the project","requestedSchema":{"type":"object","properties":{"project":{"type":"string"}}}}}'
        recv unexpected-reply
        """)
        let archive = Archive(directory: folder.appendingPathComponent("Ask"))
        let model = Workspace(archive: archive)
        // Only the fixture executable is on the provider search path.
        model.environment = ["PATH": folder.path]
        model.isVisible = true
        var sessions = [String]()
        model.onContinue = { sessions.append($0.key); return true }
        let image = Data([137, 80, 78, 71, 13, 10, 26, 10])
        model.draft = Draft(question: "Create a Jira issue", context: "Onboarding", image: image, origin: "Chrome")
        model.submit()
        await model.jobs[model.current]?.value
        let directory = try archive.sessionDirectory(model.current)
        let turn = try String(contentsOf: directory.appendingPathComponent("turn"), encoding: .utf8)
        XCTAssertTrue(turn.contains("Create a Jira issue"))
        XCTAssertTrue(turn.contains(image.base64EncodedString()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unexpected-reply").path))
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(model.pending, [model.current])
        model.openInCCS()
        XCTAssertEqual(sessions, ["codex:" + id])
        XCTAssertEqual(try archive.load().compactMap(\.nativeKey), sessions)
    }

    @MainActor
    func testOnlyRecognizedInteractivePromptsRequestWorkspace() async throws {
        let cases: [(String, String, Provider.Failure)] = [
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"form","message":"Choose","requestedSchema":{"type":"object","properties":{"project":{"type":"string"}}}"#, .interaction),
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"openai/form","message":"Choose","requestedSchema":{}"#, .interaction),
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"openaiForm","message":"Choose","requestedSchema":{}"#, .interaction),
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"openai/userVerification","title":"Verify","description":"Verify account","challenge":"example""#, .interaction),
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"openai/userVerification","title":"Verify""#, .malformed),
            ("item/tool/requestUserInput", #""questions":[{"id":"q","question":"Token?","isSecret":true}]"#, .interaction),
            ("mcpServer/elicitation/request", #""serverName":"jira","mode":"url""#, .malformed),
            ("item/tool/requestUserInput", #""questions":[{"id":"q"}]"#, .malformed),
            ("item/fileChange/requestApproval", #""itemId":"missing""#, .malformed),
            ("item/commandExecution/requestApproval", #""command":null"#, .malformed),
            ("item/permissions/requestApproval", #""permissions":null"#, .malformed),
            ("unknown/control", #""itemId":"other""#, .unsupportedRequest)
        ]
        for (method, fields, expected) in cases {
            try fixture("""
            echo '{"id":7,"method":"\(method)","params":{"threadId":"\(id)","turnId":"current",\(fields)}}'
            """)
            var started: String?
            do {
                _ = try await runAsk(AskInteraction(onStart: { started = $0 }, onPrompt: { _ in
                    XCTFail("Unexpected inline prompt for \(method)")
                    return nil
                }))
                XCTFail("Unexpected success for \(method)")
            } catch { XCTAssertEqual(error as? Provider.Failure, expected, method) }
            XCTAssertEqual(started, id)
        }
    }

    @MainActor
    func testFileNetworkAndScopedPermissionDecisionsIncludeWhatWillChange() async throws {
        try fixture("""
        echo '{"method":"item/started","params":{"threadId":"\(id)","turnId":"current","item":{"type":"fileChange","id":"patch","changes":[{"path":"local.txt","diff":"+new text"}]}}}'
        echo '{"id":7,"method":"item/fileChange/requestApproval","params":{"threadId":"\(id)","turnId":"current","itemId":"patch"}}'
        recv patch
        echo '{"id":8,"method":"item/commandExecution/requestApproval","params":{"threadId":"\(id)","turnId":"current","networkApprovalContext":{"host":"private.example","protocol":"https"}}}'
        recv network
        echo '{"id":9,"method":"item/permissions/requestApproval","params":{"threadId":"\(id)","turnId":"current","permissions":{"network":{"enabled":true}}}}'
        recv permissions
        """)
        var previews = [String]()
        _ = try await runAsk(AskInteraction(onPrompt: {
            previews.append($0.detail)
            return $0.detail.contains("private.example") ? nil : "allow"
        }))
        XCTAssertTrue(previews.contains { $0.contains("local.txt") && $0.contains("+new text") })
        XCTAssertTrue(previews.contains { $0.contains("network") && $0.contains("enabled") })
        XCTAssertTrue(try read("patch").contains("\"accept\""))
        XCTAssertTrue(try read("network").contains("\"decline\""))
        XCTAssertTrue(try read("permissions").contains("\"scope\":\"turn\""))
    }

    func testDoesNotTransmitPromptToDifferentThreadOrAutoReviewer() async throws {
        for reviewer in ["user", "auto_review"] {
            try fixture("", reviewer: reviewer)
            do {
                _ = try await runAsk(resume: reviewer == "user" ? UUID().uuidString : id)
                XCTFail("Should refuse changed provider or session")
            } catch {
                XCTAssertEqual(error as? Provider.Failure, reviewer == "user" ? .invalidSession : .policyMismatch)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("turn").path))
        }
    }
}
