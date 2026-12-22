import Darwin
import Foundation

/// JSONL from the provider can include raw captures, model output and tool
/// payloads. Retain only the final answer and aggregate metrics. Never log it.
struct NativeEvents {
    var id: String?
    var answer: Data?
    var usage = UniUsage(milliseconds: 0)

    mutating func receive(_ data: Data, elapsed: Int) throws {
        typealias Object = [String: Any]
        guard let event = try? JSONSerialization.jsonObject(with: data) as? Object,
              let type = event["type"] as? String else { return }
        let tokens = event["usage"] as? Object
        switch type {
        case "thread.started":
            id = event["thread_id"] as? String
        case "item.completed":
            if let item = event["item"] as? Object, item["type"] as? String == "agent_message",
               let text = item["text"] as? String {
                if usage.firstResponseMilliseconds == nil { usage.firstResponseMilliseconds = elapsed }
                answer = Data(text.utf8)
            }
        case "turn.completed":
            usage.input = tokens?["input_tokens"] as? Int
            usage.output = tokens?["output_tokens"] as? Int
            usage.model = event["model"] as? String
        case "turn.failed":
            throw NativeProcess.error(data)
        case "system" where event["subtype"] as? String == "init":
            usage.model = event["model"] as? String
        case "stream_event":
            if usage.firstResponseMilliseconds == nil, let delta = event["event"] as? Object,
               delta["type"] as? String == "content_block_delta" {
                usage.firstResponseMilliseconds = elapsed
            }
        case "result":
            guard event["is_error"] as? Bool == false else { throw NativeProcess.error(data) }
            id = event["session_id"] as? String
            if let output = event["structured_output"] as? Object {
                answer = try JSONSerialization.data(withJSONObject: output)
            } else if let output = event["result"] as? String {
                answer = Data(output.utf8)
            }
            if let fresh = tokens?["input_tokens"] as? Int {
                usage.input = fresh + (tokens?["cache_read_input_tokens"] as? Int ?? 0)
                    + (tokens?["cache_creation_input_tokens"] as? Int ?? 0)
            }
            usage.output = tokens?["output_tokens"] as? Int
            // Claude reports cumulative *estimated* USD for resumed sessions.
            if let cost = event["total_cost_usd"] as? Double, cost.isFinite, cost >= 0 { usage.costUSD = cost }
            if usage.firstResponseMilliseconds == nil { usage.firstResponseMilliseconds = event["ttft_ms"] as? Int }
        default: break
        }
    }
}

enum NativeProcess {
    typealias Failure = Provider.Failure

    static func elapsed(_ start: ContinuousClock.Instant) -> Int {
        let span = start.duration(to: .now).components
        return Int(span.seconds * 1000 + span.attoseconds / 1_000_000_000_000_000)
    }

    /// Keep a private descriptor but no directory entry or credentials in argv.
    static func anonymousFile(_ dir: URL) throws -> FileHandle {
        let path = dir.appendingPathComponent(UUID().uuidString)
        let fd = open(path.path, O_RDWR | O_EXCL | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.failed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try FileManager.default.removeItem(at: path)
        return file
    }

    static func run(_ process: Process, input: Data, dir: URL, start: ContinuousClock.Instant,
                    timeout: Duration, receive: (Data, Int) throws -> Void) async throws {
        let stdin = try anonymousFile(dir), stderr = try anonymousFile(dir)
        defer { try? stdin.close(); try? stderr.close() }
        try stdin.write(contentsOf: input)
        try stdin.seek(toOffset: 0)
        let out = Pipe()
        let fd = out.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw Failure.failed }
        process.standardInput = stdin
        process.standardError = stderr
        process.standardOutput = out
        try Task.checkCancellation()
        do { try process.run() } catch { throw Failure.missing }

        let deadline = start.advanced(by: timeout)
        var pending = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        do {
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Failure.timedOut }
                let running = process.isRunning
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    pending.append(contentsOf: buffer.prefix(n))
                    guard pending.count < 20 * 1_024 * 1_024 else { throw Failure.malformed }
                    while let i = pending.firstIndex(of: 10) {
                        try receive(pending[..<i], elapsed(start))
                        pending.removeFirst(pending.distance(from: pending.startIndex, to: i) + 1)
                    }
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno != EAGAIN { throw Failure.failed }
                if !running { break }
                try await Task.sleep(for: .milliseconds(16))
            }
            if !pending.isEmpty { try receive(pending, elapsed(start)) }
        } catch {
            if process.isRunning {
                process.terminate()
                await Task.detached {
                    try? await Task.sleep(for: .milliseconds(250))
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }.value
            }
            throw error
        }
        guard process.terminationStatus == 0 else {
            let length = try stderr.seekToEnd()
            try stderr.seek(toOffset: length > 8192 ? length - 8192 : 0)
            throw error(try stderr.read(upToCount: 8192) ?? Data())
        }
    }

    static func error(_ data: Data) -> Failure {
        let message = String(decoding: data.prefix(8_192), as: UTF8.self).lowercased()
        if ["unauthorized", "401", "sign in", "login", "refresh token", "not logged in"].contains(where: message.contains) { return .login }
        if ["connection", "dns", "network", "failed to connect"].contains(where: message.contains) { return .network }
        if message.contains("effort") && (message.contains("support") || message.contains("invalid")) { return .effort }
        if message.contains("unexpected argument") || message.contains("unknown option") { return .outdated }
        return .failed
    }
}
