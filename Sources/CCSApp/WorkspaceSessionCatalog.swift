import CCSCore

/// A desk keeps the provider's history order and builds its identity index
/// once per snapshot. Live ownership and document references can change
/// independently, so they are inputs when grouping the picker rows.
struct WorkspaceSessionCatalog {
    static let empty = WorkspaceSessionCatalog(HistorySnapshot(sessions: [], issues: [:], installedProviders: []))

    private(set) var sessions: [Session]
    let installedProviders: [Provider]
    let issues: [Provider: String]
    private let keys: [String]
    private let firstIndex: [String: Int]

    init(_ snapshot: HistorySnapshot) {
        sessions = snapshot.sessions
        installedProviders = snapshot.installedProviders
        issues = snapshot.issues
        keys = snapshot.sessions.map(\.key)
        var index = [String: Int](minimumCapacity: keys.count)
        for (offset, key) in keys.enumerated() where index[key] == nil { index[key] = offset }
        firstIndex = index
    }

    func session(for key: String) -> Session? {
        firstIndex[key].map { sessions[$0] }
    }

    mutating func apply(_ catalog: TopicCatalog, to key: String) {
        guard let index = firstIndex[key] else { return }
        sessions[index] = catalog.applying(to: sessions[index])
    }

    struct Choices {
        var open = [(Session, String)]()
        var saved = [(Session, String)]()
        var embedded = [String: Session]()
        var relatedKeys: Set<String>
        var fileActions = [String: ReportReference.Action]()
    }

    func choices(folder: String, topic: SessionTopic?, allSessions: Bool,
                 remembered: String?, origin: String?, active: String?,
                 embeddedKeys: Set<String>, externalKeys: Set<String>,
                 reference: (Session) -> ReportReference?) -> Choices {
        var rows = Choices(relatedKeys: Set([remembered, origin, active].compactMap { $0 }))
        var openOrigin: Int?
        for (offset, key) in keys.enumerated() {
            let session = sessions[offset]
            let ref = reference(session)
            if let ref { rows.fileActions[key] = ref.action }
            let related = ref != nil || key == origin || key == remembered ||
                (topic == nil ? session.cwd == folder : session.topic == topic)
            if related { rows.relatedKeys.insert(key) }
            if embeddedKeys.contains(key) {
                rows.embedded[key] = session
                continue
            }
            guard allSessions || related else { continue }
            let reason: String
            if let ref { reason = ref.action.label }
            else if key == origin { reason = "Opened from this session" }
            else if session.cwd == folder { reason = "Same folder" }
            else { reason = related ? "Related conversation" : "Active session" }

            // Claude reports both interactive and background owners even when
            // Terminal inventory is incomplete. A loaded Codex thread alone
            // does not establish an external owner.
            if externalKeys.contains(key) || (session.provider == .claude && session.live != nil) {
                if key == origin && openOrigin == nil { openOrigin = rows.open.count }
                rows.open.append((session, reason))
            } else if session.isLive || session.isSaved {
                rows.saved.append((session, reason))
            }
        }
        if let index = openOrigin, index > 0 { rows.open.insert(rows.open.remove(at: index), at: 0) }
        return rows
    }
}
