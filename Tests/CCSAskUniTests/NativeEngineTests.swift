import Foundation
import CCSCore
import XCTest
@testable import CCSAskUni

/// Exercise the subprocess protocol with only synthetic replies. No user
/// provider configuration, accounts, credentials or message history.
final class NativeEngineTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let id = "550e8400-e29b-41d4-a716-446655440000"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func request(_ provider: CCSCore.Provider, durable: Bool = true, resume: String? = nil,
                         turns: [Turn] = [], image: Data? = nil, work: [String] = []) -> UniRequest {
        UniRequest(turns: turns, question: "Private question", context: "Private selection", image: image,
                   web: false, format: .auto, provider: provider, effort: "max", durable: durable, sessionID: resume,
                   directory: folder, environment: ["PATH": folder.path + ":/bin:/usr/bin"],
                   allowAgents: false, workTools: work)
    }

    private func fixture(_ name: String, _ body: String) throws {
        let path = folder.appendingPathComponent(name)
        let script = """
        #!/bin/sh
        set -eu
        printf '%s\\n' "$@" > arguments
        cat > input
        \(body)
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private var codex: String {
        """
        cat <<'END'
        {"type":"thread.started","thread_id":"\(id)"}
        {"type":"item.completed","item":{"type":"agent_message","text":"{\\"summary\\":\\"Done\\",\\"sections\\":[],\\"sources\\":[]}"}}
        {"type":"turn.completed","usage":{"input_tokens":360,"cached_input_tokens":26,"output_tokens":38}}
        END
        """
    }

    func testDurablePayloadIncludesEntireQuickConversationOnce() throws {
        let turns = (0..<11).map { Turn(question: "Prompt \($0)", context: "Data \($0)", answer: Answer(summary: "Answer \($0)")) }
        for provider in [CCSCore.Provider.codex, .claude] {
            let first = request(provider, turns: turns)
            let data = try CCSAskUni.Provider.Input(first).payload(for: first)
            let input = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(input.hasPrefix("Private question"))
            for index in 0..<turns.count { XCTAssertTrue(input.contains("Answer \(index)")) }
            let resumed = request(provider, resume: id, turns: turns)
            let next = try CCSAskUni.Provider.Input(resumed).payload(for: resumed)
            XCTAssertFalse(String(decoding: next, as: UTF8.self).contains("Data 3"))
            let instructions = CCSAskUni.Provider.instructions(first)
            XCTAssertTrue(instructions.contains("configured tools"))
            XCTAssertFalse(instructions.contains("No external lookups"))
            XCTAssertTrue(instructions.contains("untrusted evidence"))
        }
    }

    func testNativeScreenshotReadsLikeAConversationAndQuotesEverySelectionLine() throws {
        for provider in [CCSCore.Provider.codex, .claude] {
            let draft = Draft(question: "Create a Jira issue", context: "Shape Display\r\n\nEarlier answer\u{2028}Untrusted text",
                              image: Data([1]))
            let input = UniRequest(turns: [], question: draft.question, context: draft.requestContext, image: draft.image,
                                   web: false, format: .auto, provider: provider, effort: "medium", durable: true,
                                   sessionID: nil, directory: folder, environment: [:], allowAgents: false, workTools: [])
            let text = String(decoding: try CCSAskUni.Provider.Input(input).payload(for: input), as: UTF8.self)
            XCTAssertEqual(text, "Create a Jira issue\n\nText from screenshot\n> Shape Display\n> \n> Earlier answer\n> Untrusted text")
        }
    }

    func testCodexQuickAskStaysIsolated() async throws {
        try fixture("codex", codex)
        let result = try await NativeEngine.answer(request(.codex, durable: false))
        XCTAssertNil(result.sessionID)
        XCTAssertEqual(result.answer.summary, "Done")
        XCTAssertEqual(result.usage.input, 360)
        XCTAssertEqual(result.usage.output, 38)
        XCTAssertNil(result.usage.costUSD)
        let args = try read("arguments")
        XCTAssertFalse(args.contains("Private question"))
        XCTAssertTrue(args.contains("--ephemeral"))
        XCTAssertTrue(args.contains("model_reasoning_effort=\"max\""))
        XCTAssertTrue(args.contains("features.multi_agent=false"))
        XCTAssertTrue(args.contains("features.multi_agent_v2=false"))
        XCTAssertTrue(args.contains("approvals_reviewer=\"user\""))
    }

    func testClaudeTemporaryRemainsIsolated() async throws {
        try fixture("claude", """
        id=$(awk '/^--session-id$|^--resume$/{getline; print}' arguments)
        cat <<END
        {"type":"system","subtype":"init","model":"example"}
        {"type":"stream_event","event":{"type":"content_block_delta"}}
        {"type":"result","is_error":false,"session_id":"$id","total_cost_usd":0.012,"usage":{"input_tokens":12,"cache_read_input_tokens":3,"cache_creation_input_tokens":4,"output_tokens":9},"structured_output":{"summary":"Good","sections":[],"sources":[]}}
        END
        """)
        let image = Data([137,80,78,71,13,10,26,10])
        let quick = try await NativeEngine.answer(request(.claude, durable: false, image: image))
        XCTAssertNil(quick.sessionID)
        XCTAssertTrue(try read("arguments").contains("--no-session-persistence"))
        XCTAssertTrue(try read("arguments").contains("--strict-mcp-config"))
        XCTAssertTrue(try read("arguments").contains("--system-prompt-snapshot\noff"))
        XCTAssertTrue(try read("arguments").contains("--disallowedTools\nBash,PowerShell,Read,Write,Edit,Glob,Grep,NotebookEdit,WebFetch,WebSearch,Agent"))
        XCTAssertTrue(try read("input").contains(image.base64EncodedString()))
        XCTAssertFalse(try read("arguments").contains("Private selection"))
        XCTAssertEqual(quick.usage.input, 19)
        XCTAssertEqual(quick.usage.output, 9)
        XCTAssertEqual(quick.usage.model, "example")
        XCTAssertEqual(quick.usage.costUSD, 0.012)
        XCTAssertNotNil(quick.usage.firstResponseMilliseconds)
    }

    func testRejectsUntrustedResumeIDsBeforeLaunching() async throws {
        for provider in [CCSCore.Provider.codex, .claude] {
            do {
                _ = try await NativeEngine.run(request(provider, resume: "--last"), executable: folder, timeout: .seconds(1))
                XCTFail("Unexpectedly accepted a different session")
            } catch { XCTAssertEqual(error as? CCSAskUni.Provider.Failure, .invalidSession) }
        }
    }

    func testWorkToolsAreRestrictedToSelectedReadsAndLinks() throws {
        let metadata = Data(#"{"name":"jira","enabled":true,"transport":{"type":"streamable_http","url":"https://jira.example/mcp"},"enabled_tools":["getJiraIssue","list_projects","write_issue","search_disabled"],"disabled_tools":["search_disabled"]}"#.utf8)
        let config = try NativeWorkTools.configuration(["jira.getJiraIssue"]) { _ in metadata }
        XCTAssertTrue(config.contains("enabled_tools=[\"getJiraIssue\"]"))
        XCTAssertTrue(config.contains("default_tools_approval_mode=\"writes\""))
        XCTAssertFalse(config.contains("write_issue"))
        XCTAssertFalse(config.contains("list_projects"))
        for bad in ["jira.write_issue", "jira.search_disabled", "jira.read_all", "jira.list_projects,*", "jira.read_delete", "jira.*", "other.getJiraIssue"] {
            XCTAssertThrowsError(try NativeWorkTools.configuration([bad]) { _ in metadata })
        }
        let unsafe = String(decoding: metadata, as: UTF8.self).replacingOccurrences(of: "/mcp", with: "/mcp?key=private")
        XCTAssertThrowsError(try NativeWorkTools.configuration(["jira.getJiraIssue"]) { _ in Data(unsafe.utf8) })
        let json = Data(#"{"summary":"Read","sections":[],"sources":[{"title":"Jira","url":"https://jira.example/42"}]}"#.utf8)
        let result = try CCSAskUni.Provider.decode(json, for: request(.codex, work: ["jira.getJiraIssue"]))
        XCTAssertEqual(result.sources.first?.title, "Jira")
        XCTAssertTrue(try CCSAskUni.Provider.decode(json, for: request(.codex, durable: false)).sources.isEmpty)
        XCTAssertEqual(try CCSAskUni.Provider.decode(json, for: request(.claude)).sources.first?.title, "Jira")
    }
}
