import CCSCore
import Darwin
import Foundation

enum TopicSave: String, CaseIterable {
    case conversation, answer, finding, html

    var label: String {
        switch self {
        case .conversation: return "Entire conversation"
        case .answer: return "This answer"
        case .finding: return "Finding or decision"
        case .html: return "HTML brief"
        }
    }

    var symbol: String {
        switch self {
        case .conversation: return "bubble.left.and.bubble.right"
        case .answer: return "text.alignleft"
        case .finding: return "lightbulb"
        case .html: return "doc.richtext"
        }
    }
}

enum UniTopics {
    struct Snapshot {
        var topics: [SessionTopic]
        var changes: [Conversation]
        var suggestion: SessionTopic?
    }

    /// CCS owns native memberships, including removals and reassignment.
    /// Keep a local link on a thread without a provider ID until its first saved turn.
    static func snapshot(_ history: [Conversation], active: UUID, suggest: Bool,
                         environment: [String: String]) -> Snapshot? {
        guard let catalog = try? TopicLibrary(environment: environment).load(), catalog.discoveryIssue == nil else { return nil }
        var changes = [Conversation]()
        var items = history
        for index in items.indices {
            let item = items[index]
            guard let id = item.sessionID, let provider = item.provider else { continue }
            let session = Session(id: id, cwd: item.directory ?? "", provider: provider)
            let folder = catalog.topic(for: session)?.folder
            if item.topicFolder != folder {
                items[index].topicFolder = folder
                changes.append(items[index])
            }
        }
        let current = items.first { $0.id == active && $0.retention == .saved }
        let hint = suggest ? current.flatMap { suggestion(for: $0, history: items, topics: catalog.topics) } : nil
        return Snapshot(topics: catalog.topics, changes: changes, suggestion: hint)
    }

    static func available(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> [SessionTopic] {
        let catalog = try TopicLibrary(environment: environment).load()
        if let issue = catalog.discoveryIssue {
            throw CCSError.message("Couldn’t load CCS topics. " + issue)
        }
        return catalog.topics
    }

    /// Only match whole topic names, issue keys and repository identities. An
    /// ambiguous hint is less useful than no hint. Never read a topic’s files.
    static func suggestion(for conversation: Conversation, history: [Conversation], topics: [SessionTopic]) -> SessionTopic? {
        guard conversation.topicFolder == nil, !topics.isEmpty else { return nil }
        let text = evidence(in: conversation)
        let keys = references(in: text)
        var matches = Set<String>()
        for topic in topics {
            let name = NSRegularExpression.escapedPattern(for: topic.name)
            let pattern = #"(?<![\p{L}\p{N}_-])"# + name + #"(?![\p{L}\p{N}_-])"#
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                matches.insert(topic.folder)
            }
        }
        if !keys.isEmpty {
            let registered = Set(topics.map(\.folder))
            for prior in history where prior.id != conversation.id {
                guard let folder = prior.topicFolder, registered.contains(folder), !matches.contains(folder) else { continue }
                if !references(in: evidence(in: prior)).isDisjoint(with: keys) { matches.insert(folder) }
                if matches.count > 1 { return nil }
            }
        }
        guard matches.count == 1 else { return nil }
        return topics.first { matches.contains($0.folder) }
    }

    private static func evidence(in conversation: Conversation) -> String {
        conversation.turns.flatMap { [$0.question, $0.context] + $0.answer.sources.map(\.url) }.joined(separator: "\n")
    }

    private static let issue = try! NSRegularExpression(pattern: #"(?i)\b([a-z][a-z0-9_]+-[0-9]+)\b"#)
    private static let repository = try! NSRegularExpression(
        pattern: #"(?i)(?:(?<![\w.-])github\.com[/:]|\brepo(?:sitory)?\s+|(?<![\w./-])(?=[a-z0-9-]+/[a-z0-9_.-]+#\d+))([a-z0-9-]+/[a-z0-9_.-]+)"#
    )

    private static func references(in text: String) -> Set<String> {
        var result = Set<String>()
        for regex in [issue, repository] {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) {
                    var value = String(text[range]).lowercased()
                    if value.last == "." { value.removeLast() }
                    if value.hasSuffix(".git") { value.removeLast(4) }
                    result.insert(value)
                }
            }
        }
        return result
    }

    /// A conversation link and a document export are independent choices.
    /// The caller records topicFolder for links, including local-only threads
    /// which can link their native provider ID when first promoted.
    static func save(_ choice: TopicSave, thread: Conversation, turn: Turn, topic: SessionTopic,
                     finding: String, environment: [String: String]) throws -> URL? {
        guard thread.turns.contains(turn) else {
            throw CCSError.message("The selected answer changed. Select it again.")
        }
        if choice == .conversation, let key = thread.nativeKey {
            guard let provider = thread.provider, let id = thread.sessionID,
                  key == provider.rawValue + ":" + id, id.range(of: #"^[a-zA-Z0-9_-]{1,180}$"#, options: .regularExpression) != nil else {
                throw CCSError.message("Couldn’t verify this conversation’s identity.")
            }
            let session = Session(id: id, cwd: thread.directory ?? "", provider: provider)
            try TopicLibrary(environment: environment).linkUniSession(session, to: topic)
            return nil
        }
        guard try available(environment: environment).contains(topic) else {
            throw CCSError.message("This topic is unavailable. Select it again.")
        }
        let contents: String
        switch choice {
        case .conversation: return nil
        case .answer:
            let sections = turn.answer.sections.map { $0.heading + "\n" + $0.body }
            let links = turn.answer.sources.compactMap { source in
                source.destination.map { source.title + " · " + $0.absoluteString }
            }
            contents = ([turn.answer.summary] + sections + links).joined(separator: "\n\n")
        case .html: contents = Archive.html(turn)
        case .finding:
            guard !finding.trimmed.isEmpty else { throw CCSError.message("Enter the finding you want to keep.") }
            contents = finding.trimmed
        }
        let date = turn.date.ISO8601Format().prefix(10)
        let name = "Uni \(choice == .html ? "brief" : choice.rawValue) \(date) \(UUID().uuidString.prefix(8))"
        return try export(contents, filename: name + (choice == .html ? ".html" : ".txt"), topic: topic)
    }

    /// Bind the whole write to one real directory. Never follow a replaced path
    /// or let a user-controlled filename overwrite an existing topic document.
    private static func export(_ contents: String, filename: String, topic: SessionTopic) throws -> URL {
        let directory = open(topic.folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(directory) }
        let staging = "." + UUID().uuidString
        let fd = openat(directory, staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlinkat(directory, staging, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: Data(contents.utf8))
        try file.close()
        guard renameatx_np(directory, staging, directory, filename, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return URL(fileURLWithPath: topic.folder, isDirectory: true).appendingPathComponent(filename)
    }
}
