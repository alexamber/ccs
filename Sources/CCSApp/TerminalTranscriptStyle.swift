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
            // Unicorn.png has ~17% transparent space on either side. Use the
            // full line height even when the caret leaves just one column.
            let size = Self.icon.size
            let artwork = NSRect(x: size.width * 0.165, y: 0,
                                 width: size.width * 0.67, height: size.height)
            Self.icon.draw(in: bounds.insetBy(dx: bounds.width * 0.035, dy: 0),
                           from: artwork, operation: .sourceOver, fraction: 1)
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
        firstVisibleFrame = true
        scheduleRefresh()
    }

    func refresh() {
        guard let source, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        typingDeadline = 0
        guard !source.selectionActive else {
            hidePrompt()
            return
        }
        let size = source.getWindowSize()
        let scale = window?.backingScaleFactor ?? 1
        guard size.ws_row > 0, size.ws_col > 0, scale > 0 else { return }
        let metrics = CGSize(width: CGFloat(size.ws_xpixel) / CGFloat(size.ws_col) / scale,
                             height: CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / scale)
        guard let snapshot = displaySnapshot?(metrics.height) else { hidePrompt(); return }
        updatePrompt(in: snapshot, metrics: metrics, source: source)
        if firstVisibleFrame && snapshot.rows.contains(where: { $0.cells.contains(where: { !$0.isBlank }) }) {
            firstVisibleFrame = false
            source.requestRedraw()
            // A synchronous Metal draw can wait for a full-screen drawable on main.
            if !source.isUsingMetalRenderer { source.needsDisplay = true; source.displayIfNeeded() }
        }
    }

    static func promptRowCount(_ snapshot: TerminalContentSnapshot) -> Int? {
        guard snapshot.bufferKind == .normal, snapshot.inputState.bracketedPasteMode,
              snapshot.capturedRange.lowerBound == snapshot.liveTopRow,
              var index = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else { return nil }
        let cursor = index
        while index > 0 && snapshot.rows[index].isWrapped { index -= 1 }
        // Codex redraws a multiline draft with explicit cursor positioning.
        // These rows share the composer's background but lack wrap flags.
        if let paper = snapshot.rows[index].cells.first?.attribute.bg, paper != .defaultColor {
            while index > 0, snapshot.rows[index - 1].cells.first?.attribute.bg == paper,
                  let cell = snapshot.rows[index].cells.first, cell.isBlank || cell.text == " " {
                index -= 1
            }
        }
        guard !snapshot.rows[index].isWrapped,
              let first = snapshot.rows[index].cells.first(where: { !$0.isBlank && $0.text != " " }),
              TerminalTranscriptRole.classify(first.text) == .prompt else { return nil }
        // Keep every status and suggestion row below the cursor visible.
        let last = snapshot.rows[cursor...].lastIndex { row in
            row.cells.contains { !$0.isBlank && $0.text != " " || $0.attribute.bg != .defaultColor }
        } ?? cursor
        return last + 1
    }

    private func updatePrompt(in snapshot: TerminalContentSnapshot, metrics: CGSize, source: LocalProcessTerminalView) {
        guard prompt.style != .plain,
              var index = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else {
            prompt.isHidden = true
            return
        }
        while index > 0 && snapshot.rows[index].isWrapped { index -= 1 }
        let row = snapshot.rows[index]
        guard !row.isWrapped,
              let column = row.cells.firstIndex(where: { !$0.isBlank && $0.text != " " }),
              TerminalTranscriptRole.classify(row.cells[column].text) == .prompt,
              row.absoluteRow != snapshot.cursorRow || column < snapshot.cursorColumn,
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
            guard row.cells.indices.contains(index),
                  row.absoluteRow != snapshot.cursorRow || index < snapshot.cursorColumn else { return false }
            let cell = row.cells[index]
            return (cell.text == " " || cell.isBlank) && cell.width == 1
                && (prompt.style == .uni || cell.attribute.bg == background)
                && cell.attribute.style.isDisjoint(with: [.inverse, .underline, .crossedOut])
        }
        // Prefer the provider's spacer. For an indented prompt with the caret
        // immediately after the arrow, borrow the indent on the left instead.
        let trailing = isSpacer(column + 1)
        let leading = prompt.style == .uni && !trailing && isSpacer(column - 1)
        let offset = leading ? metrics.width : 0
        prompt.glyphBounds = NSRect(origin: NSPoint(x: offset, y: 0), size: metrics)
        let rect = NSRect(x: CGFloat(column) * metrics.width - offset, y: CGFloat(index) * metrics.height,
                          width: metrics.width * (leading || trailing ? 2 : 1), height: metrics.height)
        let target = convert(rect, to: prompt.superview)
        if prompt.frame != target { prompt.frame = target; prompt.needsDisplay = true }
        prompt.isHidden = false
    }
}
