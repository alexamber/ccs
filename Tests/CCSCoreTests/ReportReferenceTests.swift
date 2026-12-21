import XCTest
@testable import CCSCore

final class ReportReferenceTests: XCTestCase {
    func testClaudeBackfillWithSharedFolderAndSuccessfulToolResults() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let project = temp.appendingPathComponent("projects/a")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let path = "reports/Quarterly Summary.html"
        let records: [[String: Any]] = [
            ["type": "assistant", "cwd": "/work", "message": ["content": [
                ["type": "tool_use", "id": "ok", "name": "Write", "input": ["file_path": path]],
                ["type": "tool_use", "id": "fail", "name": "Edit", "input": ["file_path": "other.html"]]]]],
            ["type": "user", "toolUseResult": ["type": "create"], "message": ["content": [
                ["type": "tool_result", "tool_use_id": "ok"], ["type": "tool_result", "tool_use_id": "fail", "is_error": true]]]],
            ["type": "assistant", "message": ["content": [["type": "text", "text": "See [report](reports/Quarterly%20Summary.html) or notes.md."]]]]
        ]
        func write(_ id: String, _ rows: [[String: Any]]) throws {
            let lines = try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            try lines.joined(separator: "\n").write(to: project.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
        }
        try write("writer", records)
        try write("other", [["type": "user", "cwd": "/work", "message": ["content": "Unrelated"]]])
        let index = SessionIndex(projects: project.deletingLastPathComponent(), cache: temp.appendingPathComponent("cache/index"))
        let service = SessionService(index: index)
        _ = try index.load()
        let sessions = try index.load()
        let writer = try XCTUnwrap(sessions["writer"])
        let hits = try service.reportReferences(for: writer, cancelled: { false })
        let ref = try XCTUnwrap(hits.first { $0.matches("orts/QUART") })
        XCTAssertEqual(ref, ReportReference(path: "/work/" + path, action: .created))
        XCTAssertTrue(ref.matches("Summary.ht"))
        XCTAssertTrue(ref.matches("file:///work/reports/Quarterly%20Summary.html"))
        XCTAssertFalse(hits.contains { $0.matches("other.html") })
        XCTAssertEqual(try service.reportReferences(for: XCTUnwrap(sessions["other"]), cancelled: { false }), [])
        XCTAssertEqual(try service.reportReferences(for: writer, cancelled: { false }), hits)
        XCTAssertEqual(try service.reportOutputPaths(for: writer, cancelled: { false }), ["/work/" + path])
        XCTAssertEqual(try service.reportPresentedPaths(for: writer, cancelled: { false }), ["/work/" + path])
        XCTAssertEqual(try service.reportOutputPaths(for: XCTUnwrap(sessions["other"]), cancelled: { false }), [])
    }

    func testClaudeLinksExcludeUserToolAndInternalMessages() {
        var refs = ReportReferences()
        refs.claude(["type": "assistant", "cwd": "/work", "message": ["content": "[older](./old.md)"]], cwd: "/")
        refs.claude(["type": "assistant", "message": ["content": [
            ["type": "tool_use", "name": "Bash", "id": "run", "input": ["command": "echo [tool](tool.md)"]],
            ["type": "text", "text": "[new](reports/../latest.pdf) and a plain mention of notes.md"]
        ]]], cwd: "/work")
        refs.claude(["type": "user", "message": ["content": "[input](user.md)"]], cwd: "/work")
        refs.claude(["type": "assistant", "isSidechain": true, "message": ["content": "[sub](sub.md)"]], cwd: "/work")
        XCTAssertEqual(refs.presented, ["/work/latest.pdf", "/work/old.md"])
        XCTAssertTrue(refs.outputs.isEmpty)
    }

    func testMovesAndDeletesRetireLinksUntilTheNewPathIsPresented() {
        var refs = ReportReferences()
        refs.codex(["type": "agentMessage", "text": "[Report][r]\n\n[r]: dist/report.html"], cwd: "/work")
        XCTAssertEqual(refs.presented, ["/work/dist/report.html"])
        refs.codex(["type": "agentMessage", "text": "[Data](old.csv)"], cwd: "/work")
        refs.codex(["type": "fileChange", "status": "completed", "changes": [
            ["path": "dist/report.html", "kind": ["type": "update", "movePath": "final.html"]],
            ["path": "old.csv", "kind": ["type": "delete"]]
        ]], cwd: "/work")
        XCTAssertTrue(refs.presented.isEmpty)
        XCTAssertEqual(refs.outputs, ["/work/final.html"])
    }

