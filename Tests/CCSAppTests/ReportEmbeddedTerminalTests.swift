import AppKit
import XCTest
import CCSCore
@testable import CCSApp
@testable import SwiftTerm

final class ReportEmbeddedTerminalTests: XCTestCase {
    private func withEchoTerminal(_ body: (ReportEmbeddedTerminal, LocalProcessTerminalView) throws -> Void) throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        defer { pane.stop(); window.close() }
        try pane.start(command: "printf 'ready\\n'; exec /bin/cat", directory: "/tmp", environment: [:])
        let client = try XCTUnwrap(pane.terminal)
        pane.focus()
        XCTAssertTrue(eventually { client.visibleRowsText(0..<1).joined().contains("ready") })
        try body(pane, client)
    }

    func testDraftIgnoresHistoryAndPlaceholdersAndFollowsTheLiveCursor() throws {
        try withEchoTerminal { pane, client in
            let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
            pane.promptStyle = .plain
            var changes = [Bool]()
            pane.onDraftChange = { [weak pane] in changes.append(pane?.hasDraft == true) }
            func paint(_ text: String) {
                client.feed(text: "\u{1B}[?2004h\u{1B}[2J\u{1B}[H" + text)
                overlay.refresh()
            }
            paint("› Sent question\r\n• Answer\r\n› \u{1B}[2mAsk Codex\u{1B}[0m\u{1B}[3;3H")
            XCTAssertFalse(pane.hasDraft)
            paint("› 改")
            XCTAssertTrue(pane.hasDraft)
            paint("› 改 draft\u{1B}[1;3H")
            XCTAssertTrue(pane.hasDraft, "Home should keep a real draft")
            paint("› \u{1B}[2mAsk Codex\u{1B}[0m\u{1B}[1;3H")
            XCTAssertFalse(pane.hasDraft)
            paint("────────\r\n❯\r\n  next\r\n────────\u{1B}[3;7H")
            XCTAssertTrue(pane.hasDraft, "Claude draft with a blank first line")
            paint("────────\r\n❯ \u{1B}[90mTry this\u{1B}[0m\r\n────────\u{1B}[2;3H")
            XCTAssertFalse(pane.hasDraft)
            paint("› normal output\u{1B}[?2004l")
            XCTAssertFalse(pane.hasDraft)
            XCTAssertEqual(changes, [true, false, true, false])
        }
    }

    func testSwitchBeforeEchoKeepsDraftOnItsOwnSession() throws {
        try withEchoTerminal { pane, client in
            let item = ReportRunningSession(key: "codex:one", title: "Test", folder: "/tmp", provider: "codex", report: nil, terminal: pane)
            let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
            overlay.noteInput()
            XCTAssertTrue(pane.mayHaveDraft)
            pane.isHidden = true
            client.feed(text: "\u{1B}[?2004h\u{1B}[2J\u{1B}[H› finish this")
            XCTAssertTrue(eventually { item.hasDraft })
            pane.isHidden = false
            client.feed(text: "\u{1B}[2J\u{1B}[H› submitted\r\n• Working\r\n› ")
            overlay.refresh()
            XCTAssertFalse(item.hasDraft)
        }
    }

    func testInputOnlyRepaintsBlinkingCursorWhenHidden() {
        MainActor.assumeIsolated {
            let state = MetalRedrawState()
            let draws = Locked(0)
            state.configure { draws.withLock { $0 += 1 } }
            let blink = MetalCursorBlinkController(redrawState: state)
            defer { blink.shutdown() }
            _ = state.setCursorBlinkWanted(true)
            blink.apply(shouldBlink: true)
            blink.resetAfterInput()
            XCTAssertEqual(draws.withLock { $0 }, 0)
            state.toggleCursorBlink()
            blink.resetAfterInput()
            XCTAssertTrue(state.cursorBlinkOn)
            XCTAssertEqual(draws.withLock { $0 }, 1)
        }
    }

    func testInputDuringBlockedDrawableAcquisition() throws {
        try withEchoTerminal { pane, client in
            try XCTSkipUnless(client.isUsingMetalRenderer && client.isUsingRenderLoop)
            let owner = client.renderOwner
            let echoed = DispatchSemaphore(value: 0)
            pane.observeOutput { echoed.signal() }
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            client.withRenderLoopSuspended {
                XCTAssertTrue(owner.waitForMetalIdle())
                MainActor.assumeIsolated {
                    if let state = client.captureFrameViewState() { owner.mailbox.publish(state) }
                }
                DispatchQueue.global().async {
                    _ = owner.renderPublishedFrame { _ in
                        entered.signal()
                        _ = release.wait(timeout: .now() + 2)
                        return nil
                    }
                    done.signal()
                }
                defer {
                    release.signal()
                    XCTAssertEqual(done.wait(timeout: .now() + 1), .success)
                    // The first snapshot after the wait must include the key.
                    XCTAssertTrue(owner.inspection().rowTexts.joined().contains("x"))
                }
                guard entered.wait(timeout: .now() + 1) == .success else { return XCTFail("No drawable requested") }
                let start = CACurrentMediaTime()
                client.send(txt: "x")
                XCTAssertTrue(owner.hasMetalRenderer)
                XCTAssertEqual(echoed.wait(timeout: .now() + 0.4), .success)
                XCTAssertLessThan(CACurrentMediaTime() - start, 0.5)
            }
            XCTAssertTrue(eventually { client.visibleRowsText(0..<3).joined().contains("x") })
        }
    }

    func testFilePathsPreferFinderURLsAndPasteWithoutReturn() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func item(_ path: String) -> NSPasteboardItem {
            let item = NSPasteboardItem()
            let file = URL(fileURLWithPath: path)
            item.setString(file.lastPathComponent, forType: .string)
            item.setString(file.absoluteString, forType: .fileURL)
            return item
        }
        XCTAssertTrue(board.writeObjects([item("/tmp/movie.mp4"), item("/tmp/it's 100%.txt")]))
        let expected = "/tmp/movie.mp4 '/tmp/it'\\''s 100%.txt'"
        XCTAssertEqual(ReportEmbeddedTerminal.filePaths(from: board), expected)
        try withEchoTerminal { pane, client in
            XCTAssertTrue(pane.registeredDraggedTypes.contains(.fileURL))
            XCTAssertTrue(pane.pasteFiles(from: board))
            client.send(txt: "!")
            XCTAssertTrue(eventually { client.visibleRowsText(1..<2).joined().contains(expected + "!") }, String(describing: client.visibleRowsText(0..<4)))
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item("/tmp/unsafe\nname")]))
        XCTAssertNil(ReportEmbeddedTerminal.filePaths(from: board))
        board.clearContents()
        board.setString("movie.mp4", forType: .string)
        XCTAssertNil(ReportEmbeddedTerminal.filePaths(from: board))
    }

    func testTerminalPreferencesUpdateLiveSessionsAndResetToCharcoal() throws {
        _ = NSApplication.shared
        let settings = Preferences(settings: Settings(), engine: Engine(environment: { [:] }))
        let store = ReportSessionStore()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { store.stopAll(); window.close(); try? FileManager.default.removeItem(at: file) }
        settings.onSave = { [weak settings] value in
            try value.save(to: file)
            store.backgroundColor = NSColor(terminalHex: Settings.load(from: file).terminalBackground)
            store.promptStyle = Settings.load(from: file).terminalPrompt
            settings?.apply(value)
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        settings.select(.sessions)
        let content = try XCTUnwrap(settings.window.contentView)
        let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let normalSize = content.frame.size
        settings.window.setContentSize(NSSize(width: 480, height: 240))
        content.layoutSubtreeIfNeeded()
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, scroll.contentSize.height)
        let controls = views(document)
        let transcript = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first { $0.label(forSegment: 0) == "Fold commands" })
        transcript.scrollToVisible(transcript.bounds)
        XCTAssertTrue(transcript.visibleRect.intersects(transcript.bounds))
        let help = try XCTUnwrap(views(content).compactMap { $0 as? NSButton }.first { $0.title == "Help" })
        XCTAssertTrue(help.visibleRect.intersects(help.bounds))
        settings.window.setContentSize(normalSize)
        content.layoutSubtreeIfNeeded()
        let well = try XCTUnwrap(controls.compactMap { $0 as? NSColorWell }.first)
        let reset = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "Reset" })
        let item = ReportRunningSession(key: "codex:colors", title: "Colors", folder: "/tmp", provider: "codex", report: nil)
        window.contentView = item.terminal
        window.orderFrontRegardless()
        XCTAssertTrue(store.reserve(item.key))
        try store.start(item, command: """
            print -r -- '› Review the session switcher'
            print -r -- '• I’ll check the current implementation.'
            print -r -- '▸ Read workspace notes'
            printf '\\033[2m▸ Dim tool result\\033[0m\\n'
            exec /bin/cat
            """, environment: [:])
        let view = try XCTUnwrap(item.terminal.terminal)
        let pid = view.process.shellPid
        XCTAssertEqual(view.nativeBackgroundColor.terminalHex, "#232323")
        let styles = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == "Internal terminal prompt" })
        let preview = try XCTUnwrap(controls.compactMap { $0 as? TerminalPromptMarker }.first)
        let marker = try XCTUnwrap(item.terminal.subviews.compactMap { $0 as? TerminalPromptMarker }.first)
        XCTAssertTrue(eventually { view.visibleRowsText(0..<5).joined().contains("Dim tool result") })
        view.feed(text: "\u{1b}[?2004h\u{1b}[6;1H\u{1b}[48;5;235m› first line\u{1b}[7;1H  second line\u{1b}[0m")
        XCTAssertEqual(Settings().terminalPrompt, .uni)
        for style in [TerminalPromptStyle.plain, .colors, .uni] {
            styles.selectedSegment = try XCTUnwrap(TerminalPromptStyle.allCases.firstIndex(of: style))
            XCTAssertTrue(styles.sendAction(styles.action!, to: styles.target))
            XCTAssertEqual(item.terminal.promptStyle, style)
            XCTAssertEqual(Settings.load(from: file).terminalPrompt, style)
            XCTAssertEqual(preview.style, style)
            XCTAssertEqual(preview.isHidden, style == .plain)
            XCTAssertEqual(marker.style, style)
            XCTAssertEqual(marker.isHidden, style == .plain)
        }
        settings.window.orderFrontRegardless()
        defer { settings.window.close() }
        well.activate(true)
        let panel = NSColorPanel.shared
        defer { panel.close() }
        let footer = try XCTUnwrap(panel.accessoryView)
        let done = try XCTUnwrap(footer.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Done" })
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        panel.color = try XCTUnwrap(NSColor(terminalHex: "#313131"))
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_COLOR_PANEL_CAPTURE"] {
            captureWindow(panel, to: path)
        }
        done.performClick(nil)
        XCTAssertTrue(eventually { !panel.isVisible })
        XCTAssertEqual(Settings.load(from: file).terminalBackground, "#313131")
        XCTAssertEqual(view.nativeBackgroundColor.terminalHex, "#313131")
        for hex in ["#202020", "#FFF4E2", "#182132"] {
            well.color = try XCTUnwrap(NSColor(terminalHex: hex))
            XCTAssertTrue(well.sendAction(well.action, to: well.target))
            XCTAssertEqual(view.nativeBackgroundColor.terminalHex, hex)
            XCTAssertEqual(view.nativeForegroundColor.terminalHex, hex == "#FFF4E2" ? "#193458" : "#F5E7C9")
        }
        let next = ReportRunningSession(key: "codex:next", title: "Next", folder: "/tmp", provider: "codex", report: nil)
        XCTAssertTrue(store.reserve(next.key))
        try store.start(next, command: "exec /bin/cat", environment: [:])
        XCTAssertEqual(next.terminal.terminal?.nativeBackgroundColor.terminalHex, "#182132")
        XCTAssertEqual(next.terminal.promptStyle, .uni)
        reset.performClick(nil)
        XCTAssertEqual(view.nativeBackgroundColor.terminalHex, "#232323")
        window.appearance = NSAppearance(named: .aqua)
        XCTAssertTrue(eventually { view.nativeBackgroundColor.terminalHex == "#232323" })
        XCTAssertNil(Settings.load(from: file).terminalBackground)
        XCTAssertEqual(view.process.shellPid, pid)
        XCTAssertNil(NSColor(terminalHex: "#GGGGGG"))
    }

    func testLivePromptTracksLastStatusRowAcrossResize() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFrontRegardless()
        defer { pane.stop(); window.close() }
        try pane.start(command: """
            read -r reply
            printf '\\033[?2004lNormal output'
            exec /bin/cat
            """, directory: "/tmp", environment: [:])
        let view = try XCTUnwrap(pane.terminal)
        let marker = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalPromptMarker }.first)
        view.feed(text: "\u{1b}[?2004h› Draft\r\nModel status\r\nShortcut hint\u{1b}[1;3H")
        for height: CGFloat in [300, 526, 219] {
            window.setContentSize(NSSize(width: 640, height: height))
            pane.layoutSubtreeIfNeeded()
            XCTAssertTrue(eventually {
                !marker.isHidden && abs(view.frame.maxY - 3 * marker.frame.height) < 1
            }, "grid \(view.frame), prompt \(marker.frame)")
            XCTAssertEqual(view.frame.size, pane.terminalArea.size)
            XCTAssertEqual(view.frame.height, pane.bounds.height)
            XCTAssertEqual(view.frame.maxX, pane.bounds.maxX)
            XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("Shortcut hint"))
        }
        view.send(txt: "\r")
        XCTAssertTrue(eventually {
            view.frame == pane.terminalArea && view.visibleRowsText(0..<3).joined().contains("Normal output")
        })
    }

    func testShrinkingComposerRevealsHistoryAndPreservesManualScroll() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 340))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFrontRegardless()
        defer { pane.stop(); window.close() }
        try pane.start(command: "exec /bin/cat", directory: "/tmp", environment: [:])
        let view = try XCTUnwrap(pane.terminal)
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        let lines = (1...1600).map { "Message \($0)\r\n" }.joined()
        let prompt = "\u{1b}[?2004h\u{1b}[10;1H\u{1b}[J› Draft\r\nShortcuts\u{1b}[10;3H"
        view.feed(text: lines + prompt)
        func atPrompt() -> Bool {
            overlay.refresh()
            guard let snap = view.terminalContentSnapshot(region: .viewport) else { return false }
            return snap.rows.first?.text.hasPrefix("Message ") == true && snap.rows.last?.text == "Shortcuts"
        }
        XCTAssertTrue(eventually(atPrompt))
        XCTAssertLessThan(abs(view.frame.minY), 17)
        let first = view.visibleRowsText(0..<1)
        view.feed(text: "\u{1b}[999;1H\r\n" + prompt)
        XCTAssertTrue(eventually { atPrompt() && view.visibleRowsText(0..<1) != first })
        let top = view.terminalStateSnapshot().viewportRow
        let frame = view.frame
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: -8, wheel2: 0, wheel3: 0))
        let down = try XCTUnwrap(NSEvent(cgEvent: wheel))
        XCTAssertLessThan(down.scrollingDeltaY, -5)
        view.scrollUp(lines: 5)
        overlay.refresh()
        XCTAssertEqual(view.terminalStateSnapshot().viewportRow, top - 5)
        // Check before a deferred layout could hide an overshoot.
        for _ in 0..<12 {
            view.scrollWheel(with: down)
            XCTAssertEqual(view.terminalStateSnapshot().viewportRow, top)
            XCTAssertEqual(view.frame, frame)
        }
        view.scrollUp(lines: 1)
        XCTAssertEqual(view.terminalStateSnapshot().viewportRow, top - 1)
        view.scroll(toPosition: 1)
        XCTAssertEqual(view.terminalStateSnapshot().viewportRow, top)
        XCTAssertTrue(eventually(atPrompt))
        view.feed(text: "\u{1b}[?2004l\u{1b}[2J\u{1b}[HOrdinary output")
        XCTAssertTrue(eventually {
            overlay.refresh()
            return view.scrollPosition == 1 && view.visibleRowsText(0..<1).first == "Ordinary output"
        })
    }

    private func wheel(_ delta: Int32, unit: CGScrollEventUnit = .pixel) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                       wheel1: delta, wheel2: 0, wheel3: 0))
        let event = try XCTUnwrap(NSEvent(cgEvent: cg))
        XCTAssertEqual(event.hasPreciseScrollingDeltas, unit == .pixel)
        return event
    }

    func testNativeScrollDistanceInLocalHistory() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        defer { pane.stop() }
        try pane.start(command: "exec /bin/cat", directory: "/tmp", environment: [:])
        let view = try XCTUnwrap(pane.terminal)
        view.feed(text: String(repeating: "Output\r\n", count: 300))
        XCTAssertTrue(eventually { view.terminalStateSnapshot().viewportRow > 150 })
        let start = view.terminalStateSnapshot().viewportRow
        let step = try wheel(3)
        for _ in 0..<80 { view.scrollWheel(with: step) }
        let rows = Int(80 * step.scrollingDeltaY / view.cellDimension.height)
        XCTAssertGreaterThan(rows, 6)
        XCTAssertEqual(start - view.terminalStateSnapshot().viewportRow, rows)
        let notch = try wheel(-2, unit: .line)
        view.scrollWheel(with: notch)
        XCTAssertEqual(start - view.terminalStateSnapshot().viewportRow, rows + Int(notch.scrollingDeltaY))
    }

    private final class WheelProbe: TerminalView {
        nonisolated let output = Locked([UInt8]())
        nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
            output.withLock { $0.append(contentsOf: data) }
        }
        func takeReports() -> [String] {
            output.withLock { bytes in
                defer { bytes.removeAll() }
                return String(decoding: bytes, as: UTF8.self).split(separator: "M").map(String.init)
            }
        }
    }

    @MainActor func testNativeScrollDistanceInMouseMode() throws {
        _ = NSApplication.shared
        let view = WheelProbe(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        defer { _ = view.updateUiClosed() }
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1006h")
        XCTAssertTrue(eventually { (view.terminalContentSnapshot(region: .viewport)?.inputState.mouseMode ?? .off) != .off })
        _ = view.takeReports()
        let flick = try wheel(480)
        let rows = Int(flick.scrollingDeltaY / view.cellDimension.height)
        XCTAssertGreaterThan(rows, 6)
        view.scrollWheel(with: flick)
        let up = view.takeReports()
        XCTAssertEqual(up.count, rows)
        XCTAssertTrue(up.allSatisfy { $0.hasPrefix("\u{1b}[<64;") })
        // A wheel event also starts a fresh fractional distance.
        view.scrollWheel(with: try wheel(3, unit: .line))
        XCTAssertEqual(view.takeReports().count, 1)
        let step = try wheel(-4)
        for _ in 0..<120 { view.scrollWheel(with: step) }
        let down = view.takeReports()
        XCTAssertEqual(down.count, rows)
        XCTAssertTrue(down.allSatisfy { $0.hasPrefix("\u{1b}[<65;") })
    }

    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    func testRealPTYReceivesInputAndResizeAndReapsOnExit() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ccs 'pty' \(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 440, height: 280))
        let first = NSPanel(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        first.contentView = pane
        defer { pane.stop() }
        var exits = [Int32]()
        pane.onExit = { exits.append($0) }
        try pane.start(command: """
            [[ -t 0 && -t 1 && -t 2 ]] || exit 31
            [[ -z "$NO_COLOR" && "$COLORTERM" == truecolor && "$FORCE_COLOR" == 3 ]] || exit 33
            [[ "$PWD" == "$EXPECTED" && "$TERM" == "xterm-256color" ]] || exit 32
            printf '\\033[32mReady\\033[0m %s\\n' "$(/bin/stty size)"
            printf '\\033[38;2;12;140;225mRGB\\033[0m\\n'
            read -r reply
            print "Received $reply $(/bin/stty size)"
            exit 7
            """, directory: folder.path, environment: ["EXPECTED": folder.path, "NO_COLOR": "1"])
        let view = try XCTUnwrap(pane.terminal)
        let pid = view.process.shellPid
        XCTAssertGreaterThan(pid, 0)
        let before = view.getWindowSize()
        func output() -> String { String(decoding: view.getBufferAsData(), as: UTF8.self) }
        XCTAssertTrue(eventually { output().contains("Ready \(before.ws_row) \(before.ws_col)") }, output())
        XCTAssertTrue(eventually { output().contains("RGB") })
        let rows = try XCTUnwrap(view.terminalContentSnapshot(region: .viewport)).rows
        let green = try XCTUnwrap(rows.first { $0.text.hasPrefix("Ready") }?.cells.first)
        let rgb = try XCTUnwrap(rows.first { $0.text.hasPrefix("RGB") }?.cells.first)
        XCTAssertEqual(green.attribute.fg, .ansi256(code: 2))
        XCTAssertEqual(rgb.attribute.fg, .trueColor(red: 12, green: 140, blue: 225))
        XCTAssertThrowsError(try pane.start(command: "exit 1", directory: folder.path, environment: [:]))
        let second = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
                             styleMask: [.titled], backing: .buffered, defer: false)
        first.contentView = nil
        second.contentView = pane
        pane.layoutSubtreeIfNeeded()
        pane.focus()
        XCTAssertTrue(second.firstResponder === view)
        XCTAssertEqual(view.process.shellPid, pid)
        XCTAssertTrue(eventually { view.getWindowSize().ws_col > before.ws_col })
        let after = view.getWindowSize()
        XCTAssertGreaterThan(after.ws_row, before.ws_row)
        view.send(txt: "hello\r")
        XCTAssertTrue(eventually { exits == [7] }, output())
        XCTAssertTrue(output().contains("Received hello \(after.ws_row) \(after.ws_col)"), output())
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testTerminalOSCNoticesCarryTheOwningSessionEvenWhenDetached() throws {
        _ = NSApplication.shared
        let store = ReportSessionStore()
        let item = ReportRunningSession(key: "codex:local-probe", title: "Test", folder: "/tmp", provider: "Codex", report: nil)
        var notices = [(TerminalSwitchTarget, String)]()
        store.onTerminalNotice = { notices.append(($0, $1)) }
        XCTAssertTrue(store.reserve(item.key))
        defer { _ = store.stopAll() }
        try store.start(item, command: #"printf '\033]9;Turn complete\007\033]777;notify;Approval;Choose an option\007'; exec /bin/cat"#, environment: [:])
        XCTAssertTrue(eventually { notices.count == 2 })
        XCTAssertEqual(notices.map { $0.1 }, ["Turn complete", "Approval · Choose an option"])
        XCTAssertTrue(notices.allSatisfy { $0.0.key == item.key && $0.0.tab.terminalID == ReportRunningSession.hostID })
    }

    func testStopReapsResistantChildAndDoesNotReportAnUnrequestedExit() throws {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal()
        pane.onExit = { _ in XCTFail("Intentional stop should not report an unexpected exit") }
        try pane.start(command: "trap '' TERM; print Ready; exec /bin/sleep 15", directory: "/tmp", environment: [:])
        let process = try XCTUnwrap(pane.terminal?.process)
        let pid = process.shellPid
        XCTAssertGreaterThan(pid, 0)
        XCTAssertTrue(eventually { String(decoding: pane.terminal!.getBufferAsData(), as: UTF8.self).contains("Ready") })
        var completions = 0
        for _ in 0..<2 {
            pane.stop {
                XCTAssertFalse(process.running)
                completions += 1
            }
        }
        XCTAssertNil(pane.terminal)
        XCTAssertEqual(completions, 0)
        XCTAssertThrowsError(try pane.start(command: "exit 1", directory: "/tmp", environment: [:]))
        XCTAssertTrue(eventually { completions == 2 })
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testQuitWaitsForAlreadyClosingSession() throws {
        _ = NSApplication.shared
        let store = ReportSessionStore()
        defer { store.stopAll() }
        let item = ReportRunningSession(key: "codex:local-closing", title: "Test", folder: "/tmp", provider: "Codex", report: nil)
        XCTAssertTrue(store.reserve(item.key))
        try store.start(item, command: "trap '' TERM; print Ready; exec /bin/sleep 5", environment: [:])
        let terminal = try XCTUnwrap(item.terminal.terminal)
        XCTAssertTrue(eventually { String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("Ready") })
        store.close(item)
        XCTAssertTrue(store.running.isEmpty)
        XCTAssertFalse(store.reserve(item.key))
        let finished = expectation(description: "Quit after SwiftTerm has reaped the closing client")
        XCTAssertTrue(store.stopAll {
            XCTAssertFalse(terminal.process.running)
            finished.fulfill()
        })
        wait(for: [finished], timeout: 3)
    }

    func testInvalidDirectoryNeverLaunchesInTheHostWorkingDirectory() {
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal()
        XCTAssertThrowsError(try pane.start(command: "exit 1", directory: "/tmp/\(UUID())", environment: [:]))
        XCTAssertNil(pane.terminal)
    }
}
