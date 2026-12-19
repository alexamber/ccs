import AppKit
import XCTest
@testable import CCSApp

final class ReportDocumentTests: XCTestCase {
    private func waitForText(_ expected: String, in web: ReportDocumentView) throws {
        let until = Date().addingTimeInterval(6)
        var last: String?
        repeat {
            let read = expectation(description: "Read document")
            web.evaluateJavaScript("document.body.innerText.trim()") { value, _ in last = value as? String; read.fulfill() }
            wait(for: [read], timeout: 3)
            if last == expected { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        } while Date() < until
        XCTFail("Expected \(expected), got \(last ?? "(none)")")
    }

    func testLocalNavigationAtomicEditsAndReplacementBySymlink() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Overview.html"), sibling = directory.appendingPathComponent("Details.html")
        let markup = "<a id='ref' href='Details.html'>Details</a>"
        try markup.write(to: url, atomically: true, encoding: .utf8)
        try "<p>Other file</p>".write(to: sibling, atomically: true, encoding: .utf8)

        let web = ReportDocumentView(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = web; window.orderFront(nil)
        defer { window.close() }
        web.show(url: url)
        try waitForText("Details", in: web)
        let selected = expectation(description: "Companion routed to the artifact selector")
        web.onSelectArtifact = { target in
            XCTAssertEqual(target.lastPathComponent, sibling.lastPathComponent); selected.fulfill(); return true
        }
        web.evaluateJavaScript("document.querySelector('#ref').click()")
        wait(for: [selected], timeout: 3)
        try waitForText("Details", in: web)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: sibling)
        web.refreshIfChanged()
        try waitForText("", in: web)
        try FileManager.default.removeItem(at: url)
        try "<p>Returned</p>".write(to: url, atomically: true, encoding: .utf8)
        web.refreshIfChanged()
        try waitForText("Returned", in: web)
        try "<p>Updated</p>".write(to: url, atomically: true, encoding: .utf8)
        web.refreshIfChanged()
        try waitForText("Updated", in: web)
    }
}
