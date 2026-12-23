import AppKit
import XCTest
@testable import CCSApp
@testable import CCSCore
@testable import CCSAskUni

final class WorkspaceAskLaunchTests: XCTestCase {
    let root = URL(fileURLWithPath: "/private/tmp/ccs-ask-" + UUID().uuidString.prefix(8))
    private let phrase = "Private sample $(false) \n ' --test"
    private var png: Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func request(_ provider: CCSCore.Provider, resume: String? = nil) throws -> TerminalAsk {
        try TerminalAsk(UniRequest(turns: [], question: phrase, context: "private area", image: png, web: false,
                                   format: .html, provider: provider, effort: "medium", durable: true, sessionID: resume,
                                   directory: root, environment: [:]), title: "Test launch")
    }

    func testClaudeUsesTheRegularInteractiveClientAndPrivateAttachments() throws {
        let path = root.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 0\n".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let env = ["PATH": root.path, "HOME": root.path, "CLAUDECODE": "1"]
        let service = SessionService(environment: env)
        let (launch, files) = try WorkspaceLaunch.prepareAsk(request(.claude), service: service, settings: Settings(), environment: env)
        XCTAssertEqual(launch.folder, root.path)
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(launch.command.hasPrefix("claude "))
        XCTAssertTrue(launch.command.contains("--session-id"))
        XCTAssertTrue(launch.command.contains("--effort"))
        XCTAssertTrue(launch.command.contains("WebSearch,WebFetch"))
        XCTAssertNil(launch.environment["CLAUDECODE"])
        for flag in ["--bg", "--fork-session", "--print", " -p ", "--permission", "--allowedTools", "--json-schema",
                     "Private sample", "private area", "Test launch"] {
            XCTAssertFalse(launch.command.contains(flag), flag)
        }
        for file in files {
            XCTAssertTrue(launch.command.contains("@" + file.lastPathComponent))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertEqual(try Data(contentsOf: files[1]), png)
        let text = try String(contentsOf: files[0], encoding: .utf8)
        XCTAssertTrue(text.contains(phrase))
        XCTAssertTrue(text.contains("local HTML"))
        XCTAssertTrue(text.contains("> private area"))
        XCTAssertThrowsError(try request(.claude, resume: "--last"))
    }

    func testNativeStartupAttentionIsLimitedToSetupPrompts() {
        XCTAssertTrue(AppDelegate.startupNeedsAttention("Quick safety check… Yes, I trust this\n folder"))
        XCTAssertTrue(AppDelegate.startupNeedsAttention("Do you trust the contents of this directory?"))
        XCTAssertFalse(AppDelegate.startupNeedsAttention("Searching Slack channels…"))
    }

    @MainActor func testWorkspaceAskPassesPersonalMCPExportToEmbeddedClaudeOnly() async throws {
        _ = NSApplication.shared
        let path = root.appendingPathComponent("claude")
        let marker = root.appendingPathComponent("received")
        try #"""
        #!/bin/sh
        if [ "$EXAMPLE_API_KEY" = "sample" ] && [ -z "$UNRELATED" ]; then
            touch "$HOME/received"
        fi
        exec /bin/sleep 15
        """#.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        try #"{"mcpServers":{"tool":{"headers":{"X-Key":"${EXAMPLE_API_KEY}"}}}}"#
            .write(to: root.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try "export EXAMPLE_API_KEY=sample UNRELATED=other"
            .write(to: root.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let env = ["PATH": root.path + ":/usr/bin:/bin", "HOME": root.path, "ZDOTDIR": root.path, "SHELL": "/bin/zsh"]
        let store = ReportSessionStore(), engine = Engine(environment: { env })
        let session = try await store.startAsk(request(.claude), engine: engine, settings: Settings())
        let client = try XCTUnwrap(store.session(session.key))
        defer { store.close(client) }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    @MainActor func testBackgroundClientStartsOnceAndRemovesAttachmentsAtClose() async throws {
        _ = NSApplication.shared
        let path = root.appendingPathComponent("claude")
        try "#!/bin/sh\nexec /bin/sleep 15\n".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let env = ["PATH": root.path + ":/usr/bin:/bin", "HOME": root.path]
        let store = ReportSessionStore(), engine = Engine(environment: { env })
        let session = try await store.startAsk(request(.claude), engine: engine, settings: Settings())
        let client = try XCTUnwrap(store.session(session.key))
        XCTAssertNil(client.owner)
        XCTAssertNotNil(client.terminal.terminal)
        XCTAssertEqual(store.running.count, 1)
        XCTAssertEqual(client.metadata?.status, "active")
        var updates = [SessionActivity]()
        store.onAskUpdate = { item, state in
            XCTAssertEqual(item.key, session.key)
            updates.append(state)
        }
        for status in ["waiting", "waiting", "active", "idle", "idle"] {
            var current = session
            current.status = status
            let target = TerminalSwitchTarget(session: current, tab: client.target.tab)
            store.reflectEmbedded(TerminalActivitySnapshot(
                context: TerminalSwitchContext(targets: [target], currentKey: nil, isComplete: false),
                unavailableProviders: []))
        }
        XCTAssertEqual(updates, [.attention, .ready])
        do {
            _ = try await store.startAsk(request(.claude, resume: session.id), engine: engine, settings: Settings())
            XCTFail("Already running")
        } catch { XCTAssertEqual(store.running.count, 1) }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Ask-") }
        XCTAssertEqual(files.count, 2)
        store.close(client)
        for _ in 0..<150 where store.pending.contains(session.key) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(store.running.isEmpty)
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor func testFailedBackgroundClientReturnsTheRequestForReviewWithoutReplayingIt() async throws {
        _ = NSApplication.shared
        let path = root.appendingPathComponent("claude")
        try "#!/bin/sh\nexit 12\n".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let env = ["PATH": root.path + ":/usr/bin:/bin", "HOME": root.path]
        let store = ReportSessionStore(), engine = Engine(environment: { env })
        let uni = UniController(archiveDirectory: root.appendingPathComponent("Ask"))
        uni.model.preferred = .claude
        var calls = 0
        uni.startSession = { ask in
            calls += 1
            return try await store.startAsk(ask, engine: engine, settings: Settings())
        }
        store.onAskExit = { key, status in uni.sessionExited(key: key, status: status) }
        uni.compose("Find open Jira tickets", selection: "New feature", submit: true)
        let id = uni.model.current
        await uni.model.jobs[id]?.value
        for _ in 0..<120 where uni.model.failedIDs.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(uni.model.failedIDs, [id])
        XCTAssertTrue(store.running.isEmpty)
        uni.openThread(id)
        let saved = try XCTUnwrap(uni.model.thread?.workspaceRequest)
        uni.model.reviewRequest(saved)
        XCTAssertEqual(uni.model.draft.question, "Find open Jira tickets")
        XCTAssertEqual(uni.model.draft.context, "New feature")
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(uni.model.jobs.isEmpty)
    }

    // The test provider points at an unused loopback port and has no credentials.
    @MainActor func testCodexInteractiveFirstMessage() async throws {
        guard let binary = ProcessInfo.processInfo.environment["CCS_TEST_REPORT_CODEX"] else { throw XCTSkip("Set CCS_TEST_REPORT_CODEX") }
        let env = ["PATH": URL(fileURLWithPath: binary).deletingLastPathComponent().path + ":/bin:/usr/bin",
                   "HOME": root.path, "CODEX_HOME": root.path, "LANG": "en_US.UTF-8"]
        let config = """
        model = "local-test"
        model_provider = "local-test"
        [model_providers.local-test]
        name = "Offline"
        base_url = "http://127.0.0.1:1/v1"
        wire_api = "responses"
        requires_openai_auth = false
        [projects."\(root.path)"]
        trust_level = "trusted"
        """
        try config.write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        _ = NSApplication.shared
        for shared in [false, true] {
            let socket = root.appendingPathComponent("app-server-control/app-server-control.sock")
            let server = Process()
            if shared {
                try FileManager.default.createDirectory(at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
                server.executableURL = URL(fileURLWithPath: binary)
                server.arguments = ["app-server", "--listen", "unix://" + socket.path]
                server.environment = env; server.currentDirectoryURL = root
                server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
                try server.run()
                for _ in 0..<200 where !FileManager.default.fileExists(atPath: socket.path) {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            defer {
                if server.isRunning {
                    // The isolated app server may wait for retries against the unused port.
                    server.terminate()
                    if server.isRunning { kill(server.processIdentifier, SIGKILL) }
                    server.waitUntilExit()
                }
            }
            let store = ReportSessionStore()
            let engine = Engine(environment: { env })
            let session = try await store.startAsk(request(.codex), engine: engine, settings: Settings())
            XCTAssertNotNil(UUID(uuidString: session.id))
            let item = try XCTUnwrap(store.session(session.key))
            defer { store.close(item) }
            let terminal = try XCTUnwrap(item.terminal.terminal)
            func screen() -> String { String(decoding: terminal.getBufferAsData(), as: UTF8.self) }
            // Injected reference messages are in the native transcript. The
            // interactive client only renders the new turn and its attachment.
            func messages() -> [String] {
                let folder = root.appendingPathComponent("sessions")
                guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil),
                      let path = files.compactMap({ $0 as? URL }).first(where: { $0.lastPathComponent.contains(session.id) }),
                      let data = try? String(contentsOf: path, encoding: .utf8) else { return [] }
                return data.components(separatedBy: "\n").filter { $0.contains("response_item") }
            }
            for _ in 0..<200 {
                if screen().contains("Carry out"), messages().contains(where: { $0.contains("input_image") }) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let transcript = messages()
            XCTAssertTrue(screen().contains("Carry out"), "shared=\(shared) " + String(screen().prefix(1100)))
            XCTAssertEqual(transcript.filter { $0.contains("Private sample") && $0.contains("private area") }.count, 1)
            XCTAssertEqual(transcript.filter { $0.contains("Carry out") && $0.contains("input_image") }.count, 1)
        }
    }
}
