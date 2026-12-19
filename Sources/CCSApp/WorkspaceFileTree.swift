import Foundation

/// Browsing reads only expanded directories. Search can reveal a path by
/// expanding its ancestors without disturbing the rest of the tree.
final class WorkspaceFileTree {
    struct Node: Equatable {
        let url: URL
        let isFolder: Bool
        let depth: Int
        var relativePath: String { url.pathComponents.suffix(depth + 1).joined(separator: "/") }
    }
    private(set) var root: URL?
    private(set) var expanded = Set<URL>()
    private let queue = DispatchQueue(label: "io.github.alexamber.ccs.file-tree", qos: .userInitiated)
    private var revision = 0
    private var refreshRequest: Operation?
    var isRefreshing: Bool { refreshRequest != nil }
    private var children = [URL: [Node]]()
    var onChange: (([Node], String?) -> Void)?

    func setRoot(_ root: URL?) {
        guard self.root != root else { return }
        refreshRequest?.cancel()
        refreshRequest = nil
        self.root = root
        expanded.removeAll()
        children.removeAll()
        revision += 1
        onChange?([], nil)
    }

    func refresh(revealing url: URL? = nil, expandFolder: Bool = false) {
        guard let root else { return }
        refreshRequest?.cancel()
        let request = Operation()
        refreshRequest = request
        revision += 1
        let generation = revision
        let open = expanded
        queue.async { [weak self] in
            guard !request.isCancelled else { return }
            // Directory listings can canonicalize a root such as /var to
            // /private/var. Resolve both sides here, never on the main thread.
            var path = [String](), revealed = Set<URL>()
            if let url, url.isFileURL {
                let base = root.resolvingSymlinksInPath().pathComponents
                let target = (expandFolder ? url : url.deletingLastPathComponent()).resolvingSymlinksInPath().pathComponents
                if target.starts(with: base) { path = Array(target.dropFirst(base.count)) }
            }
            var children = [URL: [Node]]()
            var failure: String?
            func read(_ directory: URL, depth: Int, onPath: Bool) {
                guard !request.isCancelled else { return }
                do {
                    let entries = try Self.list(directory, depth: depth)
                    children[directory] = entries
                    for entry in entries where entry.isFolder {
                        let follow = onPath && depth < path.count && path[depth] == entry.url.lastPathComponent
                        if follow { revealed.insert(entry.url) }
                        if follow || open.contains(entry.url) { read(entry.url, depth: depth + 1, onPath: follow) }
                    }
                } catch { failure = "Cannot read " + directory.lastPathComponent }
            }
            read(root, depth: 0, onPath: true)
            DispatchQueue.main.async {
                guard let self, self.revision == generation else { return }
                self.refreshRequest = nil
                self.expanded.formUnion(revealed)
                self.children = children
                self.publish(failure)
            }
        }
    }

    func toggle(_ directory: URL, depth: Int) {
        if expanded.remove(directory) != nil { publish(nil); return }
        expanded.insert(directory)
        publish(nil)
        guard children[directory] == nil else { return }
        // Opening a child does not require re-sorting the rest of the project.
        let generation = revision
        queue.async { [weak self] in
            let result = try? Self.list(directory, depth: depth + 1)
            DispatchQueue.main.async {
                guard let self, self.revision == generation else { return }
                self.children[directory] = result
                self.publish(result == nil ? "Cannot read " + directory.lastPathComponent : nil)
            }
        }
    }

    private func publish(_ message: String?) {
        var visible = [Node]()
        func append(_ directory: URL) {
            for node in children[directory] ?? [] {
                visible.append(node)
                if node.isFolder && expanded.contains(node.url) { append(node.url) }
            }
        }
        if let root { append(root) }
        onChange?(visible, message)
    }

    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
    private static let excluded: Set<String> = [".git", ".hg", ".svn", ".DS_Store"]

    static func node(_ url: URL, depth: Int) throws -> Node? {
        guard !excluded.contains(url.lastPathComponent) else { return nil }
        let values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink == false, values.isPackage != true else { return nil }
        let folder = values.isDirectory == true
        guard folder || values.isRegularFile == true else { return nil }
        return Node(url: url, isFolder: folder, depth: depth)
    }

    static func list(_ directory: URL, depth: Int) throws -> [Node] {
        // A folder may have been replaced by a symlink after the previous
        // listing. Read the directory itself without reusing its cached keys.
        let fresh = URL(fileURLWithPath: directory.path, isDirectory: true)
        guard try node(fresh, depth: depth)?.isFolder == true else { throw CocoaError(.fileReadNoPermission) }
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return urls.compactMap { try? node($0, depth: depth) }.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }
}
