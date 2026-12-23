import CCSCore
import Foundation

public struct PaletteEntry: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let snippet: String
    public let date: Date
    public let provider: CCSCore.Provider?
    public let nativeKey: String?
    public let asksOnly: Bool
    public let quick: Bool
    public let pinned: Bool
    public let running: Bool
    public let unread: Bool
    public let failed: Bool
    public let draft: Bool
    public let promoted: Bool

    public init(id: UUID, title: String, snippet: String, date: Date, provider: CCSCore.Provider? = nil,
                nativeKey: String? = nil, asksOnly: Bool = false, quick: Bool = false, pinned: Bool = false, running: Bool = false,
                unread: Bool = false, failed: Bool = false, draft: Bool = false, promoted: Bool = false) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.date = date
        self.provider = provider
        self.nativeKey = nativeKey
        self.asksOnly = asksOnly
        self.quick = quick
        self.pinned = pinned
        self.running = running
        self.unread = unread
        self.failed = failed
        self.draft = draft
        self.promoted = promoted
    }
}

extension UniController {
    package func paletteHistory() -> PaletteHistory { PaletteHistory(model) }
    public func historyEntries(_ query: String, providers: [CCSCore.Provider], topic: SessionTopic?) -> [PaletteEntry] {
        model.historyEntries(query, providers: providers, topic: topic)
    }
}

extension Workspace {
    /// Browsing the palette never changes the open thread, its selection, or the unread count.
    func historyEntries(_ query: String, providers: [CCSCore.Provider], topic: SessionTopic?) -> [PaletteEntry] {
        PaletteHistory(self).entries(query, providers: providers, topic: topic)
    }
}

/// A value snapshot keeps filtering off AppKit's event loop. Never capture
/// the live workspace or the tasks behind in-flight conversations.
package struct PaletteHistory {
    private let conversations: [UUID: Conversation]
    private let inputs: [UUID: (id: UUID, draft: Draft, date: Date)]
    private let failures, unread, pendingPromotions, jobs: Set<UUID>
    private let live: [UUID: Session]
    private let preferences: UniPreferences
    private let preferred: UniProvider

    @MainActor init(_ model: Workspace) {
        conversations = model.conversations
        inputs = Dictionary(uniqueKeysWithValues: model.paletteDrafts().map { ($0.id, $0) })
        failures = model.failedIDs.union(model.waitingIDs)
        unread = model.unread
        pendingPromotions = model.pendingPromotions
        jobs = Set(model.jobs.keys)
        live = model.inFlight
        preferences = model.preferences
        preferred = model.preferred
    }

    package var count: Int { conversations.count + inputs.count }
    package var hasLongThreads: Bool {
        conversations.values.contains { $0.turns.count > 8 || $0.turns.contains { $0.context.utf8.count + $0.answer.summary.utf8.count > 8_192 } }
    }

    package func entries(_ query: String, providers: [CCSCore.Provider], topic: SessionTopic?) -> [PaletteEntry] {
        guard !providers.isEmpty else { return [] }
        let query = query.trimmed
        let now = Date()
        let ids = Set(conversations.keys).union(inputs.keys)
        return ids.compactMap { id -> PaletteEntry? in
            if Task.isCancelled { return nil }
            let thread = conversations[id]
            let input = inputs[id]?.draft
            if let topic, thread?.topicFolder != topic.folder { return nil }
            let choice = input?.provider ?? preferences.provider
            let provider = live[id]?.provider ?? (thread == nil
                ? CCSCore.Provider(rawValue: (choice == .follow ? preferred : choice).rawValue)
                : thread?.provider)
            if let provider, !providers.contains(provider) { return nil }

            let running = jobs.contains(id)
            let failed = failures.contains(id)
            let unseen = unread.contains(id)
            let attention = running || failed || unseen
            let retention = thread?.retention ?? input?.retention ?? preferences.retention
            if retention == .temporary && !attention { return nil }
            if !attention, input == nil, thread?.expired(at: now, days: preferences.quickDays) == true { return nil }

            let title = thread?.title ?? input?.quickAction ?? input?.label ?? ""
            guard let snippet = paletteSnippet(thread, input: input, title: title, query: query) else { return nil }
            return PaletteEntry(id: id, title: title, snippet: snippet,
                                date: inputs[id]?.date ?? thread?.updated ?? .distantPast,
                                provider: provider, nativeKey: live[id]?.key ?? thread?.nativeKey, asksOnly: thread?.asksOnly == true,
                                quick: retention == .quick && !attention && input == nil, pinned: thread?.pinned == true,
                                running: running, unread: unseen, failed: failed, draft: input != nil && !running,
                                promoted: pendingPromotions.contains(id))
        }.sorted { lhs, rhs in
            if lhs.failed != rhs.failed { return lhs.failed }
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func paletteSnippet(_ thread: Conversation?, input: Draft?, title: String, query: String) -> String? {
        let question = input?.quickAction ?? input?.question ?? thread?.workspaceRequest?.question
        var match: String?
        if !query.isEmpty {
            // Search a copy so terms can span a previous answer and an unsent follow-up.
            var searchable = thread ?? Conversation()
            for index in searchable.turns.indices where searchable.turns[index].quickAction != nil {
                searchable.turns[index].question = ""
            }
            if let input {
                searchable.turns.append(Turn(question: question ?? "", context: input.context,
                                             answer: Answer(summary: ""), origin: input.origin))
            }
            guard let hit = Archive.snippet(searchable, query: query) else { return nil }
            match = hit
        }
        let last = thread?.turns.last
        if let request = thread?.workspaceRequest, request.pending || match == nil {
            let provider = thread?.provider?.title ?? "CCS"
            let action = (request.pending ? "Continue in " : "Open in ") + provider + " ↗"
            if let match, match != title { return action + "  ·  " + match }
            return action
        }
        for candidate in [match, question, input?.context, last?.answer.summary, input?.origin, last?.origin] {
            guard let candidate else { continue }
            let line = String(candidate.prefix(200)).singleLine.clipped(155)
            if !line.isEmpty && line.clipped(98) != title { return line }
        }
        return ""
    }
}
