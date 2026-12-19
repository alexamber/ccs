import XCTest
@testable import CCSCore

final class EmbeddedSessionTests: XCTestCase {
    func testClaudeRechecksOwnershipAtSelectionAndAttachesByExactID() throws {
        let session = Session(id: "abc", cwd: "/tmp/example")
        var response = CommandResult(out: "[]")
        let service = SessionService(runner: { path, args, _, _ in
            XCTAssertEqual(path, "/usr/bin/env"); XCTAssertEqual(args, ["claude", "agents", "--json"])
            return response
        })
        XCTAssertEqual(try service.embeddedResumeCommand(session), "claude --resume 'abc'")
        response.out = #"[{"sessionId":"abc","kind":"interactive"}]"#
        XCTAssertThrowsError(try service.embeddedResumeCommand(session)) { XCTAssertTrue($0.localizedDescription.contains("/bg")) }
        response.out = #"[{"sessionId":"abc","kind":"background","id":"deadbeef","name":"Similar name"}]"#
        XCTAssertEqual(try service.embeddedResumeCommand(session), "claude attach 'deadbeef'")
        response = CommandResult(code: 1)
        XCTAssertThrowsError(try service.embeddedResumeCommand(session))
    }

    func testCodexRejectsUnverifiedLiveOwnerAndMetadataOnlySnapshot() throws {
        let session = Session(id: "abc", cwd: "/tmp/example", provider: .codex)
        for shared in [true, false] {
            let client = MockCodexConnection(shared: shared) { method, _ in
                XCTAssertEqual(method, "thread/read")
                return ["thread": ["id": "abc", "cwd": "/tmp/example", "updatedAt": 5, "preview": "",
                                   "status": ["type": "active"]]]
            }
            let service = SessionService(codex: CodexProvider(connector: { client }))
            XCTAssertThrowsError(try service.embeddedResumeCommand(session))
        }
    }
}
