import AppKit
import CCSCore
import ServiceManagement

final class Preferences: NSObject {
    private final class SettingsDocument: NSView {
        override var isFlipped: Bool { true }
    }
    private static let preferredSize = NSSize(width: 520, height: 436)
    let window: NSWindow
    private let scroll = NSScrollView()
    private let document = SettingsDocument()
    private var pages = [Page: NSStackView]()
    private(set) var selectedPage: Page = .picker
    var settings: Settings
    var onSave: ((Settings) throws -> Void)?
    private let engine: Engine
    private let shortcut = ShortcutRecorder()
    private let askShortcut = NSTextField(labelWithString: "⌥⇧Space")
    var askShortcutAvailable = true {
        didSet { askShortcut.stringValue = askShortcutAvailable ? "⌥⇧Space" : "Unavailable · use Ask" }
    }
    private let contentSearch = NSSwitch()
    var onContentSearchChange: (() -> Void)?
    private let terminals: TerminalRegistry
    private let terminalChoice = NSPopUpButton()
    private let days = NSPopUpButton()
    private let newProvider = NSPopUpButton()
    private let newProviderValue = NSTextField(labelWithString: "")
    private let claudeToggle = NSButton(checkboxWithTitle: "Claude", target: nil, action: nil)
    private let codexToggle = NSButton(checkboxWithTitle: "Codex", target: nil, action: nil)
    private let claudeStatus = ProviderStatus(), codexStatus = ProviderStatus()
    private let mcpShellVariables = NSSwitch()
    private let extraNames = NSButton(title: "Extra names…", target: nil, action: nil)
    private let setupHint = NSTextField(wrappingLabelWithString: "")
    private let setupLink = PlainButton(title: "Providers", target: nil, action: nil)
    private let notificationHint = NSTextField(wrappingLabelWithString: "")
    private let grouping = NSSegmentedControl(labels: ["Recent", "Folders"], trackingMode: .selectOne, target: nil, action: nil)
    private let folder = NSTextField(labelWithString: "")
    private let folderHint = NSTextField(labelWithString: "")
    private let choose = NSButton(title: "Choose…", target: nil, action: nil)
    private let cleanup = NSSwitch(), login = NSSwitch(), terminalPopups = NSSwitch()
    private let allSpaces = NSSwitch(), notifyAttention = NSSwitch(), notifyCompletion = NSSwitch()
    private let iconSize = NSSegmentedControl(labels: UnicornSize.allCases.map { $0.rawValue.capitalized },
                                              trackingMode: .selectOne, target: nil, action: nil)
    private let notificationBubble = NSSwitch(), notificationWiggle = NSSwitch(), notificationSound = NSSwitch()
    private let cliIcon = NSImageView(), cliTitle = NSTextField(labelWithString: ""), cliDetail = NSTextField(labelWithString: "")
    private let cliAction = NSButton(title: "", target: nil, action: nil)
    private let topicsFolder = NSButton(title: "", target: nil, action: nil)
    private let topicsPath = NSTextField(labelWithString: "")
    private let terminalBackground = TerminalColorWell()
    private let codexTranscript = NSSegmentedControl(labels: ["Fold commands", "Scrollback"],
                                                     trackingMode: .selectOne, target: nil, action: nil)
    private let terminalPrompt = NSSegmentedControl(labels: ["Plain", "Colors", "Uni"],
                                                     trackingMode: .selectOne, target: nil, action: nil)
    private let promptSample = TerminalPromptMarker()
    private let plainSample = NSTextField(labelWithString: "›")
    private let resetBackground = NSButton(title: "Reset", target: nil, action: nil)
    private var environment = ProcessInfo.processInfo.environment
    private var providerCommands: Set<Provider>?
    private var installedCLI: URL?, commandOnPath = false
    private var popover: NSPopover?
    var isCLIInstalled: Bool { installedCLI != nil }
    func finishRecordingCurrentShortcut() -> Bool {
        guard shortcut.recording else { return false }
        shortcut.cancelRecording(); return true
    }

