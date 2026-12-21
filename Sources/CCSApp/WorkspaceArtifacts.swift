import Foundation
import CCSCore

/// User decisions belong to a topic (or an unfiled folder). Assistant links
/// are reconstructed from the corresponding conversations, never from mtimes.
final class WorkspaceArtifacts {
    struct Link {
        let url: URL
        let session: String
        let date: Double
    }

    struct Item {
        let url: URL
        let kept: Bool
        var searchOnly = false
        var versions = 1
    }

    private struct Choice: Codable {
        let url: URL
        var session: String?
        var date: Double
        var visits = 0
        var reviewed = false
        var kept = false
        var removed = false
    }

    private let defaults: UserDefaults
    private let key = "workspace.artifacts.v1"
    private var choices: [String: [String: Choice]]
    private static let suffix = try! NSRegularExpression(
        pattern: #"(?i)[ ._-]+(?:(?:v|ver|version|part|chunk|batch|export)[ ._-]*)?\d+(?:[._-]\d+)*$"#)

    init(defaults: UserDefaults) {
        self.defaults = defaults
        choices = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: [String: Choice]].self, from: $0)
        } ?? [:]
    }

    func isRemoved(_ url: URL, scope: String) -> Bool {
        choices[scope]?[url.standardizedFileURL.path]?.removed == true
    }

    func isKept(_ url: URL, scope: String) -> Bool {
        choices[scope]?[url.standardizedFileURL.path]?.kept == true
    }

    func setKept(_ keep: Bool, url: URL, scope: String, session: String?) {
        update(url, scope: scope, session: session) {
            $0.kept = keep
            $0.removed = !keep
        }
    }

    func opened(_ url: URL, scope: String, session: String?, reviewed: Bool = false) {
        guard ArtifactIndex.isAutomaticCandidate(url), !isRemoved(url, scope: scope) else { return }
        update(url, scope: scope, session: session) {
            $0.visits = min(2, $0.visits + 1)
            $0.reviewed = $0.reviewed || reviewed
        }
    }

    private func update(_ url: URL, scope: String, session: String?, change: (inout Choice) -> Void) {
        guard url.isFileURL, !scope.isEmpty else { return }
        let path = url.standardizedFileURL.path
        let now = Date().timeIntervalSince1970
        var choice = choices[scope]?[path] ?? Choice(url: url, session: session, date: now)
        // Opening a shared pin from another conversation doesn't transfer it.
        if !choice.kept { choice.session = session ?? choice.session }
        choice.date = now
        change(&choice)
        choices[scope, default: [:]][path] = choice
        if let data = try? JSONEncoder().encode(choices) { defaults.set(data, forKey: key) }
    }

    /// Keep a full searchable list. Group unpinned numbered siblings before
    /// counting suggestions, so a series of exports consumes only one row.
    func items(scope: String, active: String?, inspecting: String?, links: [Link]) -> [Item] {
        struct Candidate {
            let item: Item
            let session: String?
            let date: Double
            let order: Int
            let reviewed: Bool
        }
        let local = choices[scope] ?? [:]
        var candidates = [String: Candidate]()
        for (path, choice) in local where !choice.removed && (choice.kept || choice.reviewed || choice.visits >= 2) {
            guard inspecting == nil || choice.session == inspecting, ArtifactStamp(choice.url) != nil else { continue }
            candidates[path] = Candidate(item: Item(url: choice.url, kept: choice.kept), session: choice.session,
                                         date: choice.date, order: 0, reviewed: choice.reviewed)
        }
        for (order, link) in links.enumerated() {
            let path = link.url.standardizedFileURL.path
            guard inspecting == nil || link.session == inspecting, local[path]?.removed != true else { continue }
            if let existing = candidates[path], existing.item.kept || existing.session == active || link.session != active { continue }
            candidates[path] = Candidate(item: Item(url: link.url, kept: false), session: link.session,
                                         date: link.date, order: order, reviewed: false)
        }
        let ranked = candidates.values.sorted { a, b in
            if a.item.kept != b.item.kept { return a.item.kept }
            if let active, (a.session == active) != (b.session == active) { return a.session == active }
            if a.reviewed != b.reviewed { return a.reviewed }
            if a.date != b.date { return a.date > b.date }
            if a.order != b.order { return a.order < b.order }
            return a.item.url.path < b.item.url.path
        }
        var result = [Item](), families = [String: Int](), suggestions = 0
        for candidate in ranked {
            var item = candidate.item
            if !item.kept {
                if let family = Self.family(of: item.url) {
                    if let first = families[family] {
                        result[first].versions += 1
                        item.searchOnly = true
                    } else { families[family] = result.count }
                }
                if !item.searchOnly {
                    suggestions += 1
                    item.searchOnly = suggestions > 5
                }
            }
            result.append(item)
        }
        return result
    }

    private static func family(of url: URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let match = suffix.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)) else { return nil }
        let prefix = (stem as NSString).substring(to: match.range.location)
        guard !prefix.isEmpty else { return nil }
        return url.deletingLastPathComponent().standardizedFileURL.path + "/" + prefix + "." + url.pathExtension.lowercased()
    }
}
