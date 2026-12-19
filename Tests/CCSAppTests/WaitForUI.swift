import Foundation

/// Wait only for the state change under test. Native input and full-screen
/// benchmarks that dispatch AppKit events use their own event pumps.
func waitForUI(timeout: TimeInterval = 4, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return true
}
