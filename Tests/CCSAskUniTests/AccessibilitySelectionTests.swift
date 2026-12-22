import ApplicationServices
import Foundation
import XCTest
@testable import CCSAskUni

final class AccessibilitySelectionTests: XCTestCase {
    private let docs = "https://docs.google.com/document/u/0/d/example/edit#heading=h.1"
    private let other = "https://example.org/document/d/example/edit"

    // The chain runs from focus to its outermost ancestor. AX objects only
    // identify nodes. Every attribute comes from this fixture.
    private typealias Node = (role: String, attributes: [String: CFTypeRef])

    private func read(_ chain: [Node], chrome: Bool = true, document: String? = nil) -> AccessibilitySelection {
        let app = AXUIElementCreateApplication(2_000_000)
        let window = AXUIElementCreateApplication(2_000_001)
        let nodes = chain.indices.map { AXUIElementCreateApplication(pid_t(2_000_002 + $0)) }
        return AccessibilitySelection.read(app: app, chrome: chrome) { element, key, argument in
            XCTAssertFalse(["AXValue", "AXChildren", "AXContents"].contains(key), "Unexpected read of \(key)")
            if CFEqual(element, app) {
                if key == "AXFocusedUIElement" { return nodes.first }
                if key == "AXFocusedWindow" { return window }
                return nil
            }
            if CFEqual(element, window) {
                if key == "AXRole" { return "AXWindow" as NSString }
                if key == "AXDocument" { return document as NSString? }
                return nil
            }
            guard let index = nodes.firstIndex(where: { CFEqual(element, $0) }) else {
                XCTFail("Read outside the focused chain")
                return nil
            }
            let (role, values) = chain[index]
            if key == "AXRole" { return role as NSString }
            if key == "AXSubrole" { return values[key] }
            if values["AXSubrole"] as? String == "AXSecureTextField" {
                XCTFail("Read \(key) from a password field")
                return nil
            }
            if key == "AXParent" { return index + 1 < nodes.count ? nodes[index + 1] : window }
            if ["AXStringForRange", "AXAttributedStringForRange", "AXStringForTextMarkerRange"].contains(key) {
                let expected = key.contains("Marker") ? "AXSelectedTextMarkerRange" : "AXSelectedTextRange"
                XCTAssertNotNil(argument)
                XCTAssertTrue(argument === values[expected], "Must query the exact selection on the same node")
            }
            return values[key]
        }
    }

    func testFocusedSelectionWinsAndPreservesFormatting() {
        let text = "  🚀\tLaunch\n第二行 "
        let result = read([("AXTextArea", ["AXSelectedText": text as NSString]),
                           ("AXWebArea", ["AXSelectedText": "Old selection" as NSString, "AXURL": docs as NSString])],
                          document: docs)
        XCTAssertEqual(result.text, text)
        XCTAssertNil(result.googleDocument)
    }

    func testUnicodeRangeAndAttributedRangeUseOriginalUTF16Offsets() throws {
        let text = "👩🏽‍💻 café"
        var range = CFRange(location: 9, length: text.utf16.count)
        let value = try XCTUnwrap(AXValueCreate(.cfRange, &range))
        for key in ["AXStringForRange", "AXAttributedStringForRange"] {
            let selected: CFTypeRef = key == "AXStringForRange" ? text as NSString : NSAttributedString(string: text)
            let result = read([("AXTextArea", ["AXSelectedTextRange": value, key: selected])], chrome: false)
            XCTAssertEqual(result.text, text)
        }
        range.length = 0
        let caret = try XCTUnwrap(AXValueCreate(.cfRange, &range))
        XCTAssertNil(read([("AXTextArea", ["AXSelectedTextRange": caret, "AXStringForRange": text as NSString])]).text)
    }

    func testMarkerOnContainingWebAreaSkipsCanvasPlaceholders() {
        let result = read([("AXStaticText", ["AXSelectedText": " \u{200B}\u{FFFC}\n" as NSString]),
                           ("AXGroup", [:]),
                           ("AXWebArea", ["AXSelectedTextMarkerRange": NSObject(),
                                          "AXStringForTextMarkerRange": "Only this sentence." as NSString])])
        XCTAssertEqual(result.text, "Only this sentence.")
    }

    func testPDFParentCanProvideSelectionWithoutReadingTheDocument() {
        let result = read([("AXStaticText", [:]), ("AXPDF", ["AXSelectedText": "Excerpt" as NSString])], chrome: false)
        XCTAssertEqual(result.text, "Excerpt")
        XCTAssertNil(result.googleDocument)
    }

    func testSecureAndEmptyFieldsNeverFallThroughToThePage() {
        let secure: Node = ("AXTextField", ["AXSubrole": "AXSecureTextField" as NSString,
                                            "AXSelectedText": "Secret" as NSString])
        let page: Node = ("AXWebArea", ["AXSelectedText": "Old selection" as NSString, "AXURL": docs as NSString])
        for leaf in [secure, ("AXTextField", [:]), ("AXSearchField", [:]), ("AXComboBox", [:])] {
            let result = read([leaf, page], document: docs)
            XCTAssertNil(result.text)
            XCTAssertNil(result.googleDocument)
        }
        XCTAssertNil(read([("AXTextArea", [:]), page], document: docs).text)
        XCTAssertNil(read([], document: docs).googleDocument)
        XCTAssertNil(read([("AXGroup", [:])], document: docs).googleDocument)
    }

    func testOnlyAFocusedChromeDocumentCanOfferTheDocsFallback() throws {
        let url = try XCTUnwrap(URL(string: docs))
        let frame: Node = ("AXWebArea", ["AXURL": "about:blank" as NSString])
        let editor: Node = ("AXWebArea", ["AXURL": url as NSURL])
        let unrelated: Node = ("AXWebArea", ["AXURL": other as NSString])
        let chain: [Node] = [("AXTextArea", [:]), frame, editor]
        XCTAssertEqual(read(chain).googleDocument, url)
        XCTAssertEqual(read(chain, document: docs).googleDocument, url)
        XCTAssertNil(read(chain, chrome: false, document: docs).googleDocument)
        XCTAssertNil(read(chain, document: other).googleDocument)
        XCTAssertNil(read([editor, unrelated]).googleDocument)
        XCTAssertNil(read([unrelated, editor], document: docs).googleDocument)
        XCTAssertNil(read([unrelated, frame], document: docs).googleDocument)
        XCTAssertEqual(read([frame], document: docs).googleDocument, url)
    }

    func testDocsURLRejectsLookalikesCredentialsAndOtherGoogleProducts() {
        XCTAssertNotNil(AccessibilitySelection.docsURL("https://DOCS.GOOGLE.COM:443/document/d/abc/edit"))
        for raw in ["http://docs.google.com/document/d/abc", "https://docs.google.com.example.org/document/d/abc",
                    "https://user:pass@docs.google.com/document/d/abc", "https://docs.google.com:444/document/d/abc",
                    "https://docs.google.com/spreadsheets/d/abc", "https://docs.google.com/documentation/abc",
                    "https://example.org/?url=\(docs)", "file:///document/d/abc"] {
            XCTAssertNil(AccessibilitySelection.docsURL(raw), raw)
        }
    }
}
