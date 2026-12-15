import CryptoKit
import Darwin
import Foundation

public enum TopicSkill {
    // Preserve this template to recognize files from the original manual installer.
    static func legacyText(command: String) -> String {
        return """
        ---
        name: ccs-topics
        description: Join a CCS topic or read its shared context when the user asks to file or organize this conversation.
        ---
        To list topics, run `\(command) topic list`. On an explicit request to join or create a named topic, run `\(command) topic join NAME`, passing the name as one shell argument. The command identifies the current session and returns the shared brief. Apply that context to the user's task. To refresh it, run `\(command) topic context`. Keep shared decisions and artifact references in BRIEF.md under the topic's conventions. If access requires provider approval, use the normal permission flow.
        """ + "\n"
    }

    private static let footer = "<!-- Managed by CCS. SHA256: "

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isManaged(_ text: String) -> Bool {
        if let tag = text.range(of: footer, options: .backwards) {
            let body = String(text[..<tag.lowerBound])
            return text[tag.lowerBound...] == footer + digest(body) + " -->\n"
        }
        // Older copies contain the absolute CLI path three times. Match the entire document.
        guard let start = text.range(of: "To list topics, run `"),
              let end = text.range(of: " topic list`", range: start.upperBound..<text.endIndex) else { return false }
        return text == legacyText(command: String(text[start.upperBound..<end.lowerBound]))
    }

    @discardableResult public static func install(environment: [String: String], cli: URL = AppInstallation.cli) throws -> [URL] {
        let home = URL(fileURLWithPath: environment["HOME"] ?? CCSPaths.home)
        let roots = [home.appendingPathComponent(".agents"), CCSPaths.claudeConfiguration(in: environment)]
        let command = shellQuote(cli.path)
        let body = """
        ---
        name: ccs-topics
        description: Create a CCS topic from a conversation, file the current session, or read its shared context.
        ---
        To list topics, run `\(command) topic list`. When the user asks to make this conversation a topic, use their topic name or infer a short descriptive one. Run `\(command) topic join NAME` with that name as one argument. This files the current conversation and moves an eligible dedicated workspace when idle.
        If the command reports a sandbox or permission denial, use the normal approval flow to retry the same command with access to the local provider and topic folders. Report any unresolved error. A local BRIEF.md alone does not file a session.
        Use the topic folder and shared brief returned by the command. Report a pending move as pending. Refresh shared context with `\(command) topic context` and maintain important decisions and artifact references in the topic's BRIEF.md.
        """ + "\n"
        let data = Data((body + footer + digest(body) + " -->\n").utf8)
        var files: [URL] = [], errors: [String] = []
        for root in roots {
            let folder = root.appendingPathComponent("skills/ccs-topics")
            let file = folder.appendingPathComponent("SKILL.md")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var info = stat()
                guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                    throw CCSError.message("The existing skill directory is managed elsewhere.")
                }
                // Serialize launches and CLI installs without adding files to the skill.
                let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard fd >= 0 else { throw POSIXError(.EACCES) }
                defer { close(fd) }
                guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
                if lstat(file.path, &info) == 0 {
                    guard info.st_mode & S_IFMT == S_IFREG else { throw CCSError.message("Existing skill kept.") }
                    let old = try Data(contentsOf: file)
                    if old != data {
                        guard let text = String(data: old, encoding: .utf8), isManaged(text) else {
                            throw CCSError.message("Locally modified or unrelated skill kept.")
                        }
                        try data.write(to: file, options: .atomic)
                    }
                } else {
                    guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    try data.write(to: file, options: .withoutOverwriting)
                }
                files.append(file)
            } catch { errors.append(file.path + " — " + error.localizedDescription) }
        }
        guard errors.isEmpty else { throw CCSError.message(errors.joined(separator: "\n")) }
        return files
    }
}
