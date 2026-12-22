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

    private func fixture(_ body: String = "") throws {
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

    private func runTurn(resume: String? = nil, tools: Bool = false,
                         interaction: AskInteraction = AskInteraction()) async throws -> UniResponse {
        let request = UniRequest(turns: [Turn(question: "Earlier", context: "", answer: Answer(summary: "prior answer"))],
                                 question: "Private question", context: "Private selection",
                                 image: Data([137,80,78,71,13,10,26,10]), web: tools,
                                 format: .auto, provider: .claude, effort: "high", durable: true, sessionID: resume,
                                 directory: directory, environment: ["PATH": "/bin:/usr/bin", "CLAUDE_CODE_SESSION_ID": "parent"],
                                 allowAgents: tools, workTools: [], interaction: interaction)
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

    func testDifferentResultSessionFailsClosed() async throws {
        try fixture("session=\(UUID().uuidString)")
        do {
            _ = try await runTurn(resume: UUID().uuidString)
            XCTFail("Accepted different Claude session")
        } catch { XCTAssertEqual(error as? Provider.Failure, .invalidSession) }
    }
}
