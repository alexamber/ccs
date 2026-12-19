import Darwin
import Foundation

public struct SessionTopic: Codable, Equatable {
    public let name: String
    public let folder: String

    public var brief: URL { URL(fileURLWithPath: folder).appendingPathComponent("BRIEF.md") }

    func checkFolder() throws {
        guard WorkspaceIdentity(folder) != nil, physicalPath(folder) == folder else {
            throw CCSError.message("The topic folder is missing or has moved. Restore it before filing.")
        }
    }

    public func context() throws -> String {
        try checkFolder()
        var result = "CCS topic: \(name)\nTopic folder: \(folder)\nShared brief: \(brief.path)"
        guard FileManager.default.fileExists(atPath: brief.path) else { return result }
        let fd = open(brief.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CCSError.message("Cannot read the topic brief at \(brief.path).") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CCSError.message("The topic brief must be a regular file.")
        }
        let data = try handle.read(upToCount: 32769) ?? Data()
        result += "\n\n" + String(decoding: data.prefix(32768), as: UTF8.self)
        if data.count > 32768 { result += "\n[More in BRIEF.md]" }
        return result
    }
}

struct WorkspaceIdentity: Codable, Equatable {
    var device: Int32
    var inode: UInt64

    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        device = info.st_dev; inode = info.st_ino
    }
}

struct TopicMove: Codable {
    let source: String
    let destination: String
    let identity: WorkspaceIdentity
    var finished = false
    var commandSent: Date?
}

struct TopicMembership: Codable {
    var name: String
    var folder: String?
    var move: TopicMove?
    var contextDelivered: Bool?
    var undoing: Bool?
    var failure: String?
}

public struct TopicCatalog: Codable {
    // Previous versions persisted a topic list. It is read only to resolve
    // old memberships that have a name but no absolute folder.
    fileprivate var legacyTopics = [SessionTopic]()
    public fileprivate(set) var topics = [SessionTopic]()
    // Discovery state belongs to this read, never to the saved memberships.
    public fileprivate(set) var rootPath: String?
    public fileprivate(set) var discoveryIssue: String?
    private enum CodingKeys: String, CodingKey {
        case legacyTopics = "topics", members, restored, excludedRoot
    }

    func activeMembership(_ key: String) -> TopicMembership? {
        guard let member = members[key], topic(of: member) != nil else { return nil }
        return member
    }
    func topic(of member: TopicMembership) -> SessionTopic? {
        topics.first { $0.folder == member.folder }
    }
    var members = [String: TopicMembership]()
    var restored: [String: TopicMove]?
    var excludedRoot: [String: String]?

    public var pendingKeys: [String] {
        members.compactMap { key, member in
            topic(of: member) != nil && (member.move?.finished == false || member.contextDelivered == false) ? key : nil
        }
    }
    public func undoTitle(for session: Session) -> String? {
        guard topic(for: session) != nil else { return nil }
        return activeMembership(session.key)?.move == nil ? "Remove from topic" : "Undo filing"
    }

