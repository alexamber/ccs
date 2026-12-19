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

    func testWorkspaceFocusesOnlyAVerifiedClaudeOwnerAndRechecksHandoff() throws {
        var listing = #"[{"sessionId":"abc","kind":"interactive","pid":123}]"#
        var processes = "123 1 ttys001 claude"
        var focuses = 0
        let service = SessionService(runner: { path, _, script, _ in
            if path == "/usr/bin/env" { return CommandResult(out: listing) }
            if path == "/bin/ps" { return CommandResult(out: processes) }
            if script == SessionService.switchTabsScript {
                return CommandResult(out: terminalInventory([("/dev/ttys001", "Topic")]))
            }
            XCTAssertEqual(script, SessionService.focusScript)
            focuses += 1
            return CommandResult(out: "ok")
        }, arguments: { _ in ["claude"] })
        let session = Session(id: "abc", cwd: "/tmp/example", title: "Topic")
        func select() throws -> String? { try service.workspaceResumeCommand(session, cancelled: { false }) }
        XCTAssertNil(try select())
        XCTAssertEqual(focuses, 1)
        processes = "321 1 ttys001 claude"
        XCTAssertThrowsError(try select()) { XCTAssertTrue($0.localizedDescription.contains("/bg")) }
        listing = #"[{"sessionId":"abc","kind":"background","id":"deadbeef"}]"#
        XCTAssertEqual(try select(), "claude attach 'deadbeef'")
        listing = "[]"
        XCTAssertEqual(try select(), "claude --resume 'abc'")
        XCTAssertEqual(focuses, 1)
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
