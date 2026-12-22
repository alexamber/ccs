import Foundation
import CCSCore

extension SessionTopic {
    func artifactFolders(sessions: [Session]) -> [String] {
        var seen = Set([folder, CCSPaths.home])
        var roots = [folder]
        for session in sessions where session.topic == self && session.cwd.hasPrefix("/") {
            if seen.insert(session.cwd).inserted { roots.append(session.cwd) }
        }
        return roots
    }
}

extension SessionFilters.Selection {
    // Match the launcher’s all-date scope. A reference from another topic
    // can make a conversation related, but does not add its folder here.
    func artifactFolders(sessions: [Session], topics: [SessionTopic], allSessions: Bool,
                         topic: SessionTopic?, folder: String?) -> [String] {
        guard !openOnly else { return [] }
        if !allSessions, topic == nil { return folder.map { [$0] } ?? [] }
        let eligible = sessions.filter { includes($0, open: false) }
        if !allSessions, let topic { return topic.artifactFolders(sessions: eligible) }
        return topics.map(\.folder) + eligible.sorted { $0.mtime > $1.mtime }.map(\.cwd)
    }
}

struct ArtifactSearchSnapshot {
    let files: [SessionArtifact]
    let searched: Int
    let total: Int
    let incompleteFolders: Int
    let limited: Bool
    let searching: Bool
    var contentMatches = [String: String]()
}

/// Main-thread search state; discovery runs through the existing metadata-only
/// loader. Typing re-filters discovered files without restarting folder scans.
final class ArtifactSearch {
    typealias Loader = (String, @escaping (ArtifactSnapshot) -> Void) -> Void
    private let load: Loader
    private let fileLimit: Int
    private let progressInterval: TimeInterval
    private var publication: DispatchWorkItem?
    private var generation = 0, offset = 0, incomplete = 0
    private var folders = [String](), discovered = [String: SessionArtifact]()
    private var terms = [String]()
    private let resultLimit = 200
    private var paths = [SessionArtifact]()
    private var pathsChanged = false
    private var active = false, loading = false, limited = false
    private let index = ArtifactContentIndex()
    private var candidates = [ArtifactContentIndex.Candidate]()
    private var textTask: Operation?
    private var textOffset = 0, textLoading = false, textLimited = false
    private var snippets = [String: String]()
    var onUpdate: ((ArtifactSearchSnapshot) -> Void)?

    init(fileLimit: Int = 10_000, progressInterval: TimeInterval = 0, load: @escaping Loader = ArtifactService.shared.load) {
        self.progressInterval = progressInterval
        self.fileLimit = fileLimit; self.load = load
    }
    func search(_ query: String, folders values: [String], allowEmpty: Bool = false, contents: Bool = false) {
        let nextTerms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard allowEmpty || !nextTerms.isEmpty else { cancel(); return }
        var seen = Set<String>()
        let nextFolders = values.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { seen.insert($0).inserted }
        let changed = !active || Set(nextFolders) != Set(folders)
        if changed {
            cancel(); folders = nextFolders; discovered = [:]; offset = 0; incomplete = 0; limited = false
            active = true
        }
        stopContent()
        terms = nextTerms
        paths = discovered.values.filter(pathMatches)
        pathsChanged = true
        if contents && paths.count <= resultLimit && terms.joined().count >= 2 {
            textTask = Operation()
            indexNextBatch()
        }
        publish()
        if changed { next(generation) }
    }
    func cancel() {
        generation += 1; active = false; loading = false
        publication?.cancel(); publication = nil
        stopContent()
        candidates.removeAll()
    }
    func stopContent(discardIndex: Bool = false) {
        textTask?.cancel(); textTask = nil
        snippets.removeAll(); textLoading = false; textLimited = false; textOffset = 0
        if discardIndex { index.clear() }
    }
    deinit { textTask?.cancel() }

    // Work in small batches as folders arrive. A new query can reuse both the
    // metadata snapshot and already extracted text while cancelling old work.
    private func indexNextBatch() {
        // With more than a page of path results no content hit can be displayed.
        if paths.count > resultLimit, textTask != nil { stopContent() }
        guard let task = textTask, !textLoading, textOffset < candidates.count else { return }
        let end = min(textOffset + 20, candidates.count)
        let batch = Array(candidates[textOffset..<end])
        textOffset = end; textLoading = true
        index.find(batch, terms: terms, operation: task) { [weak self] result in
            guard let self, self.textTask === task else { return }
            self.snippets.merge(result.snippets) { _, next in next }
            self.textLimited = self.textLimited || result.limited
            self.textLoading = false
            self.indexNextBatch()
            if !self.textLoading && (self.limited || self.offset == self.folders.count) {
                self.publish()
            } else if !result.snippets.isEmpty { self.schedulePublication() }
        }
    }

    private func schedulePublication() {
        guard progressInterval > 0 else { publish(); return }
        guard publication == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.publish() }
        publication = work
        DispatchQueue.main.asyncAfter(deadline: .now() + progressInterval, execute: work)
    }

    private func next(_ revision: Int) {
        guard active, generation == revision, !loading, offset < folders.count, !limited else { return }
        loading = true
        let folder = folders[offset]
        load(folder) { [weak self] snapshot in
            guard let self, self.active, revision == self.generation else { return }
            self.loading = false; self.offset += 1
            if snapshot.issue != nil { self.incomplete += 1 }
            for file in snapshot.files {
                if self.discovered[file.url.path] == nil, self.discovered.count >= self.fileLimit {
                    self.limited = true; break
                }
                if self.discovered.updateValue(file, forKey: file.url.path) == nil {
                    self.candidates.append(.init(file: file, folder: folder))
                    if self.pathMatches(file) { self.paths.append(file); self.pathsChanged = true }
                }
            }
            self.indexNextBatch()
            if self.offset == self.folders.count || self.limited { self.publish() }
            else { self.schedulePublication() }
            // Yield even for an immediate cache/fake response; never recurse
            // through hundreds of folders or monopolize keyboard handling.
            DispatchQueue.main.async { [weak self] in self?.next(revision) }
        }
    }
    private func pathMatches(_ file: SessionArtifact) -> Bool {
        let path = file.url.path
        return terms.allSatisfy { path.localizedStandardContains($0) }
    }
    private func publish() {
        publication?.cancel(); publication = nil
        func newer(_ a: SessionArtifact, _ b: SessionArtifact) -> Bool {
            if a.modifiedAt != b.modifiedAt { return a.modifiedAt > b.modifiedAt }
            return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
        }
        // Each batch only competes with the current page. Keep one extra hit
        // to signal truncation and avoid rescanning paths as snippets arrive.
        if pathsChanged {
            paths = Array(paths.sorted(by: newer).prefix(resultLimit + 1))
            pathsChanged = false
        }
        let contents = snippets.keys.compactMap { discovered[$0] }.sorted(by: newer)
        for file in contents.dropFirst(resultLimit + 1) { snippets[file.url.path] = nil }
        let visible = Array((paths + contents).prefix(resultLimit))
        var snapshot = ArtifactSearchSnapshot(files: visible, searched: offset, total: folders.count,
            incompleteFolders: incomplete, limited: limited || textLimited || paths.count + contents.count > resultLimit,
            searching: textLoading || (offset < folders.count && !limited))
        for file in visible { snapshot.contentMatches[file.url.path] = snippets[file.url.path] }
        onUpdate?(snapshot)
    }
}
