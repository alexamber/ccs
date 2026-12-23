import Foundation
import CCSCore

enum CodexMCPConfiguration {
    static func names(in environment: [String: String]) -> Set<String> {
        let custom = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        guard let base = custom ?? environment["HOME"],
              base.hasPrefix("/") || base == "~" || base.hasPrefix("~/"),
              !base.utf8.contains(0), !base.split(separator: "/").contains("..") else { return [] }
        let home = CodexProvider.dataDirectory(environment)
        guard let data = MCPShellVariables.readPersonalFile(home.appendingPathComponent("config.toml")),
              let config = String(data: data, encoding: .utf8) else { return [] }
        let personal = references(in: config)
        guard !personal.isEmpty else { return [] }

        // Avoid trusted project overrides. The JSON can contain literal secrets, so never log it.
        var env = environment
        env["CODEX_HOME"] = home.path
        guard let result = try? ProcessRunner(environment: env).run("/usr/bin/env", ["codex", "mcp", "list", "--json"],
                                                                    timeout: 2, directory: URL(fileURLWithPath: "/")),
              result.code == 0,
              let servers = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [[String: Any]] else { return [] }
        var names = Set<String>()
        for server in servers {
            guard server["enabled"] as? Bool == true, let name = server["name"] as? String,
                  let allowed = personal[name], let transport = server["transport"] as? [String: Any] else { continue }
            var local = Set<String>()
            for entry in transport["env_vars"] as? [Any] ?? [] {
                if let key = entry as? String { local.insert(key) }
                if let item = entry as? [String: String], item["source"] == "local", let key = item["name"] { local.insert(key) }
            }
            if let headers = transport["env_http_headers"] as? [String: String] { local.formUnion(headers.values) }
            if let key = transport["bearer_token_env_var"] as? String { local.insert(key) }
            names.formUnion(local.intersection(allowed))
        }
        return names
    }

    // Codex merges plugins into the list. Only accept literal references declared for that same
    // personal server. Leave interpretation of TOML, enablement and remote sources to Codex.
    private static func references(in config: String) -> [String: Set<String>] {
        var result = [String: Set<String>]()
        var server: String?, headers = false, array = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.wholeMatch(of: #/\[\s*mcp_servers\s*\.\s*(["'][^"']+["']|[\w-]+)\s*(\.\s*env_http_headers)?\s*\]/#)
                server = header.map { $0.1.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
                headers = header?.2 != nil
                array = false
                continue
            }
            guard let server else { continue }
            let field = line.prefixMatch(of: #/(env_vars|env_http_headers|bearer_token_env_var)\s*=/#)?.1
            if field == "env_vars" { array = true }
            guard array || headers || field != nil else { continue }
            let pattern = array ? #/(?:^|,|\[|\bname\s*=)\s*["']([A-Za-z_][A-Za-z0-9_]*)["']/#
                                : #/=\s*["']([A-Za-z_][A-Za-z0-9_]*)["']/#
            for match in line.matches(of: pattern) {
                result[server, default: []].insert(String(match.1))
            }
            if line.contains("]") { array = false }
        }
        return result
    }
}
