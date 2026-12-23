import CCSCore
import Darwin
import Foundation

/// One replaceable snapshot per thread. Keep rendered pages away from the raw captures.
struct Archive {
    private let directory: URL
    private var briefs: URL { directory.appendingPathComponent("Briefs", isDirectory: true) }

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Ask Uni", isDirectory: true)) {
        self.directory = directory
    }

    private func snapshot(_ thread: Conversation) -> URL {
        directory.appendingPathComponent(thread.id.uuidString + ".json")
    }

    private func page(_ turn: Turn) -> URL {
        briefs.appendingPathComponent(turn.id.uuidString + ".html")
    }

    func load() throws -> [Conversation] {
        try load(onUnreadable: { _ in })
    }

    /// Keep a damaged snapshot untouched so other conversations are still available.
    func load(onUnreadable: (URL) -> Void) throws -> [Conversation] {
        guard try privateDirectory(directory, create: false) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        var history: [Conversation] = []
        for url in files where url.pathExtension == "json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            do {
                let thread = try decoder.decode(Conversation.self, from: read(url))
                guard thread.id == id else { throw CocoaError(.fileReadCorruptFile) }
                history.append(thread)
            } catch {
                onUnreadable(url)
            }
        }
        return history.sorted { $0.updated > $1.updated }
    }

    func sessionDirectory(_ id: UUID) throws -> URL {
        try privateDirectory(directory, create: true)
        let root = directory.appendingPathComponent("Sessions", isDirectory: true)
        try privateDirectory(root, create: true)
        let url = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try privateDirectory(url, create: true)
        return url
    }

    /// Set visibility before the provider creates a discoverable record. Derive
    /// the path from the archive and ID, never from untrusted snapshot paths.
    func prepareSession(_ id: UUID, asksOnly: Bool) throws -> URL {
        let directory = try sessionDirectory(id)
        let marker = directory.appendingPathComponent(UniSessionVisibility.markerName)
        if asksOnly { try write(Data(), to: marker) }
        else { try remove(marker) }
        return directory
    }

    /// Keep a private local copy as a starting document when no native session exists.
    func handoff(_ item: Conversation) throws -> URL {
        try privateDirectory(directory, create: true)
        let handoffs = directory.appendingPathComponent("Handoffs", isDirectory: true)
        try privateDirectory(handoffs, create: true)
        let folder = handoffs.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try privateDirectory(folder, create: true)
        let url = folder.appendingPathComponent("Ask Uni.md")
        let blocks = item.turns.map { turn in
            let sections = turn.answer.sections.map { $0.heading + "\n" + $0.body }
            let links = turn.answer.sources.map { $0.title + " · " + $0.url }
            return (["## Question", turn.question, turn.context, "## Answer", turn.answer.summary] + sections + links)
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        try write(Data(blocks.joined(separator: "\n\n---\n\n").utf8), to: url)
        return url
    }

    func save(_ thread: Conversation) throws {
        guard thread.retention != .temporary else { return }
        try privateDirectory(directory, create: true)
        try write(JSONEncoder().encode(thread), to: snapshot(thread))
    }

    func delete(_ thread: Conversation) throws {
        guard try privateDirectory(directory, create: false) else { return }
        if try privateDirectory(briefs, create: false) {
            for turn in thread.turns { try remove(page(turn)) }
        }
        let handoffs = directory.appendingPathComponent("Handoffs", isDirectory: true)
        if try privateDirectory(handoffs, create: false) {
            let folder = handoffs.appendingPathComponent(thread.id.uuidString, isDirectory: true)
            if try privateDirectory(folder, create: false) {
                try remove(folder.appendingPathComponent("Ask Uni.md"))
                // Preserve any additional documents created in the workspace.
                _ = rmdir(folder.path)
            }
        }
        try remove(snapshot(thread))
    }

    func brief(for turn: Turn) throws -> URL {
        try privateDirectory(directory, create: true)
        try privateDirectory(briefs, create: true)
        let url = page(turn)
        try write(Data(Self.html(turn).utf8), to: url)
        return url
    }

    @discardableResult
    private func privateDirectory(_ url: URL, create: Bool) throws -> Bool {
        if create {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if !create && errno == ENOENT { return false }
            throw CocoaError(.fileReadNoPermission)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw CocoaError(.fileReadNoPermission) }
        return true
    }

    private func read(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
        return try file.readToEnd() ?? Data()
    }

    /// Use mode 0600 from the first byte through the atomic replacement.
    private func write(_ data: Data, to url: URL) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        let fd = open(staging.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(staging.path) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard rename(staging.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private func remove(_ url: URL) throws {
        if unlink(url.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
    }
}

extension Archive {
    static func snippet(_ thread: Conversation, query: String) -> String? {
        guard !query.trimmed.isEmpty else { return excerpt(thread.turns.last?.answer.summary ?? thread.title) }
        return match(thread, query: query)?.text
    }

    static func matchTurn(_ thread: Conversation, query: String) -> UUID? {
        match(thread, query: query)?.id
    }

    /// Match all words across the whole conversation. Prefer the strongest passage,
    /// breaking ties in favor of a recent answer. Fold a field once for all terms.
    private static func match(_ thread: Conversation, query: String) -> (text: String, id: UUID)? {
        let terms = query.split(whereSeparator: \.isWhitespace).map { String($0) }
        guard !terms.isEmpty else { return nil }
        let needles = terms.map { Data(fold($0).utf8) }
        var matched = Set<Int>()
        var best: (field: String, term: Int, id: UUID)?
        var bestCount = 0
        func consider(_ field: String, _ id: UUID) {
            guard !field.isEmpty, bestCount < terms.count else { return }
            let bytes = Data(fold(field).utf8)
            var first = Int.max, index = 0, count = 0
            for (i, needle) in needles.enumerated() {
                if let range = bytes.range(of: needle) {
                    if range.lowerBound < first { first = range.lowerBound; index = i }
                    matched.insert(i)
                    count += 1
                }
            }
            if count > bestCount {
                best = (field, index, id)
                bestCount = count
            }
        }
        if let request = thread.workspaceRequest {
            consider(request.question, thread.id)
            consider(request.context, thread.id)
            consider(request.origin, thread.id)
        }
        for turn in thread.turns.reversed() {
            consider(turn.answer.summary, turn.id)
            consider(turn.question, turn.id)
            for section in turn.answer.sections {
                consider(section.heading, turn.id)
                consider(section.body, turn.id)
            }
            consider(turn.context, turn.id)
            if let origin = turn.origin { consider(origin, turn.id) }
            if let action = turn.quickAction { consider(action, turn.id) }
            for source in turn.answer.sources {
                consider(source.title, turn.id)
                consider(source.url, turn.id)
            }
            if bestCount == terms.count { break }
        }
        guard matched.count == terms.count, let best else { return nil }
        // Folding may change byte lengths. Locate the excerpt in the original text.
        let hit = best.field.range(of: terms[best.term], options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
        return (excerpt(best.field, around: hit?.lowerBound), best.id)
    }

    private static func fold(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func excerpt(_ text: String, around hit: String.Index? = nil) -> String {
        let start = text.index(hit ?? text.startIndex, offsetBy: -42, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: 155, limitedBy: text.endIndex) ?? text.endIndex
        let body = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + body + (end == text.endIndex ? "" : "…")
    }
}

extension Archive {
    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func reference(_ source: SourceLink) -> String? {
        guard let url = source.destination, let domain = url.host, !domain.isEmpty else { return nil }
        return """
        <li><a href="\(escape(url.absoluteString))" rel="noopener noreferrer">\(escape(source.title.isEmpty ? domain : source.title))</a> <span>\(escape(domain))</span></li>
        """
    }

    /// Render model text as text. Never embed raw captures, prompts or executable model HTML.
    static func html(_ turn: Turn) -> String {
        let answer = turn.answer
        let date = turn.date.formatted(date: .abbreviated, time: .shortened)
        let sections = answer.sections.map { section in
            "<section><h2>\(escape(section.heading))</h2><p>\(escape(section.body))</p></section>"
        }.joined(separator: "\n")
        let links = answer.sources.compactMap(reference).joined(separator: "\n")
        let references = links.isEmpty ? "" : "<footer><h2>Sources</h2><ol>\(links)</ol></footer>"
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(String(answer.summary.prefix(75)))) · Ask Uni</title>
        <style>
        :root{color-scheme:light dark;--ink:#201f2a;--sub:#656476;--accent:#5445c7;--line:#e4e3ed}
        @media(prefers-color-scheme:dark){:root{--ink:#f4f3fc;--sub:#bcbacb;--accent:#b5aeff;--line:#41404c}}
        body{margin:0;color:var(--ink);font:17px/1.53 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;overflow-wrap:anywhere}
        main{max-width:660px;margin:clamp(22px,6vw,66px) auto;padding:0 clamp(20px,6vw,56px)}
        header{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;
               border-bottom:1px solid var(--line);padding-bottom:14px;color:var(--sub);font-size:13px}
        header b{font-size:16px;letter-spacing:-.4px;color:var(--accent)}
        h1{font-size:clamp(22px,4vw,30px);line-height:1.26;letter-spacing:-.035em;font-weight:625;margin:26px 0}
        section,footer{margin-top:24px;break-inside:avoid}
        h2{font-size:17px;line-height:1.3;letter-spacing:-.02em;margin:0 0 6px}
        h1,p{white-space:pre-wrap}p{margin:0}
        footer{border-top:1px solid var(--line);padding-top:18px;font-size:14px}
        ol{padding-left:20px;margin-top:8px}li{margin:6px 0}li span,li::marker{font-size:13px;color:var(--sub)}
        a{color:var(--accent);text-underline-offset:3px}
        @media print{:root{--ink:#111;--sub:#555;--accent:#333;--line:#ccc}main{margin:0;padding:0}}
        </style></head>
        <body><main><header><b>Ask Uni</b><time>\(escape(date))</time></header>
        <h1>\(escape(answer.summary))</h1>
        \(sections)
        \(references)
        </main></body></html>
        """
    }
}
