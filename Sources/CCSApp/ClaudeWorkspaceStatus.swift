import Foundation
import CCSCore

/// A launch-scoped Claude status line. The user's settings stay untouched.
/// A private channel keeps concurrent sessions and reopened windows independent.
final class ClaudeWorkspaceStatus {
    let command: String
    private let channel = UUID().uuidString
    private(set) var settingsFile: URL?
    private var observer: NSObjectProtocol?
    private(set) var limits: ClaudeLimits?

    init?(folder: String, topicHook: Bool, environment: [String: String], cli: URL = AppInstallation.cli) {
        guard cli.lastPathComponent == "ccs", FileManager.default.isExecutableFile(atPath: cli.path) else { return nil }
        let config = CCSPaths.claudeConfiguration(in: environment)
        // Never promote project commands to command-line settings. Defer to Claude
        // if a project has its own status line or we cannot interpret its settings.
        var parent = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        while !parent.path.isEmpty, parent.path != "/" {
            let directory = parent.appendingPathComponent(".claude")
            if directory.standardizedFileURL.path != config.standardizedFileURL.path {
                for name in ["settings.local.json", "settings.json"] {
                    guard let project = Self.settings(directory.appendingPathComponent(name)),
                          project["statusLine"] == nil else { return nil }
                }
            }
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) { break }
            parent.deleteLastPathComponent()
        }
        guard let user = Self.settings(config.appendingPathComponent("settings.json")),
              user["disableAllHooks"] as? Bool != true else { return nil }
        var status: [String: Any] = ["type": "command"]
        let report = shellQuote(cli.path) + " --ccs-status-line " + channel
        status["command"] = report
        if let configured = user["statusLine"] {
            guard let existing = configured as? [String: Any], existing["type"] as? String == "command",
                  let original = existing["command"] as? String, !original.isEmpty else { return nil }
            status = existing
            // Claude runs the configured command in its own shell after trust
            // checks. Pass its bytes through unmodified, including on parse errors.
            status["command"] = report + " --forward | (\n" + original + "\n)"
        }
        var settings = topicHook ? SessionService.claudeTopicSettings(cli: cli.path) : [:]
        settings["statusLine"] = status
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.withoutEscapingSlashes]) else { return nil }
        // Keep a user's existing script out of the long-lived process arguments.
        if user["statusLine"] != nil {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("ccs-\(channel).json")
            let fd = open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.write(contentsOf: data)
                try file.close()
            } catch {
                try? FileManager.default.removeItem(at: path)
                return nil
            }
            settingsFile = path
            command = "claude --settings " + shellQuote(path.path)
        } else {
            command = "claude --settings " + shellQuote(String(decoding: data, as: UTF8.self))
        }
    }

    private static func settings(_ url: URL) -> [String: Any]? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? [:] : nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? file.read(upToCount: 1_048_577), data.count <= 1_048_576 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func listen() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: ClaudeLimits.notification,
            object: channel, queue: .main) { [weak self] note in
                guard let payload = note.userInfo?["limits"] as? Data, payload.count < 4096,
                      let limits = try? JSONDecoder().decode(ClaudeLimits.self, from: payload) else { return }
                self?.limits = limits
            }
    }

    deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if let settingsFile { try? FileManager.default.removeItem(at: settingsFile) }
    }
}
