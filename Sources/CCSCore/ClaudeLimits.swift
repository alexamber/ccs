import Foundation

/// Only quota measurements cross the process boundary. In particular, never
/// publish the raw status line, workspace, prompt, session ID or transcript path.
package struct ClaudeLimits: Codable, Equatable {
    package struct Window: Codable, Equatable {
        package let used_percentage: Double
        package let resets_at: Double
    }

    package let five_hour: Window?
    package let seven_day: Window?
    package let spend_limit: Window?

    package static let notification = Notification.Name(Product.bundleIdentifier + ".claude-limits")

    package static func payload(_ input: Data) -> Data? {
        guard input.count <= 1_048_576,
              let status = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              status["session_id"] is String else { return nil }
        let limits = status["rate_limits"] as? [String: Any] ?? [:]
        func window(_ name: String) -> Window? {
            guard let item = limits[name] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: item),
                  let value = try? JSONDecoder().decode(Window.self, from: data),
                  (0...100).contains(value.used_percentage), value.resets_at.isFinite else { return nil }
            return value
        }
        let value = Self(five_hour: window("five_hour"), seven_day: window("seven_day"), spend_limit: window("spend_limit"))
        return try? JSONEncoder().encode(value)
    }

    package func remaining(at now: Date) -> [(period: String, percentage: Int, reset: Date)] {
        [("5h", five_hour), ("7d", seven_day), ("Spend", spend_limit)].compactMap { period, window in
            guard let window, (0...100).contains(window.used_percentage),
                  window.resets_at > now.timeIntervalSince1970, window.resets_at < Date.distantFuture.timeIntervalSince1970 else { return nil }
            return (period, Int((100 - window.used_percentage).rounded()), Date(timeIntervalSince1970: window.resets_at))
        }
    }
}
