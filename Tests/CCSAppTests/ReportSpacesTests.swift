import AppKit
import CCSCore
import XCTest
import os
@testable import CCSApp

final class ReportSpacesTests: XCTestCase {
    private func sessionPane(in window: NSWindow) throws -> WorkspaceSessionPane {
        let divider = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? ReportDivider }.first)
        return try XCTUnwrap(divider.subviews.compactMap { $0 as? WorkspaceSessionPane }.first)
    }

    func testDockedUniWithoutPaletteTogglesSessionsWithoutOpeningTheFloatingOverview() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = Engine(environment: { ["HOME": home.path, "PATH": ""] }, makeService: { env in
            SessionService(runner: { _, _, _, _ in CommandResult(out: "[]") },
                           codex: CodexProvider(environment: env, enabled: false), environment: env)
        })
        let desk = ReportDesk(engine: engine)
        let window = try XCTUnwrap(desk.header.window)
        let pane = try sessionPane(in: window)
        let popup = TerminalSessionPopup()
        var menus = 0
        popup.onShowSessions = { _ in menus += 1 }
        popup.setDockedDesk(desk)
        defer { popup.setDockedDesk(nil) }
        let button = try XCTUnwrap(desk.header.arrangedSubviews.last as? NSButton)
        let action = try XCTUnwrap(button.action)
        popup.setUpdateCount(1)
        XCTAssertTrue(button.toolTip?.contains("1 session update") == true)
        XCTAssertTrue(button.toolTip?.contains("⌘K") == true)
        XCTAssertFalse(pane.hasChooser)
        XCTAssertTrue(NSApp.sendAction(action, to: button.target, from: button))
        XCTAssertTrue(pane.hasChooser)
        XCTAssertTrue(NSApp.sendAction(action, to: button.target, from: button))
        XCTAssertFalse(pane.hasChooser)
        XCTAssertEqual(menus, 0)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(popup.panel.isVisible)
        popup.setDockedDesk(nil)
        popup.showSessions()
        XCTAssertEqual(menus, 1)
    }

    func testUnicornDocksInActiveWorkspaceAndRestoresItsFloatingPosition() throws {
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
        func ownsMenuBar() -> Bool {
            var since = Date()
            return waitUntil(timeout: 3) {
                if !NSApp.isActive || NSWorkspace.shared.menuBarOwningApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    since = Date()
                }
                return Date().timeIntervalSince(since) >= 0.3
            }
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
        popup.onShowSessions = { _ in XCTFail("Docked click opened the floating overview") }
        popup.onQuickFocus = { XCTFail("Docked click switched sessions") }
        let desktop = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 330),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        desktop.isReleasedWhenClosed = false
        defer {
            popup.configureFloating(enabled: false, allSpaces: true)
            registry.desk?.header.window?.close()
            _ = registry.prepareForTermination {}
            desktop.close()
        }
        desktop.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard waitUntil({ desktop.isMainWindow && NSApp.isActive }) else {
            return XCTFail("Could not activate the test desktop")
        }
        popup.configureFloating(enabled: true, allSpaces: true)
        popup.moveAnchor(to: NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        let original = popup.panel.frame
        XCTAssertTrue(popup.panel.isVisible)
        registry.openWorkspace(on: screen)
        let desk = try XCTUnwrap(desks.first)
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
        guard waitUntil({ window.isMainWindow && window.isKeyWindow && !popup.panel.isVisible }), ownsMenuBar() else {
            return XCTFail("Workspace did not activate and dock the launcher")
        }
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertNotNil(NSApp.mainMenu?.item(withTitle: "Window"))
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        let button = try XCTUnwrap(desk.header.arrangedSubviews.last as? NSButton)
        XCTAssertEqual(button.accessibilityLabel(), "Toggle Sessions pane")
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_DOCK_CAPTURE"] {
            captureWindow(window, to: path + ".windowed.png")
        }
        func docked() -> Bool {
            window.isOnActiveSpace && window.isKeyWindow && button.window === window && !popup.panel.isVisible
        }
        guard transition(window, toFullScreen: true, until: docked), ownsMenuBar() else {
            return XCTFail("Dock missing. Active \(NSApp.isActive), main \(NSApp.mainWindow === window), full screen \(window.styleMask.contains(.fullScreen)), on current Space \(window.isOnActiveSpace)")
        }
        let adaptive = screen.maximumFramesPerSecond > 60 && screen.minimumRefreshInterval < screen.maximumRefreshInterval
        if adaptive {
            guard waitUntil({ activeRefreshPanel() != nil }), let panel = activeRefreshPanel() else {
                XCTFail("Missing refresh panel. Key \(window.isKeyWindow), active \(NSApp.isActive), Space \(window.isOnActiveSpace), visible \(window.occlusionState.contains(.visible)), panels \(NSApp.windows.compactMap { $0 as? FullScreenRefreshPanel }.count)")
                return
            }
            XCTAssertTrue(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
            XCTAssertTrue(panel.isExcludedFromWindowsMenu && window.isKeyWindow)
            XCTAssertEqual(panel.frame.size, NSSize(width: 2, height: 2))
            let layer = try XCTUnwrap(panel.contentView?.layer)
            let initial = try XCTUnwrap(layer.backgroundColor)
            XCTAssertTrue(waitUntil(timeout: 1) { layer.backgroundColor != initial })
        }
        XCTAssertFalse(NSApp.currentSystemPresentationOptions.contains(.hideMenuBar))
        popup.contextEnded(.tabChanged)
        popup.show(try XCTUnwrap(session.target.session), tab: session.target.tab)
        XCTAssertFalse(popup.panel.isVisible)
        popup.setUpdateCount(1)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_DOCK_CAPTURE"] {
            captureWindow(window, to: path)
        }
        let pane = try sessionPane(in: window)
        XCTAssertFalse(pane.hasChooser)
        popup.notify(SessionUpdate(target: session.target, kind: .finished), bubble: true, wiggle: false, sound: false)
        XCTAssertTrue(popup.speech.panel.parent === window && popup.speech.panel.isVisible)

        // Exercise the real full-screen title bar. Sending the action directly
        // would miss a button covered by another view or a draggable region.
        window.contentView?.layoutSubtreeIfNeeded()
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        guard docked(), window.contentView?.hitTest(point) === button else {
            return XCTFail("The docked launcher cannot receive the full-screen click")
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        NSApp.sendEvent(down)
        guard pane.hasChooser && desk.displayedSession === session else {
            return XCTFail("Docked click failed to open Sessions alongside the live terminal")
        }
        XCTAssertFalse(popup.speech.panel.isVisible)
        XCTAssertFalse(popup.panel.isVisible)

        desktop.makeKeyAndOrderFront(nil)
        guard waitUntil(timeout: 5, { !window.isOnActiveSpace && popup.panel.isVisible && popup.panel.isOnActiveSpace }) else {
            return XCTFail("Launcher did not return to the original desktop")
        }
        XCTAssertNil(activeRefreshPanel())
        XCTAssertEqual(popup.panel.frame, original)
        registry.openWorkspace(on: screen)
        guard waitUntil(timeout: 5, docked), window.styleMask.contains(.fullScreen), ownsMenuBar() else {
            return XCTFail("Could not reactivate the full-screen workspace and its launcher")
        }
        XCTAssertEqual(desks.count, 1)
        XCTAssertTrue(waitUntil { (activeRefreshPanel() != nil) == adaptive })
        XCTAssertTrue(pane.hasChooser && desk.displayedSession === session)
        guard transition(window, toFullScreen: false, until: docked) else {
            return XCTFail("Workspace did not exit full screen with its launcher docked")
        }
        XCTAssertNil(activeRefreshPanel())
        window.close()
        XCTAssertFalse(registry.hasWorkspace)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertTrue(waitUntil { button.window == nil && popup.panel.isVisible })
        XCTAssertEqual(popup.panel.frame, original)
        XCTAssertEqual(registry.sessions.running.count, 1)
    }

    func testOpeningWorkspaceRestoresMinimizedWindow() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let env = ["HOME": folder.path, "PATH": "/usr/bin:/bin"]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e, enabled: false), environment: e)
        })
        var count = 0
        let registry = ReportDeskRegistry { count += 1; return ReportDesk(engine: engine) }
        registry.onWorkspacePresenceChange = AppDelegate.setWorkspacePresentation
        registry.openWorkspace(on: NSScreen.main)
        let window = try XCTUnwrap(registry.desk?.header.window)
        defer { window.close(); _ = registry.prepareForTermination {} }
        XCTAssertTrue(waitUntil { window.isOnActiveSpace && window.isKeyWindow })
        window.miniaturize(nil)
        XCTAssertTrue(waitUntil { window.isMiniaturized })
        registry.openWorkspace(on: NSScreen.main)
        XCTAssertTrue(waitUntil { window.isKeyWindow && !window.isMiniaturized && window.occlusionState.contains(.visible) })
        XCTAssertEqual(count, 1)
        XCTAssertTrue(registry.desk?.header.window === window)
    }

    /// Use a real AppKit Space without posting system-wide Mission Control shortcuts.
    func testOpeningAnotherFileRefocusesTheExistingDeskAcrossDesktops() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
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
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        registry.onWorkspacePresenceChange = AppDelegate.setWorkspacePresentation
        defer { registry.desk?.header.window?.close(); _ = registry.prepareForTermination {} }
        XCTAssertTrue(registry.open(reports[0], nearby: [], screen: screen))
        let first = try XCTUnwrap(desks.first)
        let window = try XCTUnwrap(first.header.window)
        XCTAssertTrue(waitUntil { first.isOnActiveSpace && window.isKeyWindow })

        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 440),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.title = "CCS Space check"
        other.isReleasedWhenClosed = false
        other.collectionBehavior = [.fullScreenPrimary]
        other.center()
        other.makeKeyAndOrderFront(nil)
        defer { other.close() }
        guard waitUntil({ other.isKeyWindow && other.isOnActiveSpace }),
              transition(other, toFullScreen: true, until: { !first.isOnActiveSpace }) else {
            return XCTFail("Could not put the temporary window on its own Space")
        }
        XCTAssertTrue(registry.open(reports[1], nearby: [], screen: screen))
        XCTAssertEqual(desks.count, 1)
        XCTAssertTrue(waitUntil(timeout: 5) { first.isOnActiveSpace && window.isKeyWindow },
                      "Workspace on active Space \(first.isOnActiveSpace), key \(window.isKeyWindow), visible \(window.isVisible), other key \(other.isKeyWindow), app active \(NSApp.isActive)")
        XCTAssertEqual(first.header.artifact.title, reports[1].lastPathComponent)
        XCTAssertTrue(registry.open(reports[0], nearby: [], screen: screen))
        XCTAssertEqual(desks.count, 1)
        XCTAssertTrue(registry.desk?.header.window === window)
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
        guard transition(other, toFullScreen: true, until: { !desk.isOnActiveSpace }) else {
            other.close()
            return XCTFail("The original report should stay on its desktop while the full-screen Space is active")
        }
        other.close()
        XCTAssertTrue(waitUntil(timeout: 8) { desk.isOnActiveSpace && reportWindow.isVisible },
                      "Closing the temporary full-screen window should return to the report's desktop")
        XCTAssertEqual(before, reportWindow.frame)
    }

    // The style mask changes during the animation. Wait for AppKit to finish
    // before closing a temporary window or sending a click in the new Space.
    private func transition(_ window: NSWindow, toFullScreen full: Bool, until ready: () -> Bool) -> Bool {
        let completed = OSAllocatedUnfairLock(initialState: false)
        let name = full ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
        let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
            completed.withLock { $0 = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.toggleFullScreen(nil)
        return waitUntil(timeout: 8) {
            completed.withLock { $0 } && window.styleMask.contains(.fullScreen) == full && ready()
        }
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        // Window activation and Dock restoration require AppKit to dispatch
        // the queued window events even when XCTest owns the main run loop.
        while !condition() && Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true),
               ![.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        }
        return condition()
    }
}
