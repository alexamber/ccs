import AppKit
import Darwin
import CCSCore
import SwiftTerm

extension NSColor {
    convenience init?(terminalHex: String?) {
        guard let hex = terminalHex, hex.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy(\.isHexDigit), let rgb = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var terminalHex: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        return "#" + channels.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}

/// Owns one PTY independently of which report window currently displays it.
/// SwiftTerm handles rendering, input methods, job control, resizing and reaping.
final class ReportEmbeddedTerminal: NSView, TerminalViewDelegate {
    // SwiftTerm owns the highlighted cells. Read exactly the active responder
    // before showing the palette, without using AX or altering the clipboard.
    static func selectedText(in window: NSWindow?) -> String? {
        guard let view = window?.firstResponder as? TerminalView, view.window === window,
              !view.isHiddenOrHasHiddenAncestor, let text = view.getSelection(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    final class SessionView: LocalProcessTerminalView {
        private enum PrimaryGesture {
            case forwarding, pending(NSEvent), selecting
        }
        private var primaryGesture = PrimaryGesture.forwarding

        // A Space transition can briefly delay drawable acquisition. Keep
        // the same renderer and let SwiftTerm wait off the input path. Never
        // allocate a GPU surface for a restored session until it is visible.
        private var attemptedMetal = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            primaryGesture = .forwarding
            guard window != nil, !attemptedMetal else { return }
            attemptedMetal = true
            guard ProcessInfo.processInfo.environment["CCS_DISABLE_METAL"] != "1" else { return }
            // SwiftTerm stays on Core Graphics when Metal is unavailable.
            try? setUseMetal(true)
        }

        // A committed GPU command may still own the drawable at shutdown.
        // SwiftTerm asks us to retry after it completes. Never block AppKit.
        func closeRenderer() {
            guard !updateUiClosed() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.closeRenderer() }
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            (terminalDelegate as? ReportEmbeddedTerminal)?.timeline.cancelScroll()
            if let window, window.firstResponder !== self { window.makeFirstResponder(self) }
            // Folded Codex requests mouse reports. Hold an ordinary press until
            // we can distinguish an app click from a native text selection.
            if event.clickCount == 1, allowMouseReporting,
               event.modifierFlags.intersection([.shift, .control, .option, .command, .function]).isEmpty,
               let input = terminalInputStateSnapshot(), input.mouseMode != .off {
                if selectionActive { selectNone() }
                primaryGesture = .pending(event)
            } else {
                primaryGesture = .forwarding
                super.mouseDown(with: event)
            }
        }

        override func mouseDragged(with event: NSEvent) { continueGesture(with: event) }
        override func mouseUp(with event: NSEvent) { continueGesture(with: event) }

        private func continueGesture(with event: NSEvent) {
            let released = event.type == .leftMouseUp
            let reporting = allowMouseReporting
            defer {
                if allowMouseReporting != reporting { allowMouseReporting = reporting }
                if released { primaryGesture = .forwarding }
            }
            switch primaryGesture {
            case .pending(let press):
                let start = press.locationInWindow, end = event.locationInWindow
                if hypot(end.x - start.x, end.y - start.y) >= 3 {
                    primaryGesture = .selecting
                    allowMouseReporting = false
                } else if !released { return }
                super.mouseDown(with: press)
            case .selecting:
                // Scope the override to this event. Wheels still reach the app
                // and a lost mouse-up cannot leave reporting disabled.
                allowMouseReporting = false
            case .forwarding: break
            }
            if released { super.mouseUp(with: event) }
            else { super.mouseDragged(with: event) }
        }

        override func paste(_ sender: Any) {
            let board = NSPasteboard.general
            guard board.availableType(from: [.fileURL]) != nil else {
                super.paste(sender)
                return
            }
            guard let pane = terminalDelegate as? ReportEmbeddedTerminal,
                  pane.pasteFiles(from: board) else { NSSound.beep(); return }
        }

        override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
            super.processTerminated(source, exitCode: exitCode)
            guard let owner = terminalDelegate as? ReportEmbeddedTerminal, owner.terminal === self else { return }
            closeRenderer()
            owner.onExit?(exitCode ?? -1)
        }
    }

