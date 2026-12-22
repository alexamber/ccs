import Foundation
import XCTest
@testable import CCSCore

final class UniDiscoveryTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var sessions: URL { home.appendingPathComponent("Library/Application Support/Ask Uni/Sessions") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func record(_ id: String, _ source: String, _ folder: URL) -> [String: Any] {
        ["id": id, "source": source, "cwd": folder.path, "updatedAt": 1000,
         "status": ["type": "notLoaded"], "preview": "Example", "ephemeral": false]
    }

    func testOnlySavedUniExecSessionsJoinTheRegularPicker() throws {
        let localID = UUID().uuidString
        let nativeID = UUID().uuidString.lowercased()
        let folder = sessions.appendingPathComponent(localID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var transient = record("transient", "exec", folder)
        transient["ephemeral"] = true
        let unrelated = [
            transient,
            record("script", "exec", home.appendingPathComponent(localID)),
            record("sibling", "exec", sessions.deletingLastPathComponent().appendingPathComponent("Sessions-old/" + localID)),
            record("named", "exec", sessions.appendingPathComponent("automation")),
            record("nested", "exec", folder.appendingPathComponent(UUID().uuidString))
        ]
        let regular = [record("interactive", "cli", home), record("desktop", "appServer", home),
                       record("editor", "vscode", home), record(nativeID, "exec", folder)]
        let client = MockCodexConnection { method, params in
            XCTAssertEqual(method, "thread/list")
            XCTAssertEqual(params["archived"] as? Bool, false)
            let kinds = try XCTUnwrap(params["sourceKinds"] as? [String])
            XCTAssertTrue(kinds.contains("exec"))
            XCTAssertFalse(kinds.contains("subAgent"))
            if params["cursor"] == nil {
                // A completely filtered page must not end pagination.
                return ["data": unrelated, "nextCursor": "next"]
            }
            XCTAssertEqual(params["cursor"] as? String, "next")
            return ["data": regular]
        }
        let provider = CodexProvider(environment: ["HOME": home.path], connector: { client })
        let rows = provider.collect()
        XCTAssertTrue(provider.historyAvailable)
        XCTAssertEqual(client.calls.count, 2)
        XCTAssertEqual(Set(rows.map(\.id)), ["interactive", "desktop", "editor", nativeID])
        let uni = try XCTUnwrap(rows.first { $0.id == nativeID })
        XCTAssertEqual(uni.key, "codex:" + nativeID)
        XCTAssertEqual(uni.cwd, folder.path)
        XCTAssertTrue(uni.isSaved)
    }

    func testNoUniDirectoryLeavesNormalSourceSelectionUntouched() {
        let cli = record("interactive", "cli", home)
        let client = MockCodexConnection { _, params in
            let kinds = try XCTUnwrap(params["sourceKinds"] as? [String])
            XCTAssertFalse(kinds.contains("exec"))
            XCTAssertTrue(kinds.contains("cli"))
            return ["data": [cli]]
        }
        let provider = CodexProvider(environment: ["HOME": home.path], connector: { client })
        XCTAssertEqual(provider.collect().map(\.id), ["interactive"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessions.path))
    }

    func testNativeAsksStayOutOfHistoryUntilKept() throws {
        let env = ["HOME": home.path]
        let folder = sessions.appendingPathComponent(UUID().uuidString)
        let legacy = sessions.appendingPathComponent(UUID().uuidString)
        let projects = home.appendingPathComponent(".claude/projects")
        let project = projects.appendingPathComponent("project")
        for directory in [folder, legacy, project] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let marker = folder.appendingPathComponent(UniSessionVisibility.markerName)
        try Data().write(to: marker)
        for (id, cwd) in [("saved", folder), ("existing", legacy)] {
            let row = ["type": "user", "cwd": cwd.path]
            try JSONSerialization.data(withJSONObject: row).write(to: project.appendingPathComponent(id + ".jsonl"))
        }
        let live = [["sessionId": "running", "cwd": folder.path, "status": "busy"]]
        let output = String(decoding: try JSONSerialization.data(withJSONObject: live), as: UTF8.self)
        let records = ["exec", "appServer", "vscode", "cli"].map { record($0, $0, folder) }
            + [record("existing", "exec", legacy)]
        let client = MockCodexConnection { _, _ in ["data": records] }
        let service = SessionService(index: SessionIndex(projects: projects, cache: home.appendingPathComponent("cache/index")),
                                     runner: { _, _, _, _ in CommandResult(out: output) },
                                     codex: CodexProvider(environment: env, connector: { client }), environment: env)
        let existing: Set<String> = ["claude:existing", "codex:existing"]
        XCTAssertEqual(Set(try service.collect(days: 0, provider: .all).map(\.key)), existing)
        XCTAssertEqual(Set(try XCTUnwrap(service.cachedTerminalMetadata).sessions.map(\.key)), existing)
        XCTAssertNotNil(service.liveSessions()?["running"])
        XCTAssertTrue(try service.codex.savedWorkingDirectories().contains(folder.path))
        XCTAssertTrue(try service.index.load(requireComplete: true).keys.contains("saved"))

        try FileManager.default.removeItem(at: marker)
        let promoted = ["claude:running", "claude:saved", "codex:exec", "codex:appServer", "codex:cli", "codex:vscode"]
        XCTAssertEqual(Set(try service.collect(days: 0, provider: .all).map(\.key)), existing.union(promoted))
    }

    func testExplicitTopicLinkSurvivesAStaleAskMarker() throws {
        let env = ["HOME": home.path]
        let folder = sessions.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(UniSessionVisibility.markerName))
        let records = [record("linked", "exec", folder), record("unlinked", "exec", folder)]
        let client = MockCodexConnection { _, _ in ["data": records] }
        let service = SessionService(codex: CodexProvider(environment: env, connector: { client }), environment: env)
        let topic = try service.topicLibrary.create("Test")
        try service.topicLibrary.linkUniSession(Session(id: "linked", cwd: folder.path, provider: .codex), to: topic)
        let result = try service.collect(days: 0, provider: .codex)
        XCTAssertEqual(result.map(\.id), ["linked"])
        XCTAssertEqual(result.first?.topic, topic)
    }

