import CCSCore
import Foundation

/// A dedicated client per turn. With a local daemon, the terminal can rejoin
/// a pending tool request. A standalone CLI can only restore saved history.
struct CodexAskSession {
    struct LiveInteraction: Error {}
    private typealias Object = [String: Any]
    private typealias Failure = Provider.Failure
    private let request: UniRequest
    private var threadID: String?
    private var turnID: String?
    private var answer: Answer?
    private var usage = UniUsage(milliseconds: 0)
    private var patches = [String: String]()
    private var finished = false

    static func run(_ request: UniRequest, executable: URL, payload: Data, instructions: String,
                    scratch: URL, timeout: Duration) async throws -> UniResponse {
        guard request.durable else { throw Failure.invalidSession }
        try Task.checkCancellation()
        let connection = CodexRPCConnection.askConnection(environment: request.environment)
        defer { connection?.close() }
        let initialize = try json(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "ccs", "title": "Ask Uni", "version": Product.version],
            "capabilities": ["experimentalApi": true, "requiredHumanApproval": true]
        ]])
        var session = Self(request: request)
        func receive(_ line: Data, _ elapsed: Int) async throws -> AskChannel.Step {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? Object else { throw Failure.malformed }
            if let method = message["method"] as? String {
                let params = message["params"] as? Object ?? [:]
                // Requests and replies use independent ID spaces.
                if let id = message["id"] { return try await session.respond(to: method, id: id, params: params) }
                return try await session.notification(method, params, elapsed: elapsed)
            }
            if let error = message["error"] as? Object {
                if error["code"] as? Int == -32601 { throw Failure.outdated }
                if message["id"] as? Int == 2, request.sessionID != nil { throw Failure.invalidSession }
                throw NativeProcess.error(line)
            }
            guard let response = message["result"] as? Object else { throw Failure.malformed }
            switch message["id"] as? Int {
            case 1:
                return .send([try json(["method": "initialized"]), try session.open(instructions, shared: connection != nil)])
            case 2:
                return .send([try session.startTurn(response, payload: payload)])
            case 3:
                guard let id = session.threadID, let turn = response["turn"] as? Object,
                      let turnID = turn["id"] as? String, !turnID.isEmpty, session.turnID == nil
                else { throw Failure.invalidSession }
                session.turnID = turnID
                await request.interaction.started(id)
                return .next
            default: throw Failure.malformed
            }
        }
        if let connection {
            let start = ContinuousClock.now
            var deadline = start.advanced(by: timeout)
            // Stop needs the exact turn ID, even when pressed between sending
            // turn/start and receiving its acknowledgement.
            var awaitingStart: ContinuousClock.Instant?
            do {
                try connection.sendAsk(initialize)
                while !session.finished {
                    if let awaitingStart {
                        guard ContinuousClock.now < awaitingStart else { throw Failure.timedOut }
                    } else { try Task.checkCancellation() }
                    guard ContinuousClock.now < deadline else { throw Failure.timedOut }
                    guard let data = try connection.receiveAsk(wait: Task.isCancelled ? 50 : 0) else {
                        if !Task.isCancelled { try? await Task.sleep(for: .milliseconds(16)) }
                        continue
                    }
                    let before = ContinuousClock.now
                    let step = try await receive(data, NativeProcess.elapsed(start))
                    deadline = deadline.advanced(by: before.duration(to: .now))
                    if session.turnID != nil { awaitingStart = nil }
                    if case .send(let messages) = step {
                        try Task.checkCancellation()
                        for message in messages { try connection.sendAsk(message) }
                        if session.threadID != nil && session.turnID == nil {
                            awaitingStart = ContinuousClock.now.advanced(by: .seconds(15))
                        }
                    }
                }
            } catch {
                if let thread = session.threadID, let turn = session.turnID, !session.finished {
                    if !Task.isCancelled, error as? Failure == .interaction {
                        // Closing this client leaves the daemon's permission
                        // request unresolved for the terminal. Never resend it.
                        throw LiveInteraction()
                    }
                    // Closing the socket immediately can cancel the interrupt
                    // itself. Wait for the server to acknowledge this exact turn.
                    await Task.detached {
                        try? interrupt(connection, thread: thread, turn: turn)
                    }.value
                }
                throw error
            }
        } else {
            let process = Process()
            process.executableURL = executable
            process.currentDirectoryURL = request.directory
            process.environment = request.environment
            process.arguments = ["app-server", "--stdio", "-c", request.web ? "web_search=\"live\"" : "web_search=\"disabled\"",
                                 "-c", "features.multi_agent=\(request.allowAgents)",
                                 "-c", "features.multi_agent_v2=\(request.allowAgents)"]
            try await AskChannel.run(process, initial: [initialize], scratch: scratch, timeout: timeout, receive: receive)
        }
        guard session.finished, let answer = session.answer, let id = session.threadID else { throw Failure.malformed }
        return UniResponse(answer: answer, sessionID: id, usage: session.usage)
    }

    private static func json(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    private static func interrupt(_ connection: CodexRPCConnection, thread: String, turn: String) throws {
        try connection.sendAsk(json(["id": 4, "method": "turn/interrupt",
            "params": ["threadId": thread, "turnId": turn]]))
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            guard let data = try connection.receiveAsk(wait: 100),
                  let reply = try JSONSerialization.jsonObject(with: data) as? Object else { continue }
            if reply["method"] == nil && reply["id"] as? Int == 4 { return }
        }
    }

    private func open(_ instructions: String, shared: Bool) throws -> Data {
        var params: Object = ["cwd": request.directory.path, "developerInstructions": instructions,
                              "approvalPolicy": "on-request", "approvalsReviewer": "user", "sandbox": "read-only"]
        if shared {
            params["config"] = ["web_search": request.web ? "live" : "disabled",
                                "features": ["multi_agent": request.allowAgents, "multi_agent_v2": request.allowAgents],
                                "agents": ["enabled": request.allowAgents]] as Object
        }
        if let id = request.sessionID {
            params["threadId"] = id
            params["excludeTurns"] = true
        }
        return try Self.json(["id": 2, "method": request.sessionID == nil ? "thread/start" : "thread/resume",
                              "params": params])
    }

    private mutating func startTurn(_ result: Object, payload: Data) throws -> Data {
        guard threadID == nil, let thread = result["thread"] as? Object, let id = thread["id"] as? String,
              UUID(uuidString: id) != nil, request.sessionID == nil || request.sessionID?.lowercased() == id.lowercased(),
              thread["ephemeral"] as? Bool != true,
              (thread["status"] as? Object)?["type"] as? String != "active" else { throw Failure.invalidSession }
        guard result["approvalPolicy"] as? String == "on-request", result["approvalsReviewer"] as? String == "user",
              let sandbox = result["sandbox"] as? Object, sandbox["type"] as? String == "readOnly",
              sandbox["networkAccess"] as? Bool == false else { throw Failure.policyMismatch }
        threadID = id
        usage.model = result["model"] as? String
        usage.effort = request.effort
        var input: [Object] = [["type": "text", "text": String(decoding: payload, as: UTF8.self), "text_elements": []]]
        if let image = request.image {
            input.append(["type": "image", "url": "data:image/png;base64," + image.base64EncodedString()])
        }
        let params: Object = ["threadId": id, "input": input, "effort": request.effort,
                              "outputSchema": try JSONSerialization.jsonObject(with: Data(Provider.schema.utf8))]
        return try Self.json(["id": 3, "method": "turn/start", "params": params])
    }

    private mutating func notification(_ method: String, _ params: Object, elapsed: Int) async throws -> AskChannel.Step {
        guard let threadID, params["threadId"] as? String == threadID, let turnID else { return .next }
        if method == "turn/completed", let turn = params["turn"] as? Object, turn["id"] as? String == turnID {
            guard turn["status"] as? String == "completed" else {
                throw NativeProcess.error(try Self.json(turn["error"] as? Object ?? [:]))
            }
            // Some servers include a summary in the turn instead of replaying every item.
            for item in turn["items"] as? [Object] ?? [] where answer == nil {
                await receiveMessage(item, elapsed: elapsed, finalOnly: true)
            }
            usage.milliseconds = elapsed
            finished = true
            return .finish
        }
        guard params["turnId"] as? String == turnID else { return .next }
        switch method {
        case "thread/tokenUsage/updated":
            if let tokens = params["tokenUsage"] as? Object, let total = tokens["total"] as? Object {
                usage.input = total["inputTokens"] as? Int
                usage.output = total["outputTokens"] as? Int
            }
        case "model/rerouted": usage.model = params["toModel"] as? String ?? usage.model
        case "item/agentMessage/delta":
            if usage.firstResponseMilliseconds == nil { usage.firstResponseMilliseconds = elapsed }
        case "item/started":
            guard let item = params["item"] as? Object else { break }
            switch item["type"] as? String {
            case "mcpToolCall", "dynamicToolCall":
                let names = [item["server"], item["tool"]].compactMap { $0 as? String }
                await request.interaction.progress(names.joined(separator: " · ").singleLine.clipped(90))
            case "webSearch": await request.interaction.progress("Web search")
            case "commandExecution": await request.interaction.progress("Command")
            case "collabAgentToolCall": await request.interaction.progress("Subagent")
            case "fileChange":
                if let id = item["id"] as? String, let changes = item["changes"] as? [Object], !changes.isEmpty {
                    patches[id] = try Self.details(changes)
                }
                await request.interaction.progress("File change")
            default: break
            }
        case "item/completed":
            if let item = params["item"] as? Object {
                if let id = item["id"] as? String { patches[id] = nil }
                await receiveMessage(item, elapsed: elapsed)
            }
        default: break
        }
        return .next
    }

    private mutating func receiveMessage(_ item: Object, elapsed: Int, finalOnly: Bool = false) async {
        guard item["type"] as? String == "agentMessage", let text = item["text"] as? String else { return }
        let moderation = item["moderation"] as? Object
        let display = moderation?["display"] as? Object
        guard moderation?["moderated"] as? Bool != true,
              (display?["mode"] as? String ?? "show") == "show" else { return }
        switch item["phase"] as? String {
        case "commentary", "partial_answer":
            if !finalOnly && answer == nil { await request.interaction.preview(text) }
        case "final_answer", nil:
            if usage.firstResponseMilliseconds == nil { usage.firstResponseMilliseconds = elapsed }
            answer = try? Provider.decode(Data(text.utf8), for: request)
            if let answer { await request.interaction.preview(answer.summary, isAnswer: true) }
        default: break
        }
    }

    private static func details(_ value: Any) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: value,
                                               options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed])
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Keep all decisions scoped to this request. Never send a policy amendment,
    /// saved permission, or approval for a different thread or turn.
    private func respond(to method: String, id: Any, params: Object) async throws -> AskChannel.Step {
        guard let threadID, params["threadId"] as? String == threadID, let turnID,
              params["turnId"] as? String == turnID || (method == "mcpServer/elicitation/request" && params["turnId"] is NSNull)
        else {
            return .send([try Self.json(["id": id, "error": ["code": -32601, "message": "No matching Ask turn"]])])
        }
        guard id is Int || id is String else { throw Failure.malformed }
        let ui = request.interaction
        let result: Object
        switch method {
        case "mcpServer/elicitation/request":
            guard let server = params["serverName"] as? String, !server.trimmed.isEmpty,
                  let mode = params["mode"] as? String else { throw Failure.malformed }
            switch mode {
            case "url":
                guard let url = params["url"] as? String, URL(string: url)?.host != nil else { throw Failure.malformed }
                throw Failure.interaction
            case "openai/userVerification":
                guard ["title", "description", "challenge"].allSatisfy({ (params[$0] as? String)?.trimmed.isEmpty == false })
                    else { throw Failure.malformed }
                throw Failure.interaction
            case "openai/form", "openaiForm":
                guard (params["message"] as? String)?.trimmed.isEmpty == false, params["requestedSchema"] != nil
                    else { throw Failure.malformed }
                throw Failure.interaction
            case "form": break
            default: throw Failure.unsupportedRequest
            }
            guard let schema = params["requestedSchema"] as? Object, schema["type"] as? String == "object",
                  let fields = schema["properties"] as? Object,
                  let message = params["message"] as? String, !message.trimmed.isEmpty else { throw Failure.malformed }
            guard fields.isEmpty else { throw Failure.interaction }
            let meta = params["_meta"] as? Object
            let tool = meta?["tool_name"] as? String
            var detail = message
            if let args = meta?["tool_params"] { detail += "\n\n" + (try Self.details(args)) }
            let allowed = await ui.approve(title: [server, tool].compactMap { $0 }.joined(separator: " · "), detail: detail)
            var reply: Object = ["action": allowed ? "accept" : "decline", "content": NSNull(), "_meta": NSNull()]
            if allowed { reply["content"] = Object() }
            result = reply
        case "item/commandExecution/requestApproval":
            let context = params["networkApprovalContext"] as? Object
            let command = params["command"] as? String
            guard command?.trimmed.isEmpty == false || (context?["host"] as? String)?.trimmed.isEmpty == false
                else { throw Failure.malformed }
            let title = context == nil ? "Run command?" : "Allow network access?"
            let detail = [params["reason"] as? String, params["cwd"] as? String, command, try context.map(Self.details)]
                .compactMap { $0 }.joined(separator: "\n\n")
            let allowed = await ui.approve(title: title, detail: detail)
            result = ["decision": allowed ? "accept" : "decline"]
        case "item/fileChange/requestApproval":
            guard let id = params["itemId"] as? String, let changes = patches[id] else { throw Failure.malformed }
            if let grant = params["grantRoot"], !(grant is NSNull) {
                guard let root = grant as? String, !root.trimmed.isEmpty else { throw Failure.malformed }
                throw Failure.interaction
            }
            let allowed = await ui.approve(title: "Apply file changes?", detail: changes)
            result = ["decision": allowed ? "accept" : "decline"]
        case "item/permissions/requestApproval":
            guard let permissions = params["permissions"] as? Object else { throw Failure.malformed }
            let detail = [params["reason"] as? String, try Self.details(permissions)].compactMap { $0 }.joined(separator: "\n\n")
            let allowed = await ui.approve(title: "Grant access for this turn?", detail: detail)
            result = ["scope": "turn", "permissions": allowed ? permissions : Object()]
        case "item/tool/requestUserInput":
            guard let questions = params["questions"] as? [Object], !questions.isEmpty else { throw Failure.malformed }
            var answers: Object = [:]
            for question in questions {
                guard let key = question["id"] as? String, !key.trimmed.isEmpty, answers[key] == nil,
                      let text = question["question"] as? String, !text.trimmed.isEmpty else { throw Failure.malformed }
                if let secret = question["isSecret"], !(secret is NSNull) {
                    guard let flag = secret as? Bool else { throw Failure.malformed }
                    if flag { throw Failure.interaction }
                }
                let options = question["options"] as? [Object] ?? []
                let labels = options.compactMap { $0["label"] as? String }
                let title = question["header"] as? String ?? "Codex needs input"
                let notes = options.compactMap { option -> String? in
                    guard let label = option["label"] as? String, let info = option["description"] as? String,
                          !info.trimmed.isEmpty else { return nil }
                    return "\(label) — \(info)"
                }
                let response = await ui.ask(title: title, detail: ([text] + notes).joined(separator: "\n\n"), options: labels)
                answers[key] = ["answers": [response].compactMap { $0 }]
                if response == nil { break }
            }
            result = ["answers": answers]
        default: throw Failure.unsupportedRequest
        }
        try Task.checkCancellation()
        return .send([try Self.json(["id": id, "result": result])])
    }
}
