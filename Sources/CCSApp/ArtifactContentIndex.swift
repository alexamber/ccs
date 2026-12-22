import AppKit
import PDFKit
import CCSCore

/// The picker keeps a bounded, in-memory index only for files already found
/// by ArtifactIndex. The serial worker owns the cache and all document reads.
final class ArtifactContentIndex {
    struct Candidate {
        let file: SessionArtifact
        let folder: String
    }
    struct Batch {
        var snippets = [String: String]()
        var limited = false
    }
    private final class Entry {
        let stamp: ArtifactStamp
        let text: String
        let partial: Bool
        init(_ stamp: ArtifactStamp, text: String, partial: Bool) {
            self.stamp = stamp; self.text = text; self.partial = partial
        }
    }

    private let queue = DispatchQueue(label: "io.github.alexamber.ccs.artifact-text", qos: .utility)
    private lazy var discovery = ArtifactIndex()
    private let cache = NSCache<NSString, Entry>()
    private let maxBytes = 8 * 1024 * 1024
    private let maxTextBytes = 512 * 1024
    private let maxPages = 80

    init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 2_000
    }

    func clear() {
        queue.async { self.cache.removeAllObjects() }
    }

    func find(_ candidates: [Candidate], terms: [String], operation: Operation, completion: @escaping (Batch) -> Void) {
        queue.async {
            var batch = Batch()
            for item in candidates {
                guard !operation.isCancelled else { return }
                let path = item.file.url.path
                // Filename or path hits are already in the first, immediate pass.
                let missing = terms.filter { !path.localizedStandardContains($0) }
                guard !missing.isEmpty else { continue }
                autoreleasepool {
                    guard let entry = self.entry(item, operation: operation, limited: &batch.limited) else { return }
                    if entry.partial { batch.limited = true }
                    if let text = Self.snippet(entry.text, terms: missing) { batch.snippets[path] = text }
                }
            }
            let result = batch
            DispatchQueue.main.async { if !operation.isCancelled { completion(result) } }
        }
    }

    private func entry(_ item: Candidate, operation: Operation, limited: inout Bool) -> Entry? {
        let file = item.file
        let ext = file.url.pathExtension.lowercased()
        guard ["txt", "md", "markdown", "csv", "html", "htm", "pdf", "rtf"].contains(ext),
              let url = discovery.deliveredFile(file.url.path, roots: [item.folder]),
              url.standardizedFileURL.path == file.url.standardizedFileURL.path,
              (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }

        // Recheck the resolved path, including every ancestor, on open. Never
        // materialize a cloud placeholder, follow a replacement link or read a pipe.
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size > 0 else { return nil }
        guard info.st_size <= maxBytes else { limited = true; return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let stamp = ArtifactStamp(info)
        guard fstat(fd, &info) == 0, ArtifactStamp(info) == stamp else { return nil }
        let key = url.path as NSString
        if let hit = cache.object(forKey: key), hit.stamp == stamp { return hit }
        guard !operation.isCancelled, let data = try? handle.read(upToCount: Int(stamp.size)),
              data.count == stamp.size, fstat(fd, &info) == 0, ArtifactStamp(info) == stamp else { return nil }

        var partial = false
        let raw: String
        switch ext {
        case "pdf":
            guard let doc = PDFDocument(data: data), !doc.isLocked, doc.allowsCopying else { return nil }
            var pages = ""
            partial = doc.pageCount > maxPages
            for index in 0..<min(doc.pageCount, maxPages) {
                guard !operation.isCancelled else { return nil }
                if pages.utf8.count >= maxTextBytes { partial = true; break }
                if let text = doc.page(at: index)?.string { pages.append(text); pages.append("\n") }
            }
            raw = pages
        case "rtf":
            guard let rich = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
            raw = rich.string
        case "html", "htm":
            // No WebKit or attributed HTML import. The parser cannot execute
            // scripts, load stylesheets or resolve external entities.
            guard let doc = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]) else { return nil }
            let selector = "//*[local-name()='script' or local-name()='style' or local-name()='template' or local-name()='noscript']"
            for node in (try? doc.nodes(forXPath: selector)) ?? [] { node.detach() }
            raw = ((try? doc.nodes(forXPath: "//text()")) ?? []).compactMap(\.stringValue).joined(separator: " ")
        default:
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8), !text.contains("\0") else { return nil }
            raw = text
        }
        guard !operation.isCancelled else { return nil }
        partial = partial || raw.utf8.count > maxTextBytes
        let text = partial ? String(decoding: raw.utf8.prefix(maxTextBytes), as: UTF8.self) : raw
        let entry = Entry(stamp, text: text, partial: partial)
        cache.setObject(entry, forKey: key, cost: text.utf8.count)
        return entry
    }

    private static func snippet(_ text: String, terms: [String]) -> String? {
        guard let term = terms.first, let match = text.localizedStandardRange(of: term),
              terms.dropFirst().allSatisfy({ text.localizedStandardContains($0) }) else { return nil }
        let lower = text.index(match.lowerBound, offsetBy: -44, limitedBy: text.startIndex) ?? text.startIndex
        let upper = text.index(match.lowerBound, offsetBy: 102, limitedBy: text.endIndex) ?? text.endIndex
        let line = text[lower..<upper].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (lower == text.startIndex ? "" : "…") + line + (upper == text.endIndex ? "" : "…")
    }
}
