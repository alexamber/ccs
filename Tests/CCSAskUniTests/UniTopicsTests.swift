import CCSCore
import Foundation
import XCTest
@testable import CCSAskUni

final class UniTopicsTests: XCTestCase {
    private var root: URL!
    private var environment: [String: String]!
    private var topic: SessionTopic!
    private var other: SessionTopic!
    private var topics: [SessionTopic] { [topic, other] }
    private var library: TopicLibrary { TopicLibrary(environment: environment) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        environment = ["HOME": root.path]
        for name in ["Mobile rollout", "Atlas"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("ccs-topics/" + name),
                                                    withIntermediateDirectories: true)
        }
        let discovered = try UniTopics.available(environment: environment)
        XCTAssertEqual(discovered.map(\.name), ["Atlas", "Mobile rollout"])
        topic = try XCTUnwrap(discovered.last)
        other = try XCTUnwrap(discovered.first)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func conversation(_ text: String, filed: SessionTopic? = nil) -> Conversation {
        var item = Conversation(turns: [Turn(question: "Private user question", context: text,
                                             answer: Answer(summary: "Public <script> text",
                                                            sections: [SectionText(heading: "Status", body: "Complete")],
                                                            sources: [SourceLink(title: "PR", url: "https://example.org/pr/12"),
                                                                      SourceLink(title: "Bad", url: "file:///private")]))])
        item.topicFolder = filed?.folder
        return item
    }

    @discardableResult
    private func save(_ choice: TopicSave, in item: Conversation, to target: SessionTopic? = nil,
                      finding: String = "") throws -> URL? {
        try UniTopics.save(choice, thread: item, turn: XCTUnwrap(item.turns.first), topic: target ?? topic,
                           finding: finding, environment: environment)
    }

    func testSuggestionRequiresUnambiguousWholeKeyRepositoryOrName() throws {
        let earlier = conversation("MOB-214 https://github.com/acme/android/pull/42", filed: topic)
        let conflict = conversation("MOB-214", filed: other)
        for text in ["MOB-214?", "Check ACME/android#21", "repo Acme/android", "Mobile rollout details"] {
            XCTAssertEqual(UniTopics.suggestion(for: conversation(text), history: [earlier], topics: topics), topic)
        }
        for text in ["MOB-2143", "MOB-21", "https://github.com/acme/android-new", "AtlasBeta", "Atlas MOB-214"] {
            XCTAssertNil(UniTopics.suggestion(for: conversation(text), history: [earlier], topics: topics))
        }
        XCTAssertNil(UniTopics.suggestion(for: conversation("MOB-214"), history: [earlier, conflict], topics: topics))
        XCTAssertNil(UniTopics.suggestion(for: earlier, history: [conflict], topics: topics))
        XCTAssertNil(UniTopics.suggestion(for: conversation("MOB-214"), history: [earlier], topics: [other]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".config/ccs/topics.json").path))
    }

    func testExplicitConversationLinksOnlyExactProviderWithoutMovingFolderOrSeedingBrief() throws {
        var item = conversation("Private selection")
        XCTAssertNil(try save(.conversation, in: item))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".config/ccs/topics.json").path))
        let workspace = root.appendingPathComponent("uni")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        item.topicFolder = topic.folder
        item.sessionID = UUID().uuidString
        item.directory = workspace.path
        for provider in [CCSCore.Provider.claude, .codex] {
            item.provider = provider
            let session = Session(id: try XCTUnwrap(item.sessionID), cwd: workspace.path, provider: provider)
            XCTAssertNil(try library.load().topic(for: session))
            let unlinked = try XCTUnwrap(UniTopics.snapshot([item], active: item.id, suggest: false, environment: environment))
            XCTAssertEqual(unlinked.changes.count, 1)
            XCTAssertNil(unlinked.changes.first?.topicFolder)
            XCTAssertNil(try save(.conversation, in: item))
            let linked = try XCTUnwrap(UniTopics.snapshot(unlinked.changes, active: item.id, suggest: false, environment: environment))
            XCTAssertEqual(linked.changes.first?.topicFolder, topic.folder)
            XCTAssertNil(try save(.conversation, in: item))
            XCTAssertThrowsError(try save(.conversation, in: item, to: other))
            let catalog = try library.load()
            XCTAssertEqual(catalog.topic(for: session), topic)
            XCTAssertEqual(catalog.applying(to: session).cwd, workspace.path)
            XCTAssertTrue(catalog.pendingKeys.isEmpty)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: topic.folder), [])
    }

    func testSaveOnlyChosenMaterialNoLinkOrTranscript() throws {
        try Data("Keep this brief".utf8).write(to: topic.brief)
        var item = conversation("Private selection")
        item.turns.append(contentsOf: conversation("Other selection").turns)
        item.turns[1].answer.summary = "Other answer"
        item.sessionID = UUID().uuidString
        item.provider = .codex
        let first = try XCTUnwrap(save(.answer, in: item))
        let second = try XCTUnwrap(save(.answer, in: item))
        XCTAssertNotEqual(first, second)
        let text = try String(contentsOf: first, encoding: .utf8)
        XCTAssertTrue(text.contains("Status\nComplete"))
        XCTAssertTrue(text.contains("https://example.org/pr/12"))
        let htmlFile = try XCTUnwrap(save(.html, in: item))
        let html = try String(contentsOf: htmlFile, encoding: .utf8)
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        for omitted in ["Private selection", "Private user question", "Other answer", "file:///private"] {
            XCTAssertFalse(text.contains(omitted))
            XCTAssertFalse(html.contains(omitted))
        }
        let finding = try XCTUnwrap(save(.finding, in: item, finding: "Only this sentence"))
        XCTAssertEqual(try String(contentsOf: finding, encoding: .utf8), "Only this sentence")
        for file in [first, second, htmlFile, finding] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertEqual(try String(contentsOf: topic.brief, encoding: .utf8), "Keep this brief")
        XCTAssertNil(try library.load().topic(for: Session(id: XCTUnwrap(item.sessionID), cwd: root.path, provider: .codex)))
    }

    func testRejectEmptyFindingStaleTurnAndRedirectedTopic() throws {
        var item = conversation("Private")
        XCTAssertThrowsError(try save(.finding, in: item, finding: " \n  "))
        let different = try XCTUnwrap(conversation("Different turn").turns.first)
        XCTAssertThrowsError(try UniTopics.save(.answer, thread: item, turn: different, topic: topic,
                                                finding: "", environment: environment))
        let fm = FileManager.default
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: topic.folder), [])
        try fm.removeItem(atPath: topic.folder)
        try fm.createSymbolicLink(atPath: topic.folder, withDestinationPath: other.folder)
        item.sessionID = UUID().uuidString
        item.provider = .claude
        for choice in TopicSave.allCases {
            XCTAssertThrowsError(try save(choice, in: item, finding: "A finding"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.folder), [])
    }
}
