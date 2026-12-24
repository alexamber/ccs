import AppKit
import CCSCore
import QuartzCore

/// AppKit can activate CCS while a menu is tracking. Keep the original app
/// on that menu so a separate hotkey or another menu cannot reuse its focus.
final class PaletteMenu: NSMenu {
    var selectionSource: NSRunningApplication?
}

/// All state lives on the main thread. Polls and metadata work are asynchronous;
/// each permits only one in-flight request, even during rapid tab switching.
final class TerminalSessionMonitor {
    enum Dismissal { case inactive, disabled, tabChanged, spaceChanged }
    typealias ReadTab = (@escaping (TerminalTabSnapshot?) -> Void) -> Void
    typealias LoadSession = (TerminalTabSnapshot, @escaping (Session?) -> Void) -> Void
    private let isCurrentTerminal: (String) -> Bool
    private let frontmost: () -> Bool
    private let now: () -> Date
    private let readTab: ReadTab
    private let loadSession: LoadSession
    private let show: (Session, TerminalTabSnapshot) -> Void
    private let hide: (Dismissal) -> Void
    private var observer: NSObjectProtocol?, spaceObserver: NSObjectProtocol?, timer: Timer?
    private var enabled = false, reading = false, resolving = false, needsResolve = false
    private var current: TerminalTabSnapshot?, lastObserved: TerminalTabSnapshot?
    private var lastSessionKey: String?
    private var revision = 0
    private var retryAfter: Date?
    var onObservedTab: ((TerminalTabSnapshot?) -> Void)?
    var onFocus: ((String?) -> Void)?

    init(frontmost: @escaping () -> Bool, isCurrentTerminal: @escaping (String) -> Bool = { _ in true },
         now: @escaping () -> Date = Date.init,
         readTab: @escaping ReadTab, loadSession: @escaping LoadSession,
         show: @escaping (Session, TerminalTabSnapshot) -> Void, hide: @escaping (Dismissal) -> Void) {
        self.isCurrentTerminal = isCurrentTerminal; self.frontmost = frontmost; self.now = now; self.readTab = readTab; self.loadSession = loadSession
        self.show = show; self.hide = hide
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in self?.updateActivity() }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in self?.spaceChanged() }
    }
    deinit {
        timer?.invalidate()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }
    func spaceChanged() {
        guard enabled else { return }
        stop(.spaceChanged)
        updateActivity()
    }
    func configure(enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        stop(.disabled)
        updateActivity()
    }
    func updateActivity() {
        guard enabled, frontmost() else { stop(enabled ? .inactive : .disabled); return }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.05
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        tick()
    }
    private func stop(_ reason: Dismissal) {
        onFocus?(nil)
        timer?.invalidate(); timer = nil
        revision += 1; current = nil; needsResolve = false; retryAfter = nil
        if reason == .disabled { lastObserved = nil; lastSessionKey = nil }
        hide(reason)
    }
    func tick() {
        guard enabled, frontmost() else { stop(enabled ? .inactive : .disabled); return }
        guard !reading else { return }
        reading = true
        let request = revision
        readTab { [weak self] snapshot in
            guard let self else { return }
            self.reading = false
            guard self.enabled, self.frontmost(), request == self.revision else { return }
            guard let snapshot, self.isCurrentTerminal(snapshot.terminalID) else {
                self.onObservedTab?(nil)
                self.onFocus?(nil)
                // An Apple event can fail during activation/Space transitions.
                // Hide stale content, but do not turn recovery into a new topic.
                if self.current != nil {
                    self.revision += 1; self.current = nil; self.needsResolve = false; self.retryAfter = nil
                    self.hide(.tabChanged)
                }
                return
            }
            self.onObservedTab?(snapshot)
            let returning = self.current == nil
            let changed = self.lastObserved?.terminalID != snapshot.terminalID ||
                self.lastObserved?.paneID != snapshot.paneID || self.lastObserved?.tty != snapshot.tty ||
                self.lastObserved?.matchingTitle != snapshot.matchingTitle
            self.current = snapshot; self.lastObserved = snapshot
            self.onFocus?(changed || returning || self.resolving ? nil : self.lastSessionKey)
            guard changed || returning || self.retryAfter.map({ self.now() >= $0 }) == true else { return }
            if changed {
                self.revision += 1; self.hide(.tabChanged)
            }
            self.retryAfter = nil
            self.needsResolve = true
            self.resolve()
        }
    }
    private func resolve() {
        guard needsResolve, !resolving, let current else { return }
        needsResolve = false; resolving = true
        let request = revision
        loadSession(current) { [weak self] session in
            guard let self else { return }
            self.resolving = false
            if self.enabled, self.frontmost(), request == self.revision, let snapshot = self.current, self.isCurrentTerminal(snapshot.terminalID) {
                if let session {
                    self.lastSessionKey = session.key
                    self.onFocus?(session.key)
                    self.show(session, snapshot)
                }
                else { self.lastSessionKey = nil; self.onFocus?(nil); self.retryAfter = self.now().addingTimeInterval(5) }
            }
            self.resolve()
        }
    }
}

