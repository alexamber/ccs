import Foundation
import XCTest
@testable import CCSAskUni

/// The fixture speaks both directions of the Claude SDK protocol. There are no
/// live services, user credentials or provider settings in these tests.
final class ClaudeAskSessionTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var executable: URL { directory.appendingPathComponent("claude") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func fixture(_ body: String = "", beforeStart: String = "") throws {
        let script = """
        #!/bin/sh
        set -eu
        test -z "${CLAUDE_CODE_SESSION_ID:-}"
        printf '%s\\n' "$@" > arguments
        session=$(awk '/^--session-id$|^--resume$/{getline; print}' arguments)
        IFS= read -r init
        printf '%s\\n' "$init" > init
        echo '{"type":"control_response","response":{"request_id":"init","subtype":"success"}}'
        IFS= read -r user
        printf '%s\\n' "$user" > input
        \(beforeStart)
        cat <<END
        {"type":"system","subtype":"init","session_id":"$session","model":"test-claude"}
        {"type":"stream_event","event":{"type":"content_block_delta"}}
        END
        \(body)
        cat <<END
        {"type":"result","session_id":"$session","is_error":false,"usage":{"input_tokens":8,"cache_read_input_tokens":3,"output_tokens":5},"total_cost_usd":0.012,"structured_output":{"summary":"Good","sections":[],"sources":[]}}
        END
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    private func runTurn(resume: String? = nil, tools: Bool = false, automaticReads: Bool = false,
                         interaction: AskInteraction = AskInteraction()) async throws -> UniResponse {
        let request = UniRequest(turns: [Turn(question: "Earlier", context: "", answer: Answer(summary: "prior answer"))],
                                 question: "Private question", context: "Private selection",
                                 image: Data([137,80,78,71,13,10,26,10]), web: tools,
                                 format: .auto, provider: .claude, effort: "high", durable: true, sessionID: resume,
                                 directory: directory, environment: ["PATH": "/bin:/usr/bin", "CLAUDE_CODE_SESSION_ID": "parent"],
                                 allowAgents: tools, workTools: [], automaticReads: automaticReads, interaction: interaction)
        return try await NativeEngine.run(request, executable: executable, timeout: .seconds(4))
    }

    @MainActor
    func testAssistantPreviewExcludesSubagentsThinkingToolInputAndJSON() async throws {
        try fixture("""
        echo '{"type":"assistant","parent_tool_use_id":"subagent","message":{"content":[{"type":"text","text":"Nested message"}]}}'
        echo '{"type":"assistant","session_id":"other","message":{"content":[{"type":"text","text":"Wrong session"}]}}'
        echo '{"type":"assistant","message":{"content":[{"type":"thinking","text":"Private"},{"type":"text","text":"Checking the PR."},{"type":"tool_use","name":"read","input":{"text":"Private"}},{"type":"text","text":"{partial"}]}}'
        """)
        var previews = [AskPreview]()
        let result = try await runTurn(interaction: AskInteraction(onPreview: { previews.append($0) }))
        XCTAssertEqual(previews, [AskPreview(text: "Checking the PR.", isAnswer: false),
                                  AskPreview(text: "Good", isAnswer: true)])
        XCTAssertEqual(result.answer.summary, "Good")
    }

    func testNativeToolsAndExactResumeWithoutHistoryReplay() async throws {
        try fixture()
        let first = try await runTurn(tools: true)
        let id = try XCTUnwrap(first.sessionID)
        XCTAssertNotNil(UUID(uuidString: id))
        let args = try read("arguments")
        for flag in ["--restricted", "--no-chrome", "--strict-mcp-config", "--no-session-persistence",
                     "--allowedTools", "--disallowedTools", "--dangerously-skip-permissions", "Private selection"] {
            XCTAssertFalse(args.contains(flag), flag)
        }
        XCTAssertTrue(args.contains("--session-id\n" + id))
        XCTAssertTrue(args.contains("--permission-mode\nmanual"))
        XCTAssertTrue(args.contains("--permission-prompt-tool\nstdio"))
        XCTAssertTrue(args.contains("--permission-prompts\nhost"))
        XCTAssertTrue(args.contains("--system-prompt-snapshot\noff"))
        XCTAssertTrue(try read("init").contains("initialize"))
        XCTAssertTrue(try read("input").contains("prior answer"))
        XCTAssertTrue(try read("input").contains("iVBORw0KGgo="))
        XCTAssertEqual(first.answer.summary, "Good")
        XCTAssertEqual(first.usage.model, "test-claude")
        XCTAssertEqual(first.usage.input, 11)
        XCTAssertEqual(first.usage.output, 5)
        XCTAssertEqual(first.usage.costUSD, 0.012)
        XCTAssertNotNil(first.usage.firstResponseMilliseconds)
        let second = try await runTurn(resume: id)
        XCTAssertEqual(second.sessionID, id)
        XCTAssertTrue(try read("arguments").contains("--resume\n" + id))
        XCTAssertTrue(try read("arguments").contains("--disallowedTools\nWebSearch,WebFetch,Agent"))
        XCTAssertFalse(try read("input").contains("prior answer"))
        XCTAssertTrue(try read("input").contains("Private selection"))
    }

    private let approval = """
    echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__test__create"}]}}'
    echo '{"type":"control_request","request_id":"approve","request":{"subtype":"can_use_tool","tool_name":"mcp__test__create","input":{"text":"Draft"},"permission_suggestions":[{"type":"addRules"}]}}'
    IFS= read -r decision
    printf '%s\\n' "$decision" > decision
    """

    @MainActor
    func testPromptAllowsOneCallAndAnswersQuestions() async throws {
        try fixture(approval + """

