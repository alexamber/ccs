import Foundation
import XCTest
@testable import CCSAskUni

final class ProviderTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    // Exercise the real Process and stdin path without a login or network requests.
    private func fixture(_ command: String) throws -> URL {
        let path = dir.appendingPathComponent("codex")
        let script = """
        #!/bin/sh
        set -eu
        test -s schema.json
        printf '%s\\n' "$@" > "${0%/*}/args"
        cat > "${0%/*}/input"
        pwd > "${0%/*}/work"
        \(command)
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return path
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
    }

    private let success = """
    cat > answer.json <<'END'
    {"summary":"  Hold the rollout.  ","sections":[{"heading":"Evidence","body":"Rate > 1%"},{"heading":"","body":" " }],
     "sources":[{"title":"Real","url":"https://example.org/a"},{"title":"Unsafe","url":"file:///a"}]}
    END
    """

    func testIsolatedStdinAndBoundedFollowUp() async throws {
        let previous = (0..<11).map { Turn(question: "Q\($0)", context: "private", answer: Answer(summary: "A\($0)")) }
        let result = try await Provider.request(executable: fixture(success), turns: previous,
            question: "next question", context: "Confidential capture", image: nil, web: false, format: .text)
        XCTAssertEqual(result, Answer(summary: "Hold the rollout."))
        let args = try read("args")
        for value in ["--ephemeral", "--ignore-user-config", "--no-subagents", "read-only", "features.shell_tool=false",
                      "features.apps=false", "features.hooks=false", "web_search=\"disabled\"", "history.persistence=\"none\""] {
            XCTAssertTrue(args.contains(value))
        }
        for value in ["next question", "Confidential capture", "Q10", "--image"] {
            XCTAssertFalse(args.contains(value))
        }
        let data = try Data(contentsOf: dir.appendingPathComponent("input"))
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["question"] as? String, "next question")
        XCTAssertEqual(payload["selection"] as? String, "Confidential capture")
        let history = try XCTUnwrap(payload["history"] as? [[String: String]])
        XCTAssertEqual(history.count, 8)
        XCTAssertEqual(history.first?["question"], "Q0")
        XCTAssertEqual(history.last?["answer"], "A10")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try read("work").trimmed))
    }

    func testImageWebAndStructuredBrief() async throws {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let result = try await Provider.request(executable: fixture("test -s selection.png\n" + success),
            turns: [], question: "", context: "image", image: png, web: true, format: .html)
        XCTAssertEqual(result.sections.map(\.heading), ["Evidence"])
        XCTAssertEqual(result.sources.map(\.url), ["https://example.org/a"])
        XCTAssertTrue(try read("args").contains("web_search=\"live\""))
        XCTAssertTrue(try read("args").contains("--image\nselection.png"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try read("work").trimmed))
    }

    func testFailuresAndCleanup() async throws {
        let scenarios: [(String, Provider.Failure)] = [
            ("echo unexpected > answer.json", .malformed),
            ("echo '401 unauthorized: private data' >&2; exit 1", .login),
            ("exec /bin/sleep 15", .timedOut)
        ]
        for (command, expected) in scenarios {
            do {
                _ = try await Provider.request(executable: fixture(command), turns: [], question: "test",
                    context: "", image: nil, web: false, format: .auto, timeout: .seconds(1))
                XCTFail("Missing error")
            } catch {
                XCTAssertEqual(error as? Provider.Failure, expected)
                XCTAssertFalse(error.localizedDescription.contains("private data"))
                XCTAssertFalse(FileManager.default.fileExists(atPath: try read("work").trimmed))
            }
        }
    }

    func testCancelInterruptsRunningProcess() async throws {
        let cli = try fixture("exec /bin/sleep 15")
        let job = Task {
            try await Provider.request(executable: cli, turns: [], question: "test",
                context: "", image: nil, web: false, format: .auto)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("work").path),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        job.cancel()
        do { _ = try await job.value; XCTFail("Cancellation ignored") }
        catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: try read("work").trimmed))
    }
}
