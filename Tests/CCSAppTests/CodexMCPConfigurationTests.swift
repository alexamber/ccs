import XCTest
@testable import CCSApp

final class CodexMCPConfigurationTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/private/tmp/ccs-codex-mcp-" + UUID().uuidString)
    private var config: URL { home.appendingPathComponent(".codex/config.toml") }
    private var environment: [String: String] { ["HOME": home.path, "PATH": home.path] }

    override func setUpWithError() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cli = home.appendingPathComponent("codex")
        try """
        #!/bin/sh
        : > "$HOME/probed"
        [ "$PWD" = "/" ] && [ "$*" = "mcp list --json" ] || exit 1
        printf '%s' "$REPLY"
        exit "$STATUS"
        """.write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testOnlyEnabledLocalReferencesDeclaredForTheSamePersonalServer() throws {
        try """
        [mcp_servers.tool]
        command = "cmd"
        env_vars = [
            "ONE", # "COMMENT"
            { name = 'TWO', source = 'local' },
            { name = 'REMOTE', source = 'remote' }
        ]
        [mcp_servers."api.example"]
        bearer_token_env_var = "TOKEN"
        env_http_headers = { Authorization = "AUTH" }
        [mcp_servers.another-api.env_http_headers]
        'X-Key' = 'KEY'
        [mcp_servers.disabled]
        env_vars = ["DISABLED"]
        [other]
        env_vars = ["UNRELATED"]
        """.write(to: config, atomically: true, encoding: .utf8)
        var env = environment
        env["STATUS"] = "0"
        env["REPLY"] = #"""
        [
          {"name":"tool","enabled":true,"transport":{"env_vars":["ONE",{"name":"TWO","source":"local"},
            {"name":"REMOTE","source":"remote"},"COMMENT","DISABLED","EXTRA","UNRELATED"],"env":{"LITERAL":"value"}}},
          {"name":"api.example","enabled":true,"transport":{"bearer_token_env_var":"TOKEN","env_http_headers":{"Authorization":"AUTH"}}},
          {"name":"another-api","enabled":true,"transport":{"env_http_headers":{"X-Key":"KEY"}}},
          {"name":"disabled","enabled":false,"transport":{"env_vars":["DISABLED"]}},
          {"name":"plugin","enabled":true,"transport":{"env_vars":["DISABLED","PLUGIN"]}}
        ]
        """#
        XCTAssertEqual(CodexMCPConfiguration.names(in: env), ["ONE", "TWO", "TOKEN", "AUTH", "KEY"])
    }

    func testCustomHomeAndFailedOrMalformedResponses() throws {
        let custom = home.appendingPathComponent("config.toml")
        try "[mcp_servers.tool]\nenv_vars = [\"KEY\"]".write(to: custom, atomically: true, encoding: .utf8)
        var env = environment
        env["CODEX_HOME"] = home.path
        env["REPLY"] = #"[{"name":"tool","enabled":true,"transport":{"env_vars":["KEY"]}}]"#
        env["STATUS"] = "1"
        XCTAssertTrue(CodexMCPConfiguration.names(in: env).isEmpty)
        env["STATUS"] = "0"
        XCTAssertEqual(CodexMCPConfiguration.names(in: env), ["KEY"])
        env["REPLY"] = "invalid"
        XCTAssertTrue(CodexMCPConfiguration.names(in: env).isEmpty)
    }

    func testDoesNotLaunchCLIForMissingUnrelatedLinkedOrWritableConfig() throws {
        let fm = FileManager.default
        XCTAssertTrue(CodexMCPConfiguration.names(in: environment).isEmpty)
        try "# [mcp_servers.tool]\nenv_vars = [\"KEY\"]".write(to: config, atomically: true, encoding: .utf8)
        XCTAssertTrue(CodexMCPConfiguration.names(in: environment).isEmpty)
        let target = home.appendingPathComponent("other.toml")
        try "[mcp_servers.tool]\nenv_vars = [\"KEY\"]".write(to: target, atomically: true, encoding: .utf8)
        try fm.removeItem(at: config)
        try fm.createSymbolicLink(at: config, withDestinationURL: target)
        XCTAssertTrue(CodexMCPConfiguration.names(in: environment).isEmpty)
        try fm.removeItem(at: config)
        try fm.moveItem(at: target, to: config)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: config.path)
        XCTAssertTrue(CodexMCPConfiguration.names(in: environment).isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("probed").path))
    }
}
