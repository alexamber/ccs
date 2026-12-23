import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class WorkspaceSessionPaneTests: XCTestCase {
    func testSessionsSizeSurvivesAutomaticGeometryAndSwitchingBetweenLayouts() throws {
        _ = NSApplication.shared
        let outer = ReportDivider(frame: NSRect(x: 0, y: 0, width: 1200, height: 680))
        let pane = WorkspaceSessionPane()
        let list = NSView(), first = ReportEmbeddedTerminal(), second = ReportEmbeddedTerminal()
        outer.install(report: NSView(), sidebar: pane, fraction: 0.4)
        pane.onLayoutChange = { [weak outer] in outer?.setSide(visible: $0, split: $1) }
        outer.setReportVisible(false)
        pane.show(terminal: first, chooser: list)
        XCTAssertLessThanOrEqual(list.frame.width, 340)
        func move(_ width: CGFloat) {
            pane.setPosition(pane.bounds.width - pane.dividerThickness - width, ofDividerAt: 0)
            XCTAssertEqual(list.frame.width, width, accuracy: 1)
        }
        move(334)
        let host = try XCTUnwrap(list.superview)
        // AppKit sometimes reports the previous (single pane) frame after
        // both hosts are already visible. It is not a divider drag.
        host.frame = pane.bounds
        pane.splitViewDidResizeSubviews(Notification(name: NSSplitView.didResizeSubviewsNotification, object: pane))
        pane.show(terminal: second, chooser: list)
        XCTAssertEqual(list.frame.width, 334, accuracy: 1)
        pane.show(terminal: second)
        pane.show(terminal: second, chooser: list)
        XCTAssertEqual(list.frame.width, 334, accuracy: 1)
        outer.setFrameSize(NSSize(width: 720, height: 700))
        XCTAssertFalse(pane.isVertical)
        XCTAssertLessThan(list.frame.height, 250)
        pane.setPosition(pane.bounds.height - pane.dividerThickness - 213, ofDividerAt: 0)
        XCTAssertEqual(list.frame.height, 213, accuracy: 1)
        outer.setFrameSize(NSSize(width: 1200, height: 700))
        XCTAssertTrue(pane.isVertical)
        XCTAssertEqual(list.frame.width, 334, accuracy: 1)
        outer.setReportVisible(true)
        pane.show(terminal: first, chooser: list, terminalVisible: false)
        XCTAssertEqual(list.frame.width, 334, accuracy: 1, "The document split must not widen Sessions")
        outer.setPosition(outer.bounds.width - outer.dividerThickness - 362, ofDividerAt: 0)
        XCTAssertEqual(list.frame.width, 362, accuracy: 1)
        pane.show(terminal: first, chooser: list)
        outer.setReportVisible(false)
        XCTAssertEqual(list.frame.width, 362, accuracy: 1)
        XCTAssertEqual(outer.fraction, 0.4, accuracy: 0.001)
        move(700)
        outer.setFrameSize(NSSize(width: 850, height: 550))
        XCTAssertLessThan(list.frame.width, 450)
        outer.setFrameSize(NSSize(width: 1200, height: 700))
        XCTAssertEqual(list.frame.width, 700, accuracy: 1, "Honor a deliberate wide split")
        outer.setFrameSize(NSSize(width: 720, height: 700))
        XCTAssertEqual(list.frame.height, 213, accuracy: 1)
    }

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
            XCTAssertGreaterThanOrEqual(right.width, 310)
            XCTAssertLessThanOrEqual(right.width, 340)
            XCTAssertGreaterThan(left.width, right.width * 2)
            XCTAssertTrue(picker.view.superview?.isOpaque == true)
            XCTAssertTrue(picker.view.superview?.clipsToBounds == true)
            XCTAssertTrue(item.terminal.superview?.clipsToBounds == true)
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
        let root = try XCTUnwrap(window.contentView)
        let split = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceSessionPane }.first)
        let host = try XCTUnwrap(item.terminal.superview)
        let gap = NSPoint(x: host.frame.maxX + split.dividerThickness / 2, y: host.frame.midY)
        let divider = split.convert(gap, to: nil)
        let timeline = item.terminal.timeline
        let mark = timeline.convert(NSPoint(x: timeline.bounds.maxX - 32, y: timeline.bounds.midY), to: nil)
        let nearEdge = timeline.convert(NSPoint(x: timeline.bounds.maxX - 8, y: timeline.bounds.midY), to: nil)
        timeline.pointerMoved(to: nearEdge)
        XCTAssertFalse(root.hitTest(root.convert(nearEdge, from: nil)) === timeline)
        XCTAssertTrue(root.hitTest(root.convert(mark, from: nil)) === timeline)
        XCTAssertTrue(root.hitTest(root.convert(divider, from: nil)) === split)
        split.setPosition(host.frame.width - 40, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let moved = timeline.convert(NSPoint(x: timeline.bounds.maxX - 32, y: timeline.bounds.midY), to: nil)
        XCTAssertNotEqual(moved.x, mark.x)
        XCTAssertFalse(root.hitTest(root.convert(moved, from: nil)) === timeline)

        // Cross both filter thresholds with an active search field. The
        // toolbar must remain inside its host even on the first layout pass.
        picker.focus()
        let search = try XCTUnwrap(views(picker.view).compactMap { $0 as? NSSearchField }.first)
        for width: CGFloat in [479, 480, 699, 700, 310] {
            split.setPosition(split.bounds.width - split.dividerThickness - width, ofDividerAt: 0)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(picker.view.bounds.width, width, accuracy: 1)
            XCTAssertEqual(picker.filters.grouping.isHidden, width < 700)
            XCTAssertEqual(picker.filters.compactNew, width < 480)
            XCTAssertTrue(picker.view.bounds.contains(search.convert(search.bounds, to: picker.view)))
            XCTAssertTrue(picker.hasFocus)
            if width == 700, let path = ProcessInfo.processInfo.environment["CCS_TEST_SESSION_PANE_CAPTURE"] {
                captureWindow(window, to: path + ".wide.png")
            }
        }

        // Open Files so the split crosses the stacking threshold even on
        // systems whose minimum window width is wider than that threshold.
        desk.toggleFiles()
        item.terminal.focus()
        window.setContentSize(NSSize(width: 840, height: 600))
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(split.isVertical)
        XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertFalse(item.terminal.convert(item.terminal.bounds, to: nil).intersects(picker.view.convert(picker.view.bounds, to: nil)))
        XCTAssertGreaterThan(item.terminal.bounds.height, picker.view.bounds.height * 1.65)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_SESSION_PANE_CAPTURE"] {
            captureWindow(window, to: path + ".stacked.png")
        }
        desk.toggleFiles()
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

    func testFilesSidebarDragAndResetKeepTheWorkspaceIntact() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh"]
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let desk = ReportDesk(engine: Engine(environment: { env }), defaults: defaults)
        defer { _ = desk.prepareForTermination {} }
        let file = home.appendingPathComponent("Review.txt")
        try "Field notes for review".write(to: file, atomically: true, encoding: .utf8)
        try "Feedback".write(to: home.appendingPathComponent("Participant feedback and follow-up questions.md"),
                             atomically: true, encoding: .utf8)
        let item = ReportRunningSession(key: "claude:notes", title: "Review field notes", folder: home.path,
                                        provider: "Claude", report: nil)
        XCTAssertTrue(desk.sessions.reserve(item.key))
        try desk.sessions.start(item, command: "printf 'Field notes ready.\\n'; exec /bin/cat", environment: env)
        desk.openTerminal(folder: home, screen: try XCTUnwrap(NSScreen.main), destination: .running(item))
        XCTAssertTrue(desk.open(file, nearby: [file], origin: item.key))
        desk.toggleChooser()
        desk.toggleFiles()
        let window = try XCTUnwrap(desk.header.window)
        let root = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 1180, height: 660))
        root.layoutSubtreeIfNeeded()
        let browser = try XCTUnwrap(root.subviews.compactMap { $0 as? WorkspaceBrowser }.first)
        let artifact = try XCTUnwrap(views(root).compactMap { $0 as? ArtifactDocumentPreview }.first)
        let text = try XCTUnwrap(views(artifact).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Artifact text" })
        XCTAssertTrue(waitForUI { text.string.contains("Field notes") })
        text.setSelectedRange(NSRange(location: 0, length: 5))
        let terminal = try XCTUnwrap(item.terminal.terminal)
        let pid = terminal.process.shellPid
        let split = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceSessionPane }.first)
        func checkPanes() {
            XCTAssertTrue(split.hasChooser && split.showsTerminal)
            XCTAssertTrue(terminal.process.running)
            XCTAssertEqual(terminal.process.shellPid, pid)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 5))
            XCTAssertEqual(browser.frame.maxX, artifact.convert(artifact.bounds, to: root).minX, accuracy: 1)
        }
        XCTAssertEqual(browser.bounds.width, 252)
        let handle = try XCTUnwrap(browser.subviews.first { $0.accessibilityRole() == .splitter })
        let scroll = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertLessThanOrEqual(scroll.frame.maxX, handle.frame.minX)
        func resizeFiles(by distance: CGFloat, clicks: Int = 1) throws {
            let at = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            XCTAssertTrue(root.hitTest(root.convert(at, from: nil)) === handle)
            func send(_ type: NSEvent.EventType, _ delta: CGFloat) throws {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: at.x + delta, y: at.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
                window.sendEvent(event)
            }
            try send(.leftMouseDown, 0)
            if distance != 0 {
                try send(.leftMouseDragged, distance / 2)
                try send(.leftMouseDragged, distance)
            }
            try send(.leftMouseUp, distance)
            root.layoutSubtreeIfNeeded()
        }
        let initialWindow = window.frame
        let firstResponder = window.firstResponder
        try resizeFiles(by: 176)
        XCTAssertEqual(browser.bounds.width, 428, accuracy: 1)
        XCTAssertEqual(window.frame, initialWindow)
        XCTAssertTrue(window.firstResponder === firstResponder)
        checkPanes()
        func captureLayout(_ suffix: String) throws {
            guard let path = ProcessInfo.processInfo.environment["CCS_TEST_BROWSER_CAPTURE"] else { return }
            let image = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path + suffix))
        }
        try captureLayout("")
        desk.toggleSidebar()
        XCTAssertTrue(browser.isHidden)
        desk.toggleSidebar()
        XCTAssertEqual(browser.bounds.width, 428, accuracy: 1)
        XCTAssertTrue(handle.accessibilityPerformIncrement())
        XCTAssertEqual(browser.bounds.width, 448, accuracy: 1)
        XCTAssertTrue(handle.accessibilityPerformDecrement())
        XCTAssertEqual(browser.bounds.width, 428, accuracy: 1)
        try resizeFiles(by: 420)
        XCTAssertLessThanOrEqual(browser.bounds.width, root.bounds.width / 2)
        let expanded = browser.bounds.width
        window.setContentSize(NSSize(width: 840, height: 660))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.bounds.width, 840, accuracy: 1)
        XCTAssertLessThan(browser.bounds.width, expanded)
        XCTAssertGreaterThanOrEqual(split.bounds.width, 300)
        XCTAssertGreaterThanOrEqual(artifact.bounds.width, 230)
        checkPanes()
        try captureLayout(".narrow.png")
        window.setContentSize(NSSize(width: 1180, height: 660))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(browser.bounds.width, expanded, accuracy: 1)
        try resizeFiles(by: -540)
        XCTAssertEqual(browser.bounds.width, 190, accuracy: 1)
        try resizeFiles(by: 0, clicks: 2)
        XCTAssertEqual(browser.bounds.width, 252)
        checkPanes()
        window.setContentSize(NSSize(width: 720, height: 660))
        root.layoutSubtreeIfNeeded()
        let compact = browser.bounds.width
        XCTAssertEqual(compact, min(252, root.bounds.width * 0.30), accuracy: 1)
        try resizeFiles(by: 40)
        XCTAssertGreaterThan(browser.bounds.width, compact)
        try resizeFiles(by: 0, clicks: 2)
        XCTAssertEqual(browser.bounds.width, compact, accuracy: 1)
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
