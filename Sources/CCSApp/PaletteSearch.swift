import Foundation
import CCSCore
import CCSAskUni

enum PaletteScope: String, CaseIterable {
    case all = "All", chats = "Chats", asks = "Asks", topics = "Topics", files = "Files"

    var prefix: String {
        switch self {
        case .all: return ""
        case .chats: return "chat:"
        case .asks: return "ask:"
        case .topics: return "topic:"
        case .files: return "file:"
        }
    }
}

struct PaletteQuery: Equatable {
    let scope: PaletteScope
    let text: String
    let prefixed: Bool
    var active: Bool { scope != .all || !text.isEmpty }
    var chats: Bool { scope == .all || scope == .chats }
    var asks: Bool { chats || scope == .asks }
    var files: Bool { scope == .all || scope == .files }
    var topics: Bool { scope == .all || scope == .topics }

    init(_ raw: String, filter: PaletteScope = .all, compact: Bool = true) {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if compact, let split = input.firstIndex(of: ":") {
            let prefix = input[...split].lowercased()
            if let type = PaletteScope.allCases.first(where: { $0.prefix == prefix }) {
                scope = type
                text = String(input[input.index(after: split)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                prefixed = true
                return
            }
        }
        scope = compact ? filter : .all
        text = input
        prefixed = false
    }
}

/// One result per query and history version. Updating file progress must not
/// restart a full conversation scan or update the table with an older query.
final class PaletteHistorySearch {
    struct Matches {
        var native: [SessionRow] = []
        var local: [PaletteEntry] = []
    }
    private struct Key: Equatable {
        let text: String
        let providers: [Provider]
        let folder: String?
        let includeChats: Bool
    }
    private var key: Key?
    private var value = Matches()
    private var work: Task<Void, Never>?
    private var revision = 0
    var searching: Bool { work != nil }
    deinit { work?.cancel() }

    func invalidate(keepResults: Bool = false) {
        revision += 1
        work?.cancel(); work = nil
        if !keepResults { key = nil; value = Matches() }
    }

    private var completedRevision = -1

    func search(_ text: String, sessions: [Session], providers: [Provider], topic: SessionTopic?,
                includeChats: Bool = true, snapshot: @autoclosure () -> PaletteHistory,
                publish: @escaping () -> Void) -> Matches {
        let next = Key(text: text, providers: providers, folder: topic?.folder, includeChats: includeChats)
        if key == next && (searching || completedRevision == revision) { return value }
        invalidate(keepResults: key == next)
        key = next
        let history = snapshot()
        let candidates = includeChats ? sessions : []
        let current = revision
        let scan = {
            let native = candidates.compactMap { session -> SessionRow? in
                guard !Task.isCancelled, session.matches(text, includeTopicName: false) else { return nil }
                return SessionRow(session: session)
            }.sorted { ($0.session?.mtime ?? 0) > ($1.session?.mtime ?? 0) }
            return Matches(native: native, local: history.entries(text, providers: providers, topic: topic))
        }
        // Tiny live lists are cheaper to filter than dispatch. Larger inventories
        // use cancellable work, including any query against lengthy chat turns.
        if candidates.count + history.count < 48 && !history.hasLongThreads {
            value = scan()
            completedRevision = current
        } else {
            work = Task { @MainActor [weak self] in
                let job = Task.detached(priority: .userInitiated, operation: scan)
                let result = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
                guard let self, !Task.isCancelled, current == self.revision else { return }
                self.work = nil
                self.value = result
                self.completedRevision = current
                publish()
            }
        }
        return value
    }
}
