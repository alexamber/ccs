import Foundation
import SQLite3
import XCTest
@testable import CCSCore

final class CodexAgentTests: XCTestCase {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let parent = UUID().uuidString
    var index: CodexAgents { CodexAgents(environment: ["HOME": home.path]) }
    var folder: URL { index.home.appendingPathComponent("sessions") }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    func testNestedChildrenAndObservedExecOnly() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(index.home.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func run(_ sql: String) { XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK) }
        run("CREATE TABLE threads(id TEXT,source TEXT,rollout_path TEXT,title TEXT,archived INT,updated_at INT)")
        func insert(_ id: String, _ source: String, archived: Int = 0) {
            let path = folder.appendingPathComponent("rollout-" + id + ".jsonl").path
            run("INSERT INTO threads VALUES ('\(id)','\(source)','\(path)','Work',\(archived),1)")
        }
        func spawn(_ from: String) -> String {
            #"{"subagent":{"thread_spawn":{"parent_thread_id":"\#(from)","agent_path":"/root/design"}}}"#
        }
        let native = UUID().uuidString, cli = UUID().uuidString, guardian = UUID().uuidString
        insert(native, spawn(parent))
        insert(UUID().uuidString, spawn(parent), archived: 1)
        insert(UUID().uuidString, spawn(UUID().uuidString))
        insert(guardian, #"{"subagent":{"other":"guardian"}}"#)
        insert(cli, "exec")
        insert(UUID().uuidString, "exec")
        XCTAssertEqual(try index.children(of: parent).map(\.id), [native])
        let locks = index.home.appendingPathComponent("thread-writer-locks").path
        let observation = "p17\nccodex\nf1\nn\(locks)/\(cli).lock\nf2\nn\(locks)/\(guardian).lock\n"
        index.observe(observation) { _ in nil }
        XCTAssertNil(index.parent(of: cli))
        index.observe(observation) { $0 == 17 ? native : nil }
        index.observe(observation) { _ in parent }
        XCTAssertNil(index.parent(of: guardian))
        let rows = try index.children(of: parent)
        XCTAssertEqual(rows.map(\.id), [native, cli])
        XCTAssertEqual(rows.map(\.depth), [0, 1])
        XCTAssertEqual(rows.first?.name, "design")
        XCTAssertTrue(try index.children(of: UUID().uuidString).isEmpty)
    }

    func testPartialLinesAndPrivateItemsStayOutOfTranscript() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("test.jsonl")
        let agent = CodexAgent(id: "test", parent: parent, name: "test", task: "test", path: url.path)
        let reader = AgentTranscript()
        let first = """
        {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","raw_content":"hidden"}}}
        {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"text":"Ready"}]}}}
        {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","changes":{"a.swift":{}}}}}
        {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","command":["sh","-c","pwd"],"aggregated_output":"hidden","exit_code":0}}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"Done"}}
        """
        try Data(first.utf8).write(to: url)
        XCTAssertEqual(try reader.read(agent).map(\.text), ["Ready", "a.swift", "pwd"])
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: Data([10]))
        try file.close()
        XCTAssertEqual(try reader.read(agent).map(\.text), ["Ready", "a.swift", "pwd", "Done"])
        XCTAssertEqual(try reader.read(agent).count, 4)
        try Data().write(to: url)
        XCTAssertTrue(try reader.read(agent).isEmpty)
    }

    func testAgentsCannotAppearInSessionsOrResume() throws {
        let cli = UUID().uuidString, native = UUID().uuidString
        try index.remember(cli, parent: parent)
        func thread(_ id: String) -> [String: Any] {
            var record: [String: Any] = ["id": id, "cwd": "/tmp", "updatedAt": 5, "preview": "", "status": ["type": "idle"]]
            if id == native { record["source"] = ["subAgent": ["thread_spawn": ["parent_thread_id": self.parent]]] }
            else { record["source"] = id == cli ? "exec" : "cli" }
            return record
        }
        let ids = [native, cli, parent]
        let client = MockCodexConnection { method, params in
            switch method {
            case "thread/loaded/list": return ["data": ids]
            case "thread/list": return ["data": ids.map(thread)]
            case "thread/read": return ["thread": thread(try XCTUnwrap(params["threadId"] as? String))]
            default: XCTFail(method); return [:]
            }
        }
        let provider = CodexProvider(environment: ["HOME": home.path], connector: { client })
        let service = SessionService(codex: provider, environment: ["HOME": home.path])
        XCTAssertEqual(provider.collect().map(\.id), [parent])
        XCTAssertEqual(try provider.loadedSessions(includeTurns: false).map(\.id), [parent])
        for id in [native, cli] {
            let child = Session(id: id, cwd: "/tmp", provider: .codex)
            XCTAssertThrowsError(try service.embeddedResumeCommand(child))
            XCTAssertThrowsError(try service.activate(child))
        }
    }
}
