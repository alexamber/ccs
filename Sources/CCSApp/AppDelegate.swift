import AppKit
import Carbon
import CCSCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let terminals = TerminalRegistry.system()
    let engine = Engine(), hotkey = HotKey()
    private let nextSessionKey = HotKey(id: 2), previousSessionKey = HotKey(id: 3)
    var settings = Settings.load()
    var popup: Popup!, preferences: Preferences!, status: NSStatusItem!
    var showObserver: NSObjectProtocol?
    var settingsObserver: NSObjectProtocol?
    var dismissal: TransientUIDismissal?
    private let terminalPopup = TerminalSessionPopup()
    private lazy var reportDesks: ReportDeskRegistry = ReportDeskRegistry { [unowned self] in self.makeWorkspace() }
    private func makeWorkspace() -> ReportDesk {
        let desk = ReportDesk(engine: self.engine)
        desk.applySettings(self.settings)
        desk.onProviderSetup = { [weak self] in self?.showProviderSettings() }
        desk.onSaveSettings = { [weak self] settings in try self?.updateSettings(settings) }
        desk.onTopicChange = { [weak self, weak desk] session, catalog in
            self?.popup.topicChanged(session, catalog: catalog)
            self?.terminalPopup.reflectTopic(session, catalog: catalog)
            if let current = self?.reportDesks.desk, current !== desk { current.reflectTopics(catalog, changed: session) }
        }
        return desk
    }
    private let sessionOverview = SessionOverview()
    private lazy var browserReports = BrowserReportPopover(engine: engine)
    private lazy var activity = SessionActivityCoordinator(load: { [weak self] providers, done in
        self?.engine.loadTerminalActivity(enabledProviders: providers, completion: done)
    }, loadEmbedded: { [weak self] providers, done in
        self?.engine.loadEmbeddedActivity(enabledProviders: providers, completion: done)
    }, remember: { [weak self] in self?.engine.rememberActivity($0) })
    private let codexEvents = CodexActivityListener()
    private var claudeEvents: NSObjectProtocol?
    private var eventConfiguration = 0
    private var eventSettings: String?
    private var lastClaudeEvent = [String: Double]()
    private var terminalMonitor: TerminalSessionMonitor?
    var cliMenuItem: NSMenuItem?
    var newMenuItem: NSMenuItem?
    private let statusMenu = NSMenu()
    private weak var statusMenuOrigin: NSWindow?
    private var updates: AppUpdates?
    static func setWorkspacePresentation(_ open: Bool) {
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        // A focused accessory keeps the previous app's menus during promotion.
        // Yield that focus before the first workspace takes over the menu bar.
        let yieldFocus = open && NSApp.isActive
        if yieldFocus { NSApp.hide(nil) }
        NSApp.setActivationPolicy(policy)
        if yieldFocus { NSApp.unhideWithoutActivation() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        reportDesks.onWorkspacePresenceChange = Self.setWorkspacePresentation
        reportDesks.sessions.history = WorkspaceSessionHistory(defaults: .standard)
        reportDesks.sessions.reviewRecovery = ReviewNoteRecovery()
        reportDesks.sessions.draftRecovery = PromptDraftRecovery()
        popup = Popup(engine: engine, settings: settings)
        let embeddedDrafts = { [weak self] in self?.reportDesks.sessions.draftKeys ?? [] }
        popup.embeddedDrafts = embeddedDrafts
        sessionOverview.embeddedDrafts = embeddedDrafts
        reportDesks.sessions.onTerminalNotice = { [weak self] target, message in
            self?.activity.terminalNotice(target, message: message)
        }
        engine.embeddedTargets = { [weak self] in self?.reportDesks.sessions.running.map(\.target) ?? [] }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceChanged), name: ReportSessionStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceFocusChanged), name: NSWindow.didBecomeMainNotification, object: nil)
        popup.onFocus = { [weak self] session in
            guard let self else { return false }
            if self.reportDesks.focusEmbedded(sessionKey: session.key) { return true }
            if let target = self.popup.target(for: session.key) {
                self.focus(target, sessions: self.popup.sessions)
                return true
            }
            return false
        }
        popup.onOpenWorkspace = { [weak self] request, screen in
            self?.reportDesks.openFromPicker(request, screen: screen)
        }
        let browser = popup.artifactBrowser
        browser.onOpenReport = { [weak self, weak browser] file, nearby in
            guard let self, let browser else { return false }
            let origin = self.popup.selected
            return self.reportDesks.open(file.url, nearby: nearby.map(\.url), sharedFolder: browser.folder,
                                        origin: browser.folder != nil && origin?.cwd == browser.folder ? origin?.key : nil,
                                        screen: browser.window?.screen)
        }
        terminalPopup.artifactBrowser.onOpenReport = { [weak self] file, nearby in
            guard let self else { return false }
            let browser = self.terminalPopup.artifactBrowser
            let origin = self.terminalPopup.displayedSession?.key
            return self.reportDesks.open(file.url, nearby: nearby.map(\.url), sharedFolder: browser.folder,
                                         origin: origin, screen: browser.window?.screen)
        }
        engine.perform(background: true, { _, env in try TopicSkill.install(environment: env) }) {
            if case .failure(let error) = $0 { NSLog("CCS topic skill: %@", error.localizedDescription) }
        }
        engine.perform(background: true, { service, _ in
            for key in try service.topicLibrary.load().pendingKeys { try service.scheduleTopicFiling(key) }
        }) { if case .failure(let error) = $0 { NSLog("CCS topic recovery: %@", error.localizedDescription) } }
        terminalPopup.filing.engine = engine
        terminalPopup.filing.onBrowse = { [weak self] topic in
            guard let self else { return }
            self.terminalPopup.collapse(restoreFocus: false); self.popup.show(); self.popup.openTopic(topic)
        }
        terminalPopup.filing.onChange = { [weak self] session, catalog in
            self?.terminalPopup.reflectTopic(session, catalog: catalog)
            self?.popup.topicChanged(session, catalog: catalog)
            self?.reportDesks.desk?.reflectTopics(catalog, changed: session)
        }
        popup.onTopicChange = { [weak self] session, catalog in
            self?.terminalPopup.reflectTopic(session, catalog: catalog)
            self?.reportDesks.desk?.reflectTopics(catalog, changed: session)
        }
        terminalPopup.onUnresolvedSession = { [weak self] in
            guard let self, self.terminals.supported(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) != nil else { return }
            self.popup.show()
        }
        terminalPopup.onFocusSession = { [weak self] session, tab in
            if self?.reportDesks.focusEmbedded(sessionKey: session.key) == true { return }
            self?.engine.perform({ service, _ in
                let candidates = try service.collect(days: 0, provider: .all)
                try service.focusTerminalTarget(TerminalSwitchTarget(session: session, tab: tab), sessions: candidates)
            }) { if case .failure(let error) = $0 { showError(error) } }
        }
        terminalPopup.onBrowseFiles = { [weak self] session in self?.popup.showFiles(for: session) }
        terminalPopup.onShowSessions = { [weak self] anchor in self?.showSessionOverview(anchor: anchor) }
        terminalPopup.onQuickFocus = { [weak self] in
            guard let self else { return }
            if !self.sessionOverview.isShown { self.terminalPopup.showSessions() }
            self.sessionOverview.openFirst()
        }
        terminalPopup.onChromeReport = { [weak self] anchor in
            guard let self else { return }
            if self.browserReports.isActive { self.browserReports.close(); return }
            self.sessionOverview.close()
            self.browserReports.show(anchor: anchor, recent: self.activity.recentSnapshot)
        }
        browserReports.onIndicator = { [weak self] in self?.terminalPopup.setBrowserLookupIndicator($0) }
        browserReports.onClose = { [weak self] in self?.terminalPopup.sessionOverviewClosed() }
        browserReports.onSelect = { [weak self] match, sessions in
            guard let self else { return }
            if self.reportDesks.focusEmbedded(sessionKey: match.session.key) { return }
            if let target = match.target { self.focus(target, sessions: sessions) }
            else if self.settings.defaultTerminalID == nil { _ = self.reportDesks.openSession(match.session, screen: NSScreen.main) }
            else { self.popup.resumeFromReport(match.session) }
        }
        terminalPopup.onLauncherMove = { [weak self] in self?.sessionOverview.close(); self?.browserReports.close() }
        terminalPopup.onNotificationOpen = { [weak self] target in
            guard let self else { return }
            self.focus(target, sessions: self.activity.targets.compactMap(\.session))
        }
        terminalPopup.onNotificationHover = { [weak self] value in self?.activity.hovered = value }
        activity.canPresent = { [weak self] in self?.terminalPopup.canShowNotification == true }
        activity.onShow = { [weak self] update in
            guard let self else { return }
            self.terminalPopup.notify(update, bubble: self.settings.notificationBubble, wiggle: self.settings.notificationWiggle, sound: self.settings.notificationSound)
        }
        activity.onHide = { [weak self] in self?.terminalPopup.speech.hide() }
        activity.onUnreadChange = { [weak self] in self?.terminalPopup.setUpdateCount($0) }
        activity.onEmbeddedSnapshot = { [weak self] snapshot in
            self?.reportDesks.sessions.reflectEmbedded(snapshot)
        }
        activity.onSnapshot = { [weak self] snapshot, finished in
            guard let self else { return }
            self.reportDesks.sessions.reflect(snapshot, finished: finished)
            self.popup.updateFinished(finished)
            guard self.sessionOverview.isShown else { return }
            self.sessionOverview.supply(snapshot, finished: finished, generation: self.sessionOverview.generation)
        }
        claudeEvents = DistributedNotificationCenter.default().addObserver(forName: ClaudeActivityHook.notification, object: nil, queue: .main) { [weak self] note in
            self?.receiveClaudeEvent(note.userInfo)
        }
        sessionOverview.onSelect = { [weak self] target, sessions in self?.focus(target, sessions: sessions) }
        sessionOverview.onBrowse = { [weak self] in self?.popup.show() }
        sessionOverview.onClose = { [weak self] in self?.terminalPopup.sessionOverviewClosed() }
        sessionOverview.onRefresh = { [weak self] in
            guard let self else { return }; self.refreshSessionOverview(generation: self.sessionOverview.generation, force: true)
        }
        popup.onSettings = { [weak self] in self?.showSettings() }
        popup.onProviderSetup = { [weak self] in self?.showProviderSettings() }
        preferences = Preferences(settings: settings, engine: engine, terminals: terminals)
        preferences.onSave = { [weak self] value in try self?.updateSettings(value) }
        let terminalQueue = DispatchQueue(label: "io.github.alexamber.ccs.terminal", qos: .utility)
        terminalMonitor = TerminalSessionMonitor(frontmost: { [weak self, terminals] in
            self?.reportDesks.focusedSession != nil || terminals.supported(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) != nil
        }, isCurrentTerminal: { [weak self] id in
            id == ReportRunningSession.hostID ? self?.reportDesks.focusedSession != nil : NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id
        }, readTab: { [weak self, terminals] completion in
            if let local = self?.reportDesks.focusedSession { completion(local.target.tab); return }
            let adapter = terminals.supported(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            terminalQueue.async {
                let tab = adapter?.frontTab()
                DispatchQueue.main.async { completion(tab) }
            }
        }, loadSession: { [weak self] tab, completion in
            guard let self else { completion(nil); return }
            if tab.terminalID == ReportRunningSession.hostID {
                completion(self.activity.targets.first { $0.key == tab.paneID }?.session ?? self.reportDesks.sessions.session(tab.paneID)?.target.session)
                return
            }
            self.engine.perform(background: true, { service, env in
                let enabled = Settings.load().resolvingProviders(environment: env).enabledProviders
                return (try service.session(inTerminalTab: tab, enabledProviders: enabled), try? service.topicLibrary.load())
            }) { result in
                guard case .success(let (session, catalog)) = result else { completion(nil); return }
                self.terminalPopup.cachedCatalog = catalog
                completion(session)
            }
        }, show: { [weak self] session, tab in
            self?.terminalPopup.show(session, tab: tab)
        },
           hide: { [weak self] reason in self?.terminalPopup.contextEnded(reason) })
        terminalMonitor?.onFocus = { [weak self] key in self?.activity.observe(key) }
        popup.onSave = { [weak self] value in try self?.updateSettings(value) }
        hotkey.onPress = { [weak self] in
            guard let self, !self.preferences.finishRecordingCurrentShortcut() else { return }
            self.presentSessionPicker(repeatedHotkey: true)
        }
        nextSessionKey.onPress = { [weak self] in self?.switchSession(step: 1) }
        previousSessionKey.onPress = { [weak self] in self?.switchSession(step: -1) }
        let appMenu = NSMenu()
        appMenu.addItem(item("About CCS", #selector(about)))
        updates = AppUpdates()
        updates?.addItems(to: appMenu)
        appMenu.addItem(item("Settings…", #selector(showSettings), key: ","))
        appMenu.addItem(.separator()); appMenu.addItem(item("Quit CCS", #selector(quit), key: "q"))
        Self.installMainMenu(appMenu: appMenu)
        let menu = statusMenu
        menu.delegate = self
        menu.addItem(item("Show Sessions", #selector(showPopup)))
        menu.addItem(item("Open Workspace", #selector(openWorkspace)))
        menu.addItem(item("New Session in Folder…", #selector(newWorkspaceSession)))
        newMenuItem = item("New Dated Session", #selector(newSession)); menu.addItem(newMenuItem!)
        menu.addItem(.separator()); menu.addItem(item("Settings…", #selector(showSettings)))
        cliMenuItem = item("Command-Line Tool…", #selector(installCLI)); menu.addItem(cliMenuItem!)
        menu.addItem(item("About CCS", #selector(about)))
        updates?.addItems(to: menu)
        if Product.donationURL != nil { menu.addItem(item("Buy me a coffee", #selector(tip))) }
        menu.addItem(.separator()); menu.addItem(item("Quit CCS", #selector(quit), key: "q"))
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = BrandIcon.image(template: true, size: min(27, NSStatusBar.system.thickness - 4))
        status.button?.image?.isTemplate = true; status.button?.toolTip = "CCS · Claude Code and Codex sessions"
        status.button?.target = self; status.button?.action = #selector(showStatusMenu)
        dismissal = TransientUIDismissal(popup: popup, menu: menu)
        showObserver = DistributedNotificationCenter.default().addObserver(forName: Product.showNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let raw = note.userInfo?["provider"] as? String, let filter = ProviderFilter(rawValue: raw) { self.popup.selectFilter(filter) }
            self.popup.show()
        }
        settingsObserver = DistributedNotificationCenter.default().addObserver(forName: Product.settingsNotification, object: nil, queue: .main) { [weak self] _ in
            do { try self?.updateSettings(Settings.load(), save: false) } catch { showError(error) }
        }
        do { try hotkey.register(code: settings.hotkeyCode, modifiers: settings.hotkeyModifiers) }
        catch { showError(error); showSettings() }
        do {
            try nextSessionKey.register(code: 48, modifiers: UInt32(optionKey))
            try previousSessionKey.register(code: 48, modifiers: UInt32(optionKey | shiftKey))
        } catch {
            nextSessionKey.unregister(); previousSessionKey.unregister()
            showError(CCSError.message("Option-Tab session switching is unavailable because another shortcut is using it."))
        }
        if let index = CommandLine.arguments.firstIndex(of: "--provider"), index + 1 < CommandLine.arguments.count,
           let filter = ProviderFilter(rawValue: CommandLine.arguments[index + 1]) { popup.selectFilter(filter) }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let login = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        engine.perform({ _, env in Settings.load().resolvingProviders(environment: env) }) { [weak self] result in
            guard let self else { return }
            do {
                let value = try result.get()
                // Defer the picker inventory until we know whether startup
                // is going straight to a report.
                try self.updateSettings(value, save: !value.needsProviderSetup, refreshHistory: false)
                try self.restoreWorkspace(arguments: CommandLine.arguments, login: login)
            } catch { showError(error) }
        }
    }

    private func restoreWorkspace(arguments args: [String], login: Bool) throws {
        let store = reportDesks.sessions
        var references = store.history?.sessions ?? []
        let explicit = args.firstIndex(of: "--resume-workspace")
        if let index = explicit {
            guard args.indices.contains(index + 1), let primary = WorkspaceSessionHistory.Reference(args[index + 1]) else {
                throw CCSError.message("A workspace resume requires the exact provider and conversation ID.")
            }
            references.insert(primary, at: 0)
            for i in args.indices where args[i] == "--restore-embedded-codex" && args.indices.contains(i + 1) {
                if let ref = WorkspaceSessionHistory.Reference("codex:" + args[i + 1]) { references.append(ref) }
            }
        }
        let report = args.firstIndex(of: "--open-report")
        let showLast = explicit != nil || (!login && report == nil && !args.contains("--provider"))
        store.restore(references, engine: engine, settings: settings) { [weak self] item in
            guard let self, showLast, !self.reportDesks.hasWorkspace, !self.popup.panel.isVisible else { return }
            if let item { _ = self.reportDesks.focusEmbedded(sessionKey: item.key, restoring: explicit == nil) }
            else { self.popup.show() }
        }
        if explicit != nil { return }
        if let index = report, args.indices.contains(index + 1),
           reportDesks.open(URL(fileURLWithPath: args[index + 1]), nearby: [], screen: NSScreen.main) {
            if args.contains("--new-workspace-session") { reportDesks.desk?.choose("new") }
            return
        }
        if !showLast {
            popup.refresh()
            if !login { popup.show() }
        }
    }

    static func installMainMenu(appMenu: NSMenu) {
        let main = NSMenu(), root = NSMenuItem(); root.submenu = appMenu; main.addItem(root)
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        let editRoot = NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""); editRoot.submenu = edit; main.addItem(editRoot)
        let workspace = NSMenu(title: "Workspace")
        for pane in WorkspacePane.allCases {
            workspace.addItem(withTitle: "Show " + pane.title, action: pane.action, keyEquivalent: pane.key)
        }
        workspace.addItem(.separator())
        workspace.addItem(withTitle: "Show Timeline", action: #selector(ReportDesk.toggleTimeline), keyEquivalent: "L")
        let topic = workspace.addItem(withTitle: "Manage Topic…", action: #selector(ReportDesk.manageCurrentTopic), keyEquivalent: "t")
        topic.keyEquivalentModifierMask = [.option, .command]
        workspace.addItem(.separator())
        workspace.addItem(withTitle: "Show Files", action: #selector(ReportDesk.toggleFiles), keyEquivalent: "E")
        workspace.addItem(withTitle: "Open File…", action: #selector(ReportDesk.browseArtifact), keyEquivalent: "o")
        workspace.addItem(withTitle: "Show HTML Source", action: #selector(ReportDesk.changeHTMLFormat), keyEquivalent: "")
        workspace.addItem(.separator())
        workspace.addItem(withTitle: "Add Comment to Selection", action: #selector(ReportDesk.addComment), keyEquivalent: "M")
        workspace.addItem(withTitle: "Review Comments", action: #selector(ReportDesk.reviewComments), keyEquivalent: "J")
        main.addItem(withTitle: "Workspace", action: nil, keyEquivalent: "").submenu = workspace
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "New Session", action: #selector(ReportDesk.newSessionHere), keyEquivalent: "t")
        windows.addItem(withTitle: "Reopen Closed Session", action: #selector(ReportDesk.reopenLastSession), keyEquivalent: "T")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Close Session or Workspace", action: #selector(ReportDesk.closeSessionOrWorkspace), keyEquivalent: "w")
        windows.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "W")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fullscreen = windows.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.control, .command]
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windows
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    private func updateSettings(_ value: Settings, save: Bool = true, refreshHistory: Bool = true) throws {
        let old = settings
        let shortcutChanged = old.hotkeyCode != value.hotkeyCode || old.hotkeyModifiers != value.hotkeyModifiers
        if shortcutChanged, value.hotkeyCode == 48, [UInt32(optionKey), UInt32(optionKey | shiftKey)].contains(value.hotkeyModifiers) {
            throw CCSError.message("Option-Tab and Option-Shift-Tab are reserved for switching active sessions. Choose another picker shortcut.")
        }
        do {
            if shortcutChanged { try hotkey.register(code: value.hotkeyCode, modifiers: value.hotkeyModifiers) }
            if save { try value.save() }
            reportDesks.sessions.backgroundColor = NSColor(terminalHex: value.terminalBackground)
            reportDesks.sessions.promptStyle = value.terminalPrompt
            reportDesks.desk?.applySettings(value)
            settings = value; popup.apply(value, refreshHistory: refreshHistory); preferences.apply(value)
            terminalMonitor?.configure(enabled: value.terminalPopups)
            terminalPopup.configureFloating(enabled: value.terminalPopups, allSpaces: value.unicornAllSpaces, size: value.unicornSize)
            let reset = old.enabledProviders != value.enabledProviders || old.terminalPopups != value.terminalPopups
            if reset { sessionOverview.close(); browserReports.reset(); popup.updateFinished([]) }
            activity.configure(value)
            configureActivityEvents()
        } catch {
            if shortcutChanged { try? hotkey.register(code: old.hotkeyCode, modifiers: old.hotkeyModifiers) }
            throw error
        }
    }
    private func configureActivityEvents() {
        let enabled = settings.terminalPopups
        let signature = "\(enabled):" + settings.enabledProviders.map(\.rawValue).joined(separator: ",")
        guard signature != eventSettings else { return }
        eventSettings = signature; eventConfiguration += 1
        let revision = eventConfiguration, providers = settings.enabledProviders
        codexEvents.stop()
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ccs").path
        engine.perform({ _, environment in
            try ClaudeActivityHook.configure(enabled: enabled && providers.contains(.claude), cli: cli, environment: environment)
            return environment
        }) { [weak self] result in
            guard let self, revision == self.eventConfiguration else { return }
            switch result {
            case .success(let environment):
                if enabled && providers.contains(.codex) {
                    self.codexEvents.start(environment: environment) { [weak self] session in self?.receiveEvent(session) }
                }
            case .failure(let error):
                self.eventSettings = nil
                showError(CCSError.message("Claude notification setup failed: \(error.localizedDescription) Status polling remains available."))
                // A Claude configuration problem must not disable Codex events.
                if enabled && providers.contains(.codex) {
                    self.engine.perform({ _, environment in environment }) { [weak self] value in
                        guard let self, revision == self.eventConfiguration, let environment = try? value.get() else { return }
                        self.codexEvents.start(environment: environment) { [weak self] session in self?.receiveEvent(session) }
                    }
                }
            }
        }
    }
    private func receiveEvent(_ session: Session) {
        activity.ingest(session, embedded: reportDesks.sessions.session(session.key)?.target)
    }
    private func receiveClaudeEvent(_ payload: [AnyHashable: Any]?) {
        guard settings.enabledProviders.contains(.claude),
              let id = payload?["id"] as? String, !id.isEmpty, id.count < 200,
              let status = payload?["status"] as? String, ["active", "idle", "error", "waiting_for_approval", "waiting_input"].contains(status),
              let stamp = payload?["time"] as? String, let time = Double(stamp), time.isFinite,
              abs(Date().timeIntervalSince1970 - time) < 60, time > (lastClaudeEvent[id] ?? 0),
              let eventID = payload?["eventID"] as? String, UUID(uuidString: eventID) != nil else { return }
        lastClaudeEvent[id] = time
        lastClaudeEvent = lastClaudeEvent.filter { Date().timeIntervalSince1970 - $0.value < 3600 }
        var session = activity.targets.compactMap(\.session).first { $0.provider == .claude && $0.id == id }
            ?? Session(id: id, cwd: payload?["cwd"] as? String ?? "", provider: .claude)
        session.status = status; session.mtime = time; session.activityTurn = nil
        if status == "idle" { session.activityTurn = SessionActivityTurn(id: eventID, status: "completed") }
        receiveEvent(session)
    }
    @objc private func workspaceFocusChanged() { terminalMonitor?.updateActivity() }
    @objc private func workspaceChanged(_ note: Notification) {
        guard note.object as? ReportSessionStore === reportDesks.sessions else { return }
        activity.syncEmbedded(Set(reportDesks.sessions.running.map(\.key)))
        terminalMonitor?.updateActivity()
        if settings.terminalPopups { activity.refresh(force: true) { _ in } }
        if popup.panel.isVisible { popup.refresh() }
    }
    private func focus(_ target: TerminalSwitchTarget, sessions: [Session]) {
        sessionOverview.close()
        if reportDesks.focusEmbedded(sessionKey: target.key) { return }
        guard target.tab.terminalID != ReportRunningSession.hostID else {
            showError(CCSError.message("This workspace session has ended.")); return
        }
        engine.perform({ service, _ in try service.focusTerminalTarget(target, sessions: sessions) }) { result in
            if case .failure(let error) = result { showError(error) }
        }
    }
    private func showSessionOverview(anchor: NSView) {
        if sessionOverview.isShown { sessionOverview.close(); return }
        let generation = openSessionOverview(anchor: anchor)
        refreshSessionOverview(generation: generation)
    }
    private func openSessionOverview(anchor: NSView) -> Int {
        browserReports.close()
        popup.hide(restoreFocus: false)
        return sessionOverview.show(anchor: anchor, cached: activity.recentSnapshot, finished: activity.finished)
    }
    private func refreshSessionOverview(generation: Int, force: Bool = false) {
        activity.refresh(force: force) { [weak self] result in
            guard let self, self.sessionOverview.generation == generation, self.sessionOverview.isShown else { return }
            switch result {
            case .success(let snapshot):
                self.sessionOverview.supply(snapshot, finished: self.activity.finished, generation: generation)
            case .failure(let error): self.sessionOverview.fail(error, generation: generation)
            }
        }
    }
    private func switchSession(step: Int) {
        guard !preferences.finishRecordingCurrentShortcut() else { return }
        if sessionOverview.isSwitching { sessionOverview.cycle(step); return }
        if sessionOverview.isShown {
            sessionOverview.beginSwitch(step: step, fromSelection: true)
            return
        }
        let localOrigin = reportDesks.focusedSession?.target.tab.tty
        let previous = NSWorkspace.shared.frontmostApplication
        let origin = terminals.supported(bundleID: previous?.bundleIdentifier)
        let anchor = terminalPopup.launcherOnActiveSpace
            ? terminalPopup.prepareSessionMenu() : status.button
        guard let anchor else { return }
        let generation = openSessionOverview(anchor: anchor)
        sessionOverview.beginSwitch(step: step, previous: previous)
        if let origin {
            engine.loadSwitchOrigin(terminalID: origin.bundleID) { [weak self] result in
                guard let menu = self?.sessionOverview, menu.isSwitching, menu.generation == generation else { return }
                switch result {
                case .success(let tty): menu.supplyOrigin(tty: tty, generation: generation)
                case .failure(let error): menu.endSwitch(); menu.fail(error, generation: generation)
                }
            }
        } else {
            sessionOverview.supplyOrigin(tty: localOrigin, generation: generation)
        }
        refreshSessionOverview(generation: generation)
    }
    func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; return item
    }
    private func presentSessionPicker(repeatedHotkey: Bool) {
        if NSApp.isActive, !popup.panel.isVisible, settings.defaultTerminalID == nil,
           reportDesks.presentSessionPicker(repeatedHotkey: repeatedHotkey) { return }
        popup.show(repeatedHotkey: repeatedHotkey)
    }

    @objc func showPopup() {
        guard let statusMenuOrigin, statusMenuOrigin === NSApp.keyWindow else { popup.show(); return }
        presentSessionPicker(repeatedHotkey: false)
    }

    @objc private func showStatusMenu() {
        guard let button = status.button else { return }
        // Opening the menu activates CCS. Only reuse a workspace that already
        // owned keyboard focus before that activation.
        statusMenuOrigin = NSApp.isActive && !popup.panel.isVisible ? NSApp.keyWindow : nil
        popup.hide(restoreFocus: false)
        // A menu opened by an inactive LSUIElement can keep tracking after an
        // outside click. Activate first, then begin native tracking next cycle.
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button else { return }
            self.statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 2), in: button)
        }
    }
    @objc private func openWorkspace() { reportDesks.openWorkspace(on: NSScreen.main) }

    @objc private func newWorkspaceSession() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = "Start session"; panel.message = "Choose the working folder for this session."
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] result in
            guard result == .OK, let directory = panel.url else { return }
            self?.reportDesks.newSession(in: directory, screen: NSScreen.main)
        }
    }
    @objc func newSession() { popup.newSession() }
    @objc func showSettings() { popup.hide(restoreFocus: false); preferences.show() }
    private func showProviderSettings() {
        showSettings()
        preferences.select(.providers)
    }
    @objc func installCLI() {
        showProviderSettings()
        if !preferences.isCLIInstalled { preferences.installCLI() }
    }
    func menuWillOpen(_ menu: NSMenu) {
        dismissal?.menuWillOpen()
        preferences.refreshInstallation()
        cliMenuItem?.title = preferences.isCLIInstalled ? "Command-Line Tool…" : "Install Command-Line Tool…"
        newMenuItem?.title = "New \(settings.newProvider.title) Session in Dated Folder"
    }
    func menuDidClose(_ menu: NSMenu) { dismissal?.menuDidClose() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if reportDesks.sessions.terminating { return .terminateLater }
        let count = reportDesks.sessions.running.count
        if count > 0 {
            let alert = NSAlert()
            alert.messageText = count == 1 ? "Quit CCS and close 1 embedded terminal?" : "Quit CCS and close \(count) embedded terminals?"
            alert.informativeText = "Work in these terminals may stop. CCS will reopen saved conversations next time. Some unfinished prompts may be lost. Complete single-line drafts may be saved locally."
            let reviews = reportDesks.sessions.running.map(\.notes).filter { !$0.notes.isEmpty }
            if !reviews.isEmpty {
                alert.informativeText += reviews.allSatisfy(\.isSavedLocally)
                    ? " Saved comments will reopen unchecked." : " Some review comments may be lost."
            }
            alert.addButton(withTitle: "Keep CCS Open")
            alert.addButton(withTitle: "Quit CCS")
            alert.buttons.last?.hasDestructiveAction = true
            sender.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let waiting = reportDesks.prepareForTermination { sender.reply(toApplicationShouldTerminate: true) }
        return waiting ? .terminateLater : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        reportDesks.sessions.stopAll()
        codexEvents.stop(); activity.stop()
        if let claudeEvents { DistributedNotificationCenter.default().removeObserver(claudeEvents) }
        dismissal?.stop()
        if let showObserver { DistributedNotificationCenter.default().removeObserver(showObserver) }
        if let settingsObserver { DistributedNotificationCenter.default().removeObserver(settingsObserver) }
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func tip() { if let url = Product.donationURL { NSWorkspace.shared.open(url) } }
    @objc func about() {
        popup.hide()
        let alert = NSAlert(); alert.messageText = "CCS \(Product.displayVersion)"
        alert.informativeText = "A quick way back to your Claude Code and Codex sessions.\n\nNative macOS popup and terminal picker. Session data stays on your Mac.\n\nMIT licensed · github.com/alexamber/ccs"
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Project Website")
        if Product.donationURL != nil { alert.addButton(withTitle: "Buy me a coffee") }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertSecondButtonReturn { NSWorkspace.shared.open(Product.website) }
        if response == .alertThirdButtonReturn { tip() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if reportDesks.hasWorkspace { reportDesks.openWorkspace(on: NSScreen.main) }
        else { popup.show() }
        return false
    }
}
