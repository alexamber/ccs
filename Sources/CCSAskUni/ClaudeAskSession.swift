import Foundation

/// One Claude Code turn with its ordinary MCP, Chrome and plugin configuration.
/// Keep stdin open until the result so the host can answer permission requests.
enum ClaudeAskSession {
    private typealias Object = [String: Any]
    private typealias Failure = Provider.Failure

    static func run(_ request: UniRequest, executable: URL, payload: Data, instructions: String,
                    scratch: URL, timeout: Duration) async throws -> UniResponse {
        let id = request.sessionID ?? UUID().uuidString.lowercased()
        guard request.durable, UUID(uuidString: id) != nil else { throw Failure.invalidSession }
        let cli = Process()
        cli.executableURL = executable
        cli.currentDirectoryURL = request.directory
        var env = request.environment
        for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID"] { env[key] = nil }
        cli.environment = env
        // Render this turn's compact response instructions afresh. A later
        // interactive --resume must not inherit Uni's response format.
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages", "--effort", request.effort,
                    "--permission-mode", "manual", "--permission-prompts", "host",
                    "--permission-prompt-tool", "stdio", "--system-prompt-snapshot", "off",
                    "--append-system-prompt", instructions, "--json-schema", Provider.schema,
                    request.sessionID == nil ? "--session-id" : "--resume", id]
        var disabled = [String]()
        if !request.web { disabled += ["WebSearch", "WebFetch"] }
        if !request.allowAgents { disabled += ["Agent", "Task", "Workflow"] }
        if !disabled.isEmpty { args += ["--disallowedTools", disabled.joined(separator: ",")] }
        cli.arguments = args

        let initialize = try JSONSerialization.data(withJSONObject: [
            "type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]
        ])
        let message = try NativeEngine.claudeInput(payload, image: request.image)
        let start = ContinuousClock.now
        var result = NativeEvents()
        var sent = false
        var answer: Answer?
        try await AskChannel.run(cli, initial: [initialize], scratch: scratch, timeout: timeout) { line, elapsed in
            guard let event = try? JSONSerialization.jsonObject(with: line) as? Object,
                  let type = event["type"] as? String else { return .next }
            switch type {
            case "control_response":
                guard !sent, let response = event["response"] as? Object,
                      response["request_id"] as? String == "init" else { return .next }
                guard response["subtype"] as? String == "success" else { throw NativeProcess.error(line) }
                sent = true
                return .send([message])
            case "control_request":
                guard sent else { throw Failure.interaction }
                return .send([try await response(to: event, interaction: request.interaction)])
            case "system" where event["subtype"] as? String == "init":
                guard sent, (event["session_id"] as? String)?.lowercased() == id.lowercased()
                    else { throw Failure.invalidSession }
                try result.receive(line, elapsed: elapsed)
                await request.interaction.started(id)
            case "assistant":
                guard sent, ((event["session_id"] as? String) ?? id).lowercased() == id.lowercased(),
                      event["parent_tool_use_id"] as? String == nil else { return .next }
                let message = event["message"] as? Object
                for block in message?["content"] as? [Object] ?? [] {
                    if block["type"] as? String == "text", let text = block["text"] as? String {
                        await request.interaction.preview(text)
                    }
                    if let kind = block["type"] as? String, ["tool_use", "server_tool_use", "mcp_tool_use"].contains(kind),
                       let name = block["name"] as? String, name != "StructuredOutput" {
                        await request.interaction.progress(toolLabel(name).singleLine.clipped(90))
                    }
                }
            case "stream_event" where result.usage.firstResponseMilliseconds == nil:
                try result.receive(line, elapsed: elapsed)
            case "result":
                try result.receive(line, elapsed: elapsed)
                guard sent, result.id?.lowercased() == id.lowercased() else { throw Failure.invalidSession }
                guard let data = result.answer else { throw Failure.malformed }
                let decoded = try Provider.decode(data, for: request)
                answer = decoded
                await request.interaction.preview(decoded.summary, isAnswer: true)
                return .finish
            default: break
            }
            return .next
        }
        guard let answer else { throw Failure.malformed }
        result.usage.milliseconds = NativeProcess.elapsed(start)
        result.usage.effort = request.effort
        return UniResponse(answer: answer, sessionID: id, usage: result.usage)
    }

    private static func toolLabel(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        return name.dropFirst(5).replacingOccurrences(of: "__", with: " · ")
    }

    private static func response(to event: Object, interaction: AskInteraction) async throws -> Data {
        guard let id = event["request_id"] as? String, !id.isEmpty,
              let request = event["request"] as? Object, request["subtype"] as? String == "can_use_tool",
              let name = request["tool_name"] as? String, !name.isEmpty,
              let input = request["input"] as? Object else { throw Failure.interaction }
        // Return exactly this call's input. Never apply permission suggestions
        // or grant future access to a tool, directory, or MCP server.
        var decision: Object = ["behavior": "deny", "message": "User declined. Do not retry this action."]
        if name == "AskUserQuestion" {
            if let updated = try await answers(to: input, interaction: interaction) {
                decision = ["behavior": "allow", "updatedInput": updated]
            }
        } else {
            let data = try JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            if await interaction.approve(title: toolLabel(name), detail: String(decoding: data, as: UTF8.self)) {
                decision = ["behavior": "allow", "updatedInput": input]
            }
        }
        let response: Object = ["subtype": "success", "request_id": id, "response": decision]
        return try JSONSerialization.data(withJSONObject: ["type": "control_response", "response": response])
    }

    private static func answers(to input: Object, interaction: AskInteraction) async throws -> Object? {
        guard let questions = input["questions"] as? [Object], (1...4).contains(questions.count)
            else { throw Failure.interaction }
        var answers = [String: String]()
        for question in questions {
            guard let title = question["question"] as? String, !title.trimmed.isEmpty, answers[title] == nil
                else { throw Failure.interaction }
            let options = question["options"] as? [Object] ?? []
            let labels = options.compactMap { $0["label"] as? String }
            var detail = options.compactMap { option -> String? in
                guard let label = option["label"] as? String else { return nil }
                if let description = option["description"] as? String { return label + " — " + description }
                return label
            }
            let multi = question["multiSelect"] as? Bool == true
            if multi { detail.append("Separate multiple choices with commas.") }
            guard let answer = await interaction.ask(title: title, detail: detail.joined(separator: "\n"),
                                                     options: multi ? [] : labels),
                  !answer.trimmed.isEmpty else { return nil }
            answers[title] = answer
        }
        return ["questions": questions, "answers": answers]
    }
}
