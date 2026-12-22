import Darwin
import Foundation

/// A resumable provider thread can live in Ask history until the user opens
/// or keeps it in CCS. Older sessions have no marker and remain visible.
package struct UniSessionVisibility {
    package static let markerName = ".ccs-asks-only"
    let rootPath: String
    private let prefix: String

    init(environment: [String: String]) {
        rootPath = URL(fileURLWithPath: environment["HOME"] ?? CCSPaths.home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Ask Uni/Sessions", isDirectory: true).path
        prefix = rootPath + "/"
    }

    func ownsDirectory(_ path: String) -> Bool {
        guard path.hasPrefix(prefix) else { return false }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        return UUID(uuidString: directory.lastPathComponent) != nil && directory.deletingLastPathComponent().path == rootPath
    }

    func isAsksOnly(_ session: Session) -> Bool {
        guard session.topic == nil, ownsDirectory(session.cwd) else { return false }
        var info = stat()
        guard lstat(session.cwd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        return lstat(session.cwd + "/" + Self.markerName, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
}
