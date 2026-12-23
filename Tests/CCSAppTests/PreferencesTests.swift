import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class PreferencesTests: XCTestCase {
    private func views(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views)
    }

    func testCategoryShortcutsKeepOneWindowAndRespectNotificationDependencies() throws {
        _ = NSApplication.shared
        let preferences = Preferences(settings: Settings(), engine: Engine(environment: { [:] }))
        let window = preferences.window
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        func select(_ page: Preferences.Page) throws {
            let key = String(page.rawValue + 1)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 18))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            XCTAssertEqual(preferences.selectedPage, page)
            XCTAssertEqual(window.toolbar?.selectedItemIdentifier, page.identifier)
            XCTAssertTrue(window.contentView === content)
        }
        XCTAssertEqual(preferences.selectedPage, .picker)
        try select(.sessions)
        try select(.unicorn)
        func toggle(_ name: String) throws -> NSSwitch {
            try XCTUnwrap(views(content).compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == name })
        }
        let alerts = try toggle("Notify when a session needs attention")
        let sound = try toggle("Play notification sound")
        XCTAssertFalse(alerts.isEnabled)
        XCTAssertFalse(sound.isEnabled)
        var value = Settings()
        value.terminalPopups = true
        preferences.apply(value)
        XCTAssertTrue(alerts.isEnabled)
        XCTAssertTrue(sound.isEnabled)
        value.notifyAttention = false
        value.notifyCompletion = false
        preferences.apply(value)
        XCTAssertTrue(alerts.isEnabled)
        XCTAssertFalse(sound.isEnabled)
        try select(.providers)
        try select(.picker)
        XCTAssertEqual(views(content).compactMap { $0 as? ShortcutRecorder }.count, 1)
    }

    func testMCPShellVariablesDefaultOnAndRoundTripIndependently() throws {
        _ = NSApplication.shared
        var old = Settings()
        old.notifyAttention = false
        old.newProvider = .codex
        let legacy = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(old))
        XCTAssertTrue(legacy.mcpShellVariables)
        let preferences = Preferences(settings: legacy, engine: Engine(environment: { [:] }))
        defer { preferences.window.close() }
        preferences.select(.providers)
        let content = try XCTUnwrap(preferences.window.contentView)
        let toggle = try XCTUnwrap(views(content).compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityLabel() == "Use shell variables for MCP"
        })
        let extra = try XCTUnwrap(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Extra names…" })
        XCTAssertEqual(toggle.state, .on)
        XCTAssertTrue(extra.isEnabled)
        var saved: Data?
        preferences.onSave = { saved = try JSONEncoder().encode($0) }
        toggle.state = .off
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        let reloaded = try JSONDecoder().decode(Settings.self, from: XCTUnwrap(saved))
        var expected = old
        expected.mcpShellVariables = false
        XCTAssertEqual(reloaded, expected)
        preferences.apply(old)
        XCTAssertEqual(toggle.state, .on)
        preferences.apply(reloaded)
        XCTAssertEqual(toggle.state, .off)
        XCTAssertFalse(extra.isEnabled)
    }

    func testExtraMCPNamesRejectValuesThenSaveExportedNamesByProvider() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try "export TEST_ONE=example1 TEST_TWO=example2".write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let engine = Engine(environment: { ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": "/bin/zsh", "PATH": "/bin:/usr/bin"] })
        let preferences = Preferences(settings: Settings(), engine: engine)
        let window = preferences.window
        defer { window.close() }
        preferences.select(.providers)
        window.makeKeyAndOrderFront(nil)
        let content = try XCTUnwrap(window.contentView)
        let extra = try XCTUnwrap(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Extra names…" })
        extra.performClick(nil)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let controls = views(try XCTUnwrap(sheet.contentView))
        let fields = controls.compactMap { $0 as? NSTextField }
        let claude = try XCTUnwrap(fields.first { $0.accessibilityLabel() == "Claude variable names" })
        let codex = try XCTUnwrap(fields.first { $0.accessibilityLabel() == "Codex variable names" })
        let save = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "Save" })
        var saved: Settings?
        preferences.onSave = { saved = $0 }
        claude.stringValue = "TEST_ONE=example1"
        codex.stringValue = "TEST_TWO"
        save.performClick(nil)
        let deadline = Date().addingTimeInterval(5)
        while !save.isEnabled && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(saved)
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertTrue(fields.contains { !$0.isEditable && $0.textColor == .systemRed && !$0.stringValue.contains("example1") })
        let form = try XCTUnwrap(sheet.contentView)
        form.layoutSubtreeIfNeeded()
        for button in controls.compactMap({ $0 as? NSButton }) where ["Cancel", "Save"].contains(button.title) {
            XCTAssertTrue(form.bounds.contains(button.convert(button.bounds, to: form)))
        }
        claude.stringValue = "TEST_ONE"
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_SETTINGS_CAPTURE"] {
            captureWindow(sheet, to: URL(fileURLWithPath: path).deletingPathExtension().path + "-mcp.png")
        }
        save.performClick(nil)
        let finish = Date().addingTimeInterval(5)
        while window.attachedSheet != nil && Date() < finish { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(saved?.extraMCPVariables, ["claude": ["TEST_ONE"], "codex": ["TEST_TWO"]])
    }

    func testProviderSetupExplainsMissingCommandsAndPreservesExplicitChoice() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent("codex").path, withDestinationPath: "/bin/cat")
        let environment = ["HOME": home.path, "PATH": home.path]
        var value = Settings()
        value.enabledProviders = [.claude]
        value.newProvider = .claude
        let preferences = Preferences(settings: value, engine: Engine(environment: { environment }))
        let window = preferences.window
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        var saved = [Settings]()
        preferences.onSave = { [weak preferences] settings in
            saved.append(settings)
            preferences?.apply(settings)
        }
        func hasHint() -> Bool {
            views(content).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("Claude command missing") }
        }
        let deadline = Date().addingTimeInterval(3)
        while !hasHint() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(hasHint())
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(saved.isEmpty)
        let link = try XCTUnwrap(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Providers" })
        link.performClick(nil)
        XCTAssertEqual(preferences.selectedPage, .providers)
        let buttons = views(content).compactMap { $0 as? NSButton }
        XCTAssertTrue(buttons.contains { $0.accessibilityLabel() == "Setup help for Claude" && !$0.isHidden })
        let claude = try XCTUnwrap(buttons.first { $0.title == "Claude" })
        let codex = try XCTUnwrap(buttons.first { $0.title == "Codex" })
        XCTAssertFalse(claude.isEnabled)
        XCTAssertEqual(codex.state, .off)
        codex.performClick(nil)
        XCTAssertTrue(claude.isEnabled)
        claude.performClick(nil)
        XCTAssertEqual(saved.last?.enabledProviders, [.codex])
        XCTAssertEqual(saved.last?.newProvider, .codex)
        XCTAssertFalse(codex.isEnabled)
        preferences.select(.picker)
        XCTAssertFalse(hasHint())

        guard let path = ProcessInfo.processInfo.environment["CCS_TEST_SETTINGS_CAPTURE"] else { return }
        let base = URL(fileURLWithPath: path).deletingPathExtension().path
        value.enabledProviders = [.claude, .codex]
        value.newProvider = .codex
        value.terminalPopups = true
        preferences.apply(value)
        window.appearance = NSAppearance(named: .aqua)
        captureWindow(window, to: path)
        for (page, suffix) in [(Preferences.Page.sessions, "sessions"), (.unicorn, "unicorn"), (.providers, "providers")] {
            preferences.select(page)
            window.appearance = NSAppearance(named: page == .unicorn ? .aqua : .darkAqua)
            captureWindow(window, to: base + "-" + suffix + ".png")
        }
        preferences.select(.sessions)
        window.setContentSize(NSSize(width: 480, height: 240))
        captureWindow(window, to: base + "-compact.png")
    }
}
