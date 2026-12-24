import AppKit
import Carbon
import CCSCore
import SwiftUI
import UniformTypeIdentifiers

/// Search and Ask belong to the app. The capture controller owns area selection.
@MainActor
private final class AreaHotKey {
    static let code = UInt32(kVK_ANSI_4)
    static let modifiers = UInt32(shiftKey | optionKey)
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(_ action: @escaping () -> Void) {
        self.action = action
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, opaque in
            var id = EventHotKeyID()
            guard let opaque, let event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x554E4931, id.id == 2 else { return OSStatus(eventNotHandledErr) }
            let key = Unmanaged<AreaHotKey>.fromOpaque(opaque).takeUnretainedValue()
            MainActor.assumeIsolated { key.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr, RegisterEventHotKey(Self.code, Self.modifiers,
            EventHotKeyID(signature: 0x554E4931, id: 2), target, 0, &reference) == noErr else { return nil }
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@preconcurrency @MainActor
public final class UniController: NSObject {
    let model: Workspace

    public override init() {
        model = Workspace(defaults: .standard)
        super.init()
    }

    package init(archiveDirectory: URL) {
        model = Workspace(archive: Archive(directory: archiveDirectory))
        super.init()
    }

    public var onOpen: (Session?, URL?) -> Bool = { _, _ in false }
    package var startSession: @MainActor (TerminalAsk) async throws -> Session {
        get { model.startSession }
        set { model.startSession = newValue }
    }
    package var onContinue: ((Session) -> Bool)?
    package var onLiveContinue: ((Session) -> Bool)?
    package var onContinuationAlert: ((UUID, String) -> Void)?
    public var ownsSession: (String) -> Bool = { _ in false }
    public var onStatus: (Int, Int, Int) -> Void = { _, _, _ in }
    public var onChange: () -> Void = {}
    public var onAlert: () -> Void = {}
    public var onPresent: (CGFloat) -> Void = { _ in }
    public var onBack: () -> Void = {}
    public var onDismiss: () -> Void = {}
    public var onSuspendForCapture: () -> Void = {}
    public var onSettings: () -> Void = {}

    public private(set) lazy var content: NSView = {
        let host = NSHostingView(rootView: PanelView(model: model, onBack: { [weak self] in self?.back() }))
        host.sizingOptions = []
        return host
    }()
    public private(set) lazy var settingsContent: NSView = {
        let host = NSHostingView(rootView: UniSettingsView(model: model))
        host.sizingOptions = []
        return host
    }()

    private weak var panel: NSPanel?
    private var areaHotKey: AreaHotKey?
    package var areaShortcutAvailable: Bool { areaHotKey != nil }
    private var registerAreaHotKey = false
    private var pickerUsesAreaKey = false
    private var areaTask: Task<Void, Never>?
    private var docsTask: Task<Void, Never>?
    private var filePicker: NSOpenPanel?
    private var lastPending = Set<UUID>()
    private var cleanup: Timer?
    public var shortcut: String { model.shortcut }
    package var runningAskCount: Int { model.jobs.count }

    public func configure(_ value: CCSCore.Settings, environment: [String: String]? = nil) {
        if let environment {
            model.environment = environment
            if !model.conversations.isEmpty { model.refreshTopics() }
        }
        model.shortcut = value.hotkeyLabel
        model.enabledProviders = value.enabledProviders.compactMap { UniProvider(rawValue: $0.rawValue) }
        model.preferred = UniProvider(rawValue: value.newProvider.rawValue) ?? .codex
        let collision = value.hotkeyCode == AreaHotKey.code && value.hotkeyModifiers == AreaHotKey.modifiers
        if pickerUsesAreaKey != collision {
            pickerUsesAreaKey = collision
            updateAreaShortcut()
        }
    }
    public func refreshTopics() { model.refreshTopics() }
    public static var accessDescription: String {
        "Accessibility=\(Capture.hasAccess) ScreenCapture=\(Capture.hasScreenAccess)"
    }

    public func start(in panel: NSPanel, registerHotKey: Bool = true) {
        guard self.panel == nil else { return }
        self.panel = panel
        model.onOpen = { [weak self] in self?.onOpen($0, $1) ?? false }
        model.onContinue = { [weak self] session in
            guard let self else { return false }
            return self.onContinue?(session) ?? self.onOpen(session, nil)
        }
        model.onLiveContinue = { [weak self] session in
            guard let self else { return false }
            return self.onLiveContinue?(session) ?? self.onOpen(session, nil)
        }
        // The Ask panel is nonactivating. The frontmost app can still be Chrome.
        model.panelHasFocus = { [weak panel] in
            guard let panel else { return false }
            return panel.isVisible && panel.isKeyWindow && panel.attachedSheet == nil && panel.isOnActiveSpace
        }
        model.ownsSession = { [weak self] in self?.ownsSession($0) ?? false }
        model.onPreferences = { [weak self] in self?.onSettings() }
        model.onChanged = { [weak self] in self?.onChange() }
        model.onResize = { [weak self] in
            guard let self, self.model.isVisible else { return }
            self.onPresent(self.model.panelHeight)
        }
        model.onClose = { [weak self] in self?.onDismiss() }
        model.onStatus = { [weak self] in self?.updateStatus() }
        model.onRegion = { [weak self] in self?.pickArea(append: $0) }
        model.onImport = { [weak self] in self?.chooseFile() }
        cleanup = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.expire() }
        }
        registerAreaHotKey = registerHotKey
        updateAreaShortcut()
        updateStatus()
        if CommandLine.arguments.contains("--setup-access") { permissions() }
    }

    /// Honor an existing picker binding even when the picker registers after Uni.
    private func updateAreaShortcut() {
        guard registerAreaHotKey else { return }
        let previous = model.shortcutWarning
        if pickerUsesAreaKey {
            areaHotKey = nil
            model.shortcutWarning = "⇧⌥4 opens the picker. Use the area button to select part of the screen."
        } else if areaHotKey == nil {
            areaHotKey = AreaHotKey { [weak self] in self?.area() }
            model.shortcutWarning = areaHotKey == nil ? "⇧⌥4 is unavailable. Use the area button to select part of the screen." : ""
        }
        if previous != model.shortcutWarning { model.onResize() }
    }

    public func stop() {
        didHide()
        cleanup?.invalidate()
        registerAreaHotKey = false
        areaHotKey = nil
        panel = nil
        _ = cancelForTermination()
    }

    /// The local server can outlive CCS. Give confirmed Quit the same
    /// opportunity to interrupt each running turn as the Stop button.
    package func cancelForTermination() -> [Task<Void, Never>] {
        model.cancelForTermination()
    }

    /// The picker owns window visibility. Never call onDismiss from this callback.
    public func didHide() {
        cancelDocsCopy()
        model.onDocsCopy = nil
        model.isVisible = false
        model.confirmingDelete = false
        model.editing = false
        if model.showingAccess { model.setAccessVisible(false) }
        areaTask?.cancel()
        areaTask = nil
        filePicker?.cancel(nil)
        filePicker = nil
    }

    private func back() {
        didHide()
        onBack()
    }

    private func updateStatus() {
        let pending = Set(model.pending)
        let added = pending.subtracting(lastPending)
        lastPending = pending
        onStatus(pending.count, model.unread.subtracting(pending).count, model.jobs.count)
        if let id = added.intersection(model.pendingContinuations).first(where: { !model.isFocused($0) }),
           let provider = model.conversations[id]?.provider, let onContinuationAlert {
            onContinuationAlert(id, provider.title)
            return
        }
        let needsDecision = added.intersection(model.pendingContinuations).contains {
            !model.isVisible || model.current != $0 || model.showingAccess
        }
        if needsDecision || (!added.isEmpty && model.preferences.alertOnFailure && !model.isVisible) { onAlert() }
    }

    public func compose(_ question: String, selection: String = "", origin: String = "", submit: Bool = false, missedSelectionIn: String? = nil) {
        didHide()
        model.newQuestion(context: selection, origin: origin.isEmpty && !selection.isEmpty ? "Selection" : origin)
        model.draft.question = question
        model.draft.missedSelectionIn = missedSelectionIn
        model.presented()
        if submit { model.submit() }
    }

    package func cancelDocsCopy() {
        docsTask?.cancel()
        docsTask = nil
    }

    package func composeWithDocs(_ question: String, target: GoogleDocsTarget) {
        compose(question, missedSelectionIn: "Google Docs")
        let id = model.current
        model.onDocsCopy = { [weak self] in
            guard let self, self.model.current == id else { return }
            self.copyFromDocs(target, id: id)
        }
        if UserDefaults.standard.bool(forKey: GoogleDocsCopy.preference), target.frontmost {
            model.onDocsCopy?()
        }
    }

    private func copyFromDocs(_ target: GoogleDocsTarget, id: UUID) {
        guard docsTask == nil, !model.busy, !model.draft.hasCapture, model.isVisible,
              let source = NSRunningApplication(processIdentifier: target.pid),
              source.bundleIdentifier == "com.google.Chrome",
              target.frontmost || NSWorkspace.shared.frontmostApplication == .current else {
            model.banner("Select the text in Google Docs again and press ⌥⇧Space.")
            return
        }
        // Give Chrome back keyboard focus before Copy. A pasteboard access
        // prompt must also stay in front of CCS.
        let retry = model.onDocsCopy
        didHide()
        onSuspendForCapture()
        if !target.frontmost { source.activate(options: []) }
        docsTask = Task { @MainActor [weak self] in
            for _ in 0..<12 where !target.frontmost && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let text = await GoogleDocsCopy.read(target)
            guard !Task.isCancelled, let self else { return }
            self.docsTask = nil
            guard self.model.current == id, !self.model.busy, !self.model.draft.hasCapture,
                  !self.model.isVisible, self.panel?.isVisible != true,
                  target.frontmost || NSWorkspace.shared.frontmostApplication == .current else { return }
            if let text {
                self.model.onDocsCopy = nil
                self.model.attach(text, origin: "Google Docs")
            } else {
                self.model.onDocsCopy = retry
                self.model.banner("Couldn’t verify a copy. Try selecting text again or use Capture area.")
            }
            self.model.presented()
        }
    }

    public func openThread(_ id: UUID, query: String = "", attaching: Bool = false) {
        let fromSearch = !model.isVisible
        if !attaching, !model.failedIDs.contains(id), model.conversations[id]?.workspaceRequest != nil,
           model.continueInWorkspace(id) {
            if fromSearch { onDismiss() }
            return
        }
        didHide()
        model.openFromPalette(id, query: query, attaching: attaching)
        model.presented()
    }

    public func permissions() {
        guard areaTask == nil, filePicker == nil else { return }
        model.setAccessVisible(true)
        model.presented()
    }

    public func attention() {
        if let id = model.pending.first ?? model.unread.first ?? model.jobs.keys.first { openThread(id) }
        else { back() }
    }

    package func needsContinuation(_ id: UUID) -> Bool { model.pendingContinuations.contains(id) }

    package func sessionExited(key: String, status: Int32) {
        guard let item = model.conversations.values.first(where: { $0.nativeKey == key }),
              item.workspaceRequest != nil else { return }
        let name = item.provider?.title ?? "Session"
        model.reportOpenFailure(item.id, message: "\(name) exited (\(status)). Check the session before retrying. Your request text is still available.")
    }

    package func resumeFailed(sessionKey: String) {
        model.resumeFailed(sessionKey: sessionKey)
    }

    package func continueAsk(_ id: UUID) {
        guard needsContinuation(id) else { return }
        openThread(id)
    }

    @objc public func area() { pickArea(append: false) }

    private func pickArea(append: Bool) {
        guard areaTask == nil, filePicker == nil, panel?.attachedSheet == nil else { return }
        let visible = model.isVisible
        let pickerVisible = panel?.isVisible == true
        let add = append && visible && !model.busy
        let source = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Screen"
        // Temporarily hide the panel without discarding the selection being extended.
        didHide()
        onSuspendForCapture()
        areaTask = Task {
            defer { if !Task.isCancelled { areaTask = nil } }
            do {
                let capture = try await Capture.region()
                guard !Task.isCancelled else { return }
                guard let capture else {
                    if visible { model.presented() }
                    else if pickerVisible { onBack() }
                    return
                }
                if add { model.attach(capture.text, image: capture.image, origin: "Screen area") }
                else { model.newQuestion(context: capture.text, origin: source + " · Area", image: capture.image) }
            } catch Capture.Failure.access {
                guard !Task.isCancelled else { return }
                model.setAccessVisible(true)
            } catch {
                guard !Task.isCancelled else { return }
                if !add { model.newQuestion() }
                model.banner(error.localizedDescription)
            }
            model.presented()
        }
    }

    public func handle(_ event: NSEvent) -> Bool {
        guard model.isVisible, let panel, event.type == .keyDown, event.window === panel,
              panel.attachedSheet == nil, (panel.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return false }
        if event.keyCode == kVK_Escape {
            model.escape()
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Use the same key codes as the picker, including on non-Latin layouts.
        let key = Int(event.keyCode)
        if flags == [.command] {
            switch key {
            case kVK_ANSI_K: back(); return true
            case kVK_ANSI_N: if !event.isARepeat { model.newQuestion() }; return true
            case kVK_ANSI_W: model.close(); return true
            case kVK_ANSI_Comma: model.openSettings(); return true
            default: break
            }
        }
        guard !model.showingAccess else { return false }
        let enter = key == kVK_Return || key == kVK_ANSI_KeypadEnter
        if model.confirmingDelete { return enter }
        if model.thread?.workspaceRequest != nil {
            if enter && (flags.isEmpty || flags == [.command]) {
                if !event.isARepeat { model.openInCCS() }
                return true
            }
            return false
        }
        if flags == [.command], enter {
            guard !model.editing, model.canOpenInCCS else { return false }
            if !event.isARepeat { model.openInCCS() }
            return true
        }
        if flags == [.command, .shift], key == kVK_ANSI_V, !model.busy && !model.editing {
            model.pasteContext()
            return true
        }
        if flags == [.command, .shift], key == kVK_ANSI_C, let last = model.thread?.turns.last {
            model.copy(last)
            return true
        }
        guard flags == [.command] else { return false }
        switch key {
        case kVK_ANSI_G where !model.busy:
            model.draft.webChoice = (model.plan.web || model.plan.automaticWeb) ? .off : .on
        case kVK_ANSI_I where !model.busy && !model.editing: chooseFile()
        case kVK_ANSI_O: if let turn = model.thread?.turns.last { model.openBrief(turn) }
        case kVK_ANSI_V, kVK_ANSI_C, kVK_ANSI_A, kVK_ANSI_X, kVK_ANSI_Z:
            guard let editor = panel.firstResponder as? NSTextView else { return false }
            switch key {
            case kVK_ANSI_V: editor.paste(nil)
            case kVK_ANSI_X: editor.cut(nil)
            case kVK_ANSI_A: editor.selectAll(nil)
            case kVK_ANSI_Z: editor.undoManager?.undo()
            default: editor.copy(nil)
            }
        default: return false
        }
        return true
    }

    private func chooseFile() {
        guard let panel, panel.attachedSheet == nil, filePicker == nil, !model.busy else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.plainText, .json, .commaSeparatedText, .png, .jpeg, .heic,
                                     UTType(filenameExtension: "md") ?? .plainText]
        picker.prompt = "Attach"
        filePicker = picker
        picker.beginSheetModal(for: panel) { [weak self, weak picker] result in
            guard let self, let picker, self.filePicker === picker else { return }
            self.filePicker = nil
            guard self.model.isVisible else { return }
            self.model.focus()
            if result == .OK, let url = picker.url { self.attachFile(url) }
        }
    }

    private func attachFile(_ url: URL) {
        do {
            let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            let image = attrs.contentType?.conforms(to: .image) == true
            guard let size = attrs.fileSize, size < (image ? 40_000_000 : 65_536) else {
                model.banner("Choose a text file under 64 KB or a smaller image."); return
            }
            if image { model.pasteImage(try Data(contentsOf: url), title: url.lastPathComponent) }
            else { model.attach(try String(contentsOf: url, encoding: .utf8), origin: url.lastPathComponent) }
        } catch { model.banner("Couldn’t load that file. Try UTF-8 text or a PNG.") }
    }
}
