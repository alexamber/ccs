import XCTest
import CCSCore
@testable import CCSApp

final class WorkspaceArtifactsTests: XCTestCase {
    func testRankingScopeDismissalsAndUnlimitedKeepsSurviveReopening() throws {
        let suite = "ccs-test-deliveries-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = WorkspaceArtifacts(defaults: defaults)
        let files = (0..<14).map { root.appendingPathComponent("Research-\($0).md") }
        for file in files { try Data().write(to: file) }
        let links = files.prefix(6).map { WorkspaceArtifacts.Link(url: $0, session: "A", date: 50) }
        let topic = root.path
        func list(_ library: WorkspaceArtifacts, inspected: String? = nil) -> [WorkspaceArtifacts.Item] {
            library.items(scope: topic, active: "A", inspecting: inspected, links: links)
        }
        let grouped = list(library)
        XCTAssertEqual(grouped.first?.versions, 6)
        XCTAssertEqual(grouped.filter { !$0.searchOnly }.count, 1)
        XCTAssertEqual(grouped.count, 6)
        library.opened(files[6], scope: topic, session: "B")
        XCTAssertEqual(list(library, inspected: "B").count, 0)
        library.opened(files[6], scope: topic, session: "B")
        XCTAssertEqual(list(library, inspected: "B").first?.url, files[6])
        XCTAssertEqual(list(library).first?.url, files[0], "Current session takes priority")
        library.opened(files[7], scope: topic, session: "A", reviewed: true)
        XCTAssertEqual(list(library).first?.url, files[7])
        for url in files.suffix(6) { library.setKept(true, url: url, scope: topic, session: "A") }
        library.opened(files[10], scope: topic, session: "B")
        XCTAssertTrue(list(library, inspected: "A").contains { $0.url == files[10] && $0.kept })
        library.setKept(false, url: files[7], scope: topic, session: "A")
        library.setKept(false, url: files[0], scope: topic, session: "A")
        let reopened = WorkspaceArtifacts(defaults: defaults)
        let results = list(reopened)
        XCTAssertEqual(results.filter { $0.kept && !$0.searchOnly }.count, 6)
        XCTAssertFalse(results.contains { $0.url == files[0] || $0.url == files[7] })
        XCTAssertTrue(reopened.items(scope: "other", active: nil, inspecting: nil, links: []).isEmpty)
        reopened.setKept(true, url: files[0], scope: topic, session: "A")
        XCTAssertTrue(list(reopened).first { $0.url == files[0] }?.kept == true)
    }

    func testOnlyFiveSuggestionsShownWithoutSearch() {
        let links = ["A", "B", "C", "D", "E", "F", "G"].map {
            WorkspaceArtifacts.Link(url: URL(fileURLWithPath: "/work/" + $0 + ".pdf"), session: "A", date: 20)
        }
        let library = WorkspaceArtifacts(defaults: .standard)
        let items = library.items(scope: UUID().uuidString, active: "A", inspecting: nil, links: links)
        XCTAssertEqual(items.count, 7)
        XCTAssertEqual(items.filter { !$0.searchOnly }.map(\.url), Array(links.prefix(5)).map(\.url))
    }
}
