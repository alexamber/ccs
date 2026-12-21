import AppKit
import CCSCore

func sessionDateTitle(_ days: Int) -> String {
    days == 0 ? "All dates" : days == 1 ? "Last day" : "Last " + String(days) + " days"
}

/// Both pickers share a filter policy and controls. Provider choices persist.
/// Date, grouping and open-only changes belong to the current picker.
final class SessionFilters: NSObject {
    private let openButton = PlainButton()
    private(set) var openOnly = false
    var toolbarItems: [NSView] { [grouping, providers, ranges, openButton, compact] }

    struct Selection {
        let providers: [Provider]
        let provider: ProviderFilter
        let cutoff: Double
        let openOnly: Bool

        func includes(_ record: Session, open: Bool) -> Bool {
            (!openOnly || open) && providers.contains(record.provider) && provider.includes(record.provider)
        }

        func inRange(_ stamp: Double, open: Bool) -> Bool { open || stamp >= cutoff }
    }

    var selection: Selection {
        let cutoff = days == 0 || topicScope ? 0 : Date().timeIntervalSince1970 - Double(days) * 86400
        return Selection(providers: settings.enabledProviders, provider: settings.providerFilter, cutoff: cutoff, openOnly: openOnly)
    }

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
        openButton.controlSize = .small
        openButton.font = .systemFont(ofSize: 11, weight: .medium)
        openButton.title = "Open only"
        openButton.setAccessibilityLabel("Open sessions only")
        openButton.toolTip = "Only show sessions open in CCS or another terminal (⇧⌘O)"
        openButton.imagePosition = .imageLeading
        openButton.target = self
        openButton.action = #selector(toggleOpenOnly)
        compact.setAccessibilityLabel("Session filters")
        update()
    }

    func searchRow(_ field: NSSearchField, new button: NSButton, prefix: [NSView] = [], suffix: [NSView] = []) -> NSStackView {
        field.placeholderString = "Search sessions, topics and files"
        field.sendsSearchStringImmediately = true
        field.controlSize = .large
        field.font = .systemFont(ofSize: 15)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: prefix + [field] + suffix + [newProvider, button])
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    func apply(_ value: Settings) {
        if !configured || value.folders != settings.folders { recent = !value.folders }
        if !configured || value.defaultDays != settings.defaultDays { days = value.defaultDays }
        configured = true
        settings = value
        update()
    }

    func layout(for width: CGFloat, providerMinimum: CGFloat = 305) {
        let narrow = width < 700, compactNew = width < providerMinimum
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
        ranges.selectItem(at: dateWindows.firstIndex(of: (topicScope || openOnly) ? 0 : days) ?? 2)
        let names = settings.enabledProviders.map(\.title)
        if newProvider.itemTitles != names {
            newProvider.removeAllItems()
            newProvider.addItems(withTitles: names)
        }
        newProvider.selectItem(at: settings.enabledProviders.firstIndex(of: settings.newProvider) ?? 0)
        newProvider.isHidden = !several || compactNew
        providers.isHidden = narrow || !several
        grouping.isHidden = narrow
        ranges.isHidden = narrow
        compact.isHidden = !narrow
        for control in [grouping, providers, ranges, compact, newProvider] { control.isEnabled = enabled }
        openButton.isHidden = narrow
        openButton.isEnabled = enabled
        openButton.restingTint = openOnly ? .controlAccentColor : .secondaryLabelColor
        openButton.image = NSImage(systemSymbolName: openOnly ? "checkmark.circle.fill" : "circle.dotted", accessibilityDescription: nil)
        openButton.setAccessibilityValue(openOnly ? "On" : "Off")
        ranges.isEnabled = enabled && !topicScope && !openOnly
        guard narrow else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: openOnly ? "Open only" : "Filters", action: nil, keyEquivalent: "").image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: nil)
        let only = menu.addItem(withTitle: "Open only", action: #selector(toggleOpenOnly), keyEquivalent: "")
        only.state = openOnly ? .on : .off
        only.toolTip = openButton.toolTip
        only.target = self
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
        add(ranges.itemTitles, selected: ranges.indexOfSelectedItem, action: #selector(changeRange), enabled: !topicScope && !openOnly)
        compact.menu = menu
        var help = [recent ? "Recent" : "Folders", settings.providerFilter.title, ranges.titleOfSelectedItem ?? ""]
        if openOnly { help.insert("Open only", at: 0) }
        if compactNew && several { help.append("New sessions use " + settings.newProvider.title + " (⇧⌘N)") }
        compact.toolTip = help.joined(separator: " · ")
    }

    func resetOpenOnly() {
        guard openOnly else { return }
        openOnly = false
        update()
    }

    @objc func toggleOpenOnly() {
        openOnly.toggle()
        changed()
    }

    func showAllDates() { days = 0; changed() }
    private func changed() { update(); onChange?() }
    private func save(_ value: Settings) {
        do {
            try onSave?(value)
            // AppDelegate normally applied the value to both pickers already.
            if settings != value { settings = value; update() }
            onChange?()
        }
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
    func selectProvider(_ provider: ProviderFilter) {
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
        case ([.command, .shift], 31): if !event.isARepeat { toggleOpenOnly() }
        case (.control, 48): recent.toggle(); changed()
        case (.command, 123), (.command, 124):
            if !topicScope && !openOnly { days = cycleWindow(days, step: event.keyCode == 124 ? 1 : -1); changed() }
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

/// Move by selectable rows. Arrow keys touch only neighboring rows, even
/// when a long history is grouped into folders or has file-match headings.
enum SessionNavigation {
    static func row(from current: Int, by step: Int, count: Int, selectable: (Int) -> Bool) -> Int? {
        guard count > 0 else { return nil }
        if abs(step) >= count {
            return step < 0 ? (0..<count).first(where: selectable) : (0..<count).last(where: selectable)
        }
        let direction = step < 0 ? -1 : 1
        var position = current
        var result: Int?
        if !(0..<count).contains(position) {
            guard let first = (0..<count).first(where: selectable) else { return nil }
            position = first
            result = first
        }
        var remaining = step.magnitude
        if result != nil && remaining > 0 { remaining -= 1 }
        while remaining > 0 {
            position += direction
            guard (0..<count).contains(position) else { break }
            if selectable(position) { result = position; remaining -= 1 }
        }
        return result
    }
}
