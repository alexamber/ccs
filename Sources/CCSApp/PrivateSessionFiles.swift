import Foundation
import Darwin

/// Bounded, owner-only snapshots keyed by a validated conversation ID.
struct PrivateSessionFiles {
    typealias Reference = WorkspaceSessionHistory.Reference
    let directory: URL
    let limit: Int

    private func file(_ ref: Reference) -> URL {
        directory.appendingPathComponent(ref.provider.rawValue + "-" + ref.id + ".json")
    }

    private func checkDirectory() throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
    }

    func read(_ ref: Reference) throws -> Data? {
        var info = stat()
        if lstat(directory.path, &info) != 0, errno == ENOENT { return nil }
        try checkDirectory()
        let fd = open(file(ref).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, info.st_size <= limit, let data = try handle.read(upToCount: limit + 1), data.count <= limit
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func write(_ data: Data?, for ref: Reference) throws {
        let url = file(ref)
        guard let data else {
            try checkDirectory()
            if unlink(url.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
            return
        }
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
}
