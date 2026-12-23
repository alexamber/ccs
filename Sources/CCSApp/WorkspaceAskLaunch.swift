import AppKit
import CCSCore
import CCSAskUni

extension WorkspaceLaunch {
    /// Stage only what the interactive provider cannot receive through the
    /// existing session. The shell sees generated filenames, never user text.
    static func prepareAsk(_ ask: TerminalAsk, service: SessionService, settings: Settings,
                           environment: [String: String]) throws -> (Prepared, [URL]) {
        let folder = ask.directory.path
        let action: WorkspaceLaunch
        if let id = ask.sessionID {
            action = .resume(Session(id: id, cwd: folder, title: ask.title, provider: ask.provider))
        } else {
            action = .new(.folder(folder, ask.provider))
        }
        let injected = ask.provider == .codex && ask.sessionID == nil
        var files = [URL]()
        func stage(_ data: Data, extension suffix: String) throws -> String {
            let name = "Ask-" + UUID().uuidString + "." + suffix
            let url = ask.directory.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            files.append(url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return name
        }
        do {
            var prompt = "Carry out the request in my preceding message."
            if !injected {
                let name = try stage(Data(ask.text.utf8), extension: "md")
                prompt = "Carry out my request in @" + name
            }
            let screenshot = try ask.image.map { try stage($0, extension: "png") }
            guard let launch = try action.prepare(document: nil, attachHere: true, settings: settings,
                                                  service: service, environment: environment, request: Operation(),
                                                  askContext: injected ? ask.text : nil),
                  UUID(uuidString: String(launch.key.dropFirst(ask.provider.rawValue.count + 1))) != nil else {
                throw CCSError.message("Couldn’t prepare this session.")
            }
            guard !launch.command.hasPrefix("claude attach ") else {
                throw CCSError.message("This session is already running in Claude. Attach to it in Sessions to continue.")
            }
            var command = launch.command
            if ask.provider == .claude {
                command += " --effort " + shellQuote(ask.effort)
                if !ask.web { command += " --disallowedTools WebSearch,WebFetch" }
            } else {
                let effort = ask.effort == "max" ? "xhigh" : ask.effort
                command += " -c " + shellQuote("model_reasoning_effort=\"\(effort)\"")
                if !ask.web { command += " -c 'web_search=\"disabled\"'" }
            }
            if let name = screenshot {
                if ask.provider == .claude { prompt += "\nReference image @" + name }
                else { command += " --image " + shellQuote(ask.directory.appendingPathComponent(name).path) }
            }
            command += " -- " + shellQuote(prompt)
            var env = launch.environment
            for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID"] { env[key] = nil }
            return (Prepared(key: launch.key, command: command, folder: folder, title: ask.title,
                             provider: launch.provider, environment: env, status: launch.status), files)
        } catch {
            for file in files { _ = unlink(file.path) }
            throw error
        }
    }
}

extension ReportSessionStore {
    /// Use the same terminal store as ⌘N without changing the displayed tab.
    @MainActor func startAsk(_ ask: TerminalAsk, engine: Engine, settings: Settings) async throws -> Session {
        let existing = ask.sessionID.map { ask.provider.rawValue + ":" + $0 }
        let conflict = CCSError.message("This conversation is already open in CCS. Continue in Sessions.")
        if let existing, !reserve(existing) { throw conflict }
        defer { if let existing { cancel(existing) } }
        let (launch, files): (WorkspaceLaunch.Prepared, [URL]) = try await withCheckedThrowingContinuation { continuation in
            engine.perform({ service, env in
                try WorkspaceLaunch.prepareAsk(ask, service: service, settings: settings, environment: env)
            }, completion: { continuation.resume(with: $0) })
        }
        let cleanup = { for file in files { _ = unlink(file.path) } }
        do {
            try Task.checkCancellation()
            guard !terminating, existing.map({ launch.key == $0 }) ?? reserve(launch.key) else { throw conflict }
            defer { cancel(launch.key) }
            let item = ReportRunningSession(launch: launch, report: nil)
            let id = String(launch.key.dropFirst(ask.provider.rawValue.count + 1))
            var session = Session(id: id, cwd: launch.folder, mtime: Date().timeIntervalSince1970,
                                  title: ask.title, provider: ask.provider)
            session.status = "active"
            item.startedFromAsk = true
            item.metadata = session
            item.cleanup = cleanup
            try start(item, command: "exec " + launch.command, environment: launch.environment)
            changed()
            return session
        } catch {
            cleanup()
            throw error
        }
    }
}
