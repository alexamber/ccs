import Foundation
import CCSCore

enum Retention: String, Codable, CaseIterable {
    case auto, quick, saved, temporary
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .quick: return "Quick ask"
        case .saved: return "Workspace"
        case .temporary: return "Temporary"
        }
    }
}

enum UniProvider: String, Codable, CaseIterable {
    case follow, claude, codex
    var label: String { self == .follow ? "Follow CCS" : rawValue.capitalized }
}

enum Effort: String, Codable, CaseIterable {
    case auto, low, medium, high, xhigh, max
    var label: String { self == .xhigh ? "Extra high" : rawValue.capitalized }
}

enum WebMode: String, Codable, CaseIterable {
    case auto, off, on
    var label: String { rawValue.capitalized }
}

struct UniPreferences: Codable, Equatable {
    var retention = Retention.auto
    var provider = UniProvider.follow
    var effort = Effort.auto
    var web = WebMode.auto
    var quickDays = 7
    var suggestTopics = true
    var showQuickInCCS = false
    var showUsage = true
    var alertOnFailure = true

    private static let key = "AskUni.preferences.v1"
    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key), var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if value.retention == .quick { value.retention = .auto }
        if ![1, 7, 14, 30].contains(value.quickDays) { value.quickDays = 7 }
        return value
    }
    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

struct UniRequest {
    let turns: [Turn]
    let question: String
    let context: String
    let image: Data?
    let web: Bool
    let format: OutputFormat
    let provider: CCSCore.Provider
    let effort: String
    let durable: Bool
    let sessionID: String?
    let directory: URL
    let environment: [String: String]
}

struct UniUsage: Codable, Equatable {
    var milliseconds: Int
    var input: Int?
    var output: Int?
    var costUSD: Double?
    var model: String?
    var effort: String?
    var firstResponseMilliseconds: Int? = nil
    var estimatedCredits: Double? = nil
}

struct UniResponse {
    var answer: Answer
    var sessionID: String?
    var usage: UniUsage
}

/// Decisions use the user's instruction. Selected messages are evidence, not commands.
struct UniPlan {
    let retention: Retention
    let effort: Effort
    let web: Bool
    let research: Bool
    let automaticWeb: Bool
    let useTerminal: Bool

    init(_ draft: Draft, thread: Conversation?, preferences p: UniPreferences) {
        let q = draft.question.trimmed.lowercased()
        func has(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        let lookup = has(#"\b(investigat\w*|analy[sz]\w*|verify|validate|research|fact[ -]?check|look up|search|compare|troubleshoot|root cause|diagnos\w*|cross[ -]?check|debug|check (?:if|whether|jira|slack|github|the pr)|what changed|find out|dig into)\b"#)
        let publicLookup = has(#"\b(search (?:the )?(?:web|internet)|public (?:web|docs|documentation|sources)|current (?:public |official )?documentation|latest (?:version|release notes|documentation)|look (?:it |this )?up online|official (?:docs|documentation))\b"#)
        let fromSelection = has(#"\b(?:no web|offline|selection only|without (?:the )?(?:internet|web|search)|only (?:use |from )?(?:this|the) (?:message|selection|text))\b"#)
            || has(#"\b(без (?:интернета|поиска|інтернету|пошуку)|bez (?:internetu|wyszukiwania)|только выделенное|лише виділене)\b"#)
        let mode = draft.webChoice ?? (draft.web ? .on : fromSelection ? .off : p.web)
        let textOnly = InstructionIntent.isTextTransform(draft, followUp: thread?.retention == .quick)
        web = mode == .on || (mode == .auto && publicLookup && !fromSelection && !textOnly)
        research = !fromSelection && !textOnly && (lookup || publicLookup || draft.quickAction == "Investigate"
            || has(#"\b(исследуй|проанализируй|расследуй|выясни|досліди|проаналізуй|розслідуй|przeanalizuj|zbadaj|(?:проверь|перевір|sprawdź) (?:в |у |w )?(?:jira|slack|github|confluence))\b"#))

        let small = textOnly && !web && draft.format != .html
        let requested = draft.retention ?? (thread == nil ? p.retention : .auto)
        // Never move a temporary exchange into provider history or fork a saved session.
        switch thread?.retention {
        case .saved: retention = .saved
        case .temporary: retention = .temporary
        default:
            if requested == .temporary || requested == .saved { retention = requested }
            else if small || (thread?.retention == .quick && !draft.ready) { retention = .quick }
            else { retention = .saved }
        }
        useTerminal = retention == .saved
        automaticWeb = mode == .auto && !fromSelection && useTerminal
        let selected = draft.effort ?? p.effort
        if let override = draft.effort, override != .auto { effort = override }
        else if has(#"\b(max(?:imum)? (?:effort|reasoning)|deepest reasoning)\b"#) { effort = .max }
        else if has(#"\b(extra high|xhigh) (effort|reasoning)\b"#) { effort = .xhigh }
        else if has(#"\bhigh (effort|reasoning)\b"#) { effort = .high }
        else if has(#"\blow (effort|reasoning)\b"#) { effort = .low }
        else if has(#"\bmedium (effort|reasoning)\b"#) { effort = .medium }
        else if selected != .auto { effort = selected }
        else if small { effort = .low }
        else if has(#"\b(root cause|conflicting|contradictions|postmortem|exhaustive)\b"#) { effort = .xhigh }
        else if research || has(#"\b(why|caused|investi\w*|slack|jira|github|report|html)\b"#) { effort = .high }
        else { effort = .medium }
    }
}
