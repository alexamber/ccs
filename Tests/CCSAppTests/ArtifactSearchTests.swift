import XCTest
import CCSCore
@testable import CCSApp

final class ArtifactSearchTests: XCTestCase {
    private func file(_ path: String, time: Double = 0) -> SessionArtifact {
        SessionArtifact(url: URL(fileURLWithPath: path), relativePath: URL(fileURLWithPath: path).lastPathComponent,
                        modifiedAt: Date(timeIntervalSince1970: time))
    }
    private func advance() {
        let done = expectation(description: "next folder")
        DispatchQueue.main.async { done.fulfill() }; wait(for: [done], timeout: 1)
    }
    func testQueriesReuseDiscoveryAndSharedFoldersAndFilesAreDeduplicated() {
        var requests = [(String, (ArtifactSnapshot) -> Void)](), latest: ArtifactSearchSnapshot?
        let search = ArtifactSearch(load: { requests.append(($0, $1)) })
        search.onUpdate = { latest = $0 }
        search.search("REPORT", folders: ["/a", "/a/", "/b", ""])
        XCTAssertEqual(requests.map(\.0), ["/a"])
        let a = file("/a/report.html", time: 1), b = file("/b/Łódź analysis.pdf", time: 2)
        requests[0].1(ArtifactSnapshot(files: [a])); advance()
        XCTAssertEqual(latest?.files, [a]); XCTAssertEqual(latest?.total, 2)
        search.search("łódź PDF", folders: ["/a", "/b"])
        XCTAssertEqual(requests.count, 2, "Typing must reuse the scan already in flight")
        requests[1].1(ArtifactSnapshot(files: [a, b]))
        XCTAssertEqual(latest?.files, [b]); XCTAssertEqual(latest?.searching, false)
        search.search("a", folders: ["/b", "/a"])
        XCTAssertEqual(latest?.files, [b, a]); XCTAssertEqual(requests.count, 2)
    }
    func testCancelledAndChangedScopesRejectLateFolderResults() {
        var requests = [(String, (ArtifactSnapshot) -> Void)](), latest: ArtifactSearchSnapshot?
        let search = ArtifactSearch(load: { requests.append(($0, $1)) }); search.onUpdate = { latest = $0 }
        search.search("report", folders: ["/a", "/b"])
        search.search("report", folders: ["/new"])
        requests[0].1(ArtifactSnapshot(files: [file("/a/report.html")]))
        XCTAssertTrue(latest?.files.isEmpty == true)
        requests[1].1(ArtifactSnapshot(files: [file("/new/report.html")]))
        XCTAssertEqual(latest?.files.first?.url.path, "/new/report.html")
        search.search("report", folders: ["/late", "/never"]); search.cancel()
        let before = latest?.searched
        requests[2].1(ArtifactSnapshot(files: [file("/late/report.html")])); advance()
        XCTAssertEqual(latest?.searched, before); XCTAssertEqual(requests.count, 3)
    }
    func testHistoricalFileRootsRespectTopicAndProviderButIgnoreDate() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let first = try library.create("First"), archived = try library.create("Archive")
        var linked = Session(id: "old", cwd: "/old", mtime: 1, provider: .codex)
        linked.topic = first
        let unrelated = Session(id: "other", cwd: "/other", mtime: 2, provider: .claude)
        func roots(all: Bool, topic: SessionTopic?, openOnly: Bool = false) -> [String] {
            SessionFilters.Selection(providers: [.codex, .claude], provider: .codex, cutoff: 100, openOnly: openOnly)
                .artifactFolders(sessions: [linked, unrelated], topics: [first, archived],
                                 allSessions: all, topic: topic, folder: "/here")
        }
        XCTAssertEqual(roots(all: true, topic: first), [first.folder, archived.folder, "/old"])
        XCTAssertEqual(roots(all: false, topic: first), [first.folder, "/old"])
        XCTAssertEqual(roots(all: false, topic: nil), ["/here"])
        XCTAssertTrue(roots(all: true, topic: first, openOnly: true).isEmpty)
    }

    func testSearchFindsAnOldFileInATopicWithoutSessionHistory() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let first = try library.create("First"), archive = try library.create("Archive")
        let report = URL(fileURLWithPath: archive.folder).appendingPathComponent("Launch plan.html")
        try "Private contents".write(to: report, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: report.path)
        let roots = SessionFilters.Selection(providers: [.codex], provider: .codex, cutoff: 100, openOnly: false)
            .artifactFolders(sessions: [], topics: [first, archive], allSessions: true, topic: first, folder: first.folder)
        let index = ArtifactIndex(usageURL: home.appendingPathComponent("usage.json"), home: home.path)
        let search = ArtifactSearch(progressInterval: 0.15, load: { folder, done in done(index.scan(folder: folder)) })
        let finished = expectation(description: "Both topic folders scanned")
        var matches = [SessionArtifact]()
        search.onUpdate = {
            matches = $0.files
            if !$0.searching { finished.fulfill() }
        }
        search.search("archive launch", folders: roots)
        wait(for: [finished], timeout: 2)
        XCTAssertEqual(matches.map { physicalPath($0.url.path) }, [physicalPath(report.path)])
        search.onUpdate = { matches = $0.files }
        search.search("Private contents", folders: roots)
        XCTAssertTrue(matches.isEmpty)
    }

    func testPartialAndBoundedDiscoveryIsExplicit() {
        var requests = [(String, (ArtifactSnapshot) -> Void)](), latest: ArtifactSearchSnapshot?
        let search = ArtifactSearch(fileLimit: 2, load: { requests.append(($0, $1)) }); search.onUpdate = { latest = $0 }
        search.search("report", folders: ["/protected", "/large", "/never"])
        requests[0].1(ArtifactSnapshot(issue: "Protected folder")); advance()
        requests[1].1(ArtifactSnapshot(files: (1...3).map { file("/large/report\($0).html") })); advance()
        XCTAssertEqual(latest?.files.count, 2); XCTAssertEqual(latest?.incompleteFolders, 1)
        XCTAssertEqual(latest?.limited, true); XCTAssertEqual(latest?.searching, false)
        XCTAssertEqual(requests.count, 2)
    }
}
