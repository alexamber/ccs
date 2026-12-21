import Foundation

/// User shortcuts for a topic or an unfiled session folder, newest pin first.
final class WorkspacePins {
    private struct State: Codable {
        var pins = [String: [URL]]()
        var excluded = [String: Set<String>]()
    }

    private struct LegacyChoice: Decodable {
        let url: URL
        let date: Double
        let kept: Bool
        let removed: Bool
    }

    private let defaults: UserDefaults
    private let key = "workspace.pins.v1"
    private var state = State()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key) {
            state = (try? JSONDecoder().decode(State.self, from: data)) ?? State()
            return
        }
        guard let data = defaults.data(forKey: "workspace.artifacts.v1"),
              let legacy = try? JSONDecoder().decode([String: [String: LegacyChoice]].self, from: data) else { return }
        for (scope, choices) in legacy where !scope.isEmpty {
            let pins = choices.values.filter { $0.kept && !$0.removed && Self.local($0.url) }.sorted {
                $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date
            }
            if !pins.isEmpty { state.pins[scope] = pins.map(\.url) }
            let removed = Set(choices.filter { $0.value.removed }.keys)
            if !removed.isEmpty { state.excluded[scope] = removed }
        }
        // Save an empty migration too. Unpinning the last file must stick.
        save()
    }

    private static func local(_ url: URL) -> Bool {
        url.isFileURL && (url.host?.isEmpty != false || url.host?.lowercased() == "localhost") &&
            url.path.hasPrefix("/") && !url.path.contains("\0")
    }

    func files(scope: String) -> [URL] {
        (state.pins[scope] ?? []).filter { Self.local($0) && ArtifactStamp($0) != nil }
    }

    func isPinned(_ url: URL, scope: String) -> Bool {
        guard Self.local(url) else { return false }
        let path = url.standardizedFileURL.path
        return state.pins[scope]?.contains { $0.standardizedFileURL.path == path } == true
    }

    func isExcludedFromPreview(_ url: URL, scope: String) -> Bool {
        state.excluded[scope]?.contains(url.standardizedFileURL.path) == true
    }

    func setPinned(_ pin: Bool, url: URL, scope: String) {
        guard !scope.isEmpty, Self.local(url), pin != isPinned(url, scope: scope) else { return }
        let path = url.standardizedFileURL.path
        if pin {
            guard ArtifactStamp(url) != nil else { return }
            state.pins[scope, default: []].insert(url, at: 0)
            state.excluded[scope]?.remove(path)
        } else {
            state.pins[scope]?.removeAll { $0.standardizedFileURL.path == path }
            if state.pins[scope]?.isEmpty == true { state.pins[scope] = nil }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }
}
