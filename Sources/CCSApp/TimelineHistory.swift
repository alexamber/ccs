import Foundation
import CCSCore

/// Only alternate-screen milestones need saved previews. Keep each preview
/// short and continue at the last complete line as the provider appends.
actor TimelineHistory {
    struct Message: Equatable, Sendable {
        let prompt: Bool
        let text: String
        let firstLine: String
        let turn: Int
        init(prompt: Bool, text: String, turn: Int) {
            self.prompt = prompt
            // Previews flatten newlines, but the terminal renders one row at a time.
            firstLine = String(text.prefix(120).prefix { !$0.isNewline })
            self.text = text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            self.turn = turn
        }
    }

    private var offset: off_t = 0
    private var inode: ino_t?
    private var messages = [Message]()
    private var turn = 0
    private var modified: timespec?

    private var resolved: URL?
    private var sessionKey: String?
    func messages(for session: Session?, codexHome: URL?) -> [Message] {
        guard let session else { return [] }
        if sessionKey != session.key || (session.transcriptURL != nil && resolved != session.transcriptURL) {
            sessionKey = session.key
            resolved = nil
            inode = nil
            messages.removeAll()
            offset = 0
            turn = 0
        }
        if let file = session.transcriptURL { resolved = file }
        // Some live thread records omit the file path. UUIDv7 embeds the
        // creation date, so we can check the corresponding local day without
        // scanning unrelated conversations. Allow for timezone changes.
        if resolved == nil, session.provider == .codex, let codexHome,
           let uuid = UUID(uuidString: session.id), uuid.uuid.6 >> 4 == 7,
           let ms = Int64(session.id.prefix(13).filter { $0 != "-" }, radix: 16) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy/MM/dd"
            for day in [0, -1, 1] {
                let date = Date(timeIntervalSince1970: Double(ms) / 1000 + Double(day * 86400))
                let folder = codexHome.appendingPathComponent("sessions/" + formatter.string(from: date))
                let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                if let name = names?.first(where: { $0.hasPrefix("rollout-") && $0.hasSuffix("-" + session.id + ".jsonl") }) {
                    resolved = folder.appendingPathComponent(name)
                    break
                }
            }
        }
        guard let resolved else { return [] }
        return read(resolved, provider: session.provider)
    }

    func read(_ url: URL, provider: Provider) -> [Message] {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return messages }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let file = fdopen(fd, "r") else { close(fd); return messages }
        defer { fclose(file) }
        let sameDate = modified?.tv_sec == info.st_mtimespec.tv_sec && modified?.tv_nsec == info.st_mtimespec.tv_nsec
        if inode != info.st_ino || info.st_size < offset || (info.st_size == offset && !sameDate) {
            messages.removeAll()
            offset = 0
            turn = 0
        }
        inode = info.st_ino
        modified = info.st_mtimespec
        guard info.st_size > offset, fseeko(file, offset, SEEK_SET) == 0 else { return messages }
        var line: UnsafeMutablePointer<CChar>?, capacity = 0
        defer { free(line) }
        while offset < info.st_size && !Task.isCancelled {
            let count = getline(&line, &capacity, file)
            guard count > 0, let line, line[count - 1] == 10 else { break }
            offset += off_t(count)
            // Skip tool payloads and reasoning before decoding large JSON objects.
            // JSON fields are unordered. A long message may precede the
            // record type. Check both ends without decoding whole tool payloads.
            let bytes = UnsafeRawBufferPointer(start: line, count: count)
            let prefix = String(decoding: bytes.prefix(512), as: UTF8.self)
            func contains(_ field: String) -> Bool {
                prefix.contains(field) || (count > 512 && String(decoding: bytes.suffix(512), as: UTF8.self).contains(field))
            }
            guard provider == .codex ? contains("\"response_item\"") && contains("\"message\"") :
                contains("\"user\"") || contains("\"assistant\"") else { continue }
            let data = Data(bytesNoCopy: line, count: count, deallocator: .none)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? Record,
                  let (prompt, text) = Self.extract(object, provider: provider) else { continue }
            if prompt { turn += 1 }
            guard turn > 0 else { continue }
            // Keep the most recent reply for each prompt instead of listing
            // every intermediate progress update as a separate turn.
            if !prompt, messages.last?.prompt == false { messages.removeLast() }
            messages.append(Message(prompt: prompt, text: text, turn: turn))
        }
        return messages
    }

    private typealias Record = [String: Any]
    private static func extract(_ record: Record, provider: Provider) -> (Bool, String)? {
        let message: Record
        let role: String
        if provider == .codex {
            guard record["type"] as? String == "response_item", let item = record["payload"] as? Record,
                  item["type"] as? String == "message", let author = item["role"] as? String else { return nil }
            message = item
            role = author
        } else {
            guard record["isSidechain"] as? Bool != true, record["isMeta"] as? Bool != true,
                  record["isCompactSummary"] as? Bool != true, let item = record["message"] as? Record,
                  let author = record["type"] as? String else { return nil }
            message = item
            role = author
        }
        guard role == "user" || role == "assistant" else { return nil }
        let parts = message["content"] as? [Record] ?? []
        let text = (message["content"] as? String ?? parts.compactMap { part -> String? in
            guard let kind = part["type"] as? String else { return nil }
            if kind == "input_image" || kind == "image" { return "[Image]" }
            guard ["input_text", "output_text", "text"].contains(kind), let value = part["text"] as? String,
                  !value.hasPrefix("<image name="), value != "</image>" else { return nil }
            return value
        }.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if role == "user" {
            let hidden = ["<environment_context>", "<codex_internal_context", "<turn_aborted>", "<system-reminder>",
                          "<send_user_message_question_reply>", "<local-command-", "<command-name>", "<permissions instructions>",
                          "# AGENTS.md instructions for "]
            if hidden.contains(where: text.hasPrefix) || text.hasSuffix("Wait for my instructions before changing it.") { return nil }
        }
        return (role == "user", text)
    }
}
