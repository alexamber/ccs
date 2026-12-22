import AppKit

/// Keep category shortcuts local to the Settings window. In particular,
/// recording a global shortcut must still be able to capture Command-1.
final class PreferencesWindow: NSWindow {
    var selectPage: ((Preferences.Page) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, (firstResponder as? ShortcutRecorder)?.recording != true,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           let key = event.charactersIgnoringModifiers, let number = Int(key),
           let page = Preferences.Page(rawValue: number - 1), let selectPage {
            selectPage(page)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

extension Preferences: NSToolbarDelegate {
    enum Page: Int, CaseIterable {
        case picker, sessions, unicorn, providers, ask

        var title: String {
            switch self {
            case .picker: return "Picker"
            case .sessions: return "Sessions"
            case .unicorn: return "Floating unicorn"
            case .providers: return "Providers"
            case .ask: return "Ask"
            }
        }

        var symbol: String {
            switch self {
            case .picker: return "magnifyingglass"
            case .sessions: return "macwindow"
            case .unicorn: return "sparkles"
            case .providers: return "terminal"
            case .ask: return "bubble.left"
            }
        }

        var identifier: NSToolbarItem.Identifier { .init("CCS.Settings." + String(rawValue)) }
    }

    func configureToolbar() {
        let toolbar = NSToolbar(identifier: "CCS.Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        (window as? PreferencesWindow)?.selectPage = { [weak self] page in self?.select(page) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Page.allCases.map(\.identifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let page = Page.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = page.title
        item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
        item.toolTip = page.title + " (⌘" + String(page.rawValue + 1) + ")"
        item.target = self
        item.action = #selector(selectCategory(_:))
        return item
    }

    @objc private func selectCategory(_ sender: NSToolbarItem) {
        if let page = Page.allCases.first(where: { $0.identifier == sender.itemIdentifier }) { select(page) }
    }
}
