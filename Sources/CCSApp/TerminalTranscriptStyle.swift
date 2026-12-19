import AppKit
import CCSCore
import SwiftTerm

/// Presentation only. Read cells after SwiftTerm has interpreted the terminal protocol.
enum TerminalTranscriptRole: CaseIterable {
    case prompt, assistant, tool, approval, completed

    static func classify(_ text: String) -> Self? {
        let line = text.drop(while: { $0 == " " })
        switch line.first {
        case "›", "❯": return .prompt
        case "✔", "✓": return .approval
        case "▸", "▶", "⎿": return .tool
        case "•", "●":
            let body = line.dropFirst().drop(while: { $0 == " " })
            guard !body.isEmpty else { return nil }
            if body.hasPrefix("Used computer ·") || body.hasPrefix("Using computer ·") ||
                body.contains("• esc to interrupt") { return .tool }
            if body.hasPrefix("Worked for ") { return .completed }
            let verb = body.prefix(while: { $0.isLetter })
            switch verb {
            case "Completed", "Finished": return .completed
            case "Interacted", "Ran", "Running", "Explored", "Called", "Edited", "Searched", "Read", "Wrote": return .tool
            default: return .assistant
            }
        default: return nil
        }
    }

    func color(dark: Bool) -> NSColor {
        let rgb: UInt32
        switch self {
        case .prompt: rgb = dark ? 0x8ac5ff : 0x074f97
        case .assistant: rgb = dark ? 0xddb9ff : 0x693395
        case .tool: rgb = dark ? 0xffc478 : 0x8c4a06
        case .approval: rgb = dark ? 0x87edab : 0x066237
        case .completed: rgb = dark ? 0x78e4e6 : 0x005965
        }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func accepts(_ attr: Attribute) -> Bool {
        guard attr.style.intersection([.inverse, .invisible, .underline, .blink]).isEmpty,
              attr.underlineStyle == .none else { return false }
        func neutral(_ color: Attribute.Color) -> Bool {
            switch color {
            case .defaultColor, .defaultInvertedColor: return true
            case .ansi256(let code): return [0, 7, 8, 15].contains(code) || code >= 232
            case .trueColor(let r, let g, let b): return max(r, g, b) - min(r, g, b) <= 8
            }
        }
        return neutral(attr.fg) && neutral(attr.bg)
    }
}

/// Paint over the live prompt glyph without changing the PTY grid or input.
final class TerminalPromptMarker: NSView {
    private let icon = BrandIcon.image(size: 24)
    private static let stripes = ["#EE98AB", "#FFB987", "#FFE7A3", "#ACDFA9", "#ABB9FC"]
        .compactMap { NSColor(terminalHex: $0) }
    var style: TerminalPromptStyle = .uni {
        didSet { isHidden = true; needsDisplay = true }
    }
    var paper: NSColor = .clear {
        didSet { if paper != oldValue { needsDisplay = true } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard style != .plain else { return }
        paper.setFill()
        bounds.fill()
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
            // Trim the icon's transparent padding without touching the input cell.
            let size = min(bounds.width, bounds.height) * 1.14
            bounds.clip()
            icon.draw(in: NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size))
        }
    }
}

