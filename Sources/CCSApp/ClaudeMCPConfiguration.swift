import Darwin
import Foundation

/// Only user-scoped MCP servers can request shell exports. Project entries in
/// the same file belong to individual workspaces, including unrelated ones.
enum ClaudeMCPConfiguration {
    private static let reference = try! NSRegularExpression(
        pattern: #"\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-[^{}]*)?\}"#)

    static func names(in environment: [String: String]) -> Set<String> {
        guard let data = configuration(in: environment),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return [] }

        var names = Set<String>()
        func collect(_ value: Any?) {
            guard let text = value as? String else { return }
            let source = text as NSString
            reference.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, _ in
                if let match { names.insert(source.substring(with: match.range(at: 1))) }
            }
        }
        for case let server as [String: Any] in servers.values {
            collect(server["url"])
            collect(server["command"])
            for argument in server["args"] as? [Any] ?? [] { collect(argument) }
            for field in ["env", "headers"] {
                if let pairs = server[field] as? [String: Any] {
                    for value in pairs.values { collect(value) }
                }
            }
        }
        return names
    }

    private static func configuration(in environment: [String: String]) -> Data? {
        let custom = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        guard let base = custom ?? environment["HOME"], base.hasPrefix("/"),
              !base.utf8.contains(0), !base.split(separator: "/").contains("..") else { return nil }
        let directory = URL(fileURLWithPath: custom ?? base + "/.claude", isDirectory: true)
        // A legacy configuration takes precedence. An unreadable or unsafe
        // file must never select a different configuration by accident.
        let legacy = directory.appendingPathComponent(".config.json")
        var info = stat()
        if lstat(legacy.path, &info) == 0 { return MCPShellVariables.readPersonalFile(legacy) }
        guard errno == ENOENT else { return nil }
        return MCPShellVariables.readPersonalFile(URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent(".claude.json"))
    }
}
