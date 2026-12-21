import AppKit
import CCSCore
import SwiftTerm

/// The strip and list share one turn index. A retained row jumps in the
/// terminal. Earlier turns use the inline reader without expanding the log.
final class TerminalTimeline: NSView {
    struct Stop: Equatable {
        enum Kind { case prompt, reply, live }
        let row: Int?
        let kind: Kind
        let text: String
        let turn: Int
        var summary: String { String(text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
    }

    weak var source: LocalProcessTerminalView?
    var session: Session? {
        didSet {
            if oldValue?.key != session?.key || oldValue?.transcriptURL != session?.transcriptURL { refreshLog() }
        }
    }
    private(set) var stops = [Stop]()
    private(set) var selected: Int?
    private let reader = TimelineHistory()
    var codexHome: URL?
    private var archive: TimelineReader?
    var isReadingHistory: Bool { archive != nil }
    private var tracking: NSTrackingArea?
    private var indexing: Task<Void, Never>?
    private var pointer: CGFloat?
    private var overStrip = false
    var preview: String? {
        guard overStrip, let pointer, pointer > expand.frame.maxY,
              let selected, stops.indices.contains(selected) else { return nil }
        return stops[selected].summary
    }
    private var dragging = false
    private var columns = 0
    private var lastFeedback = 0.0
    private let expand = PlainButton()
    private var log: TerminalLog?
    private var pendingRefresh: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        WorkspaceControls.icon(expand, "list.bullet", "Open timeline")
        expand.toolTip = "Open timeline (⇧⌘L)"
        expand.target = self
        expand.action = #selector(showLog)
        expand.isHidden = true
        addSubview(expand)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Only an explicit expansion resizes the PTY. In narrow split views put
    // the timeline under the terminal so long lines remain readable.
    func place(in area: NSRect) -> NSRect {
        if let log {
            let narrow = area.width < 525
            let parts = area.divided(atDistance: narrow ? min(230, floor(area.height * 0.45)) : min(282, floor(area.width * 0.38)),
                                     from: narrow ? .minYEdge : .maxXEdge)
            if frame != parts.slice { frame = parts.slice; refreshLog() }
            log.frame = bounds
            archive?.frame = parts.remainder
            return parts.remainder
        }
        frame = area.divided(atDistance: min(336, area.width), from: .maxXEdge).slice
        expand.frame = NSRect(x: strip.midX - 12, y: 12, width: 24, height: 24)
        archive?.frame = area
        return area
    }

    var logVisible: Bool { log != nil }

    func toggleLog() {
        if logVisible { closeLog() }
        else { showLog(); log?.focusList() }
    }

    @objc private func showLog() {
        guard log == nil else { return }
        selected = nil
        let panel = TerminalLog()
        panel.onClose = { [weak self] in self?.closeLog() }
        panel.onJump = { [weak self] index in self?.jump(to: index) }
        panel.onRead = { [weak self] index in self?.readMessage(index) }
        expand.isHidden = true
        indexing?.cancel()
        pointer = nil
        log = panel
        addSubview(panel)
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        // Expansion changes the terminal width. A click on a pre-resize row
        // would open the saved reader instead of scrolling the live terminal.
        // Publish the list only after indexing the new grid.
        loadStops()
    }

    private func closeLog() {
        log?.removeFromSuperview()
        log = nil
        reset()
        superview?.needsLayout = true
        window?.makeFirstResponder(source)
    }

    // Coalesce output bursts. Re-index after a resize since wrapping changes
    // the row numbers. No work runs while both navigation views are hidden.
    func refreshLog() {
        guard !isHiddenOrHasHiddenAncestor, log != nil || pointer != nil, window != nil, pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRefresh = nil
            if !self.isHiddenOrHasHiddenAncestor, self.log != nil || self.pointer != nil { self.loadStops() }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    override var isFlipped: Bool { true }
    // Hover includes the native scrollbar. Only the inset strip takes clicks.
    private var hoverZone: NSRect { NSRect(x: bounds.maxX - 56, y: 0, width: 56, height: bounds.height) }
    private var strip: NSRect { NSRect(x: bounds.maxX - 40, y: 0, width: 30, height: bounds.height) }
    private var track: NSRect { strip.insetBy(dx: 4, dy: 10) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: hoverZone, options: [.activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if log != nil { return super.hitTest(point) }
        let local = convert(point, from: superview)
        guard pointer != nil, strip.contains(local) else { return nil }
        if expand.frame.contains(local) { return expand }
        return self
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            dismissReader()
            log?.removeFromSuperview()
            log = nil
            reset()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, pointer != nil { hide() }
        super.setFrameSize(newSize)
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { if !dragging { hide() } }
    override func scrollWheel(with event: NSEvent) { source?.scrollWheel(with: event) }

    func hide() {
        guard pointer != nil, log == nil else { return }
        reset()
    }

    private func reset() {
        expand.isHidden = true
        pendingRefresh?.cancel()
        pendingRefresh = nil
        indexing?.cancel()
        indexing = nil
        pointer = nil
        dragging = false
        selected = nil
        stops = []
        needsDisplay = true
    }

    func pointerMoved(to windowPoint: NSPoint) {
        guard log == nil, !dragging else { return }
        let point = convert(windowPoint, from: nil)
        guard hoverZone.contains(point), source != nil, track.height > 56 else { hide(); return }
        let entering = pointer == nil
        overStrip = strip.contains(point)
        pointer = point.y
        guard entering else { selectNearest(); return }
        expand.isHidden = false
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = 15
            slide.toValue = 0
            slide.duration = 0.14
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(slide, forKey: "reveal")
        }
        needsDisplay = true
        loadStops()
    }

    private func loadStops() {
        guard let source else { return }
        indexing?.cancel()
        indexing = Task { [weak self, weak source, session, reader, codexHome] in
            guard let source else { return }
            async let history = reader.messages(for: session, codexHome: codexHome)
            let result = await Self.read(source)
            guard !Task.isCancelled else { return }
            let combined = await Self.index(history, result.stops)
            guard !Task.isCancelled, let self else { return }
            self.indexing = nil
            if result.columns != 0, let current = source.terminalContentSnapshot(region: .rows(0..<0)),
               current.dimensions.cols != result.columns {
                self.refreshLog()
                return
            }
            self.columns = result.columns
            self.stops = combined
            if let log = self.log {
                if self.selected == nil, let top = source.terminalContentSnapshot(region: .viewport)?.capturedRange.lowerBound {
                    self.selected = combined.lastIndex { ($0.row ?? Int.max) <= top + 1 }
                }
                log.display(combined, selected: self.selected)
            } else { self.selectNearest() }
            self.needsDisplay = true
        }
    }

    // Take small snapshots off the UI thread, releasing the terminal lock
    // between batches so an active session can continue rendering.
    private nonisolated static func read(_ source: LocalProcessTerminalView) async -> (columns: Int, stops: [Stop]) {
        guard let info = source.terminalContentSnapshot(region: .rows(0..<0)), info.bufferKind == .normal else { return (0, []) }
        var stops = [Stop]()
        var turn = 0
        let end = info.liveTopRow + info.dimensions.rows
        for start in stride(from: info.capturedRange.lowerBound, to: end, by: 64) {
            guard !Task.isCancelled,
                  let batch = source.terminalContentSnapshot(region: .rows(start..<min(end, start + 64))),
                  batch.dimensions == info.dimensions, batch.bufferKind == .normal else { return (0, []) }
            for row in batch.rows where !row.isWrapped {
                guard let first = row.cells.first(where: { !$0.isBlank && $0.text != " " }),
                      ["›", "❯", "•", "●"].contains(first.text) else { continue }
                let line = row.text.trimmingCharacters(in: .whitespaces)
                let preview = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                guard !preview.isEmpty else { continue }
                switch TerminalTranscriptRole.classify(line) {
                case .prompt:
                    // The live editor can show a suggestion or a draft.
                    guard row.absoluteRow != info.cursorRow else { continue }
                    turn += 1
                    stops.append(Stop(row: row.absoluteRow, kind: .prompt, text: preview, turn: turn))
                case .assistant where turn > 0:
                    // Prefer the final reply over intermediate progress messages.
                    if stops.last?.kind == .reply { stops.removeLast() }
                    stops.append(Stop(row: row.absoluteRow, kind: .reply, text: preview, turn: turn))
                default: break
                }
            }
        }
        if !stops.isEmpty { stops.append(Stop(row: end, kind: .live, text: "Jump to latest", turn: turn)) }
        return (info.dimensions.cols, stops)
    }

    // Keep normalization and matching off the main actor for long sessions.
    private nonisolated static func index(_ messages: [TimelineHistory.Message], _ stops: [Stop]) async -> [Stop] {
        Task.isCancelled ? [] : merge(messages, stops)
    }

    nonisolated static func merge(_ messages: [TimelineHistory.Message], _ stops: [Stop]) -> [Stop] {
        let visible = stops.dropLast()
        guard let last = messages.last else { return stops }
        // Match backwards so repeated prompts attach to the latest occurrence.
        // Markdown decoration and line wrapping can differ from the saved text.
        func key(_ text: String) -> String {
            String(text.prefix(180).filter { $0.isLetter || $0.isNumber }.prefix(48)).lowercased()
        }
        let keys = visible.map { key($0.text) }
        var end = keys.count
        var tail: Int?
        var result = messages.map { Stop(row: nil, kind: $0.prompt ? .prompt : .reply, text: $0.text, turn: $0.turn) }
        for i in messages.indices.reversed() where end > 0 {
            let item = messages[i], value = key(item.summary)
            guard !value.isEmpty else { continue }
            if let index = (0..<end).last(where: {
                let other = keys[$0]
                guard item.prompt == (visible[$0].kind == .prompt) else { return false }
                return value == other || (min(value.count, other.count) >= 12 && (value.hasPrefix(other) || other.hasPrefix(value)))
            }) {
                result[i] = Stop(row: visible[index].row, kind: result[i].kind, text: item.text, turn: item.turn)
                if i == messages.count - 1 { tail = index + 1 }
                end = index
            }
        }
        // The PTY may already show a turn the provider has yet to flush.
        // Only append rows after a confirmed overlap with the saved tail.
        var turn = last.turn
        if let tail {
            for stop in visible.dropFirst(tail) {
                if stop.kind == .prompt { turn += 1 }
                result.append(Stop(row: stop.row, kind: stop.kind, text: stop.text, turn: turn))
            }
        }
        result.append(Stop(row: stops.last?.row, kind: .live, text: "Jump to latest", turn: turn))
        return result
    }

    private func position(_ index: Int) -> CGFloat {
        track.minY + 38 + (track.height - 54) * CGFloat(index) / CGFloat(max(1, stops.count - 1))
    }

    private var stripFraction: CGFloat {
        min(1, max(0, ((pointer ?? 0) - position(0)) / max(1, track.height - 54)))
    }

    private func selectNearest() {
        selected = stops.isEmpty ? nil : Int((stripFraction * CGFloat(stops.count - 1)).rounded())
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        window?.makeFirstResponder(source)
        jump(with: event, force: true)
    }

    override func mouseDragged(with event: NSEvent) { jump(with: event, force: false) }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        if !hoverZone.contains(convert(event.locationInWindow, from: nil)) { hide() }
    }

    private func jump(with event: NSEvent, force: Bool) {
        let previous = selected
        pointer = convert(event.locationInWindow, from: nil).y
        selectNearest()
        guard let selected else {
            dismissReader()
            source?.scroll(toPosition: Double(stripFraction))
            return
        }
        guard force || previous != selected else { return }
        jump(to: selected)
        if stops.indices.contains(selected), stops[selected].kind == .prompt, event.timestamp - lastFeedback > 0.065 {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            lastFeedback = event.timestamp
        }
    }

    private func jump(to index: Int) {
        guard stops.indices.contains(index), let source else { return }
        selected = index
        let stop = stops[index]
        if stop.kind == .live { returnToLive(); return }
        guard let row = stop.row else { readMessage(index); return }
        guard let info = source.terminalContentSnapshot(region: .rows(0..<0)),
              info.bufferKind == .normal, info.dimensions.cols == columns,
              row >= info.capturedRange.lowerBound else {
            if log != nil {
                readMessage(index)
            } else {
                // A resize or scrollback eviction can invalidate a mark
                // between hover and click. Stay inside the live terminal.
                dismissReader()
                source.scroll(toPosition: Double(stripFraction))
                refreshLog()
            }
            return
        }
        dismissReader()
        window?.makeFirstResponder(source)
        source.scrollTo(row: max(0, row - info.capturedRange.lowerBound - 1))
    }

    private func readMessage(_ index: Int) {
        guard stops.indices.contains(index), let source, let superview else { return }
        let area = (superview as? ReportEmbeddedTerminal)?.terminalArea ?? source.frame
        let view = archive ?? TimelineReader(frame: area)
        if archive == nil {
            archive = view
            view.onReturn = { [weak self] in self?.returnToLive() }
            superview.addSubview(view, positioned: .below, relativeTo: self)
        }
        selected = index
        view.show(stops, at: index)
        window?.makeFirstResponder(source)
    }

    func dismissReader() {
        archive?.removeFromSuperview()
        archive = nil
    }

    private func returnToLive() {
        dismissReader()
        window?.makeFirstResponder(source)
        source?.scroll(toPosition: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pointer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background = dark ? NSColor(white: 0.16, alpha: 0.98) : NSColor(white: 0.99, alpha: 0.98)
        let ink = dark ? NSColor.white : .black
        let blue = TerminalTranscriptRole.prompt.color(dark: dark)
        let purple = TerminalTranscriptRole.assistant.color(dark: dark)
        let path = NSBezierPath(roundedRect: track, xRadius: 11, yRadius: 11)
        background.setFill()
        path.fill()
        ink.withAlphaComponent(0.16).setStroke()
        path.lineWidth = 0.7
        path.stroke()
        if let preview, let selected, bounds.width > 145 {
            let item = stops[selected]
            let accent = item.kind == .live ? NSColor.systemGreen : item.kind == .prompt ? blue : purple
            let label = item.kind == .live ? "Live" : (item.kind == .prompt ? "You" : "Reply") + "  ·  \(item.turn)"
            let text = NSAttributedString(string: preview, attributes: [
                .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 12)])
            let width = track.minX - 40
            let size = text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            let height = min(45, ceil(size.height)) + 35
            let y = max(6, min(bounds.height - height - 6, position(selected) - height / 2))
            let card = NSRect(x: 6, y: y, width: width + 24, height: height)
            let shape = NSBezierPath(roundedRect: card, xRadius: 9, yRadius: 9)
            background.setFill()
            shape.fill()
            ink.withAlphaComponent(0.20).setStroke()
            shape.stroke()
            (label as NSString).draw(at: NSPoint(x: card.minX + 12, y: y + 7), withAttributes: [
                .foregroundColor: accent, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
            text.draw(with: NSRect(x: card.minX + 12, y: y + 23, width: width, height: height - 34),
                      options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }
        // Decimate drawing only. Pointer movement can still select every
        // message, including the ones between the painted marks.
        // An even stride would hide every reply in alternating conversations.
        let step = max(1, Int(ceil(CGFloat(stops.count - 1) * 3 / max(1, track.height - 54)))) | 1
        for i in stops.indices where i == selected || i == stops.count - 1 || i.isMultiple(of: step) {
            let y = position(i)
            let near = max(0, 1 - abs(y - pointer) / 55)
            let live = stops[i].kind == .live
            let reply = stops[i].kind == .reply
            let color = live ? NSColor.systemGreen : reply ? purple : blue
            let width: CGFloat = live ? 7 : i == selected ? 16 : (reply ? 5 : 10) + 5 * near
            let height: CGFloat = live ? 7 : i == selected ? 4 : 2
            let mark = NSRect(x: track.midX - width / 2, y: y - height / 2, width: width, height: height)
            color.withAlphaComponent(i == selected || live ? 1 : 0.5 + 0.35 * near).setFill()
            NSBezierPath(roundedRect: mark, xRadius: height / 2, yRadius: height / 2).fill()
        }
    }
}
