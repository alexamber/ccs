import Foundation
import Darwin
import CCSCore

/// Only explicitly queued reviews are recoverable. Terminal input and the
/// decision to attach a comment to the next prompt never enter the snapshot.
final class ReviewNoteRecovery {
    typealias Reference = WorkspaceSessionHistory.Reference
    private struct Snapshot: Codable {
        let key: String
        let notes: [ReviewNotes.Note]
    }
    private let io = DispatchQueue(label: "ccs.review-comments", qos: .utility)
    private let files: PrivateSessionFiles
    private let defaults: UserDefaults

    init(directory: URL = URL(fileURLWithPath: CCSPaths.home).appendingPathComponent(".local/state/ccs/review-comments-v1"),
         defaults: UserDefaults = .standard) {
        files = PrivateSessionFiles(directory: directory, limit: 4 * 1024 * 1024)
        self.defaults = defaults
    }

    private func discarded(_ ref: Reference) -> String { "discardedReview." + ref.key }

    func load(_ ref: Reference) throws -> [ReviewNotes.Note] {
        try io.sync {
            if defaults.bool(forKey: discarded(ref)) { return [] }
            guard let data = try files.read(ref) else { return [] }
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            guard snapshot.key == ref.key, snapshot.notes.allSatisfy({ note in
                let source = note.selection
                if let anchor = source.anchor {
                    guard (0...Int64(Int32.max)).contains(anchor.section), (0...Int(Int32.max)).contains(anchor.offset) else { return false }
                }
                return source.url.isFileURL && !source.excerpt.isEmpty && !note.comment.isEmpty
            }) else { throw CocoaError(.fileReadCorruptFile) }
            return snapshot.notes
        }
    }

    private func write(_ notes: [ReviewNotes.Note], for ref: Reference) throws {
        let data = notes.isEmpty ? nil : try JSONEncoder().encode(Snapshot(key: ref.key, notes: notes))
        try files.write(data, for: ref)
    }

    func save(_ notes: [ReviewNotes.Note], for ref: Reference, removed: Bool, completion: @escaping (Bool) -> Void) {
        io.async { [self] in
            do {
                try write(notes, for: ref)
                defaults.removeObject(forKey: discarded(ref))
                DispatchQueue.main.async { completion(true) }
            } catch {
                // Don't restore already sent or explicitly removed comments if
                // the older snapshot could not be replaced or deleted.
                if removed { defaults.set(true, forKey: discarded(ref)) }
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    func flush() { io.sync {} }
}
