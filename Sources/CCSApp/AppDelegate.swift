@preconcurrency import CCSAskUni
import AppKit
import Carbon
import CCSCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let uni = UniController()
    private var uniNotice: NSPanel?
    private var uniNoticeRequest: UUID?
    private var uniNoticeSession: String?
    private var uniUnread = 0
    private var statusSummary = ""
    private var statusClicks = StatusItemClicks()
    private var quickFocusRequest = 0
    private var sessionUnread = 0
    private let terminals = TerminalRegistry.system()
    let engine = Engine(), hotkey = HotKey()
    private let askKey = HotKey(id: 4)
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
        desk.onAskResumeFailure = { [weak self] key in self?.uni.resumeFailed(sessionKey: key) }
        desk.onProviderSetup = { [weak self] in self?.showProviderSettings() }
        desk.onSaveSettings = { [weak self] settings in try self?.updateSettings(settings) }
        desk.onTopicChange = { [weak self, weak desk] session, catalog in
            self?.uni.refreshTopics()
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
    private let agentObserver = AgentObserver()
    private let codexEvents = CodexActivityListener()
    private var claudeEvents: NSObjectProtocol?
    private var eventConfiguration = 0
    private var eventSettings: String?
    private var lastClaudeEvent = [String: Double]()
    private var terminalMonitor: TerminalSessionMonitor?
    var cliMenuItem: NSMenuItem?
    var newMenuItem: NSMenuItem?
    private let statusMenu = PaletteMenu()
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
        reportDesks.sessions.onAskExit = { [weak self] key, status in
            self?.uni.sessionExited(key: key, status: status)
        }
        reportDesks.sessions.onAskUpdate = { [weak self] session, activity in
            guard let self, !self.settings.terminalPopups else { return }
            self.showSessionUpdate(session, activity: activity)
        }
        reportDesks.sessions.onTerminalNotice = { [weak self] target, message in
            self?.activity.terminalNotice(target, message: message)
        }
        engine.embeddedTargets = { [weak self] in self?.reportDesks.sessions.running.map(\.target) ?? [] }
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceChanged), name: ReportSessionStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(workspaceChanged), name: ReportSessionStore.clientExited, object: nil)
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
            self?.reportDesks.openFromPalette(request, screen: screen)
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
            self?.uni.refreshTopics()
            self?.terminalPopup.reflectTopic(session, catalog: catalog)
            self?.popup.topicChanged(session, catalog: catalog)
            self?.reportDesks.desk?.reflectTopics(catalog, changed: session)
        }
        popup.onTopicChange = { [weak self] session, catalog in
            self?.uni.refreshTopics()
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
        terminalPopup.onPalette = { [weak self] in self?.presentPalette() }
        terminalPopup.addPaletteCommands = { [weak self] menu in self?.addPaletteCommands(to: menu) }
        terminalPopup.onPaletteSettings = { [weak self] in
            self?.sessionOverview.close()
            self?.browserReports.close()
            self?.showSettings()
        }
        terminalPopup.onShowSessions = { [weak self] anchor in self?.showSessionOverview(anchor: anchor) }
        terminalPopup.onQuickFocus = { [weak self] in self?.focusFirstSession() }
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
        activity.onUnreadChange = { [weak self] count in
            guard let self else { return }
            self.sessionUnread = count
            self.terminalPopup.setUpdateCount(count + self.uniUnread)
        }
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
        preferences.installAsk(uni.settingsContent)
        preferences.onContentSearchChange = { [weak self] in self?.popup.resetContentSearch() }
        uni.onSettings = { [weak self] in
            self?.preferences.select(.ask)
            self?.showSettings()
        }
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
            self.presentPalette(.search)
        }
        askKey.onPress = { [weak self] in
            guard let self, !self.preferences.finishRecordingCurrentShortcut() else { return }
            self.presentPalette(.ask)
        }
        nextSessionKey.onPress = { [weak self] in self?.switchSession(step: 1) }
        previousSessionKey.onPress = { [weak self] in self?.switchSession(step: -1) }
        let appMenu = NSMenu()
        appMenu.addItem(item("About CCS", #selector(about)))
        updates = AppUpdates()
        updates?.addItems(to: appMenu)
        appMenu.addItem(item("Search CCS…", #selector(showPopup(_:))))
        appMenu.addItem(item("Ask…", #selector(showAsk(_:))))
        appMenu.addItem(item("Settings…", #selector(showSettings), key: ","))
        appMenu.addItem(.separator()); appMenu.addItem(item("Quit CCS", #selector(quit), key: "q"))
        Self.installMainMenu(appMenu: appMenu)
        let menu = statusMenu
        menu.delegate = self
        addPaletteCommands(to: menu)
        menu.addItem(.separator())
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
        status.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        popup.onAutoDismiss = { [weak self] in
            guard let self, let button = self.status.button, let window = button.window else { return }
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            let press = self.currentButtonPress()
            self.statusClicks.noteDismissal(at: press.point, in: frame, time: press.time,
                                            source: self.popup.previousApplication)
        }
        installUni()
        dismissal = TransientUIDismissal(popup: popup, menu: menu)
        showObserver = DistributedNotificationCenter.default().addObserver(forName: Product.showNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let filter = (note.userInfo?["provider"] as? String).flatMap(ProviderFilter.init(rawValue:))
            if let filter { self.popup.selectFilter(filter) }
            self.popup.show(browse: filter != nil)
        }
        settingsObserver = DistributedNotificationCenter.default().addObserver(forName: Product.settingsNotification, object: nil, queue: .main) { [weak self] _ in
            do { try self?.updateSettings(Settings.load(), save: false) } catch { showError(error) }
        }
        configureAskShortcut()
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
        engine.perform({ _, env in (Settings.load().resolvingProviders(environment: env), env) }) { [weak self] result in
            guard let self else { return }
            do {
                let (value, environment) = try result.get()
                self.uni.configure(value, environment: environment)
                // Defer the picker inventory until we know whether startup
                // is going straight to a report.
                try self.updateSettings(value, save: !value.needsProviderSetup, refreshHistory: false)
                try self.restoreWorkspace(arguments: CommandLine.arguments, login: login)
            } catch { showError(error) }
        }
    }

    @objc private func askUniArea() { uni.area() }
    @objc private func uniUpdates(_ sender: NSButton) {
        guard sender.window === uniNotice else { return }
        uniNotice?.orderOut(nil)
        if let key = uniNoticeSession { _ = reportDesks.focusEmbedded(sessionKey: key) }
        else if let id = uniNoticeRequest { uni.continueAsk(id) }
        else { uni.attention() }
    }

    private func installUni() {
        uni.configure(settings)
        uni.ownsSession = { [weak self] key in self?.reportDesks.sessions.session(key) != nil }
        uni.startSession = { [weak self] ask in
            guard let self else { throw CancellationError() }
            let session = try await self.reportDesks.sessions.startAsk(ask, engine: self.engine, settings: self.settings)
            self.checkSessionStartup(session)
            return session
        }
        uni.onContinue = { [weak self] session in
            self?.reportDesks.openSession(session, screen: NSScreen.main, continuingAsk: true) ?? false
        }
        uni.onLiveContinue = { [weak self] session in
            guard session.provider == .codex else { return false }
            // The provider is waiting on this turn. Attach to it directly and
            // let the terminal present the outstanding permission or question.
            var live = session
            if !live.isLive { live.status = "waiting" }
            return self?.reportDesks.openSession(live, screen: NSScreen.main, attachHere: true, continuingAsk: true) ?? false
        }
        uni.onOpen = { [weak self] session, document in
            guard let self else { return false }
            if let session { return self.reportDesks.openSession(session, screen: NSScreen.main) }
            if let document { return self.reportDesks.open(document, nearby: [], screen: NSScreen.main) }
            return false
        }
        uni.onStatus = { [weak self] failed, unread, running in
            self?.reportDesks.desk?.refreshActivity()
            guard let self, let button = self.status.button else { return }
            let suffix = failed > 0 ? " !\(failed)" : unread > 0 ? " •" : running > 0 ? " …" : ""
            self.status.length = suffix.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
            button.title = suffix
            button.imagePosition = suffix.isEmpty ? .imageOnly : .imageLeading
            let count = failed > 0 ? "\(failed) need attention" : unread > 0 ? "\(unread) unread" : running > 0 ? "\(running) running" : ""
            self.uniUnread = failed + unread
            self.terminalPopup.setUpdateCount(self.sessionUnread + self.uniUnread)
            self.statusSummary = count
            self.updateStatusHelp()
            if self.uniNoticeSession == nil, failed == 0 || self.uniNoticeRequest.map({ !self.uni.needsContinuation($0) }) == true {
                self.uniNotice?.orderOut(nil)
            }
        }
        uni.onAlert = { [weak self] in self?.showUniNotice() }
        uni.onContinuationAlert = { [weak self] id, provider in
            self?.showUniNotice(request: id, title: "Continue in \(provider)  ↗")
        }
        popup.install(uni)
    }

    private func updateStatusHelp() {
        let ask = popup.askShortcutAvailable ? "    Ask  ⌥⇧Space" : ""
        let activity = statusSummary.isEmpty ? "" : " · " + statusSummary
        status?.button?.toolTip = "Search  " + settings.hotkeyLabel + ask + activity
            + "\nClick again to close. Double-click for the first active session. Right-click for settings."
    }

    private func showSessionUpdate(_ session: Session, activity: SessionActivity) {
        guard reportDesks.focusedSession?.key != session.key,
              activity == .attention ? settings.notifyAttention : settings.notifyCompletion else { return }
        let title = session.provider.title + (activity == .attention ? " needs you" : " finished") + "  ↗"
        showUniNotice(session: session.key, title: title)
    }

    /// Provider trust and sign-in screens can precede the first activity
    /// event. Offer the exact terminal without interacting with its prompt.
    private func checkSessionStartup(_ session: Session) {
        guard settings.notifyAttention, let item = reportDesks.sessions.session(session.key) else { return }
        Task { @MainActor [weak self, weak item] in
            for delay in [650, 1_500, 3_000] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, let item, item.owner == nil, self.reportDesks.sessions.session(session.key) === item,
                      let terminal = item.terminal.terminal else { return }
                let screen = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
                if Self.startupNeedsAttention(screen) {
                    self.showSessionUpdate(session, activity: .attention)
                    return
                }
            }
        }
    }

    static func startupNeedsAttention(_ text: String) -> Bool {
        let line = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return ["trust this folder", "trust the contents", "trust this directory", "sign in with chatgpt",
                "select login method", "choose the text style", "trust this workspace"].contains(where: line.contains)
    }

    private func showUniNotice(request: UUID? = nil, session: String? = nil, title: String = "Ask Uni needs attention    ›") {
        guard let screen = status.button?.window?.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let box = NSPanel(contentRect: NSRect(x: area.maxX - 295, y: area.maxY - 61, width: 280, height: 46),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        box.level = .statusBar
        box.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        box.hidesOnDeactivate = false
        box.isReleasedWhenClosed = false
        box.isOpaque = false; box.backgroundColor = .clear
        let button = NSButton(title: title, target: self, action: #selector(uniUpdates(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .large
        if request != nil || session != nil {
            button.image = NSImage(systemSymbolName: "arrow.up.forward.app.fill", accessibilityDescription: "Ask Uni")
            button.imagePosition = .imageLeading
            button.contentTintColor = .systemPurple
        }
        box.contentView = button
        uniNotice?.orderOut(nil)
        uniNoticeRequest = request
        uniNoticeSession = session
        uniNotice = box; box.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak box] in box?.orderOut(nil) }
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
            if !login { popup.show(browse: args.contains("--provider")) }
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

    // Honor an existing custom search binding if it predates the new Ask key.
    private func configureAskShortcut() {
        let conflict = settings.hotkeyCode == UInt32(kVK_Space) && settings.hotkeyModifiers == UInt32(optionKey | shiftKey)
        let available: Bool
        if conflict { available = false }
        else {
            do {
                try askKey.register(code: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey))
                available = true
            } catch { available = false }
        }
        popup.askShortcutAvailable = available
        preferences.askShortcutAvailable = available
        uni.askShortcutAvailable = available
        updateStatusHelp()
    }

    private func updateSettings(_ value: Settings, save: Bool = true, refreshHistory: Bool = true) throws {
        let old = settings
        let shortcutChanged = old.hotkeyCode != value.hotkeyCode || old.hotkeyModifiers != value.hotkeyModifiers
        if shortcutChanged, value.hotkeyCode == UInt32(kVK_Space), value.hotkeyModifiers == UInt32(optionKey | shiftKey) {
            throw CCSError.message("Option-Shift-Space opens Ask. Choose a different search shortcut.")
        }
        if shortcutChanged, value.hotkeyCode == 48, [UInt32(optionKey), UInt32(optionKey | shiftKey)].contains(value.hotkeyModifiers) {
            throw CCSError.message("Option-Tab and Option-Shift-Tab are reserved for switching active sessions. Choose another picker shortcut.")
        }
        do {
            if shortcutChanged {
                hotkey.unregister()
                uni.configure(value)
                try hotkey.register(code: value.hotkeyCode, modifiers: value.hotkeyModifiers)
            }
            if save { try value.save() }
            reportDesks.sessions.backgroundColor = NSColor(terminalHex: value.terminalBackground)
            reportDesks.sessions.promptStyle = value.terminalPrompt
            reportDesks.desk?.applySettings(value)
            uni.configure(value)
            settings = value; popup.apply(value, refreshHistory: refreshHistory); preferences.apply(value)
            if shortcutChanged && !popup.askShortcutAvailable { configureAskShortcut() }
            else if shortcutChanged { updateStatusHelp() }
            terminalMonitor?.configure(enabled: value.terminalPopups)
            terminalPopup.configureFloating(enabled: value.terminalPopups, allSpaces: value.unicornAllSpaces, size: value.unicornSize)
            let reset = old.enabledProviders != value.enabledProviders || old.terminalPopups != value.terminalPopups
            if reset { sessionOverview.close(); browserReports.reset(); popup.updateFinished([]) }
            activity.configure(value)
            configureActivityEvents()
        } catch {
            if shortcutChanged {
                hotkey.unregister()
                uni.configure(old)
                try? hotkey.register(code: old.hotkeyCode, modifiers: old.hotkeyModifiers)
            }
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
        agentObserver.stop()
        if providers.contains(.codex) {
            engine.perform({ _, env in env }) { [weak self] value in
                guard let self, revision == self.eventConfiguration, let env = try? value.get() else { return }
                self.agentObserver.start(environment: env)
            }
        }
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
        if note.name == ReportSessionStore.clientExited {
            popup.terminalExited()
            return
        }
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
    private func focusFirstSession() {
        quickFocusRequest += 1
        let request = quickFocusRequest
        _ = dismissal?.consumeLauncherDismissal(restoreFocus: false)
        popup.hide(restoreFocus: false)
        browserReports.close()
        uniNotice?.orderOut(nil)
        if sessionOverview.isShown { sessionOverview.openFirst(); return }
        // Use the active list's ordering even when the floating icon is off.
        // Do not open an overview popover just to close it on the next frame.
        activity.refresh { [weak self] result in
            guard let self, self.quickFocusRequest == request, !self.popup.isPresentingPalette,
                  !self.sessionOverview.isShown else { return }
            guard case .success(let snapshot) = result,
                  let target = self.sessionOverview.firstActive(in: snapshot, finished: self.activity.finished) else {
                self.popup.show()
                return
            }
            self.focus(target, sessions: snapshot.context.targets.compactMap(\.session))
        }
    }

    private func switchSession(step: Int) {
        quickFocusRequest += 1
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
    private func addPaletteCommands(to menu: NSMenu) {
        func add(_ choice: UniWheel.Choice, _ title: String, _ action: Selector) {
            let command = item(title, action)
            command.identifier = choice.identifier
            menu.addItem(command)
        }
        add(.search, "Search CCS…", #selector(showPopup(_:)))
        add(.ask, "Ask…", #selector(showAsk(_:)))
        add(.look, "Capture Screen Area…", #selector(askUniArea))
    }

    private enum PaletteAction { case search, ask, launcher }
    private func presentPalette(_ action: PaletteAction = .launcher, menuSource: NSRunningApplication? = nil) {
        quickFocusRequest += 1
        sessionOverview.close()
        browserReports.close()
        uniNotice?.orderOut(nil)
        switch action {
        case .search: popup.invokeShortcut(at: hotkey.pressTime)
        case .ask:
            popup.invokeAsk(origin: menuSource?.localizedName, menuSource: menuSource)
        case .launcher:
            if dismissal?.consumeLauncherDismissal() != true { popup.invokePalette() }
        }
    }

    @objc private func showPopup(_ sender: NSMenuItem) {
        guard !popup.panel.isVisible, let menu = sender.menu as? PaletteMenu else { popup.show(); return }
        popup.invokeShortcut(from: menu.selectionSource, at: nil)
    }
    @objc private func showAsk(_ sender: NSMenuItem) {
        presentPalette(.ask, menuSource: (sender.menu as? PaletteMenu)?.selectionSource)
    }

    private func currentButtonPress() -> (point: NSPoint, time: TimeInterval) {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, let window = event.window {
            return (window.convertPoint(toScreen: event.locationInWindow), event.timestamp)
        }
        return (NSEvent.mouseLocation, ProcessInfo.processInfo.systemUptime)
    }

    @objc private func showStatusMenu() {
        guard let button = status.button else { return }
        let event = NSApp.currentEvent
        let context = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        // The menu bar can bypass the local event monitor. Only a dismissal
        // matched to this icon may consume its click.
        dismissal?.clearLauncherPress()
        let press = currentButtonPress()
        switch statusClicks.press(at: press.point, time: press.time, context: context) {
        case .firstSession: focusFirstSession(); return
        case .toggle: presentPalette(); return
        case .close(let previous):
            quickFocusRequest += 1
            if popup.isPresentingPalette { popup.hide() }
            else if NSApp.isActive, let previous, !previous.isTerminated { previous.activate(options: []) }
            return
        case .menu: quickFocusRequest += 1
        }
        let source = NSWorkspace.shared.frontmostApplication
        popup.hide(restoreFocus: false)
        // A menu opened by an inactive LSUIElement can keep tracking after an
        // outside click. Activate first, then begin native tracking next cycle.
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button else { return }
            self.statusMenu.selectionSource = source
            defer { self.statusMenu.selectionSource = nil }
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
        let asks = uni.runningAskCount
        if count > 0 || asks > 0 {
            popup.hide(restoreFocus: false)
            let alert = NSAlert()
            if count > 0 {
                alert.messageText = count == 1 ? "Quit CCS and close 1 embedded terminal?" : "Quit CCS and close \(count) embedded terminals?"
                alert.informativeText = "Work in these terminals may stop. CCS will reopen saved conversations next time. Some unfinished prompts may be lost. Complete single-line drafts may be saved locally."
            } else {
                alert.messageText = "Quit CCS while Uni is working?"
            }
            if asks > 0 {
                let pending = asks == 1 ? "1 running Ask" : "\(asks) running Asks"
                let separator = count > 0 ? "\n\n" : ""
                alert.informativeText += "\(separator)CCS will try to stop \(pending). A tool may already have taken action."
            }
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
        let quittingAsks = uni.cancelForTermination()
        let waiting = reportDesks.prepareForTermination(asks: quittingAsks) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return waiting ? .terminateLater : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        uni.stop()
        reportDesks.sessions.stopAll()
        agentObserver.stop(); codexEvents.stop(); activity.stop()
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
        alert.informativeText = "A quick way back to your Claude Code and Codex sessions.\n\nCCS indexes sessions locally. Ask Uni sends submitted questions and attachments to your selected provider.\n\nMIT licensed · github.com/alexamber/ccs"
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
