import AppKit
import CCSCore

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
if NSRunningApplication.runningApplications(withBundleIdentifier: Product.bundleIdentifier).contains(where: {
    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
}) {
    DistributedNotificationCenter.default().postNotificationName(Product.showNotification, object: nil, userInfo: nil, deliverImmediately: true)
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
