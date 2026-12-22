import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import CCSAskUni

final class CaptureTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testReverseDragStaysInsideTopLeftDisplaySpace() {
        let start = CGPoint(x: 240.5, y: 91.5), end = CGPoint(x: 10.1, y: 11.1)
        let expected = CGRect(x: 11, y: 12, width: 229, height: 79)
        XCTAssertEqual(Capture.area(from: start, to: end, in: display), expected)
        XCTAssertEqual(Capture.area(from: end, to: start, in: display), expected)
    }

    func testCrossingDisplayEdgeNeverWidensToEntireScreen() {
        XCTAssertEqual(Capture.area(from: CGPoint(x: 1400, y: 820), to: CGPoint(x: 1800, y: 950), in: display),
                       CGRect(x: 1400, y: 820, width: 40, height: 80))
        XCTAssertNil(Capture.area(from: .zero, to: .zero, in: display))
        XCTAssertNil(Capture.area(from: .zero, to: CGPoint(x: 20, y: 1), in: display))
        XCTAssertNil(Capture.area(from: .zero, to: CGPoint(x: -50, y: -50), in: display))
    }

    func testSmallSelectionHasRoundEndsAndKeepsItsBounds() {
        let rect = CGRect(x: 24, y: 80, width: 90, height: 16)
        let path = Capture.outline(rect)
        XCTAssertEqual(path.boundingBoxOfPath, rect)
        XCTAssertFalse(path.contains(CGPoint(x: 25, y: 81)))
        XCTAssertTrue(path.contains(CGPoint(x: 25, y: 88)))
        XCTAssertTrue(path.contains(CGPoint(x: 32, y: 81)))
    }

    func testCropMatchesOverlayAtBothDisplayScales() throws {
        let box = CGRect(x: 0, y: 0, width: 100, height: 60)
        let path = Capture.outline(box)
        for scale in [1, 2] {
            let width = 100 * scale, height = 60 * scale
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let crop = try Capture.roundedCrop(XCTUnwrap(context.makeImage()), scale: CGFloat(scale))
            XCTAssertEqual(crop.width, width)
            XCTAssertEqual(crop.height, height)
            let bytes = try XCTUnwrap(crop.dataProvider?.data) as Data
            for (x, y) in [(0, 0), (99, 0), (0, 59), (99, 59), (3, 3), (10, 10), (50, 0), (50, 30)] {
                let offset = y * scale * crop.bytesPerRow + x * scale * 4
                let expected: UInt8 = path.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) ? 255 : 0
                XCTAssertEqual(bytes[offset + 3], expected)
            }
        }
    }

    func testSyntheticCropBecomesPNGAndSearchableText() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 840, height: 160, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 840, height: 160))
        context.textPosition = CGPoint(x: 22, y: 50)
        let font = CTFontCreateWithName("Helvetica" as CFString, 64, nil)
        let text = NSAttributedString(string: "Release decision", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let result = try await Capture.process(XCTUnwrap(context.makeImage()))
        XCTAssertEqual(result.image.prefix(8), Data([137,80,78,71,13,10,26,10]))
        XCTAssertTrue(result.text.localizedCaseInsensitiveContains("Release decision"), result.text)
    }
}
