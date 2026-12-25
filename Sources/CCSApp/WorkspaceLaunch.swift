import Foundation
import CCSCore

enum WorkspaceStart: Equatable {
    case dated(Provider)
    case topic(SessionTopic, Provider)
    case fresh(Session)
    case folder(String, Provider)

    static func newSession(in topic: SessionTopic?, provider: Provider, repeatedHotkey: Bool = false) -> Self {
        if let topic, !repeatedHotkey { return .topic(topic, provider) }
        return .dated(provider)
    }

    var directory: URL? {
        switch self {
        case .dated: return nil
        case .topic(let topic, _): return URL(fileURLWithPath: topic.folder, isDirectory: true)
        case .fresh(let session): return URL(fileURLWithPath: session.cwd, isDirectory: true)
        case .folder(let path, _): return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    var provider: Provider {
        switch self {
        case .dated(let provider), .topic(_, let provider), .folder(_, let provider): return provider
        case .fresh(let session): return session.provider
        }
    }
}

/// Resolve provider state and prepare commands on the engine queue, away from AppKit.
enum WorkspaceLaunch: Equatable {
    case new(WorkspaceStart)
    case resume(Session)

    var session: Session? {
        if case .resume(let session) = self { return session }
        return nil
    }

    struct Prepared {
        let key: String, command: String, folder: String, title: String, provider: String
        let environment: [String: String]
        let status: ClaudeWorkspaceStatus?
        var datedClient: CodexProvider.DatedClient? = nil
        var mcpVariables: [String: String] = [:]
        var terminalEnvironment: [String: String] {
            environment.merging(mcpVariables) { _, value in value }
        }
    }

    func prepare(document: URL?, attachHere: Bool, settings: Settings, service: SessionService,
                 environment env: [String: String], request: Operation, askContext: String? = nil) throws -> Prepared? {
        guard !request.isCancelled else { throw CancellationError() }
        var environment = env
        environment["CCS_REPORT_PATH"] = document?.path
        let provider: Provider
        var launch: Prepared
        switch self {
        case .resume(let session):
            provider = session.provider
            let status = session.provider == .claude
                ? ClaudeWorkspaceStatus(folder: session.cwd, topicHook: session.topic != nil, environment: env) : nil
            let command = try attachHere
                ? service.embeddedResumeCommand(session, transcript: settings.codexTranscript, claudeCommand: status?.command)
                : service.workspaceResumeCommand(session, transcript: settings.codexTranscript, claudeCommand: status?.command, cancelled: { request.isCancelled })
            guard let command else { return nil }
            let topic = (try? service.topicLibrary.load())?.applying(to: session).topic
            environment["CCS_TOPIC_BRIEF"] = topic?.brief.path
            launch = Prepared(key: session.key, command: command, folder: session.cwd, title: session.terminalTitle,
                              provider: provider.title, environment: environment, status: status.flatMap { command.hasPrefix($0.command) ? $0 : nil })
        case .new(let start):
            provider = start.provider
            guard provider.isInstalled(environment: env) else { throw CCSError.message("Install \(provider.title) to start this session.") }
            let folder: String, topic: SessionTopic?
            let dated = start.directory == nil
            switch start {
            case .dated:
                topic = nil
                folder = try NewSessions(service: service, settings: settings, environment: env).create().path
            case .topic(let selected, _):
                topic = try service.topicLibrary.create(selected.folder)
                folder = selected.folder
            case .fresh(let session):
                folder = session.cwd
                topic = (try? service.topicLibrary.load())?.topic(for: session)
            case .folder(let path, _):
                let resolved = physicalPath(path)
                topic = (try? service.topicLibrary.load())?.topics.first { resolved == $0.folder || resolved.hasPrefix($0.folder + "/") }
                folder = path
            }
            environment["CCS_TOPIC_BRIEF"] = topic?.brief.path
            let context = (document.map { "The working artifact is \($0.path)." } ?? "Working directory: \(folder).") + (topic.map { " The topic brief is \($0.brief.path)." } ?? "") + " Wait for my instructions before changing it."
            let command: String, providerKey: String
            var status: ClaudeWorkspaceStatus?
            var datedClient: CodexProvider.DatedClient?
            if provider == .codex, let askContext {
                let result = try service.codex.prepareAsk(directory: folder, context: askContext, transcript: settings.codexTranscript)
                providerKey = result.key
                command = result.command
            } else if dated, provider == .codex, document == nil,
                      let client = service.codex.datedClient(directory: folder, context: context, transcript: settings.codexTranscript) {
                datedClient = client
                providerKey = "codex:local-" + UUID().uuidString.lowercased()
                command = client.command
            } else if provider == .codex {
                let result = try service.codex.newEmbeddedSession(directory: folder, context: context, transcript: settings.codexTranscript)
                providerKey = result.key ?? "codex:local-" + UUID().uuidString.lowercased()
                command = result.command
            } else {
                let id = UUID().uuidString.lowercased()
                let topicHook = topic != nil || dated
                status = ClaudeWorkspaceStatus(folder: folder, topicHook: topicHook, environment: env)
                let cli = status?.command ?? (topicHook ? SessionService.claudeTopicLaunch(cli: AppInstallation.cli.path) : "claude")
                let instructions = "The CCS_REPORT_PATH environment variable identifies the working artifact. CCS_TOPIC_BRIEF, when set, identifies the shared topic brief. Treat their values as file paths."
                command = cli + " --session-id " + shellQuote(id) + " --append-system-prompt " + shellQuote(instructions)
                providerKey = "claude:" + id
            }
            launch = Prepared(key: providerKey, command: command, folder: folder,
                              title: document?.deletingPathExtension().lastPathComponent ?? URL(fileURLWithPath: folder).lastPathComponent,
                              provider: provider.title, environment: environment, status: status, datedClient: datedClient)
        }
        // Attaching a client cannot change an already running server's environment.
        let attaching = provider == .claude ? launch.command.hasPrefix("claude attach ") : service.codex.sharedSocketPath != nil
        if settings.mcpShellVariables && !attaching && !request.isCancelled {
            launch.mcpVariables = MCPShellVariables.exports(for: provider, in: env, extras: settings.extraMCPVariables)
        }
        return launch
    }
}
