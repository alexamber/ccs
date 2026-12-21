import AppKit
import XCTest
@testable import CCSApp

final class ReportDocumentTests: XCTestCase {
    private func waitForText(_ expected: String, in web: ReportDocumentView) throws {
        let until = Date().addingTimeInterval(6)
        var last: String?
        repeat {
            let read = expectation(description: "Read document")
            web.evaluateJavaScript("document.body.innerText.trim()") { value, _ in last = value as? String; read.fulfill() }
            wait(for: [read], timeout: 3)
            if last == expected { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        } while Date() < until
        XCTFail("Expected \(expected), got \(last ?? "(none)")")
    }

    func testRenderedHTMLSelectionQueuesJumpsAndReachesOnlyItsOwnTerminal() throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(policy) }
        func pump(_ ready: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while !ready() && Date() < end {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true),
                   ![.keyDown, .leftMouseDown, .scrollWheel].contains(event.type) {
                    NSApp.sendEvent(event)
                }
                NSApp.updateWindows()
            }
            return ready()
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let desk = ReportDesk(engine: Engine(environment: { env }))
        defer { _ = desk.prepareForTermination {} }
        let html = dir.appendingPathComponent("Decisions.html")
        let markdown = dir.appendingPathComponent("Plan.md")
        try """
            <style>body{padding:42px;font:18px system-ui}p{line-height:1.6}</style>
            <h1>Review the release</h1>
            <p>Interview notes</p><p id="quote">Interview <b>notes</b></p>
            <input id="private" value="Private input">
            """.write(to: html, atomically: true, encoding: .utf8)
        try "# Scope\n\nCheck **the roadmap**.".write(to: markdown, atomically: true, encoding: .utf8)
        let item = ReportRunningSession(key: "codex:review", title: "Review release notes", folder: dir.path, provider: "Codex", report: html)
        item.metadata = item.target.session
        item.metadata?.status = "idle"
        let sink = dir.appendingPathComponent("input.log")
        XCTAssertTrue(desk.sessions.reserve(item.key))
        try desk.sessions.start(item, command: "/bin/stty raw -echo; printf '\\033[?2004h› Please review'; exec /bin/cat > '\(sink.path)'", environment: env)
        XCTAssertTrue(desk.open(html, nearby: [markdown], origin: item.key))
        let window = try XCTUnwrap(desk.header.window)
        window.setContentSize(NSSize(width: 1220, height: 620))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func windows() -> [NSView] { NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views) }
        func field() -> NSTextField? {
            windows().compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Add a comment" }
        }
        let web = try XCTUnwrap(views(root).compactMap { $0 as? ReportDocumentView }.first)
        XCTAssertTrue(pump { window.isKeyWindow && web.title != nil && !web.isLoading && item.hasDraft })
        XCTAssertTrue(desk.header.session.toolTip?.contains("Unsent draft") == true)
        let capture = ProcessInfo.processInfo.environment["CCS_TEST_HTML_REVIEW_CAPTURE"]
        if capture != nil {
            desk.toggleChooser()
            root.layoutSubtreeIfNeeded()
        }
        window.makeFirstResponder(web)
        let selected = expectation(description: "Select text after WebKit finished loading")
        web.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('quote')); getSelection().toString()") { value, error in
            XCTAssertNil(error)
            XCTAssertEqual(value as? String, "Interview notes")
            selected.fulfill()
        }
        wait(for: [selected], timeout: 2)
        XCTAssertTrue(pump { web.review.canBegin })
        let button = web.review.button
        guard !button.isHidden else { return XCTFail("No Comment button on rendered text") }
        XCTAssertTrue(button.superview === web.superview)
        XCTAssertTrue(web.frame.contains(button.frame))
        XCTAssertTrue(root.hitTest(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: root)) === button)
        if let capture {
            captureWindow(window, to: capture)
            XCTAssertFalse(button.isHidden)
        }
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "M", charactersIgnoringModifiers: "M",
            isARepeat: false, keyCode: 46))
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let down = try click(.leftMouseDown)
        NSApp.postEvent(try click(.leftMouseUp), atStart: true)
        let hit = try XCTUnwrap(root.hitTest(root.convert(center, from: nil)))
        XCTAssertTrue(hit === button)
        XCTAssertTrue(button.target === web.review)
        XCTAssertEqual(button.action, #selector(HTMLReview.begin))
        NSApp.sendEvent(down)
        XCTAssertTrue(pump { field() != nil }, "After mouse up, window key \(window.isKeyWindow), button visible \(!button.isHidden), highlighted \(button.isHighlighted)")
        let input = try XCTUnwrap(field())
        input.stringValue = "Summarize for the team"
        XCTAssertTrue(input.sendAction(input.action, to: input.target))
        XCTAssertTrue(waitForUI { field() == nil && button.isHidden })
        let note = try XCTUnwrap(item.notes.notes.first?.selection)
        XCTAssertEqual(note.excerpt, "Interview notes")
        XCTAssertEqual(note.url, html)
        XCTAssertNotNil(note.htmlRange)
        XCTAssertEqual(try JSONDecoder().decode(ReviewSelection.self, from: JSONEncoder().encode(note)), note)
        XCTAssertEqual(try String(contentsOf: sink), "")

        XCTAssertTrue(desk.open(markdown, nearby: [], origin: item.key))
        let reader = try XCTUnwrap(views(root).compactMap { $0 as? TextArtifactPreview }.first)
        let text = try XCTUnwrap(views(reader).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Artifact text" })
        XCTAssertTrue(waitForUI { text.string.contains("Check the roadmap") })
        window.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of: "the roadmap"))
        XCTAssertTrue(reader.canBeginComment)
        desk.reviewComments()
        func jump() -> NSButton? {
            windows().compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Go to " + note.title }
        }
        XCTAssertTrue(waitForUI { jump() != nil })
        try XCTUnwrap(jump()).performClick(nil)
        let reopened = try XCTUnwrap(views(root).compactMap { $0 as? ReportDocumentView }.first)
        XCTAssertTrue(waitForUI { !reopened.review.button.isHidden })
        let checked = expectation(description: "Restored second occurrence, including inline markup")
        reopened.evaluateJavaScript("getSelection().toString() + ':' + getSelection().anchorNode.id") { value, _ in
            XCTAssertEqual(value as? String, "Interview notes:quote")
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
        window.makeFirstResponder(reopened)
        XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
        XCTAssertTrue(waitForUI { field() != nil })
        try XCTUnwrap(windows().compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Cancel" }).performClick(nil)
        XCTAssertTrue(waitForUI { field() == nil })
        reopened.evaluateJavaScript("document.getElementById('private').focus(); document.getElementById('private').select()")
        XCTAssertTrue(waitForUI { reopened.review.button.isHidden })
        item.terminal.focus()
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(item.terminal.attachNotes(item.notes, for: enter))
        XCTAssertTrue(waitForUI { (try? String(contentsOf: sink))?.contains("Summarize for the team") == true })
        let payload = try String(contentsOf: sink)
        XCTAssertTrue(payload.contains("Interview notes"))
        XCTAssertFalse(payload.contains("Private input"))
        XCTAssertEqual(item.notes.count, 0)
    }

    func testDependencyChecksStayInsideReportDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = folder.appendingPathComponent("report.html")
        let style = folder.appendingPathComponent("main.css")
        let outside = root.appendingPathComponent("outside.js")
        let linked = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: root)
        let paths = [style.absoluteString + "?v=1", outside.absoluteString, linked.appendingPathComponent("outside.js").absoluteString]
        let before = ReportAssets(paths, for: document)
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        XCTAssertEqual(before, ReportAssets(paths, for: document))
        try "h1 {color:red}".write(to: style, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(before, ReportAssets(paths, for: document))
        XCTAssertEqual(ReportAssets(Array(repeating: style.absoluteString, count: 100), for: document).addresses.count, 32)
    }

    func testHTMLUpdatesWhenOnlyTheScriptChanges() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("report.html")
        let script = directory.appendingPathComponent("chart.js")
        try "<body><script src='chart.js'></script></body>".write(to: file, atomically: true, encoding: .utf8)
        try "document.body.innerText = 'first'".write(to: script, atomically: true, encoding: .utf8)
        let web = ReportDocumentView()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = web
        panel.orderBack(nil)
        defer { panel.close() }
        web.show(url: file)
        try waitForText("first", in: web)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        try "document.body.innerText = 'updated'".write(to: script, atomically: true, encoding: .utf8)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in web.refreshIfChanged() }
        defer { timer.invalidate() }
        try waitForText("updated", in: web)
    }

    func testLocalNavigationAtomicEditsAndReplacementBySymlink() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Overview.html"), sibling = directory.appendingPathComponent("Details.html")
        let markup = "<a id='ref' href='Details.html'>Details</a>"
        try markup.write(to: url, atomically: true, encoding: .utf8)
        try "<p>Other file</p>".write(to: sibling, atomically: true, encoding: .utf8)

        let web = ReportDocumentView(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = web; window.orderFront(nil)
        defer { window.close() }
        web.show(url: url)
        try waitForText("Details", in: web)
        let selected = expectation(description: "Companion routed to the artifact selector")
        web.onSelectArtifact = { target in
            XCTAssertEqual(target.lastPathComponent, sibling.lastPathComponent); selected.fulfill(); return true
        }
        web.evaluateJavaScript("document.querySelector('#ref').click()")
        wait(for: [selected], timeout: 3)
        try waitForText("Details", in: web)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: sibling)
        web.refreshIfChanged()
        try waitForText("", in: web)
        try FileManager.default.removeItem(at: url)
        try "<p>Returned</p>".write(to: url, atomically: true, encoding: .utf8)
        web.refreshIfChanged()
        try waitForText("Returned", in: web)
        try "<p>Updated</p>".write(to: url, atomically: true, encoding: .utf8)
        web.refreshIfChanged()
        try waitForText("Updated", in: web)
    }
}
