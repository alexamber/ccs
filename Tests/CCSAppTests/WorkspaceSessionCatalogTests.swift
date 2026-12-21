import XCTest
@testable import CCSCore
@testable import CCSApp

final class WorkspaceSessionCatalogTests: XCTestCase {
    private func catalog(_ sessions: [Session]) -> WorkspaceSessionCatalog {
        WorkspaceSessionCatalog(HistorySnapshot(sessions: sessions, issues: [.codex: "Offline"],
                                                 installedProviders: [.claude, .codex]))
    }

    func testIndexUsesProviderIdentityAndKeepsTheFirstRecordInHistoryOrder() {
        let claude = Session(id: "same", cwd: "/one", provider: .claude)
        let codex = Session(id: "same", cwd: "/two", provider: .codex)
        let duplicate = Session(id: "same", cwd: "/three", provider: .claude)
        let history = catalog([claude, codex, duplicate])
        XCTAssertEqual(history.session(for: claude.key), claude)
        XCTAssertEqual(history.session(for: codex.key), codex)
        XCTAssertNil(history.session(for: "same"))
        XCTAssertNil(history.session(for: "codex:missing"))
        XCTAssertEqual(history.sessions, [claude, codex, duplicate])
        XCTAssertEqual(history.installedProviders, [.claude, .codex])
        XCTAssertEqual(history.issues, [.codex: "Offline"])
    }

    func testEmbeddedAndNativeOwnershipTakePrecedenceOverLoadedAndSavedStatus() {
        var foreground = Session(id: "foreground", cwd: "/work")
        foreground.live = LiveSession(sessionId: foreground.id, kind: "interactive")
        var background = Session(id: "background", cwd: "/work")
        background.live = LiveSession(sessionId: background.id, kind: "background")
        var loaded = Session(id: "loaded", cwd: "/work", provider: .codex)
        loaded.status = "active"
        let embedded = Session(id: "embedded", cwd: "/elsewhere")
        let external = Session(id: "external", cwd: "/elsewhere", provider: .codex)
        let saved = Session(id: "saved", cwd: "/elsewhere")
        var unavailable = Session(id: "unknown", cwd: "/work", provider: .codex)
        unavailable.status = "unknown"
        let history = catalog([foreground, loaded, embedded, background, external, saved, unavailable])
        let rows = history.choices(folder: "/work", topic: nil, allSessions: true,
                                   remembered: nil, origin: external.key, active: nil,
                                   embeddedKeys: [embedded.key], externalKeys: [external.key, embedded.key]) { _ in nil }
        XCTAssertEqual(rows.open.map { $0.0.key }, [external.key, foreground.key, background.key])
        XCTAssertEqual(rows.open.map { $0.1 }, ["Opened from this session", "Same folder", "Same folder"])
        XCTAssertEqual(rows.saved.map { $0.0.key }, [loaded.key, saved.key])
        XCTAssertEqual(rows.saved.map { $0.1 }, ["Same folder", "Active session"])
        XCTAssertEqual(rows.embedded, [embedded.key: embedded])
        XCTAssertFalse(rows.relatedKeys.contains(embedded.key))
        XCTAssertTrue(rows.relatedKeys.contains(unavailable.key))
    }

    func testTopicScopeOverridesFolderAndDocumentReferencesTakePriority() {
        let topic = SessionTopic(name: "Travel", folder: "/topics/travel")
        var filed = Session(id: "filed", cwd: "/elsewhere")
        filed.topic = topic
        let sameFolder = Session(id: "folder", cwd: "/work")
        let origin = Session(id: "origin", cwd: "/work")
        let remembered = Session(id: "remembered", cwd: "/elsewhere")
        let embedded = Session(id: "embedded", cwd: "/elsewhere")
        let history = catalog([filed, sameFolder, origin, remembered, embedded])
        let rows = history.choices(folder: "/work", topic: topic, allSessions: false, remembered: remembered.key,
                                   origin: origin.key, active: "codex:new", embeddedKeys: [embedded.key], externalKeys: []) { session in
            guard session.key == origin.key || session.key == embedded.key else { return nil }
            return ReportReference(path: "/work/summary.md", action: .edited)
        }
        XCTAssertEqual(rows.saved.map { $0.0.key }, [filed.key, origin.key, remembered.key])
        XCTAssertEqual(rows.saved.map { $0.1 }, ["Related conversation", "Edited", "Related conversation"])
        XCTAssertEqual(rows.relatedKeys, [filed.key, origin.key, remembered.key, embedded.key, "codex:new"])
        XCTAssertEqual(rows.embedded[embedded.key], embedded)
        XCTAssertEqual(rows.fileActions, [origin.key: .edited, embedded.key: .edited])
    }

    func testActiveAndDocumentAssociationsSurviveBeforeHistoryArrives() {
        let choices = WorkspaceSessionCatalog.empty.choices(folder: "/work", topic: nil, allSessions: false,
            remembered: "claude:first", origin: "codex:origin", active: "codex:new",
            embeddedKeys: ["codex:new"], externalKeys: []) { _ in XCTFail("No history to read"); return nil }
        XCTAssertEqual(choices.relatedKeys, ["claude:first", "codex:origin", "codex:new"])
        XCTAssertTrue(choices.open.isEmpty && choices.saved.isEmpty && choices.embedded.isEmpty)
    }
}
