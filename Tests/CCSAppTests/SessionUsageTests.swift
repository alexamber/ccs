import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class SessionUsageTests: XCTestCase {
    func testLatestUsageExcludesCumulativeTokensAndExpiredLimits() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let line = """
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":9999999},"last_token_usage":{"total_tokens":4100},"model_context_window":10000},"rate_limits":{"primary":{"used_percent":37,"window_minutes":300,"resets_at":302},"secondary":{"used_percent":75,"window_minutes":10080,"resets_at":220}}}}
        """
        try (String(repeating: "x", count: 1_100_000) + "\n" + line + "\n{").write(to: path, atomically: true, encoding: .utf8)
        let result = SessionUsage.read(path, provider: .codex, now: Date(timeIntervalSince1970: 240))
        XCTAssertEqual(result.context, "Context 41%")
        XCTAssertEqual(result.limits, ["5h limit 37% used"])
        XCTAssertTrue(SessionUsage.read(path, provider: .codex).limits.isEmpty)
        let claude = #"{"type":"assistant","message":{"usage":{"input_tokens":44,"cache_creation_input_tokens":55,"cache_read_input_tokens":5000,"output_tokens":71}}}"#
        try claude.write(to: path, atomically: true, encoding: .utf8)
        let tokens = SessionUsage.read(path, provider: .claude)
        XCTAssertEqual(tokens.tokens, 5170)
        XCTAssertNil(tokens.capacity)
        XCTAssertTrue(tokens.limits.isEmpty)
        XCTAssertEqual(SessionUsage.read(path, provider: .codex), SessionUsage())
    }

    func testLocalCodexUsageWhenRequested() throws {
        guard let id = ProcessInfo.processInfo.environment["CCS_TEST_USAGE_THREAD"] else { throw XCTSkip("Opt-in local usage check") }
        let session = try CodexProvider().current(id)
        let path = try XCTUnwrap(session.transcriptURL)
        let usage = SessionUsage.read(path, provider: .codex)
        XCTAssertNotNil(usage.context)
        XCTAssertFalse(usage.limits.isEmpty)
    }
}

extension SessionUsageTests {
    private static let status = Data(#"{"session_id":"private-id","cwd":"/private/path","rate_limits":{"five_hour":{"used_percentage":32.1,"resets_at":450},"seven_day":{"used_percentage":61,"resets_at":900},"spend_limit":{"used_percentage":true,"resets_at":800}}}"#.utf8)

    func testClaudeLimitsArePartialExpireAndContainNoSessionDetails() throws {
        let data = try XCTUnwrap(ClaudeLimits.payload(Self.status))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private"))
        let report = try JSONDecoder().decode(ClaudeLimits.self, from: data)
        let base = SessionUsage(tokens: 140)
        let both = base.withClaudeLimits(report, now: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(both.tokens, 140)
        XCTAssertEqual(both.limits, ["5h 68% left", "7d 39% left"])
        XCTAssertEqual(both.resets.map(\.timeIntervalSince1970), [450, 900])
        XCTAssertEqual(base.withClaudeLimits(report, now: Date(timeIntervalSince1970: 450)).limits, ["7d 39% left"])
        XCTAssertEqual(base.withClaudeLimits(report, now: Date(timeIntervalSince1970: 900)), base)
        XCTAssertNil(ClaudeLimits.payload(Data("{}".utf8)))
        XCTAssertNil(ClaudeLimits.payload(Data(repeating: 0, count: 1_048_577)))
    }

    func testClaudeStatusLineForwardsInputAndPreservesTopicHookAndUserSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        let config = root.appendingPathComponent(".claude")
        let settings = config.appendingPathComponent("settings.json")
        try fm.createDirectory(at: config, withIntermediateDirectories: true)
        try fm.createDirectory(at: project.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let original = Data(#"{"statusLine":{"type":"command","command":"/bin/cat","padding":1}}"#.utf8)
        try original.write(to: settings)
        let cli = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("ccs")
        XCTAssertTrue(fm.isExecutableFile(atPath: cli.path))
        func makeStatus() -> ClaudeWorkspaceStatus? {
            ClaudeWorkspaceStatus(folder: project.path, topicHook: true, environment: ["HOME":root.path], cli: cli)
        }
        var status = makeStatus()
        let temporary = try XCTUnwrap(status?.settingsFile)
        XCTAssertFalse(try XCTUnwrap(status?.command).contains("/bin/cat"))
        XCTAssertEqual(try fm.attributesOfItem(atPath: temporary.path)[.posixPermissions] as? Int, 0o600)
        let scoped = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: temporary)) as? [String: Any])
        XCTAssertNotNil((scoped["hooks"] as? [String: Any])?["UserPromptSubmit"])
        let line = try XCTUnwrap(scoped["statusLine"] as? [String: Any])
        XCTAssertEqual(line["padding"] as? Int, 1)
        let command = try XCTUnwrap(line["command"] as? String)
        status?.listen()
        let other = try XCTUnwrap(makeStatus())
        other.listen()
        for data in [Self.status, Data("malformed\n".utf8)] {
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            let received = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertEqual(received, data)
        }
        let until = Date().addingTimeInterval(2)
        while status?.limits == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(status?.limits?.five_hour?.used_percentage, 32.1)
        XCTAssertNil(other.limits)
        status = nil
        XCTAssertFalse(fm.fileExists(atPath: temporary.path))
        XCTAssertEqual(try Data(contentsOf: settings), original)
        try Data(#"{"disableAllHooks":true}"#.utf8).write(to: settings)
        XCTAssertNil(makeStatus())
        try Data("{}".utf8).write(to: settings)
        XCTAssertNil(try XCTUnwrap(makeStatus()).settingsFile)
        try original.write(to: project.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertNil(makeStatus())
    }
}
