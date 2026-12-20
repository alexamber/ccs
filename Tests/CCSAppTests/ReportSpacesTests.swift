import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class ReportSpacesTests: XCTestCase {
    func testUnicornDocksOnlyInFullScreenAndRestoresItsFloatingPosition() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
        _ = NSApplication.shared
        let priorPolicy = NSApp.activationPolicy()
        let priorMenu = NSApp.mainMenu, priorWindowsMenu = NSApp.windowsMenu
        NSApp.setActivationPolicy(.accessory)
        AppDelegate.installMainMenu(appMenu: NSMenu(title: "CCS"))
        defer {
            NSApp.windowsMenu = priorWindowsMenu
            NSApp.mainMenu = priorMenu
            NSApp.setActivationPolicy(priorPolicy)
        }
        func pump(_ timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.03), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
            return condition()
        }
        func assertMenuOwnership(file: StaticString = #filePath, line: UInt = #line) {
            var since = Date()
            XCTAssertTrue(pump {
                if !NSApp.isActive || NSWorkspace.shared.menuBarOwningApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    since = Date()
                }
                return Date().timeIntervalSince(since) >= 0.3
            },
                          "The workspace should own the macOS menu bar", file: file, line: line)
        }
        let screen = try XCTUnwrap(NSScreen.main)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let env = ["HOME": folder.path, "PATH": folder.path]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        })
        var desks = [ReportDesk]()
        let registry = ReportDeskRegistry {
            let desk = ReportDesk(engine: engine)
            desks.append(desk)
            return desk
        }
        registry.onWorkspacePresenceChange = AppDelegate.setWorkspacePresentation
        let popup = TerminalSessionPopup()
        let overview = SessionOverview()
        let desktop = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 330),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        desktop.isReleasedWhenClosed = false
        desktop.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        XCTAssertTrue(pump { desktop.isMainWindow && NSApp.isActive })
        registry.openWorkspace(on: screen)
        let desk = try XCTUnwrap(desks.first)
        overview.onClose = { [weak popup] in popup?.sessionOverviewClosed() }
        defer {
            overview.close()
            popup.configureFloating(enabled: false, allSpaces: true)
            _ = desk.prepareForTermination {}
            desktop.close()
        }
        let session = ReportRunningSession(key: "codex:sample", title: "Workspace", folder: folder.path, provider: "codex", report: nil)
        XCTAssertTrue(desk.sessions.reserve(session.key))
        try desk.sessions.start(session, command: """
            print -r -- '› Review the workspace notes'
            print -r -- '▸ Read notes.md'
            print -r -- '• Completed in 2 seconds'
            exec /bin/cat
            """, environment: env)
        desk.focusEmbedded(session)
        let window = try XCTUnwrap(desk.header.window)
        func activeRefreshPanel() -> FullScreenRefreshPanel? {
            NSApp.windows.compactMap { $0 as? FullScreenRefreshPanel }.first { $0.isVisible }
        }
        XCTAssertNil(activeRefreshPanel())
        XCTAssertTrue(pump { window.isMainWindow && window.isKeyWindow })
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        assertMenuOwnership()
        XCTAssertNotNil(NSApp.mainMenu?.item(withTitle: "Window"))
        popup.configureFloating(enabled: true, allSpaces: true)
        popup.moveAnchor(to: NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        let original = popup.panel.frame
        let count = desk.header.arrangedSubviews.count
        XCTAssertTrue(popup.panel.isVisible)
        var entered = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification,
            object: window, queue: .main) { _ in entered = true }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.toggleFullScreen(nil)
        guard pump(8, until: { entered && !popup.panel.isVisible && desk.header.arrangedSubviews.count == count + 1 }) else {
            XCTFail("Dock missing. Active \(NSApp.isActive), main \(NSApp.mainWindow === window), full screen \(window.styleMask.contains(.fullScreen)), on current Space \(window.isOnActiveSpace)")
            return
        }
        let button = try XCTUnwrap(desk.header.arrangedSubviews.last as? NSButton)
        let adaptive = screen.maximumFramesPerSecond > 60 && screen.minimumRefreshInterval < screen.maximumRefreshInterval
        if adaptive {
            guard pump(2, until: { activeRefreshPanel() != nil }), let panel = activeRefreshPanel() else {
                XCTFail("Missing refresh panel. Key \(window.isKeyWindow), active \(NSApp.isActive), Space \(window.isOnActiveSpace), visible \(window.occlusionState.contains(.visible)), panels \(NSApp.windows.compactMap { $0 as? FullScreenRefreshPanel }.count)")
                return
            }
            XCTAssertTrue(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
            XCTAssertTrue(panel.isExcludedFromWindowsMenu && window.isKeyWindow)
            XCTAssertEqual(panel.frame.size, NSSize(width: 2, height: 2))
            let layer = try XCTUnwrap(panel.contentView?.layer)
            let initial = try XCTUnwrap(layer.backgroundColor)
            XCTAssertTrue(pump(1) { layer.backgroundColor != initial })
        }
        XCTAssertEqual(button.imageScaling, .scaleProportionallyUpOrDown)
        XCTAssertGreaterThanOrEqual(button.image?.size.height ?? 0, 26)
        assertMenuOwnership()
        XCTAssertFalse(NSApp.currentSystemPresentationOptions.contains(.hideMenuBar))
        popup.contextEnded(.tabChanged)
        popup.show(try XCTUnwrap(session.target.session), tab: session.target.tab)
        XCTAssertFalse(popup.panel.isVisible)
        popup.setUpdateCount(1)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_DOCK_CAPTURE"] {
            captureWindow(window, to: path)
        }
        XCTAssertTrue(popup.canShowNotification)
        popup.notify(SessionUpdate(target: session.target, kind: .finished), bubble: true, wiggle: false, sound: false)
        XCTAssertTrue(popup.speech.panel.parent === window)
        var focused: String?
        let snapshot = TerminalActivitySnapshot(context: TerminalSwitchContext(targets: [session.target], currentKey: nil))
        popup.onShowSessions = { _ = overview.show(anchor: $0, cached: snapshot) }
        popup.onQuickFocus = { overview.openFirst() }
        overview.onSelect = { target, _ in focused = target.key }
        func click(_ count: Int) throws {
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            NSApp.sendEvent(try event(.leftMouseDown))
        }
        try click(1)
        XCTAssertTrue(pump { overview.isShown })
        XCTAssertFalse(popup.panel.isVisible)
        XCTAssertFalse(popup.speech.panel.isVisible)
        try click(2)
        XCTAssertEqual(focused, session.key)
        XCTAssertFalse(overview.isShown)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        _ = try XCTUnwrap(desk.displayedSession)
        XCTAssertTrue(pump { button.window === window && window.isMainWindow })
        button.rightMouseDown(with: event)
        XCTAssertTrue(pump { popup.filePopover.isShown })
        XCTAssertEqual(popup.displayedSession?.key, session.key)
        popup.collapse()
        XCTAssertFalse(popup.filePopover.isShown)
        popup.configureFloating(enabled: false, allSpaces: true)
        XCTAssertNil(button.window)
        XCTAssertFalse(popup.panel.isVisible)
        popup.configureFloating(enabled: true, allSpaces: true)
        XCTAssertTrue(button.window === window)
        desktop.makeKeyAndOrderFront(nil)
        XCTAssertTrue(pump(5) { !window.isOnActiveSpace && popup.panel.isVisible && popup.panel.isOnActiveSpace })
        XCTAssertNil(activeRefreshPanel())
        XCTAssertEqual(popup.panel.frame, original)
        registry.openWorkspace(on: NSScreen.main)
        XCTAssertTrue(pump(5) { window.isOnActiveSpace && window.isKeyWindow && button.window === window && !popup.panel.isVisible })
        registry.openWorkspace(on: NSScreen.main)
        XCTAssertEqual(desks.count, 1)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        assertMenuOwnership()
        XCTAssertEqual(activeRefreshPanel() != nil, adaptive)
        XCTAssertFalse(window.isMiniaturized)
        XCTAssertTrue(desk.displayedSession === session)
        window.toggleFullScreen(nil)
        XCTAssertTrue(pump(8) { !window.styleMask.contains(.fullScreen) && popup.panel.isVisible })
        XCTAssertNil(activeRefreshPanel())
        XCTAssertNil(button.window)
        XCTAssertEqual(popup.panel.frame, original)
        window.close()
        XCTAssertFalse(registry.hasWorkspace)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertTrue(popup.panel.isVisible)
        XCTAssertEqual(registry.sessions.running.count, 1)
    }

    /// Opt in on a Mac with a second desktop and the standard Mission Control shortcuts.
    func testOpeningASecondDeskAndReturningToTheFirstDesktop() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
        try XCTSkipUnless(CGPreflightPostEventAccess(), "Posting the existing desktop shortcut requires Accessibility access")
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let env = ["HOME": folder.path, "PATH": folder.path]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        })
        let reports = ["First.html", "Second.html"].map { folder.appendingPathComponent($0) }
        for file in reports { try "<h1>Desk</h1>".write(to: file, atomically: true, encoding: .utf8) }
        var desks = [ReportDesk]()
        let registry = ReportDeskRegistry { let desk = ReportDesk(engine: engine); desks.append(desk); return desk }
        defer { _ = registry.prepareForTermination {} }
        XCTAssertTrue(registry.open(reports[0], nearby: [], screen: screen))
        let first = try XCTUnwrap(desks.first)
        XCTAssertTrue(waitUntil { first.isOnActiveSpace })
        func switchSpace(_ key: CGKeyCode) {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
                event?.flags = [.maskControl]
                event?.post(tap: .cghidEventTap)
            }
        }
        let right: CGKeyCode = 124, left: CGKeyCode = 123
        var returnKey = left
        switchSpace(right)
        if !waitUntil({ !first.isOnActiveSpace }) {
            switchSpace(left)
            try XCTSkipUnless(waitUntil { !first.isOnActiveSpace }, "No adjacent desktop responded to the configured shortcuts")
            returnKey = right
        }
        defer {
            if !first.isOnActiveSpace { switchSpace(returnKey); XCTAssertTrue(waitUntil { first.isOnActiveSpace }) }
        }
        XCTAssertTrue(registry.open(reports[1], nearby: [], screen: screen))
        XCTAssertEqual(desks.count, 2)
        let second = try XCTUnwrap(desks.last)
        XCTAssertTrue(waitUntil { second.isOnActiveSpace && !first.isOnActiveSpace })
        switchSpace(returnKey)
        XCTAssertTrue(waitUntil { first.isOnActiveSpace && !second.isOnActiveSpace })
        XCTAssertTrue(registry.open(reports[0], nearby: [], screen: screen))
        XCTAssertEqual(desks.count, 2)
    }

    /// Full-screen Spaces can be exercised through AppKit without posting keyboard events.
    func testReportStaysOnItsDesktopWhileAnotherWindowEntersFullScreen() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = folder.appendingPathComponent("Spaces probe.html")
        try "<p>Desktop A</p>".write(to: report, atomically: true, encoding: .utf8)
        let env = ["HOME": folder.path, "PATH": folder.path]
        let desk = ReportDesk(engine: Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        }))
        XCTAssertTrue(desk.open(report, nearby: []))
        defer { _ = desk.prepareForTermination {} }
        let reportWindow = try XCTUnwrap(NSApp.windows.first { $0.title == report.lastPathComponent })
        let before = reportWindow.frame
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 440),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.title = "CCS Space check"
        other.isReleasedWhenClosed = false
        other.collectionBehavior = [.fullScreenPrimary]
        other.center()
        other.makeKeyAndOrderFront(nil)
        other.toggleFullScreen(nil)
        let entered = waitUntil(timeout: 8) { other.styleMask.contains(.fullScreen) && !desk.isOnActiveSpace }
        XCTAssertTrue(entered, "The original report should stay on its desktop while the full-screen Space is active")
        other.close()
        XCTAssertTrue(waitUntil(timeout: 8) { desk.isOnActiveSpace && reportWindow.isVisible },
                      "Closing the temporary full-screen window should return to the report's desktop")
        XCTAssertEqual(before, reportWindow.frame)
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }
}
