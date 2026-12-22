import AppKit
import CoreText
import CCSCore
import XCTest
@testable import CCSApp

final class ArtifactContentIndexTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var folder: URL { root.appendingPathComponent("Workspace") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func searcher() -> ArtifactSearch {
        let discovery = ArtifactIndex(usageURL: root.appendingPathComponent("usage"))
        return ArtifactSearch(load: { folder, done in done(discovery.scan(folder: folder)) })
    }

    private func find(_ text: String, using search: ArtifactSearch, enabled: Bool = true) throws -> ArtifactSearchSnapshot {
        var result: ArtifactSearchSnapshot?
        search.onUpdate = { if !$0.searching { result = $0 } }
        search.search(text, folders: [folder.path], allowEmpty: true, contents: enabled)
        XCTAssertTrue(waitForUI(timeout: 3) { result != nil })
        search.onUpdate = nil
        return try XCTUnwrap(result)
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testContentSnippetsPathTermsAndFileNamePrecedence() throws {
        try write("A decision about cafés\nin Kraków.", to: "proposal.md")
        try write("Only the filename contains this term.", to: "Kraków.txt")
        try write("The release is private.", to: "other.txt")
        let search = searcher()
        let hits = try find("KRAKÓW", using: search)
        XCTAssertEqual(hits.files.map(\.name), ["Kraków.txt", "proposal.md"])
        XCTAssertEqual(Array(hits.contentMatches.values), ["A decision about cafés in Kraków."])
        let mixed = try find("proposal cafés", using: search)
        XCTAssertEqual(mixed.files.map(\.name), ["proposal.md"])
        XCTAssertEqual(try find("", using: search).files.count, 3)
        XCTAssertTrue(try find("cafés", using: search, enabled: false).files.isEmpty)
    }

    func testHTMLRichTextAndPDFTextNeverIncludeScriptOrStyle() throws {
        try write("""
        <!doctype html><html><head><style>.secretstyle { color: red }</style></head>
        <body><p>Evaluating <em>oranges</em> &amp; apples</p>
        <script>let secretdetail = 1;</script></body></html>
        """, to: "report.html")
        try write(#"{\rtf1\ansi OrangeS make juice.}"#, to: "draft.rtf")
        try write("item,count\noranges,12", to: "table.csv")
        var box = CGRect(x: 0, y: 0, width: 240, height: 240)
        let pdf = try XCTUnwrap(CGContext(folder.appendingPathComponent("chart.pdf") as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let text = NSAttributedString(string: "Fresh oranges", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        pdf.textPosition = CGPoint(x: 12, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let search = searcher()
        let result = try find("oranges", using: search)
        XCTAssertEqual(Set(result.files.map(\.name)), ["report.html", "draft.rtf", "table.csv", "chart.pdf"])
        XCTAssertTrue(try find("secretdetail", using: search).files.isEmpty)
        XCTAssertTrue(try find("secretstyle", using: search).files.isEmpty)
    }

    func testCachedFilesAreRevalidatedAfterEditsDeletionAndLinkReplacement() throws {
        try write("Old milestone", to: "memo.txt")
        let file = folder.appendingPathComponent("memo.txt")
        let search = searcher()
        XCTAssertEqual(try find("milestone", using: search).files.count, 1)
        try write("New direction", to: "memo.txt")
        XCTAssertTrue(try find("milestone", using: search).files.isEmpty)
        XCTAssertEqual(try find("direction", using: search).files.count, 1)
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(try find("direction", using: search).files.isEmpty)
        let outside = root.appendingPathComponent("outside.txt")
        try "Private reference".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertTrue(try find("reference", using: search).files.isEmpty)
    }

    func testOutOfScopeAndOversizedFilesAreNotRead() throws {
        let outside = root.appendingPathComponent("external.md")
        try "Secret evidence".write(to: outside, atomically: true, encoding: .utf8)
        let huge = folder.appendingPathComponent("big.txt")
        try "Secret evidence".write(to: huge, atomically: true, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 9 * 1024 * 1024)
        try handle.close()
        let files = [outside, huge].map { SessionArtifact(url: $0, relativePath: $0.lastPathComponent, modifiedAt: Date()) }
        let search = ArtifactSearch(load: { _, done in done(ArtifactSnapshot(files: files)) })
        let hits = try find("evidence", using: search)
        XCTAssertTrue(hits.files.isEmpty)
        XCTAssertTrue(hits.limited)
    }

    func testNewQueryCancelsOutstandingBatchesWithoutPublishingStaleSnippets() throws {
        for index in 0..<33 { try write("Old verdict", to: "proposal\(index).md") }
        try write("New direction", to: "conclusion.md")
        let search = searcher()
        search.search("verdict", folders: [folder.path], contents: true)
        let updated = try find("direction", using: search)
        XCTAssertEqual(updated.files.map(\.name), ["conclusion.md"])
        XCTAssertEqual(Array(updated.contentMatches.values), ["New direction"])
    }

    func testEmptyFileFilterKeepsNewestResultsAcrossFolderBatches() {
        let folders = ["/one", "/two", "/three"]
        let search = ArtifactSearch(load: { folder, done in
            let base = folders.firstIndex(of: folder)! * 100
            let files = (0..<100).map { offset in
                let name = "report\(base + offset).md"
                return SessionArtifact(url: URL(fileURLWithPath: folder).appendingPathComponent(name),
                    relativePath: name, modifiedAt: Date(timeIntervalSince1970: Double(base + offset)))
            }
            done(ArtifactSnapshot(files: files))
        })
        var snapshot: ArtifactSearchSnapshot?
        search.onUpdate = { if !$0.searching { snapshot = $0 } }
        search.search("", folders: folders, allowEmpty: true, contents: true)
        XCTAssertTrue(waitForUI(timeout: 3) { snapshot != nil })
        XCTAssertEqual(snapshot?.limited, true)
        XCTAssertEqual(snapshot?.files.count, 200)
        XCTAssertEqual(snapshot?.files.first?.name, "report299.md")
        XCTAssertEqual(snapshot?.files.last?.name, "report100.md")
        XCTAssertEqual(snapshot?.contentMatches.isEmpty, true)
    }

    func testPreferenceResetDropsContentResultsAndEmptyQueryOnlyListsNames() throws {
        _ = NSApplication.shared
        try write("Red herring", to: "memo.txt")
        let discovery = ArtifactIndex(usageURL: root.appendingPathComponent("usage"))
        let browser = ArtifactBrowser(sharedSearch: true, loader: { path, done in done(discovery.scan(folder: path)) })
        defer { browser.cancel() }
        browser.searchFileContents = { true }
        browser.showSearch(query: "herring", folders: [folder.path])
        XCTAssertTrue(waitForUI(timeout: 3) { !browser.searchingFiles })
        XCTAssertEqual(browser.contentMatches.count, 1)
        browser.searchFileContents = { false }
        browser.resetContentSearch()
        XCTAssertTrue(browser.files.isEmpty)
        XCTAssertTrue(browser.contentMatches.isEmpty)
        browser.showSearch(query: "herring", folders: [folder.path])
        XCTAssertTrue(waitForUI(timeout: 3) { !browser.searchingFiles })
        XCTAssertTrue(browser.files.isEmpty)
        browser.showSearch(query: "", folders: [folder.path], allowEmpty: true)
        XCTAssertTrue(waitForUI(timeout: 3) { !browser.searchingFiles })
        XCTAssertEqual(browser.files.map(\.name), ["memo.txt"])
        XCTAssertTrue(browser.contentMatches.isEmpty)
    }
}
