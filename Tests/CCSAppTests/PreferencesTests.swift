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