    var onNotification: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?
    private(set) var terminal: LocalProcessTerminalView?
    private var stopCallbacks: [() -> Void]?

    private(set) var browsingDirectory: URL?
    var onBrowsingDirectoryChange: (() -> Void)?
    private var directoryRequest: Operation?
    private(set) var tty: String?
    private let transcript = TerminalTranscriptOverlay()
    var hasDraft: Bool { transcript.hasDraft }
    // A close shortcut can arrive before the first keystroke has echoed.
    var mayHaveDraft: Bool { hasDraft || transcript.hasRecentInput }
    var onDraftChange: (() -> Void)? {
        get { transcript.onDraftChange }
        set { transcript.onDraftChange = newValue }
    }
    private var readingScrollback = false
    private var liveEdge: (top: Int, base: Int)?
    private var positioning = false
    let timeline = TerminalTimeline()
    private(set) var terminalArea = NSRect.zero
    var promptStyle: TerminalPromptStyle = .uni {
        didSet {
            guard oldValue != promptStyle else { return }
            transcript.prompt.style = promptStyle
            // An idle PTY may send no more output after a preference change.
            if terminal != nil { transcript.refresh() }
        }
    }
    private var zoom: CGFloat = 1
    static let defaultBackground = NSColor(srgbRed: 35 / 255, green: 35 / 255, blue: 35 / 255, alpha: 1)

    var backgroundColor: NSColor? {
        didSet {
            if let terminal, backgroundColor != oldValue { applyColors(to: terminal) }
        }
    }
    private var appliedBackground: NSColor?