final class TerminalSessionPopup: NSObject, NSWindowDelegate, NSMenuDelegate {
    /// Fade only the material, keeping the text sharp over Terminal content.
    private final class Surface: NSView {
        private let material = NSVisualEffectView()
        private var materialLeading: NSLayoutConstraint!, materialBottom: NSLayoutConstraint!
        private var displayObserver: NSObjectProtocol?
        private var hoverArea: NSTrackingArea?
        var onHover: ((Bool) -> Void)?
        var onContextMenu: ((NSEvent) -> Void)?
        var onPointerDown: ((NSEvent) -> Void)?, onPointerMove: ((NSEvent) -> Void)?, onPointerUp: ((NSEvent) -> Void)?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            material.material = .popover; material.state = .active; material.blendingMode = .behindWindow
            material.wantsLayer = true; material.layer?.cornerRadius = 12
            material.layer?.cornerCurve = .continuous; material.layer?.masksToBounds = true
            material.translatesAutoresizingMaskIntoConstraints = false; addSubview(material)
            materialLeading = material.leadingAnchor.constraint(equalTo: leadingAnchor)
            materialBottom = material.bottomAnchor.constraint(equalTo: bottomAnchor)
            NSLayoutConstraint.activate([
                materialLeading, material.trailingAnchor.constraint(equalTo: trailingAnchor),
                material.topAnchor.constraint(equalTo: topAnchor), materialBottom,
            ])
            displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.updateAppearance() }
            updateAppearance()
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        deinit { if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) } }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area); hoverArea = area
        }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func rightMouseDown(with event: NSEvent) { onContextMenu?(event) }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { onContextMenu?(event) } else { onPointerDown?(event) }
        }
        override func mouseDragged(with event: NSEvent) { onPointerMove?(event) }
        override func mouseUp(with event: NSEvent) { onPointerUp?(event) }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearance() }
        var backgroundInset: CGFloat { materialLeading.constant }
        func setBackground(radius: CGFloat, lowerLeftInset: CGFloat) {
            materialLeading.constant = lowerLeftInset
            materialBottom.constant = -lowerLeftInset
            material.layer?.cornerRadius = radius
        }
        private func updateAppearance() {
            material.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.9
        }
    }
    private final class BubbleButton: PlainButton {
        var onContextMenu: ((NSEvent) -> Void)?
        var onPointerDown: ((NSEvent) -> Void)?, onPointerMove: ((NSEvent) -> Void)?
        var onPointerUp: ((NSEvent) -> Bool)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func rightMouseDown(with event: NSEvent) { onContextMenu?(event) }
        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.modifierFlags.contains(.control) { onContextMenu?(event); return }
            highlight(true)
            onPointerDown?(event)
        }
        override func mouseDragged(with event: NSEvent) {
            if isHighlighted { highlight(false) }
            onPointerMove?(event)
        }
        override func mouseUp(with event: NSEvent) {
            highlight(false)
            if isEnabled, onPointerUp?(event) == true, let action { _ = sendAction(action, to: target) }
        }
    }
    private final class UpdateIndicator: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private class Label: NSTextField {
        override var allowsVibrancy: Bool { false }
    }
    private final class SessionTitle: Label {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
    private final class Panel: NSPanel {
        var acceptsKeyboard = false
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { acceptsKeyboard }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }
    private final class Morph: NSAnimation {
        let update: (CGFloat) -> Void
        init(update: @escaping (CGFloat) -> Void) {
            self.update = update
            super.init(duration: 0.18, animationCurve: .easeInOut)
            animationBlockingMode = .nonblocking; frameRate = 60
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var currentProgress: NSAnimation.Progress {
            didSet { update(CGFloat(currentValue)) }
        }
    }
    private var morph: Morph?, morphRevision = 0
    private var cornerRadius: CGFloat = 19
    let filePopover = UnicornMenu()
    let filing = TopicActions()
    var onUnresolvedSession: (() -> Void)?
    var onFocusSession: ((Session, TerminalTabSnapshot) -> Void)?
    var cachedCatalog: TopicCatalog?
    private var catalogRequest = 0
    enum Phase { case title, collapsed, expanded }
    private var launcherPhase: Phase = .collapsed
    var phase: Phase { launcherPhase }
    private var displayedMenu: UnicornMenu?
    private(set) var wheel: UniWheel?
    let panel: NSPanel
    let artifactBrowser: ArtifactBrowser
    private let surface = Surface(frame: .zero)
    private let title = SessionTitle(wrappingLabelWithString: "")
    let folderButton: FolderButton
    private let path = Label(labelWithString: "")
    private let detail = Label(labelWithString: "")
    private let intro = BubbleButton(title: "", target: nil, action: nil)
    private let bubble = BubbleButton(title: "", target: nil, action: nil)
    private let mark = BubbleButton(image: BrandIcon.image(size: 36), target: nil, action: nil)
    private let dockButton = WorkspaceTitleButton(image: BrandIcon.image(size: 26), target: nil, action: nil)
    private let dockBadge = UpdateIndicator()
    private var dockedDesk: ReportDesk?
    private var launcher: NSButton { dockedDesk == nil ? mark : dockButton }
    var launcherOnActiveSpace: Bool {
        guard let window = launcher.window else { return false }
        return window.isVisible && window.isOnActiveSpace
    }
    private let stack = NSStackView()
    private var bubbleConstraints = [NSLayoutConstraint](), introConstraints = [NSLayoutConstraint]()
    private var surfaceWidth: NSLayoutConstraint!, surfaceHeight: NSLayoutConstraint!
    private var markTop: NSLayoutConstraint!, markTrailing: NSLayoutConstraint!
    private var markWidth: NSLayoutConstraint!, indicatorLeading: NSLayoutConstraint!, indicatorBottom: NSLayoutConstraint!
    private var iconSize = UnicornSize.medium
    private var compactSide: CGFloat { 56 * iconSize.scale }
    private var markInset: CGFloat { 7 * iconSize.scale }
    private var titleLeading: NSLayoutConstraint!, titleTrailing: NSLayoutConstraint!
    var displayedTab: TerminalTabSnapshot? { tab }
    var displayedSession: Session? { session }
    private var session: Session?, tab: TerminalTabSnapshot?
    private var hovering = false
    private var hoverDelay: DispatchWorkItem?
    private var artifactTimer: Timer?
    private var previousApplication: NSRunningApplication?
    private var persistent = false
    private var overviewPresented = false
    let speech = SessionSpeechBubble()
    static let notificationChirp: NSSound? = {
        let url = Bundle.main.url(forResource: "Grasshopper", withExtension: "caf")
            ?? Bundle.module.url(forResource: "Grasshopper", withExtension: "caf")
        return url.flatMap { NSSound(contentsOf: $0, byReference: false) }
    }()
    var playNotificationSound: () -> Void = {
        guard let chirp = TerminalSessionPopup.notificationChirp else { return }
        if chirp.isPlaying { chirp.stop() }
        chirp.play()
    }
    private var lastNotificationID: UUID?
    private var terminalContextActive = false
    let updateIndicator: NSImageView = UpdateIndicator()
    private let lookupBadge = UpdateIndicator()
    private(set) var clearLookupBadge: DispatchWorkItem?
    private var lookupHelp: String?
    private var clickHelp: String {
        onPalette == nil
            ? "Click for active sessions. Double-click to focus the first session. Right-click for session files or Chrome report matches."
            : "Click to toggle Search. Double-click for the first active session. Right-click for options."
    }
    private var doubleClickMonitor: Any?
    private var firstClick: (point: NSPoint, time: TimeInterval)?
    private var updateCount = 0
    private var drag = BubbleDrag()
    private let saveAnchor: (NSPoint) -> Void
    private var placement: NSPoint?
    private var screenObserver: NSObjectProtocol?
    var onPalette: (() -> Void)? {
        didSet { firstClick = nil; updateMarkHelp() }
    }
    var addPaletteCommands: ((NSMenu) -> Void)?
    var onPaletteSettings: (() -> Void)? {
        didSet {
            dockButton.menu = onPaletteSettings == nil ? nil : launcherMenu(frontmostID: ReportRunningSession.hostID, source: .current)
            dockButton.menu?.delegate = self
        }
    }
    var onBrowseFiles: ((Session) -> Void)?
    var onChromeReport: ((NSView) -> Void)?
    var onShowSessions: ((NSView) -> Void)?
    var onQuickFocus: (() -> Void)?
    var onNotificationOpen: ((TerminalSwitchTarget) -> Void)?
    var onNotificationHover: ((Bool) -> Void)?
    var onLauncherMove: (() -> Void)?

    init(artifactBrowser: ArtifactBrowser? = nil, folderButton: FolderButton = FolderButton(),
         saveAnchor: @escaping (NSPoint) -> Void = { UserDefaults.standard.set(["x": $0.x, "y": $0.y], forKey: "unicornAnchor") }) {
        self.saveAnchor = saveAnchor
        self.folderButton = folderButton
        self.artifactBrowser = artifactBrowser ?? ArtifactBrowser(showLocation: false, visibleRowLimit: 5)
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 56),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        speech.onHover = { [weak self] value in self?.onNotificationHover?(value) }
        speech.onOpen = { [weak self] update in self?.onNotificationOpen?(update.target) }
        folderButton.onOpened = { [weak self] in self?.collapse(restoreFocus: false) }
        (panel as? Panel)?.onCancel = { [weak self] in self?.displayedMenu?.close() }
        panel.delegate = self; panel.isReleasedWhenClosed = false; panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false; panel.level = .floating
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.contentView = surface
        surface.onHover = { [weak self] in self?.setHovering($0) }
        surface.onContextMenu = { [weak self] in self?.openContext($0) }
        for button in [intro, bubble] {
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.target = self; button.action = #selector(activateLauncher)
            button.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(button)
            let leading = button.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16)
            let trailing = button.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10)
            let constraints = [
                leading, trailing,
                button.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8),
                button.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -8),
            ]
            if button === intro {
                introConstraints = constraints; titleLeading = leading; titleTrailing = trailing
            } else { bubbleConstraints = constraints }
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        intro.cell?.wraps = true; intro.cell?.usesSingleLineMode = false; intro.cell?.lineBreakMode = .byWordWrapping
        title.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(focusSession)))
        title.setAccessibilityHelp("Focus this conversation")
        title.font = .systemFont(ofSize: 13, weight: .semibold); title.maximumNumberOfLines = 2
        title.lineBreakMode = .byTruncatingTail; title.preferredMaxLayoutWidth = 280
        title.cell?.wraps = true; title.cell?.usesSingleLineMode = false
        path.font = .systemFont(ofSize: 11); path.textColor = .secondaryLabelColor; path.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 10); detail.textColor = .secondaryLabelColor
        let heading = NSView()
        title.translatesAutoresizingMaskIntoConstraints = false
        heading.addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: heading.trailingAnchor, constant: -UnicornMenu.headerClearance),
            title.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            heading.heightAnchor.constraint(greaterThanOrEqualTo: title.heightAnchor),
            heading.heightAnchor.constraint(greaterThanOrEqualToConstant: UnicornMenu.headerIconSize),
        ])
        let metadata = NSView()
        for view in [path, folderButton, filing] { view.translatesAutoresizingMaskIntoConstraints = false; metadata.addSubview(view) }
        NSLayoutConstraint.activate([
            path.leadingAnchor.constraint(equalTo: metadata.leadingAnchor), path.centerYAnchor.constraint(equalTo: metadata.centerYAnchor),
            path.trailingAnchor.constraint(equalTo: folderButton.leadingAnchor, constant: -4),
            folderButton.centerYAnchor.constraint(equalTo: metadata.centerYAnchor),
            folderButton.trailingAnchor.constraint(lessThanOrEqualTo: filing.leadingAnchor, constant: -12),
            filing.trailingAnchor.constraint(equalTo: metadata.trailingAnchor),
            filing.centerYAnchor.constraint(equalTo: metadata.centerYAnchor),
            filing.heightAnchor.constraint(equalToConstant: 32),
            metadata.heightAnchor.constraint(equalToConstant: 36),
        ])
        detail.setContentHuggingPriority(.required, for: .horizontal)
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        let divider = NSBox(); divider.boxType = .separator
        let picker = PlainButton(title: "Open session picker…", target: self, action: #selector(browseFiles))
        picker.toolTip = "Browse this session’s files in the picker"
        picker.font = .systemFont(ofSize: 11); picker.alignment = .right
        let footer = NSStackView(views: [detail, NSView(), picker])
        footer.alignment = .centerY
        for view in [heading, metadata, filing.choices, divider, self.artifactBrowser, footer] { stack.addArrangedSubview(view) }
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        let controller = NSViewController()
        controller.view = UnicornMenu.Card(frame: NSRect(x: 0, y: 0, width: 368, height: 200))
        filing.onLayout = { [weak self] in if self?.filePopover.isShown == true { self?.resizeFiles() } }
        filePopover.contentViewController = controller; filePopover.onClose = { [weak self] in self?.stopLoading(); self?.filing.display(nil, catalog: nil); self?.hovering = false; self?.previousApplication = nil }
        stack.translatesAutoresizingMaskIntoConstraints = false; controller.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 10),
            stack.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 10),
        ])
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: 348).isActive = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.artifactBrowser.onOpened = { [weak self] in self?.collapse(restoreFocus: false) }
        self.artifactBrowser.onBack = { [weak self] in self?.collapse() }
        self.artifactBrowser.onLoaded = { [weak self] _ in
            guard let self, self.filePopover.isShown else { return }
            self.resizeFiles()
        }
        // Full-color icons ignore the button's content tint.
        mark.restingOpacity = 0.8
        dockButton.restingOpacity = 0.9
        dockButton.imageScaling = .scaleProportionallyUpOrDown
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.target = self; mark.action = #selector(activateLauncher)
        mark.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(mark)
        mark.wantsLayer = true
        for button in [intro, bubble, mark] {
            button.onContextMenu = surface.onContextMenu
            button.onPointerDown = { [weak self] _ in
                self?.beginPointerInteraction(at: NSEvent.mouseLocation)
            }
            button.onPointerMove = { [weak self] _ in
                self?.movePointerInteraction(to: NSEvent.mouseLocation)
            }
            button.onPointerUp = { [weak self] _ in
                self?.endPointerInteraction(at: NSEvent.mouseLocation) ?? false
            }
        }
        surface.onPointerDown = mark.onPointerDown; surface.onPointerMove = mark.onPointerMove
        surface.onPointerUp = { [weak self] _ in
            guard let self else { return }
            if self.endPointerInteraction(at: NSEvent.mouseLocation) { self.activateLauncher() }
        }
        updateIndicator.image = BrandIcon.resource("Firefly")
        updateIndicator.imageScaling = .scaleProportionallyUpOrDown
        updateIndicator.isHidden = true; updateIndicator.translatesAutoresizingMaskIntoConstraints = false
        updateIndicator.setAccessibilityElement(false); surface.addSubview(updateIndicator)
        lookupBadge.imageScaling = .scaleProportionallyUpOrDown
        lookupBadge.isHidden = true; lookupBadge.translatesAutoresizingMaskIntoConstraints = false
        lookupBadge.setAccessibilityElement(false)
        lookupBadge.wantsLayer = true
        surface.addSubview(lookupBadge)
        NSLayoutConstraint.activate([
            lookupBadge.centerXAnchor.constraint(equalTo: mark.leadingAnchor, constant: 1),
            lookupBadge.centerYAnchor.constraint(equalTo: mark.topAnchor, constant: 1),
            lookupBadge.widthAnchor.constraint(equalTo: mark.widthAnchor, multiplier: 0.53),
            lookupBadge.heightAnchor.constraint(equalTo: mark.widthAnchor, multiplier: 0.42)
        ])
        // The firefly sits at the lower-left corner of the compact launcher.
        indicatorLeading = updateIndicator.leadingAnchor.constraint(equalTo: mark.leadingAnchor, constant: -11.65)
        indicatorBottom = updateIndicator.bottomAnchor.constraint(equalTo: mark.bottomAnchor, constant: 11.65)
        markTop = mark.topAnchor.constraint(equalTo: surface.topAnchor, constant: markInset)
        markTrailing = mark.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -markInset)
        markWidth = mark.widthAnchor.constraint(equalToConstant: 36)
        NSLayoutConstraint.activate([
            markTop, markTrailing, markWidth, mark.heightAnchor.constraint(equalTo: mark.widthAnchor),
            indicatorLeading, indicatorBottom,
            updateIndicator.widthAnchor.constraint(equalTo: mark.widthAnchor, multiplier: 0.5),
            updateIndicator.heightAnchor.constraint(equalTo: updateIndicator.widthAnchor),
        ])
        surfaceWidth = surface.widthAnchor.constraint(equalToConstant: 56)
        surfaceHeight = surface.heightAnchor.constraint(equalToConstant: 56)
        NSLayoutConstraint.activate([surfaceWidth, surfaceHeight])
        setPhase(.collapsed, animate: false)
        configureDock()
        // A new window or card can appear under the first click. Consume the
        // second press before it can reopen Uni or activate another control.
        doubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window = event.window else { return event }
            guard self.firstClick != nil || window === self.launcher.window else { return event }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let first = self.firstClick
            self.firstClick = nil
            guard !event.modifierFlags.contains(.control) else { return event }
            if event.clickCount == 1, window === self.launcher.window {
                let floating = self.dockedDesk == nil && self.phase != .expanded
                let hitIcon = self.launcher.bounds.contains(self.launcher.convert(event.locationInWindow, from: nil))
                if floating || (self.onPalette != nil && hitIcon) {
                    self.firstClick = (point, event.timestamp)
                }
            }
            guard let first, event.clickCount == 2,
                  event.timestamp - first.time <= NSEvent.doubleClickInterval,
                  hypot(point.x - first.point.x, point.y - first.point.y) <= 8 else { return event }
            guard let focus = self.onQuickFocus else { return self.onPalette == nil ? event : nil }
            if self.onPalette != nil { self.leaveLauncher() }
            focus()
            return nil
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            self.wheel?.dismiss()
            self.setPhase(self.launcherPhase, animate: false)
        }
    }
    deinit {
        wheel?.dismiss()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let doubleClickMonitor { NSEvent.removeMonitor(doubleClickMonitor) }
    }

    private func configureDock() {
        dockButton.wantsLayer = true
        dockButton.target = self
        dockButton.action = #selector(activateLauncher)
        dockBadge.image = updateIndicator.image
        dockBadge.imageScaling = .scaleProportionallyUpOrDown
        dockBadge.setAccessibilityElement(false)
        dockBadge.isHidden = true
        dockBadge.translatesAutoresizingMaskIntoConstraints = false
        dockButton.addSubview(dockBadge)
        NSLayoutConstraint.activate([
            dockButton.widthAnchor.constraint(equalToConstant: 32),
            dockButton.heightAnchor.constraint(equalToConstant: 26),
            dockBadge.leadingAnchor.constraint(equalTo: dockButton.leadingAnchor),
            dockBadge.bottomAnchor.constraint(equalTo: dockButton.bottomAnchor),
            dockBadge.widthAnchor.constraint(equalToConstant: 12),
            dockBadge.heightAnchor.constraint(equalTo: dockBadge.widthAnchor)
        ])
        updateMarkHelp()
        for event in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification, NSWindow.willCloseNotification,
                      NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                      NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                      NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshDock(_:)), name: event, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshDock(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    @objc private func refreshDock(_ notification: Notification) {
        guard persistent else { return }
        // AppKit can post a main-window change before it installs the replacement.
        DispatchQueue.main.async { [weak self] in self?.updateDock() }
    }

    private func updateDock() {
        let window = NSApp.mainWindow
        let desk = window?.delegate as? ReportDesk
        let shouldDock = persistent && NSApp.isActive && desk?.isOpen == true && window?.isVisible == true &&
            window?.isMiniaturized == false && window?.isOnActiveSpace == true
        setDockedDesk(shouldDock ? desk : nil)
    }

    func setDockedDesk(_ next: ReportDesk?) {
        guard next !== dockedDesk else { return }
        wheel?.dismiss()
        if onPalette == nil { firstClick = nil }
        onLauncherMove?()
        overviewPresented = false
        filePopover.close()
        speech.hide()
        drag.reset()
        hoverDelay?.cancel()
        hovering = false
        dockButton.removeFromSuperview()
        dockedDesk = next
        if let next {
            panel.orderOut(nil)
            next.header.addArrangedSubview(dockButton)
        } else if persistent {
            showLauncher(clearSession: false)
        }
    }

    func configureFloating(enabled: Bool, allSpaces: Bool, size: UnicornSize = .medium) {
        let sizeChanged = size != iconSize
        iconSize = size
        if sizeChanged { wheel?.dismiss() }
        persistent = enabled
        panel.collectionBehavior = allSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary, .transient] : [.fullScreenAuxiliary, .transient]
        updateDock()
        guard enabled else { hide(); return }
        if placement == nil, let saved = UserDefaults.standard.dictionary(forKey: "unicornAnchor"),
           let x = saved["x"] as? Double, let y = saved["y"] as? Double, x.isFinite, y.isFinite { placement = NSPoint(x: x, y: y) }
        guard dockedDesk == nil else { return }
        if !panel.isVisible { showLauncher(clearSession: false) }
        else if sizeChanged { setPhase(launcherPhase, animate: false) }
        if placement == nil { placement = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY) }
    }
    func moveAnchor(to point: NSPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        wheel?.dismiss()
        placement = point; setPhase(launcherPhase, animate: false)
        placement = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
    }
    func beginPointerInteraction(at point: NSPoint) {
        morph?.stop(); morph = nil; morphRevision += 1
        hoverDelay?.cancel()
        mark.layer?.removeAnimation(forKey: "session-update")
        let anchor = NSPoint(x: panel.frame.maxX + markTrailing.constant + markInset, y: panel.frame.maxY)
        let onCompactBubble = (0...compactSide).contains(anchor.x - point.x) && (0...compactSide).contains(anchor.y - point.y)
        // Grabbing the expanded name/card should bring the compact unicorn
        // under that grip, rather than leave it hundreds of points to the side.
        drag.begin(at: point, anchor: onCompactBubble ? anchor : NSPoint(x: point.x + compactSide / 2, y: point.y + compactSide / 2))
    }
    func movePointerInteraction(to point: NSPoint) {
        let wasDragging = drag.didDrag
        guard let anchor = drag.move(to: point) else { return }
        if !wasDragging {
            firstClick = nil
            onLauncherMove?(); overviewPresented = false
            stopLoading(); speech.hide(); hovering = false
            intro.title = session?.terminalTitle ?? "CCS · Your active work"
            displayedMenu?.close()
            placement = anchor
            setPhase(.collapsed, animate: false, duringDrag: true)
            panel.resignKey()
        }
        placement = anchor
        // Move only the window during the gesture. Rebuilding constraints for
        // every mouse event adds latency and lets hover/layout work fight the drag.
        panel.setFrameOrigin(NSPoint(x: anchor.x - panel.frame.width, y: anchor.y - panel.frame.height))
    }
    /// Returns true only for a click; crossing the drag threshold consumes the
    /// gesture even if the pointer subsequently returns to its starting position.
    @discardableResult func endPointerInteraction(at point: NSPoint) -> Bool {
        guard drag.isTracking else { return false }
        movePointerInteraction(to: point)
        let moved = drag.didDrag
        drag.reset()
        if moved {
            placement = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
            setPhase(.collapsed, animate: false)
            placement = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
            saveAnchor(placement!)
        }
        return !moved
    }
    func setUpdateCount(_ count: Int) {
        updateIndicator.isHidden = count == 0
        dockBadge.isHidden = count == 0
        updateCount = count
        updateMarkHelp()
    }
    private func updateMarkHelp() {
        let expanded = phase == .expanded && onPalette == nil
        let label = onPalette == nil ? "Show active sessions" : "Toggle CCS palette"
        mark.setAccessibilityLabel(expanded ? "Close card" : label)
        bubble.setAccessibilityLabel(label)
        let floatingHelp = onPalette == nil ? clickHelp :
            "Click for Search. Double-click for the first active session. Right-click for Ask, Search and Look. Right-click again for the full menu."
        bubble.toolTip = floatingHelp
        intro.toolTip = session.map { $0.terminalTitle + "\n" + path.stringValue + "\n" + clickHelp } ?? clickHelp
        let action = expanded ? "Click to close." : floatingHelp
        let unread = updateCount == 0 ? nil : "\(updateCount) session update\(updateCount == 1 ? "" : "s")."
        mark.toolTip = lookupHelp ?? [unread, action, "Drag to move."].compactMap { $0 }.joined(separator: " ")
        mark.setAccessibilityHelp(mark.toolTip)
        dockButton.setAccessibilityLabel(onPalette == nil ? "Toggle Sessions pane" : label)
        let dockHelp = onPalette == nil ? "Toggle Sessions pane (⌘K)" : clickHelp
        dockButton.toolTip = [unread, dockHelp].compactMap { $0 }.joined(separator: " ")
        dockButton.setAccessibilityHelp(dockButton.toolTip)
    }
    func setBrowserLookupIndicator(_ state: BrowserLookupIndicator) {
        clearLookupBadge?.cancel(); clearLookupBadge = nil
        lookupBadge.layer?.removeAnimation(forKey: "thinking")
        let symbol: String
        switch state {
        case .hidden: symbol = ""; lookupHelp = nil
        case .thinking: symbol = "ellipsis.bubble.fill"; lookupHelp = "Finding sessions for this page…"
        case .noMatch: symbol = "minus.circle.fill"; lookupHelp = "No matching sessions"
        case .unavailable(let message): symbol = "exclamationmark.bubble.fill"; lookupHelp = message
        }
        updateMarkHelp()
        lookupBadge.isHidden = state == .hidden
        guard state != .hidden else { return }
        // Opaque bubble with a contrasting glyph stays legible over either wallpaper.
        let palette = NSImage.SymbolConfiguration(paletteColors: [.windowBackgroundColor, .labelColor])
        lookupBadge.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(palette)
        if state == .thinking {
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1; pulse.toValue = 0.55; pulse.duration = 0.65
                pulse.autoreverses = true; pulse.repeatCount = .infinity
                lookupBadge.layer?.add(pulse, forKey: "thinking")
            }
        } else {
            let clear = DispatchWorkItem { [weak self] in self?.setBrowserLookupIndicator(.hidden) }
            clearLookupBadge = clear
            DispatchQueue.main.asyncAfter(deadline: .now() + (state == .noMatch ? 1.3 : 3), execute: clear)
        }
    }
    var canShowNotification: Bool {
        persistent && wheel == nil && launcher.window?.isVisible == true && !drag.isTracking && !overviewPresented &&
            phase != .expanded && !filePopover.isShown
    }
    func notify(_ update: SessionUpdate, bubble: Bool, wiggle: Bool, sound: Bool) {
        guard canShowNotification else { speech.hide(); return }
        if lastNotificationID != update.id, sound { playNotificationSound() }
        if lastNotificationID != update.id, wiggle, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let motion = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            motion.values = [0, -0.12, 0.10, -0.06, 0]; motion.duration = 0.45
            launcher.layer?.add(motion, forKey: "session-update")
        }
        lastNotificationID = update.id
        if bubble, let window = launcher.window {
            speech.show(update, beside: window, anchor: window.convertToScreen(launcher.convert(launcher.bounds, to: nil)))
        }
        else { speech.hide() }
    }
    private func showLauncher(clearSession: Bool) {
        displayedMenu?.close()
        stopLoading()
        if clearSession { session = nil; tab = nil }
        intro.title = session?.terminalTitle ?? "CCS · Your active work"
        setPhase(.collapsed, animate: false)
        if dockedDesk == nil { panel.orderFrontRegardless() }
    }
    func presentMenu(_ menu: UnicornMenu) {
        guard let content = menu.contentViewController?.view else { return }
        if let old = displayedMenu, old !== menu { old.close() }
        wheel?.dismiss()
        displayedMenu = menu
        hoverDelay?.cancel(); hovering = false; speech.hide()
        (panel as? Panel)?.acceptsKeyboard = true
        // The menu has its own layout. Pin it at its natural size while the
        // launcher's existing shape animation reveals the content.
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        content.frame = NSRect(origin: .zero, size: menu.contentSize)
        surface.addSubview(content, positioned: .below, relativeTo: mark)
        setPhase(.expanded)
        panel.makeKeyAndOrderFront(nil)
    }

    func resizeMenu(_ menu: UnicornMenu) {
        guard displayedMenu === menu else { return }
        setPhase(.expanded, animate: false)
    }

    func dismissMenu(_ menu: UnicornMenu) {
        guard displayedMenu === menu else { return }
        displayedMenu = nil
        menu.contentViewController?.view.removeFromSuperview()
        (panel as? Panel)?.acceptsKeyboard = false
        panel.resignKey()
        setPhase(.collapsed)
    }
    func windowDidResignKey(_ notification: Notification) { displayedMenu?.close() }

    @objc func showSessions() { onShowSessions?(prepareSessionMenu()) }
    func prepareSessionMenu() -> NSView {
        filePopover.close()
        stopLoading(); speech.hide(); hovering = false
        if displayedMenu == nil { setPhase(.collapsed, animate: false) }
        overviewPresented = true
        return launcher
    }
    func sessionOverviewClosed() { overviewPresented = false; hovering = false }
    func show(_ session: Session, tab: TerminalTabSnapshot) {
        terminalContextActive = true
        if filePopover.isShown && (self.session?.key != session.key || self.tab?.paneID != tab.paneID) { filePopover.close() }
        self.session = session; self.tab = tab
        title.stringValue = session.terminalTitle
        folderButton.setFolder(session.cwd)
        path.stringValue = session.cwd.isEmpty ? "Folder unavailable" : shortPath(session.cwd)
        detail.stringValue = [session.provider.title, session.status].filter { !$0.isEmpty }.joined(separator: " · ")
        intro.title = session.terminalTitle
        updateMarkHelp()
        guard !overviewPresented, displayedMenu == nil else { return }
        stopLoading()
        setPhase(.collapsed, animate: false)
        // Restore context without replaying the name or moving onto another Space.
        if dockedDesk == nil && !panel.isVisible && panel.isOnActiveSpace { panel.orderFrontRegardless() }
        hovering = false
    }
    @objc private func activateLauncher() {
        if let onPalette { leaveLauncher(); onPalette(); return }
        if let dockedDesk { speech.hide(); dockedDesk.toggleChooser(); return }
        guard phase == .expanded else { showSessions(); return }
        if !persistent && filePopover.isShown { hide() } else { collapse() }
    }
    private func leaveLauncher() {
        hoverDelay?.cancel()
        hovering = false
        speech.hide()
        if phase != .collapsed || filePopover.isShown { collapse(restoreFocus: false) }
    }
    private func openContext(_ event: NSEvent) {
        guard onPalette != nil || onPaletteSettings != nil else {
            if filePopover.isShown { activateLauncher() } else { expand() }
            return
        }
        hoverDelay?.cancel()
        speech.hide()
        let source = NSWorkspace.shared.frontmostApplication
        let menu = launcherMenu(frontmostID: source?.bundleIdentifier, source: source)
        // The title strip, expanded card and docked icon keep their native menus.
        let point = mark.convert(event.locationInWindow, from: nil)
        let radius = mark.bounds.midX + markInset
        let distance = hypot(point.x - mark.bounds.midX, point.y - mark.bounds.midY)
        guard event.window === panel, !event.modifierFlags.contains(.option), phase != .expanded, dockedDesk == nil,
              distance <= radius,
              let wheel = UniWheel(menu: menu, anchor: mark, radius: radius) else {
            if !menu.items.isEmpty { NSMenu.popUpContextMenu(menu, with: event, for: surface) }
            return
        }
        firstClick = nil
        hovering = false
        setPhase(.collapsed, animate: false)
        self.wheel = wheel
        wheel.onDismiss = { [weak self] in self?.wheel = nil }
        wheel.present()
    }
    func launcherMenu(frontmostID: String?, source: NSRunningApplication? = nil) -> PaletteMenu {
        let menu = PaletteMenu()
        menu.selectionSource = source
        addLauncherItems(to: menu, frontmostID: frontmostID)
        return menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        // The active embedded terminal can change while Uni stays docked.
        menu.removeAllItems()
        addLauncherItems(to: menu, frontmostID: ReportRunningSession.hostID)
    }
    private func addLauncherItems(to menu: NSMenu, frontmostID: String?) {
        addPaletteCommands?(menu)
        if frontmostID == BrowserReportPopover.chromeID, onChromeReport != nil {
            menu.addItem(withTitle: "Find Sessions for Chrome Tab", action: #selector(showChromeMatches), keyEquivalent: "").target = self
        } else if terminalContextActive, let session, let tab, tab.terminalID == frontmostID, !filePopover.isShown {
            let files = menu.addItem(withTitle: "Session Files…", action: #selector(showSessionFiles(_:)), keyEquivalent: "")
            files.target = self
            files.representedObject = session.key
        }
        if onPaletteSettings != nil {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Settings…", action: #selector(openPaletteSettings), keyEquivalent: "").target = self
        }
    }
    @objc private func openPaletteSettings() {
        leaveLauncher()
        onPaletteSettings?()
    }
    @objc private func showChromeMatches() {
        onChromeReport?(prepareSessionMenu())
    }
    @objc private func showSessionFiles(_ sender: NSMenuItem) {
        guard let session, session.key == sender.representedObject as? String else { return }
        showFiles(for: session)
    }
    @objc private func focusSession() {
        guard let session, let tab else { return }
        collapse(restoreFocus: false)
        onFocusSession?(session, tab)
    }

    private func refreshTopics(for session: Session) {
        catalogRequest += 1
        let request = catalogRequest
        filing.engine?.perform(background: true, { service, _ in try service.topicLibrary.load() }) { [weak self] result in
            guard let self, self.catalogRequest == request, self.filePopover.isShown, self.session?.key == session.key,
                  case .success(let catalog) = result else { return }
            self.reflectTopic(session, catalog: catalog)
        }
    }

    func reflectTopic(_ updated: Session, catalog: TopicCatalog) {
        cachedCatalog = catalog
        guard filePopover.isShown, var current = session, current.key == updated.key else { return }
        catalogRequest += 1
        current = catalog.applying(to: current)
        session = current
        folderButton.setFolder(current.cwd); path.stringValue = shortPath(current.cwd)
        filing.display(current, catalog: catalog)
        resizeFiles()
    }

    @objc func expand() {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == BrowserReportPopover.chromeID, onChromeReport != nil {
            showChromeMatches(); return
        }
        guard terminalContextActive, let session else { onUnresolvedSession?(); return }
        showFiles(for: session)
    }
    private func showFiles(for session: Session) {
        speech.hide()
        hoverDelay?.cancel(); hovering = false
        previousApplication = NSWorkspace.shared.frontmostApplication
        setPhase(.collapsed, animate: false)
        filing.display(session, catalog: cachedCatalog)
        artifactBrowser.show(folder: session.cwd, refresh: true)
        resizeFiles()
        filePopover.showFromUnicorn(launcher)
        refreshTopics(for: session)
        artifactBrowser.focusSearch()
        artifactTimer?.invalidate()
        artifactTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.filePopover.isShown else { return }
            if let current = self.session { self.refreshTopics(for: current) }
            self.artifactBrowser.show(folder: self.session?.cwd, refresh: true)
        }
    }
    func collapse(restoreFocus: Bool = true) {
        intro.title = session?.terminalTitle ?? "CCS · Your active work"
        let previous = previousApplication
        let wasKey = filePopover.contentViewController?.view.window?.isKeyWindow == true
        if filePopover.isShown { filePopover.close() }
        else if let menu = displayedMenu { menu.close() }
        else { setPhase(.collapsed) }
        stopLoading()
        if wasKey, restoreFocus, previous?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous?.activate(options: [])
        }
        previousApplication = nil
    }
    @objc private func browseFiles() {
        if let session {
            if persistent { collapse(restoreFocus: false) } else { hide() }
            onBrowseFiles?(session)
        }
    }
    private func resizeFiles() {
        filePopover.contentSize = NSSize(width: 368, height: ceil(stack.fittingSize.height) + 20)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { collapse(); return false }
    private func setPhase(_ value: Phase, animate: Bool = true, duringDrag: Bool = false) {
        guard !drag.isTracking || duringDrag else { return }
        morph?.stop(); morph = nil; morphRevision += 1
        let revision = morphRevision
        launcherPhase = value
        updateMarkHelp()
        NSLayoutConstraint.deactivate(introConstraints + bubbleConstraints)
        intro.isHidden = true; bubble.isHidden = true
        let size: NSSize
        if value == .expanded, let menu = displayedMenu {
            size = NSSize(width: menu.contentSize.width,
                          height: max(compactSide, menu.contentSize.height))
        } else {
            size = NSSize(width: value == .title ? 320 : compactSide, height: compactSide)
        }
        let startFrame = panel.frame, startRadius = cornerRadius, startMarkTop = markTop.constant
        // Give the compact circle equal padding around the unicorn while the firefly overhangs its rim.
        let startInset = surface.backgroundInset
        let startWidth = markWidth.constant
        let endWidth = value == .expanded ? UnicornMenu.headerIconSize : 36 * iconSize.scale
        let startOverhang = indicatorBottom.constant
        let endOverhang: CGFloat = value == .expanded ? 3 : 11.65 * iconSize.scale
        let endInset = value == .collapsed ? compactSide - endWidth - 2 * markInset : 0
        let endRadius = value == .expanded ? 16 : (size.height - endInset) / 2
        let endMarkTop: CGFloat = value == .expanded ? 8 : markInset
        var frame = panel.frame
        frame.origin.x += frame.width - size.width; frame.origin.y += frame.height - size.height; frame.size = size
        if placement == nil, let tab, let primary = NSScreen.screens.first {
            let terminal = NSRect(x: tab.bounds.minX, y: primary.frame.maxY - tab.bounds.maxY, width: tab.bounds.width, height: tab.bounds.height)
            let screen = NSScreen.screens.max { a, b in
                let x = a.frame.intersection(terminal), y = b.frame.intersection(terminal)
                return (x.isNull ? 0 : x.width * x.height) < (y.isNull ? 0 : y.width * y.height)
            } ?? primary
            let visible = screen.visibleFrame
            frame.origin.x = min(max(terminal.maxX - size.width - 16, visible.minX + 12), visible.maxX - size.width - 12)
            frame.origin.y = min(max(terminal.maxY - size.height - 70, visible.minY + 12), visible.maxY - size.height - 12)
        }
        if let placement {
            frame.origin = NSPoint(x: placement.x - size.width, y: placement.y - size.height)
        } else if tab == nil, let screen = NSScreen.main {
            frame.origin = NSPoint(x: screen.visibleFrame.maxX - size.width - 16, y: screen.visibleFrame.maxY - size.height - 50)
        }
        var endMarkTrailing = -endMarkTop
        let startMarkTrailing = markTrailing.constant
        let compact = NSRect(x: frame.maxX - compactSide, y: frame.maxY - compactSide, width: compactSide, height: compactSide)
        if let screen = NSScreen.screens.max(by: {
            let a = $0.frame.intersection(compact), b = $1.frame.intersection(compact)
            return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
        }) {
            let visible = screen.visibleFrame
            if value == .title {
                // Fit the name on one side of the controls. Both endpoints of the animation
                // put the unicorn at the same screen coordinates.
                let right = min(max(compact.maxX, visible.minX + 8 + compactSide), visible.maxX - 8)
                let left = right - compactSide
                let roomLeft = right - (visible.minX + 8), roomRight = visible.maxX - 8 - left
                let growRight = roomLeft < size.width && roomRight > roomLeft
                frame.size.width = min(size.width, growRight ? roomRight : roomLeft)
                frame.origin.x = growRight ? left : right - frame.width
                endMarkTrailing = right - frame.maxX - markInset
                titleLeading.constant = growRight ? compactSide + 4 : 16
                titleTrailing.constant = growRight ? -16 : -compactSide - 4
            }
            frame.origin.x = min(max(frame.minX, visible.minX + 8), visible.maxX - frame.width - 8)
            frame.origin.y = min(max(frame.minY, visible.minY + 8), visible.maxY - size.height - 8)
        }
        let update: (CGFloat) -> Void = { [weak self] progress in
            guard let self, revision == self.morphRevision else { return }
            func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
            let next = NSRect(x: blend(startFrame.minX, frame.minX), y: blend(startFrame.minY, frame.minY),
                              width: blend(startFrame.width, frame.width), height: blend(startFrame.height, frame.height))
            if let menu = self.displayedMenu, let content = menu.contentViewController?.view {
                content.frame = NSRect(x: 0, y: next.height - menu.contentSize.height,
                                       width: menu.contentSize.width, height: menu.contentSize.height)
                content.alphaValue = value == .expanded ? progress : 0
            }
            self.surfaceWidth.constant = next.width; self.surfaceHeight.constant = next.height
            self.markWidth.constant = blend(startWidth, endWidth)
            self.indicatorBottom.constant = blend(startOverhang, endOverhang)
            self.indicatorLeading.constant = -self.indicatorBottom.constant
            self.markTop.constant = blend(startMarkTop, endMarkTop)
            self.markTrailing.constant = blend(startMarkTrailing, endMarkTrailing)
            self.cornerRadius = blend(startRadius, endRadius)
            self.surface.setBackground(radius: self.cornerRadius, lowerLeftInset: blend(startInset, endInset))
            self.panel.setFrame(next, display: true, animate: false)
            self.surface.layoutSubtreeIfNeeded()
            if progress >= 1 {
                self.intro.isHidden = value != .title; self.bubble.isHidden = value != .collapsed
                if value != .expanded { NSLayoutConstraint.activate(value == .title ? self.introConstraints : self.bubbleConstraints) }
                self.surface.layoutSubtreeIfNeeded()
            }
        }
        if animate, panel.isVisible, frame != startFrame, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = Morph(update: update)
            morph = animation
            animation.start()
            // AppKit can suspend display-driven animations while a Space is hidden.
            // Settle the current transition if it missed its final frame.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak animation] in
                guard let self, let animation, self.morph === animation,
                      self.morphRevision == revision, animation.currentProgress < 1 else { return }
                animation.stop()
                animation.currentProgress = 1
            }
        } else { update(1) }
    }
    func setHovering(_ value: Bool) {
        guard terminalContextActive else { return }
        guard wheel == nil, !overviewPresented, !drag.isTracking else { return }
        guard hovering != value else { return }
        hovering = value; hoverDelay?.cancel()
        guard phase != .expanded, panel.isVisible else { return }
        if value {
            guard phase == .collapsed else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.hovering, self.phase == .collapsed, self.panel.isVisible else { return }
                self.setPhase(.title)
            }
            hoverDelay = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        } else if phase == .title { collapse(restoreFocus: false) }
    }
    func contextEnded(_ reason: TerminalSessionMonitor.Dismissal) {
        terminalContextActive = false
        switch reason {
        case .disabled: hide()
        case .tabChanged:
            if persistent { showLauncher(clearSession: true) } else { hide() }
        case .spaceChanged:
            wheel?.dismiss()
            displayedMenu?.close()
            // Collapse in place without replaying the title or changing Spaces.
            stopLoading(); hovering = false
            intro.title = session?.terminalTitle ?? "CCS · Your active work"
            setPhase(.collapsed, animate: false); panel.resignKey()
        case .inactive:
            hovering = false
            if phase == .title { collapse(restoreFocus: false) }
            // A click-opened selector can keep focus; the launcher is otherwise inert.
            if !persistent, NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
               phase != .expanded { hide() }
        }
    }
    private func stopLoading() {
        hoverDelay?.cancel()
        artifactTimer?.invalidate(); artifactTimer = nil; artifactBrowser.cancel()
    }
    func hide() {
        wheel?.dismiss()
        firstClick = nil
        setBrowserLookupIndicator(.hidden)
        displayedMenu?.close(); drag.reset()
        overviewPresented = false
        speech.hide(); terminalContextActive = false
        stopLoading(); hovering = false
        morph?.stop(); morph = nil; morphRevision += 1
        panel.orderOut(nil); previousApplication = nil
    }
}