    func testPresentedLinksAreDistinctFromWritesAndMentions() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let client = MockCodexConnection { _, _ in
            let items: [[String: Any]] = [
                ["type": "agentMessage", "text": "[legacy](old.md) [first](result.html)"],
                ["type": "commandExecution", "command": "echo [command](cmd.html)"],
                ["type": "userMessage", "content": [["type": "text", "text": "[input](user.pdf)"]]],
                ["type": "agentMessage", "phase": "commentary", "text": "[progress](draft.md)"],
                ["type": "agentMessage", "phase": "final_answer", "text": """
                    [report](./result.html#page) [data](file:///work/Source%20data.csv) [guide](BRIEF.md)
                    [web](https://example.test/a.md) [network](file://server/path/other.pdf)
                    `[code](example.md)` and plain.md
                    """]
            ]
            return ["data": [["items": items]]]
        }
        let index = SessionIndex(projects: temp, cache: temp.appendingPathComponent("index"))
        let service = SessionService(index: index, codex: CodexProvider(connector: { client }))
        let session = Session(id: "speaker", cwd: "/work", provider: .codex)
        let expected = ["/work/result.html", "/work/Source data.csv", "/work/old.md"]
        XCTAssertEqual(try service.reportPresentedPaths(for: session, cancelled: { false }), expected)
        XCTAssertEqual(try service.reportOutputPaths(for: session, cancelled: { false }), [])
        XCTAssertTrue(try service.reportReferences(for: session, cancelled: { false }).contains { $0.matches("cmd.html") })
        XCTAssertEqual(try service.reportPresentedPaths(for: session, cancelled: { false }), expected)
        XCTAssertEqual(client.calls.count, 1)
        XCTAssertEqual(try service.reportPresentedPaths(for: session, reload: true, cancelled: { false }), expected)
        XCTAssertEqual(client.calls.count, 2)
    }

    func testLatestOutputUsesOnlySuccessfulWritesAcrossTurns() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        func change(_ path: String, _ kind: String, _ status: String = "completed") -> [String: Any] {
            ["type": "fileChange", "status": status, "changes": [["path": path, "kind": ["type": kind]]]]
        }
        let client = MockCodexConnection { _, params in
            XCTAssertEqual(params["sortDirection"] as? String, "asc")
            if params["cursor"] == nil {
                return ["data": [["items": [change("z.md", "add"), change("a.html", "add")]]], "nextCursor": "2"]
            }
            let items: [[String: Any]] = [change("z.md", "update"), change("BRIEF.md", "update"), change("AGENTS.md", "add"),
                         change("claude.MD", "add"), change("fail.html", "add", "failed"), change("old.md", "add"),
                         change("old.md", "delete"), ["type": "agentMessage", "text": "See a.html"]]
            return ["data": [["items": items]]]
        }
        let index = SessionIndex(projects: temp, cache: temp.appendingPathComponent("index"))
        let service = SessionService(index: index, codex: CodexProvider(connector: { client }))
        let session = Session(id: "writer", cwd: "/work", provider: .codex)
        XCTAssertEqual(try service.reportOutputPaths(for: session, cancelled: { false }), ["/work/z.md", "/work/a.html"])
        let hits = try service.reportReferences(for: session, cancelled: { false })
        XCTAssertEqual(hits.first { $0.path == "/work/z.md" }?.action, .created)
        XCTAssertTrue(hits.contains { $0.path == "/work/BRIEF.md" })
        XCTAssertEqual(client.calls.count, 2)
    }

    func testCodexPaginatesAndDistinguishesOperationsFromMentions() throws {
        let mock = MockCodexConnection { method, params in
            XCTAssertEqual(method, "thread/turns/list")
            XCTAssertEqual(params["itemsView"] as? String, "full")
            let failed: [String: Any] = ["type": "fileChange", "status": "failed", "changes": [["path": "failure.html", "kind": ["type": "add"]]]]
            let completed: [String: Any] = ["type": "fileChange", "status": "completed", "changes": [["path": "reports/output.html", "kind": ["type": "update"]]]]
            if params["cursor"] == nil { return ["data": [["items": [failed, completed]]], "nextCursor": "more"] }
            return ["data": [["items": [["type": "agentMessage", "text": "See [results](/tmp/prior report.html)."]]]], "nextCursor": NSNull()]
        }
        let provider = CodexProvider(connector: { mock })
        let session = Session(id: "one", cwd: "/work", provider: .codex)
        let hits = try provider.reportReferences(for: session, cancelled: { false }).files
        XCTAssertEqual(hits, [ReportReference(path: "/work/reports/output.html", action: .edited),
                              ReportReference(path: "/tmp/prior report.html", action: .mentioned)])
        XCTAssertEqual(mock.calls.count, 2)
    }
}
