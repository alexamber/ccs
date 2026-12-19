import Foundation

/// Only expanded directories are enumerated. The worker never follows a link
/// into a different project, a package, or a cycle.
final class WorkspaceFileTree {
    struct Node: Equatable {
        let url: URL
        let isFolder: Bool
        let depth: Int
    }
    private(set) var root: URL?
    private(set) var expanded = Set<URL>()
    private let queue = DispatchQueue(label: "io.github.alexamber.ccs.file-tree", qos: .userInitiated)
    private var revision = 0
    private var children = [URL: [Node]]()
    var onChange: (([Node], String?) -> Void)?

    func setRoot(_ root: URL?) {
        guard self.root != root else { return }
        self.root = root
        expanded.removeAll()
        children.removeAll()
        revision += 1
        onChange?([], nil)
    }

    func refresh() {
        guard let root else { return }
        revision += 1
        let generation = revision
        let open = expanded
        queue.async { [weak self] in
            var children = [URL: [Node]]()
            var failure: String?
            func read(_ directory: URL, depth: Int) {
                do {
                    let entries = try Self.list(directory, depth: depth)
                    children[directory] = entries
                    for entry in entries where entry.isFolder && open.contains(entry.url) {
                        read(entry.url, depth: depth + 1)
                    }
                } catch { failure = "Cannot read " + directory.lastPathComponent }
            }
            read(root, depth: 0)
            DispatchQueue.main.async {
                guard let self, self.revision == generation else { return }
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

    static func list(_ directory: URL, depth: Int) throws -> [Node] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return urls.compactMap { url -> Node? in
            guard url.lastPathComponent != ".git", url.lastPathComponent != ".DS_Store",
                  let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
            let folder = values.isDirectory == true
            guard folder ? values.isPackage != true : values.isRegularFile == true else { return nil }
            return Node(url: url, isFolder: folder, depth: depth)
        }.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }
}