    init(settings: Settings, engine: Engine, terminals: TerminalRegistry = .system()) {
        self.terminals = terminals
        self.settings = settings; self.engine = engine
        window = PreferencesWindow(contentRect: NSRect(origin: .zero, size: Self.preferredSize),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "CCS Settings"; window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        configureToolbar()
        shortcut.controlSize = .small; shortcut.font = .systemFont(ofSize: 12)
        shortcut.title = settings.hotkeyLabel; shortcut.savedTitle = settings.hotkeyLabel
        shortcut.setAccessibilityLabel("Change global shortcut")
        shortcut.onRecord = { [weak self] code, modifiers, label in
            guard let self else { return }
            let old = self.settings
            self.settings.hotkeyCode = code; self.settings.hotkeyModifiers = modifiers; self.settings.hotkeyLabel = label
            do { try self.onSave?(self.settings); self.shortcut.savedTitle = label }
            catch { self.settings = old; self.shortcut.title = old.hotkeyLabel; showError(error, window: self.window) }
        }
        terminalChoice.setAccessibilityLabel("Default terminal for picker sessions")
        terminalChoice.toolTip = "Open new and saved sessions here. Running sessions stay in their current terminal."
        terminalChoice.controlSize = .small
        terminalChoice.target = self; terminalChoice.action = #selector(changeTerminal)
        days.addItems(withTitles: ["1 day", "3 days", "7 days", "30 days", "All"])
        days.selectItem(at: dateWindows.firstIndex(of: settings.defaultDays) ?? 2)
        days.toolTip = "Date range when opening the picker. Running sessions are always included."
        days.setAccessibilityLabel("Default date range")
        grouping.selectedSegment = settings.folders ? 1 : 0
        grouping.setAccessibilityLabel("Default session view")
        newProvider.addItems(withTitles: Provider.allCases.map(\.title))
        newProvider.selectItem(at: Provider.allCases.firstIndex(of: settings.newProvider) ?? 0)
        newProvider.controlSize = .small; newProvider.font = .systemFont(ofSize: 12)
        newProvider.target = self; newProvider.action = #selector(changeNewProvider)
        newProvider.setAccessibilityLabel("Provider for new sessions")
        newProviderValue.font = .systemFont(ofSize: 12)
        for toggle in [claudeToggle, codexToggle] {
            toggle.controlSize = .small; toggle.font = .systemFont(ofSize: 12)
            toggle.target = self; toggle.action = #selector(changeEnabledProviders)
        }
        mcpShellVariables.controlSize = .small
        mcpShellVariables.setAccessibilityLabel("Use shell variables for MCP")
        mcpShellVariables.target = self
        mcpShellVariables.action = #selector(changeMCPShellVariables)
        extraNames.controlSize = .small
        extraNames.target = self
        extraNames.action = #selector(editMCPNames)
        cleanup.state = settings.cleanup ? .on : .off; cleanup.setAccessibilityLabel("Clean up empty session folders")
        terminalPopups.setAccessibilityLabel("Floating unicorn")
        iconSize.setAccessibilityLabel("Floating icon size")
        terminalPopups.toolTip = "Click to toggle Search. Double-click for the first active session. Right-click for settings, session files or Chrome report matches. Drag to move. Uses Terminal Automation permission."
        allSpaces.setAccessibilityLabel("Show on every desktop")
        notifyAttention.setAccessibilityLabel("Notify when a session needs attention")
        notifyCompletion.setAccessibilityLabel("Notify when a session finishes working")
        notificationBubble.setAccessibilityLabel("Show a small update bubble")
        notificationSound.setAccessibilityLabel("Play notification sound")
        notificationWiggle.setAccessibilityLabel("Wiggle the unicorn")
        notifyAttention.toolTip = "Show alerts when a session needs you. Turning alerts off keeps live status updates running."
        notifyCompletion.toolTip = "Alert when work finishes; completion does not guarantee success. Turning alerts off keeps live status updates running."
        notificationBubble.toolTip = "Separate speech bubbles, one at a time. Hover pauses the five-second timeout. Visiting a session acknowledges its updates."
        notificationWiggle.toolTip = "A brief movement for a new update. Disabled automatically with Reduce Motion."
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off; login.setAccessibilityLabel("Start at login")
        for control in [days as NSControl, grouping, cleanup, terminalPopups, iconSize, allSpaces, notifyAttention, notifyCompletion, notificationBubble, notificationWiggle, notificationSound] {
            control.controlSize = .small; control.font = .systemFont(ofSize: 12)
            control.target = self; control.action = #selector(changed)
        }
        login.controlSize = .small; login.target = self; login.action = #selector(changeLogin)
        choose.controlSize = .small; choose.bezelStyle = .rounded; choose.target = self; choose.action = #selector(chooseDirectory)
        choose.setAccessibilityLabel("Choose new-session folder")
        folder.font = .monospacedSystemFont(ofSize: 11, weight: .regular); folder.lineBreakMode = .byTruncatingMiddle
        folderHint.font = .systemFont(ofSize: 10); folderHint.textColor = .secondaryLabelColor; folderHint.isHidden = true
        topicsPath.font = folder.font
        topicsPath.lineBreakMode = .byTruncatingMiddle
        for path in [folder, topicsPath] {
            path.textColor = .secondaryLabelColor
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        topicsFolder.target = self; topicsFolder.action = #selector(chooseTopicsFolder)
        topicsFolder.controlSize = .small; topicsFolder.bezelStyle = .rounded
        topicsFolder.setAccessibilityLabel("Choose topics folder")
        topicsFolder.title = "Choose…"
        terminalBackground.colorWellStyle = .expanded
        terminalBackground.supportsAlpha = false
        terminalBackground.controlSize = .small
        terminalBackground.isContinuous = false
        terminalBackground.setAccessibilityLabel("Internal terminal background")
        terminalBackground.target = self
        terminalBackground.action = #selector(changeBackground)
        resetBackground.controlSize = .small
        resetBackground.setAccessibilityLabel("Reset internal terminal background")
        resetBackground.target = self
        resetBackground.action = #selector(changeBackground)
        terminalPrompt.setAccessibilityLabel("Internal terminal prompt")
        terminalPrompt.controlSize = .small
        terminalPrompt.target = self
        terminalPrompt.action = #selector(changePrompt)
        promptSample.setAccessibilityElement(false)
        plainSample.setAccessibilityElement(false)
        plainSample.font = .monospacedSystemFont(ofSize: 16, weight: .medium)
        plainSample.alignment = .center
        for sample in [promptSample, plainSample] as [NSView] {
            sample.widthAnchor.constraint(equalToConstant: 20).isActive = true
            sample.heightAnchor.constraint(equalToConstant: 20).isActive = true
        }
        codexTranscript.setAccessibilityLabel("Codex transcript in the internal terminal")
        codexTranscript.toolTip = "On the next launch, let Codex group commands or keep each command in terminal scrollback."
        codexTranscript.controlSize = .small
        codexTranscript.target = self
        codexTranscript.action = #selector(changeTranscript)
        cliTitle.font = .systemFont(ofSize: 12, weight: .medium)
        cliDetail.font = .systemFont(ofSize: 11); cliDetail.textColor = .secondaryLabelColor; cliDetail.lineBreakMode = .byTruncatingMiddle
        cliIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true; cliIcon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        cliAction.controlSize = .small; cliAction.bezelStyle = .rounded; cliAction.target = self; cliAction.action = #selector(cliClicked)
        configurePages()
        installLayout()
        apply(settings)
        select(.picker)
        window.center()
        refreshInstallation()
        refreshEnvironment()
    }

    private func configurePages() {
        setupLink.target = self
        setupLink.action = #selector(showProviders)
        setupLink.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        setupLink.imagePosition = .imageTrailing
        setupLink.font = .systemFont(ofSize: 12, weight: .medium)
        setupLink.restingTint = .controlAccentColor
        setupLink.toolTip = "Check provider setup and choose a default (⌘4)"
        for note in [setupHint, notificationHint] {
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
        }
        setupHint.preferredMaxLayoutWidth = 292
        contentSearch.controlSize = .small
        contentSearch.setAccessibilityLabel("Search file contents")
        contentSearch.state = (UserDefaults.standard.object(forKey: "CCS.searchFileContents") as? Bool ?? true) ? .on : .off
        contentSearch.target = self; contentSearch.action = #selector(setContentSearch)
        pages[.picker] = page([
            section("Open CCS", rows: [
                row(title("Search", "Press again for a new dated session."), shortcut),
                row(title("Ask", "Attach selected text for review."), askShortcut),
                row(label("Start at login"), login)
            ]),
            section("Session list", rows: [
                row(title("Search file contents", "In memory on this Mac. File names stay searchable."), contentSearch),
                row(label("Default view"), grouping),
                row(title("Date range", "Running sessions always appear."), days)
            ]),
            section("Open sessions", rows: [
                row(title("Default terminal", "Running sessions stay in their terminal."), terminalChoice),
                row(setupHint, setupLink)
            ])
        ])

        let info = PlainButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "About folder cleanup")!,
                               target: self, action: #selector(cleanupHelp))
        info.toolTip = "About empty folder cleanup"
        info.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let cleanupLabel = NSStackView(views: [label("Clean up empty folders"), info])
        cleanupLabel.spacing = 4
        let background = NSStackView(views: [resetBackground, terminalBackground])
        pages[.sessions] = page([
            section("Folders", rows: [
                row(column([label("New session folder"), folder, folderHint]), choose),
                row(column([label("Topics folder"), topicsPath]), topicsFolder),
                row(cleanupLabel, cleanup)
            ]),
            section("Internal terminal", rows: [
                row(label("Background"), background),
                row(label("Input prompt"), NSStackView(views: [plainSample, promptSample, terminalPrompt])),
                row(label("Codex transcript"), codexTranscript)
            ]),
            caption("Colors and prompts update immediately. Transcript changes apply the next time you open a Codex session.")
        ])

        pages[.unicorn] = page([
            section("Floating unicorn", compact: true, rows: [
                row(title("Show unicorn", "Click to toggle Search. Drag to move."), terminalPopups),
                row(label("Icon size"), iconSize),
                row(label("Show on every desktop"), allSpaces)
            ]),
            section("Notifications", compact: true, rows: [
                row(label("Needs attention"), notifyAttention),
                row(label("Finished working"), notifyCompletion),
                row(label("Small update bubble"), notificationBubble),
                row(label("Wiggle for updates"), notificationWiggle),
                row(label("Play notification sound"), notificationSound)
            ]),
            notificationHint
        ])

        let newChoice = NSStackView(views: [newProvider, newProviderValue])
        for status in [claudeStatus, codexStatus] {
            status.help.target = self
            status.help.action = #selector(providerHelp(_:))
        }
        let cliLeading = NSStackView(views: [cliIcon, column([cliTitle, cliDetail])])
        cliLeading.spacing = 9
        pages[.providers] = page([
            section("Session providers", rows: [
                row(claudeToggle, claudeStatus),
                row(codexToggle, codexStatus),
                row(title("New sessions", "Used by New session and ccs --new."), newChoice),
                row(title("Use shell variables for MCP", "New sessions use your personal MCP settings."),
                    NSStackView(views: [extraNames, mcpShellVariables]))
            ]),
            caption("Enable at least one provider. After installing a command or changing your shell PATH, restart CCS to check again."),
            section("Command-line tool", rows: [row(cliLeading, cliAction)]),
            caption("The optional ccs command opens the session picker in Terminal. It uses the same history and settings as the app.")
        ])
    }

    private func installLayout() {
        let version = caption("CCS " + Product.displayVersion)
        let help = PlainButton(title: "Help", target: self, action: #selector(openHelp))
        help.font = .systemFont(ofSize: 12)
        help.restingTint = .controlAccentColor
        help.toolTip = "Open CCS help"
        let footer = row(NSStackView(views: [version, caption("·   Changes save automatically")]), help)
        let line = NSBox()
        line.boxType = .separator
        let root = NSView(frame: NSRect(origin: .zero, size: Self.preferredSize))
        window.contentView = root
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        for view in [scroll, line, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            footer.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -5),
            footer.heightAnchor.constraint(equalToConstant: 27),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])
    }

