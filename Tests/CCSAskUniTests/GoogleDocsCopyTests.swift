import AppKit
import XCTest
@testable import CCSAskUni

final class GoogleDocsCopyTests: XCTestCase {
    let doc = URL(string: "https://docs.google.com/document/d/fixture/edit")!

    @MainActor private func board() -> NSPasteboard {
        // Never touch the general clipboard, including for simulated Copy.
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        board.setString("Before", forType: .string)
        return board
    }

    @MainActor private func copied(_ board: NSPasteboard, url: String? = nil, html: String? = nil) -> Bool {
        let item = NSPasteboardItem()
        item.setString("Highlighted sentence", forType: .string)
        if let url { item.setString(url, forType: GoogleDocsCopy.sourceURL) }
        if let html { item.setString(html, forType: .html) }
        board.clearContents()
        return board.writeObjects([item])
    }

    @MainActor func testExactDocsCopyRestoresMultipleItemsAndRichText() async {
        let board = board()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("Before", forType: .string)
        first.setString("<b>Before</b>", forType: .html)
        second.setString("Second", forType: .string)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([first, second]))
        let text = await GoogleDocsCopy.transaction(board: board, document: doc, isCurrent: { true }) {
            self.copied(board, url: self.doc.absoluteString + "#heading=first")
        }
        XCTAssertEqual(text, "Highlighted sentence")
        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .string) }, ["Before", "Second"])
        XCTAssertEqual(board.pasteboardItems?.first?.string(forType: .html), "<b>Before</b>")
    }

    @MainActor func testDocsIframeAndCancellationRestoreClipboard() async {
        for cancel in [false, true] {
            let board = board()
            defer { board.releaseGlobally() }
            let task = Task { @MainActor in
                await GoogleDocsCopy.transaction(board: board, document: doc, isCurrent: { true }) {
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    return self.copied(board, url: "about:blank", html: "<b id='docs-internal-guid-sample'>Highlighted sentence</b>")
                }
            }
            let selection = await task.value
            XCTAssertEqual(selection, cancel ? nil : "Highlighted sentence")
            XCTAssertEqual(board.string(forType: .string), "Before")
        }
    }

    @MainActor func testRejectsOtherGoogleProductsEvenWithADocsHTMLMarker() {
        let item = NSPasteboardItem()
        item.setString("<b id='docs-internal-guid-sample'>Other</b>", forType: .html)
        item.setString("https://docs.google.com/spreadsheets/d/sheet", forType: GoogleDocsCopy.sourceURL)
        XCTAssertFalse(GoogleDocsCopy.matches(item, document: doc))
    }

    @MainActor func testUnchangedOrUnrelatedContentIsNeverAttachedOrOverwritten() async {
        for source in [nil, "https://elsewhere.test/", "https://docs.google.com/document/d/different/edit"] as [String?] {
            let board = board()
            defer { board.releaseGlobally() }
            let value = await GoogleDocsCopy.transaction(board: board, document: doc, isCurrent: { true }) {
                guard let source else { return true }
                return self.copied(board, url: source, html: "<b id='docs-internal-guid-unrelated'>Other</b>")
            }
            XCTAssertNil(value)
            XCTAssertEqual(board.string(forType: .string), source == nil ? "Before" : "Highlighted sentence")
        }
    }

    @MainActor func testRejectsProtectedClipboardAndFocusOrClipboardChangesBeforeCopy() async {
        for reason in ["protected", "focus", "clipboard", "url"] {
            let board = board()
            defer { board.releaseGlobally() }
            if reason == "protected" {
                board.setString("protected", forType: .init("org.nspasteboard.ConcealedType"))
            }
            let target = reason == "url" ? URL(string: "https://docs.google.com/spreadsheets/d/test")! : doc
            let value = await GoogleDocsCopy.transaction(board: board, document: target, isCurrent: {
                if reason == "clipboard" {
                    board.clearContents()
                    board.setString("Newer copy", forType: .string)
                }
                return reason != "focus"
            }, sendCopy: { XCTFail("Copy should not be sent: \(reason)"); return false })
            XCTAssertNil(value)
            XCTAssertEqual(board.string(forType: .string), reason == "clipboard" ? "Newer copy" : "Before")
        }
    }

    @MainActor func testFocusChangeAfterCopySuppressesAttachmentAndRestoresOriginal() async {
        let board = board()
        defer { board.releaseGlobally() }
        var sameDocument = true
        let text = await GoogleDocsCopy.transaction(board: board, document: doc, isCurrent: { sameDocument }) {
            sameDocument = false
            return self.copied(board, url: self.doc.absoluteString)
        }
        XCTAssertNil(text)
        XCTAssertEqual(board.string(forType: .string), "Before")
    }
}
