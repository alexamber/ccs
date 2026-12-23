import XCTest
@testable import CCSApp

final class ClaudeMCPConfigurationTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/private/tmp/ccs-claude-mcp-" + UUID().uuidString)
    private var environment: [String: String] { ["HOME": home.path] }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private func write(_ text: String, _ path: String = ".claude.json") throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testReadsOnlyVariableNamesFromPersonalMCPFields() throws {
        try write(#"""
        {
          "mcpServers": {
            "remote": { "type": "http", "url": "${BASE_URL:-https://example.invalid}/api",
                        "headers": {"Authorization": "Bearer ${MY_API_KEY}", "${KEY_NAME}": "literal"} },
            "local": { "command": "${BIN}/mcp", "args": ["${A} ${B_2} ${A}", "${9INVALID}", "${FOO;cmd}"],
                       "env": {"TOKEN": "${MY_API_KEY}", "OTHER": "${_EXTRA}"}, "description": "${IGNORE}" }
          },
          "projects": {"/repo": {"mcpServers": {"other": {"command": "${OTHER_PROJECT}"}}}},
          "history": ["${PROMPT}"]
        }
        """#)
        XCTAssertEqual(ClaudeMCPConfiguration.names(in: environment), ["BASE_URL", "MY_API_KEY", "BIN", "A", "B_2", "_EXTRA"])
    }

    func testUsesTheSameSinglePersonalConfigurationAsClaude() throws {
        try write(#"{"mcpServers":{"x":{"command":"${DEFAULT}"}}}"#)
        try write(#"{"mcpServers":{"x":{"command":"${IGNORED}"}}}"#, ".claude/.claude.json")
        XCTAssertEqual(ClaudeMCPConfiguration.names(in: environment), ["DEFAULT"])
        try write(#"{"mcpServers":{"x":{"command":"${LEGACY}"}}}"#, ".claude/.config.json")
        XCTAssertEqual(ClaudeMCPConfiguration.names(in: environment), ["LEGACY"])

        var env = environment
        env["CLAUDE_CONFIG_DIR"] = home.appendingPathComponent("custom").path
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: env).isEmpty)
        try write(#"{"mcpServers":{"x":{"command":"${CUSTOM}"}}}"#, "custom/.claude.json")
        XCTAssertEqual(ClaudeMCPConfiguration.names(in: env), ["CUSTOM"])
        try write(#"{"mcpServers":{"x":{"command":"${CUSTOM_LEGACY}"}}}"#, "custom/.config.json")
        XCTAssertEqual(ClaudeMCPConfiguration.names(in: env), ["CUSTOM_LEGACY"])
    }

    func testRejectsProjectFilesRelativePathsLinksAndWritableOrMalformedConfigurations() throws {
        let fixture = #"{"mcpServers":{"x":{"command":"${UNSAFE}"}}}"#
        try write(fixture, ".mcp.json")
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: environment).isEmpty)
        let config = home.appendingPathComponent(".claude.json")
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: home.appendingPathComponent(".mcp.json"))
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: environment).isEmpty)
        try FileManager.default.removeItem(at: config)
        try write("not json")
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: environment).isEmpty)
        try write(fixture)
        var env = environment
        env["CLAUDE_CONFIG_DIR"] = "."
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: env).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: config.path)
        XCTAssertTrue(ClaudeMCPConfiguration.names(in: environment).isEmpty)
    }
}
