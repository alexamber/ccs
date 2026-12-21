import Foundation
import CCSCore

/// Only user choices belong here. A document inferred from tool history must
/// not become a permanent preference just because it happened to be visible.
struct SessionReadingHistory {
    struct Entry: Codable {
        let key: String
        let folder: String
        let place: TopicReadingHistory.Place? // nil is an explicit Clear Document
    }

    let defaults: UserDefaults
    private let key = "workspace.sessionDocuments.v1"

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func remember(_ place: TopicReadingHistory.Place?, for item: ReportRunningSession) {
        guard !item.key.hasPrefix("codex:local-") else { return }
        let entry = Entry(key: item.key, folder: physicalPath(item.folder), place: place)
        let previous = entries
        let recent = [entry] + previous.filter { $0.key != item.key }.prefix(199)
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: key) }
    }

    func entry(for session: Session) -> Entry? {
        guard let entry = entries.first(where: { $0.key == session.key }),
              entry.folder == physicalPath(session.cwd) else { return nil }
        return entry
    }

    static func permits(_ url: URL, for session: Session, catalog: TopicCatalog?) -> Bool {
        guard url.isFileURL, ReportDesk.supported(url) else { return false }
        let file = physicalPath(url.path)
        if let owner = catalog?.topics.first(where: { file.hasPrefix($0.folder + "/") }) {
            return owner == session.topic
        }
        let root = physicalPath(session.cwd)
        return root != "/" && (file.hasPrefix(root + "/") ||
            session.topic.map { file.hasPrefix($0.folder + "/") } == true)
    }
}
