import XCTest
@testable import CCSApp
import CCSCore

final class MCPShellVariablesTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/private/tmp/ccs-shell-" + UUID().uuidString)
    private var env: [String: String] {
        ["HOME": home.path, "ZDOTDIR": home.path, "PATH": home.path + ":/usr/bin:/bin", "SHELL": "/bin/zsh"]
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        try write("claude", "#!/bin/sh\nexit 0")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.appendingPathComponent("claude").path)
        try write(".claude.json", #"""
        {"mcpServers":{"tool":{
            "headers":{"Authorization":"Bearer ${EXAMPLE_API_KEY}","X-Other":"${EXAMPLE_OTHER}"},
            "env":{"local":"${NOT_EXPORTED}","auth":"${ANTHROPIC_API_KEY}","node":"${NODE_OPTIONS}","absent":"${MISSING}"}
        }}}
        """#)
        try write(".zshrc", #"""
        echo 'unrelated startup output'
        export EXAMPLE_API_KEY='dummy secret $(touch SHOULD_NOT_EXIST) =; $x'
        export EXAMPLE_OTHER=$'two\nlines\n'
        export UNRELATED=other ANTHROPIC_API_KEY=another NODE_OPTIONS=option
        NOT_EXPORTED=local
        """#)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private func write(_ filename: String, _ text: String) throws {
        try text.write(to: home.appendingPathComponent(filename), atomically: true, encoding: .utf8)
    }

    func testRealLoginShellReturnsOnlyRequestedExportsAndDoesNotInterpretValues() throws {
        let result = MCPShellVariables.exports(for: .claude, in: env)
        XCTAssertEqual(result, ["EXAMPLE_API_KEY": "dummy secret $(touch SHOULD_NOT_EXIST) =; $x",
                                "EXAMPLE_OTHER": "two\nlines\n"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("SHOULD_NOT_EXIST").path))
        XCTAssertTrue(MCPShellVariables.exports(for: .codex, in: env).isEmpty)
    }

    func testSessionAndSavedResumeSeeExportsButHelpersAndExistingProcessesDoNot() throws {
        let id = UUID().uuidString
        var running = "[]"
        let service = SessionService(runner: { _, _, _, _ in CommandResult(out: running) }, environment: env)
        let resume = WorkspaceLaunch.resume(Session(id: id, cwd: home.path))
        var settings = Settings()
        var input = env
        input["EXAMPLE_OTHER"] = "inherited"
        func launch(_ action: WorkspaceLaunch) throws -> WorkspaceLaunch.Prepared {
            try XCTUnwrap(action.prepare(document: nil, attachHere: true, settings: settings, service: service,
                                         environment: input, request: Operation()))
        }
        let fresh = try launch(.new(.folder(home.path, .claude)))
        XCTAssertNil(fresh.environment["EXAMPLE_API_KEY"])
        XCTAssertFalse(fresh.command.contains("dummy secret"))
        XCTAssertEqual(fresh.terminalEnvironment["EXAMPLE_OTHER"], "inherited")
        XCTAssertEqual(Set(fresh.mcpVariables.keys), ["EXAMPLE_API_KEY"])
        try write(".zshrc", "export EXAMPLE_API_KEY=rotated")
        XCTAssertEqual(try launch(resume).terminalEnvironment["EXAMPLE_API_KEY"], "rotated")
        running = #"[{"sessionId":"\#(id)","id":"job","kind":"background"}]"#
        let attached = try launch(resume)
        XCTAssertTrue(attached.command.hasPrefix("claude attach "))
        XCTAssertNil(attached.terminalEnvironment["EXAMPLE_API_KEY"])
        settings.mcpShellVariables = false
        XCTAssertNil(try launch(.new(.folder(home.path, .claude))).terminalEnvironment["EXAMPLE_API_KEY"])
    }

    func testMissingVariablesAndShellFailureLeaveSessionUsable() throws {
        try write(".zshrc", "exit 4")
        XCTAssertTrue(MCPShellVariables.exports(for: .claude, in: env).isEmpty)
        var input = env
        input["SHELL"] = "/missing/shell"
        XCTAssertTrue(MCPShellVariables.exports(for: .claude, in: input).isEmpty)
    }

    func testExtraNamesAreValidatedAndScopedToTheirProvider() throws {
        try write(".claude.json", "{}")
        let names = try MCPShellVariables.checkedExtras(claude: "EXAMPLE_API_KEY, EXAMPLE_API_KEY",
                                                       codex: "EXAMPLE_OTHER", previous: nil, in: env)
        XCTAssertEqual(names, ["claude": ["EXAMPLE_API_KEY"], "codex": ["EXAMPLE_OTHER"]])
        XCTAssertEqual(Set(MCPShellVariables.exports(for: .claude, in: env, extras: names).keys), ["EXAMPLE_API_KEY"])
        XCTAssertEqual(Set(MCPShellVariables.exports(for: .codex, in: env, extras: names).keys), ["EXAMPLE_OTHER"])
        for unsafe in ["API_KEY=value", "rawTokenLikeText", "$(touch BAD)", "NODE_OPTIONS", "NOT_EXPORTED"] {
            XCTAssertThrowsError(try MCPShellVariables.checkedExtras(claude: unsafe, codex: "", previous: nil, in: env)) {
                XCTAssertFalse($0.localizedDescription.contains(unsafe))
            }
        }
        XCTAssertNil(try MCPShellVariables.checkedExtras(claude: "", codex: "", previous: names, in: env))
        let malformed = ["claude": ["x;echo", "PATH", "DYLD_INSERT_LIBRARIES", "ANTHROPIC_API_KEY"]]
        XCTAssertTrue(MCPShellVariables.exports(for: .claude, in: env, extras: malformed).isEmpty)
    }
}
