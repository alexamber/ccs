import Foundation
import XCTest
@testable import CCSCore

final class TopicTests: XCTestCase {
    private var root: URL!
    private var env: [String: String]!
    private var live = "[]"
    private var service: SessionService!
    private var topic: SessionTopic!
    private var quick: URL!
    private var session: Session!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let quickRoot = root.appendingPathComponent("quick")
        env = ["HOME": root.path, "CCS_NEW_DIR": quickRoot.path, "PATH": "/usr/bin"]
        service = SessionService(index: SessionIndex(projects: root.appendingPathComponent("projects"), cache: root.appendingPathComponent("index")),
                                 runner: { [unowned self] _, _, _, _ in CommandResult(out: live) },
                                 codex: CodexProvider(environment: env, enabled: false), environment: env)
        quick = try NewSessions(service: service, environment: env).create()
        session = Session(id: "test", cwd: physicalPath(quick.path))
        topic = try service.topicLibrary.create("Field notes")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testChangingRootOnlyListsFoldersFromNewRoot() throws {
        let custom = root.appendingPathComponent("Shared topics")
        var settings = Settings()
        settings.topicsDirectory = custom.path
        try settings.save(to: root.appendingPathComponent(".config/ccs/settings.json"))
        let second = try service.topicLibrary.create("Atlas")
        XCTAssertEqual(second.folder, physicalPath(custom.path) + "/Atlas")
        XCTAssertNil(try service.topicLibrary.load().named(topic.name))
        XCTAssertTrue(FileManager.default.fileExists(atPath: topic.brief.path))
        XCTAssertEqual(try TopicLibrary(environment: env).load().topics, [second])
    }

    func testExistingFoldersDiscoveredReadOnlyAndDuplicateNamesRemainIndependent() throws {
        let old = try service.topicLibrary.create("SQ5")
        let oldSession = Session(id: "legacy", cwd: root.path)
        let legacy: [String: Any] = ["topics": [["name": old.name, "folder": old.folder]],
                                      "members": [oldSession.key: ["name": old.name]]]
        let records = root.appendingPathComponent(".config/ccs/topics.json")
        try JSONSerialization.data(withJSONObject: legacy).write(to: records)
        XCTAssertEqual(try service.topicLibrary.load().topic(for: oldSession), old)
        let mind = root.appendingPathComponent("mind"), folder = mind.appendingPathComponent("sq5")
        let fm = FileManager.default
        for path in ["sq5/nested", "s5", ".hidden"] {
            try fm.createDirectory(at: mind.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: mind.appendingPathComponent("alias"), withDestinationURL: folder)
        try Data().write(to: mind.appendingPathComponent("readme.txt"))
        var settings = Settings(); settings.topicsDirectory = mind.path
        try settings.save(to: root.appendingPathComponent(".config/ccs/settings.json"))
        let library = service.topicLibrary
        let catalog = try library.load()
        let current = try XCTUnwrap(catalog.named("SQ5"))
        XCTAssertEqual(current.folder, physicalPath(folder.path))
        XCTAssertNil(catalog.named(old.folder))
        XCTAssertNil(catalog.topic(for: oldSession))
        XCTAssertEqual(catalog.topics.count, 2)
        let nested = Session(id: "nested", cwd: folder.appendingPathComponent("nested").path)
        XCTAssertEqual(catalog.applying(to: nested).topic, current)
        XCTAssertNil(catalog.topic(for: Session(id: "near", cwd: folder.path + "-extra/test")))
        XCTAssertNil(catalog.topic(for: Session(id: "outside", cwd: old.folder)))
        try service.undoTopic(key: nested.key, displayed: catalog.applying(to: nested))
        XCTAssertNil(try library.load().topic(for: nested))
        XCTAssertTrue(["s5", "sq5"].allSatisfy { catalog.named($0) != nil })
        XCTAssertTrue(["nested", ".hidden", "alias", "readme.txt"].allSatisfy { catalog.named($0) == nil })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["nested"])
        try Data("Existing brief".utf8).write(to: current.brief)
        let joined = Session(id: "joined", cwd: root.path)
        _ = try service.joinTopic(current, session: joined)
        let updated = try library.load()
        XCTAssertEqual(updated.topic(for: joined), current)
        XCTAssertNil(updated.topic(for: oldSession))
        XCTAssertEqual(try String(contentsOf: current.brief, encoding: .utf8), "Existing brief")
        XCTAssertTrue(fm.fileExists(atPath: current.folder + "/AGENTS.md"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: mind.appendingPathComponent("s5").path), [])
    }

