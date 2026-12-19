import AppKit
import CCSCore
import WebKit
import Quartz
import XCTest
@testable import CCSApp

final class ReportDeskTests: XCTestCase {
    func testRealPTYRemainsInOneWindowThroughNavigationAndReopening() throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let reports = ["Report.html", "Notes.html"].map { folder.appendingPathComponent($0) }
        for file in reports { try "<title>\(file.lastPathComponent)</title><h1>\(file.lastPathComponent)</h1>".write(to: file, atomically: true, encoding: .utf8) }
        // An interactive stand-in records its real PID and stays alive reading the PTY.
        for cli in ["codex", "claude"] {
            let path = folder.appendingPathComponent(cli)
            try "#!/bin/sh\ncase \"$1\" in app-server|agents|--version) exit 1;; esac\ntty > test-tty\necho $$ > test-pid\nexec /bin/cat\n".write(to: path, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        }
        let env = ["PATH": folder.path + ":/usr/bin:/bin", "HOME": folder.path, "SHELL": "/bin/sh"]
        let otherTopic = folder.appendingPathComponent("ccs-topics/Other topic")
        try fm.createDirectory(at: otherTopic, withIntermediateDirectories: true)
        let brief = otherTopic.appendingPathComponent("Brief.md")
        try "# Other topic".write(to: brief, atomically: true, encoding: .utf8)
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, input, _ in
                XCTAssertFalse(input?.contains("do script") == true, "Opening a report session must never launch Terminal.app")
                return CommandResult(code: 1)
            }, codex: CodexProvider(environment: e), environment: e)
        })
        let suite = "ccs-test-workspace-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = ReportDeskRegistry { ReportDesk(engine: engine, defaults: defaults) }
        defer { _ = registry.prepareForTermination {} }
        let screen = try XCTUnwrap(NSScreen.main)
        let artifactBrowser = ArtifactBrowser(opener: { _ in XCTFail("Report should open inside CCS"); return false })
        artifactBrowser.onOpenReport = { file, _ in registry.open(file.url, nearby: reports, screen: screen) }
        artifactBrowser.open(SessionArtifact(url: reports[0], relativePath: "Report.html", modifiedAt: Date()))
        let win = try XCTUnwrap(NSApp.windows.first { $0.title == "Report.html" && $0.isVisible })
        defer { if win.isVisible { win.close() } }
        let root = try XCTUnwrap(win.contentView)
        XCTAssertTrue(win.childWindows?.isEmpty ?? true)
        XCTAssertTrue(win.styleMask.contains(.resizable))
        let divider = try XCTUnwrap(views(root).compactMap { $0 as? NSSplitView }.first)
        let web = try XCTUnwrap(views(root).compactMap { $0 as? WKWebView }.first)
        let button = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "new" })
        XCTAssertTrue(web.window === button.window)
        button.performClick(nil)
        let pidFile = folder.appendingPathComponent("test-pid")
        let ttyFile = folder.appendingPathComponent("test-tty")
        XCTAssertTrue(waitUntil { fm.fileExists(atPath: pidFile.path) && !registry.sessions.running.isEmpty })
        let pid = try XCTUnwrap(Int32(try String(contentsOf: pidFile).trimmingCharacters(in: .whitespacesAndNewlines)))
        let tty = try String(contentsOf: ttyFile).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(tty.hasPrefix("/dev/tty"))
        let running = try XCTUnwrap(registry.sessions.running.first)
        let term = running.terminal
        XCTAssertTrue(term.window === win)
        let panelSwitch = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("toggleArtifact") })
        let local = running.target
        XCTAssertEqual(local.key, running.key)
        XCTAssertEqual(local.tab.tty, tty)
        let duplicate = TerminalSwitchTarget(session: local.session, tab: TerminalTabSnapshot(terminalID: "com.apple.Terminal", paneID: "native", tty: "/dev/ttys888", bounds: .zero, title: local.title))
        var fresh = try XCTUnwrap(local.session)
        fresh.status = "active"
        let merged = TerminalSwitchContext(targets: [duplicate], currentKey: duplicate.key).includingEmbedded([local], metadata: [fresh])
        XCTAssertEqual(merged.targets.count, 1)
        XCTAssertEqual(merged.targets.first?.tab.terminalID, ReportRunningSession.hostID)
        XCTAssertEqual(merged.targets.first?.session?.status, "active")
        XCTAssertEqual(merged.keysByTTY[duplicate.tab.tty], local.key)
        XCTAssertEqual(merged.keysByTTY[local.tab.tty], local.key)
        let splitWidth = divider.subviews[0].frame.width
        panelSwitch.performClick(nil)
        XCTAssertTrue(divider.subviews[0].isHidden)
        XCTAssertEqual(divider.subviews[1].frame.width, divider.bounds.width, accuracy: 1)
        XCTAssertTrue(registry.focusEmbedded(sessionKey: running.key))
        XCTAssertTrue(divider.subviews[0].isHidden)
        XCTAssertEqual(term.terminal?.process.shellPid, pid)
        panelSwitch.performClick(nil)
        XCTAssertFalse(divider.subviews[0].isHidden)
        XCTAssertEqual(divider.subviews[0].frame.width, splitWidth, accuracy: 1)
        // Deliver real keyboard events through the window monitor. Zoom on each side must stay independent.
        func zoom(_ key: String, shifted: Bool = false) throws {
            var flags: NSEvent.ModifierFlags = .command
            if shifted { flags.insert(.shift) }
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 24))
            XCTAssertTrue(win.performKeyEquivalent(with: event))
        }
        try zoom("+", shifted: true)
        XCTAssertEqual(web.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(term.terminal?.font.pointSize ?? 0, 14, accuracy: 0.001)
        // Keep both panes visible while routing the same shortcut back to the terminal.
        XCTAssertTrue(registry.focusEmbedded(sessionKey: running.key))
        try zoom("=")
        XCTAssertEqual(term.terminal?.font.pointSize ?? 0, 15.4, accuracy: 0.01)
        XCTAssertEqual(web.pageZoom, 1.1, accuracy: 0.001)
        try zoom("-")
        XCTAssertEqual(term.terminal?.font.pointSize ?? 0, 14, accuracy: 0.01)
        let original = win.frame
        let left = try XCTUnwrap(divider.subviews.first)
        let before = left.frame.width
        divider.setPosition(before - 70, ofDividerAt: 0)
        XCTAssertLessThan(left.frame.width, before)
        XCTAssertEqual(original, win.frame)
        XCTAssertTrue(registry.open(reports[1], nearby: reports, screen: screen))
        XCTAssertTrue(win.title.contains("Notes"))
        XCTAssertTrue(web.window === win && term.window === win)
        let switcher = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("toggleChooser") })
        switcher.performClick(nil)
        XCTAssertTrue(win.childWindows?.isEmpty ?? true)
        switcher.performClick(nil)
        XCTAssertTrue(term.window === win)
        let labels = views(root).compactMap { $0 as? NSButton }
        let topics = try XCTUnwrap(labels.first { $0.accessibilityLabel() == "Workspace topic" })
        let files = try XCTUnwrap(labels.first { $0.accessibilityLabel() == "Artifact" })
        let rail = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceRail }.first)
        let icons = views(rail).compactMap { $0 as? NSButton }
        XCTAssertEqual(icons.compactMap { $0.accessibilityLabel() }, ["Topics", "Artifacts", "Files"])
        XCTAssertTrue(icons.allSatisfy { $0.image != nil })
        let controls = icons + [topics, files, switcher, panelSwitch]
        XCTAssertTrue(controls.allSatisfy { !$0.isBordered && !$0.showsBorderOnlyWhileMouseInside })
        let topicButton = try XCTUnwrap(icons.first { $0.accessibilityLabel() == "Topics" })
        let artifactButton = try XCTUnwrap(icons.first { $0.accessibilityLabel() == "Artifacts" })
        XCTAssertNil(rail.selected)
        XCTAssertEqual(divider.frame.minX, rail.frame.maxX, accuracy: 1)
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let filter = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        let entries = try XCTUnwrap(views(browser).compactMap { $0 as? NSTableView }.first)
        let width = term.frame.width
        artifactButton.performClick(nil)
        XCTAssertFalse(browser.isHidden)
        XCTAssertEqual(artifactButton.contentTintColor, .controlAccentColor)
        XCTAssertEqual(artifactButton.alphaValue, 1)
        XCTAssertEqual(browser.section, .artifacts)
        XCTAssertEqual(entries.numberOfRows, 3)
        XCTAssertLessThan(term.frame.width, width)
        XCTAssertEqual(divider.frame.minX, browser.frame.maxX, accuracy: 1)
        XCTAssertTrue(waitUntil { web.title == "Notes.html" })
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_SIDEBAR_CAPTURE"] {
            captureWindow(win, to: path)
        }
        filter.stringValue = "not-a-file"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertEqual(entries.numberOfRows, 0)
        XCTAssertTrue(browser.control(filter, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(browser.isHidden)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(win.performKeyEquivalent(with: escape))
        XCTAssertFalse(browser.isHidden)
        XCTAssertTrue(filter.stringValue.isEmpty)
        XCTAssertEqual(entries.numberOfRows, 3)
        XCTAssertTrue(browser.hasFocus)
        XCTAssertTrue(win.performKeyEquivalent(with: escape))
        XCTAssertTrue(browser.isHidden)
        XCTAssertEqual(term.frame.width, width)
        XCTAssertEqual(files.title, "Notes.html")
        XCTAssertTrue(win.firstResponder === term.terminal)
        artifactButton.performClick(nil)
        XCTAssertEqual(rail.selected, .artifacts)
        XCTAssertFalse(views(browser).contains { $0 is NSSegmentedControl })
        XCTAssertFalse(views(browser).contains { $0.accessibilityLabel() == "Keep sidebar open" })
        select("Report.html", in: browser, filter: filter)
        XCTAssertEqual(divider.frame.minX, browser.frame.maxX, accuracy: 1)
        artifactButton.performClick(nil)
        XCTAssertNil(rail.selected)
        XCTAssertEqual(divider.frame.minX, rail.frame.maxX, accuracy: 1)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_SIDEBAR_CAPTURE"] {
            captureWindow(win, to: path + ".collapsed.png")
        }
        XCTAssertTrue(browser.isHidden)
        XCTAssertEqual(files.title, "Report.html")
        XCTAssertTrue(win.firstResponder === term.terminal)
        XCTAssertEqual(term.terminal?.process.shellPid, pid)
        topics.performClick(nil)
        XCTAssertEqual(rail.selected, .topics)
        XCTAssertEqual(browser.frame.minX, rail.frame.maxX, accuracy: 1)
        topicButton.performClick(nil)
        XCTAssertTrue(browser.isHidden)
        XCTAssertNil(rail.selected)
        topicButton.performClick(nil)
        files.performClick(nil)
        XCTAssertEqual(rail.selected, .artifacts)
        files.performClick(nil)
        XCTAssertTrue(browser.isHidden)
        artifactButton.performClick(nil)
        select("Notes.html", in: browser, filter: filter)
        XCTAssertEqual(win.title, "Notes.html")
        XCTAssertTrue(waitUntil { web.title == "Notes.html" && !web.isLoading })
        func pickTopic(_ name: String) {
            if rail.selected == .topics { topicButton.performClick(nil) }
            topicButton.performClick(nil)
            XCTAssertTrue(waitUntil { entries.numberOfRows >= 2 })
            XCTAssertEqual(browser.section, .topics)
            XCTAssertEqual(filter.stringValue, "")
            if let path = ProcessInfo.processInfo.environment["CCS_TEST_TOPIC_CAPTURE"], name == "Other topic" {
                win.setContentSize(NSSize(width: 1080, height: 600))
                captureWindow(win, to: path)
            }
            browser.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(entries.visibleRect.height, 40)
            XCTAssertTrue(entries.rows(in: entries.visibleRect).contains(1))
            select(name, in: browser, filter: filter)
            XCTAssertEqual(topics.title, name)
        }
        pickTopic("Other topic")
        XCTAssertTrue(waitUntil { win.title == "Brief.md" })
        XCTAssertNil(term.window)
        XCTAssertEqual(kill(pid, 0), 0)
        let scope = try XCTUnwrap(views(root).compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == "Session scope" })
        let table = try XCTUnwrap(views(root).compactMap { $0 as? NSTableView }.first { $0 !== entries })
        XCTAssertEqual(table.numberOfRows, 0)
        scope.selectedSegment = 1
        XCTAssertTrue(scope.sendAction(scope.action!, to: scope.target))
        XCTAssertTrue(waitUntil { table.numberOfRows >= 1 })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(cell.accessibilityPerformPress())
        XCTAssertTrue(term.window === win)
        XCTAssertEqual(term.terminal?.process.shellPid, pid)
        pickTopic("No topic")
        XCTAssertTrue(waitUntil { win.title == "Notes.html" && term.window === win })
        XCTAssertEqual(registry.sessions.running.count, 1)
        win.close()
        XCTAssertEqual(kill(pid, 0), 0)
        XCTAssertTrue(registry.open(reports[1], nearby: reports, screen: screen))
        XCTAssertTrue(waitUntil { term.window?.isVisible == true })
        XCTAssertEqual(registry.sessions.running.count, 1)
        XCTAssertEqual(kill(pid, 0), 0)
        // A missing artifact must not strand a detached PTY. Uni can still focus it,
        // then the file picker can attach an ordinary document in the same window.
        term.window?.close()
        try fm.moveItem(at: reports[1], to: folder.appendingPathComponent("Moved.html"))
        XCTAssertTrue(registry.focusEmbedded(sessionKey: running.key))
        let restored = try XCTUnwrap(term.window)
        let restoredRoot = try XCTUnwrap(restored.contentView)
        let restoredSplit = try XCTUnwrap(views(restoredRoot).compactMap { $0 as? ReportDivider }.first)
        XCTAssertFalse(restoredSplit.reportVisible)
        XCTAssertEqual(term.terminal?.process.shellPid, pid)
        let notes = folder.appendingPathComponent("Notes.txt")
        try "Shared notes".write(to: notes, atomically: true, encoding: .utf8)
        XCTAssertTrue(registry.open(notes, nearby: [], origin: running.key, screen: screen))
        XCTAssertTrue(restoredSplit.reportVisible)
        XCTAssertTrue(term.window === restored)
        let preview = try XCTUnwrap(views(restoredRoot).compactMap { $0 as? TextArtifactPreview }.first)
        XCTAssertTrue(waitUntil { views(preview).compactMap { $0 as? NSTextView }.first?.string == "Shared notes" })
        XCTAssertEqual(registry.sessions.running.count, 1)
        term.window?.close()
        _ = registry.prepareForTermination {}
        XCTAssertTrue(waitUntil { kill(pid, 0) != 0 })
    }

    func testScrollFocusTimelineAndLiveInput() throws {
        _ = NSApplication.shared
        let prior = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(prior) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["PATH": "/usr/bin:/bin", "HOME": home.path, "LANG": "en_US.UTF-8"]
        let desk = ReportDesk(engine: Engine(environment: { env }))
        defer { _ = desk.prepareForTermination {} }
        let item = ReportRunningSession(key: "claude:" + UUID().uuidString, title: "Design review",
                                        folder: home.path, provider: "Claude", report: nil)
        XCTAssertTrue(desk.sessions.reserve(item.key))
        let command = """
        /bin/stty raw -echo
        exec /bin/cat > captured
        """
        try desk.sessions.start(item, command: command, environment: env)
        desk.openTerminal(folder: home, screen: try XCTUnwrap(NSScreen.main), destination: .running(item))
        let window = try XCTUnwrap(desk.header.window)
        window.setContentSize(NSSize(width: 940, height: 600))
        window.center()
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(item.terminal.terminal)
        let timeline = try XCTUnwrap(item.terminal.subviews.compactMap { $0 as? TerminalTimeline }.first)
        let browser = try XCTUnwrap(root.subviews.compactMap { $0 as? WorkspaceBrowser }.first)
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: home.appendingPathComponent("captured").path) })
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let deadline = Date().addingTimeInterval(3)
        while !window.isKeyWindow && Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.03), inMode: .default, dequeue: true) {
                // Keep physical input out of the byte-for-byte PTY fixture during activation.
                if event.window === window && [.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) { continue }
                NSApp.sendEvent(event)
            }
        }
        desk.showArtifactMenu()
        guard window.isKeyWindow else { return XCTFail("Could not activate the test workspace") }
        XCTAssertTrue(browser.hasFocus)
        func mouse(_ type: NSEvent.EventType, _ fraction: CGFloat, inset: CGFloat = 25) throws -> NSEvent {
            let at = view.convert(NSPoint(x: view.bounds.maxX - inset, y: view.bounds.maxY - 48 - (view.bounds.height - 74) * fraction), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // A newly resumed conversation may fit entirely on the live screen.
        XCTAssertTrue(window.acceptsMouseMovedEvents)
        view.feed(text: "\u{1b}[48;5;238m› Check the plan\u{1b}[0m\r\n• Ready\r\n• Used computer · 2 actions\r\n• Working (8s • esc to interrupt)\r\n› Ask Codex to do anything")
        XCTAssertTrue(waitUntil { view.visibleRowsText(0..<5).joined().contains("Ask Codex") })
        XCTAssertFalse(view.canScroll)
        NSApp.sendEvent(try mouse(.mouseMoved, 0.1, inset: 45))
        XCTAssertTrue(waitUntil { timeline.stops.count == 3 })
        XCTAssertEqual(timeline.stops.map(\.kind), [.prompt, .reply, .live])
        XCTAssertEqual(timeline.stops.first { $0.kind == .reply }?.text, "Ready")
        XCTAssertTrue(browser.hasFocus)
        NSApp.sendEvent(try mouse(.mouseMoved, 0.1, inset: 160))
        XCTAssertTrue(timeline.stops.isEmpty)
        view.feed(text: "\u{1b}[2J\u{1b}[H")
        let topics = ["Request routing", "Rate limits", "Cache invalidation", "Failure recovery", "Capacity planning",
                      "Event ordering", "Data retention", "Load testing", "Monitoring", "Rollout"]
        for (index, topic) in topics.enumerated() {
            view.feed(text: ["", "› Review " + topic.lowercased(), "", "• Ran 2 checks", "", "• " + topic,
                             "", "  Findings from pass \(index + 1)", "  ├─ 12 scenarios covered", "  └─ 12 passed", "", ""].joined(separator: "\r\n"))
        }
        view.feed(text: "❯ Draft")
        XCTAssertTrue(waitUntil { view.canScroll && view.scrollPosition == 1 })
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let screen = window.convertPoint(toScreen: point)
        cg.location = CGPoint(x: screen.x, y: try XCTUnwrap(NSScreen.screens.first).frame.maxY - screen.y)
        let wheel = try XCTUnwrap(NSEvent(cgEvent: cg))
        let before = view.terminalStateSnapshot().viewportRow
        window.sendEvent(wheel)
        XCTAssertTrue(window.firstResponder === view, "Expected \(point), received \(wheel.locationInWindow), window \(wheel.windowNumber)")
        XCTAssertEqual(before - view.terminalStateSnapshot().viewportRow, 6)
        func typeAndCheck(_ expected: String) throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                isARepeat: false, keyCode: 7)))
            XCTAssertEqual(view.scrollPosition, 1)
            let captured = home.appendingPathComponent("captured")
            XCTAssertTrue(waitUntil { (try? String(contentsOf: captured, encoding: .utf8)) == expected },
                          "Expected \(expected.utf8.count) bytes, captured \((try? Data(contentsOf: captured).count) ?? -1). Terminal focused: \(window.firstResponder === view)")
        }
        try typeAndCheck("x")
        window.sendEvent(wheel)
        XCTAssertTrue(timeline.stops.isEmpty)
        NSApp.sendEvent(try mouse(.mouseMoved, 0.3, inset: 1))
        guard waitUntil({ !timeline.stops.isEmpty }) else { return XCTFail("No conversation stops") }
        XCTAssertEqual(timeline.stops.count, 21)
        XCTAssertEqual(timeline.stops.first?.text, "Review request routing")
        XCTAssertEqual(timeline.stops.last?.kind, .live)
        XCTAssertEqual(timeline.selected, 6)
        let edge = try mouse(.mouseMoved, 0.3, inset: 1).locationInWindow
        XCTAssertFalse(root.hitTest(root.convert(edge, from: nil)) === timeline)
        NSApp.sendEvent(try mouse(.mouseMoved, 0.35))
        XCTAssertEqual(timeline.selected, 7)
        XCTAssertEqual(timeline.preview, "Failure recovery")
        NSApp.sendEvent(try mouse(.mouseMoved, 0.3))
        let hit = try mouse(.leftMouseDown, 0.3).locationInWindow
        XCTAssertTrue(root.hitTest(root.convert(hit, from: nil)) === timeline)
        XCTAssertEqual(view.terminalStateSnapshot().viewportRow, before - 6, "Previewing should never scroll")
        NSApp.sendEvent(try mouse(.leftMouseDown, 0))
        XCTAssertEqual(view.scrollPosition, 0)
        NSApp.sendEvent(try mouse(.leftMouseDragged, 1))
        XCTAssertEqual(view.scrollPosition, 1)
        NSApp.sendEvent(try mouse(.leftMouseDragged, 0.3))
        NSApp.sendEvent(try mouse(.leftMouseUp, 0.3))
        XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("Review failure recovery"))
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TIMELINE_CAPTURE"] { captureWindow(window, to: path) }
        let expand = try XCTUnwrap(timeline.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertFalse(expand.isHidden)
        XCTAssertEqual(view.frame, item.terminal.terminalArea)
        expand.performClick(nil)
        let log = try XCTUnwrap(timeline.subviews.compactMap { $0 as? TerminalLog }.first)
        XCTAssertFalse(timeline.frame.intersects(view.frame))
        let table = try XCTUnwrap(views(log).compactMap { $0 as? NSTableView }.first)
        XCTAssertTrue(waitUntil { table.numberOfRows == 20 })
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TIMELINE_CAPTURE"] { captureWindow(window, to: path + ".log.png") }
        table.selectRowIndexes([2], byExtendingSelection: false)
        XCTAssertTrue(table.sendAction(table.action, to: table.target))
        XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("Review rate limits"),
                      "Visible rows \(view.visibleRowsText(0..<3)), selected \(table.selectedRow), stops \(timeline.stops.prefix(3))")
        let close = try XCTUnwrap(views(log).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Close timeline" })
        close.performClick(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.frame, item.terminal.terminalArea)
        NSApp.sendEvent(try mouse(.mouseMoved, 0, inset: 160))
        XCTAssertTrue(timeline.stops.isEmpty)
        try typeAndCheck("xx")

        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "L", charactersIgnoringModifiers: "L",
            isARepeat: false, keyCode: 37))
        XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
        let keyboardList = try XCTUnwrap(views(timeline).compactMap { $0 as? NSTableView }.first)
        XCTAssertTrue(waitUntil { keyboardList.numberOfRows == 20 })
        XCTAssertTrue(window.firstResponder === keyboardList)
        keyboardList.selectRowIndexes([1], byExtendingSelection: false)
        XCTAssertTrue(window.firstResponder === keyboardList)
        XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
        XCTAssertFalse(timeline.logVisible)
        XCTAssertTrue(window.firstResponder === view)
        root.layoutSubtreeIfNeeded()

        // Both views reach the full conversation. Strip clicks never open the log.
        let file = home.appendingPathComponent("saved.jsonl")
        var saved = ""
        for turn in 1...80 {
            saved += """
            {"type":"user","message":{"content":"Earlier question \(turn)"}}
            {"type":"assistant","message":{"content":"Earlier answer \(turn)"}}

            """
        }
        for topic in topics {
            saved += """
            {"type":"user","message":{"content":"Review \(topic.lowercased())"}}
            {"type":"assistant","message":{"content":"\(topic)"}}

            """
        }
        try saved.write(to: file, atomically: true, encoding: .utf8)
        var session = try XCTUnwrap(item.target.session)
        session.transcriptURL = file
        timeline.session = session
        NSApp.sendEvent(try mouse(.mouseMoved, 0))
        guard waitUntil({ timeline.stops.count == 181 }) else { return XCTFail("Missing saved milestones") }
        XCTAssertEqual(timeline.preview, "Earlier question 1")
        XCTAssertNil(timeline.stops.first?.row)
        XCTAssertNotNil(timeline.stops[162].row)
        let terminalSize = view.frame.size
        NSApp.sendEvent(try mouse(.leftMouseDown, 0))
        NSApp.sendEvent(try mouse(.leftMouseUp, 0))
        XCTAssertTrue(timeline.isReadingHistory)
        XCTAssertEqual(view.frame.size, terminalSize)
        XCTAssertFalse(timeline.subviews.contains { $0 is TerminalLog })
        let inline = try XCTUnwrap(item.terminal.subviews.compactMap { $0 as? TimelineReader }.first)
        let back = try XCTUnwrap(inline.subviews.compactMap { $0 as? NSButton }.first)
        back.performClick(nil)
        XCTAssertFalse(timeline.isReadingHistory)
        XCTAssertEqual(view.scrollPosition, 1)
        NSApp.sendEvent(try mouse(.mouseMoved, 0.9))
        NSApp.sendEvent(try mouse(.leftMouseDown, 0.9))
        NSApp.sendEvent(try mouse(.leftMouseUp, 0.9))
        XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("Review rate limits"))
        XCTAssertFalse(timeline.isReadingHistory)
        XCTAssertFalse(timeline.subviews.contains { $0 is TerminalLog })
        expand.performClick(nil)
        let list = try XCTUnwrap(views(timeline).compactMap { $0 as? NSTableView }.first)
        XCTAssertTrue(waitUntil { list.numberOfRows == 180 })
        XCTAssertNil(timeline.stops.first?.row)
        XCTAssertNotNil(timeline.stops[162].row)
        list.selectRowIndexes([0], byExtendingSelection: false)
        let reader = try XCTUnwrap(item.terminal.subviews.compactMap { $0 as? TimelineReader }.first)
        let history = try XCTUnwrap(views(reader).compactMap { $0 as? NSTextView }.first)
        XCTAssertFalse(history.isEditable)
        XCTAssertTrue(history.string.contains("Earlier answer 80"))
        XCTAssertEqual(history.visibleRect.minY, 0, accuracy: 1)
        list.selectRowIndexes([80], byExtendingSelection: false)
        XCTAssertGreaterThan(history.visibleRect.minY, 1000)
        let offset = (history.string as NSString).range(of: "Earlier question 41").location
        let box = history.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
        let viewport = window.convertToScreen(history.convert(history.visibleRect, to: nil))
        XCTAssertTrue(viewport.intersects(box))
        XCTAssertLessThan(viewport.maxY - box.maxY, 55)
        list.scrollRowToVisible(80)
        // Select as soon as the list is available, before any screenshot delay.
        list.selectRowIndexes([162], byExtendingSelection: false)
        XCTAssertNil(reader.superview)
        XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("Review rate limits"))
        list.selectRowIndexes([80], byExtendingSelection: false)
        XCTAssertTrue(item.terminal.subviews.contains { $0 is TimelineReader })
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TIMELINE_CAPTURE"] { captureWindow(window, to: path + ".history.png") }
        try typeAndCheck("xxx")
        XCTAssertFalse(item.terminal.subviews.contains { $0 is TimelineReader })

        view.feed(text: "\u{1b}[?2004h\u{1b}[10;1H\u{1b}[J› Draft\r\nShortcuts\u{1b}[10;3H")
        let overlay = try XCTUnwrap(item.terminal.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        XCTAssertTrue(waitUntil {
            overlay.refresh()
            return item.terminal.atPromptEdge
        })
        let limit = view.terminalStateSnapshot().viewportRow
        let down = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -6, wheel2: 0, wheel3: 0))
        down.location = cg.location
        let scrollDown = try XCTUnwrap(NSEvent(cgEvent: down))
        window.sendEvent(wheel)
        XCTAssertLessThan(view.terminalStateSnapshot().viewportRow, limit)
        for _ in 0..<4 {
            window.sendEvent(scrollDown)
            XCTAssertTrue(item.terminal.atPromptEdge)
            XCTAssertEqual(view.terminalStateSnapshot().viewportRow, limit)
        }
    }

    func testTopicSidebarAttachesAndCreatesWithoutSwitchingTerminals() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projects = home.appendingPathComponent("projects")
        let folder = projects.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let previous = UserDefaults.standard.object(forKey: "lastFiledTopic")
        defer {
            UserDefaults.standard.set(previous, forKey: "lastFiledTopic")
            try? FileManager.default.removeItem(at: home)
        }
        let env = ["PATH": "/usr/bin:/bin", "HOME": home.path]
        let library = TopicLibrary(environment: env)
        let topic = try library.create("Existing")
        _ = try library.create("An existing project")
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(index: SessionIndex(projects: projects, cache: home.appendingPathComponent("index")),
                runner: { _, _, _, _ in CommandResult(out: "[]") },
                codex: CodexProvider(environment: e, enabled: false), environment: e)
        })
        let desk = ReportDesk(engine: engine)
        defer { _ = desk.prepareForTermination {} }
        for name in ["An existing project", "Existing", "Created here"] {
            let id = UUID().uuidString.lowercased()
            let line = try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": folder.path,
                                                                   "message": ["content": "Review this"]])
            try line.write(to: folder.appendingPathComponent(id + ".jsonl"))
            let item = ReportRunningSession(key: "claude:" + id, title: "Test", folder: folder.path, provider: "Claude", report: nil)
            XCTAssertTrue(desk.sessions.reserve(item.key))
            try desk.sessions.start(item, command: "exec /bin/cat", environment: env)
            desk.openTerminal(folder: folder, screen: try XCTUnwrap(NSScreen.main), destination: .running(item))
            let win = try XCTUnwrap(desk.header.window)
            let root = try XCTUnwrap(win.contentView)
            let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
            let button = try XCTUnwrap(views(desk.header).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Workspace topic" })
            if browser.isHidden { button.performClick(nil) }
            let filter = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
            let table = try XCTUnwrap(views(browser).compactMap { $0 as? NSTableView }.first)
            XCTAssertTrue(waitUntil { table.numberOfRows == 3 && button.title == "No topic" })
            XCTAssertTrue(button.toolTip?.contains("⌥⌘T") == true)
            XCTAssertTrue(views(browser).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("⌘↵ Attach") })
            let pid = item.terminal.terminal?.process.shellPid
            if name == topic.name {
                win.makeFirstResponder(filter)
                filter.stringValue = name
                browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
                let attach = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                XCTAssertTrue(win.performKeyEquivalent(with: attach))
            } else if name == "An existing project" {
                let row = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
                let link = try XCTUnwrap(views(row).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Attach this session to An existing project" })
                XCTAssertFalse(link.isHidden)
                link.performClick(nil)
            } else {
                select(name, in: browser, filter: filter)
            }
            guard waitUntil({ button.title == name }) else { return XCTFail("Filing failed for " + name) }
            let session = try XCTUnwrap(item.target.session)
            XCTAssertEqual(try library.load().topic(for: session)?.name, name)
            XCTAssertTrue(desk.displayedSession === item)
            XCTAssertEqual(item.terminal.terminal?.process.shellPid, pid)
            XCTAssertTrue(win.firstResponder === item.terminal.terminal)
            XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("ccs-topics/" + name + "/BRIEF.md").path))
            XCTAssertTrue(button.toolTip?.contains("Remove from topic") == true)
            if name == "Created here" {
                let newTopic = try XCTUnwrap(views(browser).compactMap { $0 as? NSButton }.first { $0.title == "New topic" })
                XCTAssertFalse(newTopic.isHidden)
                newTopic.performClick(nil)
                let form = try XCTUnwrap(views(browser).compactMap { $0 as? TopicCreationForm }.first)
                XCTAssertEqual(form.confirm.title, "Create")
                form.nameField.stringValue = "Standalone"
                form.submit()
                XCTAssertTrue(waitUntil { table.numberOfRows == 5 && table.selectedRow == 4 })
                XCTAssertNotNil(try library.load().named("Standalone"))
                XCTAssertEqual(button.title, name)
                XCTAssertEqual(item.terminal.terminal?.process.shellPid, pid)
                let manage = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command],
                    timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "†",
                    charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
                XCTAssertTrue(win.performKeyEquivalent(with: manage))
                XCTAssertEqual(try library.load().topic(for: session)?.name, name)
                XCTAssertTrue(desk.displayedSession === item)
            }
        }
    }

    func testTopicShortcutRespectsExistingAssignmentAndUnavailableSessions() throws {
        _ = NSApplication.shared
        let browser = WorkspaceBrowser()
        let current = URL(fileURLWithPath: "/topics/Current")
        let other = URL(fileURLWithPath: "/topics/Other")
        let entries = [WorkspaceBrowser.Entry(title: "Current", url: current, symbol: "tag", topicAction: .manage),
                       WorkspaceBrowser.Entry(title: "Other", url: other, symbol: "tag")]
        browser.updateTopics(entries, selected: current, root: "/topics", issue: nil, mode: .manage("Remove from topic"))
        browser.present(.topics)
        let field = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        field.stringValue = "Other"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        var actions = 0
        browser.onTopicAction = { action, _ in
            guard case .manage = action else { return XCTFail("Changing topics must first manage the current filing.") }
            actions += 1
        }
        browser.attachSelected()
        XCTAssertEqual(actions, 1)
        browser.updateTopics(entries, selected: current, root: "/topics", issue: nil, mode: .unavailable("Missing session ID"))
        browser.attachSelected()
        XCTAssertEqual(actions, 1)
        XCTAssertTrue(browser.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Missing session ID" })
    }

    func testLinkedSessionShowsTopicAndRelatedSessionsWithoutMovingSharedFolders() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["PATH": "/usr/bin:/bin", "HOME": home.path]
        let service = SessionService(environment: env)
        let topic = try service.topicLibrary.create("Field notes")
        let desk = ReportDesk(engine: Engine(environment: { env }))
        defer { _ = desk.prepareForTermination {} }
        func start(_ folder: URL) throws -> ReportRunningSession {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let item = ReportRunningSession(key: "claude:" + UUID().uuidString, title: folder.lastPathComponent,
                                            folder: folder.path, provider: "Claude", report: nil)
            XCTAssertTrue(desk.sessions.reserve(item.key))
            try desk.sessions.start(item, command: "exec /bin/cat", environment: env)
            return item
        }
        let shared = home.appendingPathComponent("shared")
        let first = try start(shared)
        let second = try start(home.appendingPathComponent("older"))
        let output = URL(fileURLWithPath: second.folder).appendingPathComponent("output")
        try FileManager.default.createDirectory(at: output.appendingPathComponent("pdf"), withIntermediateDirectories: true)
        for path in ["system-design-cheatsheet.html", "pdf/system-design-cheatsheet.pdf"] {
            try "fixture".write(to: output.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        _ = try start(shared)
        desk.openTerminal(folder: shared, screen: try XCTUnwrap(NSScreen.main), destination: .running(first))
        let root = try XCTUnwrap(desk.header.window?.contentView)
        let label = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Workspace topic" })
        for item in [first, second] {
            let record = try XCTUnwrap(item.target.session)
            _ = try service.joinTopic(topic, session: record)
            let catalog = try service.topicLibrary.load()
            XCTAssertEqual(catalog.applying(to: record).cwd, item.folder)
            desk.reflectTopics(catalog, changed: record)
            XCTAssertEqual(label.title, topic.name)
        }
        let switcher = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("toggleChooser") })
        switcher.performClick(nil)
        let table = try XCTUnwrap(views(root).compactMap { $0 as? NSTableView }.first { $0.accessibilityLabel() == "Related sessions" })
        XCTAssertTrue(waitUntil { table.numberOfRows == 2 })
        for index in 0..<2 {
            let row = try XCTUnwrap(table.view(atColumn: 0, row: index, makeIfNecessary: true))
            XCTAssertTrue(row.accessibilityLabel()?.contains(topic.name) == true)
        }
        desk.showArtifactMenu()
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let filter = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        let entries = try XCTUnwrap(views(browser).compactMap { $0 as? NSTableView }.first)
        filter.stringValue = "cheatsheet"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertTrue(waitUntil { entries.numberOfRows == 2 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("system-design-cheatsheet.html").path))
    }

    func testQuickStartAndPlusMountTheDestinationTerminalImmediately() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent("claude")
        try "#!/bin/sh\nexec /bin/cat\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let env = ["PATH": home.path + ":/usr/bin:/bin", "HOME": home.path, "CCS_NEW_DIR": home.appendingPathComponent("quick").path]
        let desk = ReportDesk(engine: Engine(environment: { env }))
        var settings = Settings()
        settings.newProvider = .claude
        desk.applySettings(settings)
        let registry = ReportDeskRegistry { desk }
        defer { _ = desk.prepareForTermination {} }
        registry.openFromPicker(.new(.dated(.claude)), screen: try XCTUnwrap(NSScreen.main))
        let window = try XCTUnwrap(desk.header.window)
        let root = try XCTUnwrap(window.contentView)
        func pendingPane() throws -> ReportEmbeddedTerminal {
            XCTAssertFalse(views(root).contains { $0.identifier?.rawValue == "new" })
            let pane = try XCTUnwrap(views(root).compactMap { $0 as? ReportEmbeddedTerminal }.first)
            XCTAssertNil(pane.terminal)
            XCTAssertTrue(pane.window === window)
            return pane
        }
        let first = try pendingPane()
        XCTAssertTrue(waitUntil { desk.displayedSession?.terminal === first })
        let plus = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("newSessionHere") })
        plus.performClick(nil)
        let second = try pendingPane()
        XCTAssertFalse(first === second)
        XCTAssertNil(first.window)
        XCTAssertFalse(plus.isEnabled)
        XCTAssertTrue(waitUntil { desk.displayedSession?.terminal === second })
        XCTAssertTrue(window.firstResponder === second.terminal)
        XCTAssertTrue(plus.isEnabled)
        XCTAssertEqual(registry.sessions.running.count, 2)
        XCTAssertTrue(registry.sessions.running.contains { $0.terminal === first })
        let newSession = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "t",
            charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
        XCTAssertTrue(window.performKeyEquivalent(with: newSession))
        _ = try pendingPane()
        desk.closeSessionOrWorkspace()
        XCTAssertTrue(desk.isOpen)
        XCTAssertTrue(views(root).contains { $0.identifier?.rawValue == "new" })
        XCTAssertTrue(registry.sessions.pending.isEmpty)
        XCTAssertEqual(registry.sessions.running.count, 2)

        // A regular unfiled window has an existing directory. New in the
        // chooser must start fresh just like the header's + in that window.
        desk.openTerminal(folder: home, screen: try XCTUnwrap(NSScreen.main))
        let create = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "new" })
        XCTAssertEqual(create.toolTip, plus.toolTip)
        XCTAssertTrue(create.toolTip?.contains("Claude session in a new dated folder") == true)
        create.performClick(nil)
        XCTAssertTrue(waitUntil { desk.displayedSession != nil })
        let folder = URL(fileURLWithPath: try XCTUnwrap(desk.displayedSession?.folder))
        XCTAssertEqual(physicalPath(folder.deletingLastPathComponent().path), physicalPath(home.appendingPathComponent("quick").path))
        XCTAssertEqual(Set(registry.sessions.running.map(\.folder)).count, 3)
    }

    func testNewSessionUsesTopicOrFreshUnfiledDirectoryWithoutArtifact() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let topic = home.appendingPathComponent("ccs-topics/Notes")
        let unfiled = home.appendingPathComponent("quick")
        try FileManager.default.createDirectory(at: topic, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let brief = topic.appendingPathComponent("BRIEF.md")
        try "# Notes".write(to: brief, atomically: true, encoding: .utf8)
        for cli in ["codex", "claude"] {
            let path = home.appendingPathComponent(cli)
            try """
            #!/bin/sh
            case "$1" in app-server|agents|--version) exit 1;; esac
            printf '%s' "$CCS_TOPIC_BRIEF|$CCS_REPORT_PATH" > captured-context
            exec /bin/cat
            """.write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        }
        let env = ["PATH": home.path + ":/usr/bin:/bin", "HOME": home.path, "CCS_NEW_DIR": unfiled.path]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        })
        let desk = ReportDesk(engine: engine)
        XCTAssertTrue(desk.open(brief, nearby: []))
        defer { _ = desk.prepareForTermination {} }
        let win = try XCTUnwrap(NSApp.windows.first { $0.title == "BRIEF.md" })
        let root = try XCTUnwrap(win.contentView)
        let controls = views(root).compactMap { $0 as? NSButton }
        let topicButton = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Topics" })
        let topics = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Workspace topic" })
        let files = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Artifact" })
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let filter = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        XCTAssertTrue(waitUntil { topics.title == "Notes" })
        let newButton = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "new" })
        XCTAssertTrue(newButton.toolTip?.contains("/Notes") == true)
        desk.showArtifactMenu()
        select("No artifact", in: browser, filter: filter)
        XCTAssertEqual(files.title, "No artifact")
        XCTAssertEqual(topics.title, "Notes")
        XCTAssertFalse(desk.artifactVisible)
        desk.choose("new")
        let captured = topic.appendingPathComponent("captured-context")
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: captured.path) })
        XCTAssertEqual(try String(contentsOf: captured), physicalPath(topic.path) + "/BRIEF.md|")
        topicButton.performClick(nil)
        select("No topic", in: browser, filter: filter)
        XCTAssertEqual(topics.title, "No topic")
        XCTAssertFalse(desk.artifactVisible)
        desk.choose("new")
        XCTAssertTrue(waitUntil { desk.sessions.running.count == 2 })
        let directory = URL(fileURLWithPath: try XCTUnwrap(desk.sessions.running.first).folder)
        XCTAssertEqual(physicalPath(directory.deletingLastPathComponent().path), physicalPath(unfiled.path))
        XCTAssertNotNil(directory.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}-\d+$"#, options: .regularExpression))
        let second = directory.appendingPathComponent("captured-context")
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: second.path) })
        XCTAssertEqual(try String(contentsOf: second), "|")
        let current = try XCTUnwrap(desk.displayedSession)
        let remaining = try XCTUnwrap(desk.sessions.running.last)
        let pid = try XCTUnwrap(remaining.terminal.terminal?.process.shellPid)
        let footer = try XCTUnwrap(views(root).compactMap { $0 as? SessionFooter }.first)
        XCTAssertEqual(footer.frame.maxY, current.terminal.frame.minY)
        var record = try XCTUnwrap(current.target.session)
        record.status = "idle"; current.metadata = record
        func closeShortcut() throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "w",
                charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
            XCTAssertTrue(win.performKeyEquivalent(with: event))
        }
        try closeShortcut()
        XCTAssertTrue(waitUntil { desk.sessions.pending.isEmpty })
        XCTAssertTrue(desk.isOpen)
        XCTAssertNil(desk.displayedSession)
        XCTAssertNil(current.terminal.terminal)
        XCTAssertEqual(desk.sessions.running.count, 1)
        XCTAssertEqual(kill(pid, 0), 0)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_CHOOSER_CAPTURE"] {
            captureWindow(win, to: path)
        }
        try closeShortcut()
        XCTAssertFalse(desk.isOpen)
        XCTAssertEqual(kill(pid, 0), 0)
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func select(_ text: String, in browser: WorkspaceBrowser, filter: NSSearchField) {
        XCTAssertFalse(browser.isHidden)
        filter.stringValue = text
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertTrue(browser.control(filter, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(browser.isHidden)
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        waitForUI(timeout: 6, condition)
    }
}
