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

enum AskPermissions: String, Codable {
    case auto, manual
}

struct UniPreferences: Codable, Equatable {
    var retention = Retention.auto
    var provider = UniProvider.follow
    var effort = Effort.auto
    var web = WebMode.auto
    var quickDays = 7
    var autoPromote = true
    var suggestTopics = true
    var showQuickInCCS = false
    var allowAgents = true
    var workTools = ""
    var showUsage = true
    var alertOnFailure = true

    // Older preferences have no permissions key. Keep all other choices intact.
    private var permissionMode: AskPermissions?
    var permissions: AskPermissions {
        get { permissionMode ?? .auto }
        set { permissionMode = newValue }
    }

    private static let key = "AskUni.preferences.v1"
    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key), var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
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
    let allowAgents: Bool
    let workTools: [String]
    var automaticReads = false
    var interaction = AskInteraction()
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
    let asksOnly: Bool

    init(_ draft: Draft, thread: Conversation?, preferences p: UniPreferences) {
        let q = draft.question.trimmed.lowercased()
        func has(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        let substantial = has(#"\b(investigat\w*|analy[sz]\w*|verify|validate|research|fact[ -]?check|look up|search|compare|evidence|troubleshoot|root cause|diagnos\w*|cross[ -]?check|debug|check (?:if|whether)|what changed|find out|dig into|incident|rollout|deployment|report|timeline|decision|plan|deploy|publish|submit|send|post|create|file a|open a|ticket|issue|pull request|jira|github|html)\b"#)
        let editing = has(#"\b(typos?|spell[ -]?check|spelling|grammar|grammatical|punctuation|proof[ -]?read\w*|rephrase|rewrite|translate|translation|paraphrase|shorten|polish|wording|correct (?:this|the text)|clean up (?:this|the) (?:sentence|text)|fix (?:the )?language|improve (?:this|the) (?:sentence|text)|fix (?:this )?(?:sentence|text)|what does [\w-]{2,12} (?:stand for|mean)|(?:more |less )?(?:formal|informal|friendly|professional|concise|polite|casual)|shorter|friendlier|warmer|less wordy)\b"#)
        // References to an app, release or ticket often just describe the text being edited.
        let investigation = has(#"\b(investigat\w*|analy[sz]e|research|fact[ -]?check|look up|search (?:for|in|the|jira|slack|github)|troubleshoot|root cause|diagnos\w*|cross[ -]?check|debug|check (?:if|whether|jira|slack|github|the (?:ticket|issue|thread))|what changed|find out|dig into|verify (?!the (?:grammar|spelling))|compare (?:it |this )?(?:with|to|against)|(?:and |then )(?:create|file|open|send|post|publish|submit|deploy|draft|investigate|verify)|(?:create|file|open) (?:a |an |the )?(?:jira |github )?(?:ticket|issue|pull request)|(?:as|generate|to|in) (?:an? )?html)\b"#)
            || has(#"\b(исследуй|проанализируй|расследуй|выясни|досліди|проаналізуй|розслідуй|przeanalizuj|zbadaj|(?:проверь|перевір|sprawdź) (?:в |у |w )?(?:jira|slack|github|confluence))\b"#)
        let repeatEdit = thread?.retention == .quick && has(#"^(?:in (?:english|polish|russian|ukrainian|spanish|german|french)|again|another(?: one)?|try again|a bit shorter|one more|simpler|same for this|another version|alternative)[.!? ]*$"#)
        let publicLookup = has(#"\b(search (?:the )?(?:web|internet)|public (?:web|docs|documentation|sources)|current (?:public |official )?documentation|latest (?:version|release notes|documentation)|look (?:it |this )?up online|official (?:docs|documentation))\b"#)
        let fromSelection = has(#"\b(?:no web|offline|selection only|without (?:the )?(?:internet|web|search)|only (?:use |from )?(?:this|the) (?:message|selection|text))\b"#)
            || has(#"\b(без (?:интернета|поиска|інтернету|пошуку)|bez (?:internetu|wyszukiwania)|только выделенное|лише виділене)\b"#)
        let mode = draft.webChoice ?? (draft.web ? .on : fromSelection ? .off : p.web)
        let writing = has(#"\b(draft|compose|write|prepare|craft|generate|make|produce|create) (?:[\w-]+ ){0,5}(?:reply|response|message|report|e-?mail|ticket|summary|plan|brief|post)\b"#)
        let needsLookup = investigation || has(#"\b(search (?:the )?(?:web|internet)|look (?:it |this )?up online|check (?:the )?(?:official|public) docs)\b"#)
        let directEdit = editing || repeatEdit
        let ambiguous = !needsLookup && !writing && draft.quickAction == nil
            && (!directEdit || has(#"\b(and|then|also|и|та|potem)\b"#))
        let inferred: InstructionIntent = ambiguous
            ? InstructionIntent.predict(q, followUp: thread?.retention == .quick) : .uncertain
        // A tentative analysis match can keep a thread and raise effort. Only
        // explicit research cues may expand the scope of an editing request.
        let editingScope = !needsLookup && (directEdit || inferred == .edit)
        let editOnly = editingScope && inferred != .analysis && !writing
        web = mode == .on || (mode == .auto && publicLookup && !fromSelection && !editingScope)
        research = !fromSelection && !editingScope && (substantial || investigation || publicLookup || draft.quickAction == "Investigate")
        let small = editOnly && !web && draft.format != .html && (draft.quickAction == nil || draft.quickAction == "Proofread")
        let requested = draft.retention ?? (thread == nil ? p.retention : .auto)
        switch thread?.retention {
        case .saved: retention = .saved
        case .temporary: retention = .temporary
        default:
            if requested != .auto { retention = requested }
            else if thread?.retention == .quick && (!p.autoPromote || !draft.ready) { retention = .quick }
            else {
                // A preset with a bounded task can run without a provider session.
                // Typed instructions always get a session, regardless of phrasing.
                let shortcut = ["Proofread", "Translate", "Explain", "Draft reply"].contains(draft.quickAction ?? "")
                retention = shortcut && !web && draft.format != .html ? .quick : .saved
            }
        }
        automaticWeb = mode == .auto && !fromSelection && retention == .saved
        // Visibility is independent of permission grants. Start investigations
        // in Sessions, and let actual tool activity reveal an ambiguous Ask.
        let alreadyVisible = thread?.retention == .saved && thread?.asksOnly == false
        let promote = research || inferred == .analysis || draft.format == .html || web ||
            (!editingScope && (investigation || draft.quickAction == "Investigate" ||
                has(#"\b(schedule|remind|check (?:the )?pr|browse|automate)\b"#)))
        asksOnly = retention == .saved && requested != .saved && !alreadyVisible && !promote
        let selected = draft.effort ?? p.effort
        if let override = draft.effort, override != .auto { effort = override }
        else if has(#"\b(max(?:imum)? (?:effort|reasoning)|deepest reasoning)\b"#) { effort = .max }
        else if has(#"\b(extra high|xhigh) (effort|reasoning)\b"#) { effort = .xhigh }
        else if has(#"\bhigh (effort|reasoning)\b"#) { effort = .high }
        else if has(#"\blow (effort|reasoning)\b"#) { effort = .low }
        else if has(#"\bmedium (effort|reasoning)\b"#) { effort = .medium }
        else if selected != .auto { effort = selected }
        else if small || (draft.quickAction == "Draft reply" && !research) { effort = .low }
        else if has(#"\b(root cause|conflicting|contradictions|postmortem|exhaustive)\b"#) { effort = .xhigh }
        else if research || inferred == .analysis { effort = .high }
        else { effort = .medium }
    }
}