    public func filingStatus(_ key: String) -> String? {
        guard let member = activeMembership(key) else { return nil }
        return member.failure ?? (member.move?.finished == false || member.contextDelivered == false ? "Filing…" : nil)
    }
    public func filingSummary(for session: Session) -> String {
        if let status = filingStatus(session.key) { return status }
        guard let member = activeMembership(session.key) else {
            return "Removed from " + (session.topic?.name ?? "topic")
        }
        if member.move?.finished == true { return "Moved folder to " + member.name }
        return "Linked to " + member.name + " · Folder unchanged"
    }
    public func suggestedTopic(for references: [ReportReference]) -> SessionTopic? {
        var match: SessionTopic?
        for reference in references where reference.path.hasPrefix("/") {
            switch reference.action {
            case .created, .edited, .wrote: break
            case .read, .mentioned: continue
            }
            var info = stat()
            guard stat(reference.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            let path = physicalPath(reference.path)
            for topic in topics where path.hasPrefix(topic.folder + "/") && path != topic.brief.path {
                if let match, match != topic { return nil }
                match = topic
            }
        }
        return match
    }

    public func named(_ name: String) -> SessionTopic? {
        if name.hasPrefix("/") { return topics.first { $0.folder == name } }
        return topics.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
    public func topic(for session: Session) -> SessionTopic? {
        if let member = members[session.key], let assigned = topic(of: member) { return assigned }
        guard !topics.isEmpty, session.cwd.hasPrefix("/") else { return nil }
        let cwd = physicalPath(session.cwd)
        return topics.first { topic in
            topic.folder != excludedRoot?[session.key] && (cwd == topic.folder || cwd.hasPrefix(topic.folder + "/"))
        }
    }
    public func applying(to session: Session) -> Session {
        var result = session
        if let move = members[session.key]?.move ?? restored?[session.key],
           (session.cwd == move.source || physicalPath(session.cwd) == move.source),
           (move.finished || WorkspaceIdentity(move.destination) == move.identity) {
            result.cwd = move.destination
        }
        result.topic = topic(for: result)
        return result
    }
}

public struct TopicLibrary {
    let directory: URL
    private let settingsURL: URL
    private let home: URL
    private var configuredRoot: URL? {
        guard let path = Settings.load(from: settingsURL).topicsDirectory, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }
    var root: URL { configuredRoot ?? home.appendingPathComponent("ccs-topics") }
    private var catalogURL: URL { directory.appendingPathComponent("topics.json") }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        home = URL(fileURLWithPath: environment["HOME"] ?? CCSPaths.home)
        directory = home.appendingPathComponent(".config/ccs")
        settingsURL = environment["CCS_SETTINGS_PATH"].map { URL(fileURLWithPath: $0) } ?? directory.appendingPathComponent("settings.json")
    }

    public func load() throws -> TopicCatalog {
        var state: TopicCatalog
        do { state = try JSONDecoder().decode(TopicCatalog.self, from: Data(contentsOf: catalogURL)) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { state = TopicCatalog() }
        let configured = configuredRoot
        let root = URL(fileURLWithPath: physicalPath((configured ?? home.appendingPathComponent("ccs-topics")).path))
        // Preserve the saved catalog if an external root is temporarily offline.
        state.rootPath = root.path
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isPackageKey],
                                                                    options: [.skipsHiddenFiles])
        } catch {
            children = []
            if (error as? CocoaError)?.code != .fileReadNoSuchFile || configured != nil {
                state.discoveryIssue = error.localizedDescription
            }
        }
        state.topics = children.compactMap { child in
            guard WorkspaceIdentity(child.path) != nil,
                  (try? child.resourceValues(forKeys: [.isPackageKey]).isPackage) != true else { return nil }
            return SessionTopic(name: child.lastPathComponent, folder: child.path)
        }
        state.topics.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for (key, member) in state.members where member.folder == nil {
            state.members[key]?.folder = state.legacyTopics.first { $0.name == member.name }?.folder
        }
        state.legacyTopics = []
        return state
    }

    func locked<T>(_ action: (inout TopicCatalog) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("topics.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CCSError.message("Cannot open the topic library lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CCSError.message("Cannot lock the topic library.") }
        var state = try load()
        return try action(&state)
    }

    func save(_ state: TopicCatalog) throws {
        try JSONEncoder().encode(state).write(to: catalogURL, options: .atomic)
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 160 && !name.hasPrefix(".") &&
            !name.contains("/") && !name.contains(":") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public func create(_ proposed: String) throws -> SessionTopic {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        return try locked { state in
            let fm = FileManager.default
            let topic: SessionTopic
            if let existing = state.named(name) {
                try existing.checkFolder()
                topic = existing
            } else {
                guard Self.isValidName(name) else {
                    throw CCSError.message("Enter a topic name without path separators or control characters.")
                }
                let root = self.root
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                let folder = URL(fileURLWithPath: physicalPath(root.path)).appendingPathComponent(name)
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                topic = SessionTopic(name: name, folder: folder.path)
                try topic.checkFolder()
            }
            let folder = URL(fileURLWithPath: topic.folder)
            let instructions = "Read BRIEF.md if present before starting work. Keep shared decisions and paths to important outputs there. Re-read it before making a focused update.\n"
            for (file, contents) in [("AGENTS.md", instructions), ("CLAUDE.md", instructions), ("BRIEF.md", "# " + topic.name + "\n")] {
                do { try Data(contents.utf8).write(to: folder.appendingPathComponent(file), options: .withoutOverwriting) }
                catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
            }
            return topic
        }
    }

    // Mark the directory itself; an abandoned quick folder stays empty and prunable.
    static let marker = "io.github.alexamber.ccs.quick"
    static func markQuick(_ folder: URL) throws {
        var one: UInt8 = 1
        guard setxattr(folder.path, marker, &one, 1, 0, XATTR_NOFOLLOW) == 0 else {
            // Some filesystems have no xattrs. Quick launch still works there.
            if errno == ENOTSUP { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    static func dedicatedCandidate(_ path: String) -> Bool {
        var markerValue: UInt8 = 0
        return getxattr(path, marker, &markerValue, 1, 0, XATTR_NOFOLLOW) == 1 && markerValue == 1
    }
}
