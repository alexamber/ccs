import CCSCore
import Darwin
import Foundation

/// A provider session belongs to its original account and directory. No use
/// of --last/--continue: resuming the wrong thread could leak the selection.
enum NativeEngine {
    typealias Failure = Provider.Failure

    static func answer(_ request: UniRequest) async throws -> UniResponse {
        let path = request.environment["PATH"] ?? ""
        let urls = path.split(separator: ":").filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent(request.provider.command) }
        guard let executable = urls.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
            else { throw Failure.missing }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("AskUni-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let short = !request.durable && request.effort == "low" && !request.web && request.workTools.isEmpty
        return try await run(request, executable: executable, timeout: .seconds(short ? 120 : 1200), scratch: scratch)
    }

    static func run(_ request: UniRequest, executable: URL, timeout: Duration, scratch: URL? = nil) async throws -> UniResponse {
        try Task.checkCancellation()
        if let id = request.sessionID, !request.durable || UUID(uuidString: id) == nil { throw Failure.invalidSession }
        guard ["low", "medium", "high", "xhigh", "max"].contains(request.effort) else { throw Failure.effort }
        if let image = request.image {
            guard image.count < 12 * 1_024 * 1_024, image.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                else { throw Failure.invalidImage }
        }
        let start = ContinuousClock.now
        let dir = scratch ?? request.directory
        let instructions = Provider.instructions(request)
        let payload = try Provider.Input(request).payload(for: request)
        guard payload.count <= 1_048_576 else { throw Failure.historyTooLarge }
        if request.durable {
            let response: UniResponse
            switch request.provider {
            case .codex:
                response = try await CodexAskSession.run(request, executable: executable, payload: payload,
                                                         instructions: instructions, scratch: dir, timeout: timeout)
            case .claude:
                response = try await ClaudeAskSession.run(request, executable: executable, payload: payload,
                                                          instructions: instructions, scratch: dir, timeout: timeout)
            }
            guard let id = response.sessionID, UUID(uuidString: id) != nil,
                  request.sessionID == nil || request.sessionID?.lowercased() == id.lowercased()
                else { throw Failure.invalidSession }
            return response
        }
        let cli = Process()
        cli.executableURL = executable
        cli.currentDirectoryURL = request.directory
        var environment = request.environment
        let prompt: Data
        switch request.provider {
        case .codex:
            prompt = payload
            cli.arguments = try codexArguments(request, executable: executable, instructions: instructions, dir: dir)
        case .claude:
            guard request.workTools.isEmpty else { throw Failure.workTools }
            // Avoid accidentally reusing a containing CLI process's session.
            for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID"] { environment[key] = nil }
            cli.arguments = claudeArguments(request, instructions: instructions)
            prompt = try claudeInput(payload, image: request.image)
        }
        cli.environment = environment
        var result = NativeEvents()
        try await NativeProcess.run(cli, input: prompt, dir: dir, start: start, timeout: timeout) { line, elapsed in
            try result.receive(line, elapsed: elapsed)
        }
        let answer: Answer
        if let data = result.answer {
            answer = try Provider.decode(data, for: request)
        } else if request.provider == .codex,
                  let file = try? FileHandle(forReadingFrom: dir.appendingPathComponent("answer.json")) {
            defer { try? file.close() }
            answer = try Provider.decode(try file.read(upToCount: 65_537) ?? Data(), for: request)
        } else { throw Failure.malformed }
        result.usage.milliseconds = NativeProcess.elapsed(start)
        result.usage.effort = request.effort
        return UniResponse(answer: answer, sessionID: nil, usage: result.usage)
    }

    private static func codexArguments(_ r: UniRequest, executable: URL, instructions: String, dir: URL) throws -> [String] {
        let policy = try JSONEncoder().encode(instructions)
        let mcp = try NativeWorkTools.configuration(r.workTools, executable: executable, environment: r.environment)
        // exec rejects manual approval requests, including MCP calls without
        // a read-only annotation. Never route those requests to an auto-approver.
        var args = ["--no-daemon", "exec", "--ignore-user-config", "--skip-git-repo-check",
                    "--sandbox", "read-only", "--json",
                    "-c", r.workTools.isEmpty ? "approval_policy=\"never\"" : "approval_policy=\"on-request\"",
                    "-c", "approvals_reviewer=\"user\"", "-c", "project_doc_max_bytes=0",
                    "-c", "history.persistence=\"none\"", "-c", "mcp_servers=" + mcp,
                    "-c", "features.skip_host_skill_discovery=true",
                    "-c", "model_reasoning_effort=\"\(r.effort)\"",
                    "-c", r.web ? "web_search=\"live\"" : "web_search=\"disabled\"",
                    "-c", "developer_instructions=" + String(decoding: policy, as: UTF8.self)]
        args += ["--ephemeral", "--no-subagents", "-c", "features.multi_agent=false", "-c", "features.multi_agent_v2=false"]
        for feature in ["shell_tool", "shell_snapshot", "unified_exec", "plugins", "apps", "hooks",
                        "computer_use", "browser_use", "in_app_browser", "view_image", "image_generation", "goals"] {
            args += ["-c", "features.\(feature)=false"]
        }
        let schema = dir.appendingPathComponent("schema.json")
        try Data(Provider.schema.utf8).write(to: schema, options: .withoutOverwriting)
        args += ["--output-schema", schema.path, "--output-last-message", dir.appendingPathComponent("answer.json").path]
        if let image = r.image {
            let path = dir.appendingPathComponent("selection.png")
            try image.write(to: path, options: .withoutOverwriting)
            args += ["--image", dir == r.directory ? path.lastPathComponent : path.path]
        }
        return args + ["-"]
    }

    private static func claudeArguments(_ r: UniRequest, instructions: String) -> [String] {
        var tools = [String]()
        var blocked = ["Bash", "PowerShell", "Read", "Write", "Edit", "Glob", "Grep", "NotebookEdit", "WebFetch"]
        if r.web { tools.append("WebSearch") } else { blocked.append("WebSearch") }
        if r.allowAgents { tools.append("Agent") } else { blocked.append("Agent") }
        // Keep OAuth login while excluding local tools, arbitrary MCP servers,
        // personal plugins and inherited settings. Avoid persisting the compact
        // response contract as the system prompt of a later full CCS session.
        var args = ["-p", "--restricted", "--no-chrome", "--strict-mcp-config", "--disable-slash-commands",
                    "--tools", tools.joined(separator: ","), "--permission-prompts", "none",
                    "--disallowedTools", blocked.joined(separator: ","),
                    "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages", "--effort", r.effort,
                    "--system-prompt-snapshot", "off", "--append-system-prompt", instructions,
                    "--json-schema", Provider.schema]
        if !tools.isEmpty { args += ["--allowedTools", tools.joined(separator: ",")] }
        args.append("--no-session-persistence")
        return args
    }

    static func claudeInput(_ payload: Data, image: Data?) throws -> Data {
        var blocks: [[String: Any]] = [["type": "text", "text": String(decoding: payload, as: UTF8.self)]]
        if let image {
            blocks.append(["type": "image", "source": ["type": "base64", "media_type": "image/png",
                                                        "data": image.base64EncodedString()]])
        }
        return try JSONSerialization.data(withJSONObject: [
            "type": "user", "message": ["role": "user", "content": blocks]
        ], options: .withoutEscapingSlashes) + Data([10])
    }
}
