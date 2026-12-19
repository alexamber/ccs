import AppKit
import CCSCore

func sessionDateTitle(_ days: Int) -> String {
    days == 0 ? "All dates" : days == 1 ? "Last day" : "Last " + String(days) + " days"
}

/// Same controls and shortcuts as the main picker, with a compact menu for split panes.
final class WorkspaceSessionFilters: NSObject {
    let grouping = NSSegmentedControl(labels: ["Recent", "Folders"], trackingMode: .selectOne, target: nil, action: nil)
    let providers = NSSegmentedControl(labels: ProviderFilter.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let ranges = NSPopUpButton(), newProvider = NSPopUpButton()
    let compact = NSPopUpButton(frame: .zero, pullsDown: true)
    var onChange: (() -> Void)?
    var onSave: ((Settings) throws -> Void)?
    private(set) var settings = Settings()
    private(set) var recent = true, days = 0
    private var configured = false
    private var narrow = false
    private(set) var compactNew = false
    var topicScope = false { didSet { if topicScope != oldValue { update() } } }
    var enabled = true { didSet { if enabled != oldValue { update() } } }

    override init() {
        super.init()
        for control in [grouping, providers, ranges, compact, newProvider] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: 11)
            control.target = self
        }
        grouping.action = #selector(changeGrouping)
        grouping.setAccessibilityLabel("Session grouping")
        grouping.toolTip = "Switch Recent / Folders (⌃⇥)"
        providers.action = #selector(changeProvider)
        providers.setAccessibilityLabel("Session provider")
        providers.toolTip = "⌘1 All · ⌘2 Claude · ⌘3 Codex"
        ranges.addItems(withTitles: dateWindows.map(sessionDateTitle))
        ranges.action = #selector(changeRange)
        ranges.setAccessibilityLabel("Date range")
        ranges.toolTip = "Change date range (⌘← / ⌘→)"
        newProvider.setAccessibilityLabel("Provider for new sessions")
        newProvider.toolTip = "Provider for the next new session (⇧⌘N)"
        newProvider.action = #selector(changeNewProvider(_:))
        compact.setAccessibilityLabel("Session filters")
        update()
    }

    func apply(_ value: Settings) {
        if !configured || value.folders != settings.folders { recent = !value.folders }
        if !configured || value.defaultDays != settings.defaultDays { days = value.defaultDays }
        configured = true
        settings = value
        update()
    }

    func layout(for width: CGFloat) {
        let narrow = width < 630, compactNew = width < 305
        guard self.narrow != narrow || self.compactNew != compactNew else { return }
        self.narrow = narrow
        self.compactNew = compactNew
        update()
    }

    private func providerMenu() -> NSMenu {
        let menu = NSMenu(title: "Provider for new sessions")
        for (index, provider) in settings.enabledProviders.enumerated() {
            let item = menu.addItem(withTitle: provider.title, action: #selector(changeNewProvider(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = provider == settings.newProvider ? .on : .off
        }
        return menu
    }

    private func update() {
        let several = settings.enabledProviders.count > 1
        grouping.selectedSegment = recent ? 0 : 1
        providers.selectedSegment = ProviderFilter.allCases.firstIndex(of: settings.providerFilter) ?? 0
        ranges.selectItem(at: dateWindows.firstIndex(of: topicScope ? 0 : days) ?? 2)
        newProvider.removeAllItems()
        newProvider.addItems(withTitles: settings.enabledProviders.map(\.title))
        newProvider.selectItem(at: settings.enabledProviders.firstIndex(of: settings.newProvider) ?? 0)
        newProvider.isHidden = !several || compactNew
        providers.isHidden = narrow || !several
        grouping.isHidden = narrow
        ranges.isHidden = narrow
        compact.isHidden = !narrow
        for control in [grouping, providers, ranges, compact, newProvider] { control.isEnabled = enabled }
        ranges.isEnabled = enabled && !topicScope
        guard narrow else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: "Filters", action: nil, keyEquivalent: "").image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: nil)
        if compactNew && several {
            let item = menu.addItem(withTitle: "New sessions · " + settings.newProvider.title, action: nil, keyEquivalent: "")
            item.submenu = providerMenu()
            item.toolTip = newProvider.toolTip
        }
        func add(_ labels: [String], selected: Int, action: Selector, enabled: Bool = true) {
            if menu.items.count > 1 { menu.addItem(.separator()) }
            for (i, label) in labels.enumerated() {
                let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
                item.target = self; item.tag = i; item.isEnabled = enabled
                item.state = i == selected ? .on : .off
            }
        }
        add(["Recent", "Folders"], selected: grouping.selectedSegment, action: #selector(changeGrouping))
        if several { add(ProviderFilter.allCases.map(\.title), selected: providers.selectedSegment, action: #selector(changeProvider)) }
        add(ranges.itemTitles, selected: ranges.indexOfSelectedItem, action: #selector(changeRange), enabled: !topicScope)
        compact.menu = menu
        var help = [recent ? "Recent" : "Folders", settings.providerFilter.title, ranges.titleOfSelectedItem ?? ""]
        if compactNew && several { help.append("New sessions use " + settings.newProvider.title + " (⇧⌘N)") }
        compact.toolTip = help.joined(separator: " · ")
    }

    private func changed() { update(); onChange?() }
    private func save(_ value: Settings) {
        do { try onSave?(value); settings = value; changed() }
        catch { update(); showError(error, window: grouping.window ?? compact.window) }
    }
    @objc private func changeGrouping(_ sender: Any) {
        recent = ((sender as? NSMenuItem)?.tag ?? grouping.selectedSegment) == 0
        changed()
    }
    @objc private func changeRange(_ sender: Any) {
        days = dateWindows[(sender as? NSMenuItem)?.tag ?? ranges.indexOfSelectedItem]
        changed()
    }
    @objc private func changeProvider(_ sender: Any) {
        selectProvider(ProviderFilter.allCases[(sender as? NSMenuItem)?.tag ?? providers.selectedSegment])
    }
    private func selectProvider(_ provider: ProviderFilter) {
        guard provider == .all || settings.enabledProviders.contains(where: provider.includes) else { return }
        var value = settings; value.providerFilter = provider; save(value)
    }
    @objc private func changeNewProvider(_ sender: Any) {
        let index = (sender as? NSMenuItem)?.tag ?? newProvider.indexOfSelectedItem
        guard settings.enabledProviders.indices.contains(index) else { return }
        var value = settings
        value.newProvider = settings.enabledProviders[index]
        save(value)
    }
    func handle(_ event: NSEvent) -> Bool {
        guard enabled else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (flags, event.keyCode) {
        case (.control, 48): recent.toggle(); changed()
        case (.command, 123), (.command, 124):
            if !topicScope { days = cycleWindow(days, step: event.keyCode == 124 ? 1 : -1); changed() }
        case (.command, 18): selectProvider(.all)
        case (.command, 19): selectProvider(.claude)
        case (.command, 20): selectProvider(.codex)
        case ([.command, .shift], 45):
            guard settings.enabledProviders.count > 1 else { return false }
            if compactNew {
                providerMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: compact.bounds.maxY), in: compact)
            } else {
                newProvider.performClick(nil)
            }
        default: return false
        }
        return true
    }
}
