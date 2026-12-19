import AppKit
import XCTest
import os
import CCSCore
@testable import CCSApp

final class WorkspacePerformanceTests: XCTestCase {
    func testRefreshCost() throws {
        guard ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1" else { throw XCTSkip("Set CCS_BENCHMARK=1 to profile workspace refreshes.") }
        _ = NSApplication.shared
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 1500, height: 900))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFrontRegardless()
        defer { pane.stop(); window.close() }
        try pane.start(command: """
            for i in {1..80}; do
                print -r -- "ordinary output $i ${(l:90::x:)}"
                print -r -- "• Running process $i"
                print -r -- "  ${(l:130::y:)}"
            done
            print -rn -- '› Enter instructions'
            exec /bin/cat
            """, directory: "/tmp", environment: [:])
        let overlay = try XCTUnwrap(pane.subviews.compactMap { $0 as? TerminalTranscriptOverlay }.first)
        let deadline = Date().addingTimeInterval(4)
        while overlay.prompt.frame.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        XCTAssertFalse(overlay.prompt.frame.isEmpty)
        let picker = ReportSessionPicker()
        _ = picker.view
        let now = Date().timeIntervalSince1970
        let rows = (0..<2000).map { (Session(id: String($0), cwd: "/tmp/test", mtime: now - Double($0), title: "Test conversation \($0)"), "Saved") }
        func update() { picker.update(open: [], saved: rows, active: nil, remembered: nil, searching: false, selecting: false) }
        update()
        for _ in 0..<3 {
            print("100 terminal refreshes", ContinuousClock().measure { for _ in 0..<100 { overlay.refresh() } })
            print("10 picker refreshes", ContinuousClock().measure { for _ in 0..<10 { update() } })
        }
    }

    /// Measure how promptly the main run loop can accept the next scroll step.
    /// The intervals measure input scheduling, not presented display frames.
    func testScrollResponsiveness() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1")
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        let pane = ReportEmbeddedTerminal(frame: NSRect(x: 0, y: 0, width: 1400, height: 850))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        // A background XCTest process can be denied activation. Keep the
        // benchmark visible so an occluded window cannot report zero-cost scrolling.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.level = .floating
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        defer { pane.stop(); window.close() }
        try pane.start(command: """
            for i in {1..260}; do
                print -r -- "› Review changes in folder $i"
                print -r -- "• Running process $i"
                print -r -- "  ${(l:120::x:)}"
                print -r -- "• I checked the report. ${(l:95::y:)}"
            done
            print -rn -- '› Enter instructions'
            exec /bin/cat
            """, directory: "/tmp", environment: [:])
        let view = try XCTUnwrap(pane.terminal)
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline && view.terminalStateSnapshot().viewportRow < 960 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        XCTAssertTrue(view.canScroll)
        for metal in [false, true] {
            do { try view.setUseMetal(metal) }
            catch { throw XCTSkip("Renderer unavailable: \(error)") }
            XCTAssertEqual(view.isUsingMetalRenderer, metal)
            view.scroll(toPosition: 1)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let draws = OSAllocatedUnfairLock(initialState: 0)
            type(of: view).onFramePresented = { draws.withLock { $0 += 1 } }
            defer { type(of: view).onFramePresented = nil }
            var intervals = [Double]()
            var last = CACurrentMediaTime()
            let start = last
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { tick in
                let now = CACurrentMediaTime()
                intervals.append((now - last) * 1000)
                last = now
                pane.terminal?.scrollTo(row: 950 - 6 * intervals.count)
                if intervals.count == 120 { tick.invalidate() }
            }
            defer { timer.invalidate() }
            while timer.isValid && CACurrentMediaTime() - start < 15 {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                NSApp.updateWindows()
            }
            XCTAssertEqual(intervals.count, 120)
            XCTAssertTrue(view.visibleRowsText(0..<3).joined().contains("folder 59"))
            let cpuTime = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9
            let frames = draws.withLock { $0 }
            XCTAssertGreaterThan(frames, 0, "Scroll window visible=\(window.isVisible), occluded=\(!window.occlusionState.contains(.visible))")
            guard !intervals.isEmpty else { return }
            intervals.sort()
            print("Scroll", metal ? "Metal" : "CoreGraphics", "elapsed", last - start,
                  "cpu seconds", cpuTime, "p95 ms", intervals[intervals.count * 95 / 100],
                  "over 16.7ms", intervals.filter { $0 > 16.7 }.count, "draws", frames)
        }
    }

    func testLargeClaudeListDuringActivityChanges() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CCS_TEST_REPORT_SPACES"] == "1")
        _ = NSApplication.shared
        let prior = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(prior) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let env = ["HOME": folder.path, "PATH": folder.path]
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(index: SessionIndex(projects: folder.appendingPathComponent("projects"), cache: folder.appendingPathComponent("index")),
                           runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        })
        let desk = ReportDesk(engine: engine)
        let popup = TerminalSessionPopup()
        let screen = try XCTUnwrap(NSScreen.main)
        desk.openTerminal(folder: folder, screen: screen, scratch: true)
        let window = try XCTUnwrap(desk.header.window)
        // Compare native full screen with a nearly identical normal window.
        window.setFrame(screen.visibleFrame, display: true)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        popup.configureFloating(enabled: true, allSpaces: true)
        defer {
            popup.configureFloating(enabled: false, allSpaces: true)
            _ = desk.prepareForTermination {}
        }
        // Queue only in this test process. No global event posting or Accessibility permission.
        func dispatchKey(_ event: NSEvent) throws {
            NSApp.postEvent(event, atStart: true)
            let next = try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(0.1),
                                                     inMode: .default, dequeue: true))
            guard next.characters == "x", next.window === window else { throw CCSError.message("Unexpected benchmark event") }
            NSApp.sendEvent(next)
        }
        func pump(_ duration: Double) {
            let end = Date().addingTimeInterval(duration)
            while Date() < end {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.002), inMode: .default, dequeue: true) {
                    // This fixture drives the table programmatically. Physical
                    // input during the Space transition can filter or select rows.
                    if event.window !== window || ![.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) {
                        NSApp.sendEvent(event)
                    }
                }
                NSApp.updateWindows()
            }
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let table = try XCTUnwrap(descendants(try XCTUnwrap(window.contentView))
            .compactMap { $0 as? NSTableView }.first { $0.delegate is ReportSessionPicker })
        let picker = try XCTUnwrap(table.delegate as? ReportSessionPicker)
        var loaded = false
        engine.loadReportHistory { _ in loaded = true }
        let timeout = Date().addingTimeInterval(4)
        while !loaded && Date() < timeout { pump(0.01) }
        XCTAssertTrue(loaded)
        let now = Date().timeIntervalSince1970
        let rows = (0..<5000).map { index in
            Session(id: "saved-\(index)", cwd: "/tmp/project-\(index % 80)", mtime: now - Double(index),
                    title: "Review the implementation of feature \(index) and update the tests", provider: .claude)
        }
        var active = Session(id: "waiting", cwd: "/tmp/project", mtime: now, title: "Live session")
        active.live = try JSONDecoder().decode(LiveSession.self, from: Data(#"{"sessionId":"waiting","kind":"interactive"}"#.utf8))
        func update() {
            active.status = active.status == "idle" ? "busy" : "idle"
            desk.applyHistory(HistorySnapshot(sessions: [active] + rows, issues: [:], installedProviders: [.claude]))
        }
        update()
        for full in [false, true] {
            if full { window.toggleFullScreen(nil) }
            // A preceding Spaces test may still be leaving full screen.
            // Wait for this window's actual presentation before measuring.
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline && (window.styleMask.contains(.fullScreen) != full ||
                                        !window.isOnActiveSpace || !window.occlusionState.contains(.visible)) {
                pump(0.03)
            }
            pump(full ? 1.4 : 0.25)
            XCTAssertEqual(window.styleMask.contains(.fullScreen), full)
            guard window.isOnActiveSpace && window.occlusionState.contains(.visible) else {
                return XCTFail("Session picker benchmark window unavailable, full screen = \(full)")
            }
            XCTAssertEqual(popup.panel.isVisible, !full)
            picker.reset()
            pump(0.1)
            XCTAssertEqual(table.numberOfRows, rows.count + 1)
            if full, let path = ProcessInfo.processInfo.environment["CCS_TEST_PICKER_CAPTURE"] {
                captureWindow(window, to: path)
            }
            let point = table.convert(NSPoint(x: table.visibleRect.midX, y: table.visibleRect.midY), to: nil)
            let location = window.convertPoint(toScreen: point)
            let y = try XCTUnwrap(NSScreen.screens.first).frame.maxY - location.y
            let startY = table.visibleRect.minY
            let startCPU = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            var steps = [Double](), deltas = [Double]()
            var last = CACurrentMediaTime()
            var bottom = startY
            for index in 0..<180 {
                let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                  wheel1: index < 120 ? -132 : 132, wheel2: 0, wheel3: 0))
                wheel.location = CGPoint(x: location.x, y: y)
                let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
                let start = CACurrentMediaTime()
                window.sendEvent(event)
                if index % 20 == 5 { update() }
                window.displayIfNeeded()
                CATransaction.flush()
                steps.append((CACurrentMediaTime() - start) * 1000)
                pump(max(0.0001, 1.0 / 120 - (CACurrentMediaTime() - start)))
                let now = CACurrentMediaTime()
                bottom = max(bottom, table.visibleRect.minY)
                deltas.append((now - last) * 1000)
                last = now
            }
            let cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - startCPU) / 1e9
            // The final wheel event has no gesture phase. A background refresh
            // must wait for scrolling to settle, then run even without an end event.
            var refreshed = false
            picker.refreshWhenIdle { refreshed = true; update() }
            XCTAssertFalse(refreshed)
            pump(0.35)
            XCTAssertTrue(refreshed)
            XCTAssertTrue(picker.query.isEmpty)
            XCTAssertEqual(table.numberOfRows, rows.count + 1)
            XCTAssertGreaterThan(table.visibleRect.minY, startY + 1000)
            XCTAssertGreaterThan(bottom, table.visibleRect.minY + 1000)
            XCTAssertEqual(table.selectedRow, 0)
            print("Claude list fullscreen", full, "points", table.visibleRect.size, "moved", table.visibleRect.minY - startY,
                  "step ms p50/p95/max", steps.sorted()[90], steps.sorted()[171], steps.max()!,
                  "interval p95", deltas.sorted()[171], "over 16.7ms", deltas.filter { $0 > 16.7 }.count, "cpu", cpu)
        }
        // Repeat in reverse order with a real, idle PTY. No provider, network or saved session.
        let item = ReportRunningSession(key: "claude:echo", title: "Echo", folder: folder.path, provider: "Claude", report: nil)
        XCTAssertTrue(desk.sessions.reserve(item.key))
        try desk.sessions.start(item, command: "exec /bin/cat", environment: env)
        desk.focusEmbedded(item)
        let client = try XCTUnwrap(item.terminal.terminal)
        let times = OSAllocatedUnfairLock(initialState: (echo: 0.0, frame: 0.0))
        item.terminal.observeOutput {
            times.withLock { $0 = (CACurrentMediaTime(), 0) }
        }
        type(of: client).onFramePresented = {
            times.withLock { if $0.echo > 0 && $0.frame == 0 { $0.frame = CACurrentMediaTime() } }
        }
        defer {
            type(of: client).onFramePresented = nil
            desk.sessions.close(item)
        }
        let pid = client.process.shellPid
        for full in [true, false] {
            if !full { window.toggleFullScreen(nil) }
            pump(full ? 0.6 : 1.4)
            XCTAssertEqual(window.styleMask.contains(.fullScreen), full)
            XCTAssertTrue(window.firstResponder === client)
            XCTAssertEqual(client.process.shellPid, pid)
            if full { XCTAssertFalse(client.isUsingMetalRenderer) }
            var key = [Double](), echo = [Double](), frame = [Double]()
            for _ in 0..<32 {
                pump(0.045)
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
                times.withLock { $0 = (0, 0) }
                let start = CACurrentMediaTime()
                try dispatchKey(event)
                key.append((CACurrentMediaTime() - start) * 1000)
                while times.withLock({ $0.frame }) == 0 && CACurrentMediaTime() - start < 1 { pump(0.001) }
                let stamp = times.withLock { $0 }
                guard stamp.echo >= start else { return XCTFail("Missing echo: \(stamp) at \(start)") }
                echo.append((stamp.echo - start) * 1000)
                if stamp.frame >= stamp.echo { frame.append((stamp.frame - start) * 1000) }
            }
            XCTAssertGreaterThanOrEqual(frame.count, 30)
            print("Terminal fullscreen", full, "points", client.bounds.size, "metal", client.isUsingMetalRenderer,
                  "p95 ms dispatch/echo/frame", key.sorted()[30], echo.sorted()[30], frame.sorted().dropFirst(frame.count * 95 / 100).first ?? -1,
                  "frames", frame.count)
            if full, let path = ProcessInfo.processInfo.environment["CCS_TEST_FALLBACK_CAPTURE"] {
                captureWindow(window, to: path)
            }
        }
        // Re-enter with an existing PTY, then open and dismiss the real picker.
        let windowedMetal = client.isUsingMetalRenderer
        window.toggleFullScreen(nil)
        pump(1.4)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        XCTAssertFalse(client.isUsingMetalRenderer)
        let toggle = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        XCTAssertTrue(window.performKeyEquivalent(with: toggle))
        pump(0.2)
        XCTAssertNil(client.window)
        XCTAssertTrue(table.window === window)
        XCTAssertTrue(window.performKeyEquivalent(with: toggle))
        pump(0.2)
        XCTAssertTrue(window.firstResponder === client)
        XCTAssertFalse(client.isUsingMetalRenderer)
        window.toggleFullScreen(nil)
        pump(1.4)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        XCTAssertEqual(client.isUsingMetalRenderer, windowedMetal)
        XCTAssertEqual(client.process.shellPid, pid)
        XCTAssertTrue(client.visibleRowsText(0..<2).joined().filter { $0 == "x" }.count == 64)
    }
}
