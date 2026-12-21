import XCTest
@testable import CCSApp

final class WorkspacePinsTests: XCTestCase {
    private func fixture(_ names: [String]) throws -> (UserDefaults, [URL]) {
        let suite = "ccs-test-pins-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let files = try names.map { name in
            let url = root.appendingPathComponent(name)
            try Data().write(to: url)
            return url
        }
        return (defaults, files)
    }

    func testPinningIsExplicitOrderedAndScoped() throws {
        let (defaults, files) = try fixture(["AGENTS.md", "main.swift", ".env", "draft-1", "draft-2", "draft-3"])
        let pins = WorkspacePins(defaults: defaults)
        for file in files { pins.setPinned(true, url: file, scope: "a") }
        pins.setPinned(true, url: files[0], scope: "a")
        XCTAssertEqual(pins.files(scope: "a"), Array(files.reversed()))
        XCTAssertTrue(pins.files(scope: "b").isEmpty)
        pins.setPinned(true, url: files[0], scope: "b")
        pins.setPinned(false, url: files[0], scope: "a")
        let reopened = WorkspacePins(defaults: defaults)
        XCTAssertFalse(reopened.isPinned(files[0], scope: "a"))
        XCTAssertFalse(reopened.isExcludedFromPreview(files[0], scope: "a"))
        XCTAssertEqual(reopened.files(scope: "a"), Array(files.dropFirst().reversed()))
        XCTAssertEqual(reopened.files(scope: "b"), [files[0]])
    }

    func testOnlyRegularLocalFilesAppear() throws {
        let (defaults, files) = try fixture(["doc"])
        let pins = WorkspacePins(defaults: defaults)
        let root = files[0].deletingLastPathComponent()
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: files[0])
        let remote = try XCTUnwrap(URL(string: "https://example.test/a.md"))
        for url in [root, link, remote, files[0]] {
            pins.setPinned(true, url: url, scope: "a")
        }
        XCTAssertEqual(pins.files(scope: "a"), files)
        try FileManager.default.removeItem(at: files[0])
        XCTAssertTrue(pins.files(scope: "a").isEmpty)
        pins.setPinned(false, url: files[0], scope: "a")
        XCTAssertFalse(pins.isPinned(files[0], scope: "a"))
    }

    func testLegacyExplicitChoicesMigrateOnlyOnce() throws {
        let (defaults, files) = try fixture(["old", "new", "reviewed", "visited", "removed"])
        var choices = [String: [String: Any]]()
        for (index, file) in files.enumerated() {
            choices[file.standardizedFileURL.path] = [
                "url": file.absoluteString, "date": index, "session": "A", "kept": index < 2,
                "reviewed": index == 2, "visits": index == 3 ? 4 : 0, "removed": index == 4
            ]
        }
        defaults.set(try JSONSerialization.data(withJSONObject: ["a": choices]), forKey: "workspace.artifacts.v1")
        let pins = WorkspacePins(defaults: defaults)
        XCTAssertEqual(pins.files(scope: "a"), [files[1], files[0]])
        XCTAssertTrue(pins.isExcludedFromPreview(files[4], scope: "a"))
        XCTAssertFalse(pins.isExcludedFromPreview(files[4], scope: "b"))
        pins.setPinned(true, url: files[4], scope: "a")
        for file in files { pins.setPinned(false, url: file, scope: "a") }
        let reopened = WorkspacePins(defaults: defaults)
        XCTAssertTrue(reopened.files(scope: "a").isEmpty)
        XCTAssertFalse(reopened.isExcludedFromPreview(files[4], scope: "a"))
    }
}
