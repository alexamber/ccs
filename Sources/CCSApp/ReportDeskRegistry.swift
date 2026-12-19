import AppKit
import CCSCore

protocol ReportWorkspace: AnyObject {
    var isOpen: Bool { get }
    var lastFocused: ContinuousClock.Instant { get }
    var isOnActiveSpace: Bool { get }
    var workspaceScreen: NSScreen? { get }
    var sessions: ReportSessionStore { get set }
    var onClose: (() -> Void)? { get set }
    func bringForward()
    func open(_ url: URL, nearby: [URL], sharedFolder: String?, origin: String?, screen: NSScreen?) -> Bool
}

extension ReportDesk: ReportWorkspace {}

/// One window per active display and Space. Running terminals outlive report
/// windows and can be reattached without starting a second interactive client.
final class ReportDeskRegistry {
    let sessions = ReportSessionStore()
    private var desks: [ReportWorkspace] = []
    private let makeDesk: () -> ReportWorkspace
    var onWorkspacePresenceChange: ((Bool) -> Void)?
    func forEachDesk(_ action: (ReportDesk) -> Void) { desks.compactMap { $0 as? ReportDesk }.forEach(action) }
    var hasWorkspace: Bool { desks.contains { $0.isOpen } }

    init(makeDesk: @escaping () -> ReportWorkspace) { self.makeDesk = makeDesk }

    /// A selection during restoration should focus the verified client as
    /// soon as it starts, without launching a second copy.
    func focusEmbedded(sessionKey: String) -> Bool {
        if sessions.deferFocusIfPending(sessionKey, activate: { [weak self] in
            _ = self?.focusEmbedded(sessionKey: sessionKey)
        }) { return true }
        guard let item = sessions.session(sessionKey) else { return false }
        if let owner = item.owner { owner.focusEmbedded(item); return true }
        guard let screen = NSScreen.main else { return true }
        let visible = item.artifactVisible
        if let url = item.report, ReportDesk.supported(url), open(url, nearby: [], screen: screen),
           let desk = currentDesk(screen) as? ReportDesk {
            desk.focusEmbedded(item)
            if !visible && desk.artifactVisible { desk.toggleArtifact() }
        } else if let desk = terminalDesk(screen) {
            desk.openTerminal(folder: URL(fileURLWithPath: item.folder, isDirectory: true), screen: screen, destination: .running(item))
        }
        return true
    }

    var focusedSession: ReportRunningSession? { desks.compactMap { ($0 as? ReportDesk)?.focusedSession }.first }

    func presentSessionPicker(repeatedHotkey: Bool) -> Bool {
        // Each desk checks its key window, including while its picker is open.
        for case let desk as ReportDesk in desks {
            if desk.presentSessionPicker(repeatedHotkey: repeatedHotkey) { return true }
        }
        return false
    }

    private func currentDesk(_ screen: NSScreen) -> ReportWorkspace? {
        desks.first { $0.isOpen && $0.isOnActiveSpace && $0.workspaceScreen == screen }
    }

    private func newDesk() -> ReportWorkspace {
        let desk = makeDesk()
        desk.sessions = sessions
        desk.onClose = { [weak self, weak desk] in
            guard let self, let index = self.desks.firstIndex(where: { $0 === desk }) else { return }
            self.desks.remove(at: index)
            if self.desks.isEmpty { self.onWorkspacePresenceChange?(false) }
        }
        desks.append(desk)
        // Change policy before bringing the first window forward so it can own the menu bar.
        if desks.count == 1 { onWorkspacePresenceChange?(true) }
        return desk
    }

    private func terminalDesk(_ screen: NSScreen) -> ReportDesk? {
        if let existing = currentDesk(screen) as? ReportDesk { return existing }
        let desk = newDesk()
        guard let terminal = desk as? ReportDesk else { desk.onClose?(); return nil }
        return terminal
    }

    func startSessionInOpenWorkspace(on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main, let desk = currentDesk(screen) as? ReportDesk else { return }
        desk.choose("new")
    }

    func openWorkspace(on screen: NSScreen?) {
        // The menu returns to the user's workspace even when its full-screen
        // Space is offscreen. Only a fresh workspace needs a destination display.
        if let desk = desks.lazy.filter(\.isOpen).max(by: { $0.lastFocused < $1.lastFocused }) {
            desk.bringForward()
            return
        }
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk(screen) else { return }
        desk.openTerminal(folder: FileManager.default.homeDirectoryForCurrentUser, screen: screen, scratch: true)
    }

    func openFromPicker(_ request: WorkspaceLaunch, screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        switch request {
        case .resume(let session):
            _ = openSession(session, screen: screen)
        case .new(let start):
            let directory = start.directory
            terminalDesk(screen)?.openTerminal(folder: directory ?? FileManager.default.homeDirectoryForCurrentUser,
                                               screen: screen, destination: .launch(request, attachHere: false), scratch: directory == nil)
        }
    }

    func newSession(in directory: URL, screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk(screen) else { return }
        let start = WorkspaceStart.folder(directory.path, desk.newProvider)
        desk.openTerminal(folder: directory, screen: screen, destination: .launch(.new(start), attachHere: true))
    }

    func openSession(_ session: Session, screen: NSScreen?, attachHere: Bool = false) -> Bool {
        if focusEmbedded(sessionKey: session.key) { return true }
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk(screen) else { return false }
        desk.openTerminal(folder: URL(fileURLWithPath: session.cwd, isDirectory: true), screen: screen,
                          destination: .launch(.resume(session), attachHere: attachHere))
        return true
    }

    @discardableResult
    func open(_ url: URL, nearby: [URL], sharedFolder: String? = nil, origin: String? = nil, screen: NSScreen?) -> Bool {
        guard url.isFileURL, ArtifactDocumentPreview.supportedExtensions.contains(url.pathExtension.lowercased()), let screen = screen ?? NSScreen.main else { return false }
        if let key = origin ?? sessions.remembered(for: url), let item = sessions.session(key), let owner = item.owner {
            let opened = owner.open(url, nearby: nearby, sharedFolder: sharedFolder, origin: key, screen: owner.workspaceScreen)
            if opened { owner.focusEmbedded(item) }
            return opened
        }
        if let desk = currentDesk(screen) {
            return desk.open(url, nearby: nearby, sharedFolder: sharedFolder, origin: origin, screen: screen)
        }
        let desk = newDesk()
        guard desk.open(url, nearby: nearby, sharedFolder: sharedFolder, origin: origin, screen: screen) else {
            desk.onClose?()
            return false
        }
        return true
    }

    @discardableResult
    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool {
        sessions.stopAll(completion: completion)
    }
}
