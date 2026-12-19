import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class WorkspaceSessionPaneTests: XCTestCase {
    func testSessionShortcutAndCommandKShareTheRightPaneAndRestoreTheLiveGrid() throws {
        _ = NSApplication.shared
        let prior = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(prior) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = home.appendingPathComponent("Field notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "ccs-test-session-pane-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh"]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(index: SessionIndex(projects: home.appendingPathComponent("projects"), cache: home.appendingPathComponent("cache")),
                           runner: { _, _, _, _ in CommandResult(out: "[]") },
                           codex: CodexProvider(environment: e, enabled: false), environment: e)
        })
        let desk = ReportDesk(engine: engine, defaults: defaults)
        let registry = ReportDeskRegistry { desk }
        defer { _ = registry.prepareForTermination {} }
        XCTAssertFalse(registry.presentSessionPicker(repeatedHotkey: false))
        let item = ReportRunningSession(key: "claude:notes", title: "Review field notes", folder: folder.path,
                                        provider: "Claude", report: nil)
        XCTAssertTrue(registry.sessions.reserve(item.key))
        try registry.sessions.start(item, command: "printf 'Field notes ready for review.\\n'; exec /bin/cat", environment: env)
        XCTAssertTrue(registry.focusEmbedded(sessionKey: item.key))
        let window = try XCTUnwrap(desk.header.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1180, height: 660))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let client = try XCTUnwrap(item.terminal.terminal)
        guard waitUntil({
            window.isKeyWindow && window.isOnActiveSpace && window.firstResponder === client &&
                client.visibleRowsText(0..<3).joined().contains("Field notes ready")
        }) else {
            return XCTFail("Terminal activation failed. Key \(window.isKeyWindow), active Space \(window.isOnActiveSpace), focus \(window.firstResponder === client)")
        }
        let titles = ["Summarize interviews", "Check the response rate", "Prepare the next survey"]
        let saved = titles.enumerated().map { index, title in
            Session(id: "saved-\(index)", cwd: folder.path, mtime: Date().timeIntervalSince1970 - Double(300 * (index + 1)), title: title)
        }
        desk.applyHistory(HistorySnapshot(sessions: saved, issues: [:], installedProviders: [.claude]))

        try checkTerminalLayout(registry, desk, item, window)
        try checkArtifactLayout(registry, desk, item, window)
        window.orderOut(nil)
        XCTAssertFalse(registry.presentSessionPicker(repeatedHotkey: false))
        XCTAssertFalse(window.isVisible)
    }

    private func checkTerminalLayout(_ registry: ReportDeskRegistry, _ desk: ReportDesk,
                                     _ item: ReportRunningSession, _ window: NSWindow) throws {
        let client = try XCTUnwrap(item.terminal.terminal)
        let pid = client.process.shellPid
        let grid = client.terminalStateSnapshot().dimensions
        let original = item.terminal.convert(item.terminal.bounds, to: nil)
        XCTAssertGreaterThan(original.width, 850)
        XCTAssertFalse(desk.artifactVisible)
        let windows = visibleWindows
        let toggle = try key("k", code: 40, in: window, flags: .command)
        let escape = try key("\u{1B}", code: 53, in: window)

        for shortcut in [true, false] {
            if shortcut { XCTAssertTrue(registry.presentSessionPicker(repeatedHotkey: false)) }
            else { XCTAssertTrue(window.performKeyEquivalent(with: toggle)) }
            let picker = try focusedPicker(in: window)
            XCTAssertTrue(client.window === window)
            XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
            let left = item.terminal.convert(item.terminal.bounds, to: nil)
            let right = picker.view.convert(picker.view.bounds, to: nil)
            XCTAssertGreaterThan(left.width, 0)
            XCTAssertGreaterThan(right.width, 0)
            XCTAssertEqual(left.minX, original.minX, accuracy: 1)
            XCTAssertLessThanOrEqual(left.maxX, right.minX + 1)
            XCTAssertEqual(right.maxX, original.maxX, accuracy: 1)
            XCTAssertTrue(waitUntil { client.terminalStateSnapshot().dimensions.cols < grid.cols })
            XCTAssertEqual(visibleWindows, windows)
            XCTAssertTrue(window.childWindows?.isEmpty ?? true)
            if shortcut {
                if let path = ProcessInfo.processInfo.environment["CCS_TEST_SESSION_PANE_CAPTURE"] {
                    captureWindow(window, to: path)
                }
                NSApp.sendEvent(escape)
            } else {
                XCTAssertTrue(window.performKeyEquivalent(with: toggle))
            }
            XCTAssertTrue(waitUntil {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.firstResponder === client && client.terminalStateSnapshot().dimensions == grid
            })
            XCTAssertTrue(picker.view.window == nil || picker.view.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(item.terminal.convert(item.terminal.bounds, to: nil), original)
            XCTAssertTrue(desk.displayedSession === item)
            XCTAssertTrue(item.terminal.terminal === client)
            XCTAssertEqual(client.process.shellPid, pid)
            XCTAssertTrue(client.process.running)
            XCTAssertEqual(registry.sessions.running.count, 1)
        }

        // Make room for a narrow window while Sessions is already open.
        desk.toggleChooser()
        let picker = try focusedPicker(in: window)
        item.terminal.focus()
        window.setContentSize(NSSize(width: 720, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(picker.hasFocus)
        window.setContentSize(NSSize(width: 1180, height: 660))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(picker.hasFocus)
        let close = try XCTUnwrap(views(desk.header).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "Close Sessions pane"
        })
        XCTAssertFalse(close.isHiddenOrHasHiddenAncestor)
        close.performClick(nil)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertTrue(close.isHidden)
        XCTAssertEqual(client.process.shellPid, pid)
    }

    private func checkArtifactLayout(_ registry: ReportDeskRegistry, _ desk: ReportDesk,
                                     _ item: ReportRunningSession, _ window: NSWindow) throws {
        let file = URL(fileURLWithPath: item.folder).appendingPathComponent("Review.txt")
        try "Draft for review".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(registry.open(file, nearby: [file], origin: item.key, screen: window.screen))
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        let artifact = try XCTUnwrap(views(root).compactMap { $0 as? ArtifactDocumentPreview }.first)
        let reader = try XCTUnwrap(artifact.reader)
        let client = try XCTUnwrap(item.terminal.terminal)
        let original = artifact.convert(artifact.bounds, to: nil)
        let terminal = item.terminal.convert(item.terminal.bounds, to: nil)
        let windows = visibleWindows
        XCTAssertTrue(desk.artifactVisible)
        XCTAssertTrue(registry.presentSessionPicker(repeatedHotkey: false))
        let picker = try focusedPicker(in: window)
        let right = picker.view.convert(picker.view.bounds, to: nil)
        XCTAssertTrue(artifact.reader === reader && reader.window === window)
        XCTAssertFalse(reader.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(artifact.convert(artifact.bounds, to: nil), original)
        XCTAssertEqual(right.minX, terminal.minX, accuracy: 1)
        XCTAssertEqual(right.width, terminal.width, accuracy: 1)
        XCTAssertTrue(client.window === window && client.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(visibleWindows, windows)
        NSApp.sendEvent(try key("\u{1B}", code: 53, in: window))
        XCTAssertTrue(waitUntil { window.firstResponder === client })
        XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(artifact.reader === reader)
        XCTAssertEqual(artifact.convert(artifact.bounds, to: nil), original)
        XCTAssertTrue(desk.displayedSession === item)
    }

    private var visibleWindows: Set<ObjectIdentifier> {
        Set(NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.map(ObjectIdentifier.init))
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func focusedPicker(in window: NSWindow) throws -> ReportSessionPicker {
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(views(root).compactMap { $0 as? NSTableView }.first { $0.delegate is ReportSessionPicker })
        let picker = try XCTUnwrap(table.delegate as? ReportSessionPicker)
        let filter = try XCTUnwrap(views(picker.view).compactMap { $0 as? NSSearchField }.first)
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(waitUntil { filter.currentEditor() != nil && window.firstResponder === filter.currentEditor() })
        return picker
    }

    private func key(_ value: String, code: UInt16, in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true),
               ![.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        }
        return condition()
    }
}
