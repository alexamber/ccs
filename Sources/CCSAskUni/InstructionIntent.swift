import Foundation

/// Local fallback for short, ambiguous instructions. Compare meaning-bearing
/// features with a handful of examples. No model loads or provider calls while
/// typing, and the result only affects history and effort, never tool grants.
enum InstructionIntent {
    case edit, analysis, uncertain

    private enum Feature {
        case edit, investigate, revise, text, tone, style, degree, alternative, language
        case check, source, cause, problem, deliverable
    }

    private static let words: [String: Feature] = {
        var index = [String: Feature]()
        func register(_ feature: Feature, _ list: String) {
            for word in list.split(separator: " ") { index[String(word)] = feature }
        }
        register(.edit, "typos grammar spelling punctuation proofread proofreading rewrite translate rephrase paraphrase shorten spellcheck")
        register(.edit, "переведи перевести перефразируй перепиши сократи опечатки грамматику орфографию пунктуацию")
        register(.edit, "переклади перекласти перефразуй скороти одруківки граматику орфографію пунктуацію")
        register(.edit, "przetłumacz tłumacz przepisz skróć literówki pisownię ortografię interpunkcję gramatykę")
        register(.investigate, "investigate investigation analyze analyse analysis research troubleshoot diagnose compare verify")
        register(.investigate, "исследуй проанализируй расследуй выясни сравни досліди проаналізуй порівняй розслідуй przeanalizuj zbadaj porównaj")
        register(.revise, "tighten improve smooth soften simplify tidy refine clean tweak trim revise fix popraw uprość исправь поправь упрости виправ спростити")
        register(.text, "text copy phrasing sentence paragraph prose wording words текст фразу предложение формулировку речення tekst słowa zdanie")
        register(.tone, "tone sound sounds voice feel reads тон звучит звучить ton brzmi")
        register(.style, "human natural punchy punchier stiff robotic blunt direct harsh gentle terse corporate wordy succinct humanize softer clear clearer warm crisp crisper chatty нейтрально мягче проще вежливее короче м’якше м'якше коротше простіше krócej prościej łagodniej")
        register(.degree, "too bit little more less fewer slightly much немного более менее слишком чуть сделай трохи більш зроби trochę bardziej mniej zbyt")
        register(.alternative, "version variant alternative option вариант версию версія варіант wersja wersję wariant")
        register(.language, "english spanish italian french german russian polish ukrainian английский польский русский украинский англійську польську українську angielski polski ukraiński rosyjski")
        register(.check, "check validate confirm просмотри проверь посмотри перевір подивись sprawdź zweryfikuj")
        register(.source, "slack jira github confluence ticket issue thread pr тикет тред задачу треде джире wątek zgłoszenie")
        register(.cause, "why cause caused causes behind triggering trigger почему причина чому причину dlaczego powód")
        register(.problem, "blocked failing failure error errors outage broken crash regression timeout incident delay blocker problem сбой ошибка проблема инцидент помилка збій awaria błąd")
        register(.deliverable, "draft compose prepare create publish submit создай составь подготовь підготуй створи stwórz przygotuj")
        return index
    }()

    // Allow one insertion, deletion, replacement or adjacent transposition on
    // distinctive action words. Never rewrite the text sent to the provider.
    private static let actions = ["proofread", "rewrite", "rephrase", "translate", "grammar", "spelling",
                                  "shorten", "typos", "investigate", "analyze", "analyse", "research", "verify"]
    private static func closeAction(_ word: String) -> Feature? {
        guard (5...12).contains(word.utf8.count), word.utf8.allSatisfy({ (97...122).contains($0) }),
              word != "types" else { return nil }
        let input = Array(word.utf8)
        for action in actions where abs(input.count - action.utf8.count) <= 1 && input.first == action.utf8.first {
            let goal = Array(action.utf8)
            let i = zip(input, goal).prefix(while: { $0.0 == $0.1 }).count
            let a = input.dropFirst(i), b = goal.dropFirst(i)
            if a.dropFirst() == b || a == b.dropFirst() || a.dropFirst() == b.dropFirst()
                || (a.count >= 2 && b.count >= 2 && input[i] == goal[i + 1] && input[i + 1] == goal[i]
                    && a.dropFirst(2) == b.dropFirst(2)) {
                return words[action]
            }
        }
        return nil
    }

    // Examples after normalizing synonyms. “Can you soften the wording?” and
    // “Tighten this paragraph” both resolve to revise + text.
    private static let examples: [(InstructionIntent, Set<Feature>)] = [
        (.analysis, [.cause, .problem]), (.analysis, [.check, .source]), (.analysis, [.check, .problem]),
        (.edit, [.revise, .text]), (.edit, [.revise, .tone]), (.edit, [.degree, .style]),
        (.edit, [.tone, .style]), (.edit, [.degree, .text]), (.edit, [.revise, .style])
    ]

    static func predict(_ instruction: String, followUp: Bool) -> InstructionIntent {
        guard !instruction.isEmpty, instruction.utf8.count <= 512 else { return .uncertain }
        let tokens = instruction.split { !$0.isLetter && !$0.isNumber && $0 != "’" && $0 != "'" }
        guard tokens.count <= 48 else { return .uncertain }
        let features = Set(tokens.compactMap { token -> Feature? in
            let key = String(token)
            return words[key] ?? closeAction(key)
        })
        if features.contains(.investigate) { return .analysis }
        if features.contains(.deliverable) { return .uncertain }
        if features.contains(.edit) && !features.contains(.problem) { return .edit }
        if followUp && tokens.count <= 5 && features.count == 1,
           !features.isDisjoint(with: [.style, .alternative, .language]) { return .edit }

        // Squared cosine similarity on sparse binary vectors. Require two
        // matching concepts. Ambiguous ties favor the substantive task.
        var best = 0.49
        var result = InstructionIntent.uncertain
        for (intent, example) in examples {
            let common = Double(features.intersection(example).count)
            guard common >= 2 else { continue }
            let score = common * common / Double(features.count * example.count)
            if score > best { best = score; result = intent }
        }
        return result
    }
}
