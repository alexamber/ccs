import Foundation
import CCSCore

/// A visit can select an existing embedded client, never launch a process.
struct TopicWorkspaceHistory {
    struct Layout: Codable, Equatable {
        let terminal: Bool
        let sessions: Bool
        let browser: Int?
        let documentWidth: CGFloat
        let pairedWidth: CGFloat?
        let stackedWidth: CGFloat?
        let listWidth: CGFloat?
        let listHeight: CGFloat?
    }

    struct Entry: Codable {
        let root: String
        let session: String?
        let layout: Layout

        // An explicit session selection must reveal its terminal. On automatic
        // startup only the exact saved conversation inherits a hidden pane.
        func revealTerminal(for key: String, restoring: Bool) -> Bool {
            !restoring || session != key || layout.terminal
        }
    }

    let defaults: UserDefaults
    private let key = "workspace.topicLayout.v1"

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func remember(in folder: String, session: String?, layout: Layout) {
        let root = physicalPath(folder)
        let stable = session.flatMap { WorkspaceSessionHistory.Reference($0)?.key }
        let entry = Entry(root: root, session: stable, layout: layout)
        let recent = [entry] + entries.filter { $0.root != root }.prefix(99)
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: key) }
    }

    func entry(in folder: String) -> Entry? {
        let root = physicalPath(folder)
        return entries.first { $0.root == root }
    }
}
