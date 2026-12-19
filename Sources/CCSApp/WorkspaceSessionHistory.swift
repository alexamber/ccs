import Foundation
import CCSCore

/// Only provider-issued conversation IDs survive a restart. In particular,
/// do not save commands, environments, prompts, or local placeholder IDs.
final class WorkspaceSessionHistory {
    struct Reference: Hashable {
        let provider: Provider
        let id: String
        var key: String { provider.rawValue + ":" + id }

        init?(_ key: String) {
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let provider = Provider(rawValue: parts[0]),
                  UUID(uuidString: parts[1]) != nil else { return nil }
            self.provider = provider
            id = parts[1].lowercased()
        }
    }

    private let defaults: UserDefaults
    private static let storageKey = "openWorkspaceSessions"
    private static let closedKey = "closedWorkspaceSessions"
    private static let closedLimit = 20
    private(set) var sessions: [Reference]
    private(set) var recentlyClosed: [Reference]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        var seen = Set<Reference>()
        sessions = (defaults.stringArray(forKey: Self.storageKey) ?? [])
            .compactMap(Reference.init).filter { seen.insert($0).inserted }
        recentlyClosed = Array((defaults.stringArray(forKey: Self.closedKey) ?? [])
            .compactMap(Reference.init).filter { seen.insert($0).inserted }.prefix(Self.closedLimit))
    }

    func opened(_ key: String) {
        guard let ref = Reference(key), !sessions.contains(ref) else { return }
        if let index = recentlyClosed.firstIndex(of: ref) {
            recentlyClosed.remove(at: index)
            saveClosed()
        }
        sessions.append(ref)
        save()
    }

    func focused(_ key: String) {
        guard let ref = Reference(key), sessions.first != ref, let index = sessions.firstIndex(of: ref) else { return }
        sessions.remove(at: index)
        sessions.insert(ref, at: 0)
        save()
    }

    func closed(_ key: String) {
        guard let ref = Reference(key), let index = sessions.firstIndex(of: ref) else { return }
        sessions.remove(at: index)
        recentlyClosed.insert(ref, at: 0)
        if recentlyClosed.count > Self.closedLimit { recentlyClosed.removeLast() }
        saveClosed()
        save()
    }

    private func saveClosed() {
        defaults.set(recentlyClosed.map(\.key), forKey: Self.closedKey)
    }

    private func save() {
        defaults.set(sessions.map(\.key), forKey: Self.storageKey)
    }
}
