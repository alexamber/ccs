import CCSAskUni
import AppKit
import AVFoundation
import CCSCore

if CommandLine.arguments.contains("--check-uni-access") {
    // A read-only preflight. Never ask for microphone consent at startup.
    let microphone: String
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined: microphone = "notDetermined"
    case .restricted: microphone = "restricted"
    case .denied: microphone = "denied"
    case .authorized: microphone = "authorized"
    @unknown default: microphone = "unknown"
    }
    print(MainActor.assumeIsolated { UniController.accessDescription } + " Microphone=" + microphone)
    exit(0)
}
let app = NSApplication.shared
#if DEBUG
if let i = CommandLine.arguments.firstIndex(of: "--peek-file"), i + 3 < CommandLine.arguments.count,
   let id = Int32(CommandLine.arguments[i + 3]) {
    let demo = TerminalPeekDemo()
    demo.open(URL(fileURLWithPath: CommandLine.arguments[i + 1]), tty: CommandLine.arguments[i + 2], window: id)
    withExtendedLifetime(demo) { app.run() }
    exit(0)
}
#endif
// Both builds still share workspace files and global hotkeys.
if NSWorkspace.shared.runningApplications.contains(where: {
    Product.isCCS($0.bundleIdentifier) && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
}) {
    DistributedNotificationCenter.default().postNotificationName(Product.showNotification, object: nil, userInfo: nil, deliverImmediately: true)
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
