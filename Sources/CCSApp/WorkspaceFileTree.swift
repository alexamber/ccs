import Darwin
import Foundation

/// Browsing reads only expanded directories. Search can reveal a path by
/// expanding its ancestors without disturbing the rest of the tree.
final class WorkspaceFileTree {
    struct Node: Equatable {
        let url: URL
        let depth: Int
        enum Kind { case folder, file, link, package, other }
        let kind: Kind
        var isFolder: Bool { kind == .folder }
        var isLink: Bool { kind == .link }
        var isPackage: Bool { kind == .package }
        var isRegularFile: Bool { kind == .file }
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

    var watching = false { didSet { if watching != oldValue { syncWatches() } } }
    var onDirectoryChange: (() -> Void)?
    private var visibleDirectories = Set<URL>()
    private var watches = [URL: DirectoryWatch]()
    private var pendingChange: DispatchWorkItem?

    private func syncWatches() {
        guard watching, root != nil else {
            watches.removeAll()
            pendingChange?.cancel()
            pendingChange = nil
            return
        }
        for path in watches.keys where !visibleDirectories.contains(path) { watches[path] = nil }
        for path in visibleDirectories where watches[path]?.unavailable != false {
            watches[path] = DirectoryWatch(path, queue: queue) { [weak self] replaced in
                guard let self, self.watching, self.visibleDirectories.contains(path) else { return }
                if replaced { self.watches[path] = nil }
                guard self.pendingChange == nil else { return }
                let update = DispatchWorkItem { [weak self] in
                    guard let self, self.watching else { return }
                    self.pendingChange = nil
                    self.onDirectoryChange?()
                }
                self.pendingChange = update
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: update)
            }
        }
    }

    // Open on the listing queue so slow volumes never block AppKit.
    private final class DirectoryWatch {
        private var source: DispatchSourceFileSystemObject?
        private(set) var unavailable = false

        init(_ directory: URL, queue: DispatchQueue, changed: @escaping (Bool) -> Void) {
            queue.async { [weak self] in
                guard let self else { return }
                let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else {
                    // Retry next time this folder is listed, e.g. after a rename.
                    DispatchQueue.main.async { [weak self] in self?.unavailable = true }
                    return
                }
                let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                    eventMask: [.write, .delete, .rename, .revoke], queue: .main)
                watch.setCancelHandler { close(fd) }
                watch.setEventHandler { [weak self] in
                    guard let source = self?.source else { return }
                    changed(!source.data.intersection([.delete, .rename, .revoke]).isEmpty)
                }
                self.source = watch
                watch.activate()
            }
        }

        deinit { source?.cancel() }
    }

    func setRoot(_ root: URL?) {
        guard self.root != root else { return }
        refreshRequest?.cancel()
        refreshRequest = nil
        self.root = root
        expanded.removeAll()
        children.removeAll()
        revision += 1
        pendingChange?.cancel()
        pendingChange = nil
        watches.removeAll()
        publish(nil)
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
        // A collapsed directory has no watcher. Never reuse its old listing.
        children[directory] = nil
        publish(nil)
        if isRefreshing || expanded.contains(where: { $0.path.hasPrefix(directory.path + "/") }) {
            refresh()
            return
        }
        // Opening a child does not require re-sorting the rest of the project.
        let generation = revision
        queue.async { [weak self] in
            let result = try? Self.list(directory, depth: depth + 1)
            DispatchQueue.main.async {
                guard let self, self.revision == generation, self.expanded.contains(directory) else { return }
                self.children[directory] = result
                self.publish(result == nil ? "Cannot read " + directory.lastPathComponent : nil)
            }
        }
    }

    private func publish(_ message: String?) {
        var visible = [Node]()
        visibleDirectories.removeAll(keepingCapacity: true)
        func append(_ directory: URL) {
            visibleDirectories.insert(directory)
            for node in children[directory] ?? [] {
                visible.append(node)
                if node.isFolder && expanded.contains(node.url) { append(node.url) }
            }
        }
        if let root { append(root) }
        syncWatches()
        onChange?(visible, message)
    }

    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]

    static func node(_ url: URL, depth: Int) throws -> Node? {
        let values = try url.resourceValues(forKeys: keys)
        let kind: Node.Kind
        if values.isSymbolicLink == true { kind = .link }
        else if values.isPackage == true { kind = .package }
        else if values.isDirectory == true { kind = .folder }
        else if values.isRegularFile == true { kind = .file }
        else { kind = .other }
        return Node(url: url, depth: depth, kind: kind)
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
