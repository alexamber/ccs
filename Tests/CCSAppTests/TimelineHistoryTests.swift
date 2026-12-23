import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class TimelineHistoryTests: XCTestCase {
    private func codex(_ author: String, _ text: String) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: [
            "type": "response_item", "payload": ["type": "message", "role": author, "content": [
                ["type": author == "user" ? "input_text" : "output_text", "text": text]]]])
        data.append(10)
        return data
    }

    func testCodexReadsSavedConversationIncrementally() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let history = TimelineHistory()
        let input = try codex("developer", "private") + codex("user", "<environment_context>metadata") +
            codex("user", "First question") + codex("assistant", "Checking") + codex("assistant", "A long\nanswer")
        let next = try codex("user", "Second question")
        try (input + next.dropLast()).write(to: file)
        let first = await history.read(file, provider: .codex)
        XCTAssertEqual(first.map(\.text), ["First question", "A long answer"])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([10]) + codex("assistant", "Final"))
        try handle.close()
        let second = await history.read(file, provider: .codex)
        XCTAssertEqual(second.map(\.turn), [1, 1, 2, 2])
        let repeated = await history.read(file, provider: .codex)
        XCTAssertEqual(second, repeated)
        try codex("user", "Replacement").write(to: file, options: .atomic)
        let replacement = await history.read(file, provider: .codex)
        XCTAssertEqual(replacement.map(\.text), ["Replacement"])
    }

    func testLongMultilineMessageBeforeItsRecordTypeStillHasARenderedAnchor() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let body = String(repeating: "detail ", count: 300)
        let reply = """
        {"payload":{"content":[{"type":"output_text","text":"Decision\\n\(body)"}],"role":"assistant","type":"message"},"type":"response_item"}

        """
        try (codex("user", "Review") + Data(reply.utf8)).write(to: file)
        let messages = await TimelineHistory().read(file, provider: .codex)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.last?.firstLine, "Decision")
        XCTAssertTrue(messages.last?.text.hasPrefix("Decision detail") == true)
    }

    func testClaudeSkipsToolsAndSidechains() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let input = """
        {"type":"user","message":{"content":"Visible"}}
        {"type":"user","isMeta":true,"message":{"content":"Metadata"}}
        {"type":"assistant","isSidechain":true,"message":{"content":"Sidechain"}}
        {"type":"user","message":{"content":[{"type":"tool_result","content":"Tool"}]}}
        {"type":"assistant","message":{"content":[{"type":"thinking","text":"Hidden"},{"type":"text","text":"Answer"}]}}

        """
        try input.write(to: file, atomically: true, encoding: .utf8)
        let messages = await TimelineHistory().read(file, provider: .claude)
        XCTAssertEqual(messages.map(\.text), ["Visible", "Answer"])
    }

    func testMissingPathResolvesOnlyExactSession() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("sessions/2026/12/17")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = Session(id: "01a2863a-8fb0-78f3-b3d9-000000000001", cwd: "/tmp", provider: .codex)
        try codex("user", "Other session").write(to: folder.appendingPathComponent("rollout-abc.jsonl"))
        try codex("user", "Oldest question").write(to: folder.appendingPathComponent("rollout-test-" + session.id + ".jsonl"))
        let messages = await TimelineHistory().messages(for: session, codexHome: home)
        XCTAssertEqual(messages.map(\.text), ["Oldest question"])
    }
}