    func testPhysicalMoveDuplicateRequestAndUndoKeepIdentity() throws {
        let file = quick.appendingPathComponent("notes.md")
        try Data("original".utf8).write(to: file)
        let original = WorkspaceIdentity(session.cwd)
        let destination = URL(fileURLWithPath: topic.folder).appendingPathComponent(quick.lastPathComponent)
        for _ in 0..<2 {
            guard case .joined = try service.joinTopic(topic, session: session) else { return XCTFail("Expected immediate filing") }
            let catalog = try TopicLibrary(environment: env).load()
            XCTAssertEqual(catalog.applying(to: session).cwd, destination.path)
            XCTAssertEqual(catalog.filingSummary(for: session), "Moved folder to " + topic.name)
            XCTAssertEqual(catalog.topic(for: session), topic)
            XCTAssertEqual(WorkspaceIdentity(destination.path), original)
            XCTAssertNil(WorkspaceIdentity(quick.path))
        }
        try Data("edited".utf8).write(to: destination.appendingPathComponent("notes.md"))
        try service.undoTopic(key: session.key)
        guard case .joined = try service.completeTopicFiling(key: session.key) else { return XCTFail("Expected immediate undo") }
        XCTAssertEqual(WorkspaceIdentity(quick.path), original)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "edited")
        let catalog = try service.topicLibrary.load()
        XCTAssertNil(catalog.topic(for: session))
        XCTAssertEqual(catalog.applying(to: Session(id: session.id, cwd: destination.path)).cwd, session.cwd)
    }

    func testBusyFilingRecoversAfterAtomicRename() throws {
        live = #"[{"sessionId":"test","status":"busy"}]"#
        guard case .waiting = try service.joinTopic(topic, session: session) else { return XCTFail("Should wait") }
        XCTAssertEqual(try service.topicLibrary.load().pendingKeys, [session.key])
        XCTAssertEqual(try service.topicLibrary.load().filingSummary(for: session), "Waiting for the current Claude turn.")
        XCTAssertNotNil(WorkspaceIdentity(quick.path))
        let destination = URL(fileURLWithPath: topic.folder).appendingPathComponent(quick.lastPathComponent)
        try FileManager.default.moveItem(at: quick, to: destination)
        live = "[]"
        try service.finishTopicInBackground(session.key)
        XCTAssertEqual(try service.topicLibrary.load().applying(to: session).cwd, destination.path)
        XCTAssertTrue(try service.topicLibrary.load().pendingKeys.isEmpty)
    }

    func testSharedWorkspaceFilesInPlaceAndOnlySelectedSessionJoins() throws {
        let project = root.appendingPathComponent("projects/old")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let entry: [String: Any] = ["type": "user", "cwd": session.cwd, "message": ["content": "Other chat"]]
        try JSONSerialization.data(withJSONObject: entry).write(to: project.appendingPathComponent("other.jsonl"))
        _ = try service.joinTopic(topic, session: session)
        let catalog = try service.topicLibrary.load()
        XCTAssertEqual(catalog.applying(to: session).cwd, session.cwd)
        XCTAssertEqual(catalog.topic(for: session), topic)
        XCTAssertNil(catalog.topic(for: Session(id: "other", cwd: session.cwd)))
        XCTAssertEqual(catalog.filingSummary(for: session), "Linked to " + topic.name + " · Folder unchanged")
        XCTAssertNotNil(WorkspaceIdentity(quick.path))
    }

    func testNamesBriefAndImplicitMembership() throws {
        XCTAssertThrowsError(try service.topicLibrary.create("../escape"))
        XCTAssertEqual(try service.topicLibrary.create("field NOTES"), topic)
        try Data("Decision 42".utf8).write(to: topic.brief)
        XCTAssertTrue(try topic.context().contains("Decision 42"))
        let startedHere = Session(id: "fresh", cwd: topic.folder, provider: .codex)
        let catalog = try service.topicLibrary.load()
        XCTAssertEqual(catalog.topic(for: startedHere), topic)
        XCTAssertEqual(catalog.undoTitle(for: startedHere), "Remove from topic")
        try service.undoTopic(key: startedHere.key, displayed: catalog.applying(to: startedHere))
        let updated = try TopicLibrary(environment: env).load()
        XCTAssertNil(updated.applying(to: startedHere).topic)
        XCTAssertEqual(updated.applying(to: startedHere).cwd, topic.folder)
        XCTAssertEqual(updated.topic(for: Session(id: "sibling", cwd: topic.folder)), topic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: topic.brief.path))
        let other = try service.topicLibrary.create("Different")
        let refiled = Session(id: startedHere.id, cwd: topic.folder, provider: .codex)
        try service.topicLibrary.locked { state in
            state.members[refiled.key] = TopicMembership(name: other.name, folder: other.folder)
            try service.topicLibrary.save(state)
        }
        XCTAssertThrowsError(try service.undoTopic(key: startedHere.key, displayed: catalog.applying(to: startedHere)))
        XCTAssertEqual(try service.topicLibrary.load().topic(for: startedHere), other)
    }
}
