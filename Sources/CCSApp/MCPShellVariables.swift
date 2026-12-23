import CCSCore
import Darwin
import Foundation

/// Supplements only an interactive provider's child environment. The shared
/// engine, history probes, cleanup helpers and inline Asks keep their own env.
enum MCPShellVariables {
    static func readPersonalFile(_ url: URL) -> Data? {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let limit = 16 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
              info.st_size > 0, info.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size else { return nil }
        return data
    }

    // Validate additions against names reported by the shell before saving.
    // A mistakenly pasted token must never land in preferences or command arguments.
    static func checkedExtras(claude: String, codex: String, previous: [String: [String]]?,
                              in environment: [String: String]) throws -> [String: [String]]? {
        var result = [String: [String]]()
        var added = Set<String>()
        for (provider, text) in [(Provider.claude, claude), (.codex, codex)] {
            let names = Set(text.split { $0 == "," || $0.isWhitespace }.map(String.init))
            guard !names.isEmpty else { continue }
            guard names.count <= 64, names.allSatisfy(eligible) else {
                throw CCSError.message("Use only MCP variable names, such as SERVICE_TOKEN. Leave out values and shell commands.")
            }
            result[provider.rawValue] = names.sorted()
            added.formUnion(names.subtracting(previous?[provider.rawValue] ?? []))
        }
        if !added.isEmpty {
            let marker = UUID().uuidString
            let script = "echo \(marker) && compgen -e"
            guard let out = probe("exec /bin/bash --noprofile --norc -c " + shellQuote(script), environment),
                  let start = out.range(of: marker + "\n"),
                  added.isSubset(of: Set(out[start.upperBound...].split(whereSeparator: \.isNewline).map(String.init))) else {
                throw CCSError.message("A name wasn’t found. Check the spelling and export it in your shell, then try again.")
            }
        }
        return result.isEmpty ? nil : result
    }

    static func exports(for provider: Provider, in environment: [String: String],
                        extras: [String: [String]]? = nil) -> [String: String] {
        guard environment["HOME"]?.hasPrefix("/") == true else { return [:] }
        let requested: Set<String>
        switch provider {
        case .claude: requested = ClaudeMCPConfiguration.names(in: environment)
        case .codex: requested = CodexMCPConfiguration.names(in: environment)
        }
        let all = requested.union(extras?[provider.rawValue] ?? [])
        let keys = all.filter { environment[$0]?.isEmpty != false && eligible($0) }.sorted()
        guard !keys.isEmpty, keys.count <= 128 else { return [:] }

        // A non-interactive child sees only exports, never private shell locals.
        // The script contains validated names. Values travel through the pipe,
        // never the command line. Ignore shell startup chatter outside the frame.
        let marker = UUID().uuidString
        let arguments = keys.map { "\"${\($0)-}\"" }.joined(separator: " ")
        let script = "printf '%s\\000' \(marker) \(arguments) \(marker)"
        guard let output = probe("exec /bin/sh -c " + shellQuote(script), environment),
              let start = output.range(of: marker + "\0") else { return [:] }
        let fields = output[start.upperBound...].split(separator: "\0", omittingEmptySubsequences: false)
        guard fields.count >= keys.count + 2, fields[keys.count] == marker else { return [:] }
        var result = [String: String]()
        for (key, value) in zip(keys, fields) where !value.isEmpty {
            result[key] = String(value)
        }
        return result
    }

    private static func probe(_ command: String, _ environment: [String: String]) -> String? {
        let shell = environment["SHELL"] ?? "/bin/zsh"
        guard shell.hasPrefix("/"), let home = environment["HOME"], home.hasPrefix("/") else { return nil }
        let runner = ProcessRunner(environment: environment)
        let directory = URL(fileURLWithPath: home, isDirectory: true)
        guard let response = try? runner.run(shell, ["-l", "-i", "-c", command], timeout: 3, directory: directory),
              response.code == 0 else { return nil }
        return response.out
    }

    private static func eligible(_ name: String) -> Bool {
        guard name.wholeMatch(of: #/[a-zA-Z_][a-zA-Z0-9_]{0,127}/#) != nil else { return false }
        // A tool reference must not change provider identity or how code loads.
        let key = name.uppercased()
        let reserved = ["CCS_", "CLAUDE_", "CLAUDECODE", "CODEX_", "ANTHROPIC_", "OPENAI_",
                        "DYLD_", "LD_", "BASH_", "ZSH_", "GIT_CONFIG", "NODE_", "PYTHON"]
        return !reserved.contains(where: key.hasPrefix) &&
            !["HOME", "USER", "SHELL", "PATH", "PWD", "CDPATH", "IFS", "ENV", "ZDOTDIR", "TMPDIR",
              "TERM", "RUBYOPT", "PERL5OPT"].contains(key)
    }
}
