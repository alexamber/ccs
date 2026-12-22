import Darwin
import Foundation

struct AskPrompt: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let options: [String]
    let isApproval: Bool
}

/// Transient provider updates. Only validated answer text or a public
/// assistant message is ever passed to the view.
struct AskPreview: Equatable {
    let text: String
    let isAnswer: Bool
}

/// One set of callbacks per turn. No handler means decline, including in tests.
struct AskInteraction {
    var onStart: @MainActor (String) -> Void = { _ in }
    var onProgress: @MainActor (String) -> Void = { _ in }
    var onPreview: @MainActor (AskPreview) -> Void = { _ in }
    var onPrompt: @MainActor (AskPrompt) async -> String? = { _ in nil }

    func started(_ id: String) async { await onStart(id) }

    func progress(_ label: String) async { await onProgress(label) }

    func preview(_ value: String, isAnswer: Bool = false) async {
        let text = String(value.prefix(512)).trimmed
        guard !Task.isCancelled, !text.isEmpty else { return }
        if !isAnswer && (text.hasPrefix("{") || text.hasPrefix("[") || text.hasPrefix("```")) { return }
        await onPreview(AskPreview(text: text, isAnswer: isAnswer))
    }

    func approve(title: String, detail: String) async -> Bool {
        guard !Task.isCancelled, detail.utf8.count <= 65_536 else { return false }
        let answer = await onPrompt(AskPrompt(title: title, detail: detail, options: [], isApproval: true))
        return !Task.isCancelled && answer == "allow"
    }

    func ask(title: String, detail: String, options: [String]) async -> String? {
        guard !Task.isCancelled else { return nil }
        return await onPrompt(AskPrompt(title: title, detail: detail, options: options, isApproval: false))
    }
}

/// A private, duplex JSON-lines connection for a single provider turn. Leave stdin
/// open for permission responses. Don't put selection contents in argv or logs.
enum AskChannel {
    typealias Failure = Provider.Failure
    enum Step {
        case send([Data])
        case next
        case finish
    }

    static func run(_ process: Process, initial: [Data], scratch: URL, timeout: Duration,
                    receive: (Data, Int) async throws -> Step) async throws {
        let start = ContinuousClock.now
        var deadline = start.advanced(by: timeout)
        let input = Pipe(), output = Pipe()
        let err = try NativeProcess.anonymousFile(scratch)
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        defer { try? writer.close(); try? reader.close(); try? err.close() }
        let outFD = reader.fileDescriptor, inFD = writer.fileDescriptor
        for fd in [outFD, inFD] {
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw Failure.failed }
        }
        guard fcntl(inFD, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.failed }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = err
        try Task.checkCancellation()
        do { try process.run() } catch { throw Failure.missing }

        var outgoing = Data(), pending = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        func enqueue(_ lines: [Data]) {
            for line in lines {
                outgoing.append(line)
                if line.last != 10 { outgoing.append(10) }
            }
        }
        func shutdown(gracefully: Bool) async {
            try? writer.close()
            guard process.isRunning else { return }
            await Task.detached {
                if gracefully {
                    for _ in 0..<50 where process.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
                }
                if process.isRunning {
                    process.terminate()
                    for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }.value
        }
        enqueue(initial)
        do {
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Failure.timedOut }
                var active = false
                if !outgoing.isEmpty {
                    let written = outgoing.withUnsafeBytes { Darwin.write(inFD, $0.baseAddress, min($0.count, 65_536)) }
                    if written > 0 {
                        outgoing.removeFirst(written)
                        active = true
                    } else if written < 0 && errno != EINTR && errno != EAGAIN {
                        throw Failure.failed
                    }
                }
                let running = process.isRunning
                let n = Darwin.read(outFD, &buffer, buffer.count)
                if n > 0 {
                    pending.append(contentsOf: buffer.prefix(n))
                    guard pending.count < 24 * 1_024 * 1_024 else { throw Failure.malformed }
                    while let i = pending.firstIndex(of: 10) {
                        let line = pending[..<i]
                        pending.removeFirst(pending.distance(from: pending.startIndex, to: i) + 1)
                        if line.isEmpty { continue }
                        let before = ContinuousClock.now
                        switch try await receive(line, NativeProcess.elapsed(start)) {
                        case .send(let data): enqueue(data)
                        case .next: break
                        case .finish:
                            await shutdown(gracefully: true)
                            try Task.checkCancellation()
                            return
                        }
                        // User time spent deciding on a prompt is outside the provider budget.
                        deadline = deadline.advanced(by: before.duration(to: .now))
                        try Task.checkCancellation()
                    }
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno != EAGAIN { throw Failure.failed }
                if !running { break }
                // Large screenshots span many pipe buffers. Retry a blocked
                // write promptly without busy-polling while the model works.
                if !active { try await Task.sleep(for: .milliseconds(outgoing.isEmpty ? 16 : 1)) }
            }
            if !pending.isEmpty { _ = try await receive(pending, NativeProcess.elapsed(start)) }
            if process.terminationStatus != 0 {
                let length = try err.seekToEnd()
                try err.seek(toOffset: length > 8192 ? length - 8192 : 0)
                throw NativeProcess.error(try err.read(upToCount: 8192) ?? Data())
            }
        } catch {
            await shutdown(gracefully: false)
            throw error
        }
    }
}
