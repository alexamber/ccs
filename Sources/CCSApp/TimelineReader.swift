import AppKit
import SwiftTerm

/// Keep the live PTY running behind a selectable, continuous history view.
final class TimelineReader: NSView {
    private let title = NSTextField(labelWithString: "Saved conversation")
    private let live = PlainButton(title: "Back to live", target: nil, action: nil)
    private let scroll = NSTextView.scrollableTextView()
    private var offsets = [Int]()
    private var messages = [TerminalTimeline.Stop]()
    var onReturn: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .secondaryLabelColor
        live.controlSize = .small
        live.image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)
        live.imagePosition = .imageLeading
        live.target = self
        live.action = #selector(resume)
        live.toolTip = "Return to the live terminal"
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 14, height: 10)
            text.setAccessibilityLabel("Conversation history")
        }
        for view in [title, live, scroll] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
    override func layout() {
        super.layout()
        title.frame = NSRect(x: 18, y: 9, width: max(0, bounds.width - 132), height: 18)
        live.frame = NSRect(x: bounds.width - 110, y: 6, width: 100, height: 22)
        scroll.frame = NSRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 36))
    }

    @objc private func resume() { onReturn?() }

    func show(_ stops: [TerminalTimeline.Stop], at index: Int) {
        guard let text = scroll.documentView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer, index >= 0, index < stops.count - 1 else { return }
        layoutSubtreeIfNeeded()
        if messages != stops {
            messages = stops
            offsets.removeAll(keepingCapacity: true)
            let content = NSMutableAttributedString()
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]
            for item in stops.dropLast() {
                offsets.append(content.length)
                let role: TerminalTranscriptRole = item.kind == .prompt ? .prompt : .assistant
                let label = (item.kind == .prompt ? "You" : "Reply") + "  ·  \(item.turn)\n"
                content.append(NSAttributedString(string: label, attributes: [
                    .foregroundColor: role.color(dark: dark), .font: NSFont.systemFont(ofSize: 12, weight: .semibold)]))
                content.append(NSAttributedString(string: item.text + "\n\n", attributes: body))
            }
            text.textStorage?.setAttributedString(content)
        }
        let offset = offsets[index]
        layout.ensureLayout(for: container)
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil)
        text.setSelectedRange(NSRange(location: offset, length: 0))
        text.scroll(NSPoint(x: 0, y: line.minY))
    }
}
