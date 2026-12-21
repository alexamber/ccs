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
    private let directory: URL
    private let defaults: UserDefaults
    private let limit = 4 * 1024 * 1024

    init(directory: URL = URL(fileURLWithPath: CCSPaths.home).appendingPathComponent(".local/state/ccs/review-comments-v1"),
         defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
    }

    private func file(_ ref: Reference) -> URL {
        directory.appendingPathComponent(ref.provider.rawValue + "-" + ref.id + ".json")
    }

    private func checkDirectory() throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
    }

    private func discarded(_ ref: Reference) -> String { "discardedReview." + ref.key }

    func load(_ ref: Reference) throws -> [ReviewNotes.Note] {
        try io.sync {
            if defaults.bool(forKey: discarded(ref)) { return [] }
            var info = stat()
            if lstat(directory.path, &info) != 0, errno == ENOENT { return [] }
            try checkDirectory()
            let fd = open(file(ref).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0, errno == ENOENT { return [] }
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                  info.st_size <= limit, let data = try handle.read(upToCount: limit + 1), data.count <= limit
            else { throw CocoaError(.fileReadCorruptFile) }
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
        let url = file(ref)
        if notes.isEmpty {
            try checkDirectory()
            if unlink(url.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
            return
        }
        let data = try JSONEncoder().encode(Snapshot(key: ref.key, notes: notes))
        guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try checkDirectory()
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(temporary.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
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
