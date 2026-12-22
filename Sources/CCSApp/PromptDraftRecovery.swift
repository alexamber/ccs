import Foundation
import CCSCore

/// One unsent line per provider conversation. No access to terminal input,
/// the clipboard, or the provider's submission path.
struct PromptDraftRecovery {
    private struct Draft: Codable {
        let key: String
        let text: String
    }
    private let files: PrivateSessionFiles

    init(directory: URL = URL(fileURLWithPath: CCSPaths.home).appendingPathComponent(".local/state/ccs/prompt-drafts-v1")) {
        files = PrivateSessionFiles(directory: directory, limit: 16384)
    }

    private func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    func load(_ key: String) throws -> String? {
        guard let ref = WorkspaceSessionHistory.Reference(key), let data = try files.read(ref) else { return nil }
        let draft = try JSONDecoder().decode(Draft.self, from: data)
        guard draft.key == ref.key, valid(draft.text) else { throw CocoaError(.fileReadCorruptFile) }
        return draft.text
    }

    func save(_ text: String?, for key: String) throws {
        guard let ref = WorkspaceSessionHistory.Reference(key) else { return }
        let data = try text.map { line -> Data in
            guard valid(line) else { throw CocoaError(.fileWriteInvalidFileName) }
            return try JSONEncoder().encode(Draft(key: ref.key, text: line))
        }
        try files.write(data, for: ref)
    }
}
