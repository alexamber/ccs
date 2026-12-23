import Foundation
import CCSCore

/// The provider ID is assigned asynchronously. Until then only the local Ask
/// UUID identifies the job. Synthetic row keys must never reach a provider.
struct WorkspaceAsk {
    var session: Session
    var visible: Bool
    var stopped = false
    let retention: Retention
    let started: Date

    init(id: UUID, draft: Draft, previous: Conversation?, provider: CCSCore.Provider, plan: UniPlan, now: Date) {
        started = now
        retention = plan.retention
        visible = retention == .saved && !plan.asksOnly
        let question = draft.question.trimmed.singleLine.clipped(98)
        session = Session(id: previous?.sessionID ?? "ask-" + id.uuidString,
                          cwd: previous?.directory ?? "", mtime: now.timeIntervalSince1970,
                          title: question.isEmpty ? (previous?.title ?? "Ask Uni") : question,
                          turns: previous?.turns.count ?? 0, provider: provider)
    }
}

extension Workspace {
    func workspaceSession(for id: UUID) -> Session? {
        guard let run = runs[id] else { return nil }
        var session = run.session
        if let native = inFlight[id] {
            session.id = native.id
            session.cwd = native.cwd
        } else if let item = conversations[id], let nativeID = item.sessionID, let folder = item.directory {
            session.id = nativeID
            session.cwd = folder
            session.turns = item.turns.count
        }
        session.status = waitingIDs.contains(id) ? "waiting" : jobs[id] != nil ? "active" :
            warnings[id] != nil ? "error" : run.stopped ? "stopped" : "ready"
        session.last = run.stopped ? "Stopped" : progress[id] ?? "Ask Uni"
        return session
    }

    var workspaceSessions: [Session] {
        runs.compactMap { id, run -> Session? in
            guard run.visible, let row = workspaceSession(for: id), !ownsSession(row.key) else { return nil }
            return row
        }.sorted { $0.mtime > $1.mtime }
    }

    func workspaceAskID(for key: String) -> UUID? {
        runs.first { id, run in
            run.visible && (workspaceSession(for: id)?.key == key || run.session.key == key)
        }?.key
    }

    /// Publishing the row and focusing it are separate operations. Keep this
    /// turn's original retention and tool access until the provider returns.
    @discardableResult
    func revealRun(_ id: UUID, explicit: Bool = false) -> Bool {
        guard let run = runs[id], run.retention != .temporary else { return false }
        if run.visible { return true }
        guard run.retention == .saved || explicit else { return false }
        do {
            if run.retention == .saved {
                _ = try archive.prepareSession(id, asksOnly: false)
                if let thread = conversations[id], thread.asksOnly, !retain(thread) { return false }
            }
            runs[id]?.visible = true
            onStatus()
            onChanged()
            return true
        } catch {
            reportOpenFailure(id, message: error.localizedDescription)
            return false
        }
    }

    func markViewedInWorkspace(_ id: UUID) {
        viewedAsk = id
        acknowledgeWorkspace(id)
    }

    func endViewingInWorkspace(_ id: UUID) {
        if viewedAsk == id { viewedAsk = nil }
    }

    func returnToAsk(_ id: UUID) {
        guard conversations[id] != nil || drafts[id] != nil else { return }
        open(id)
        presented()
    }
}

extension UniController {
    package var workspaceSessions: [Session] { model.workspaceSessions }
    package func workspaceAskID(for key: String) -> UUID? { model.workspaceAskID(for: key) }
    /// Closing a finished result releases the live row. Its saved transcript
    /// stays searchable. An active turn must remain reachable for decisions.
    package func closeWorkspaceAsk(_ id: UUID) {
        guard model.jobs[id] == nil, !model.waitingIDs.contains(id), model.runs[id]?.visible == true else { return }
        model.runs[id] = nil
        model.onChanged()
    }

    package func workspaceFocused() {
        if let id = model.viewedAsk { model.acknowledgeWorkspace(id) }
    }
}
