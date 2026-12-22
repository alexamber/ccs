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
    private(set) var hasDraft = false
    var onDraftChange: (() -> Void)?
    private var recentInputUntil = 0.0
    var hasRecentInput: Bool { CACurrentMediaTime() < recentInputUntil }
    private var refreshPending = false
    private var resumePromptAt = 0.0
    private var typingUntil = 0.0
    private var typingDeadline = 0.0
    private var firstVisibleFrame = true
    private struct Anchor {
        let row, column, cursor, top: Int
        let glyph: String
        let buffer: Terminal.BufferKind
    }
    private var anchor: Anchor?
    private var awaitingRepaint = false
    private var checkingPosition = false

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

    // Inspect just the previous prompt row after a parsed output batch. A
    // multiline editor can move its header without moving the caret. Bypass
    // the typing delay when either moves, including a shrink back to one line.
    func outputChanged() {
        scheduleRefresh()
        guard !checkingPosition, anchor != nil || awaitingRepaint, prompt.style != .plain, let source,
              window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
              CACurrentMediaTime() >= resumePromptAt, !source.selectionActive else { return }
        if let anchor {
            guard let probe = source.terminalContentSnapshot(region: .rows(anchor.row..<(anchor.row + 1))) else { return }
            if probe.bufferKind == anchor.buffer, probe.liveTopRow == anchor.top,
               probe.cursorRow == anchor.cursor, let row = probe.rows.first,
               row.cells.indices.contains(anchor.column), row.cells[anchor.column].text == anchor.glyph { return }
        }
        checkingPosition = true
        defer { checkingPosition = false }
        refresh()
    }

    // Ordinary typing still coalesces draft detection and full snapshots.
    func noteInput() {
        let now = CACurrentMediaTime()
        if typingDeadline == 0 { typingDeadline = now + 0.24 }
        typingUntil = min(now + 0.10, typingDeadline)
        recentInputUntil = now + 0.5
        if prompt.isHidden { awaitingRepaint = true }
        resumePromptAt = 0
        scheduleRefresh()
    }

    func scheduleRefresh() {
        guard !refreshPending, (window?.isVisible == true && !isHiddenOrHasHiddenAncestor) || hasRecentInput else { return }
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
        guard let source else { return }
        typingDeadline = 0
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else {
            // If we switched before the PTY echoed, finish that last edit.
            if hasRecentInput, let live = source.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) {
                updateDraft(in: live, position: Self.promptPosition(live))
            }
            return
        }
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
        let position = Self.promptPosition(snapshot)
        // Do not infer input from older messages while reading scrollback.
        if snapshot.capturedRange.contains(snapshot.cursorRow) {
            updateDraft(in: snapshot, position: position)
        }
        updatePrompt(in: snapshot, position: position, metrics: metrics, source: source, selected: selected)
        if !prompt.isHidden, let position {
            let row = snapshot.rows[position.row]
            anchor = Anchor(row: row.absoluteRow, column: position.column, cursor: snapshot.cursorRow,
                            top: snapshot.liveTopRow, glyph: row.cells[position.column].text, buffer: snapshot.bufferKind)
            awaitingRepaint = false
        } else {
            // A provider can erase the old header in one batch and paint the new
            // one in the next. Keep following that edit across the blank frame.
            awaitingRepaint = (anchor != nil || awaitingRepaint) && hasRecentInput && !selected
            anchor = nil
        }
        if firstVisibleFrame && snapshot.rows.contains(where: { $0.cells.contains(where: { !$0.isBlank }) }) {
            firstVisibleFrame = false
            source.requestRedraw()
            // A synchronous Metal draw can wait for a full-screen drawable on main.
            if !source.isUsingMetalRenderer { source.needsDisplay = true; source.displayIfNeeded() }
        }
    }

    private typealias PromptPosition = (cursor: Int, row: Int, column: Int)

    // Reuse the prompt snapshot. Only the presence of a draft leaves this view.
    private func updateDraft(in snapshot: TerminalContentSnapshot, position: PromptPosition?) {
        let pending = position.map { containsInput(in: snapshot, at: $0) } ?? false
        guard pending != hasDraft else { return }
        hasDraft = pending
        onDraftChange?()
    }

    private func containsInput(in snapshot: TerminalContentSnapshot, at position: PromptPosition) -> Bool {
        guard snapshot.inputState.bracketedPasteMode,
              position.cursor > position.row || snapshot.cursorColumn > position.column else { return false }
        for index in position.row...position.cursor {
            let cells = snapshot.rows[index].cells
            let start = index == position.row ? position.column + 1 : 0
            for column in cells.indices.dropFirst(start) {
                let cell = cells[column]
                guard !cell.isBlank, !cell.text.allSatisfy(\.isWhitespace), !cell.attribute.style.contains(.invisible) else { continue }
                if index < position.cursor || column < snapshot.cursorColumn { return true }
                // Placeholders and ghost completions begin at the caret.
                // Keep an existing draft when Home moves before its text.
                if hasDraft, cell.attribute.fg == .defaultColor, cell.attribute.style.isDisjoint(with: [.dim, .inverse]) { return true }
            }
        }
        return false
    }

    // Locate the prompt from the cursor, never from an arbitrary previous
    // turn. Both normal and alternate buffers can contain positioned lines.
    private static func promptPosition(_ snapshot: TerminalContentSnapshot) -> PromptPosition? {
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
                let glyph = row.cells[column].text
                // Codex can use » at the live input. Keep it local to the composer
                // so quoted output does not gain prompt coloring or timeline stops.
                let doubleChevron = glyph == "»" && (snapshot.inputState.bracketedPasteMode || paper != .defaultColor)
                if !continuation, doubleChevron || TerminalTranscriptRole.classify(glyph) == .prompt {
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

    /// Recovery is deliberately stricter than the draft indicator. Only
    /// take a complete, plainly rendered composer with the caret at its end.
    static func recoverableLine(_ snapshot: TerminalContentSnapshot) -> String? {
        guard snapshot.inputState.bracketedPasteMode, snapshot.inputState.mouseMode == .off,
              let p = promptPosition(snapshot), p.row == p.cursor, p.column <= 2,
              snapshot.rows.indices.contains(p.row + 1) else { return nil }
        let row = snapshot.rows[p.row], next = snapshot.rows[p.row + 1]
        let end = snapshot.cursorColumn, start = p.column + 2
        let below = next.text.trimmingCharacters(in: .whitespaces)
        guard !row.isWrapped, !next.isWrapped, end > start, end < row.cells.count,
              ["›", "❯"].contains(row.cells[p.column].text),
              row.cells[p.column + 1].isBlank || row.cells[p.column + 1].text == " ",
              below.isEmpty || below.hasPrefix("──") || below.hasPrefix("━━"),
              row.cells[end...].allSatisfy({ $0.isBlank || $0.text == " " }) else { return nil }
        let input = row.cells[start..<end]
        guard input.allSatisfy({ $0.attribute.style.isDisjoint(with: [.invisible, .dim, .inverse]) }) else { return nil }
        let text = input.filter { $0.width > 0 }.map { $0.isBlank ? " " : $0.text }.joined()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.hasPrefix("!"),
              !text.contains("[Pasted"), !text.contains("[Image"), !text.contains("…") else { return nil }
        return text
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

    private func updatePrompt(in snapshot: TerminalContentSnapshot, position: PromptPosition?, metrics: CGSize,
                              source: LocalProcessTerminalView, selected: Bool) {
        guard prompt.style != .plain, let position else {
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
