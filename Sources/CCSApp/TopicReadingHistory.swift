import Foundation
import CCSCore

/// A saved path is a preference among the current scan's results. It never
/// grants access to a file, links another folder or starts a terminal.
struct TopicReadingHistory {
    /// The reader stores an offset within a bounded text section. No document
    /// contents or excerpts are needed to return to the same passage.
    struct Bookmark: Codable, Equatable {
        let stamp: ArtifactStamp
        let section: Int64
        let offset: Int
        let rendered: Bool
        var htmlScroll: CGPoint? = nil
    }

    struct Place: Codable {
        let document: URL
        let source: Bool
        let visible: Bool
        var bookmark: Bookmark? = nil
    }

    private struct Entry: Codable {
        let root: String
        let relative: String
        let source: Bool
        let visible: Bool
        let bookmark: Bookmark?
    }

    let defaults: UserDefaults
    private let key = "workspace.topicDocuments.v1"

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    var lastDocumentNames: [String: String] {
        entries.reduce(into: [:]) { names, entry in
            names[entry.root] = (entry.relative as NSString).lastPathComponent
        }
    }

    func remember(_ place: Place, in folder: String) {
        let root = physicalPath(folder)
        let file = physicalPath(place.document.path)
        guard file.hasPrefix(root + "/"), ReportDesk.supported(place.document) else { return }
        let entry = Entry(root: root, relative: String(file.dropFirst(root.count + 1)),
                          source: place.source, visible: place.visible, bookmark: place.bookmark)
        let recent = [entry] + entries.filter { $0.root != root }.prefix(99)
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: key) }
    }

    func clear(in folder: String) {
        let root = physicalPath(folder)
        if let data = try? JSONEncoder().encode(entries.filter { $0.root != root }) { defaults.set(data, forKey: key) }
    }

    func place(in folder: String, candidates: [URL]) -> Place? {
        let root = physicalPath(folder)
        guard let entry = entries.first(where: { $0.root == root }),
              let match = candidates.first(where: { $0.path == root + "/" + entry.relative }),
              ReportDesk.supported(match), physicalPath(match.path).hasPrefix(root + "/") else { return nil }
        return Place(document: match, source: entry.source, visible: entry.visible, bookmark: entry.bookmark)
    }
}
