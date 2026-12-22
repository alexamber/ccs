import Foundation
import XCTest
@testable import CCSAskUni

final class AskChannelTests: XCTestCase {
    /// An encoded screenshot is much larger than the stdin pipe. Exercise the
    /// production send loop while the other endpoint drains it in smaller reads.
    func testScreenshotDeliverySurvivesBackpressure() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let payload = Data(repeating: 123, count: 4 * 1024 * 1024).base64EncodedData()
        let count = payload.count + 1
        let repetitions = ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1" ? 3 : 1
        for _ in 0..<repetitions {
            let client = Process()
            client.executableURL = URL(fileURLWithPath: "/bin/sh")
            client.arguments = ["-c", "/usr/bin/head -c \(count) | /usr/bin/wc -c"]
            var elapsed: Int?
            try await AskChannel.run(client, initial: [payload], scratch: scratch, timeout: .seconds(15)) { line, ms in
                XCTAssertEqual(Int(String(decoding: line, as: UTF8.self).trimmed), count)
                elapsed = ms
                return .finish
            }
            let ms = try XCTUnwrap(elapsed)
            if repetitions > 1 { print("Screenshot pipe ms", ms) }
        }
    }
}
