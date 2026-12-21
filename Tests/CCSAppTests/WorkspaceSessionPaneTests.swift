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
        let saved = try titles.enumerated().map { index, title in
            var session = Session(id: "saved-\(index)", cwd: folder.path,
                                  mtime: Date().timeIntervalSince1970 - Double(300 * (index + 1)), title: title)
            session.last = ["Compare onboarding answers", "Follow up with six participants", "Draft three questions"][index]
            let transcript = home.appendingPathComponent("saved-\(index).jsonl")
            let entry = ["type": "user", "message": ["role": "user", "content": title]] as [String: Any]
            try JSONSerialization.data(withJSONObject: entry).write(to: transcript)
            session.transcriptURL = transcript
            return session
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

        // Resizing must not redirect an in-progress terminal command to search.
        desk.toggleChooser()
        let picker = try focusedPicker(in: window)
        item.terminal.focus()
        window.setContentSize(NSSize(width: 720, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertFalse(item.terminal.convert(item.terminal.bounds, to: nil).intersects(picker.view.convert(picker.view.bounds, to: nil)))
        picker.focus()
        window.setContentSize(NSSize(width: 1180, height: 660))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(picker.hasFocus)
        let close = try XCTUnwrap(views(desk.header).compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "pane.sessions"
        })
        XCTAssertFalse(close.isHiddenOrHasHiddenAncestor)
        let zoom = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let topic = desk.header.topic
        XCTAssertGreaterThan(topic.convert(topic.bounds, to: nil).minX, zoom.convert(zoom.bounds, to: nil).maxX)
        // Drive both the label and the icon through the window. An overlaid
        // title bar can otherwise swallow clicks that performClick bypasses.
        func click(_ control: NSControl, at x: CGFloat) throws {
            let location = control.convert(NSPoint(x: x, y: control.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            XCTAssertTrue(window.contentView?.hitTest(location) === control)
            let down = try event(.leftMouseDown)
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            NSApp.sendEvent(down)
        }
        XCTAssertTrue(desk.header.mouseDownCanMoveWindow)
        XCTAssertFalse(close.mouseDownCanMoveWindow)
        try click(close, at: close.bounds.midX)
        XCTAssertTrue(picker.view.window == nil || picker.view.isHiddenOrHasHiddenAncestor, "The session label did not close the list")
        XCTAssertTrue(window.firstResponder === client)
        try click(close, at: 8)
        XCTAssertTrue(picker.hasFocus)
        close.performClick(nil)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertFalse(close.isHidden)
        XCTAssertTrue(close.toolTip?.hasPrefix("Show Sessions (⌘K)") == true)
        XCTAssertEqual(close.title, item.title)
        XCTAssertEqual(client.process.shellPid, pid)

        try click(topic, at: topic.bounds.midX)
        let browser = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? WorkspaceBrowser }.first)
        let tabs = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let field = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        XCTAssertEqual(browser.section, .topics)
        try click(tabs, at: tabs.bounds.width * 0.75)
        XCTAssertTrue(waitUntil { browser.section == .files })
        item.terminal.focus()
        XCTAssertTrue(window.firstResponder === client)
        try click(tabs, at: tabs.bounds.width * 0.75)
        XCTAssertTrue(waitUntil { field.currentEditor() != nil && window.firstResponder === field.currentEditor() })
        XCTAssertFalse(browser.isHidden)
        try click(desk.header.artifact, at: desk.header.artifact.bounds.midX)
        XCTAssertTrue(browser.isHidden)
        XCTAssertTrue(window.firstResponder === client)
    }

    private func checkArtifactLayout(_ registry: ReportDeskRegistry, _ desk: ReportDesk,
                                     _ item: ReportRunningSession, _ window: NSWindow) throws {
        let file = URL(fileURLWithPath: item.folder).appendingPathComponent("Review.txt")
        try "Field notes\n\nThree interviews to review.\nCompare the onboarding answers.".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(registry.open(file, nearby: [file], origin: item.key, screen: window.screen))
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        let artifact = try XCTUnwrap(views(root).compactMap { $0 as? ArtifactDocumentPreview }.first)
        let reader = try XCTUnwrap(artifact.reader)
        let client = try XCTUnwrap(item.terminal.terminal)
        let original = artifact.convert(artifact.bounds, to: nil)
        let pid = client.process.shellPid
        let content = try XCTUnwrap(views(reader).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Artifact text" })
        XCTAssertTrue(waitUntil { content.string.contains("Three interviews") })
        let passage = (content.string as NSString).range(of: "Three interviews")
        content.setSelectedRange(passage)
        let windows = visibleWindows
        XCTAssertTrue(desk.artifactVisible)
        let controls = views(desk.header).compactMap { $0 as? NSButton }
        let sessionsToggle = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "pane.sessions" })
        let terminalToggle = try XCTUnwrap(sessionsToggle.menu?.items.first { $0.action == #selector(ReportDesk.toggleTerminal) })
        let documentToggle = try XCTUnwrap(desk.header.artifact.menu?.items.first { $0.action == #selector(ReportDesk.toggleArtifact) })
        func toggle(_ command: NSMenuItem) throws {
            XCTAssertTrue(desk.validateMenuItem(command))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command))
        }
        XCTAssertTrue(desk.validateMenuItem(terminalToggle))
        XCTAssertEqual(terminalToggle.title, "Hide Terminal")
        XCTAssertEqual(sessionsToggle.title, item.title)
        XCTAssertNotNil(sessionsToggle.image)
        sessionsToggle.performClick(nil)
        let picker = try focusedPicker(in: window)
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let footer = try XCTUnwrap(views(root).compactMap { $0 as? SessionFooter }.first)
        desk.toggleFiles()
        root.layoutSubtreeIfNeeded()

        func checkPanes() {
            root.layoutSubtreeIfNeeded()
            let panes: [NSView] = [browser, artifact, item.terminal, picker.view]
            for (index, pane) in panes.enumerated() {
                XCTAssertTrue(pane.window === window && !pane.isHiddenOrHasHiddenAncestor)
                let rect = pane.convert(pane.bounds, to: nil)
                XCTAssertGreaterThan(rect.width, 200)
                XCTAssertGreaterThan(rect.height, 130)
                for other in panes.dropFirst(index + 1) {
                    XCTAssertFalse(rect.intersects(other.convert(other.bounds, to: nil)))
                }
            }
            XCTAssertFalse(footer.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(content.selectedRange(), passage)
            XCTAssertTrue(artifact.reader === reader && reader.window === window)
            XCTAssertTrue(window === client.window && !client.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(desk.displayedSession === item)
            XCTAssertEqual(client.process.shellPid, pid)
            XCTAssertTrue(client.process.running)
            XCTAssertEqual(visibleWindows, windows)
        }
        checkPanes()
        // The narrow layout also has a native, draggable divider.
        let split = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceSessionPane }.first)
        let previous = picker.view.bounds.height
        split.setPosition(item.terminal.bounds.height + SessionFooter.height - 32, ofDividerAt: 0)
        root.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(picker.view.bounds.height, previous)
        let input = try XCTUnwrap(views(picker.view).compactMap { $0 as? NSSearchField }.first)
        picker.focus()
        input.stringValue = "notes"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
        let topics = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Workspace topic" })
        topics.performClick(nil)
        XCTAssertEqual(browser.section, .topics)
        XCTAssertTrue(browser.hasFocus)
        desk.toggleFiles()
        XCTAssertEqual(browser.section, .files)
        desk.toggleFiles()
        XCTAssertTrue(browser.isHidden)
        XCTAssertTrue(picker.hasFocus)
        XCTAssertEqual(picker.query, "notes")
        desk.toggleFiles()
        picker.focus()
        window.setContentSize(NSSize(width: 1512, height: 820))
        checkPanes()
        XCTAssertTrue(picker.hasFocus)
        XCTAssertLessThanOrEqual(item.terminal.convert(item.terminal.bounds, to: nil).maxX,
                                 picker.view.convert(picker.view.bounds, to: nil).minX)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_FOUR_PANES_CAPTURE"] {
            captureWindow(window, to: path)
        }
        // Visibility controls preserve the filtered list and the running shell.
        try toggle(terminalToggle)
        XCTAssertTrue(client.isHiddenOrHasHiddenAncestor)
        XCTAssertNil(desk.displayedSession)
        XCTAssertNil(registry.focusedSession)
        XCTAssertTrue(item.owner === desk)
        XCTAssertTrue(picker.hasFocus)
        XCTAssertEqual(picker.query, "notes")
        XCTAssertTrue(window.performKeyEquivalent(with: try key("j", code: 38, in: window, flags: .command)))
        XCTAssertTrue(window.firstResponder === client)
        checkPanes()
        let second = ReportRunningSession(key: "claude:other", title: "More notes", folder: item.folder, provider: "Claude", report: nil)
        XCTAssertTrue(registry.sessions.reserve(second.key))
        try registry.sessions.start(second, command: "exec /bin/cat", environment: ["HOME": item.folder, "PATH": "/usr/bin:/bin"])
        desk.choose(second.key)
        XCTAssertTrue(desk.displayedSession === second)
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertNil(desk.header.artifact.fileURL)
        XCTAssertNil(second.report)
        XCTAssertTrue(picker.view.window === window)
        XCTAssertTrue(window.firstResponder === second.terminal.terminal)
        XCTAssertEqual(picker.query, "notes")
        desk.choose(item.key)
        window.setContentSize(NSSize(width: 1180, height: 660))
        checkPanes()
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertEqual(picker.query, "notes")
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_FOUR_PANES_CAPTURE"] {
            captureWindow(window, to: path + ".stacked.png")
        }
        XCTAssertEqual(picker.view.bounds.height, previous + 32, accuracy: 1)
        let size = client.font.pointSize
        XCTAssertTrue(window.performKeyEquivalent(with: try key("=", code: 24, in: window, flags: .command)))
        XCTAssertGreaterThan(client.font.pointSize, size)
        NSApp.sendEvent(try key("x", code: 7, in: window))
        XCTAssertTrue(waitUntil { client.visibleRowsText(0..<3).joined().contains("x") })
        desk.toggleFiles()
        XCTAssertTrue(window.firstResponder === client)
        picker.focus()
        let escape = try key("\u{1B}", code: 53, in: window)
        NSApp.sendEvent(escape)
        XCTAssertTrue(picker.query.isEmpty)
        NSApp.sendEvent(escape)
        XCTAssertTrue(waitUntil { window.firstResponder === client })
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(picker.view.window == nil || picker.view.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(artifact.reader === reader)
        XCTAssertEqual(artifact.convert(artifact.bounds, to: nil), original)
        XCTAssertTrue(desk.displayedSession === item)

        // Reading alone uses the full width and keeps the attached session,
        // its PID and its queued comment. Uni must reveal the same terminal.
        let selection = ReviewSelection(url: file, location: "Line 3", excerpt: "Three interviews")
        item.notes.add(selection, comment: "Compare the answers")
        try toggle(terminalToggle)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(item.owner === desk && item.terminal.window === window)
        XCTAssertTrue(desk.validateMenuItem(documentToggle))
        XCTAssertTrue(sessionsToggle.isEnabled)
        XCTAssertEqual(artifact.bounds.width, root.bounds.width, accuracy: 1)
        XCTAssertFalse(window.firstResponder === client)
        desk.header.previewToggle.performClick(nil)
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertTrue(desk.displayedSession === item)
        XCTAssertTrue(window.firstResponder === client)
        desk.header.previewToggle.performClick(nil)
        XCTAssertTrue(desk.artifactVisible)
        XCTAssertEqual(content.selectedRange(), passage)
        try toggle(terminalToggle)
        XCTAssertTrue(registry.focusEmbedded(sessionKey: item.key))
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.displayedSession === item)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertEqual(item.notes.count, 1)
        XCTAssertEqual(client.process.shellPid, pid)
        XCTAssertEqual(artifact.convert(artifact.bounds, to: nil), original)
        XCTAssertEqual(content.selectedRange(), passage)

        let close = NSMenuItem(title: "", action: #selector(ReportDesk.closeSessionOrWorkspace), keyEquivalent: "w")
        XCTAssertTrue(desk.validateMenuItem(close))
        XCTAssertEqual(close.title, "End Session")
        reader.focusText()
        XCTAssertTrue(desk.validateMenuItem(close))
        XCTAssertEqual(close.title, "Hide Document")
        XCTAssertTrue(window.performKeyEquivalent(with: try key("w", code: 13, in: window, flags: .command)))
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertEqual(client.process.shellPid, pid)
        XCTAssertNil(window.attachedSheet)
        try toggle(documentToggle)
        XCTAssertTrue(desk.artifactVisible)
        XCTAssertTrue(desk.validateMenuItem(close))
        XCTAssertEqual(close.title, "Hide Document")
        topics.performClick(nil)
        topics.performClick(nil)
        XCTAssertTrue(desk.validateMenuItem(close))
        XCTAssertEqual(close.title, "Hide Document")
        XCTAssertEqual(client.process.shellPid, pid)
        try toggle(terminalToggle)
        registry.sessions.close(item)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.validateMenuItem(terminalToggle))
        XCTAssertTrue(picker.view.window == nil || picker.view.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(artifact.bounds.width, root.bounds.width, accuracy: 1)
        XCTAssertEqual(content.selectedRange(), passage)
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
