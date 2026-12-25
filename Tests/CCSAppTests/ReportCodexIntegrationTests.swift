import AppKit
@preconcurrency import CCSAskUni
import XCTest
import os
@testable import CCSApp
@testable import CCSCore

final class ReportCodexIntegrationTests: XCTestCase {
    /// An isolated local server, no user history, credentials or model calls.
    func testEmbeddedClientConnectsToThePreparedThreadOnItsOwningServer() throws {
        guard let binary = ProcessInfo.processInfo.environment["CCS_TEST_REPORT_CODEX"] else { throw XCTSkip("Set CCS_TEST_REPORT_CODEX to the local Codex executable") }
        try withServer(binary: binary, runProbe)
    }

    private func withServer(binary: String, _ body: (URL, [String: String], String) throws -> Void) throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: "/private/tmp/report-" + UUID().uuidString.prefix(8))
        let control = folder.appendingPathComponent("app-server-control")
        let socket = control.appendingPathComponent("app-server-control.sock")
        let fm = FileManager.default
        try fm.createDirectory(at: control, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let config = """
        model_provider = "local-probe"
        model = "local-probe"
        [model_providers.local-probe]
        name = "Offline test"
        base_url = "http://127.0.0.1:1/v1"
        wire_api = "responses"
        requires_openai_auth = false
        [projects."\(folder.path)"]
        trust_level = "trusted"
        """
        try config.write(to: folder.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let env = ["HOME": folder.path, "CODEX_HOME": folder.path, "PATH": URL(fileURLWithPath: binary).deletingLastPathComponent().path + ":/usr/bin:/bin",
                   "LANG": "en_US.UTF-8", "TERM": "xterm-256color"]
        let savedID = try writeSavedConversation(in: folder)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: binary)
        server.arguments = ["app-server", "--listen", "unix://" + socket.path]
        server.environment = env; server.currentDirectoryURL = folder
        server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
        try server.run()
        defer { if server.isRunning { server.terminate() }; server.waitUntilExit() }
        XCTAssertTrue(waitUntil { fm.fileExists(atPath: socket.path) })
        try body(folder, env, savedID)
    }

    func testDatedSessionStartup() throws {
        guard let binary = ProcessInfo.processInfo.environment["CCS_TEST_REPORT_CODEX"] else { throw XCTSkip("Set CCS_TEST_REPORT_CODEX") }
        try withServer(binary: binary) { folder, environment, _ in
            let previousPolicy = NSApp.activationPolicy()
            NSApp.setActivationPolicy(.accessory)
            defer { NSApp.setActivationPolicy(previousPolicy) }
            var env = environment
            env["CCS_NEW_DIR"] = folder.appendingPathComponent("quick").path
            let engine = Engine(environment: { env })
            var settings = Settings()
            settings.enabledProviders = [.codex]
            settings.newProvider = .codex
            settings.cleanup = false
            let registry = ReportDeskRegistry {
                let desk = ReportDesk(engine: engine)
                desk.applySettings(settings)
                return desk
            }
            let popup = Popup(engine: engine, settings: settings, loadHistory: { _ in })
            let uni = UniController(archiveDirectory: folder.appendingPathComponent("Ask"))
            popup.install(uni, registerHotKey: false)
            defer { popup.hide(restoreFocus: false); uni.stop(); _ = registry.desk?.prepareForTermination {} }
            popup.onOpenWorkspace = { request, screen in registry.openFromPalette(request, screen: screen) }
            // Give the picker time to appear between presses. Measure from
            // the second press to the actual focused terminal and its first echo.
            let animation = popup.panel.animationBehavior
            let runs = ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1" ? 5 : 1
            for i in 0..<runs {
                let previous = registry.desk?.displayedSession
                let first = ProcessInfo.processInfo.systemUptime
                popup.invokeShortcut(from: .current, at: first)
                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                let start = ProcessInfo.processInfo.systemUptime
                func milliseconds() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
                popup.invokeShortcut(from: .current, at: first + 0.12)
                let dismissed = milliseconds()
                XCTAssertFalse(popup.panel.isVisible)
                XCTAssertEqual(popup.panel.animationBehavior, animation)
                // Pump activation and focus events as the normal AppKit loop does.
                while milliseconds() < 1500 {
                    if let item = registry.desk?.displayedSession, item !== previous,
                       let view = item.terminal.terminal, let window = view.window, window.isVisible,
                       window.isKeyWindow, window.firstResponder === view { break }
                    if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01),
                                                   inMode: .default, dequeue: true),
                       ![.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) {
                        NSApp.sendEvent(event)
                    }
                }
                let window = try XCTUnwrap(registry.desk?.header.window)
                func type(_ text: String, key: UInt16) throws {
                    NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)))
                }
                XCTAssertTrue(window.isVisible && window.isKeyWindow)
                let item = try XCTUnwrap(registry.desk?.displayedSession)
                XCTAssertFalse(item === previous)
                let client = try XCTUnwrap(item.terminal.terminal)
                XCTAssertTrue(client.window === window && window.firstResponder === client)
                XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
                func screen() -> String { String(decoding: client.getBufferAsData(), as: UTF8.self) }
                guard waitUntil({ screen().contains("Ask Codex") }) else { return XCTFail("No real prompt") }
                window.displayIfNeeded()
                let prompt = milliseconds()
                try type("x", key: 7)
                XCTAssertTrue(waitUntil { screen().contains("› x") })
                window.displayIfNeeded()
                let echo = milliseconds()
                print("Dated #\(i) ms: dismissed \(dismissed), Codex prompt \(prompt), echoed input \(echo)")
                XCTAssertLessThan(echo, 500)
                guard waitUntil({ !item.key.hasPrefix("codex:local-") }) else { return XCTFail("No Codex thread ID") }
                XCTAssertEqual(item.metadata.map { physicalPath($0.cwd) }, physicalPath(item.folder))
                XCTAssertTrue(registry.sessions.session(item.key) === item)
                let provider = CodexProvider(environment: env)
                let linked = try provider.current(String(item.key.dropFirst("codex:".count)))
                XCTAssertEqual(physicalPath(linked.cwd), physicalPath(item.folder))
                XCTAssertTrue(linked.isLive)
                let path = try XCTUnwrap(linked.transcriptURL)
                XCTAssertTrue(waitUntil {
                    (try? String(contentsOf: path, encoding: .utf8).contains("Working directory: " + item.folder)) == true
                }, "Empty session should remain resumable")
                XCTAssertTrue(screen().contains("› x"))
            }
        }
    }

    private func runProbe(folder: URL, env: [String: String], savedID: String) throws {
        let service = SessionService(codex: CodexProvider(environment: env), environment: env)
        for mode in CodexTranscript.allCases {
            try verifyTimeline(id: savedID, folder: folder, env: env, service: service, mode: mode)
        }
        let created = try service.codex.newEmbeddedSession(directory: folder.path, context: "Workspace probe, local artifact Canopy.html")
        let key = try XCTUnwrap(created.key)
        let id = String(key.dropFirst("codex:".count))
        let current = try service.codex.current(id)
        XCTAssertTrue(current.isLive)
        XCTAssertEqual(try service.embeddedResumeCommand(current), created.command)
        let attached = try XCTUnwrap(WorkspaceLaunch.resume(current).prepare(document: nil, attachHere: true,
            settings: .init(), service: service, environment: env, request: Operation()))
        XCTAssertEqual(attached.key, key)
        XCTAssertEqual(attached.command, created.command)
        let web = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 900, height: 480))
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = web; window.orderFront(nil)
        defer { web.stop(); window.close() }
        try web.start(command: "exec " + attached.command, directory: attached.folder, environment: attached.environment)
        let client = try XCTUnwrap(web.terminal)
        window.makeKeyAndOrderFront(nil)
        web.focus()
        func screen() -> String { String(decoding: client.getBufferAsData(), as: UTF8.self) }
        XCTAssertTrue(waitUntil { screen().contains("Ask Codex") }, screen())
        let marker = try XCTUnwrap(web.subviews.compactMap { $0 as? TerminalPromptMarker }.first)
        XCTAssertTrue(waitUntil {
            !marker.isHidden && marker.frame.width > 0 && screen().contains("Ask Codex")
                && client.terminalContentSnapshot(region: .viewport)?.cursorColumn == 2
        })
        if ProcessInfo.processInfo.environment["CCS_TEST_PROMPT_CAPTURE"] != nil {
            // Exercise the resize path before comparing all styles on the same grid.
            window.setContentSize(NSSize(width: 720, height: 320))
            web.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        }
        let columns = client.getWindowSize().ws_col
        let cursor = try XCTUnwrap(client.terminalContentSnapshot(region: .viewport)).cursorColumn
        XCTAssertEqual(cursor, 2)
        for style in TerminalPromptStyle.allCases {
            web.promptStyle = style
            web.layoutSubtreeIfNeeded()
            XCTAssertTrue(waitUntil { marker.isHidden == (style == .plain) && screen().contains("Ask Codex") })
            XCTAssertEqual(client.frame.size, web.terminalArea.size)
            XCTAssertEqual(client.frame.maxX, web.bounds.maxX)
            XCTAssertEqual(client.frame.height, web.bounds.height)
            XCTAssertEqual(client.getWindowSize().ws_col, columns)
            let snapshot = try XCTUnwrap(client.terminalContentSnapshot(region: .viewport))
            XCTAssertEqual(snapshot.cursorColumn, cursor)
            if style != .plain {
                XCTAssertEqual(marker.frame.minX, client.frame.minX)
                XCTAssertGreaterThan(marker.frame.width, 0)
                XCTAssertLessThanOrEqual(marker.frame.maxX, client.frame.minX + client.bounds.width * CGFloat(cursor) / CGFloat(columns))
                let row = try XCTUnwrap(snapshot.rows.firstIndex { $0.absoluteRow == snapshot.cursorRow })
                XCTAssertEqual(snapshot.rows[row].cells.first?.text, "›")
                let size = client.getWindowSize()
                let line = CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / window.backingScaleFactor
                XCTAssertEqual(marker.frame.midY, client.frame.maxY - (CGFloat(row) + 0.5) * line, accuracy: 0.5)
            }
            if let base = ProcessInfo.processInfo.environment["CCS_TEST_PROMPT_CAPTURE"] {
                // XCTest may run without a display-link tick, leaving the Metal surface stale.
                client.requestRedraw()
                if client.isUsingMetalRenderer { client.drawMetalFrameNow() }
                else { client.needsDisplay = true; client.displayIfNeeded() }
                captureWindow(window, to: base + "-" + style.rawValue + ".png")
            }
        }
        XCTAssertFalse(web.hasDraft, "The Ask Codex placeholder is empty")
        client.send(txt: "x")
        XCTAssertTrue(waitUntil { web.hasDraft })
        client.send(txt: "\u{7F}")
        XCTAssertTrue(waitUntil { !web.hasDraft && screen().contains("Ask Codex") })
        // Context injected into the provider is not a visible turn. Ask the local
        // TUI for its own session ID to verify the identity of the attached client.
        client.send(txt: "/status")
        XCTAssertTrue(waitUntil { screen().contains("/status") })
        // Wait for the command menu before sending Return.
        XCTAssertTrue(waitUntil { screen().contains("/statusline") })
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        // Confirm the provider itself renders differently colored text in the embedded TUI.
        let rows = try XCTUnwrap(client.terminalContentSnapshot(region: .viewport)).rows
        let colors = Set(rows.flatMap(\.cells).filter { !$0.isBlank && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map { $0.attribute.fg })
        XCTAssertGreaterThan(colors.count, 1, "The command menu rendered in a single foreground color")
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_TERMINAL_CAPTURE"] {
            captureWindow(window, to: path)
        }
        client.send(txt: "\r")
        XCTAssertTrue(waitUntil { screen().contains("Session status") })
        client.send(txt: "\u{1B}[C\u{1B}[C")
        XCTAssertTrue(waitUntil { screen().contains(id) }, "The Codex status view should identify the exact thread: " + screen())
        let store = ReportSessionStore(), engine = Engine(environment: { env })
        defer { store.stopAll() }
        let suite = "ccs-restore-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = WorkspaceSessionHistory(defaults: defaults)
        var keys = [String]()
        for i in 1...2 {
            let other = try service.codex.newEmbeddedSession(directory: folder.path, context: "Offline restore test \(i)")
            let key = try XCTUnwrap(other.key)
            keys.append(key)
            history.opened(key)
        }
        history.focused(keys[1])
        let saved = WorkspaceSessionHistory(defaults: defaults)
        store.history = saved
        var first = [String]()
        store.restore(saved.sessions + saved.sessions, engine: engine, settings: Settings()) {
            if let item = $0 { first.append(item.key) }
        }
        XCTAssertTrue(waitUntil { store.running.count == 2 && store.pending.isEmpty })
        XCTAssertEqual(first, [keys[1]])
        XCTAssertEqual(Set(store.running.map(\.key)), Set(keys))
        XCTAssertTrue(store.running.allSatisfy { $0.owner == nil })
        XCTAssertTrue(waitUntil { store.running.allSatisfy { item in
            guard let terminal = item.terminal.terminal else { return false }
            return String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("Ask Codex")
        } })
        XCTAssertTrue(window.contentView === web)

        // Exercise the real composer without dispatching Return or submitting a turn.
        let other = try XCTUnwrap(store.running.first)
        window.contentView = other.terminal
        other.terminal.focus()
        let composer = try XCTUnwrap(other.terminal.terminal)
        XCTAssertTrue(waitUntil { composer.visibleRowsText(0..<Int(composer.getWindowSize().ws_row)).joined().contains("Ask Codex") })
        other.notes.add(ReviewSelection(url: folder.appendingPathComponent("probe.py"), location: "Line 1", excerpt: "return 17"),
                        comment: "Explain this number")
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(other.terminal.attachNotes(other.notes, for: enter))
        XCTAssertTrue(waitUntil { String(decoding: composer.getBufferAsData(), as: UTF8.self).contains("Explain this number") })
        XCTAssertTrue(waitUntil { store.draftKeys == [other.key] })
        let restoredMarker = try XCTUnwrap(other.terminal.subviews.compactMap { $0 as? TerminalPromptMarker }.first)
        for style in [TerminalPromptStyle.plain, .colors, .uni] {
            store.promptStyle = style
            XCTAssertTrue(waitUntil { restoredMarker.style == style && restoredMarker.isHidden == (style == .plain) },
                          "Restored Codex composer, style \(style)")
        }

        store.close(other)
        XCTAssertTrue(store.draftKeys.isEmpty)
        let remaining = try XCTUnwrap(store.running.first?.key)
        XCTAssertEqual(WorkspaceSessionHistory(defaults: defaults).sessions.map(\.key), [remaining])
        let desk = ReportDesk(engine: engine, defaults: defaults, sessions: store)
        defer { desk.header.window?.close() }
        desk.openTerminal(folder: folder, screen: try XCTUnwrap(NSScreen.main))
        let deskWindow = try XCTUnwrap(desk.header.window)
        let reopen = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: deskWindow.windowNumber, context: nil, characters: "T",
            charactersIgnoringModifiers: "T", isARepeat: false, keyCode: 17))
        XCTAssertTrue(deskWindow.performKeyEquivalent(with: reopen))
        XCTAssertTrue(waitUntil { desk.displayedSession?.key == other.key && store.pending.isEmpty })
        XCTAssertEqual(store.running.count, 2)
        XCTAssertTrue(saved.recentlyClosed.isEmpty)
        let reopened = try XCTUnwrap(desk.displayedSession)
        XCTAssertTrue(deskWindow.firstResponder === reopened.terminal.terminal)
        if ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1" {
            window.orderOut(nil)
            let window = deskWindow
            let client = try XCTUnwrap(reopened.terminal.terminal)
            func screen() -> String { String(decoding: client.getBufferAsData(), as: UTF8.self) }
            guard waitUntil({ screen().contains("Ask Codex") }) else { return XCTFail("Composer unavailable") }
            // Time the first terminal frame following each output batch in
            // this otherwise idle fixture. Never submit the synthetic draft.
            let times = OSAllocatedUnfairLock(initialState: (echo: 0.0, frame: 0.0))
            reopened.terminal.observeOutput {
                // A spinner or focus update can arrive before the echo.
                // Match each output batch to the first frame that follows it.
                times.withLock { $0 = (CACurrentMediaTime(), 0) }
            }
            type(of: client).onFramePresented = {
                times.withLock { if $0.echo != 0 && $0.frame == 0 { $0.frame = CACurrentMediaTime() } }
            }
            defer {
                type(of: client).onFramePresented = nil
                reopened.terminal.observeOutput()
            }
            var expected = "", echo = [Double](), draw = [Double]()
            for _ in 0..<12 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
                expected += "x"
                times.withLock { $0 = (0, 0) }
                let start = CACurrentMediaTime()
                NSApp.sendEvent(key)
                var tick = times.withLock { $0 }
                while CACurrentMediaTime() - start < 1 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.002))
                    tick = times.withLock { $0 }
                    guard tick.frame > 0, screen().contains("› " + expected) else { continue }
                    // Reading the buffer can straddle two batches. Only accept
                    // the timing if that frame still belongs to the latest one.
                    if times.withLock({ $0.echo }) == tick.echo { break }
                }
                guard tick.echo >= start, tick.frame >= tick.echo,
                      screen().contains("› " + expected) else {
                    return XCTFail("No matching echo and frame for key \(expected.count), focused=\(window.firstResponder === client)")
                }
                echo.append((tick.echo - start) * 1000)
                draw.append((tick.frame - start) * 1000)
            }
            print("Codex key to echo ms", echo.sorted(), "next frame ms", draw.sorted(), "Metal", client.isUsingMetalRenderer)
            client.send(txt: "\u{15}")
            XCTAssertTrue(waitUntil { screen().contains("Ask Codex") })
        }
        store.close(reopened)
        XCTAssertTrue(waitUntil { store.pending.isEmpty })
        store.stopAll()
        XCTAssertEqual(WorkspaceSessionHistory(defaults: defaults).sessions.map(\.key), [remaining])

    }

    // Long enough to require more than one batch of folded wheel reports.
    private let timelineTurns = 80

    private func writeSavedConversation(in folder: URL) throws -> String {
        // Replay an offline saved conversation through the real Codex renderer.
        let savedID = UUID().uuidString.lowercased()
        let date = "2026-11-15T12:00:00"
        let sessions = folder.appendingPathComponent("sessions/2026/11/15")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        var lines = Data()
        func record(_ type: String, _ payload: [String: Any]) throws {
            lines.append(try JSONSerialization.data(withJSONObject: ["timestamp": date + ".000Z", "type": type, "payload": payload]))
            lines.append(10)
        }
        try record("session_meta", ["id": savedID, "timestamp": date + ".000Z", "cwd": folder.path,
                                    "originator": "codex_cli_rs", "cli_version": "0.120.0", "source": "cli",
                                    "model_provider": "local-probe", "base_instructions": ["text": "Offline"]])
        for number in 1...timelineTurns {
            let turn = UUID().uuidString.lowercased()
            try record("event_msg", ["type": "task_started", "turn_id": turn])
            try record("event_msg", ["type": "user_message", "message": "Review pass \(number)", "images": [], "local_images": [], "text_elements": []])
            try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Review pass \(number)"]]])
            try record("response_item", ["type": "message", "role": "assistant", "phase": "final_answer",
                                         "content": [["type": "output_text", "text": "Report ready \(number)"]]])
            try record("event_msg", ["type": "agent_message", "message": "Report ready \(number)", "phase": "final_answer"])
            try record("event_msg", ["type": "task_complete", "turn_id": turn, "last_agent_message": "Report ready \(number)"])
        }
        try lines.write(to: sessions.appendingPathComponent("rollout-2026-11-15T12-00-00-\(savedID).jsonl"))
        return savedID
    }

    private func verifyTimeline(id: String, folder: URL, env: [String: String], service: SessionService, mode: CodexTranscript) throws {
        let probe = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 900, height: 480))
        let probeWindow = NSWindow(contentRect: probe.frame, styleMask: [.titled], backing: .buffered, defer: false)
        probeWindow.isReleasedWhenClosed = false
        probeWindow.contentView = probe
        let capture = ProcessInfo.processInfo.environment["CCS_TEST_VIEWPORT_CAPTURE"]
        let policy = NSApp.activationPolicy()
        defer { if capture != nil { NSApp.setActivationPolicy(policy) } }
        if capture != nil {
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
            probeWindow.center()
            probeWindow.orderFrontRegardless()
        }
        probeWindow.makeKeyAndOrderFront(nil)
        defer { probe.stop(); probeWindow.close() }
        let saved = try service.codex.current(id)
        let command = try service.embeddedResumeCommand(saved, transcript: mode)
        XCTAssertEqual(command.contains("--no-alt-screen"), mode == .scrollback)
        XCTAssertEqual(command.contains("tui.collapse_turn_details=true"), mode == .folded)
        XCTAssertFalse(service.codex.resumeCommand(saved).contains("tui."))
        XCTAssertTrue(command.contains("-c disable_paste_burst=true"))
        XCTAssertFalse(service.codex.resumeCommand(saved).contains("disable_paste_burst"))
        XCTAssertFalse(service.codex.resumeCommand(saved).contains("--no-alt-screen"))
        try probe.start(command: "exec " + command, directory: folder.path, environment: env)
        probe.timeline.session = saved
        XCTAssertNotNil(saved.transcriptURL)
        let resumed = try XCTUnwrap(probe.terminal)
        guard waitUntil({ String(decoding: resumed.getBufferAsData(), as: UTF8.self).contains("Report ready \(timelineTurns)") }) else {
            return XCTFail("Missing restored transcript in \(mode) mode")
        }
        if mode == .folded {
            let view = try XCTUnwrap(resumed.terminalContentSnapshot(region: .viewport))
            XCTAssertEqual(view.bufferKind, .alt)
            XCTAssertTrue(view.inputState.mouseMode != .off)
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
            let point = probeWindow.convertPoint(toScreen: NSPoint(x: probe.bounds.midX, y: probe.bounds.midY))
            wheel.location = CGPoint(x: point.x, y: try XCTUnwrap(NSScreen.screens.first).frame.maxY - point.y)
            resumed.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            XCTAssertTrue(waitUntil {
                resumed.terminalContentSnapshot(region: .viewport)?.rows.first?.text != view.rows.first?.text
            })
        } else {
            XCTAssertTrue(resumed.canScroll)
            try verifyInlinePrompt(in: probe, window: probeWindow, capture: capture)
        }

        probe.timeline.pointerMoved(to: probe.convert(NSPoint(x: probe.bounds.maxX - 32, y: 130), to: nil))
        XCTAssertTrue(waitUntil { probe.timeline.stops.count == timelineTurns * 2 + 1 })
        XCTAssertEqual(probe.timeline.stops.filter { $0.kind == .prompt }.map(\.text), (1...timelineTurns).map { "Review pass \($0)" })
        XCTAssertEqual(probe.timeline.stops.filter { $0.kind == .reply }.map(\.text), (1...timelineTurns).map { "Report ready \($0)" })
        XCTAssertEqual(probe.timeline.stops.last?.kind, .live)
        let original = resumed.frame
        func jump(_ fraction: CGFloat) throws {
            let strip = probe.timeline
            let point = strip.convert(NSPoint(x: strip.bounds.maxX - 28, y: 48 + fraction * (strip.bounds.height - 74)), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: probeWindow.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                let hit = probeWindow.contentView?.hitTest(point)
                guard hit === strip else { return XCTFail("The strip cannot receive the click") }
                if type == .leftMouseDown { strip.mouseDown(with: click) }
                else { strip.mouseUp(with: click) }
            }
        }
        func visible(_ text: String) -> Bool {
            resumed.terminalContentSnapshot(region: .viewport)?.rows.contains {
                $0.text.trimmingCharacters(in: .whitespaces).hasSuffix(text)
            } == true
        }
        // The last target wins even when taps arrive faster than a redraw.
        try jump(0.5)
        try jump(1.0 / CGFloat(timelineTurns))
        // Returning the pointer to the text should hide the strip without
        // cancelling the selected jump. Manual input still cancels it.
        probe.timeline.pointerMoved(to: probe.convert(NSPoint(x: 70, y: 130), to: nil))
        XCTAssertNil(probe.timeline.preview)
        guard waitForUI(timeout: 1, { visible("Review pass 2") }) else {
            return XCTFail("No movement to pass 2 in \(mode). Key \(probeWindow.isKeyWindow), focus \(probeWindow.firstResponder === resumed), selected \(String(describing: probe.timeline.selected))")
        }
        XCTAssertEqual(resumed.frame, original)
        XCTAssertTrue(probeWindow.firstResponder === resumed)
        probe.timeline.pointerMoved(to: probe.convert(NSPoint(x: probe.bounds.maxX - 25, y: 130), to: nil))
        XCTAssertTrue(waitUntil { probe.timeline.stops.count == timelineTurns * 2 + 1 })
        try jump(1)
        XCTAssertTrue(waitForUI(timeout: 1) { visible("Report ready \(timelineTurns)") })
    }

    private func verifyInlinePrompt(in probe: ReportEmbeddedTerminal, window probeWindow: NSWindow, capture: String?) throws {
        let resumed = try XCTUnwrap(probe.terminal)
        // A dismissed command menu leaves unused rows in the live grid.
        // Check the actual status text, independently of CCS's prompt marker.
        probe.promptStyle = .plain
        func aligned(_ text: String) -> Bool {
            guard let snap = resumed.terminalContentSnapshot(region: .viewport),
                  let live = resumed.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)),
                  live.rows.contains(where: { $0.text.contains(text) }),
                  let last = live.rows.last(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else { return false }
            let size = resumed.getWindowSize()
            let line = CGFloat(size.ws_ypixel) / CGFloat(size.ws_row) / probeWindow.backingScaleFactor
            return snap.rows.last?.absoluteRow == last.absoluteRow && abs(resumed.frame.minY) < line
        }
        resumed.send(txt: "/")
        XCTAssertTrue(waitUntil { aligned("› /") })
        let menuTop = try XCTUnwrap(resumed.terminalContentSnapshot(region: .viewport)).capturedRange.lowerBound
        resumed.send(txt: "\u{1B}")
        XCTAssertTrue(waitUntil {
            guard let view = resumed.terminalContentSnapshot(region: .viewport) else { return false }
            return view.capturedRange.lowerBound < menuTop && aligned("› /")
        })
        resumed.send(txt: "\u{15}")
        XCTAssertTrue(waitUntil { aligned("Ask Codex") })
        if let path = capture {
            // XCTest does not run AppKit's normal event loop.
            resumed.requestRedraw()
            let deadline = Date().addingTimeInterval(0.25)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                NSApp.updateWindows()
            }
            captureWindow(probeWindow, to: path)
        }
        resumed.send(txt: String(repeating: "abc ", count: 133))
        XCTAssertTrue(waitUntil { aligned("abc abc") })
        resumed.send(txt: "\u{15}")
        XCTAssertTrue(waitUntil { aligned("Ask Codex") })
    }

    private func waitUntil(_ predicate: () -> Bool) -> Bool {
        waitForUI(timeout: 10, predicate)
    }
}
