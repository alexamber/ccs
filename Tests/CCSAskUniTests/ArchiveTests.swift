import Foundation
import XCTest
@testable import CCSAskUni

final class ArchiveTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var archive: Archive { Archive(directory: directory) }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    private func sample() -> Turn {
        Turn(question: "What changed?", context: "MOB-214", answer: Answer(summary: "Hold the ramp."))
    }

    func testThreadsSurviveRestartAndDeletingOneRemovesOnlyItsPages() throws {
        XCTAssertTrue(try archive.load().isEmpty)
        let old = Conversation(turns: [sample()], updated: Date(timeIntervalSince1970: 1))
        var active = Conversation(turns: [sample()])
        try archive.save(active)
        try archive.save(old)
        active.turns.append(sample())
        try archive.save(active)
        let oldPage = try archive.brief(for: old.turns[0])
        let pages = try active.turns.map { try archive.brief(for: $0) }
        XCTAssertEqual(try archive.load(), [active, old])
        XCTAssertEqual(try permissions(directory), 0o700)
        XCTAssertEqual(try permissions(oldPage.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try permissions(oldPage), 0o600)
        XCTAssertEqual(try permissions(directory.appendingPathComponent(active.id.uuidString + ".json")), 0o600)
        try archive.delete(active)
        try archive.delete(active)
        XCTAssertEqual(try archive.load(), [old])
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldPage.path))
        for page in pages { XCTAssertFalse(FileManager.default.fileExists(atPath: page.path)) }
    }

    func testDamagedOrRedirectedSnapshotsAreSkippedAndReported() throws {
        let good = Conversation(turns: [sample()])
        try archive.save(good)
        let broken = directory.appendingPathComponent(UUID().uuidString + ".json")
        let symlink = directory.appendingPathComponent(UUID().uuidString + ".json")
        try Data("bad".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: broken.path)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: broken)
        var skipped: [String] = []
        XCTAssertEqual(try archive.load { skipped.append($0.lastPathComponent) }, [good])
        XCTAssertEqual(Set(skipped), [broken.lastPathComponent, symlink.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.path))
    }

    func testSearchUsesEveryTurnAndReturnsTheRelevantPassage() throws {
        var before = sample()
        before.context = String(repeating: "🌊", count: 180) + "\nMOB-214 · Café"
        let after = Turn(question: "How soon?", context: "", answer: Answer(summary: "Wait until noon.",
            sections: [SectionText(heading: "Criterion", body: "30 consecutive minutes")],
            sources: [SourceLink(title: "Service health", url: "https://example.org/status")]))
        let thread = Conversation(turns: [before, after])
        XCTAssertEqual(Archive.snippet(thread, query: " "), after.answer.summary)
        XCTAssertEqual(Archive.snippet(thread, query: "noon minutes"), after.answer.summary)
        let text = try XCTUnwrap(Archive.snippet(thread, query: " mob-214  CAFE   service"))
        XCTAssertTrue(text.contains("MOB-214 · Café"))
        XCTAssertEqual(Archive.matchTurn(thread, query: "mob-214 CAFE service"), before.id)
        XCTAssertEqual(Archive.matchTurn(thread, query: "service"), after.id)
        XCTAssertNil(Archive.matchTurn(thread, query: "unknown"))
        XCTAssertLessThan(text.count, 160)
        XCTAssertNotNil(Archive.snippet(thread, query: "changed status"))
        XCTAssertNil(Archive.snippet(thread, query: "MOB-214 missing"))
    }

    func testBriefContainsOnlyEscapedAnswerAndSafeReferences() throws {
        var turn = sample()
        turn.answer = Answer(summary: "</title><script>1</script>",
            sections: [SectionText(heading: "<img>", body: "A & B")],
            sources: [
                SourceLink(title: "Issue <tracker>", url: "https://example.org/a?b=1&c=2"),
                SourceLink(title: "Script", url: "javascript:alert(1)"),
                SourceLink(title: "Credentials", url: "https://user:pass@example.org/"),
                SourceLink(title: "Local", url: "file:///etc/hosts")
            ])
        let html = try String(contentsOf: archive.brief(for: turn), encoding: .utf8)
        XCTAssertFalse(html.contains(turn.context))
        XCTAssertFalse(html.contains(turn.question))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertFalse(html.contains("user:pass"))
        XCTAssertFalse(html.contains("file:"))
        XCTAssertTrue(html.contains("&lt;img&gt;"))
        XCTAssertTrue(html.contains("A &amp; B"))
        XCTAssertTrue(html.contains("Issue &lt;tracker&gt;"))
        XCTAssertTrue(html.contains("https://example.org/a?b=1&amp;c=2"))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }
}
