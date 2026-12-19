import AppKit

/// TextKit positions use UTF-16. Wrapped fragments share one source line.
struct SourceLines {
    let starts: [Int]

    init(_ text: String) {
        let source = text as NSString
        var starts = [0]
        var offset = 0
        while offset < source.length {
            var end = 0, contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            if contentEnd < end { starts.append(end) }
            offset = end
        }
        self.starts = starts
    }

    func index(at position: Int) -> Int {
        var low = 0, high = starts.count
        while low + 1 < high {
            let middle = (low + high) / 2
            if starts[middle] <= position { low = middle } else { high = middle }
        }
        return low
    }
}

/// Keep only a newline count per visited page. The viewer can open a page
/// immediately, even when a seek needs to count a large preceding prefix.
struct SourceLinePrefix {
    var page: Int64 = 0
    var breaks = 0
    var endsInCR = false

    func firstNumber(in value: String) -> Int {
        breaks + 1 - (endsInCR && value.utf8.first == 10 ? 1 : 0)
    }

    mutating func advance(_ value: String) {
        // Count preceding pages without retaining every line's offset.
        if endsInCR && value.utf8.first == 10 { breaks -= 1 }
        let source = value as NSString
        var offset = 0
        while offset < source.length {
            var end = 0, contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            if contentEnd < end { breaks += 1 }
            offset = end
        }
        endsInCR = value.utf8.last == 13
        page += 1
    }
}

final class SourceLineGutter: NSView {
    weak var text: NSTextView?
    var lines = SourceLines("")
    var firstNumber: Int? = 1
    var zoom: CGFloat = 1
    var markers = [Int: Int]() { didSet { needsDisplay = true } }
    var excluded = Set<Int>() { didSet { if excluded != oldValue { needsDisplay = true } } }
    var onMarker: ((Int) -> Void)?
    private var hits = [(NSRect, Int)]()
    private let includedIcon = NSImage(systemSymbolName: "bubble.left.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [.controlAccentColor]))
    private let excludedIcon = NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        for (frame, _) in hits where frame.intersects(visibleRect) {
            addCursorRect(frame.intersection(visibleRect), cursor: .pointingHand)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let prior = hits
        defer {
            if !hits.elementsEqual(prior, by: { $0.0 == $1.0 }) { window?.invalidateCursorRects(for: self) }
        }
        hits.removeAll(keepingCapacity: true)
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        guard let text, let layout = text.layoutManager, let container = text.textContainer else { return }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11 * zoom, weight: .regular)
        let accent = NSColor.controlAccentColor
        layout.enumerateLineFragments(forGlyphRange: glyphs) { [self] rect, _, _, glyphRange, _ in
            guard glyphRange.length > 0 else { return }
            let offset = layout.characterIndexForGlyph(at: glyphRange.location)
            let index = lines.index(at: offset)
            guard lines.starts[index] == offset else { return }
            let frame = convert(rect.offsetBy(dx: origin.x, dy: origin.y), from: text)
            let marker = markers[index]
            let included = marker.map { !excluded.contains($0) } ?? false
            if let marker {
                let box = NSRect(x: 4, y: floor(frame.midY - 5), width: 12, height: 11)
                let icon = included ? includedIcon : excludedIcon
                icon?.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                hits.append((NSRect(x: 0, y: frame.minY, width: bounds.width, height: frame.height), marker))
            }
            guard let firstNumber else { return }
            let number = String(firstNumber + index) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: included ? accent : NSColor.secondaryLabelColor
            ]
            let size = number.size(withAttributes: attrs)
            number.draw(at: NSPoint(x: bounds.maxX - size.width - 7, y: floor(frame.midY - size.height / 2)), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = hits.first(where: { $0.0.contains(point) }) { onMarker?(hit.1) }
    }

    override func scrollWheel(with event: NSEvent) {
        text?.enclosingScrollView?.scrollWheel(with: event)
    }
}
