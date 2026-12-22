import AppKit
import Metal
import XCTest
import os
import CCSCore
@testable import CCSApp
@testable import SwiftTerm

final class WorkspacePerformanceTests: XCTestCase {
    func testWorkspaceInFullScreen() throws {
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
        let screen = try XCTUnwrap(NSScreen.main)
        desk.openTerminal(folder: folder, screen: screen, scratch: true)
        let window = try XCTUnwrap(desk.header.window)
        // Compare native full screen with a nearly identical normal window.
        window.setFrame(screen.visibleFrame, display: true)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { _ = desk.prepareForTermination {} }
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
        func available() -> Bool {
            NSApp.isActive && window.isKeyWindow && window.isOnActiveSpace && window.occlusionState.contains(.visible)
        }
        // Activation and occlusion notifications are asynchronous. Exclude
        // time off the visible desktop from input and frame measurements.
        func waitForWindow() throws {
            if available() { return }
            desk.bringForward()
            let deadline = CACurrentMediaTime() + 8
            while !available() && CACurrentMediaTime() < deadline { pump(0.025) }
            guard available() else {
                throw CCSError.message("Workspace benchmark window unavailable. Active Space \(window.isOnActiveSpace), key \(window.isKeyWindow), visible \(window.occlusionState.contains(.visible)), app active \(NSApp.isActive)")
            }
        }
        func transition(toFullScreen full: Bool) throws {
            // styleMask changes during the animation. Wait for AppKit's
            // completion event before timing a frame or requesting another Space.
            let completed = OSAllocatedUnfairLock(initialState: false)
            let name = full ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
            let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                completed.withLock { $0 = true }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            window.toggleFullScreen(nil)
            let deadline = CACurrentMediaTime() + 8
            while CACurrentMediaTime() < deadline {
                if completed.withLock({ $0 }), window.styleMask.contains(.fullScreen) == full, available() {
                    pump(0.1)
                    if available() { return }
                }
                pump(0.025)
            }
            throw CCSError.message("Space transition timed out. Full screen requested \(full), completed \(completed.withLock { $0 }), active \(window.isOnActiveSpace), visible \(window.occlusionState.contains(.visible))")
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
        try waitForWindow()
        let fallback = ProcessInfo.processInfo.environment["CCS_DISABLE_METAL"] == "1"
        let benchmark = ProcessInfo.processInfo.environment["CCS_BENCHMARK"] == "1"
        // Release checks exercise the actual wheel and key paths once. Only
        // the opt-in benchmark needs a large history and a latency sample.
        let sessionCount = benchmark ? 5000 : 200
        let keyCount = benchmark ? 32 : 2
        func sessionRefresh() throws -> () -> Void {
            let now = Date().timeIntervalSince1970
            let rows = (0..<sessionCount).map { index in
                Session(id: "saved-\(index)", cwd: "/tmp/project-\(index % 80)", mtime: now - Double(index),
                        title: "Review the implementation of feature \(index) and update the tests", provider: .claude)
            }
            var active = Session(id: "waiting", cwd: "/tmp/project", mtime: now, title: "Live session")
            active.live = try JSONDecoder().decode(LiveSession.self, from: Data(#"{"sessionId":"waiting","kind":"interactive"}"#.utf8))
            return {
                active.status = active.status == "idle" ? "busy" : "idle"
                desk.applyHistory(HistorySnapshot(sessions: [active] + rows, issues: [:], installedProviders: [.claude]))
            }
        }
        // There is no terminal in the list trial. Repeating it under a
        // different terminal renderer only measures the same AppKit table.
        if !fallback {
            let update = try sessionRefresh()
            update()
            for full in (benchmark ? [false, true] : [false]) {
                if full { try transition(toFullScreen: true) }
                XCTAssertEqual(window.styleMask.contains(.fullScreen), full)
                picker.reset()
                pump(0.1)
                try waitForWindow()
                XCTAssertEqual(table.numberOfRows, sessionCount + 1)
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
                let events = benchmark ? 180 : 30
                for index in 0..<events {
                    let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                      wheel1: index < events * 2 / 3 ? -132 : 132, wheel2: 0, wheel3: 0))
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
                let deadline = CACurrentMediaTime() + 1
                while !refreshed && CACurrentMediaTime() < deadline { pump(0.01) }
                XCTAssertTrue(refreshed)
                XCTAssertTrue(picker.query.isEmpty)
                XCTAssertEqual(table.numberOfRows, sessionCount + 1)
                XCTAssertGreaterThan(table.visibleRect.minY, startY + 1000)
                XCTAssertGreaterThan(bottom, table.visibleRect.minY + 1000)
                XCTAssertEqual(table.selectedRow, 0)
                guard benchmark else { continue }
                print("Claude list fullscreen", full, "points", table.visibleRect.size, "moved", table.visibleRect.minY - startY,
                      "step ms p50/p95/max", steps.sorted()[90], steps.sorted()[171], steps.max()!,
                      "interval p95", deltas.sorted()[171], "over 16.7ms", deltas.filter { $0 > 16.7 }.count, "cpu", cpu)
            }
        }
        // Start in the current mode so a normal run needs just one trip
        // into full screen and back with a running terminal.
        let item = ReportRunningSession(key: "claude:echo", title: "Echo", folder: folder.path, provider: "Claude", report: nil)
        XCTAssertTrue(desk.sessions.reserve(item.key))
        try desk.sessions.start(item, command: "exec /bin/cat", environment: env)
        desk.focusEmbedded(item)
        let client = try XCTUnwrap(item.terminal.terminal)
        let measureDisplay = benchmark && client.isUsingMetalRenderer
        let times = OSAllocatedUnfairLock(initialState: (echo: 0.0, frame: 0.0, displayed: 0.0))
        if measureDisplay {
            MetalTerminalRenderer.presentationObserver.withLock { observer in
                observer = { began, displayed in
                    times.withLock {
                        if $0.echo > 0, began >= $0.echo, displayed > 0, $0.displayed == 0 { $0.displayed = displayed }
                    }
                }
            }
        }
        item.terminal.observeOutput {
            times.withLock { $0 = (CACurrentMediaTime(), 0, 0) }
        }
        type(of: client).onFramePresented = {
            times.withLock { if $0.echo > 0 && $0.frame == 0 { $0.frame = CACurrentMediaTime() } }
        }
        defer {
            MetalTerminalRenderer.presentationObserver.withLock { $0 = nil }
            type(of: client).onFramePresented = nil
            desk.sessions.close(item)
        }
        let pid = client.process.shellPid
        let expectMetal = !fallback && MTLCreateSystemDefaultDevice() != nil
        let expectWorker = expectMetal && ProcessInfo.processInfo.environment["SWIFTTERM_METAL_LAYER"] != "0"
        let startsFull = window.styleMask.contains(.fullScreen)
        for full in [startsFull, !startsFull] {
            if window.styleMask.contains(.fullScreen) != full { try transition(toFullScreen: full) }
            try waitForWindow()
            XCTAssertEqual(window.styleMask.contains(.fullScreen), full)
            XCTAssertTrue(window.firstResponder === client)
            XCTAssertEqual(client.process.shellPid, pid)
            XCTAssertEqual(client.isUsingMetalRenderer, expectMetal)
            XCTAssertEqual(client.isUsingRenderLoop, expectWorker)
            func frameContext() -> String {
                let suspended = MainActor.assumeIsolated { client.frameDriver.isVisibilitySuspended }
                return "full \(full), active Space \(window.isOnActiveSpace), key \(window.isKeyWindow), " +
                    "visible \(window.occlusionState.contains(.visible)), app active \(NSApp.isActive), " +
                    "hidden \(client.isHiddenOrHasHiddenAncestor), suspended \(suspended), bounds \(client.visibleRect)"
            }
            var key = [Double](), echo = [Double](), frame = [Double](), displayed = [Double]()
            var firstDisplay: Double?
            for index in 0..<keyCount {
                if benchmark { pump(measureDisplay && index == 0 ? 3 : 0.045) }
                try waitForWindow()
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
                times.withLock { $0 = (0, 0, 0) }
                let start = CACurrentMediaTime()
                try dispatchKey(event)
                key.append((CACurrentMediaTime() - start) * 1000)
                while times.withLock({ $0.frame }) == 0 && CACurrentMediaTime() - start < 1 { pump(0.001) }
                if measureDisplay {
                    while times.withLock({ $0.displayed }) == 0 && CACurrentMediaTime() - start < 0.25 { pump(0.001) }
                }
                let stamp = times.withLock { $0 }
                guard stamp.echo >= start else { return XCTFail("Missing echo: \(stamp) at \(start)") }
                if stamp.displayed >= stamp.echo {
                    displayed.append((stamp.displayed - start) * 1000)
                    if index == 0 { firstDisplay = displayed.last }
                }
                echo.append((stamp.echo - start) * 1000)
                guard stamp.frame >= stamp.echo else {
                    return XCTFail("No terminal redraw after echo. " + frameContext())
                }
                frame.append((stamp.frame - start) * 1000)
            }
            if full, let path = ProcessInfo.processInfo.environment["CCS_TEST_FALLBACK_CAPTURE"] {
                captureWindow(window, to: path)
            }
            guard benchmark else { continue }
            print("Terminal fullscreen", full, "points", client.bounds.size, "metal", client.isUsingMetalRenderer,
                  "p95 ms dispatch/echo/frame", key.sorted()[30], echo.sorted()[30], frame.sorted().dropFirst(frame.count * 95 / 100).first ?? -1,
                  "frames", frame.count)
            if measureDisplay {
                guard displayed.count == keyCount, let firstDisplay else {
                    return XCTFail("Incomplete Metal presentation sample. Record every key including the first after idle.")
                }
                print("Metal presentation fullscreen", full, "count", displayed.count, "ms first/p50/p95/max",
                      firstDisplay, displayed.sorted().dropFirst(displayed.count / 2).first ?? -1,
                      displayed.sorted().dropFirst(displayed.count * 95 / 100).first ?? -1, displayed.max() ?? -1)
            }
        }
        // Exercise the held lock only in the functional check. The benchmark
        // can continue from its current Space without another round trip.
        if !benchmark {
            XCTAssertTrue(window.styleMask.contains(.fullScreen))
            XCTAssertEqual(client.isUsingMetalRenderer, expectMetal)
            let toggle = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
            // A pending drawable holds frameLock. ⌘K must not wait on that lock
            // to detach SwiftTerm or tear down its surface.
            let loop = client.renderLoop
            if expectWorker {
                let worker = try XCTUnwrap(loop)
                let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
                let timedOut = OSAllocatedUnfairLock(initialState: false)
                DispatchQueue.global(qos: .userInitiated).async {
                    worker.frameLock.lock()
                    entered.signal()
                    if release.wait(timeout: .now() + 1) == .timedOut { timedOut.withLock { $0 = true } }
                    worker.frameLock.unlock()
                }
                defer { release.signal() }
                guard entered.wait(timeout: .now() + 2) == .success else { return XCTFail("No render lock") }
                let start = CACurrentMediaTime()
                XCTAssertTrue(window.performKeyEquivalent(with: toggle))
                window.contentView?.layoutSubtreeIfNeeded()
                print("Chooser while frame locked, ms", (CACurrentMediaTime() - start) * 1000)
                XCTAssertFalse(timedOut.withLock { $0 }, "⌘K waited for the pending frame")
            } else {
                XCTAssertTrue(window.performKeyEquivalent(with: toggle))
            }
            pump(0.2)
            XCTAssertTrue(client.window === window && !client.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(table.window === window)
            XCTAssertLessThanOrEqual(client.convert(client.bounds, to: nil).maxX,
                                     table.convert(table.visibleRect, to: nil).minX)
            XCTAssertFalse(window.firstResponder === client)
            client.send(txt: "y")
            pump(0.1)
            XCTAssertTrue(window.performKeyEquivalent(with: toggle))
            pump(0.2)
            XCTAssertTrue(window.firstResponder === client)
            XCTAssertFalse(client.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(client.renderLoop === loop)
            XCTAssertTrue(client.visibleRowsText(0..<2).joined().contains("y"))
            XCTAssertEqual(client.isUsingMetalRenderer, expectMetal)
            try transition(toFullScreen: false)
            XCTAssertEqual(client.isUsingMetalRenderer, expectMetal)
            XCTAssertEqual(client.process.shellPid, pid)
            XCTAssertEqual(client.visibleRowsText(0..<2).joined().filter { $0 == "x" }.count, keyCount * 2)
            return
        }

        // Drive the window's wheel routing through a separate PTY with scrollback.
        type(of: client).onFramePresented = nil
        MetalTerminalRenderer.presentationObserver.withLock { $0 = nil }
        let history = ReportRunningSession(key: "claude:wheel", title: "Scrollback", folder: folder.path,
                                           provider: "Claude", report: nil)
        XCTAssertTrue(desk.sessions.reserve(history.key))
        try desk.sessions.start(history, command: """
            for i in {1..1250}; do print -r -- "• Review changes in folder $i"; done
            exec /bin/cat
            """, environment: env)
        defer { desk.sessions.close(history) }
        desk.focusEmbedded(history)
        let terminal = try XCTUnwrap(history.terminal.terminal)
        let deadline = CACurrentMediaTime() + 6
        while terminal.terminalStateSnapshot().viewportRow < 1000 && CACurrentMediaTime() < deadline { pump(0.02) }
        XCTAssertTrue(terminal.canScroll)
        let update = try sessionRefresh()
        let screenTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let scrollStartsFull = window.styleMask.contains(.fullScreen)
        for full in [scrollStartsFull, !scrollStartsFull] {
            if full != scrollStartsFull { try transition(toFullScreen: full) }
            for showList in [false, true] {
                if (table.window === window) != showList { desk.toggleChooser() }
                history.terminal.focus()
                terminal.scroll(toPosition: 1)
                pump(0.2)
                if showList { update(); pump(0.1) }
                try waitForWindow()
                XCTAssertEqual(table.window === window, showList)
                XCTAssertTrue(window.firstResponder === terminal)
                let rect = terminal.visibleRect
                let point = terminal.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                let location = window.convertPoint(toScreen: point)
                let startRow = terminal.terminalStateSnapshot().viewportRow
                let frames = OSAllocatedUnfairLock(initialState: [Double]())
                let start = CACurrentMediaTime()
                if terminal.isUsingMetalRenderer {
                    MetalTerminalRenderer.presentationObserver.withLock { observer in
                        observer = { began, displayed in
                            if began >= start && displayed > 0 { frames.withLock { $0.append(displayed) } }
                        }
                    }
                }
                defer { MetalTerminalRenderer.presentationObserver.withLock { $0 = nil } }
                var dispatch = [Double]()
                for index in 0..<120 {
                    let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                      wheel1: 32, wheel2: 0, wheel3: 0))
                    wheel.location = CGPoint(x: location.x, y: screenTop - location.y)
                    let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
                    let before = CACurrentMediaTime()
                    window.sendEvent(event)
                    dispatch.append((CACurrentMediaTime() - before) * 1000)
                    if showList && index % 30 == 15 { update() }
                    pump(max(0.0001, 1.0 / 120 - (CACurrentMediaTime() - before)))
                }
                let end = CACurrentMediaTime()
                pump(0.15)
                XCTAssertTrue(available(), "The benchmark window lost visibility during scrolling")
                let moved = startRow - terminal.terminalStateSnapshot().viewportRow
                XCTAssertGreaterThan(moved, 0, "Wheel events did not reach local scrollback")
                print("Terminal wheel fullscreen", full, "sessions", showList, "rows", moved, "events", dispatch.count,
                      "elapsed ms", (end - start) * 1000, "dispatch ms p95/max", dispatch.sorted()[114], dispatch.max()!)
                if terminal.isUsingMetalRenderer {
                    let stamps = frames.withLock { $0 }.filter { $0 <= end }.sorted()
                    let gaps = zip(stamps, stamps.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
                    XCTAssertFalse(gaps.isEmpty, "No consecutive Metal presentations during scrolling")
                    print("Metal wheel fullscreen", full, "sessions", showList, "presented", stamps.count,
                          "interval ms p95/max", gaps.dropFirst(gaps.count * 95 / 100).first ?? -1, gaps.last ?? -1,
                          "over 16.7ms", gaps.filter { $0 > 16.7 }.count)
                }
            }
        }
        if window.styleMask.contains(.fullScreen) { try transition(toFullScreen: false) }
    }
}
