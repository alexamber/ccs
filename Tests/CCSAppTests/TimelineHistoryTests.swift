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
        XCTAssertEqual(first.map(\.text), ["First question", "A long\nanswer"])
        XCTAssertEqual(first.last?.summary, "A long answer")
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

    func testDuplicatePromptMapsToNewestAndOlderTextIsReadable() throws {
        _ = NSApplication.shared
        let messages = [TimelineHistory.Message(prompt: true, text: "Repeat", turn: 1),
                        .init(prompt: false, text: "Archived answer", turn: 1),
                        .init(prompt: true, text: "Repeat", turn: 2),
                        .init(prompt: false, text: "**New** answer", turn: 2)]
        let stops = [TerminalTimeline.Stop(row: 8, kind: .prompt, text: "Repeat", turn: 1),
                     .init(row: 10, kind: .reply, text: "New answer", turn: 1),
                     .init(row: 12, kind: .live, text: "Live", turn: 1)]
        let merged = TerminalTimeline.merge(messages, stops)
        XCTAssertEqual(merged.map(\.row), [nil, nil, 8, 10, 12])
        XCTAssertEqual(merged[1].text, "Archived answer")
        let delayed = TerminalTimeline.merge(Array(messages.dropLast()), stops)
        XCTAssertEqual(delayed.map(\.row), [nil, nil, 8, 10, 12])
        XCTAssertEqual(delayed[3].turn, 2)
        let log = TerminalLog(frame: NSRect(x: 0, y: 0, width: 280, height: 520))
        var jumps = [Int]()
        log.onJump = { jumps.append($0) }
        log.display(merged, selected: 2)
        let table = try XCTUnwrap(log.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        XCTAssertEqual(table.numberOfRows, 4)
        XCTAssertEqual(table.selectedRow, 2)
        XCTAssertTrue(jumps.isEmpty)
        table.selectRowIndexes([1], byExtendingSelection: false)
        XCTAssertEqual(jumps, [1])
        table.selectRowIndexes([3], byExtendingSelection: false)
        XCTAssertEqual(jumps, [1, 3])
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
