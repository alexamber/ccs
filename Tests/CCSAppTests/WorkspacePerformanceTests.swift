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
        let picker = ReportSessionPicker()
        let window = NSWindow(contentViewController: picker)
        window.styleMask = [.titled, .closable, .resizable]
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 940, height: 660))
        window.center()
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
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
        let scroll = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        picker.useAllSessionsScope()
        let now = Date().timeIntervalSince1970
        let rows = (0..<5000).map { index in
            (Session(id: "saved-\(index)", cwd: "/tmp/project-\(index % 80)", mtime: now - Double(index),
                     title: "Review the implementation of feature \(index) and update the tests", provider: .claude), "")
        }
        var active = Session(id: "waiting", cwd: "/tmp/project", mtime: now, title: "Live session")
        func update() {
            active.status = active.status == "idle" ? "busy" : "idle"
            picker.update(open: [(active, "")], saved: rows, active: nil, remembered: nil, searching: false, selecting: false)
        }
        update()
        XCTAssertEqual(table.numberOfRows, rows.count + 1)
        for full in [false, true] {
            if full { window.toggleFullScreen(nil) }
            // A preceding Spaces test may still be leaving full screen.
            // Wait for this window's actual presentation before measuring.
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline && (window.styleMask.contains(.fullScreen) != full ||
                                        !window.isOnActiveSpace || !window.occlusionState.contains(.visible)) {
                pump(0.03)
            }
            pump(full ? 0.8 : 0.25)
            XCTAssertEqual(window.styleMask.contains(.fullScreen), full)
            guard window.isOnActiveSpace && window.occlusionState.contains(.visible) else {
                return XCTFail("Session picker benchmark window unavailable, full screen = \(full)")
            }
            var steps = [Double](), updates = [Double]()
            for index in 0..<90 {
                let start = CACurrentMediaTime()
                table.scrollRowToVisible(150 + index * 3)
                if index % 10 == 5 {
                    let before = CACurrentMediaTime()
                    update()
                    updates.append((CACurrentMediaTime() - before) * 1000)
                }
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                steps.append((CACurrentMediaTime() - start) * 1000)
                pump(0.003)
            }
            XCTAssertTrue(picker.query.isEmpty)
            XCTAssertEqual(table.numberOfRows, rows.count + 1)
            XCTAssertTrue(table.rows(in: table.visibleRect).contains(417))
            XCTAssertEqual(table.selectedRow, 0)
            print("Claude list fullscreen", full, "step ms p50/p95/max", steps.sorted()[45], steps.sorted()[85], steps.max()!, "update ms median", updates.sorted()[4])
        }
        window.toggleFullScreen(nil)
        pump(1)
    }
}