/// Blend with existing glyphs rather than drawing a second copy of the text.
/// AppKit still routes mouse, keyboard, copy and accessibility to the terminal.
final class TerminalTranscriptOverlay: NSView {
    weak var source: LocalProcessTerminalView?
    let prompt = TerminalPromptMarker()
    var displaySnapshot: ((CGFloat) -> TerminalContentSnapshot?)?
    private struct Span: Equatable {
        let x: Int, end: Int, row: Int, role: TerminalTranscriptRole
        let dim: Bool
    }
    private var spans = [Span]()
    private var cellSize = CGSize.zero
    private var dark = false
    private var dimFilters = [CALayer]()
    private var refreshPending = false
    private var resumeStylingAt = 0.0
    private var typingUntil = 0.0
    private var typingDeadline = 0.0
    private var firstVisibleFrame = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        setAppearance(dark: false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    func setAppearance(dark: Bool) {
        self.dark = dark
        firstVisibleFrame = true
        layer?.compositingFilter = dark ? "darkenBlendMode" : "lightenBlendMode"
        spans.removeAll()
        removeDimFilters()
        scheduleRefresh()
        needsDisplay = true
    }

    // The overlay refers to physical screen rows. During a scroll, the next
    // frame may already contain different text. Let SwiftTerm draw its native
    // colors until the viewport settles, then style just the final frame.
    func viewportMoved() {
        resumeStylingAt = CACurrentMediaTime() + 0.065
        clearAccents()
        scheduleRefresh()
    }

    private func clearAccents() {
        if !prompt.isHidden { prompt.isHidden = true }
        if !spans.isEmpty { spans.removeAll(keepingCapacity: true); removeDimFilters(); needsDisplay = true }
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
        let delay = max(0.045, max(resumeStylingAt, typingUntil) - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            if CACurrentMediaTime() < max(self.resumeStylingAt, self.typingUntil) { self.scheduleRefresh(); return }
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
            clearAccents()
            return
        }
        let size = source.getWindowSize()
        let scale = window?.backingScaleFactor ?? 1
        guard size.ws_row > 0, size.ws_col > 0, scale > 0 else { return }
        let metrics = CGSize(width: CGFloat(size.ws_xpixel) / CGFloat(size.ws_col) / scale,
                             height: CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / scale)
        guard let snapshot = displaySnapshot?(metrics.height) else { clearAccents(); return }
        updatePrompt(in: snapshot, metrics: metrics, source: source)
        if firstVisibleFrame && snapshot.rows.contains(where: { $0.cells.contains(where: { !$0.isBlank }) }) {
            firstVisibleFrame = false
            source.requestRedraw()
            if source.isUsingMetalRenderer { source.drawMetalFrameNow() }
            else { source.needsDisplay = true; source.displayIfNeeded() }
        }
        var newSpans = [Span]()
        var previousRole: TerminalTranscriptRole?
        for (index, row) in snapshot.rows.enumerated() {
            // SwiftTerm builds row.text from every cell on each access. Only
            // bullet lines need the words after the marker to identify a role.
            let continuation = row.isWrapped && previousRole != nil
            guard let first = row.cells.firstIndex(where: { !$0.isBlank && $0.text != " " }) else {
                if !continuation { previousRole = nil }
                continue
            }
            let marker = row.cells[first].text
            let text = !continuation && (marker == "•" || marker == "●") ? row.text : marker
            let role = continuation ? previousRole : TerminalTranscriptRole.classify(text)
            previousRole = role
            guard let role else { continue }
            var end = row.cells.lastIndex(where: { !$0.isBlank && $0.text != " " }) ?? first
            if role == .assistant {
                guard !continuation else { continue }
                let body = text.drop(while: { $0 == " " }).dropFirst().drop(while: { $0 == " " })
                if !body.hasPrefix("I ") && !body.hasPrefix("I’") && !body.hasPrefix("I'") && !body.hasPrefix("We ") {
                    end = first
                }
            }
            var start: Int?, dim = false
            for col in first...end {
                let cell = row.cells[col]
                let cursor = row.absoluteRow == snapshot.cursorRow && col == snapshot.cursorColumn
                if !cursor && TerminalTranscriptRole.accepts(cell.attribute) {
                    let defaultBackground = cell.attribute.bg == .defaultColor || cell.attribute.bg == .defaultInvertedColor
                    let faint = cell.attribute.style.contains(.dim) && defaultBackground
                    if let x = start, dim != faint {
                        newSpans.append(Span(x: x, end: col, row: index, role: role, dim: dim))
                        start = nil
                    }
                    if start == nil { start = col; dim = faint }
                } else if let x = start {
                    newSpans.append(Span(x: x, end: col, row: index, role: role, dim: dim)); start = nil
                }
            }
            if let x = start { newSpans.append(Span(x: x, end: end + 1, row: index, role: role, dim: dim)) }
        }
        guard newSpans != spans || metrics != cellSize else { return }
        let dimChanged = metrics != cellSize || !newSpans.lazy.filter(\.dim).elementsEqual(spans.lazy.filter(\.dim))
        spans = newSpans; cellSize = metrics
        if dimChanged { updateDimFilters(source: source) }
        needsDisplay = true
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
        // Use the provider's existing spacer only when it is safe to cover.
        let next = column + 1
        let spacer = row.cells.indices.contains(next) && (row.cells[next].text == " " || row.cells[next].isBlank)
            && row.cells[next].attribute.bg == background
            && (row.absoluteRow != snapshot.cursorRow || next < snapshot.cursorColumn)
        let rect = NSRect(x: CGFloat(column) * metrics.width, y: CGFloat(index) * metrics.height,
                          width: metrics.width * (spacer ? 2 : 1), height: metrics.height)
        let target = convert(rect, to: prompt.superview)
        if prompt.frame != target { prompt.frame = target; prompt.needsDisplay = true }
        prompt.isHidden = false
    }

    private func removeDimFilters() {
        for filter in dimFilters { filter.removeFromSuperlayer() }
        dimFilters.removeAll()
    }

    private func updateDimFilters(source: LocalProcessTerminalView) {
        removeDimFilters()
        guard let overlay = layer, let parent = overlay.superlayer,
              let bg = source.nativeBackgroundColor.usingColorSpace(.sRGB) else { return }
        // A faint glyph has too little light to tint with a minimum/maximum blend.
        // Map neutral ink to its role color while fixing the background at its existing value.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Core Image operates in linear light. Anchor the transform at the
        // actual background so even saturated colors stay uniform under text.
        let paper = bg.terminalLinearChannels
        let reference: CGFloat = dark ? 0 : 1
        let faintInk: CGFloat = dark ? 0.39 : 0.58
        for span in spans where span.dim {
            guard let matrix = CIFilter(name: "CIColorMatrix") else { continue }
            let role = span.role.color(dark: dark)
            let fg = [role.redComponent, role.greenComponent, role.blueComponent]
            let gain = fg.map { ($0 - reference) / (faintInk - reference) }
            matrix.setValue(CIVector(x: gain[0], y: 0, z: 0, w: 0), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0, y: gain[1], z: 0, w: 0), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: gain[2], w: 0), forKey: "inputBVector")
            matrix.setValue(CIVector(x: paper[0] * (1 - gain[0]), y: paper[1] * (1 - gain[1]), z: paper[2] * (1 - gain[2]), w: 0), forKey: "inputBiasVector")
            let filter = CALayer()
            filter.frame = overlay.convert(rect(for: span), to: parent)
            filter.backgroundFilters = [matrix]
            filter.masksToBounds = true
            parent.addSublayer(filter)
            dimFilters.append(filter)
        }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { removeDimFilters() }
        super.viewWillMove(toSuperview: newSuperview)
    }

    private func rect(for span: Span) -> NSRect {
        NSRect(x: CGFloat(span.x) * cellSize.width, y: CGFloat(span.row) * cellSize.height,
               width: CGFloat(span.end - span.x) * cellSize.width, height: cellSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let background = source?.nativeBackgroundColor.usingColorSpace(.sRGB) else { return }
        // The blend must leave blank pixels untouched even on a saturated background.
        func channel(_ ink: CGFloat, _ paper: CGFloat) -> CGFloat {
            dark ? max(ink, paper) : min(ink, paper)
        }
        for span in spans where !span.dim {
            let rect = rect(for: span)
            if dirtyRect.intersects(rect) {
                let ink = span.role.color(dark: dark)
                NSColor(srgbRed: channel(ink.redComponent, background.redComponent),
                        green: channel(ink.greenComponent, background.greenComponent),
                        blue: channel(ink.blueComponent, background.blueComponent), alpha: 1).setFill()
                rect.fill()
            }
        }
    }
}
