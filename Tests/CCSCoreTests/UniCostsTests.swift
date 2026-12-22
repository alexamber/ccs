import Foundation
import XCTest
@testable import CCSCore

final class UniCostsTests: XCTestCase {
    let id = UUID().uuidString.lowercased()

    func testReadsOnlyMatchingThreadEstimates() throws {
        let client = MockCodexConnection { [id] method, params in
            XCTAssertEqual(method, "account/usage/read")
            XCTAssertEqual(params as? [String: String], ["threadId": id])
            return ["threadUsage": ["threadId": id, "estimatedUsageUsdMicros": 50_123,
                                    "estimatedUsageCreditsMicros": 1_500_000]]
        }
        let result = try CodexProvider(connector: { client }).uniCosts(id)
        XCTAssertEqual(result.usd, 0.050123)
        XCTAssertEqual(result.credits, 1.5)
        XCTAssertEqual(client.calls.count, 1)
    }

    func testMissingBillingRouteOtherThreadAndAccountSummaryAreNeverZero() throws {
        for usage: Any in [NSNull(), ["threadId": UUID().uuidString, "estimatedUsageUsdMicros": 500_000],
                           ["estimatedUsageCreditsMicros": 300]] {
            let client = MockCodexConnection { _, _ in
                ["summary": ["lifetimeTokens": 1_000_000], "threadUsage": usage]
            }
            let result = try CodexProvider(connector: { client }).uniCosts(id)
            XCTAssertNil(result.usd)
            XCTAssertNil(result.credits)
        }
    }

    func testDoesNotQueryPrivateServerOrUseInvalidOrUnscopedIDs() throws {
        let privateClient = MockCodexConnection(shared: false) { _, _ in XCTFail("Unshared query"); return [:] }
        let provider = CodexProvider(connector: { privateClient })
        XCTAssertNil(try provider.uniCosts(id).usd)
        XCTAssertTrue(privateClient.calls.isEmpty)
        let unscoped = CodexProvider(connector: { XCTFail("Invalid id"); return privateClient })
        XCTAssertNil(try unscoped.uniCosts("").credits)
    }

    func testMissingAndInvalidAmountsStayUnknownWithoutHidingOtherField() throws {
        for amount: Any in [NSNull(), true, "3", -1, 0.5, Double.infinity] {
            let client = MockCodexConnection { [id] _, _ in
                ["threadUsage": ["threadId": id, "estimatedUsageUsdMicros": amount,
                                 "estimatedUsageCreditsMicros": 0]]
            }
            let result = try CodexProvider(connector: { client }).uniCosts(id)
            XCTAssertNil(result.usd)
            XCTAssertEqual(result.credits, 0)
        }
    }
}
