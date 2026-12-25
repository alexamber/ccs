import Foundation
import Darwin
import SQLite3

/// A child has no launch command, topic membership or terminal target.
package struct CodexAgent: Identifiable, Equatable {
    package let id, parent, name, task: String
    let path: String
    package var depth = 0
    package var state: State = .saved
    package enum State: String { case working = "Working", completed = "Completed", stopped = "Stopped", saved = "Saved" }
}

package struct AgentEntry: Identifiable, Equatable {
    package let id: Int64
    package let label, text: String
}

/// This index is independent of the picker. Codex can omit thread spawns
/// from thread/list even when it exposes their stored parent IDs.
package struct CodexAgents {
    let home, links: URL
    package init(environment: [String: String]) {
        home = CodexProvider.dataDirectory(environment)
        links = URL(fileURLWithPath: environment["HOME"] ?? CCSPaths.home)
            .appendingPathComponent(".config/ccs/agent-parents")
    }

    func parent(of id: String) -> String? {
        guard UUID(uuidString: id) != nil,
              let value = try? String(contentsOf: links.appendingPathComponent(id), encoding: .utf8),
              UUID(uuidString: value) != nil else { return nil }
        return value
    }

    // One immutable, UUID-only record per observed exec. A resume must never
    // change the original parent. Only exec rows in this Codex home use it.
    func remember(_ id: String, parent: String) throws {
        guard UUID(uuidString: id) != nil, UUID(uuidString: parent) != nil, id != parent else { return }
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(parent.utf8).write(to: links.appendingPathComponent(id), options: .withoutOverwriting)
    }

    private func rows(observed: [String: String] = [:]) throws -> [CodexAgent] {
        let failure = CCSError.message("Couldn’t read the local Codex agent index. Check Codex history and try again.")
        let files = try FileManager.default.contentsOfDirectory(atPath: home.path)
        guard let file = files.filter({ $0.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil })
            .max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { throw failure }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(home.appendingPathComponent(file).path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw failure }
        sqlite3_busy_timeout(db, 300)
        let sql = """
        SELECT id, source, rollout_path, substr(title,1,300) FROM threads
        WHERE archived=0 AND (source='exec' OR source LIKE '%thread_spawn%')
        ORDER BY updated_at DESC, id
        """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { throw failure }
        func field(_ column: Int32) -> String {
            sqlite3_column_text(query, column).map { String(cString: $0) } ?? ""
        }
        var result = [CodexAgent]()
        while true {
            let code = sqlite3_step(query)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { throw failure }
            let id = field(0), source = field(1), path = field(2), task = cleanText(field(3))
            guard UUID(uuidString: id) != nil, path.hasSuffix("-" + id + ".jsonl"),
                  path.hasPrefix(home.path + "/sessions/"), !path.contains("/../") else { continue }
            let parent: String, name: String
            if !observed.isEmpty {
                // A worker can also hold locks for internal helpers.
                if source == "exec", let parent = observed[id], self.parent(of: id) == nil {
                    try? remember(id, parent: parent)
                }
                continue
            }
            if source == "exec" {
                guard let link = self.parent(of: id) else { continue }
                parent = link
                name = String(task.prefix(90)).nonempty ?? "CLI run"
            } else {
                guard let record = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any],
                      let agent = record["subagent"] as? [String: Any], let spawn = agent["thread_spawn"] as? [String: Any],
                      let link = spawn["parent_thread_id"] as? String else { continue }
                parent = link
                let role = (spawn["agent_path"] as? String)?.split(separator: "/").last.map(String.init)
                name = role ?? cleanText(spawn["agent_nickname"]).nonempty ?? "Agent"
            }
            result.append(CodexAgent(id: id, parent: parent, name: name, task: task, path: path))
        }
    }

    package func children(of root: String) throws -> [CodexAgent] {
        let groups = Dictionary(grouping: try rows(), by: \.parent)
        var seen: Set<String> = [root]
        var pending = (groups[root] ?? []).reversed().map { $0 }
        var tree = [CodexAgent]()
        while var agent = pending.popLast() {
            guard seen.insert(agent.id).inserted else { continue }
            agent.state = state(agent)
            tree.append(agent)
            for var child in (groups[agent.id] ?? []).reversed() {
                child.depth = agent.depth + 1
                pending.append(child)
            }
        }
        return tree
    }

    private func state(_ agent: CodexAgent) -> CodexAgent.State {
        // The daemon can say notLoaded for an active standalone CLI process.
        // A completed turn also takes precedence over an idle writer.
        if let file = Self.reader(agent.path) {
            defer { try? file.close() }
            let size = (try? file.seekToEnd()) ?? 0
            try? file.seek(toOffset: size - min(size, 32768))
            if let data = try? file.read(upToCount: 32768) {
                for line in data.split(separator: 10).reversed() {
                    guard line.prefix(160).range(of: Data("\"event_msg\"".utf8)) != nil,
                          let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let payload = event["payload"] as? [String: Any] else { continue }
                    switch payload["type"] as? String {
                    case "task_complete": return .completed
                    case "turn_aborted", "task_failed": return .stopped
                    default: break
                    }
                    break
                }
            }
        }
        let fd = open(home.appendingPathComponent("thread-writer-locks/\(agent.id).lock").path,
                      O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .saved }
        defer { close(fd) }
        var lock = flock()
        lock.l_type = Int16(F_RDLCK)
        lock.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type == F_WRLCK ? .working : .saved
    }

    static func reader(_ path: String) -> FileHandle? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { close(fd); return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

/// Read complete rollout records incrementally. Never render internal context,
/// hidden reasoning, tool payloads or executable markup.
package final class AgentTranscript {
    private var path = ""
    private var inode: ino_t = 0
    private var offset: Int64 = 0
    private var entries = [AgentEntry]()
    package init() {}

    package func read(_ agent: CodexAgent) throws -> [AgentEntry] {
        guard let handle = CodexAgents.reader(agent.path) else { throw CCSError.message("Agent transcript unavailable.") }
        defer { try? handle.close() }
        var info = stat()
        let fd = dup(handle.fileDescriptor)
        guard fd >= 0 else { throw CCSError.message("Couldn’t open agent transcript.") }
        guard fstat(fd, &info) == 0, let file = fdopen(fd, "r") else {
            close(fd)
            throw CCSError.message("Couldn’t read agent transcript.")
        }
        defer { fclose(file) }
        if path != agent.path || inode != info.st_ino || info.st_size < offset {
            path = agent.path; inode = info.st_ino; offset = 0; entries.removeAll()
        }
        guard info.st_size > offset, fseeko(file, offset, SEEK_SET) == 0 else { return entries }
        var line: UnsafeMutablePointer<CChar>?, capacity = 0
        defer { free(line) }
        while offset < info.st_size {
            let count = getline(&line, &capacity, file)
            guard count > 0, let line, line[count - 1] == 10 else { break }
            let start = offset
            offset += Int64(count)
            guard count < 8 * 1024 * 1024 else { continue }
            let data = Data(bytesNoCopy: line, count: count, deallocator: .none)
            guard let entry = Self.entry(data, at: start) else { continue }
            entries.append(entry)
        }
        return entries
    }

    static func entry(_ data: Data, at id: Int64) -> AgentEntry? {
        typealias Record = [String: Any]
        guard data.prefix(512).range(of: Data("\"event_msg\"".utf8)) != nil || data.suffix(512).range(of: Data("\"event_msg\"".utf8)) != nil,
              let event = try? JSONSerialization.jsonObject(with: data) as? Record,
              event["type"] as? String == "event_msg", let payload = event["payload"] as? Record else { return nil }
        let label, text: String
        switch payload["type"] as? String {
        case "agent_message", "user_message":
            label = payload["type"] as? String == "user_message" ? "Task" : "Agent"
            text = payload["message"] as? String ?? ""
        case "item_completed":
            guard let item = payload["item"] as? Record else { return nil }
            switch item["type"] as? String {
            case "AgentMessage", "UserMessage":
                label = item["type"] as? String == "UserMessage" ? "Task" : "Agent"
                text = (item["content"] as? [Record] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            case "CommandExecution":
                label = item["exit_code"] as? Int == 0 ? "Command" : "Command · " + cleanText(item["status"])
                let arguments = item["command"] as? [String]
                let command = arguments?.last ?? item["command"] as? String ?? ""
                text = command.count > 500 ? String(command.prefix(500)) + "…" : command
            case "FileChange":
                label = "Files"
                let paths = (item["changes"] as? Record)?.keys.sorted()
                    ?? (item["changes"] as? [Record] ?? []).compactMap { $0["path"] as? String }
                text = paths.joined(separator: "\n")
            default: return nil
            }
        default: return nil
        }
        guard !text.isEmpty else { return nil }
        return AgentEntry(id: id, label: label, text: text)
    }
}

extension CodexAgents {
    // Match an inherited parent ID and a writer file held by the same exec
    // process. Never infer parentage from timestamps, prompts or folders.
    func observe(_ output: String, execParent: (Int32) -> String? = ProcessArguments.execParent) {
        let directory = home.appendingPathComponent("thread-writer-locks").path
        var observed = [String: String]()
        var pid: Int32?, parent: String?
        for line in output.split(separator: "\n") {
            switch line.first {
            case "p": pid = Int32(line.dropFirst()); parent = nil
            case "c":
                if line == "ccodex", let pid { parent = execParent(pid) }
            case "n":
                guard let parent, let pid else { continue }
                let path = String(line.dropFirst()) as NSString
                guard path.deletingLastPathComponent == directory, path.pathExtension == "lock" else { continue }
                let id = (path.lastPathComponent as NSString).deletingPathExtension
                guard UUID(uuidString: id) != nil, self.parent(of: id) == nil,
                      execParent(pid) == parent else { continue }
                observed[id] = parent
            default: continue
            }
        }
        if !observed.isEmpty { _ = try? rows(observed: observed) }
    }
}

/// A lock is created when a worker starts. Check again after startup to allow
/// its metadata to reach disk. Never run a process scan on every picker refresh.
package final class AgentObserver {
    private let queue = DispatchQueue(label: "ccs.agents", qos: .utility)
    private var timer: DispatchSourceTimer?
    package init() {}
    package func stop() { timer?.cancel(); timer = nil }
    deinit { stop() }

    package func start(environment: [String: String]) {
        stop()
        let index = CodexAgents(environment: environment)
        let path = index.home.appendingPathComponent("thread-writer-locks").path
        let runner = ProcessRunner(environment: environment)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var last: timespec?, retry = false
        timer.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(300))
        timer.setEventHandler {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
            let changed = last?.tv_sec != info.st_mtimespec.tv_sec || last?.tv_nsec != info.st_mtimespec.tv_nsec
            guard changed || retry else { return }
            retry = changed
            last = info.st_mtimespec
            if let result = try? runner.run("/usr/sbin/lsof", ["-nP", "-a", "-c", "codex", "-Fpcn", "+d", path], timeout: 4) {
                index.observe(result.out)
            }
        }
        self.timer = timer
        timer.resume()
    }
}
