import AppKit
import CCSCore
import SwiftTerm

/// Paint over the live prompt glyph without changing the PTY grid or input.
final class TerminalPromptMarker: NSView {
    private static let icon = BrandIcon.image()
    private static let stripes = ["#EE98AB", "#FFB987", "#FFE7A3", "#ACDFA9", "#ABB9FC"]
        .compactMap { NSColor(terminalHex: $0) }
    var style: TerminalPromptStyle = .uni {
        didSet { isHidden = true; needsDisplay = true }
    }
    var paper: NSColor = .clear {
        didSet { if paper != oldValue { needsDisplay = true } }
    }
    // Cover the prompt glyph only. A blank neighboring cell can have a
    // different background, which should still show through the icon.
    fileprivate var glyphBounds: NSRect = .zero {
        didSet { if glyphBounds != oldValue { needsDisplay = true } }
    }
    // Opaque artwork in Unicorn.png (2048²), with a few pixels for antialiasing.
    // NSImage source coordinates start at the lower left.
    private static let artwork = NSRect(x: icon.size.width * 0.167, y: icon.size.height * 0.018,
                                        width: icon.size.width * 0.666, height: icon.size.height * 0.95)
    var iconBounds: NSRect {
        let ratio = Self.artwork.width / Self.artwork.height
        let height = min(bounds.height, bounds.width / ratio)
        let width = height * ratio
        return NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }
    static func extraHeight(perSideIn slot: NSRect) -> CGFloat {
        // Leave at least one eighth of the slot width clear around the ink.
        let availableHeight = slot.width * 0.875 * artwork.height / artwork.width
        return max(0, min(slot.height * 0.125, (availableHeight - slot.height) / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard style != .plain else { return }
        paper.setFill()
        (style == .uni ? glyphBounds : bounds).fill()
        let width = bounds.width * 0.94
        if style == .colors {
            let step = width / CGFloat(Self.stripes.count + 1)
            let half = bounds.height * 0.31
            let y = bounds.midY
            // Overlap the chevrons so fractional zoom never exposes hairline gaps.
            for (index, color) in Self.stripes.enumerated().reversed() {
                let x = CGFloat(index + 1) * step
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 0, y: y - half))
                path.line(to: NSPoint(x: x, y: y - half))
                path.line(to: NSPoint(x: x + step, y: y))
                path.line(to: NSPoint(x: x, y: y + half))
                path.line(to: NSPoint(x: 0, y: y + half))
                path.close()
                color.setFill()
                path.fill()
            }
        }
        if style == .uni {
            NSGraphicsContext.current?.imageInterpolation = .high
            Self.icon.draw(in: iconBounds, from: Self.artwork, operation: .sourceOver, fraction: 1)
        }
    }
}

/// Coordinates the prompt icon and live grid alignment. SwiftTerm colors text runs.
/// AppKit still routes mouse, keyboard, copy and accessibility to the terminal.
final class TerminalTranscriptOverlay: NSView {
    weak var source: LocalProcessTerminalView?
    let prompt = TerminalPromptMarker()
    var displaySnapshot: ((CGFloat) -> TerminalContentSnapshot?)?
    private var refreshPending = false
    private var resumePromptAt = 0.0
    private var typingUntil = 0.0
    private var typingDeadline = 0.0
    private var firstVisibleFrame = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    func appearanceChanged() {
        firstVisibleFrame = true
        scheduleRefresh()
        needsDisplay = true
    }

    // Defer prompt positioning until the viewport settles.
    func viewportMoved() {
        resumePromptAt = CACurrentMediaTime() + 0.065
        hidePrompt()
        scheduleRefresh()
    }

    private func hidePrompt() {
        if !prompt.isHidden { prompt.isHidden = true }
    }

    // Let the terminal echo keys immediately. Coalesce only our extra
    // snapshot and decoration, with a bound for continuous typing.
    func noteInput() {
        let now = CACurrentMediaTime()
        if typingDeadline == 0 { typingDeadline = now + 0.24 }
        typingUntil = min(now + 0.10, typingDeadline)
    }

