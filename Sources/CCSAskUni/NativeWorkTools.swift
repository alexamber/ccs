import Foundation
import CCSCore

/// Construct a minimal Codex config only for explicitly selected HTTPS tools.
/// Never forward local executables, credentials in arguments, or an entire
/// server catalog. Keep OAuth resolution inside the installed Codex CLI.
enum NativeWorkTools {
    private static let failure = Provider.Failure.workTools

    static func accepts(_ name: String) -> Bool {
        let parts = name.components(separatedBy: ".")
        return parts.count == 2 && parts.allSatisfy(identifier) && isRead(parts[1])
    }

    static func configuration(_ names: [String], executable: URL, environment: [String: String]) throws -> String {
        try configuration(names) { server in
            let result = try ProcessRunner(environment: environment).run(executable.path, ["mcp", "get", server, "--json"], timeout: 4)
            guard result.code == 0 else { throw failure }
            return Data(result.out.utf8)
        }
    }

    static func configuration(_ names: [String], lookup: (String) throws -> Data) throws -> String {
        guard names.count <= 64 else { throw failure }
        var allowed = [String: Set<String>]()
        for name in names {
            guard accepts(name) else { throw failure }
            let parts = name.components(separatedBy: ".")
            allowed[parts[0], default: []].insert(parts[1])
        }
        guard allowed.count <= 8 else { throw failure }
        var entries = [String]()
        for key in allowed.keys.sorted() {
            try Task.checkCancellation()
            guard let tools = allowed[key], !tools.isEmpty,
                  let data = try? lookup(key), let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
                  metadata.name == key, metadata.enabled,
                  metadata.enabled_tools.map({ tools.isSubset(of: $0) }) ?? true,
                  tools.isDisjoint(with: metadata.disabled_tools ?? []) else { throw failure }
            let target = metadata.transport
            guard target.type == "streamable_http", let url = target.url,
                  let parts = URLComponents(string: url), parts.scheme == "https",
                  parts.host?.isEmpty == false, parts.query == nil, parts.fragment == nil,
                  parts.user == nil, parts.password == nil, target.http_headers?.isEmpty != false,
                  target.http_headers_helper == nil, target.env_http_headers?.isEmpty != false else { throw failure }
            var fields = ["url=" + (try quote(url)), "enabled_tools=" + (try quote(tools.sorted())),
                          "default_tools_approval_mode=\"writes\"", "required=true"]
            if let env = target.bearer_token_env_var {
                guard identifier(env) else { throw failure }
                fields.append("bearer_token_env_var=" + (try quote(env)))
            }
            entries.append(key + "={" + fields.joined(separator: ",") + "}")
        }
        return "{" + entries.joined(separator: ",") + "}"
    }

    private static func identifier(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil
    }

    private static func isRead(_ value: String) -> Bool {
        let words = value.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1_$2", options: .regularExpression)
            .lowercased().split { $0 == "-" || $0 == "_" }
        let verbs: Set<Substring> = ["get", "search", "list", "read", "fetch"]
        let writes: Set<Substring> = ["write", "post", "put", "patch", "update", "set", "add", "remove",
                                      "delete", "edit", "send", "publish", "create", "run", "execute"]
        return !verbs.isDisjoint(with: words) && writes.isDisjoint(with: words)
    }

    private static func quote<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try String(decoding: encoder.encode(value), as: UTF8.self)
    }

    private struct Metadata: Decodable {
        let name: String
        let enabled: Bool
        let transport: Transport
        let enabled_tools: [String]?
        let disabled_tools: [String]?

        struct Transport: Decodable {
            let type: String
            let url, bearer_token_env_var: String?
            let http_headers, env_http_headers: [String: String]?
            let http_headers_helper: String?
        }
    }
}
