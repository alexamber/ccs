import AppKit
import XCTest
@testable import CCSApp

final class TerminalDirectoryTests: XCTestCase {
    func testDirectoryRequiresLocalHostAndMatchingProcessPath() {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).resolvingSymlinksInPath()
        let pid = getpid()
        XCTAssertNotNil(ReportEmbeddedTerminal.verifiedDirectory(cwd.absoluteString, pid: pid))
        for value in ["file://other.invalid" + cwd.path, "https://localhost" + cwd.path,
                      "file:///unrelated", "relative/path", cwd.absoluteString + "?ignore"] {
            XCTAssertNil(ReportEmbeddedTerminal.verifiedDirectory(value, pid: pid))
        }
        XCTAssertNil(ReportEmbeddedTerminal.verifiedDirectory(cwd.absoluteString, pid: 0))
    }

    func testOnlyVerifiedPTYDirectoryChangesNotifyTheBrowser() throws {
        _ = NSApplication.shared
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = parent.appendingPathComponent("Field notes", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let pane = ReportEmbeddedTerminal()
        defer { pane.stop() }
        var notifications = 0
        pane.onBrowsingDirectoryChange = {
            XCTAssertTrue(Thread.isMainThread)
            notifications += 1
        }
        let path = child.resolvingSymlinksInPath()
        let command = "cd 'Field notes' && printf '\\033]7;%s\\007' '\(path.absoluteString)'; exec /bin/cat"
        try pane.start(command: command, directory: parent.path, environment: [:])
        XCTAssertTrue(waitForUI { pane.browsingDirectory?.standardizedFileURL.path == path.standardizedFileURL.path })
        XCTAssertEqual(notifications, 1)
        let client = try XCTUnwrap(pane.terminal)
        MainActor.assumeIsolated {
            pane.hostCurrentDirectoryUpdate(source: client, directory: parent.absoluteString)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(pane.browsingDirectory?.standardizedFileURL.path, path.standardizedFileURL.path)
        XCTAssertEqual(notifications, 1)
    }
}