    func setZoom(_ factor: CGFloat) {
        zoom = factor
        needsLayout = true
        let size = 14 * factor
        if let terminal, terminal.font.pointSize != size {
            terminal.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let terminal { applyColors(to: terminal) }
    }

    private func applyColors(to view: LocalProcessTerminalView) {
        let background = backgroundColor?.usingColorSpace(.sRGB) ?? Self.defaultBackground
        guard appliedBackground != background else { return }
        appliedBackground = background
        let dark = TerminalTranscriptRole.isDark(background)
        layer?.backgroundColor = background.cgColor
        // ANSI order is black, red, green, yellow, blue, magenta, cyan, white, then bright variants.
        let palette = dark
            ? [0x202020, 0xff747f, 0x6dda93, 0xffc15e, 0x78aaff, 0xca95ff, 0x53d9e3, 0xb4c9f3,
               0x94a7d6, 0xffa4aa, 0xa5f2b1, 0xffdf8a, 0xa6c8ff, 0xedbaff, 0x9df6ef, 0xfff5db]
            : [0x152740, 0xab1839, 0x08713a, 0x845400, 0x174eb6, 0x84319b, 0x006e81, 0xb9ccea,
               0x536a94, 0xc82e4f, 0x087f49, 0x986000, 0x285cd2, 0x9629b1, 0x007e89, 0xf5eddb]
        func color(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        // Most conversational prose uses the terminal default. Keep ink, secondary
        // text, links and the input caret distinguishable even in a mostly plain TUI.
        view.nativeForegroundColor = color(dark ? 0xf5e7c9 : 0x193458)
        view.nativeBackgroundColor = background
        view.caretColor = color(dark ? 0xffbd66 : 0x9e4513)
        view.linkColor = color(dark ? 0x61dcd9 : 0x006677)
        view.selectedTextBackgroundColor = color(dark ? 0x484848 : 0xd6e0fd)
        view.linkHighlightMode = .always
        view.minimumContrastRatio = 4.5
        // Installing the palette also invalidates SwiftTerm's cached glyph colors.
        view.installColors(palette.map {
            SwiftTerm.Color(red8: UInt16(($0 >> 16) & 255), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255))
        })
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.updateColorScheme(dark ? .dark : .light)
        transcript.appearanceChanged()
        timeline.appearance = view.appearance
    }

    func start(command: String, directory: String, environment: [String: String]) throws {
        guard terminal == nil, stopCallbacks == nil else { throw CCSError.message("This terminal already has a session.") }
        var isDirectory: ObjCBool = false
        guard directory.hasPrefix("/"), !directory.utf8.contains(0),
              FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue, access(directory, X_OK) == 0 else {
            throw CCSError.message("Cannot open the session folder at \(directory).")
        }
        guard !command.isEmpty, !command.utf8.contains(0) else { throw CCSError.message("Invalid session command.") }
        var env = environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env.removeValue(forKey: "NO_COLOR")
        env["CLICOLOR"] = "1"
        env["FORCE_COLOR"] = "3"
        env["TERM_PROGRAM"] = "CCS"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["PWD"] = directory

        wantsLayer = true
        let startArea = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 640, height: 400) : bounds
        let view = SessionView(frame: gridArea(in: startArea))
        view.font = .monospacedSystemFont(ofSize: 14 * zoom, weight: .regular)
        view.changeScrollback(1_500)
        appliedBackground = nil
        applyColors(to: view)
        // Delegate terminal output ourselves so OSC clipboard reads and writes
        // use SwiftTerm’s deny defaults. Explicit Copy and Paste remain native.
        view.terminalDelegate = self
        view.notifyUpdateChanges = true
        view.setAccessibilityLabel("Session terminal")
        // SwiftTerm's child chdir is best effort. Require the directory before
        // running a provider, even if it vanished after the check above.
        let script = "builtin cd -- \"$1\" || exit 1\nshift\n" + command
        try view.process.startProcessChecked(executable: "/bin/zsh", args: ["-f", "-c", script, "ccs", directory],
                                             environment: env.map { "\($0.key)=\($0.value)" },
                                             currentDirectory: directory).get()
        if case .success(let descriptor?) = view.process.duplicatePrimaryDescriptor() {
            if let path = ptsname(descriptor) { tty = String(cString: path) }
            close(descriptor)
        }
        terminal = view
        registerForDraggedTypes([.fileURL])
        observeOutput()
        readingScrollback = false
        liveEdge = nil
        clipsToBounds = true
        addSubview(view)
        transcript.displaySnapshot = { [weak self] height in self?.displaySnapshot(lineHeight: height) }
        transcript.source = view
        addSubview(transcript)
        addSubview(transcript.prompt)
        timeline.source = view
        addSubview(timeline)
        transcript.scheduleRefresh()
        needsLayout = true
    }

    // A redraw can replace the whole inline composer without a rangeChanged
    // callback. Coalesce parsed output on the way to AppKit. Never inspect
    // the grid or wait for the UI from SwiftTerm's parser thread.
    func observeOutput(_ onBatch: (@Sendable () -> Void)? = nil) {
        let output = DispatchSource.makeUserDataAddSource(queue: .main)
        output.setEventHandler { [weak self] in
            guard let self else { return }
            self.transcript.outputChanged()
            if self.window != nil { self.timeline.refresh() }
        }
        output.activate()
        terminal?.setProcessOutputHandler {
            onBatch?()
            output.add(data: 1)
        }
    }

    // Reserve room on the left for prompts without a spacer before the
    // cursor. Keep this inset independent of the style and the PTY output.
    private func gridArea(in area: NSRect) -> NSRect {
        let inset = min((8 * zoom).rounded(), floor(area.width / 4))
        return area.divided(atDistance: inset, from: .minXEdge).remainder
    }

    override func layout() {
        super.layout()
        guard !bounds.isEmpty else { return }
        timeline.place(in: bounds)
        let area = gridArea(in: bounds)
        guard terminalArea != area || terminal?.frame.size != area.size else { return }
        terminalArea = area
        if terminal?.frame != area { terminal?.frame = area }
        transcript.frame = area
        transcript.scheduleRefresh()
    }

