import Foundation

/// Only a complete, bounded editing instruction can stay in the popup.
/// Matching a single word like “summary” or “translate” in a longer job is insufficient.
enum InstructionIntent {
    static func isTextTransform(_ draft: Draft, followUp: Bool) -> Bool {
        guard draft.context.prefix(4_001).count <= 4_000 else { return false }
        if let action = draft.quickAction {
            return ["Proofread", "Translate", "Summarize"].contains(action)
        }

        // Accept a pasted literal such as “Translate to Polish: Good morning”.
        // A link in the instruction may require fetching the source.
        let text = draft.question.trimmed.lowercased()
        guard text.prefix(4_001).count <= 4_000, !text.contains("://") else { return false }
        let instruction = draft.hasCapture ? text : String(text.prefix { $0 != ":" })
        if instruction != text,
           text.range(of: #"\b(slack|jira|github|html|send|publish|schedule|search|web)\b"#, options: .regularExpression) != nil {
            return false
        }
        let q = instruction.singleLine.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        guard !q.isEmpty, q.count <= 180 else { return false }
        func matches(_ pattern: String) -> Bool {
            let polite = #"^(?:(?:can|could|would) you )?(?:please )?(?:"# + pattern + #")(?:,? please)?$"#
            return q.range(of: polite, options: .regularExpression) != nil
        }

        let language = #"(?:english|polish|ukrainian|russian|french|spanish|german|italian|portuguese|chinese|japanese|korean|arabic|dutch)"#
        let object = #"(?:this |the |my )?(?:selected )?(?:text|selection|paragraph|sentence|message|email|draft|copy|reply|wording)"#
        let selection = #"(?:this|that|it|"# + object + ")"
        if followUp && matches(#"again|try again|another(?: one| version)?|same for this|one more|simpler|alternative|короче|krócej|in "# + language) {
            return true
        }
        if matches(#"(?:briefly )?(?:summari[sz]e|(?:short |brief )?summary(?: of)?|tl;?dr)(?: "# + selection + #")?(?: briefly| in (?:a few sentences|one sentence|[1-5] bullets?))?"#) {
            return true
        }

        let issue = #"(?:typos?|gramm[ae]r|grammatical errors|spelling|punctuation|wording|language)"#
        let source = #"(?:this|the|my) (?:(?:jira|github|slack|release|deployment|official) )?(?:ticket|issue|post|report|plan|docs)"#
        let target = #"(?: (?:in |of )?(?:"# + selection + (draft.hasCapture ? "|" + source : "") + #"))?"#
        let correction = #"(?:(?:fix|correct|check|check for|verify|improve) )?(?:the |my )?"# + issue
        if matches(correction + #"(?: and "# + issue + #")?"# + target) {
            return true
        }
        let edit = #"(?:proof[ -]?read|proforead|spell[ -]?check|rewrite|rephrase|paraphrase|shorten|polish|tighten|translate|transalte)"#
        if matches(edit + target + #"(?: (?:into|to|in) "# + language + #"| before i send)?"#) {
            return true
        }
        if matches(#"(?:fix|correct|improve|clean up|simplify) "# + object) { return true }
        let tone = #"(?:a bit |slightly |more |less )?(?:formal|informal|concise|friendly|friendlier|professional|polite|casual|shorter|warmer|wordy|robotic|softer|clearer)"#
        if matches(#"(?:(?:make|rewrite) (?:it|this) (?:sound )?)?"# + tone) {
            return true
        }
        return matches(#"(?:исправь (?:опечатки|грамматику)|виправ (?:одруківки|граматику))(?: в jira)?|(?:переведи|переклади)(?: (?:на )?(?:английский|русский|українською|англійською))?|popraw literówki(?: w tym zgłoszeniu)?|przetłumacz(?: na (?:polski|angielski))?"#)
    }
}
