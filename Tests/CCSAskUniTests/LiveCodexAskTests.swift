import Foundation
import XCTest
@testable import CCSCore
@testable import CCSAskUni

final class LiveCodexAskTests: XCTestCase {
    /// Run against a real local app-server. Both the model and MCP service are synthetic.
    @MainActor func testWorkspaceCanRejoinAnUnansweredMCPRequest() async throws {
        try await exercise(stop: false)
    }

    @MainActor func testStopInterruptsTheSharedTurnInsteadOfLeavingItWaiting() async throws {
        try await exercise(stop: true)
    }

    @MainActor func testConfirmedQuitInterruptsAPendingApproval() async throws {
        try await exercise(stop: true, quitting: true)
    }

    @MainActor private func exercise(stop: Bool, quitting: Bool = false) async throws {
        guard let binary = ProcessInfo.processInfo.environment["CCS_TEST_REPORT_CODEX"] else {
            throw XCTSkip("Set CCS_TEST_REPORT_CODEX to the local Codex executable")
        }
        let home = URL(fileURLWithPath: "/private/tmp/uni-" + UUID().uuidString.prefix(12))
        let control = home.appendingPathComponent("app-server-control")
        let socket = control.appendingPathComponent("app-server-control.sock")
        let fm = FileManager.default
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: control, withIntermediateDirectories: false)
        let env = ["HOME": home.path, "CODEX_HOME": home.path,
                   "PATH": URL(fileURLWithPath: binary).deletingLastPathComponent().path + ":/usr/bin:/bin"]
        func launch(_ path: String, _ arguments: [String]) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.currentDirectoryURL = home
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        let fixture = home.appendingPathComponent("fixture.py")
        try Self.fixture.write(to: fixture, atomically: true, encoding: .utf8)
        let mock = try launch("/usr/bin/python3", ["-I", fixture.path, "model"])
        defer { if mock.isRunning { mock.terminate() }; mock.waitUntilExit() }
        let portFile = home.appendingPathComponent("port")
        for _ in 0..<150 where mock.isRunning && !fm.fileExists(atPath: portFile.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try XCTUnwrap(UInt16(try String(contentsOf: portFile, encoding: .utf8)))
        let config = """
        model_provider = "fixture"
        model = "gpt-5.3-codex"
        check_for_update_on_startup = false
        cli_auth_credentials_store = "file"
        mcp_oauth_credentials_store = "file"
        [model_providers.fixture]
        name = "Offline test"
        base_url = "http://127.0.0.1:\(port)/v1"
        wire_api = "responses"
        requires_openai_auth = false
        [features]
        plugins = false
        apps = false
        [projects."\(home.path)"]
        trust_level = "trusted"
        [mcp_servers.fixture]
        command = "/usr/bin/python3"
        args = ["-I", "\(fixture.path)", "\(stop ? "approval" : "mcp")"]
        """
        try config.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let profile = """
        (version 1)(allow default)(deny network*)(allow network* (local unix-socket))
        (allow network-outbound (remote tcp "localhost:\(port)"))
        """
        let server = try launch("/usr/bin/sandbox-exec", ["-p", profile, binary, "app-server", "--listen", "unix://" + socket.path])
        defer {
            if server.isRunning { server.terminate() }
            // A failed assertion can leave a synthetic turn waiting for input.
            for _ in 0..<50 where server.isRunning { usleep(20_000) }
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        for _ in 0..<200 where server.isRunning && !fm.fileExists(atPath: socket.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard server.isRunning, fm.fileExists(atPath: socket.path) else { return XCTFail("No fixture socket") }
        let uni = UniController(archiveDirectory: home.appendingPathComponent("Ask"))
        let model = uni.model
        model.environment = env
        model.isVisible = true
        var opened = [String]()
        model.onLiveContinue = { opened.append($0.id); return true }
        model.onContinue = { _ in XCTFail("A history-only resume would lose the live approval"); return false }
        model.draft = Draft(question: "Look up a sample issue", webChoice: .off, provider: .codex)
        model.submit()
        let job = try XCTUnwrap(model.jobs[model.current])
        for _ in 0..<300 where model.busy && !(stop && model.prompt != nil) {
            try await Task.sleep(for: .milliseconds(40))
        }
        if stop {
            XCTAssertTrue(model.prompt?.isApproval == true)
            if quitting {
                let jobs = uni.cancelForTermination()
                XCTAssertEqual(jobs.count, 1)
                XCTAssertFalse(model.busy)
                XCTAssertNil(model.prompt)
                for pending in jobs { await pending.value }
            } else {
                model.cancel()
            }
            await job.value
            let id = try XCTUnwrap(model.interruptedSession?.id)
            XCTAssertTrue(opened.isEmpty)
            let provider = CodexProvider(environment: env)
            let client = try provider.client(allowMetadata: false)
            for _ in 0..<60 {
                let result = try client.request("thread/read", ["threadId": id, "includeTurns": true])
                let thread = try XCTUnwrap(result["thread"] as? [String: Any])
                let turns = try XCTUnwrap(thread["turns"] as? [[String: Any]])
                if turns.count == 1, turns.first?["status"] as? String == "interrupted" { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            return XCTFail("Stop did not interrupt the correct turn")
        }
        if model.busy { model.cancel(); return XCTFail("Timed out waiting for live handoff") }
        await job.value
        let id = try XCTUnwrap(model.thread?.sessionID, model.warning ?? "Missing session")
        XCTAssertTrue(opened.isEmpty)
        model.openInCCS()
        XCTAssertEqual(opened, [id])
        let provider = CodexProvider(environment: env)
        let current = try provider.current(id, allowMetadata: false)
        XCTAssertEqual(provider.sharedSocketPath, socket.path)
        XCTAssertTrue(current.isLive)
        XCTAssertEqual(current.status, "waiting")
        let client = try provider.client(allowMetadata: false)
        let snapshot = try client.request("thread/read", ["threadId": id, "includeTurns": true])
        let thread = try XCTUnwrap(snapshot["thread"] as? [String: Any])
        let turns = try XCTUnwrap(thread["turns"] as? [[String: Any]])
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns.first?["status"] as? String, "inProgress")
        let turnID = try XCTUnwrap(turns.first?["id"] as? String)
        _ = try client.request("turn/interrupt", ["threadId": id, "turnId": turnID])
    }

    // The local model returns just one tool call. Its mock server asks for a URL
    // confirmation and waits. The test must leave that decision to the next client.
    private static let fixture = #"""
    import json, pathlib, sys
    if sys.argv[1] == "model":
        from http.server import BaseHTTPRequestHandler, HTTPServer
        class Model(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                self.send_response(200)
                self.send_header("Content-Type","text/event-stream")
                self.end_headers()
                def event(name, **args):
                    data = json.dumps(dict(type=name, **args))
                    self.wfile.write(f"event: {name}\ndata: {data}\n\n".encode())
                item = dict(type="function_call", call_id="sample", namespace="mcp__fixture",
                            name="lookup", arguments="{}", status="completed")
                event("response.created", response=dict(id="fixture"))
                event("response.output_item.done", item=item)
                event("response.completed", response=dict(id="fixture", status="completed", output=[item]))
        server = HTTPServer(("127.0.0.1",0), Model)
        pathlib.Path("port").write_text(str(server.server_port))
        server.serve_forever()
    for line in sys.stdin:
        msg = json.loads(line)
        if "id" not in msg: continue
        method = msg.get("method")
        result = {}
        if method == "initialize":
            result = dict(protocolVersion=msg["params"]["protocolVersion"], capabilities={"tools":{}},
                          serverInfo=dict(name="fixture", version="1"))
        elif method == "tools/list":
            result = dict(tools=[dict(name="lookup", annotations=dict(readOnlyHint=sys.argv[1] == "mcp"),
                                    inputSchema=dict(type="object",properties={}))])
        elif method == "tools/call":
            args = dict(mode="url", message="Verify the lookup", url="https://example.invalid/mock", elicitationId="mock")
            print(json.dumps(dict(jsonrpc="2.0", id=42, method="elicitation/create", params=args)), flush=True)
            continue
        elif method is None: break
        print(json.dumps(dict(jsonrpc="2.0", id=msg["id"], result=result)), flush=True)
    """#
}
