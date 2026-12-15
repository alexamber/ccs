import Foundation
import CCSCore

enum TopicsCLI {
    static let help = """
    ccs topic list
    ccs topic create NAME
    ccs topic start NAME [claude|codex]
    ccs topic join NAME [provider:ID]
    ccs topic show NAME
    ccs topic context [provider:ID]
    ccs topic undo [provider:ID]
    ccs topic install-skill

    In an agent conversation the session ID is detected from the environment.
    """

    static func run(_ args: [String], service: SessionService, settings: Settings) throws {
        let library = service.topicLibrary
        let env = ProcessInfo.processInfo.environment
        func key(_ explicit: String?) throws -> String {
            if let explicit {
                let parts = explicit.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, Provider(rawValue: String(parts[0])) != nil else {
                    throw CLIUsageError(message: "Use a provider-qualified session ID, such as codex:ID.")
                }
                return explicit
            }
            let candidates = [env["CODEX_THREAD_ID"].flatMap { $0.isEmpty ? nil : "codex:" + $0 },
                              env["CLAUDE_CODE_SESSION_ID"].flatMap { $0.isEmpty ? nil : "claude:" + $0 }].compactMap { $0 }
            guard candidates.count == 1 else { throw CLIUsageError(message: "Supply a provider:ID to identify the conversation.") }
            return candidates[0]
        }
        func finish(_ result: TopicFilingResult, key: String) throws {
            if case .waiting(let reason) = result {
                try service.scheduleTopicFiling(key)
                print(reason + " CCS will finish automatically.")
            }
        }
        switch (args.first ?? "list", args.count) {
        case ("list", 0...1):
            for topic in try library.load().topics { print("\(topic.name)\t\(topic.folder)") }
        case ("create", 2): print(try library.create(args[1]).folder)
        case ("start", 2...3):
            let provider: Provider
            if args.count == 3 {
                guard let p = Provider(rawValue: args[2]) else { throw CLIUsageError(message: "Choose claude or codex.") }
                provider = p
            } else { provider = settings.newProvider }
            try service.startTopic(library.create(args[1]), provider: provider)
        case ("join", 2...3):
            let id = try key(args.count == 3 ? args[2] : nil)
            let selected = try service.filingSession(key: id), topic = try library.create(args[1])
            try finish(service.joinTopic(topic, session: selected), key: id)
            print(try topic.context())
        case ("show", 2):
            guard let topic = try library.load().named(args[1]) else { throw CCSError.message("Unknown topic.") }
            print(try topic.context())
            for s in try service.collect(days: 0, provider: .all).filter({ $0.topic == topic }) {
                print("\(s.key)\t\(s.displayTitle)")
            }
            let files = ArtifactIndex().scan(folder: topic.folder)
            for file in files.files { print(file.url.path) }
            if let issue = files.issue { print(issue) }
        case ("context", 1...2):
            let selected = try service.filingSession(key: key(args.count == 2 ? args[1] : nil))
            guard let topic = selected.topic else { throw CCSError.message("This session has no topic.") }
            print(try topic.context())
        case ("prompt-hook", 1):
            let data = FileHandle.standardInput.readData(ofLength: 1_048_576)
            guard let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = input["session_id"] as? String, let cwd = input["cwd"] as? String,
                  let catalog = try? library.load(), let topic = catalog.topic(for: Session(id: id, cwd: cwd)),
                  let content = try? topic.context() else { return }
            let output = ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": content]]
            print(String(decoding: try JSONSerialization.data(withJSONObject: output), as: UTF8.self))
        case ("undo", 1...2):
            let id = try key(args.count == 2 ? args[1] : nil)
            try service.undoTopic(key: id)
            try finish(service.completeTopicFiling(key: id), key: id)
        case ("finish", 2): try service.finishTopicInBackground(key(args[1]))
        case ("install-skill", 1):
            for file in try TopicSkill.install(environment: env) { print(file.path) }
        case ("--help", 1), ("help", 1): print(help)
        default: throw CLIUsageError(message: help)
        }
    }
}