    // Inline composers can shrink without compacting the live PTY grid.
    // Include the preceding scrollback in the viewport before positioning
    // the grid. Only a short conversation can run out of history to show.
    private func displaySnapshot(lineHeight: CGFloat) -> TerminalContentSnapshot? {
        guard let terminal else { return nil }
        if readingScrollback { return terminal.terminalContentSnapshot(region: .viewport) }
        guard let live = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return nil }
        let used = live.inputState.mouseMode == .off ? TerminalTranscriptOverlay.promptRowCount(live) : nil
        let empty = live.rows.count - (used ?? live.rows.count)
        var preceding = 0
        if empty > 0 || liveEdge != nil {
            // A zero-row snapshot supplies the oldest retained absolute row
            // even after the scrollback buffer has wrapped.
            guard let info = terminal.terminalContentSnapshot(region: .rows(0..<0)) else { return nil }
            let oldest = info.capturedRange.lowerBound
            let available = max(0, info.liveTopRow - oldest)
            preceding = min(available, empty)
            positioning = true
            terminal.scrollTo(row: available - preceding, notifyAccessibility: false)
            positioning = false
            liveEdge = preceding > 0 ? (info.liveTopRow - preceding, info.liveTopRow) : nil
        }
        let height = used.map { CGFloat($0 + preceding) * lineHeight }
        positionGrid(contentHeight: height)
        return preceding == 0 ? live : terminal.terminalContentSnapshot(region: .viewport)
    }

    private func positionGrid(contentHeight: CGFloat?) {
        guard let terminal, !terminalArea.isEmpty else { return }
        let slack = max(0, terminalArea.height - (contentHeight ?? terminalArea.height))
        let origin = NSPoint(x: terminalArea.minX, y: terminalArea.minY - slack)
        guard terminal.frame.origin != origin else { return }
        terminal.setFrameOrigin(origin)
        transcript.setFrameOrigin(origin)
    }

    func focus() {
        guard !isHiddenOrHasHiddenAncestor, let terminal, let window, window.firstResponder !== terminal else { return }
        window.makeFirstResponder(terminal)
    }

    var atPromptEdge: Bool {
        liveEdge != nil && !readingScrollback
    }

    private var editedPrompt = false

    var recoverableDraft: String? {
        guard editedPrompt, hasDraft, let terminal, !terminal.hasMarkedText(),
              let live = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return nil }
        return TerminalTranscriptOverlay.recoverableLine(live)
    }

    func prepareForInput(_ event: NSEvent) -> Bool {
        guard let terminal, terminal.window?.firstResponder === terminal else { return false }
        timeline.cancelScroll()
        guard !event.modifierFlags.contains(.function),
              !event.modifierFlags.contains(.command) || event.charactersIgnoringModifiers == "v",
              event.characters?.isEmpty == false else { return false }
        editedPrompt = ![36, 76, 53].contains(event.keyCode) && !event.modifierFlags.contains(.control)
        returnToInput(terminal)
        return true
    }

    private func returnToInput(_ terminal: LocalProcessTerminalView) {
        // SwiftTerm already follows the caret. Only force a jump for a
        // user browsing scrollback. Both scroll getters lock the parser.
        if readingScrollback {
            readingScrollback = false
            terminal.scroll(toPosition: 1)
        }
        transcript.noteInput()
    }

    // Finder advertises a display name as plain text alongside the actual file URL.
    // Read only explicit local URLs. Never interpret ordinary clipboard text as a file.
    static func filePaths(from board: NSPasteboard) -> String? {
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        var paths = [String]()
        for item in items {
            guard let value = item.string(forType: .fileURL),
                  let url = URL(string: value), url.isFileURL,
                  (url.host ?? "").isEmpty || url.host == "localhost" else { return nil }
            let path = url.path
            // A control character must never turn a drop into a keystroke or Return.
            guard path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil,
                  path.rangeOfCharacter(from: .newlines) == nil else { return nil }
            let simple = path.allSatisfy { $0.isLetter || $0.isNumber || "/-_.+".contains($0) }
            paths.append(simple ? path : shellQuote(path))
        }
        return paths.joined(separator: " ")
    }

    @discardableResult
    func pasteFiles(from board: NSPasteboard) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, let terminal, let window, window.attachedSheet == nil,
              let paths = Self.filePaths(from: board) else { return false }
        focus()
        guard window.firstResponder === terminal else { return false }
        returnToInput(terminal)
        // Send in the same queue as keystrokes. The clipboard delegate's deferred
        // delivery could otherwise let the next keystroke overtake a drop.
        let bracketed = terminal.terminalInputStateSnapshot()?.bracketedPasteMode == true
        terminal.send(txt: bracketed ? "\u{1b}[200~" + paths + "\u{1b}[201~" : paths)
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard terminal != nil, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        draggingEntered(sender) == .copy && pasteFiles(from: sender.draggingPasteboard)
    }

    func stop(completion: (() -> Void)? = nil) {
        if stopCallbacks != nil {
            if let completion { stopCallbacks?.append(completion) }
            return
        }
        guard let terminal, let process = terminal.process else { completion?(); return }
        stopCallbacks = completion.map { [$0] } ?? []
        transcript.source = nil
        transcript.removeFromSuperview()
        transcript.prompt.removeFromSuperview()
        timeline.removeFromSuperview()
        timeline.source = nil
        directoryRequest?.cancel()
        directoryRequest = nil
        browsingDirectory = nil
        terminal.setProcessOutputHandler(nil)
        terminal.terminalDelegate = nil
        terminal.terminate()
        terminal.removeFromSuperview()
        (terminal as? SessionView)?.closeRenderer()
        self.terminal = nil
        // AppKit can retain the view after removal. Don't rely on deinit for
        // shutdown. Signal only our PTY's foreground job, never a cached PID.
        func check(_ attempt: Int) {
            guard process.running else {
                let callbacks = stopCallbacks
                stopCallbacks = nil
                callbacks?.forEach { $0() }
                return
            }
            if attempt == 14, case .success(let fd?) = process.duplicatePrimaryDescriptor() {
                defer { close(fd) }
                _ = ioctl(fd, TIOCSIG, SIGKILL)
            }
            // AppKit runs a modal loop during deferred termination. A quit
            // initiated by a main-queue callback can block that queue.
            // A timeout cannot release the session key while its client is
            // alive. Poll slowly after the grace period. Quit has its own cap.
            let delay = attempt < 30 ? 0.05 : 0.5
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                RunLoop.main.perform(inModes: [.default, .modalPanel]) { check(attempt + 1) }
            }
        }
        check(0)
    }

    /// Only a plain Return at the active provider prompt can consume comments.
    /// SwiftTerm handles the original key, including its keyboard protocol.
    @discardableResult
    func attachNotes(_ notes: ReviewNotes, for event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.isARepeat, [36, 76].contains(event.keyCode), notes.count > 0,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let terminal, terminal.window?.firstResponder === terminal, !terminal.hasMarkedText(),
              let snapshot = terminal.terminalContentSnapshot(region: .viewport),
              snapshot.inputState.bracketedPasteMode,
              var index = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else { return false }
        while index > 0 && snapshot.rows[index].isWrapped { index -= 1 }
        let row = snapshot.rows[index]
        let line = row.text.drop(while: { $0 == " " })
        guard !row.isWrapped, line.first == "›" || line.first == "❯",
              let marker = row.cells.firstIndex(where: { !$0.isBlank && $0.text != " " }),
              row.absoluteRow != snapshot.cursorRow || snapshot.cursorColumn > marker,
              !line.dropFirst().drop(while: { $0 == " " }).hasPrefix("/") else { return false }
        notes.sendSelected { payload in
            terminal.send(txt: "\u{1b}[200~" + payload + "\u{1b}[201~")
            return true
        }
        return true
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        terminal?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
        timeline.refresh()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        terminal?.send(source: source, data: data)
    }

    func notification(source: TerminalView, title: String, body: String) {
        guard source === terminal else { return }
        let text = [title, body].map { cleanText(String($0.prefix(200))) }.filter { !$0.isEmpty }.joined(separator: " · ")
        if !text.isEmpty { onNotification?(String(text.prefix(240))) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    // OSC 7 may come from a command, remote host or even a printed file.
    // Only the kernel's directory for our own PTY child can become the root.
    nonisolated static func verifiedDirectory(_ value: String, pid: pid_t) -> URL? {
        guard pid > 0, value.utf8.count <= 4096 else { return nil }
        var reported: String
        if value.hasPrefix("/") {
            reported = value
        } else {
            guard let url = URLComponents(string: value), url.scheme?.lowercased() == "file",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.fragment == nil, url.query == nil else { return nil }
            let host = url.host?.lowercased() ?? ""
            let local = ProcessInfo.processInfo.hostName.lowercased()
            guard host.isEmpty || host == "localhost" || host == local ||
                  host + ".local" == local || host == local + ".local" else { return nil }
            reported = url.path
        }
        guard reported.hasPrefix("/"), reported.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        while reported.count > 1 && reported.hasSuffix("/") { reported.removeLast() }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path: String? = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            guard let end = bytes.firstIndex(of: 0) else { return nil }
            return String(bytes: bytes.prefix(end), encoding: .utf8)
        }
        guard let path, path.hasPrefix("/") else { return nil }
        let actual = URL(fileURLWithPath: path, isDirectory: true)
        return reported == path || reported == actual.standardizedFileURL.path ? actual : nil
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard source === terminal, let process = terminal?.process else { return }
        directoryRequest?.cancel()
        guard let directory, process.running else { return }
        let pid = process.shellPid
        let request = Operation()
        directoryRequest = request
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard !request.isCancelled, let url = Self.verifiedDirectory(directory, pid: pid) else { return }
            DispatchQueue.main.async {
                guard let self, self.directoryRequest === request, self.terminal?.process.shellPid == pid,
                      self.browsingDirectory != url else { return }
                self.browsingDirectory = url
                self.onBrowsingDirectoryChange?()
            }
        }
    }

    func scrolled(source: TerminalView, position: Double) {
        guard !positioning else { return }
        // A large wheel step, scroll bar drag or timeline jump may cross
        // the edge from history. Clamp it in this event, before the next
        // frame. Output and reflow invalidate the previous boundary.
        if let edge = liveEdge, let info = source.terminalContentSnapshot(region: .rows(0..<0)) {
            if info.liveTopRow == edge.base && info.bufferKind == .normal {
                let oldest = info.capturedRange.lowerBound
                let top = oldest + Int((position * Double(edge.base - oldest)).rounded())
                if top >= edge.top {
                    readingScrollback = false
                    if top > edge.top {
                        positioning = true
                        source.scrollTo(row: edge.top - oldest, notifyAccessibility: false)
                        positioning = false
                    }
                    transcript.scheduleRefresh()
                    return
                }
            } else if !readingScrollback {
                transcript.scheduleRefresh()
                return
            } else {
                liveEdge = nil
            }
        }
        // SwiftTerm reports zero both at the top and with no scrollback.
        let wasReading = readingScrollback
        readingScrollback = position < 1 && (position > 0 || source.canScroll)
        guard readingScrollback || wasReading else { return }
        // Keep the sub-row inset stable across wheel direction changes.
        // If output changed during manual scrolling, establish the new
        // visible edge before drawing a frame at the raw PTY bottom.
        if readingScrollback { transcript.viewportMoved() }
        else { transcript.refresh() }
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        transcript.outputChanged()
        timeline.refresh()
    }
}
