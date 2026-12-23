import AppKit
import CCSCore

protocol ReportWorkspace: AnyObject {
    var isOpen: Bool { get }
    var workspaceScreen: NSScreen? { get }
    var sessions: ReportSessionStore { get set }
    var onClose: (() -> Void)? { get set }
    func bringForward()
    func open(_ url: URL, nearby: [URL], sharedFolder: String?, origin: String?, screen: NSScreen?) -> Bool
}

extension ReportDesk: ReportWorkspace {}

/// The app owns one workspace, including when its window is minimized or
/// on another Space. The session store survives closing that window.
final class ReportDeskRegistry {
    let sessions = ReportSessionStore()
    private var workspace: ReportWorkspace?
    private let makeDesk: () -> ReportWorkspace
    var onWorkspacePresenceChange: ((Bool) -> Void)?
    var desk: ReportDesk? { workspace as? ReportDesk }
    var hasWorkspace: Bool { workspace?.isOpen == true }

    init(makeDesk: @escaping () -> ReportWorkspace) { self.makeDesk = makeDesk }

    /// A selection during restoration should focus the verified client as
    /// soon as it starts, without launching a second copy.
    func focusEmbedded(sessionKey: String, restoring: Bool = false) -> Bool {
        if sessions.deferFocusIfPending(sessionKey, activate: { [weak self] in
            _ = self?.focusEmbedded(sessionKey: sessionKey, restoring: restoring)
        }) { return true }
        guard let item = sessions.session(sessionKey) else { return false }
        if let desk, desk.isOpen {
            desk.focusEmbedded(item)
        } else if let screen = NSScreen.main {
            terminalDesk()?.openTerminal(folder: URL(fileURLWithPath: item.folder, isDirectory: true),
                                         screen: screen, destination: .running(item, restoring: restoring))
        }
        return true
    }

    var focusedSession: ReportRunningSession? { desk?.focusedSession }

    func presentSessionPicker(repeatedHotkey: Bool) -> Bool {
        desk?.presentSessionPicker(repeatedHotkey: repeatedHotkey) ?? false
    }

    private func acquire() -> ReportWorkspace {
        if let workspace { return workspace }
        let created = makeDesk()
        created.sessions = sessions
        created.onClose = { [weak self, weak created] in
            guard let self, let created, self.workspace === created else { return }
            self.workspace = nil
            self.onWorkspacePresenceChange?(false)
        }
        // Publish the window before changing activation policy. A synchronous
        // reopen during activation must see the same owner.
        workspace = created
        onWorkspacePresenceChange?(true)
        return created
    }

    private func terminalDesk() -> ReportDesk? {
        let workspace = acquire()
        guard let desk = workspace as? ReportDesk else {
            if !workspace.isOpen { workspace.onClose?() }
            return nil
        }
        return desk
    }

    func openWorkspace(on screen: NSScreen?) {
        if let workspace {
            workspace.bringForward()
            return
        }
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk() else { return }
        desk.openTerminal(folder: FileManager.default.homeDirectoryForCurrentUser, screen: screen, scratch: true)
    }

    func openFromPalette(_ request: WorkspaceLaunch, screen: NSScreen?) {
        guard case .new(.dated) = request else { openFromPicker(request, screen: screen); return }
        // Let the nonactivating palette finish relinquishing keyboard focus
        // before making the workspace key, including an already-open window.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.sessions.terminating else { return }
            self.openFromPicker(request, screen: screen)
        }
    }

    func openFromPicker(_ request: WorkspaceLaunch, screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        switch request {
        case .resume(let session):
            _ = openSession(session, screen: screen)
        case .new(let start):
            let directory = start.directory
            terminalDesk()?.openTerminal(folder: directory ?? FileManager.default.homeDirectoryForCurrentUser,
                                               screen: screen, destination: .launch(request, attachHere: false), scratch: directory == nil)
        }
    }

    func newSession(in directory: URL, screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk() else { return }
        let start = WorkspaceStart.folder(directory.path, desk.newProvider)
        desk.openTerminal(folder: directory, screen: screen, destination: .launch(.new(start), attachHere: true))
    }

    func openSession(_ session: Session, screen: NSScreen?, attachHere: Bool = false, continuingAsk: Bool = false) -> Bool {
        if focusEmbedded(sessionKey: session.key) {
            if continuingAsk && !attachHere { sessions.markAskContinuation(session.key) }
            return true
        }
        guard let screen = screen ?? NSScreen.main, let desk = terminalDesk() else { return false }
        desk.openTerminal(folder: URL(fileURLWithPath: session.cwd, isDirectory: true), screen: screen,
                          destination: .launch(.resume(session), attachHere: attachHere), continuingAsk: continuingAsk)
        return true
    }

    @discardableResult
    func open(_ url: URL, nearby: [URL], sharedFolder: String? = nil, origin: String? = nil, screen: NSScreen?) -> Bool {
        guard url.isFileURL, ArtifactDocumentPreview.supportedExtensions.contains(url.pathExtension.lowercased()),
              let screen = workspace?.workspaceScreen ?? screen ?? NSScreen.main else { return false }
        let desk = acquire()
        let key = origin ?? sessions.remembered(for: url)
        guard desk.open(url, nearby: nearby, sharedFolder: sharedFolder, origin: key, screen: screen) else {
            if !desk.isOpen { desk.onClose?() }
            return false
        }
        if let key, let item = sessions.session(key), let owner = item.owner { owner.focusEmbedded(item) }
        return true
    }

    @discardableResult
    func prepareForTermination(asks: [Task<Void, Never>] = [], _ completion: @escaping () -> Void) -> Bool {
        if hasWorkspace { desk?.saveReadingPosition() }
        return sessions.stopAll(asks: asks, completion: completion)
    }
}
