import AppKit
import CCSAskUni
import CCSCore
import XCTest
@testable import CCSApp

final class UniLauncherTests: XCTestCase {
    private func icon(_ popup: TerminalSessionPopup) throws -> NSButton {
        try XCTUnwrap(popup.panel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.image != nil })
    }

    private func showSession(_ id: String, on popup: TerminalSessionPopup) throws {
        let tab = try XCTUnwrap(TerminalTabSnapshot(output: "/dev/ttys001\n0\n0\n900\n600"))
        popup.show(Session(id: id, cwd: "/tmp/\(id)", title: id), tab: tab)
    }

    func testSingleClickOpensSearchAndDoubleClickFocusesFirstSessionExactlyOnce() throws {
        _ = NSApplication.shared
        let popup = TerminalSessionPopup(saveAnchor: { _ in XCTFail("Unexpected drag") })
        defer { popup.hide() }
        var opens = 0, quickFocus = 0
        popup.onPalette = { opens += 1 }
        popup.onQuickFocus = { quickFocus += 1 }
        popup.onShowSessions = { _ in XCTFail("Unexpected sessions overview") }
        popup.configureFloating(enabled: true, allSpaces: true)
        let mark = try icon(popup)
        XCTAssertEqual(mark.accessibilityLabel(), "Toggle CCS palette")
        XCTAssertTrue(mark.toolTip?.contains("Double-click") == true)
        let panel = popup.panel
        let location = mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: nil)
        for count in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1))
                NSApp.sendEvent(event)
            }
            XCTAssertEqual(opens, 1)
            XCTAssertEqual(quickFocus, count - 1)
            XCTAssertEqual(popup.phase, .collapsed)
        }
        mark.performClick(nil)
        XCTAssertEqual(opens, 2, "Another activation should work immediately")
    }

    func testTitleStillAppearsAndDragDoesNotOpenUni() throws {
        _ = NSApplication.shared
        var opens = 0, moves = 0
        let popup = TerminalSessionPopup(saveAnchor: { _ in moves += 1 })
        defer { popup.hide() }
        popup.onPalette = { opens += 1 }
        popup.configureFloating(enabled: true, allSpaces: true)
        try showSession("Topic", on: popup)
        popup.setHovering(true)
        XCTAssertTrue(waitForUI { popup.sessionTitleIsVisible })
        let title = try XCTUnwrap(popup.panel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Topic" })
        title.performClick(nil)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(popup.phase, .collapsed)
        let point = NSPoint(x: popup.panel.frame.midX, y: popup.panel.frame.midY)
        popup.beginPointerInteraction(at: point)
        XCTAssertFalse(popup.endPointerInteraction(at: NSPoint(x: point.x - 30, y: point.y - 30)))
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(moves, 1)
    }

    func testWheelFansInwardFromOnePointOnUni() {
        let screen = NSRect(x: -1600, y: 80, width: 1600, height: 900)
        for radius: CGFloat in [20, 25, 31.25] {
            let margin = radius + 8
            for x in [screen.minX + margin, screen.midX, screen.maxX - margin] {
                for y in [screen.minY + margin, screen.midY, screen.maxY - margin] {
                    let center = NSPoint(x: x, y: y)
                    let layout = UniWheel.Layout(center: center, radius: radius, visible: screen)
                    let dx = layout.origin.x - x, dy = layout.origin.y - y
                    XCTAssertEqual(hypot(dx, dy), radius, accuracy: 1)
                    if x != screen.midX { XCTAssertGreaterThan(dx * (screen.midX - x), 0) }
                    if y != screen.midY { XCTAssertGreaterThan(dy * (screen.midY - y), 0) }
                    XCTAssertEqual(layout.points.count, 3)
                    for (i, point) in layout.points.enumerated() {
                        XCTAssertTrue(screen.insetBy(dx: 24, dy: 24).contains(point))
                        XCTAssertGreaterThan(hypot(point.x - x, point.y - y), radius + 20)
                        XCTAssertGreaterThan((point.x - x) * dx + (point.y - y) * dy, 0)
                        for other in layout.points.dropFirst(i + 1) {
                            XCTAssertGreaterThan(hypot(point.x - other.x, point.y - other.y), 44)
                        }
                    }
                }
            }
        }
    }

    func testWheelSymbolsStayLegibleInLauncherAppearance() throws {
        _ = NSApplication.shared
        let popup = TerminalSessionPopup()
        popup.configureFloating(enabled: true, allSpaces: true)
        defer { popup.hide() }
        let mark = try icon(popup)
        let menu = PaletteMenu()
        for choice in UniWheel.Choice.allCases {
            menu.addItem(withTitle: choice.rawValue, action: nil, keyEquivalent: "").identifier = choice.identifier
        }
        for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            popup.panel.appearance = try XCTUnwrap(NSAppearance(named: name))
            let wheel = try XCTUnwrap(UniWheel(menu: menu, anchor: mark, radius: 25))
            XCTAssertEqual(wheel.effectiveAppearance.name, popup.panel.effectiveAppearance.name)
            let buttons = try XCTUnwrap(wheel.contentView).subviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(buttons.count, 3)
            for button in buttons {
                let frost = try XCTUnwrap(button.subviews.compactMap { $0 as? NSVisualEffectView }.first)
                XCTAssertEqual(frost.material, .popover)
                // Remove the blur to exercise the button over an unmodified white
                // page and black terminal, even in an offscreen test run.
                frost.isHidden = true
                button.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
                button.cacheDisplay(in: button.bounds, to: bitmap)
                let size = bitmap.pixelsWide
                func brightness(_ x: Int, _ y: Int, over backdrop: CGFloat) throws -> CGFloat {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericGray))
                    return color.whiteComponent * color.alphaComponent + backdrop * (1 - color.alphaComponent)
                }
                let dark = wheel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                for backdrop: CGFloat in [0, 1] {
                    let surface = try brightness(size / 2, size / 7, over: backdrop)
                    var visible = 0
                    for y in size / 4 ..< 3 * size / 4 {
                        for x in size / 4 ..< 3 * size / 4 {
                            let delta = try brightness(x, y, over: backdrop) - surface
                            if (dark ? delta : -delta) > 0.35 { visible += 1 }
                        }
                    }
                    XCTAssertGreaterThan(visible, size * size / 100, "\(name), \(button.accessibilityLabel() ?? "") over \(backdrop)")
                }
            }
        }
    }

    private final class Receiver: NSObject {
        var received = [String]()
        @objc func performCommand(_ item: NSMenuItem) {
            XCTAssertTrue(item.menu is PaletteMenu)
            received.append(item.title)
        }
    }

    @MainActor func testEyeOpensRegionPickerAndEscapeCancelsBeforeCapture() throws {
        _ = NSApplication.shared
        let uni = UniController(archiveDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let popup = TerminalSessionPopup()
        defer { uni.stop(); popup.hide() }
        popup.onPalette = { XCTFail("Unexpected launcher click") }
        popup.addPaletteCommands = { menu in
            for choice in UniWheel.Choice.allCases {
                let item = menu.addItem(withTitle: choice.rawValue, action: nil, keyEquivalent: "")
                item.identifier = choice.identifier
                if choice == .look {
                    item.target = uni
                    item.action = #selector(UniController.area)
                }
            }
        }
        popup.configureFloating(enabled: true, allSpaces: true)
        let mark = try icon(popup)
        let center = mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: nil)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        let wheel = try XCTUnwrap(popup.wheel)
        let eye = try XCTUnwrap(wheel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Look" })
        eye.performClick(nil)
        XCTAssertNil(popup.wheel)
        func overlays() -> [NSWindow] {
            NSApp.windows.filter { $0.isVisible && $0.level == .screenSaver }
        }
        XCTAssertTrue(waitForUI { !overlays().isEmpty || uni.showingPermissions })
        XCTAssertFalse(uni.showingPermissions, "Selecting a zone should not require screen access")
        let picker = try XCTUnwrap(overlays().first)
        let canvas = try XCTUnwrap(picker.contentView)
        canvas.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: picker.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)))
        XCTAssertTrue(overlays().isEmpty)
    }

    func testFloatingWheelClickDragAndDismissal() throws {
        _ = NSApplication.shared
        let popup = TerminalSessionPopup()
        defer { popup.hide() }
        let receiver = Receiver()
        popup.onPalette = { XCTFail("Unexpected launcher click") }
        popup.addPaletteCommands = { menu in
            for choice in UniWheel.Choice.allCases.reversed() {
                let item = menu.addItem(withTitle: choice.rawValue, action: #selector(Receiver.performCommand(_:)), keyEquivalent: "")
                item.identifier = choice.identifier
                item.target = receiver
            }
        }
        popup.configureFloating(enabled: true, allSpaces: true)
        let screen = try XCTUnwrap(popup.panel.screen)
        popup.moveAnchor(to: NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        let mark = try icon(popup)
        let center = mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: nil)
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        for choice in UniWheel.Choice.allCases {
            try send(.rightMouseDown, at: center)
            let wheel = try XCTUnwrap(popup.wheel)
            let view = try XCTUnwrap(wheel.contentView)
            let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == choice.rawValue })
            XCTAssertEqual(view.subviews.compactMap { $0 as? NSButton }.count, 3)
            XCTAssertTrue(view.bounds.contains(button.frame))
            let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
            XCTAssertTrue(view.hitTest(point) === button)
            XCTAssertNotNil(NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil))
            XCTAssertFalse(popup.canShowNotification)
            if choice == .look {
                let target = wheel.convertPoint(toScreen: NSPoint(x: button.frame.midX, y: button.frame.midY))
                let release = popup.panel.convertPoint(fromScreen: target)
                try send(.rightMouseDragged, at: release)
                try send(.rightMouseUp, at: release)
            } else {
                try send(.rightMouseUp, at: center)
                XCTAssertTrue(wheel.isVisible)
                button.performClick(nil)
            }
            XCTAssertNil(popup.wheel)
            XCTAssertEqual(receiver.received.last, choice.rawValue)
        }
        try send(.rightMouseDown, at: center)
        try send(.rightMouseUp, at: center)
        let wheel = try XCTUnwrap(popup.wheel)
        func press(_ code: UInt16, on panel: UniWheel) throws {
            panel.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        try press(53, on: wheel)
        XCTAssertNil(popup.wheel)
        XCTAssertEqual(receiver.received, ["Ask", "Search", "Look"])

        try send(.rightMouseDown, at: center)
        let away = NSPoint(x: center.x + 150, y: center.y)
        try send(.rightMouseDragged, at: away)
        try send(.rightMouseUp, at: away)
        XCTAssertNil(popup.wheel)
        XCTAssertEqual(receiver.received.count, 3)

        try send(.rightMouseDown, at: center)
        try send(.rightMouseUp, at: center)
        let keyboard = try XCTUnwrap(popup.wheel)
        try press(36, on: keyboard)
        XCTAssertTrue(keyboard.isVisible, "Return requires a highlighted action")
        try press(123, on: keyboard)
        try press(36, on: keyboard)
        XCTAssertNil(popup.wheel)
        XCTAssertEqual(receiver.received, ["Ask", "Search", "Look", "Look"])
        XCTAssertTrue(popup.canShowNotification)
    }

    func testFloatingAndDockedMenusKeepTheSharedPaletteCommands() {
        _ = NSApplication.shared
        let popup = TerminalSessionPopup()
        defer { popup.hide() }
        let shared = ["Search CCS…", "Ask…", "Capture Screen Area…"]
        popup.addPaletteCommands = { menu in
            for title in shared { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
        }
        popup.onPaletteSettings = {}
        let menu = popup.launcherMenu(frontmostID: "com.example.Other")
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), shared + ["Settings…"])
        popup.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), shared + ["Settings…"])
    }

    func testMenuCommandsKeepTheirOwnSourceDuringTracking() throws {
        _ = NSApplication.shared
        let popup = TerminalSessionPopup()
        defer { popup.hide() }
        popup.addPaletteCommands = { menu in
            for title in ["Search CCS…", "Ask…"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
        }
        let source = NSRunningApplication.current
        let menu = popup.launcherMenu(frontmostID: source.bundleIdentifier, source: source)
        let other = popup.launcherMenu(frontmostID: nil)
        for index in 0..<2 {
            let item = try XCTUnwrap(menu.item(at: index))
            XCTAssertTrue((item.menu as? PaletteMenu)?.selectionSource === source)
            XCTAssertNil((other.item(at: index)?.menu as? PaletteMenu)?.selectionSource)
        }
    }

    func testMenuOnlyOffersRelevantActionsAndRejectsStaleSession() throws {
        _ = NSApplication.shared
        var opens = 0, settings = 0, reports = 0, folders = [String]()
        let browser = ArtifactBrowser(loader: { folder, done in folders.append(folder); done(ArtifactSnapshot()) })
        let popup = TerminalSessionPopup(artifactBrowser: browser)
        defer { popup.hide() }
        popup.onPalette = { opens += 1 }
        popup.onPaletteSettings = { settings += 1 }
        popup.onChromeReport = { _ in reports += 1 }
        popup.configureFloating(enabled: true, allSpaces: true)
        let plain = popup.launcherMenu(frontmostID: "com.example.Other")
        XCTAssertEqual(plain.items.map(\.title), ["Settings…"])
        plain.performActionForItem(at: 0)
        XCTAssertEqual(settings, 1)
        let chrome = popup.launcherMenu(frontmostID: BrowserReportPopover.chromeID)
        XCTAssertEqual(chrome.items.filter { !$0.isSeparatorItem }.map(\.title), ["Find Sessions for Chrome Tab", "Settings…"])
        chrome.performActionForItem(at: 0)
        XCTAssertEqual(reports, 1)
        popup.sessionOverviewClosed()
        try showSession("First", on: popup)
        let stale = popup.launcherMenu(frontmostID: "com.apple.Terminal")
        try showSession("Second", on: popup)
        stale.performActionForItem(at: 0)
        XCTAssertFalse(popup.filePopover.isShown)
        let files = popup.launcherMenu(frontmostID: "com.apple.Terminal")
        XCTAssertEqual(files.items.filter { !$0.isSeparatorItem }.map(\.title), ["Session Files…", "Settings…"])
        files.performActionForItem(at: 0)
        XCTAssertTrue(waitForUI { folders == ["/tmp/Second"] })
        XCTAssertTrue(popup.filePopover.isShown)
        XCTAssertEqual(opens, 0)
        try icon(popup).performClick(nil)
        XCTAssertFalse(popup.filePopover.isShown)
        XCTAssertEqual(opens, 1)
        popup.contextEnded(.inactive)
        XCTAssertEqual(popup.launcherMenu(frontmostID: "com.example.Other").items.map(\.title), ["Settings…"])
    }

    func testDockedUniOpensPaletteAndSettings() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = Engine(environment: { ["HOME": home.path, "PATH": ""] }, makeService: { env in
            SessionService(runner: { _, _, _, _ in CommandResult(out: "[]") },
                           codex: CodexProvider(environment: env, enabled: false), environment: env)
        })
        let desk = ReportDesk(engine: engine)
        let popup = TerminalSessionPopup()
        var opens = 0, settings = 0
        popup.onPalette = { opens += 1 }
        popup.onPaletteSettings = { settings += 1 }
        popup.setDockedDesk(desk)
        defer { popup.setDockedDesk(nil) }
        let button = try XCTUnwrap(desk.header.arrangedSubviews.last as? NSButton)
        XCTAssertEqual(button.accessibilityLabel(), "Toggle CCS palette")
        popup.setUpdateCount(1)
        XCTAssertTrue(button.toolTip?.contains("1 session update") == true)
        XCTAssertFalse(button.toolTip?.contains("⌘K") == true)
        button.performClick(nil)
        XCTAssertEqual(opens, 1)
        let menu = try XCTUnwrap(button.menu)
        XCTAssertEqual((menu as? PaletteMenu)?.selectionSource?.processIdentifier, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(menu.items.map(\.title), ["Settings…"])
        menu.performActionForItem(at: 0)
        XCTAssertEqual(settings, 1)
        let session = Session(id: "local", cwd: "/tmp/local", title: "Work")
        let tab = TerminalTabSnapshot(terminalID: ReportRunningSession.hostID, paneID: session.key,
                                      tty: session.key, bounds: .zero, title: session.title)
        popup.show(session, tab: tab)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.items.first?.title, "Session Files…")
        popup.contextEnded(.inactive)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.items.map(\.title), ["Settings…"])
    }
}
