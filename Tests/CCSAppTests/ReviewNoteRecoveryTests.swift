import XCTest
@testable import CCSApp

final class ReviewNoteRecoveryTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = UUID().uuidString
    let id = UUID().uuidString
    var key: String { "codex:" + id }
    let source = ReviewSelection(url: URL(fileURLWithPath: "/tmp/example.swift"), location: "Line 8",
                                 excerpt: "let revenue = 10", anchor: .init(section: 1, offset: 19, rendered: false))

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func open(_ key: String, provider: String = "Codex", changed: @escaping () -> Void = {}) -> ReviewNotes {
        let notes = ReviewNotes()
        let store = ReviewNoteRecovery(directory: directory, defaults: UserDefaults(suiteName: suite)!)
        notes.recover(using: store, key: key, provider: provider, onChange: changed)
        return notes
    }

    func testReopenUncheckedThenSendOnlyAnExplicitSelection() throws {
        let saved = expectation(description: "Latest edit persisted")
        let original = open(key) { saved.fulfill() }
        original.add(source, comment: "explain")
        original.add(source, comment: "later")
        original.edit(0, comment: "explain revenue")
        original.include(1, false)
        wait(for: [saved], timeout: 3)
        XCTAssertTrue(original.isSavedLocally)
        XCTAssertEqual(original.count, 1)
        XCTAssertTrue(open("claude:" + id, provider: "Claude").notes.isEmpty)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertFalse(try String(contentsOf: file).contains("included"))

        let sent = expectation(description: "Removed sent selection")
        let restored = open(key) { sent.fulfill() }
        XCTAssertEqual(restored.notes.map(\.comment), ["explain revenue", "later"])
        XCTAssertEqual(restored.notes.first?.selection, source)
        XCTAssertEqual(restored.count, 0)
        restored.sendSelected { _ in XCTFail("Restoration must never attach comments"); return false }
        restored.include(0, true)
        restored.sendSelected { _ in false }
        XCTAssertEqual(restored.notes.count, 2)
        restored.sendSelected { text in
            XCTAssertTrue(text.contains("explain revenue"))
            XCTAssertFalse(text.contains("later"))
            return true
        }
        wait(for: [sent], timeout: 3)
        let deleted = expectation(description: "Last draft deleted")
        let remaining = open(key) { deleted.fulfill() }
        XCTAssertEqual(remaining.notes.map(\.comment), ["later"])
        remaining.remove(0)
        wait(for: [deleted], timeout: 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(open(key).notes.isEmpty)
    }

    func testTemporaryOrMismatchedSessionNeverCreatesFiles() {
        for notes in [open("codex:local-" + id), open(key, provider: "Claude"), open("codex:../../invalid")] {
            XCTAssertFalse(notes.supportsRecovery)
            notes.add(source, comment: "temporary")
            XCTAssertEqual(notes.count, 1)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testCorruptOrLinkedFilesStayUntouched() throws {
        let saved = expectation(description: "Saved")
        let original = open(key) { saved.fulfill() }
        original.add(source, comment: "a")
        wait(for: [saved], timeout: 3)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let bad = Data("invalid".utf8)
        try bad.write(to: file)
        let read = open(key)
        XCTAssertNotNil(read.recoveryWarning)
        XCTAssertFalse(read.supportsRecovery)
        read.add(source, comment: "temporary")
        XCTAssertEqual(try Data(contentsOf: file), bad)
        let other = directory.appendingPathComponent("other")
        try FileManager.default.moveItem(at: file, to: other)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        XCTAssertFalse(open(key).supportsRecovery)
    }
}
