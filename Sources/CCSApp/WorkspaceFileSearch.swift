import Foundation

/// A temporary name index for the open Files sidebar. Never reads file contents.
/// Closing the sidebar, changing the root or refreshing discards the index.
final class WorkspaceFileSearch {
    typealias Node = WorkspaceFileTree.Node
    struct Results {
        let nodes: [Node]
        let count: Int
        let partial: Bool
    }

    private struct Candidate {
        let node: Node
        let name: String
        let path: String

        init(_ node: Node) {
            self.node = node
            name = WorkspaceFileSearch.normalize(node.url.lastPathComponent)
            path = node.depth == 0 ? name : WorkspaceFileSearch.normalize(node.relativePath)
        }
    }

    private struct Index {
        let root: URL
        let entries: [Candidate]
        let partial: Bool
    }

    // Generated and dependency trees are still available by browsing them
    // directly. Do not spend the search budget walking them automatically.
    private static let ignored: Set<String> = [
        ".build", ".cache", ".gradle", ".next", ".pytest_cache", ".ruff_cache", ".tox", ".venv",
        "__pycache__", "build", "coverage", "DerivedData", "dist", "node_modules", "target", "vendor", "venv"
    ]
    private let queue = DispatchQueue(label: "io.github.alexamber.ccs.file-search", qos: .userInitiated)
    private let entryLimit: Int, resultLimit: Int
    private var request: Operation?
    private var index: Index?

    init(entryLimit: Int = 30_000, resultLimit: Int = 200) {
        self.entryLimit = entryLimit
        self.resultLimit = resultLimit
    }

    deinit { request?.cancel() }

    func cancel(discardIndex: Bool = false) {
        request?.cancel()
        request = nil
        if discardIndex { index = nil }
    }

    func find(_ query: String, in root: URL, completion: @escaping (Results) -> Void) {
        cancel()
        let work = Operation()
        request = work
        let cached = index?.root == root ? index : nil
        let limit = entryLimit, count = resultLimit
        queue.asyncAfter(deadline: .now() + (cached == nil ? 0.1 : 0)) { [weak self] in
            guard !work.isCancelled else { return }
            let catalog = cached ?? Self.scan(root, limit: limit, work: work)
            guard !work.isCancelled else { return }
            let results = Self.match(query, entries: catalog.entries, partial: catalog.partial, limit: count, work: work)
            DispatchQueue.main.async {
                guard let self, self.request === work, !work.isCancelled else { return }
                self.request = nil
                self.index = catalog
                completion(results)
            }
        }
    }

    /// Keep already visible entries usable while the first deep search runs.
    func immediate(_ query: String, visible: [Node]) -> [Node] {
        let entries = visible.prefix(256).compactMap { node -> Candidate? in
            let parts = node.url.pathComponents.suffix(node.depth + 1).dropLast(node.isFolder ? 0 : 1)
            guard !parts.contains(where: Self.ignored.contains) else { return nil }
            return Candidate(node)
        }
        return Self.match(query, entries: entries, partial: true, limit: resultLimit).nodes
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func scan(_ root: URL, limit: Int, work: Operation) -> Index {
        var entries = [Candidate](), partial = false, visited = 0
        let deadline = DispatchTime.now() + 4
        // A recursive DirectoryEnumerator can skip the next sibling when
        // skipDescendants follows a symlink. Walk one level at a time instead.
        // Breadth-first traversal also prioritizes nearby files on a large tree.
        var folders = [(url: root, depth: 0)], next = 0
        scan: while next < folders.count, !work.isCancelled {
            if DispatchTime.now() >= deadline { partial = true; break }
            let (directory, depth) = folders[next]
            next += 1
            let fresh = URL(fileURLWithPath: directory.path, isDirectory: true)
            guard (try? WorkspaceFileTree.node(fresh, depth: depth))?.isFolder == true,
                  let walker = FileManager.default.enumerator(at: fresh,
                    includingPropertiesForKeys: Array(WorkspaceFileTree.keys), options: [.skipsSubdirectoryDescendants],
                    errorHandler: { _, _ in partial = true; return !work.isCancelled && DispatchTime.now() < deadline }) else {
                partial = true
                continue
            }
            while !work.isCancelled, let url = walker.nextObject() as? URL {
                visited += 1
                if visited > limit || DispatchTime.now() >= deadline { partial = true; break scan }
                do {
                    guard let node = try WorkspaceFileTree.node(url, depth: depth) else { continue }
                    if node.isFolder {
                        if ignored.contains(url.lastPathComponent) { continue }
                        if depth < 32 { folders.append((url, depth + 1)) }
                        else { partial = true }
                    }
                    entries.append(Candidate(node))
                } catch { partial = true }
            }
        }
        return Index(root: root, entries: entries, partial: partial)
    }

    private static func match(_ query: String, entries: [Candidate], partial: Bool, limit: Int,
                              work: Operation? = nil) -> Results {
        let text = normalize(query)
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var groups = Array(repeating: [Candidate](), count: 4), count = 0
        for item in entries {
            if work?.isCancelled == true { break }
            guard terms.allSatisfy({ item.path.contains($0) }) else { continue }
            let score: Int
            if item.name == text || item.path == text { score = 0 }
            else if item.name.hasPrefix(text) { score = 1 }
            else if terms.allSatisfy({ item.name.contains($0) }) { score = 2 }
            else { score = 3 }
            count += 1
            if groups[score].count < limit { groups[score].append(item) }
        }
        var nodes = [Node]()
        for group in groups where nodes.count < limit {
            let sorted = group.sorted {
                if $0.node.depth != $1.node.depth { return $0.node.depth < $1.node.depth }
                return $0.path < $1.path
            }
            nodes.append(contentsOf: sorted.prefix(limit - nodes.count).map(\.node))
        }
        return Results(nodes: nodes, count: count, partial: partial)
    }
}
