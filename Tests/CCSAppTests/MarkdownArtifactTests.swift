import AppKit
import XCTest
@testable import CCSApp

final class MarkdownArtifactTests: XCTestCase {
    func testTableCellsWrapAndRetainTheirColumnAndRowAcrossInlineChanges() throws {
        let doc = try MarkdownArtifact.render("""
            | State | Notes | Score |
            |:---|:---|---:|
            | Open | Inspect **both** outputs before deciding. | 7 |
            | | Deferred | 3 |
            """, base: nil)
        func cell(_ token: String) throws -> NSTextTableBlock {
            let at = (doc.string as NSString).range(of: token).location
            let paragraph = try XCTUnwrap(doc.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)
            return try XCTUnwrap(paragraph.textBlocks.first as? NSTextTableBlock)
        }
        let notes = try cell("Inspect")
        XCTAssertTrue(try cell("both") === notes)
        XCTAssertEqual(notes.startingRow, 1)
        XCTAssertEqual(notes.startingColumn, 1)
        XCTAssertTrue(try cell("Score").table === notes.table)
        XCTAssertGreaterThan(notes.contentWidth, try cell("Score").contentWidth)
        XCTAssertEqual(try cell("Deferred").startingColumn, 1)
        XCTAssertEqual(try cell("Deferred").startingRow, 2)
        XCTAssertEqual(notes.table.numberOfColumns, 3)
    }

    func testCodeBlockAndNestedListStyles() throws {
        let doc = try MarkdownArtifact.render("""
            1. First
               - Nested
            2. Next

            ```swift
            let value = "let"
            ```

            After.
            """, base: nil)
        XCTAssertEqual(doc.string, "1. First\n• Nested\n2. Next\nlet value = \"let\"\nAfter.")
        func attr(_ key: NSAttributedString.Key, _ token: String) -> Any? {
            doc.attribute(key, at: (doc.string as NSString).range(of: token).location, effectiveRange: nil)
        }
        let paragraph = try XCTUnwrap(attr(.paragraphStyle, "value") as? NSParagraphStyle)
        XCTAssertEqual(paragraph.textBlocks.first?.contentWidth, 100)
        XCTAssertEqual(attr(.foregroundColor, "let value") as? NSColor, .systemPurple)
        XCTAssertEqual(attr(.foregroundColor, "\"let\"") as? NSColor, .systemBrown)
    }
}
