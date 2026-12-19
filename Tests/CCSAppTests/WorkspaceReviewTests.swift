import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class WorkspaceReviewTests: XCTestCase {
    private func waitFor(_ predicate: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(4)
        while !predicate() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        return predicate()
    }
    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    func testReadOnlyLanguagesKeepSourceAndRespectCommentsAndStrings() {
        for (ext, word, comment) in [("java", "public", "//"), ("go", "func", "//"), ("js", "const", "//"),
                                      ("ts", "interface", "//"), ("py", "def", "#"), ("bash", "export", "#"),
                                      ("swift", "let", "//"), ("rs", "fn", "//"), ("sql", "SELECT", "--")] {
            let code = word + " \"hello " + comment + " foo\" " + comment + " " + word
            let text = ArtifactTextStyle.render(code, extension: ext)
            XCTAssertEqual(code, text.string)
            func color(_ i: Int) -> NSColor? { text.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor }
            XCTAssertEqual(color(0), .systemPurple, ext)
            XCTAssertEqual(color(word.count + 3), .systemGreen, ext)
            XCTAssertEqual(color(text.length - 1), .secondaryLabelColor, ext)
        }
    }

    func testQueueFiltersAndSanitizesWithoutDiscardingUnsentNotes() {
        let notes = ReviewNotes()
        let source = ReviewSelection(url: URL(fileURLWithPath: "/tmp/code.ts"), location: "Lines 2–3", excerpt: "line\u{1b}[201~\rnext")
        notes.add(source, comment: "explain")
        notes.add(source, comment: "later")
        notes.include(1, false)
        notes.sendSelected { _ in false }
        XCTAssertEqual(notes.notes.count, 2)
        notes.sendSelected { text in
            XCTAssertFalse(text.contains("\u{1b}"))
            XCTAssertFalse(text.contains("\r"))
            XCTAssertFalse(text.contains("later"))
            XCTAssertTrue(text.contains("/tmp/code.ts · Lines 2–3"))
            return true
        }
        XCTAssertEqual(notes.count, 0)
        XCTAssertEqual(notes.notes.first?.comment, "later")
    }

    func testLargeExcerptsStayReadableWithoutPushingTheComposerOffscreen() throws {
        _ = NSApplication.shared
        let excerpt = String(repeating: "def example(): return 42\n", count: 1000)
        let selection = ReviewSelection(url: URL(fileURLWithPath: "/tmp/example.py"), location: "Lines 1–1000", excerpt: excerpt)
        let panel = ReviewNotesPanel(notes: ReviewNotes(), selection: selection)
        let children = views(panel.view)
        let preview = try XCTUnwrap(children.compactMap { $0 as? NSTextView }.first)
        XCTAssertEqual(preview.string, excerpt)
        XCTAssertFalse(preview.isEditable)
        XCTAssertLessThan(panel.preferredContentSize.height, 220)
        let field = try XCTUnwrap(children.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Add a comment" })
        XCTAssertTrue(field.visibleRect.height > 0)
    }

    func testLinesAndPagedNavigation() throws {
        _ = NSApplication.shared
        XCTAssertEqual(SourceLines(String(repeating: "wide", count: 500) + "\nend").starts, [0, 2001])
        let lines = SourceLines("🙂a\r\nb\nc")
        XCTAssertEqual(lines.starts, [0, 5, 7])
        XCTAssertEqual(lines.index(at: 4), 0)
        XCTAssertEqual(lines.index(at: 5), 1)
        var prefix = SourceLinePrefix()
        prefix.advance("one\r")
        prefix.advance("\ntwo\r\n")
        XCTAssertEqual(prefix.breaks, 2)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let row = "second instance\n"
        let content = String(repeating: row, count: 16000)
        try content.write(to: url, atomically: true, encoding: .utf8)
        let view = TextArtifactPreview()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.orderBack(nil)
        defer { panel.close() }
        let text = try XCTUnwrap(views(view).compactMap { $0 as? NSTextView }.first)
        let gutter = try XCTUnwrap(views(view).compactMap { $0 as? SourceLineGutter }.first)
        let page = 7, capacity = TextArtifactPage.capacity
        let start = page * capacity + capacity - 4
        let excerpt = (content as NSString).substring(with: NSRange(location: start, length: 10))
        let selection = ReviewSelection(url: url, location: "test", excerpt: excerpt,
                                        anchor: .init(section: Int64(page), offset: capacity - 4, rendered: false))
        view.show(url)
        view.setComments([selection])
        view.navigate(to: selection)
        XCTAssertTrue(waitFor { gutter.firstNumber == page * capacity / row.utf16.count + 1 && text.selectedRange().length == 10 },
                      "first=\(String(describing: gutter.firstNumber)) length=\(text.string.utf16.count) selection=\(text.selectedRange()) labels=\(views(view).compactMap { ($0 as? NSTextField)?.stringValue })")
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), excerpt)
        let layout = try XCTUnwrap(text.layoutManager)
        let glyphs = layout.glyphRange(forCharacterRange: text.selectedRange(), actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: try XCTUnwrap(text.textContainer))
        XCTAssertTrue(text.visibleRect.intersects(box.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)))
        XCTAssertEqual(gutter.markers, [capacity / row.utf16.count - 1: 0])
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        try "File replaced".write(to: url, atomically: true, encoding: .utf8)
        view.navigate(to: selection)
        XCTAssertTrue(waitFor { text.string == "File replaced" && text.selectedRange().length == 0 })
        XCTAssertTrue(gutter.markers.isEmpty)
    }

    func testTreeSelectionAndRealTerminalDelivery() throws {
        _ = NSApplication.shared
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = sandbox.appendingPathComponent("Orbit")
        let src = home.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let file = src.appendingPathComponent("feature.py")
        let code = "# Example\ndef do_work():\n    return 17\n\ndef other():\n    return 17\n"
        try code.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("loop"), withDestinationURL: home)
        XCTAssertEqual(try WorkspaceFileTree.list(home, depth: 0).map(\.url.lastPathComponent), ["src"])
        for path in ["src/models.ts", "src/setup.sh", "README.md", "settings.json"] {
            try "".write(to: home.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        let command = home.appendingPathComponent("claude")
        try """
        #!/bin/sh
        /bin/stty raw -echo
        printf '\\033[?2004h❯ Please review'
        exec /bin/cat > captured
        """.write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        let env = ["PATH": home.path + ":/usr/bin:/bin", "HOME": home.path]
        let desk = ReportDesk(engine: Engine(environment: { env }))
        defer { _ = desk.prepareForTermination {} }
        let row = Session(id: "old", cwd: home.path, provider: .claude)
        var settings = Settings()
        settings.newProvider = .codex
        desk.applySettings(settings)
        desk.openTerminal(folder: home, screen: try XCTUnwrap(NSScreen.main), destination: .launch(.new(.fresh(row)), attachHere: false))
        XCTAssertTrue(waitFor { desk.displayedSession != nil })
        let item = try XCTUnwrap(desk.displayedSession)
        XCTAssertTrue(item.key.hasPrefix("claude:"))
        let term = try XCTUnwrap(item.terminal.terminal)
        XCTAssertTrue(waitFor { term.visibleRowsText(0..<1).first?.contains("Please review") == true })
        let win = try XCTUnwrap(desk.header.window)
        let root = try XCTUnwrap(win.contentView)
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let rail = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceRail }.first)
        let tree = try XCTUnwrap(views(rail).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Files" })
        tree.performClick(nil)
        XCTAssertFalse(browser.isHidden)
        XCTAssertEqual(browser.section, .files)
        XCTAssertEqual(rail.selected, .files)
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? NSTableView }.first)
        let search = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        XCTAssertTrue(waitFor { table.numberOfRows >= 2 })
        func choose() {
            XCTAssertTrue(browser.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        }
        choose()
        XCTAssertTrue(waitFor { table.numberOfRows >= 8 })
        search.stringValue = "feature"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(table.numberOfRows, 1)
        let writer = try XCTUnwrap(browser.tableView(table, pasteboardWriterForRow: 0))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([writer]))
        let dragged = try XCTUnwrap(ReportEmbeddedTerminal.filePaths(from: board))
        XCTAssertEqual(URL(fileURLWithPath: dragged).resolvingSymlinksInPath(), file.resolvingSymlinksInPath())
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"] {
            win.setContentSize(NSSize(width: 720, height: 480))
            captureWindow(win, to: path + ".filter.png")
        }
        table.layoutSubtreeIfNeeded()
        let result = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(waitFor { self.views(result).contains { ($0 as? NSTextField)?.stringValue == "src" } },
                      "Filtered row: " + (result.accessibilityLabel() ?? "missing"))
        browser.cancelOperation(nil)
        XCTAssertTrue(search.stringValue.isEmpty)
        XCTAssertFalse(browser.isHidden)
        table.selectRowIndexes([1], byExtendingSelection: false)
        choose()
        let reader = try XCTUnwrap(views(root).compactMap { $0 as? TextArtifactPreview }.first)
        let text = try XCTUnwrap(views(reader).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(waitFor { text.string == code })
        XCTAssertFalse(text.isEditable)
        XCTAssertFalse(browser.isHidden)
        tree.performClick(nil)
        XCTAssertTrue(browser.isHidden)
        XCTAssertNil(rail.selected)
        XCTAssertTrue(win.firstResponder === term)
        tree.performClick(nil)
        XCTAssertFalse(browser.isHidden)
        XCTAssertEqual(browser.section, .files)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"] {
            win.setContentSize(NSSize(width: 1080, height: 600))
            captureWindow(win, to: path + ".workspace.png")
        }
        win.makeFirstResponder(text)
        desk.bringForward()
        XCTAssertTrue(win.firstResponder === term)
        win.makeFirstResponder(search)
        desk.bringForward()
        XCTAssertTrue(browser.hasFocus)
        win.makeFirstResponder(text)
        text.setSelectedRange((code as NSString).range(of: "return 17"))
        let comment = try XCTUnwrap(views(reader).compactMap { $0 as? NSButton }.first { $0.title == "Comment" })
        XCTAssertTrue(comment.isEnabled)
        XCTAssertFalse(comment.isHidden)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"] {
            captureWindow(win, to: path + ".selection.png")
        }
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "M", charactersIgnoringModifiers: "M",
            isARepeat: false, keyCode: 46))
        XCTAssertTrue(win.performKeyEquivalent(with: shortcut))
        func commentField() -> NSTextField? {
            NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Add a comment" }
        }
        XCTAssertTrue(waitFor { commentField() != nil })
        let input = try XCTUnwrap(commentField())
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"], let popup = input.window {
            captureWindow(popup, to: path + ".composer.png")
        }
        input.stringValue = "Explain this number"
        XCTAssertTrue(input.sendAction(input.action, to: input.target))
        XCTAssertEqual(item.notes.count, 1)
        XCTAssertEqual(item.notes.notes.first?.selection.location, "Line 3")
        XCTAssertTrue(waitFor { commentField() == nil })
        XCTAssertTrue(comment.isHidden)
        XCTAssertTrue(win.firstResponder === term)
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"] {
            captureWindow(win, to: path + ".queued.png")
        }
        let queue = try XCTUnwrap(views(root).compactMap { $0 as? NSButton }.first { $0.title == "1 comment" })
        let gutter = try XCTUnwrap(views(reader).compactMap { $0 as? SourceLineGutter }.first)
        XCTAssertEqual(gutter.markers, [2: 0])
        let layout = try XCTUnwrap(text.layoutManager)
        let glyph = layout.glyphIndexForCharacter(at: (code as NSString).range(of: "return 17").location)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = text.convert(NSPoint(x: 0, y: line.midY + text.textContainerOrigin.y), to: nil).y
        let x = gutter.convert(NSPoint(x: 9, y: 0), to: nil).x
        gutter.displayIfNeeded()
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y),
            modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        gutter.mouseDown(with: click)
        func action(_ label: String) -> NSButton? {
            NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSButton }
                .first { $0.accessibilityLabel() == label }
        }
        XCTAssertTrue(waitFor { action("Edit comment") != nil })
        let edit = try XCTUnwrap(action("Edit comment"))
        if let path = ProcessInfo.processInfo.environment["CCS_TEST_REVIEW_CAPTURE"], let panel = edit.window {
            captureWindow(panel, to: path)
        }
        let include = try XCTUnwrap(action("Include feature.py · Line 3 in next prompt"))
        include.performClick(nil)
        XCTAssertEqual(item.notes.count, 0)
        edit.performClick(nil)
        let editor = try XCTUnwrap(commentField())
        XCTAssertEqual(editor.stringValue, "Explain this number")
        editor.stringValue = "Explain this number please"
        XCTAssertTrue(editor.sendAction(editor.action, to: editor.target))
        XCTAssertEqual(item.notes.count, 0)
        XCTAssertEqual(item.notes.notes.first?.comment, "Explain this number please")
        try XCTUnwrap(action("Include feature.py · Line 3 in next prompt")).performClick(nil)
        XCTAssertEqual(item.notes.count, 1)
        let jumpLabel = "Go to feature.py · Line 3"
        try XCTUnwrap(action(jumpLabel)).performClick(nil)
        XCTAssertTrue(waitFor { win.firstResponder === text && text.selectedRange() == (code as NSString).range(of: "return 17") })
        table.selectRowIndexes([2], byExtendingSelection: false)
        choose()
        XCTAssertTrue(waitFor { win.title == "models.ts" })
        queue.performClick(nil)
        XCTAssertTrue(waitFor { action(jumpLabel) != nil })
        try XCTUnwrap(action(jumpLabel)).performClick(nil)
        XCTAssertTrue(waitFor { win.title == "feature.py" && (win.firstResponder as? NSTextView)?.selectedRange() == (code as NSString).range(of: "return 17") })
        let newGutter = try XCTUnwrap(views(root).compactMap { $0 as? SourceLineGutter }.first)
        XCTAssertEqual(newGutter.markers, [2: 0])
        desk.bringForward()
        XCTAssertTrue(win.firstResponder === term)
        func enter(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: win.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        }
        XCTAssertFalse(item.terminal.attachNotes(item.notes, for: try enter(.shift)))
        XCTAssertEqual(item.notes.count, 1)
        NSApp.sendEvent(try enter([]))
        let captured = home.appendingPathComponent("captured")
        XCTAssertTrue(waitFor { (try? String(contentsOf: captured))?.contains("Explain this number please") == true })
        let payload = try String(contentsOf: captured)
        XCTAssertTrue(payload.hasPrefix("\u{1b}[200~"))
        XCTAssertTrue(payload.contains("return 17"))
        XCTAssertTrue(payload.hasSuffix("\u{1b}[201~\r"), payload.debugDescription)
        XCTAssertEqual(item.notes.count, 0)
        XCTAssertTrue(newGutter.markers.isEmpty)
        XCTAssertTrue(item.terminal.pasteFiles(from: board))
        term.send(txt: "!")
        let pasted = "\u{1b}[200~" + dragged + "\u{1b}[201~!"
        XCTAssertTrue(waitFor { (try? String(contentsOf: captured)) == payload + pasted })
        XCTAssertEqual(try String(contentsOf: file), code)
    }
}