    @objc private func setContentSearch() {
        UserDefaults.standard.set(contentSearch.state == .on, forKey: "CCS.searchFileContents")
        onContentSearchChange?()
    }

    func installAsk(_ content: NSView) {
        content.heightAnchor.constraint(equalToConstant: 396).isActive = true
        pages[.ask] = page([content])
    }

    func select(_ category: Page) {
        guard let stack = pages[category], stack.superview == nil else { return }
        popover?.close()
        if shortcut.recording { shortcut.cancelRecording() }
        if terminalBackground.isActive {
            terminalBackground.deactivate()
            NSColorPanel.shared.orderOut(nil)
        }
        window.makeFirstResponder(nil)
        document.subviews.forEach { $0.removeFromSuperview() }
        selectedPage = category
        window.toolbar?.selectedItemIdentifier = category.identifier
        document.setAccessibilityLabel(category.title + " settings")
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16)
        ])
        window.contentView?.layoutSubtreeIfNeeded()
        document.scroll(.zero)
        let first: NSView
        switch category {
        case .picker: first = shortcut
        case .ask: first = stack
        case .sessions: first = choose.isEnabled ? choose : topicsFolder
        case .unicorn: first = terminalPopups
        case .providers: first = claudeToggle.isEnabled ? claudeToggle : codexToggle
        }
        window.initialFirstResponder = first
        window.recalculateKeyViewLoop()
        if window.isKeyWindow { window.makeFirstResponder(first) }
    }

    @objc private func showProviders() { select(.providers) }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13)
        return field
    }
    private func caption(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    private func title(_ text: String, _ detail: String) -> NSStackView {
        column([label(text), caption(detail)])
    }
    private func column(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }
    private func page(_ views: [NSView]) -> NSStackView {
        let stack = column(views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.spacing = 16
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }
    private func row(_ leading: NSView, _ trailing: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [leading, spacer, trailing])
        row.spacing = 8
        row.alignment = .centerY
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        return row
    }
    private func section(_ title: String, compact: Bool = false, rows: [NSView]) -> NSView {
        let heading = label(title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let card = SettingsCard(), contents = column([])
        contents.spacing = compact ? 2 : 5
        let padding: CGFloat = compact ? 7 : 9
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                contents.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: contents.widthAnchor).isActive = true
            }
            contents.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: contents.widthAnchor).isActive = true
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: compact ? 24 : 27).isActive = true
        }
        contents.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(contents)
        NSLayoutConstraint.activate([
            contents.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            contents.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -13),
            contents.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
            contents.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding)
        ])
        let section = column([heading, card])
        section.spacing = 6
        card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    func show() {
        refreshInstallation(); refreshEnvironment()
        if !window.isVisible, let screen = window.screen ?? NSScreen.main {
            let available = window.contentRect(forFrameRect: screen.visibleFrame.insetBy(dx: 8, dy: 8))
            window.setContentSize(NSSize(width: min(Self.preferredSize.width, available.width),
                                         height: min(Self.preferredSize.height, available.height)))
            window.center()
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func apply(_ value: Settings) {
        let backgroundChanged = settings.terminalBackground != value.terminalBackground
        let shortcutChanged = settings.hotkeyCode != value.hotkeyCode || settings.hotkeyModifiers != value.hotkeyModifiers
        settings = value
        if shortcutChanged { shortcut.cancelRecording() }
        if !shortcut.recording { shortcut.title = value.hotkeyLabel; shortcut.savedTitle = value.hotkeyLabel }
        terminalChoice.removeAllItems()
        terminalChoice.addItem(withTitle: "CCS (internal)")
        for adapter in terminals.installed {
            terminalChoice.addItem(withTitle: adapter.name)
            terminalChoice.lastItem?.representedObject = adapter.bundleID
        }
        if let preferred = value.defaultTerminalID {
            if terminalChoice.itemArray.allSatisfy({ ($0.representedObject as? String) != preferred }) {
                terminalChoice.addItem(withTitle: "Unavailable (\(preferred))")
                terminalChoice.lastItem?.representedObject = preferred
            }
            terminalChoice.selectItem(at: terminalChoice.indexOfItem(withRepresentedObject: preferred))
        }
        days.selectItem(at: dateWindows.firstIndex(of: value.defaultDays) ?? 2)
        grouping.selectedSegment = value.folders ? 1 : 0
        newProvider.removeAllItems(); newProvider.addItems(withTitles: value.enabledProviders.map(\.title))
        newProvider.selectItem(at: value.enabledProviders.firstIndex(of: value.newProvider) ?? 0)
        newProvider.isEnabled = value.enabledProviders.count > 1
        newProvider.isHidden = value.enabledProviders.count == 1
        newProviderValue.isHidden = value.enabledProviders.count > 1
        newProviderValue.stringValue = value.newProvider.title
        mcpShellVariables.state = value.mcpShellVariables ? .on : .off
        extraNames.isEnabled = value.mcpShellVariables
        newProvider.toolTip = "Used by New session and ccs --new. Shift-Return uses the selected session’s provider."
        updateProviders()
        cleanup.state = value.cleanup ? .on : .off
        let custom = NSColor(terminalHex: value.terminalBackground)
        if !terminalBackground.isActive || backgroundChanged {
            terminalBackground.color = custom ?? ReportEmbeddedTerminal.defaultBackground
        }
        resetBackground.isEnabled = custom != nil
        codexTranscript.selectedSegment = CodexTranscript.allCases.firstIndex(of: value.codexTranscript)!
        terminalPrompt.selectedSegment = TerminalPromptStyle.allCases.firstIndex(of: value.terminalPrompt)!
        promptSample.style = value.terminalPrompt
        promptSample.isHidden = value.terminalPrompt == .plain
        plainSample.isHidden = !promptSample.isHidden
        terminalPopups.state = value.terminalPopups ? .on : .off
        iconSize.selectedSegment = UnicornSize.allCases.firstIndex(of: value.unicornSize)!
        iconSize.isEnabled = value.terminalPopups
        allSpaces.state = value.unicornAllSpaces ? .on : .off
        notifyAttention.state = value.notifyAttention ? .on : .off
        notifyCompletion.state = value.notifyCompletion ? .on : .off
        notificationBubble.state = value.notificationBubble ? .on : .off
        notificationSound.state = value.notificationSound ? .on : .off
        notificationWiggle.state = value.notificationWiggle ? .on : .off
        for control in [allSpaces, notifyAttention, notifyCompletion] { control.isEnabled = value.terminalPopups }
        for control in [notificationBubble, notificationWiggle, notificationSound] { control.isEnabled = value.terminalPopups && (value.notifyAttention || value.notifyCompletion) }
        if !value.terminalPopups {
            notificationHint.stringValue = "Turn on the floating unicorn to enable notifications."
        } else if !value.notifyAttention && !value.notifyCompletion {
            notificationHint.stringValue = "Choose Needs attention or Finished working to enable update alerts."
        } else {
            notificationHint.stringValue = "Open a session to clear its updates. Reduce Motion disables the wiggle."
        }
        refreshFolder()
    }

    private func updateProviders() {
        let enabled = settings.enabledProviders
        let preferred = settings.newProvider
        for (provider, toggle, status) in [(Provider.claude, claudeToggle, claudeStatus), (.codex, codexToggle, codexStatus)] {
            let installed = providerCommands?.contains(provider)
            status.configure(provider, installed: installed)
            toggle.state = enabled.contains(provider) ? .on : .off
            toggle.isEnabled = toggle.state == .off || enabled.count > 1
            toggle.toolTip = toggle.isEnabled ? "Show \(provider.title) sessions in CCS" : "Enable another provider before turning this one off."
        }
        if let providerCommands, !providerCommands.contains(preferred) {
            if let other = Provider.allCases.first(where: { providerCommands.contains($0) }) {
                setupHint.stringValue = "\(preferred.title) command missing. Choose \(other.title) or check setup."
            } else {
                setupHint.stringValue = "Install Claude Code or Codex to start a session."
            }
        } else {
            setupHint.stringValue = "New sessions use \(preferred.title)."
        }
    }

    @objc private func providerHelp(_ sender: NSButton) {
        let provider: Provider = sender === claudeStatus.help ? .claude : .codex
        let name = provider == .claude ? "Claude Code" : "Codex CLI"
        explain("Install \(name), then open Terminal and check that your shell can find the command.\n\ncommand -v \(provider.command)\n\nIf you see a path, run \(provider.command) to sign in, then restart CCS. If you see no path, add the command’s folder to your shell PATH.", from: sender)
    }
    @objc private func changeTranscript() {
        var value = settings
        value.codexTranscript = CodexTranscript.allCases[codexTranscript.selectedSegment]
        do { try onSave?(value) }
        catch { apply(settings); showError(error, window: window) }
    }
    @objc private func changePrompt() {
        var value = settings
        value.terminalPrompt = TerminalPromptStyle.allCases[terminalPrompt.selectedSegment]
        do { try onSave?(value) }
        catch { apply(settings); showError(error, window: window) }
    }
    @objc private func changeBackground(_ sender: NSControl) {
        var value = settings
        let selected = sender === resetBackground ? nil : terminalBackground.color.terminalHex
        if settings.terminalBackground == nil,
           selected == ReportEmbeddedTerminal.defaultBackground.terminalHex { return }
        value.terminalBackground = selected
        guard value != settings else { return }
        do { try onSave?(value) }
        catch { terminalBackground.deactivate(); apply(settings); showError(error, window: window) }
    }
    @objc private func changeTerminal() {
        let old = settings
        settings.defaultTerminalID = terminalChoice.selectedItem?.representedObject as? String
        do { try onSave?(settings) }
        catch { apply(old); showError(error, window: window) }
    }
    @objc private func changeNewProvider() {
        let old = settings
        settings.newProvider = settings.enabledProviders[max(0, newProvider.indexOfSelectedItem)]
        do { try onSave?(settings) }
        catch { apply(old); showError(error, window: window) }
    }
    @objc private func changeMCPShellVariables() {
        let old = settings
        settings.mcpShellVariables = mcpShellVariables.state == .on
        extraNames.isEnabled = settings.mcpShellVariables
        do { try onSave?(settings) }
        catch { apply(old); showError(error, window: window) }
    }
    private final class MCPNamesSheet: NSPanel {
        let claude = NSTextField(), codex = NSTextField()
        let status = NSTextField(wrappingLabelWithString: "These names apply to all new sessions for each provider.")
        var cancelled = false
    }

    @objc private func editMCPNames() {
        guard settings.mcpShellVariables, window.attachedSheet == nil else { return }
        let sheet = MCPNamesSheet(contentRect: NSRect(x: 0, y: 0, width: 430, height: 224),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        guard let content = sheet.contentView else { return }
        sheet.title = "Extra MCP variables"
        func input(_ provider: Provider, _ field: NSTextField) -> NSView {
            field.stringValue = settings.extraMCPVariables?[provider.rawValue]?.joined(separator: ", ") ?? ""
            field.setAccessibilityLabel(provider.title + " variable names")
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            let name = label(provider.title)
            name.widthAnchor.constraint(equalToConstant: 55).isActive = true
            return NSStackView(views: [name, field])
        }
        let help = NSTextField(wrappingLabelWithString: "For project or plugin tools, enter variable names separated by commas or spaces. Never paste tokens.")
        sheet.status.textColor = .secondaryLabelColor
        sheet.status.font = .systemFont(ofSize: 12)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelMCPNames(_:)))
        let save = NSButton(title: "Save", target: self, action: #selector(saveMCPNames(_:)))
        for button in [cancel, save] {
            button.bezelStyle = .push
            button.controlSize = .small
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        }
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, save])
        let form = column([help, input(.claude, sheet.claude), input(.codex, sheet.codex), sheet.status, buttons])
        form.spacing = 10
        form.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            form.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        for view in form.arrangedSubviews { view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true }
        sheet.initialFirstResponder = sheet.claude
        window.beginSheet(sheet)
    }
    @objc private func cancelMCPNames(_ sender: NSButton) {
        guard let sheet = sender.window as? MCPNamesSheet else { return }
        sheet.cancelled = true
        window.endSheet(sheet)
    }
    @objc private func saveMCPNames(_ sender: NSButton) {
        guard let sheet = sender.window as? MCPNamesSheet else { return }
        let claude = sheet.claude.stringValue, codex = sheet.codex.stringValue
        let previous = settings.extraMCPVariables
        for control in [sender as NSControl, sheet.claude, sheet.codex] { control.isEnabled = false }
        sheet.status.textColor = .secondaryLabelColor
        sheet.status.stringValue = "Checking your shell…"
        engine.perform(background: true, { _, env in
            try MCPShellVariables.checkedExtras(claude: claude, codex: codex, previous: previous, in: env)
        }) { [weak self, weak sheet] result in
            guard let self, let sheet, !sheet.cancelled, self.window.attachedSheet === sheet else { return }
            for control in [sender as NSControl, sheet.claude, sheet.codex] { control.isEnabled = true }
            sheet.status.textColor = .systemRed
            switch result {
            case .failure(let error):
                sheet.status.stringValue = error.localizedDescription
            case .success(let names):
                var value = self.settings
                value.extraMCPVariables = names
                do {
                    try self.onSave?(value)
                    self.window.endSheet(sheet)
                } catch { sheet.status.stringValue = "Couldn’t save your settings. Try again." }
            }
        }
    }
    @objc private func changeEnabledProviders() {
        let old = settings
        settings.enabledProviders = [(Provider.claude, claudeToggle), (Provider.codex, codexToggle)].filter { $0.1.state == .on }.map(\.0)
        settings = settings.resolvingProviders(environment: environment)
        do { try onSave?(settings) }
        catch { apply(old); showError(error, window: window) }
    }
    private func refreshEnvironment() {
        engine.perform({ _, env in
            (env, Set(Provider.allCases.filter { $0.isInstalled(environment: env) }))
        }) { [weak self] result in
            guard let self, case .success(let (env, commands)) = result else { return }
            self.environment = env
            self.providerCommands = commands
            self.updateProviders()
            self.refreshFolder()
            self.refreshInstallation()
        }
    }
    private func refreshFolder() {
        let root = settings.topicsDirectory ?? CCSPaths.home + "/ccs-topics"
        topicsPath.stringValue = shortPath(root)
        topicsPath.toolTip = root
        topicsFolder.toolTip = root + " · Each folder directly inside this folder appears as a topic."
        let override = environment["CCS_NEW_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let path = CCSPaths.expand(override ?? settings.newDirectory)
        folder.stringValue = shortPath(path); folder.toolTip = path
        folderHint.stringValue = override == nil ? "" : "Set by CCS_NEW_DIR in your shell"
        folderHint.isHidden = override == nil; choose.isEnabled = override == nil
        choose.toolTip = override == nil ? "Choose where dated session folders are created" : "CCS_NEW_DIR in your shell sets this folder. Remove that override and restart CCS to choose a folder here."
        if override != nil { folderHint.toolTip = choose.toolTip }
    }
    func refreshInstallation() {
        let installation = CLIInstaller.status(source: AppInstallation.cli, environment: environment)
        installedCLI = installation.location; commandOnPath = installation.isOnPath
        cliIcon.image = NSImage(systemSymbolName: installedCLI == nil ? "terminal" : "checkmark.circle.fill", accessibilityDescription: installedCLI == nil ? "Not installed" : "Installed")
        cliIcon.contentTintColor = installedCLI == nil ? .secondaryLabelColor : .systemGreen
        cliTitle.stringValue = installedCLI == nil ? "Add the ccs command" : commandOnPath ? "ccs · Installed" : "ccs · Shell setup needed"
        cliDetail.stringValue = installedCLI == nil ? "Browse sessions by typing ccs in Terminal" : commandOnPath ? "Type ccs in Terminal to browse sessions" : "One step to enable ccs in Terminal"
        cliAction.title = installedCLI == nil ? "Install…" : commandOnPath ? "Copy ccs" : "Set up…"
        cliAction.toolTip = installedCLI == nil ? "Link the bundled command into ~/.local/bin" : commandOnPath ? "Copy ccs to the clipboard" : "Show how to enable the command in your shell"
    }
    @objc private func cliClicked() {
        if let installedCLI {
            guard commandOnPath else { showCLISetup(installedCLI); return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString("ccs", forType: .string)
            cliAction.title = "Copied"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshInstallation() }
        } else { installCLI() }
    }
    @objc private func changed() {
        let old = settings
        settings.defaultDays = dateWindows[max(0, days.indexOfSelectedItem)]; settings.folders = grouping.selectedSegment == 1; settings.cleanup = cleanup.state == .on
        settings.terminalPopups = terminalPopups.state == .on
        settings.unicornSize = UnicornSize.allCases[iconSize.selectedSegment]
        settings.unicornAllSpaces = allSpaces.state == .on
        settings.notifyAttention = notifyAttention.state == .on; settings.notifyCompletion = notifyCompletion.state == .on
        settings.notificationSound = notificationSound.state == .on
        settings.notificationBubble = notificationBubble.state == .on; settings.notificationWiggle = notificationWiggle.state == .on
        do { try onSave?(settings) }
        catch { apply(old); showError(error, window: window) }
    }
    @objc private func chooseTopicsFolder() { chooseFolder(topics: true) }
    @objc private func chooseDirectory() { chooseFolder(topics: false) }
    private func chooseFolder(topics: Bool) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: topics ? (settings.topicsDirectory ?? CCSPaths.home + "/ccs-topics") : CCSPaths.expand(settings.newDirectory))
        if topics { panel.message = "Only the folders directly inside this folder appear as topics. Each includes sessions in its subfolders." }
         panel.prompt = "Choose folder"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let old = self.settings
            if topics { self.settings.topicsDirectory = url.path } else { self.settings.newDirectory = shortPath(url.path) }
            do { try self.onSave?(self.settings); self.refreshFolder() }
            catch { self.settings = old; showError(error, window: self.window) }
        }
    }
    @objc private func changeLogin() {
        let enable = login.state == .on; login.isEnabled = false
        Task { @MainActor in
            defer { login.isEnabled = true }
            do {
                if enable { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
                login.toolTip = SMAppService.mainApp.status == .requiresApproval ? "Approve CCS in System Settings → General → Login Items" : nil
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch { login.state = SMAppService.mainApp.status == .enabled ? .on : .off; showError(error, window: window) }
        }
    }
    @objc func installCLI() {
        do {
            _ = try CLIInstaller.install(source: AppInstallation.cli)
            refreshInstallation()
            if !commandOnPath, let installedCLI { showCLISetup(installedCLI) }
        } catch { showError(error, window: window) }
    }
    private func showCLISetup(_ command: URL) {
        let directory = shellQuote(command.deletingLastPathComponent().path)
        let shell = URL(fileURLWithPath: environment["SHELL"] ?? "/bin/zsh").lastPathComponent
        let file = shell == "bash" ? "~/.bash_profile" : shell == "fish" ? "~/.config/fish/config.fish" : "~/.zshrc"
        let line = shell == "fish" ? "fish_add_path \(directory)" : "export PATH=\(directory):\"$PATH\""
        explain("Your shell is not using this copy of ccs yet. Add this line to \(file), then open a new Terminal window:\n\n\(line)\n\nType ccs to browse sessions, or ccs --gui to open the popup. You can select and copy the setup line above.", from: cliAction)
    }
    @objc private func cleanupHelp(_ sender: NSButton) {
        explain("Checks empty dated folders after a session exits and abandoned folders after five minutes. Keeps folders with files, saved sessions, or processes found using them. Cleanup is best effort; turn it off to retain every session folder.", from: sender)
    }
    private func explain(_ text: String, from view: NSView) {
        popover?.close()
        view.scrollToVisible(view.bounds)
        let label = NSTextField(wrappingLabelWithString: text); label.font = .systemFont(ofSize: 12); label.preferredMaxLayoutWidth = 280
        label.isSelectable = true
        label.translatesAutoresizingMaskIntoConstraints = false
        let controller = NSViewController(); controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 308, height: 150)); controller.view.addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 14), label.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -14), label.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 12), label.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor, constant: -12), label.widthAnchor.constraint(equalToConstant: 280)])
        controller.view.setFrameSize(NSSize(width: 308, height: label.fittingSize.height + 24))
        let popover = NSPopover(); popover.contentViewController = controller; popover.behavior = .transient; self.popover = popover
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }
    @objc private func openHelp() { NSWorkspace.shared.open(Product.website) }
}

