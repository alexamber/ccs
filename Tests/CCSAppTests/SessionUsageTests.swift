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