        echo '{"type":"control_request","request_id":"ask","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Where?","options":[{"label":"A"},{"label":"B"}]},{"question":"Labels?","multiSelect":true,"options":[{"label":"X"},{"label":"Y"}]}]}}}'
        IFS= read -r answer
        printf '%s\\n' "$answer" > answer
        """)
        var tools = [String](), prompts = [AskPrompt](), started: String?
        let interaction = AskInteraction(onStart: { started = $0 }, onProgress: { tools.append($0) }, onPrompt: { prompt in
            prompts.append(prompt)
            if prompt.isApproval { return "allow" }
            return prompt.options.last ?? "X, Y"
        })
        let result = try await runTurn(interaction: interaction)
        XCTAssertEqual(started, result.sessionID)
        XCTAssertEqual(tools, ["test · create"])
        XCTAssertEqual(prompts.map(\.title), ["test · create", "Where?", "Labels?"])
        XCTAssertTrue(try XCTUnwrap(prompts.first).detail.contains("Draft"))
        let decision = try read("decision")
        XCTAssertTrue(decision.contains(#""request_id":"approve""#))
        XCTAssertTrue(decision.contains(#""behavior":"allow""#))
        XCTAssertTrue(decision.contains(#""updatedInput":{"text":"Draft"}"#))
        XCTAssertFalse(decision.contains("addRules"))
        let answer = try read("answer")
        XCTAssertTrue(answer.contains(#""Where?":"B""#))
        XCTAssertTrue(answer.contains(#""Labels?":"X, Y""#))
        XCTAssertTrue(answer.contains(#""questions""#))
    }

    func testNoHostDecisionDeniesTool() async throws {
        try fixture(approval)
        _ = try await runTurn()
        XCTAssertTrue(try read("decision").contains(#""behavior":"deny""#))
        XCTAssertFalse(try read("decision").contains("updatedInput"))
    }

    func testAutoScopesExactReadRulesToOneTurnAndKeepsOtherRestrictions() async throws {
        try fixture()
        let response = try await runTurn(automaticReads: true)
        let args = try read("arguments").components(separatedBy: "\n")
        let index = try XCTUnwrap(args.firstIndex(of: "--allowedTools"))
        let names = Set(args[index + 1].components(separatedBy: ","))
        XCTAssertTrue(names.contains("mcp__claude_ai_Slack__slack_read_thread"))
        XCTAssertTrue(names.contains("mcp__atlassian__getJiraIssue"))
        XCTAssertTrue(names.contains("mcp__plugin_github_github__pull_request_read"))
        for name in names {
            let parts = name.components(separatedBy: "__")
            XCTAssertEqual(parts.count, 3, name)
            XCTAssertEqual(parts.first, "mcp", name)
            XCTAssertFalse(name.contains("*"), name)
            XCTAssertNil(name.range(of: "(?i)post|write|update|edit|delete|send|create|add|publish|schedule|browser|bash", options: .regularExpression), name)
        }
        XCTAssertTrue(args.contains("manual"))
        XCTAssertTrue(args.contains("host"))
        XCTAssertTrue(args.contains("WebSearch,WebFetch,Agent,Task,Workflow"))
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"))

        _ = try await runTurn(resume: XCTUnwrap(response.sessionID))
        XCTAssertFalse(try read("arguments").contains("--allowedTools"))
    }

    @MainActor
    func testAutoStillRequiresConsentWhenClaudePromptsForAListedReadOrWrite() async throws {
        for name in ["mcp__atlassian__getJiraIssue", "mcp__atlassian__createJiraIssue"] {
            try fixture(approval.replacingOccurrences(of: "mcp__test__create", with: name))
            var prompts = [AskPrompt]()
            _ = try await runTurn(automaticReads: true, interaction: AskInteraction(onPrompt: {
                prompts.append($0)
                return nil
            }))
            XCTAssertEqual(prompts.count, 1)
            XCTAssertTrue(try XCTUnwrap(prompts.first).isApproval)
            XCTAssertTrue(try read("decision").contains(#""behavior":"deny""#))
            XCTAssertFalse(try read("decision").contains("addRules"))
        }
    }

    func testExistingPreferencesKeepUserChoicesAndSupportManualPermissions() throws {
        let previous = """
        {"retention":"temporary","provider":"claude","effort":"high","web":"off","quickDays":14,
         "autoPromote":false,"suggestTopics":true,"showQuickInCCS":false,"allowAgents":false,
         "workTools":"","showUsage":true,"alertOnFailure":false}
        """
        var settings = try JSONDecoder().decode(UniPreferences.self, from: Data(previous.utf8))
        XCTAssertEqual(settings.permissions, .auto)
        XCTAssertFalse(settings.allowAgents)
        XCTAssertEqual(settings.retention, .temporary)
        settings.permissions = .manual
        let restored = try JSONDecoder().decode(UniPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.permissions, .manual)
        XCTAssertEqual(restored, settings)
    }

    @MainActor
    func testOnlyRecognizedInteractivePromptsRequestWorkspace() async throws {
        let cases: [(String, Provider.Failure)] = [
            (#"{"subtype":"elicitation","mcp_server_name":"jira","message":"Choose a project","mode":"form","requested_schema":{"type":"object","properties":{"project":{"type":"string"}}}}"#, .interaction),
            (#"{"subtype":"elicitation","mcp_server_name":"jira","message":"Sign in","mode":"url","url":"https://jira.example/login"}"#, .interaction),
            (#"{"subtype":"request_user_dialog","dialog_kind":"review"}"#, .interaction),
            (#"{"subtype":"elicitation","mcp_server_name":"jira"}"#, .malformed),
            (#"{"subtype":"elicitation","mcp_server_name":"jira","message":"Sign in","mode":"url"}"#, .malformed),
            (#"{"subtype":"can_use_tool","tool_name":"Write"}"#, .malformed),
            (#"{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[]}}"#, .malformed),
            (#"{"subtype":"unknown_control"}"#, .unsupportedRequest)
        ]
        for (request, expected) in cases {
            try fixture("""
            echo '{"type":"control_request","request_id":"ask","request":\(request)}'
            """)
            var started: String?
            do {
                _ = try await runTurn(interaction: AskInteraction(onStart: { started = $0 }, onPrompt: { _ in
                    XCTFail("Unexpected inline prompt")
                    return nil
                }))
                XCTFail("Unexpected success for \(request)")
            } catch { XCTAssertEqual(error as? Provider.Failure, expected, request) }
            XCTAssertNotNil(started)
        }
    }

    @MainActor
    func testControlRequestsRequireVerifiedSession() async throws {
        for early in [true, false] {
            let session = early ? "" : #""session_id":"other","#
            let event = """
            echo '{"type":"control_request","request_id":"ask",\(session)"request":{"subtype":"request_user_dialog","dialog_kind":"review"}}'
            """
            try fixture(early ? "" : event, beforeStart: early ? event : "")
            var started: String?
            do {
                _ = try await runTurn(interaction: AskInteraction(onStart: { started = $0 }))
                XCTFail("Unexpected handoff for an unverified session")
            } catch { XCTAssertEqual(error as? Provider.Failure, .invalidSession) }
            XCTAssertEqual(started == nil, early)
        }
    }

    func testDifferentResultSessionFailsClosed() async throws {
        try fixture("session=\(UUID().uuidString)")
        do {
            _ = try await runTurn(resume: UUID().uuidString)
            XCTFail("Accepted different Claude session")
        } catch { XCTAssertEqual(error as? Provider.Failure, .invalidSession) }
    }
}
