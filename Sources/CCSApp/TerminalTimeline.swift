import AppKit
import CCSCore
import SwiftTerm

/// Milestones scroll the current terminal. Normal buffers have addressable
/// rows. Folded Codex owns its viewport and accepts wheel reports instead.
final class TerminalTimeline: NSView {
    struct Stop: Equatable {
        enum Kind { case prompt, reply, live }
        let row: Int?
        let kind: Kind
        let text: String
        let turn: Int
        var summary: String { String(text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
    }

    weak var source: LocalProcessTerminalView? {
        didSet { if oldValue !== source { reset() } }
    }
    var session: Session? {
        didSet {
            if oldValue?.key != session?.key { reset() }
            else if oldValue?.transcriptURL != session?.transcriptURL { refresh() }
        }
    }
    private var cachedStops = [Stop]()
    private var dirty = true
    private var cachedRevision: UInt64?
    private var pendingJump: CGFloat?
    var stops: [Stop] { stripVisible ? cachedStops : [] }
    private(set) var selected: Int?
    private let reader = TimelineHistory()
    var codexHome: URL?
    private var scrolling: Task<Void, Never>?
    private var destination: Destination?
    private var anchors = [String: Int]()
    private var tracking: NSTrackingArea?
    private var indexing: Task<Void, Never>?
    private var pointer: CGFloat?
    private var pendingReveal: (origin: NSPoint, work: DispatchWorkItem)?
    private var stripVisible: Bool { pointer != nil && pendingReveal == nil }
    var preview: String? {
        guard stripVisible, let selected, stops.indices.contains(selected) else { return nil }
        return stops[selected].summary
    }
    private var dragging = false
    private var columns = 0
    private var lastFeedback = 0.0
    private var pendingRefresh: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func place(in area: NSRect) {
        let overlay = area.divided(atDistance: min(336, area.width), from: .maxXEdge).slice
        if frame != overlay { reset(); frame = overlay }
    }

    // Only re-index while the strip is visible.
    func refresh() {
        dirty = true
        guard stripVisible, !isHiddenOrHasHiddenAncestor, window != nil, pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRefresh = nil
            if !self.isHiddenOrHasHiddenAncestor, self.stripVisible { self.loadStops() }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    override var isFlipped: Bool { true }
    // Approaching the edge reveals the marks, but clicks outside the bar
    // still reach the native scroller, the divider or the underlying text.
    private var hoverArea: NSRect {
        NSRect(x: bounds.maxX - 54, y: 36, width: 50, height: max(0, bounds.height - 46))
    }
    private var strip: NSRect {
        NSRect(x: bounds.maxX - 42, y: hoverArea.minY, width: 28, height: hoverArea.height)
    }
    private var track: NSRect { strip.insetBy(dx: 3, dy: 0) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: hoverArea, options: [.activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard stripVisible, strip.contains(local) else { return nil }
        return source?.hitTest(point) is NSScroller ? nil : self
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { reset() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewWillStartLiveResize() {
        hide()
        super.viewWillStartLiveResize()
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { if !dragging { dismissStrip() } }
    override func scrollWheel(with event: NSEvent) {
        cancelScroll()
        source?.scrollWheel(with: event)
    }

    func hide() {
        cancelScroll()
        dismissStrip()
    }

    func cancelScroll() {
        scrolling?.cancel()
        scrolling = nil
        destination = nil
        pendingJump = nil
    }

    private func reset() {
        hide()
        cachedStops.removeAll()
        anchors.removeAll()
        dirty = true
    }

    // Moving away after a click must not interrupt a provider-owned jump.
    private func dismissStrip() {
        guard pointer != nil || indexing != nil else { return }
        pendingReveal?.work.cancel()
        pendingReveal = nil
        pendingRefresh?.cancel()
        pendingRefresh = nil
        if indexing != nil && pendingJump == nil {
            dirty = true
            indexing?.cancel()
            indexing = nil
        }
        pointer = nil
        dragging = false
        selected = nil
        needsDisplay = true
    }

    func pointerMoved(to windowPoint: NSPoint) {
        guard !dragging else { return }
        let point = convert(windowPoint, from: nil)
        guard !inLiveResize, hoverArea.contains(point), source != nil, track.height > 76 else { dismissStrip(); return }
        let entering = pointer == nil
        pointer = point.y
        if (entering || pendingReveal != nil) && point.x >= track.midX - 6 {
            pendingReveal?.work.cancel()
            reveal()
        } else if entering {
            // Briefly defer only the approach from inside the text area.
            let work = DispatchWorkItem { [weak self] in self?.reveal() }
            pendingReveal = (point, work)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(24), execute: work)
        } else if let pendingReveal {
            // Vertical movement signals a scrub, even before the hover delay.
            let dy = abs(point.y - pendingReveal.origin.y)
            if dy >= 5 && dy > abs(point.x - pendingReveal.origin.x) {
                pendingReveal.work.cancel()
                reveal()
            }
        } else {
            selectNearest()
        }
    }

    private func reveal() {
        pendingReveal = nil
        guard pointer != nil, !inLiveResize, !isHiddenOrHasHiddenAncestor,
              NSEvent.pressedMouseButtons == 0 else { dismissStrip(); return }
        // The parser can finish before AppKit delivers a range change.
        if dirty || cachedRevision != source?.terminalOutputRevision {
            cachedStops.removeAll()
            anchors.removeAll()
            loadStops()
        }
        selectNearest()
    }

    private func loadStops() {
        guard let source else { return }
        guard indexing == nil else { dirty = true; return }
        dirty = false
        let revision = source.terminalOutputRevision
        indexing = Task { [weak self, weak source, session, reader, codexHome] in
            guard let source, let input = source.terminalInputStateSnapshot() else {
                if !Task.isCancelled { self?.indexing = nil; self?.dirty = true }
                return
            }
            let marks: [Stop]
            let anchors: [String: Int]
            if input.isAlternateBuffer, input.mouseMode != .off, source.allowMouseReporting {
                let saved = await reader.messages(for: session, codexHome: codexHome)
                (marks, anchors) = await Self.milestones(saved)
            } else {
                marks = await Self.read(source)
                anchors = [:]
            }
            guard !Task.isCancelled, let self else { return }
            self.indexing = nil
            guard let current = source.terminalInputStateSnapshot(),
                  current.dimensions == input.dimensions, current.isAlternateBuffer == input.isAlternateBuffer else {
                self.refresh()
                return
            }
            self.columns = current.dimensions.cols
            self.cachedRevision = revision
            self.cachedStops = marks
            self.anchors = anchors
            if self.stripVisible { self.selectNearest() }
            if let fraction = self.pendingJump {
                self.pendingJump = nil
                guard source.window?.firstResponder === source else { return }
                if !marks.isEmpty { self.jump(to: Int((fraction * CGFloat(marks.count - 1)).rounded())) }
                else if source.canScroll { source.scroll(toPosition: Double(fraction)) }
            }
            if self.dirty { self.refresh() }
        }
    }

    private nonisolated static func milestones(_ messages: [TimelineHistory.Message]) async -> ([Stop], [String: Int]) {
        guard let last = messages.last else { return ([], [:]) }
        var result = [Stop]()
        var anchors = [String: Int]()
        for message in messages {
            if Task.isCancelled { return ([], [:]) }
            let key = anchor(message.firstLine)
            if !key.isEmpty { anchors[key] = result.count }
            result.append(Stop(row: nil, kind: message.prompt ? .prompt : .reply, text: message.text, turn: message.turn))
        }
        result.append(Stop(row: nil, kind: .live, text: "Jump to latest", turn: last.turn))
        return (result, anchors)
    }

    // Take small snapshots off the UI thread, releasing the terminal lock
    // between batches so an active session can continue rendering.
    private nonisolated static func read(_ source: LocalProcessTerminalView) async -> [Stop] {
        guard let info = source.terminalContentSnapshot(region: .rows(0..<0)), info.bufferKind == .normal else { return [] }
        let markers: Set<String> = ["›", "❯", "•", "●"]
        var stops = [Stop]()
        var turn = 0
        let end = info.liveTopRow + info.dimensions.rows
        for start in stride(from: info.capturedRange.lowerBound, to: end, by: 64) {
            guard !Task.isCancelled,
                  let batch = source.normalRowsText(start..<min(end, start + 64), startingWith: markers,
                                                    dimensions: info.dimensions) else { return [] }
            for row in batch {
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
        return stops
    }

    private func position(_ index: Int) -> CGFloat {
        track.minY + 12 + (track.height - 28) * CGFloat(index) / CGFloat(max(1, stops.count - 1))
    }

    private var stripFraction: CGFloat {
        min(1, max(0, ((pointer ?? 0) - position(0)) / max(1, track.height - 28)))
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
        if !hoverArea.contains(convert(event.locationInWindow, from: nil)) { dismissStrip() }
    }

    private func jump(with event: NSEvent, force: Bool) {
        let previous = selected
        pointer = convert(event.locationInWindow, from: nil).y
        selectNearest()
        guard let selected else {
            if indexing != nil { pendingJump = stripFraction; return }
            if source?.canScroll == true { source?.scroll(toPosition: Double(stripFraction)) }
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
        guard cachedStops.indices.contains(index), let source,
              let info = source.terminalContentSnapshot(region: .rows(0..<0)) else { return }
        let stop = cachedStops[index]
        if info.bufferKind == .alt {
            guard stop.row == nil else { refresh(); return }
            scrollConversation(to: Destination(index: index, live: stop.kind == .live), in: source, size: info.dimensions)
            return
        }
        cancelScroll()
        if stop.kind == .live {
            source.scroll(toPosition: 1)
        } else if let row = stop.row, info.dimensions.cols == columns, row >= info.capturedRange.lowerBound {
            source.scrollTo(row: max(0, row - info.capturedRange.lowerBound - 1))
        } else {
            // Eviction or reflow invalidated the row between hover and click.
            source.scroll(toPosition: Double(stripFraction))
            refresh()
        }
    }

    // Match the beginning of a rendered line even when Markdown is styled
    // or the rest of the message wraps. Keep the work per frame bounded.
    private nonisolated static func anchor(_ text: String) -> String {
        String(text.prefix(120).filter { $0.isLetter || $0.isNumber }.prefix(24)).lowercased()
    }

    private struct Destination: Equatable {
        let index: Int
        let live: Bool
    }

    /// The folded view has no addressable scrollback. Estimate distance from
    /// the spacing of visible messages, then correct from the next viewport.
    private struct Seek {
        var up: Bool
        var limit = 256
        var lastCount = 0

        mutating func next(_ target: Destination, lines: [String], anchors: [String: Int]) -> Int? {
            let visible = lines.enumerated().compactMap { row, text in
                anchors[TerminalTimeline.anchor(text)].map { (row: row, index: $0) }
            }
            guard let nearest = visible.min(by: { abs($0.index - target.index) < abs($1.index - target.index) }) else {
                // In a long answer, keep most of the viewport in common so
                // the next prompt cannot be skipped.
                lastCount = min(limit, target.live ? 256 : max(1, lines.count / 2))
                return lastCount
            }
            let distance = target.index - nearest.index
            if distance == 0 { return nil }
            if lastCount > 0 && (distance < 0) != up {
                // A long block or a custom wheel speed can take us too far.
                // Bisect the crossing instead of oscillating past the target.
                if lastCount == 1 { return nil }
                limit = lastCount / 2
            }
            up = distance < 0
            var spacing = 3
            if let first = visible.first, let last = visible.last, last.index > first.index {
                let rows = Double(last.row - first.row) / Double(last.index - first.index)
                spacing = min(16, max(1, Int(rows.rounded())))
            }
            lastCount = min(limit, abs(distance) * spacing + max(1, lines.count / (target.live ? 1 : 4)))
            return lastCount
        }
    }

    private func scrollConversation(to target: Destination, in source: LocalProcessTerminalView, size: TerminalDimensions) {
        destination = target
        // Dragging updates the destination. Never queue a burst for each
        // intermediate mark while the provider still draws the previous one.
        guard scrolling == nil else { return }
        let pid = source.process.shellPid
        let anchors = self.anchors
        scrolling = Task { [weak self, weak source] in
            defer {
                if !Task.isCancelled {
                    self?.scrolling = nil
                    self?.destination = nil
                }
            }
            var last: Destination?
            var seek = Seek(up: true)
            var previous = [String]()
            var sent = ContinuousClock.now
            var deadline = sent
            while !Task.isCancelled, let self, let source, self.source === source,
                  let target = self.destination, source.window?.firstResponder === source,
                  !source.isHiddenOrHasHiddenAncestor, source.process.running, source.process.shellPid == pid,
                  source.allowMouseReporting, let input = source.terminalInputStateSnapshot(),
                  input.isAlternateBuffer, input.mouseMode != .off, input.dimensions == size {
                if last != target {
                    seek = Seek(up: !target.live)
                    last = target
                    previous = []
                    deadline = .now + .seconds(1)
                }
                guard ContinuousClock.now < deadline else { return }
                let lines = source.visibleRowsText(0..<size.rows)
                if lines == previous {
                    guard sent.duration(to: .now) < .milliseconds(150) else { return }
                    try? await Task.sleep(for: .milliseconds(8))
                    continue
                }
                guard let count = seek.next(target, lines: lines, anchors: anchors) else { return }
                source.sendWheelEvents(up: seek.up, count: count, col: size.cols / 2, row: size.rows / 3)
                previous = lines
                sent = .now
                // Large bursts can span more than one provider redraw.
                try? await Task.sleep(for: .milliseconds(12 + count / 10))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard stripVisible, let pointer else { return }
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
            let y = max(strip.minY, min(bounds.height - height - 6, position(selected) - height / 2))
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
        let step = max(1, Int(ceil(CGFloat(stops.count - 1) * 3 / max(1, track.height - 28)))) | 1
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