    func testMarkerAppliesOnlyToDedicatedAskDirectories() throws {
        let filter = UniSessionVisibility(environment: ["HOME": home.path])
        let folder = sessions.appendingPathComponent(UUID().uuidString)
        let other = home.appendingPathComponent(UUID().uuidString)
        for directory in [other, sessions.appendingPathComponent("named"), folder.appendingPathComponent(UUID().uuidString)] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent(UniSessionVisibility.markerName))
            XCTAssertFalse(filter.isAsksOnly(Session(id: "test", cwd: directory.path)))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(UniSessionVisibility.markerName),
                                                   withDestinationURL: other.appendingPathComponent(UniSessionVisibility.markerName))
        XCTAssertFalse(filter.isAsksOnly(Session(id: "test", cwd: folder.path)))
    }

    func testHiddenExecWorkingDirectoriesStillProtectedFromCleanup() throws {
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let script = home.appendingPathComponent("script")
        let archived = home.appendingPathComponent("archived")
        let recent = record("recent", "exec", script)
        let old = record("old", "exec", archived)
        let client = MockCodexConnection { _, params in
            XCTAssertTrue(try XCTUnwrap(params["sourceKinds"] as? [String]).contains("exec"))
            return ["data": [params["archived"] as? Bool == true ? old : recent]]
        }
        let provider = CodexProvider(environment: ["HOME": home.path], connector: { client })
        XCTAssertTrue(provider.collect().isEmpty)
        XCTAssertEqual(try provider.savedWorkingDirectories(), [script.path, archived.path])
    }
}
