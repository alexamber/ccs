import Foundation

extension SessionService {
    /// An explicit workspace selection may focus a native client. Check all live candidates so title
    /// matching cannot assign an ambiguous tab to the only session we supplied.
    package func workspaceResumeCommand(_ session: Session, transcript: CodexTranscript = .folded, claudeCommand: String? = nil, cancelled: () -> Bool) throws -> String? {
        try embeddedCommand(session, transcript: transcript, claudeCommand: claudeCommand) { current in
            guard !cancelled() else { throw CancellationError() }
            let candidates: [Session]
            if current.provider == .codex {
                let loaded = try codex.loadedSessions(includeTurns: false)
                candidates = loaded.filter { $0.key != current.key } + [current]
            } else {
                guard let running = liveSessions() else { throw CCSError.message("Couldn’t verify which window owns this Claude conversation.") }
                candidates = running.map { id, process in
                    var session = id == current.id ? current : Session(id: id, cwd: process.cwd ?? "")
                    session.live = process
                    return session
                }
            }
            let context = try terminalSwitchContext(sessions: candidates, codexSocketPath: codex.sharedSocketPath)
            guard !cancelled() else { throw CancellationError() }
            if let target = context.targets.first(where: { $0.key == current.key }) {
                try focusTerminalTarget(target, sessions: candidates)
                return true
            }
            guard context.isComplete,
                  current.provider != .codex || (current.status == "idle" && !context.targets.contains(where: { $0.session == nil })) else {
                throw CCSError.message("The live window couldn’t be identified. Choose its tab in Uni or close its client before resuming here.")
            }
            return false
        }
    }

    /// Resolve again when the user chooses the row. The terminal runs this command
    /// inside CCS. No external terminal window or existing process is moved.
    package func embeddedResumeCommand(_ session: Session, transcript: CodexTranscript = .folded, claudeCommand: String? = nil) throws -> String {
        guard let command = try embeddedCommand(session, transcript: transcript, claudeCommand: claudeCommand, focusLive: { _ in false }) else { throw CancellationError() }
        return command
    }

    private func embeddedCommand(_ session: Session, transcript: CodexTranscript, claudeCommand: String?, focusLive: (Session) throws -> Bool) throws -> String? {
        if session.provider == .codex {
            let native = try codex.current(session.id)
            if native.isLive {
                if try focusLive(native) { return nil }
                guard let socket = codex.sharedSocketPath else {
                    throw CCSError.message("CCS couldn’t reach the Codex server running this conversation.")
                }
                // Reattach the client to the provider that already owns this thread.
                return codex.embeddedAttachCommand(id: native.id, socket: socket, transcript: transcript)
            }
            guard native.isSaved else {
                throw CCSError.message("Codex couldn’t verify the conversation’s live status. Refresh and try again.")
            }
            let current = (try? topicLibrary.load())?.applying(to: native) ?? native
            if let topic = current.topic { try codex.prepareTopicResume(current, in: topic) }
            return codex.resumeCommand(current, transcript: transcript)
        }

        guard let running = liveSessions() else {
            throw CCSError.message("Claude couldn’t verify the conversation’s live status. Refresh and try again.")
        }
        if let live = running[session.id] {
            var current = session; current.live = live
            if try focusLive(current) { return nil }
            guard live.kind == "background" else {
                throw CCSError.message("This conversation is open in Claude. Enter /bg there, then select it here to continue.")
            }
            guard let jobID = live.id?.nonempty else {
                throw CCSError.message("Claude hasn’t reported a background job ID yet. Select the conversation again in a moment.")
            }
            return "claude attach " + shellQuote(jobID)
        }
        guard session.isSaved || session.isLive else {
            throw CCSError.message("Refresh the session list to check whether this conversation can resume.")
        }
        let base = claudeCommand ?? (session.topic == nil ? "claude" : Self.claudeTopicLaunch(cli: AppInstallation.cli.path))
        let access = session.topic.map { " --add-dir " + shellQuote($0.folder) } ?? ""
        return base + access + " --resume " + shellQuote(session.id)
    }
}
