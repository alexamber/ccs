import AppKit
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