    func scheduleRefresh() {
        guard !refreshPending, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        refreshPending = true
        let delay = max(0.045, max(resumePromptAt, typingUntil) - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            if CACurrentMediaTime() < max(self.resumePromptAt, self.typingUntil) { self.scheduleRefresh(); return }
            self.refresh()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { return }
        for event in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.addObserver(self, selector: #selector(windowExposed), name: event, object: window)
        }
        firstVisibleFrame = true
        scheduleRefresh()
    }

    @objc private func windowExposed(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { scheduleRefresh() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        scheduleRefresh()
    }

    func refresh() {
        guard let source, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        typingDeadline = 0
        let size = source.getWindowSize()
        let scale = window?.backingScaleFactor ?? 1
        guard size.ws_row > 0, size.ws_col > 0, scale > 0 else { return }
        let metrics = CGSize(width: CGFloat(size.ws_xpixel) / CGFloat(size.ws_col) / scale,
                             height: CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / scale)
        // Keep a selected transcript stationary. Selecting output elsewhere
        // should not turn off either prompt style.
        let selected = source.selectionActive
        if selected && prompt.style == .plain && !firstVisibleFrame { return }
        let current = selected ? source.terminalContentSnapshot(region: .viewport) : displaySnapshot?(metrics.height)
        guard let snapshot = current else { hidePrompt(); return }
        updatePrompt(in: snapshot, metrics: metrics, source: source, selected: selected)
        if firstVisibleFrame && snapshot.rows.contains(where: { $0.cells.contains(where: { !$0.isBlank }) }) {
            firstVisibleFrame = false
            source.requestRedraw()
            // A synchronous Metal draw can wait for a full-screen drawable on main.
            if !source.isUsingMetalRenderer { source.needsDisplay = true; source.displayIfNeeded() }
        }
    }

    // Locate the prompt from the cursor, never from an arbitrary previous
    // turn. Both normal and alternate buffers can contain positioned lines.
    private static func promptPosition(_ snapshot: TerminalContentSnapshot) -> (cursor: Int, row: Int, column: Int)? {
        guard var index = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else { return nil }
        let cursor = index
        func isRule(_ index: Int) -> Bool {
            guard snapshot.rows.indices.contains(index) else { return false }
            let border = snapshot.rows[index].text.trimmingCharacters(in: .whitespaces)
            return border.hasPrefix("──") || border.hasPrefix("━━")
        }
        func continuesPreviousLine(_ index: Int) -> Bool {
            guard snapshot.rows[index].isWrapped else { return false }
            guard index > 0 else { return true }
            // Erasing and repainting a row preserves SwiftTerm's reflow flag.
            // A blank pad or a rule above the composer ends the old paragraph.
            let previous = snapshot.rows[index - 1].cells
            guard let first = previous.first(where: { !$0.isBlank && $0.text != " " }) else { return false }
            return (first.text != "─" && first.text != "━") || !isRule(index - 1)
        }
        while index > 0 && continuesPreviousLine(index) { index -= 1 }
        // Codex explicitly positions draft lines on the same shaded background.
        // An unshaded Claude composer is bounded by a horizontal rule.
        guard let paper = snapshot.rows[index].cells.first?.attribute.bg else { return nil }
        let start = index
        var fallback: (Int, Int, Int)?
        while true {
            let row = snapshot.rows[index]
            if let column = row.cells.firstIndex(where: { !$0.isBlank && $0.text != " " }) {
                let continuation = continuesPreviousLine(index)
                if !continuation, TerminalTranscriptRole.classify(row.cells[column].text) == .prompt {
                    if column == 0 && (index == start || paper != .defaultColor) { return (cursor, index, column) }
                    if isRule(index - 1) { return (cursor, index, column) }
                    // A continuation can itself start with a quoted chevron.
                    // Prefer the composer header over an indented glyph.
                    if index == start || paper != .defaultColor { fallback = (cursor, index, column) }
                }
                // Provider continuation lines are indented. A flush-left
                // message or separator ends the search for the composer.
                if column == 0 && !continuation { break }
            }
            guard index > 0, snapshot.rows[index - 1].cells.first?.attribute.bg == paper else { break }
            if index == start, paper == .defaultColor, !snapshot.inputState.bracketedPasteMode,
               !snapshot.rows[(cursor + 1)...].indices.contains(where: isRule) { break }
            index -= 1
        }
        return fallback
    }

    static func promptRowCount(_ snapshot: TerminalContentSnapshot) -> Int? {
        guard snapshot.bufferKind == .normal, snapshot.inputState.bracketedPasteMode,
              snapshot.capturedRange.lowerBound == snapshot.liveTopRow,
              let cursor = promptPosition(snapshot)?.cursor else { return nil }
        // Keep every status and suggestion row below the cursor visible.
        let last = snapshot.rows[cursor...].lastIndex { row in
            row.cells.contains { !$0.isBlank && $0.text != " " || $0.attribute.bg != .defaultColor }
        } ?? cursor
        return last + 1
    }

    private func updatePrompt(in snapshot: TerminalContentSnapshot, metrics: CGSize, source: LocalProcessTerminalView, selected: Bool) {
        guard prompt.style != .plain, let position = Self.promptPosition(snapshot) else {
            prompt.isHidden = true
            return
        }
        let index = position.row, column = position.column
        let row = snapshot.rows[index]
        let selection = selected ? source.selectedColumns(atAbsoluteRow: row.absoluteRow) : nil
        guard row.absoluteRow != snapshot.cursorRow || column < snapshot.cursorColumn,
              selection?.contains(column) != true,
              row.cells[column].attribute.style.isDisjoint(with: [.inverse, .invisible]) else {
            prompt.isHidden = true
            return
        }
        let background = row.cells[column].attribute.bg
        switch background {
        case .defaultColor: prompt.paper = source.nativeBackgroundColor
        case .defaultInvertedColor: prompt.paper = source.nativeForegroundColor
        case .trueColor(let r, let g, let b):
            prompt.paper = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        case .ansi256(let code):
            guard snapshot.palette.indices.contains(Int(code)) else { prompt.isHidden = true; return }
            let color = snapshot.palette[Int(code)]
            prompt.paper = NSColor(srgbRed: CGFloat(color.red) / 65535, green: CGFloat(color.green) / 65535,
                                   blue: CGFloat(color.blue) / 65535, alpha: 1)
        }
        func isSpacer(_ index: Int) -> Bool {
            guard row.cells.indices.contains(index), selection?.contains(index) != true,
                  row.absoluteRow != snapshot.cursorRow || index < snapshot.cursorColumn else { return false }
            let cell = row.cells[index]
            return (cell.text == " " || cell.isBlank) && cell.width == 1
                && (prompt.style == .uni || cell.attribute.bg == background)
                && cell.attribute.style.isDisjoint(with: [.inverse, .underline, .crossedOut])
        }
        // Prefer a spacer after the prompt. When the input starts immediately
        // after it, use a blank indent or the pane margin, never the caret.
        let trailing = isSpacer(column + 1)
        let leading = prompt.style == .uni && !trailing && isSpacer(column - 1)
        let margin = prompt.style == .uni && !trailing && column == 0 ? min(metrics.width, max(0, frame.minX)) : 0
        let offset = leading ? metrics.width : margin
        let rect = NSRect(x: CGFloat(column) * metrics.width - offset, y: CGFloat(index) * metrics.height,
                          width: metrics.width * (trailing ? 2 : 1) + offset, height: metrics.height)
        // Claude surrounds its composer with horizontal rules. Codex uses
        // blank padding. Use that space only where there is no adjacent text.
        func hasRoom(_ neighbor: Int) -> Bool {
            guard snapshot.rows.indices.contains(neighbor) else { return false }
            let cells = snapshot.rows[neighbor].cells
            for position in max(0, column - (leading ? 1 : 0))...(column + (trailing ? 1 : 0)) {
                guard cells.indices.contains(position) else { return false }
                let cell = cells[position]
                guard cell.width == 1, cell.attribute.style.isDisjoint(with: [.underline, .crossedOut]),
                      cell.isBlank || cell.text == " " || cell.text == "─" || cell.text == "━" else { return false }
            }
            return true
        }
        let padded = prompt.style == .uni && hasRoom(index - 1) && hasRoom(index + 1)
        let extra = padded ? TerminalPromptMarker.extraHeight(perSideIn: rect) : 0
        prompt.glyphBounds = NSRect(origin: NSPoint(x: offset, y: extra), size: metrics)
        let target = convert(rect.insetBy(dx: 0, dy: -extra), to: prompt.superview)
        if prompt.frame != target { prompt.frame = target; prompt.needsDisplay = true }
        prompt.isHidden = false
    }
}