private final class ProviderStatus: NSStackView {
    let help = PlainButton(title: "Setup help", target: nil, action: nil)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        alignment = .centerY
        spacing = 5
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: 11, weight: .medium)
        help.restingTint = .controlAccentColor
        addArrangedSubview(icon)
        addArrangedSubview(label)
        addArrangedSubview(help)
        setCustomSpacing(12, after: label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ provider: Provider, installed: Bool?) {
        help.isHidden = installed != false
        help.setAccessibilityLabel("Setup help for " + provider.title)
        icon.isHidden = installed == nil
        icon.image = NSImage(systemSymbolName: installed == true ? "checkmark.circle.fill" : "exclamationmark.triangle",
                             accessibilityDescription: nil)
        icon.contentTintColor = installed == true ? .systemGreen : .systemOrange
        label.stringValue = installed == nil ? "Checking…" : installed == true ? "Command found" : "Command missing"
        label.setAccessibilityLabel(provider.title + " · " + label.stringValue)
    }
}

private final class TerminalColorWell: NSColorWell {
    private let footer = NSView(frame: NSRect(x: 0, y: 0, width: 252, height: 40))

    override init(frame: NSRect) {
        super.init(frame: frame)
        footer.autoresizingMask = [.width]
        let note = NSTextField(labelWithString: "Changes save automatically")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let done = NSButton(title: "Done", target: self, action: #selector(finishPicking))
        done.bezelStyle = .rounded
        for control in [note, done] {
            control.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(control)
        }
        NSLayoutConstraint.activate([
            note.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            note.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -8),
            done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
            done.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func activate(_ exclusive: Bool) {
        super.activate(exclusive)
        if isActive { NSColorPanel.shared.accessoryView = footer }
    }

    override func deactivate() {
        if NSColorPanel.shared.accessoryView === footer { NSColorPanel.shared.accessoryView = nil }
        super.deactivate()
    }

    @objc private func finishPicking() {
        let panel = NSColorPanel.shared
        guard panel.makeFirstResponder(nil) else { return }
        // The panel can update the swatch before sending the well's action.
        color = panel.color
        sendAction(action, to: target)
        panel.performClose(nil)
    }
}

private final class SettingsCard: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.cornerRadius = 9; layer?.borderWidth = 0.5; layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
