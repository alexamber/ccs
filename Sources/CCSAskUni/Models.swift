import CCSCore
import Foundation

enum OutputFormat: String, Codable, CaseIterable {
    case auto, text, html

    var label: String {
        switch self {
        case .auto: "Auto"
        case .text: "Short text"
        case .html: "HTML brief"
        }
    }
}

struct SectionText: Codable, Equatable {
    var heading: String
    var body: String
}

struct SourceLink: Codable, Equatable {
    var title: String
    var url: String

    var destination: URL? {
        guard let value = URL(string: url, encodingInvalidCharacters: false),
              ["http", "https"].contains(value.scheme?.lowercased() ?? ""),
              value.host?.isEmpty == false, value.user == nil, value.password == nil else { return nil }
        return value
    }
}

struct Answer: Codable, Equatable {
    var summary: String
    var sections: [SectionText] = []
    var sources: [SourceLink] = []
}

struct Turn: Codable, Identifiable, Equatable {
    var id = UUID()
    var question: String
    var context: String
    var answer: Answer
    var date = Date()
    var web = false
    var format = OutputFormat.auto
    var origin: String?
    var quickAction: String?
    var usage: UniUsage?
    var hasBrief: Bool { format == .html || (format == .auto && !answer.sections.isEmpty) }
}

/// A submitted request that needs the native terminal. It has no Uni answer.
/// The provider's transcript owns any image, just as it does for completed turns.
struct WorkspaceRequest: Codable, Equatable {
    let question: String
    let context: String
    let origin: String
    var pending = true
    // Absent on older snapshots and when the provider process already ended.
    var live: Bool?

    var label: String {
        let text = question.isEmpty ? context : question
        return text.singleLine.clipped(98)
    }
}

struct Conversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var turns: [Turn] = []
    var updated = Date()
    // Fields are optional so older Uni archives decode as saved and never expire.
    var kind: Retention?
    var provider: CCSCore.Provider?
    var sessionID: String?
    var directory: String?
    var workspaceRequest: WorkspaceRequest?
    // A native session can stay in Asks until the user brings it into CCS.
    // Older saved sessions predate this flag and stay visible.
    var hiddenFromWorkspace: Bool?
    var asksOnly: Bool { hiddenFromWorkspace == true && pinned != true && topicFolder == nil }
    var pinned: Bool?
    var topicFolder: String?
    var nativeKey: String? {
        guard let provider, let sessionID else { return nil }
        return provider.rawValue + ":" + sessionID
    }
    var retention: Retention {
        if pinned == true || topicFolder != nil || sessionID != nil { return .saved }
        return kind == .quick || kind == .temporary ? kind! : .saved
    }
    func expired(at now: Date, days: Int) -> Bool {
        retention == .quick && now.timeIntervalSince(updated) >= Double(max(1, days)) * 86_400
    }
    var title: String {
        guard let first = turns.first else { return workspaceRequest?.label ?? "New question" }
        let topic = first.context.replacingOccurrences(of: "[Image supplied for this turn]", with: "").trimmed
        let question = first.quickAction == nil ? first.question.trimmed : ""
        let text = [question, topic, first.answer.summary].first { !$0.isEmpty } ?? "Untitled"
        return text.singleLine.clipped(98)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var singleLine: String { split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
    func clipped(_ length: Int) -> String { count > length ? String(prefix(length)) + "…" : self }
}
