import Foundation

extension CodexProvider {
    /// Optional cumulative estimates for one completed Uni conversation.
    /// Call on a background queue with its own provider. This never starts a
    /// model turn or substitutes account-wide activity for a missing estimate.
    package func uniCosts(_ threadID: String) throws -> (usd: Double?, credits: Double?) {
        guard UUID(uuidString: threadID) != nil else { return (nil, nil) }
        let connection = try client(allowMetadata: false)
        guard connection.isShared else { return (nil, nil) }
        let result = try connection.request("account/usage/read", ["threadId": threadID])
        guard let usage = result["threadUsage"] as? [String: Any],
              usage["threadId"] as? String == threadID else { return (nil, nil) }

        func micros(_ field: String) -> Double? {
            guard let number = usage[field] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = Int64(number.stringValue), value >= 0 else { return nil }
            return Double(value) / 1_000_000
        }
        return (micros("estimatedUsageUsdMicros"), micros("estimatedUsageCreditsMicros"))
    }
}
