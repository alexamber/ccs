import AppKit
import PDFKit
import Quartz
import XCTest
import CCSCore
@testable import CCSApp

final class TextArtifactPreviewTests: XCTestCase {
    func testSourceComparisonShowsOnlyChangesInReadingOrderAndBoundsLargeRewrites() {
        let changes = ArtifactChanges(before: "one\nold\nthree\nlast", after: "one\nnew\nthree")
        XCTAssertEqual(changes.lines.map(\.text), ["old", "new", "last"])
        XCTAssertEqual(changes.lines.map(\.added), [false, true, false])
        XCTAssertEqual(changes.lines.map(\.number), [2, 2, 4])
        XCTAssertTrue(ArtifactChanges(before: "same", after: "same").lines.isEmpty)
        let large = ArtifactChanges(before: "a", after: String(repeating: "line\n", count: 1500))
        XCTAssertTrue(large.lines.isEmpty)
        XCTAssertTrue(large.summary.contains("too many lines"))
    }

    func testReadingPositionSurvivesHidingAndReopeningButIgnoresAReplacement() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = physicalPath(FileManager.default.temporaryDirectory.path)
        let file = URL(fileURLWithPath: root).appendingPathComponent(suite + ".md")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let source = (0..<180).map { "## Entry \($0)\n\nA decision about the design.\n" }.joined(separator: "\n")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let preview = ArtifactDocumentPreview()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 650, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = preview
        panel.orderBack(nil)
        defer { panel.close() }
        func open(_ bookmark: TopicReadingHistory.Bookmark? = nil) throws -> NSTextView {
            preview.show(file, restoring: bookmark)
            let reader = try XCTUnwrap(preview.reader)
            let scroll = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSScrollView }.first)
            let text = try XCTUnwrap(scroll.documentView as? NSTextView)
            let deadline = Date().addingTimeInterval(4)
            while text.string.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            XCTAssertFalse(text.string.isEmpty)
            return text
        }
        let text = try open()
        text.scroll(NSPoint(x: 0, y: 1200))
        let mark = try XCTUnwrap(preview.reader?.readingBookmark)
        XCTAssertTrue(mark.rendered)
        XCTAssertGreaterThan(mark.offset, 120)
        preview.isHidden = true
        XCTAssertEqual(preview.reader?.readingBookmark, mark)
        preview.isHidden = false
        let history = TopicReadingHistory(defaults: defaults)
        history.remember(.init(document: file, source: false, visible: true, bookmark: mark), in: root)
        let reopened = TopicReadingHistory(defaults: defaults)
        XCTAssertEqual(reopened.lastDocumentNames[root], file.lastPathComponent)
        let saved = try XCTUnwrap(reopened.place(in: root, candidates: [file])?.bookmark)
        XCTAssertEqual(saved, mark)
        _ = try open(saved)
        XCTAssertEqual(try XCTUnwrap(preview.reader?.readingBookmark).offset, mark.offset, accuracy: 1)
        try source.replacingOccurrences(of: "design", with: "layout").write(to: file, atomically: true, encoding: .utf8)
        _ = try open(saved)
        XCTAssertEqual(preview.reader?.readingBookmark?.offset, 0)
    }

    func testReplacementOffersComparisonWithoutOverwritingSelection() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try "before".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let preview = TextArtifactPreview()
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 410), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = preview
        window.orderBack(nil)
        defer { window.close() }
        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let text = try XCTUnwrap(views(preview).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Artifact text" })
        let review = try XCTUnwrap(views(preview).compactMap { $0 as? NSButton }.first { $0.title == "Review changes…" })
        preview.show(url)
        XCTAssertTrue(wait { text.string == "before" })
        text.setSelectedRange(NSRange(location: 1, length: 3))
        preview.checkForChanges()
        XCTAssertTrue(review.isHidden)
        try "after!".write(to: url, atomically: true, encoding: .utf8)
        preview.checkForChanges()
        XCTAssertFalse(review.isHidden)
        XCTAssertEqual(text.string, "before")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 1, length: 3))
        review.performClick(nil)
        XCTAssertTrue(wait { window.attachedSheet != nil })
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = views(try XCTUnwrap(sheet.contentView))
        XCTAssertTrue(content.compactMap { ($0 as? NSTextView)?.string }.contains { $0.contains("− 1  before") && $0.contains("+ 1  after!") })
        try XCTUnwrap(content.compactMap { $0 as? NSButton }.first { $0.title == "Reload" }).performClick(nil)
        XCTAssertTrue(wait { text.string == "after!" })
        XCTAssertTrue(review.isHidden)
        try FileManager.default.removeItem(at: url)
        preview.checkForChanges()
        XCTAssertFalse(review.isEnabled)
        XCTAssertEqual(text.string, "after!")
    }

    func testPDFRefreshKeepsThePageAndZoom() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        func write(_ count: Int) throws {
            let document = PDFDocument()
            for index in 0..<count { document.insert(PDFPage(), at: index) }
            try XCTUnwrap(document.dataRepresentation()).write(to: file, options: .atomic)
        }
        try write(3)
        let preview = ArtifactDocumentPreview(frame: NSRect(x: 0, y: 0, width: 600, height: 340))
        preview.show(file)
        let pdf = try XCTUnwrap(preview.subviews.first as? PDFView)
        preview.setZoom(1.5)
        let zoom = pdf.scaleFactor
        pdf.go(to: try XCTUnwrap(pdf.document?.page(at: 1)))
        XCTAssertEqual(pdf.currentPage, pdf.document?.page(at: 1))
        try write(4)
        preview.checkForChanges()
        XCTAssertEqual(pdf.document?.pageCount, 4)
        XCTAssertEqual(pdf.currentPage, pdf.document?.page(at: 1))
        XCTAssertEqual(pdf.scaleFactor, zoom, accuracy: 0.01)
    }

    func testIdleRefreshWaitsForInteractionAndKeepsReviewAvailable() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = (0..<120).map { "Line \($0)" }.joined(separator: "\n\n")
        try source.write(to: url, atomically: true, encoding: .utf8)
        let preview = ArtifactDocumentPreview()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = preview
        panel.orderBack(nil)
        defer { panel.close() }
        func wait(_ ready: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return ready()
        }
        preview.show(url)
        let reader = try XCTUnwrap(preview.reader)
        let scroll = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertTrue(wait { text.string.contains("Line 119") })
        text.scroll(NSPoint(x: 0, y: 600))
        let top = try XCTUnwrap(reader.readingBookmark).offset
        text.setSelectedRange(NSRange(location: 1, length: 3))
        try (source + "\n\nNew paragraph").write(to: url, atomically: true, encoding: .utf8)
        preview.checkForChanges()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(text.string.contains("New paragraph"))
        text.setSelectedRange(NSRange(location: 0, length: 0))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        preview.checkForChanges()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(text.string.contains("New paragraph"))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertTrue(wait { preview.checkForChanges(); return text.string.contains("New paragraph") })
        XCTAssertEqual(try XCTUnwrap(reader.readingBookmark).offset, top, accuracy: 1)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let review = try XCTUnwrap(views(preview).compactMap { $0 as? NSButton }.first { $0.title == "Review changes…" })
        XCTAssertFalse(review.isHidden)
        review.performClick(nil)
        XCTAssertTrue(wait { panel.attachedSheet != nil })
        let content = views(try XCTUnwrap(panel.attachedSheet?.contentView))
        XCTAssertTrue(content.compactMap { ($0 as? NSTextView)?.string }.contains { $0.contains("New paragraph") })
        try XCTUnwrap(content.compactMap { $0 as? NSButton }.first { $0.title == "Done" }).performClick(nil)
        XCTAssertTrue(wait { review.isHidden })
    }

    func testCommentContextMenuAndMarkerPreferIncludedSelectionOnSameLine() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".py")
        let source = "answer = 42\n"
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let preview = TextArtifactPreview()
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 530, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = preview
        window.orderBack(nil)
        defer { window.close() }
        var selection: ReviewSelection?
        preview.onComment = { value, _ in selection = value }
        preview.show(url)
        let text = try XCTUnwrap(preview.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        let gutter = try XCTUnwrap(preview.subviews.compactMap { $0 as? SourceLineGutter }.first)
        let deadline = Date().addingTimeInterval(4)
        while text.string.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        func commentMenu() -> NSMenu? { preview.textView(text, menu: NSMenu(), for: event, at: 9) }
        XCTAssertNil(commentMenu()?.item(withTitle: "Add Comment"))
        window.makeFirstResponder(text)
        text.setSelectedRange((source as NSString).range(of: "42"))
        preview.updateCommentButton()
        let item = try XCTUnwrap(commentMenu()?.item(withTitle: "Add Comment"))
        XCTAssertEqual(item.keyEquivalentModifierMask, [.shift, .command])
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let note = try XCTUnwrap(selection)
        XCTAssertEqual(note.excerpt, "42")
        preview.setComments([note, note], excluded: [0])
        XCTAssertEqual(gutter.markers, [0: 1])
        preview.setComments([note, note], excluded: [0, 1])
        XCTAssertEqual(gutter.markers, [0: 0])
        preview.canComment = { false }
        XCTAssertNil(commentMenu()?.item(withTitle: "Add Comment"))
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(try String(contentsOf: url), source)
    }

    func testBoundariesAndReplacement() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: path) }
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
            let count = TextArtifactPage.capacity / (encoding == .utf8 ? 1 : 2) - 1
            let value = String(repeating: "x", count: count) + "📎end"
            var data = Data()
            if encoding == .utf16LittleEndian { data.append(contentsOf: [0xff, 0xfe]) }
            if encoding == .utf16BigEndian { data.append(contentsOf: [0xfe, 0xff]) }
            data.append(try XCTUnwrap(value.data(using: encoding)))
            try data.write(to: path)
            let first = try TextArtifactPage.read(path, page: 0), last = try TextArtifactPage.read(path, page: .max)
            XCTAssertEqual(first.text + last.text, value)
            XCTAssertEqual(last.index, 1)
        }
        try Data().write(to: path)
        XCTAssertEqual(try TextArtifactPage.read(path, page: .max).text, "")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/dev/zero")
        XCTAssertThrowsError(try TextArtifactPage.read(path, page: 0))
    }

    func testMarkdownIsStyledSelectableAndSearchable() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".MD")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = "# Heading\nA **strong** word and some `code`."
        try source.write(to: url, atomically: true, encoding: .utf8)
        let content = ArtifactDocumentPreview()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content; window.orderBack(nil)
        defer { window.close() }
        content.show(url)
        let reader = try XCTUnwrap(content.reader)
        let scroll = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSScrollView }.first)
        let view = try XCTUnwrap(scroll.documentView as? NSTextView)
        let deadline = Date().addingTimeInterval(4)
        while view.string.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(view.string, "Heading\nA strong word and some code.")
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
        let storage = try XCTUnwrap(view.textStorage)
        let heading = try XCTUnwrap(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        let body = try XCTUnwrap(storage.attribute(.font, at: 10, effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(heading.pointSize, body.pointSize)
        let format = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSSegmentedControl }.first)
        format.selectedSegment = 1
        XCTAssertTrue(format.sendAction(format.action!, to: format.target))
        while view.string != source && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(view.string, source)
        reader.findOnPage()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(reader.finding)
        let mark = try XCTUnwrap(reader.readingBookmark)
        XCTAssertFalse(mark.rendered)
        reader.show(url, restoring: mark)
        while reader.readingBookmark == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(view.string, source)
        XCTAssertEqual(reader.readingBookmark?.rendered, false)
        XCTAssertTrue(ArtifactDocumentPreview.supportedExtensions.isSuperset(of: ["md", "txt", "json", "log", "csv", "pdf"]))
    }

    func testMarkdownBlocksAndTopicLinks() throws {
        let base = URL(fileURLWithPath: "/tmp/example", isDirectory: true)
        let source = """
        # Decisions

        1. Read [brief](notes/BRIEF.md)
        2. Compare **options**

        ```swift
        let plan = 2
        ```
        """
        let rendered = try MarkdownArtifact.render(source, base: base)
        XCTAssertTrue(rendered.string.hasPrefix("Decisions\n1. Read brief\n2. Compare options"))
        XCTAssertTrue(rendered.string.contains("let plan = 2"))
        XCTAssertFalse(rendered.string.contains("```"))
        let text = rendered.string as NSString
        let link = rendered.attribute(.link, at: text.range(of: "brief").location, effectiveRange: nil) as? URL
        XCTAssertEqual(link?.path, "/tmp/example/notes/BRIEF.md")
    }

    func testLargeMarkdownKeepsCodeRowsTablesAndWordSeparatorsAcrossWindows() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        let nominal = 64 * 1024
        let lead = String(repeating: "Notes.\n\n", count: (nominal - 448) / 8)
        let tail = String(repeating: "More notes.\n\n", count: 22_000)
        for block in ["```swift\n" + String(repeating: "let value = 12\n", count: 600) + "```\n",
                      "| Item | Count |\n| --- | --- |\n" + String(repeating: "| Value | 12 |\n", count: 600),
                      String(repeating: "next word ", count: 700) + "\n"] {
            try (lead + block + "\n" + tail).write(to: file, atomically: true, encoding: .utf8)
            let source = try TextArtifactPage.Source(file, singleSmallDocument: true)
            let a = try source.renderMarkdown(source.read(0), base: nil)
            let b = try source.renderMarkdown(source.read(1), base: nil)
            let joined = a.string + b.string
            if block.hasPrefix("```") {
                XCTAssertEqual(joined.components(separatedBy: "let value = 12").count - 1, 600)
                XCTAssertFalse(joined.contains("12let"))
                let font = try XCTUnwrap(b.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)
                XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
            } else if block.hasPrefix("|") {
                XCTAssertEqual(joined.components(separatedBy: "Value").count - 1, 600)
                let style = try XCTUnwrap(b.attribute(.paragraphStyle, at: 1, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertTrue(style.textBlocks.contains { $0 is NSTextTableBlock })
            } else {
                XCTAssertFalse(joined.contains("wordnext"))
                XCTAssertEqual(joined.components(separatedBy: "next word").count - 1, 700)
            }
        }
    }

    func testContinuousScrollAndWholeFileFindAcrossBufferBoundaries() throws {
        _ = NSApplication.shared
        let capacity = TextArtifactPage.capacity
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        var bytes = Data(String(repeating: "line of searchable text\n", count: 8000).utf8)
        let query = "UNIQUE match"
        bytes.replaceSubrange((capacity * 6 - 4)..<(capacity * 6 - 4 + query.utf8.count), with: query.utf8)
        try bytes.write(to: file)
        let reader = TextArtifactPreview()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = reader; panel.orderBack(nil)
        defer { panel.close() }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return condition()
        }
        let scroll = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSScrollView }.first)
        let body = try XCTUnwrap(scroll.documentView as? NSTextView)
        reader.show(file)
        XCTAssertTrue(wait { body.string.utf8.count == 2 * capacity })
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -180, wheel2: 0, wheel3: 0).flatMap { NSEvent(cgEvent: $0) })
        let firstY = body.visibleRect.minY
        scroll.scrollWheel(with: event)
        XCTAssertTrue(wait { body.visibleRect.minY > firstY })
        body.scrollToEndOfDocument(nil)
        XCTAssertTrue(wait { body.string.utf8.count == 3 * capacity })
        XCTAssertFalse(body.string.contains(query))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        reader.findOnPage()
        let field = try XCTUnwrap(descendants(reader).compactMap { $0 as? NSSearchField }.first)
        field.stringValue = query.lowercased()
        reader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        func selected() -> String { (body.string as NSString).substring(with: body.selectedRange()) }
        XCTAssertTrue(wait { selected() == query })
        XCTAssertLessThanOrEqual(body.string.utf8.count, 3 * capacity)
        let mark = try XCTUnwrap(reader.readingBookmark)
        XCTAssertGreaterThan(mark.section, 0)
        reader.show(file, restoring: mark)
        XCTAssertTrue(wait { reader.readingBookmark?.section == mark.section })
        XCTAssertEqual(try XCTUnwrap(reader.readingBookmark).offset, mark.offset, accuracy: 1)
        reader.findOnPage()
        field.stringValue = query.lowercased()
        reader.find(previous: true)
        XCTAssertTrue(wait { selected() == query })
        let longQuery = String(decoding: bytes[(capacity * 6 - 4)..<(capacity * 8 + 4)], as: UTF8.self)
        field.stringValue = longQuery
        reader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(wait { selected().hasPrefix(query) && selected().utf16.count > query.count })
        field.stringValue = "absentword"
        reader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(wait { descendants(reader).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "No matches" } })
    }

    func testOneGiBPreviewAndRapidSwitch() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = folder.appendingPathComponent("Long.TXT"), small = folder.appendingPathComponent("Other.txt")
        try Data(repeating: 65, count: TextArtifactPage.capacity + 4).write(to: big)
        let handle = try FileHandle(forWritingTo: big)
        let size: UInt64 = 1024 * 1024 * 1024
        try handle.seek(toOffset: size - 4)
        try handle.write(contentsOf: Data("TAIL".utf8))
        try handle.close()
        try Data("Different artifact".utf8).write(to: small)
        let files = [big, small].map { SessionArtifact(url: $0, relativePath: $0.lastPathComponent, modifiedAt: Date()) }
        let start = ProcessInfo.processInfo.systemUptime
        let preview = FilePreview(files: files, index: 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = preview
        window.orderBack(nil)
        defer { window.close() }
        func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap(views) }
        let text = try XCTUnwrap(views(preview).compactMap { $0 as? NSTextView }.first)
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        XCTAssertTrue(wait { text.string.hasPrefix("AAAA") })
        XCTAssertLessThanOrEqual(text.string.utf8.count, 3 * TextArtifactPage.capacity)
        XCTAssertFalse(views(preview).contains { $0 is QLPreviewView })
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let bigReader = try XCTUnwrap(preview.textReader)
        bigReader.findOnPage()
        let field = try XCTUnwrap(views(bigReader).compactMap { $0 as? NSSearchField }.first)
        field.stringValue = "tail"
        bigReader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(wait { (text.string as NSString).substring(with: text.selectedRange()) == "TAIL" })
        let end = try XCTUnwrap(views(preview).compactMap { $0 as? NSScroller }.first { $0.accessibilityLabel() == "Document position" })
        end.doubleValue = 1
        XCTAssertTrue(end.sendAction(end.action!, to: end.target))
        XCTAssertTrue(wait { text.string.hasSuffix("TAIL") })
        XCTAssertLessThanOrEqual(text.string.utf8.count, 3 * TextArtifactPage.capacity)
        print("1 GiB TXT first page including window creation: \(String(format: "%.3f", elapsed)) s; displayed \(text.string.utf8.count) bytes")
        preview.move(1); preview.move(-1); preview.move(1)
        let selected = try XCTUnwrap(views(preview).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(wait { selected.string == "Different artifact" })

        let env = ["HOME": folder.path, "PATH": folder.path]
        let desk = ReportDesk(engine: Engine(environment: { env }, makeService: { e in
            SessionService(runner: { _, _, _, _ in CommandResult(code: 1) }, codex: CodexProvider(environment: e), environment: e)
        }))
        let workspaceStart = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(desk.open(big, nearby: [small]))
        let deskWindow = try XCTUnwrap(NSApp.windows.first { $0.title == big.lastPathComponent })
        defer { deskWindow.close() }
        let root = try XCTUnwrap(deskWindow.contentView)
        let pageView = try XCTUnwrap(views(root).compactMap { $0 as? TextArtifactPreview }.first)
        let body = try XCTUnwrap(views(pageView).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(wait { body.string.hasPrefix("AAAA") })
        XCTAssertLessThanOrEqual(body.string.utf8.count, 3 * TextArtifactPage.capacity)
        XCTAssertFalse(views(root).contains { $0 is QLPreviewView })
        print("1 GiB TXT workspace first page: \(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - workspaceStart)) s")
        desk.toggleArtifact()
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertTrue(desk.open(small, nearby: [big]))
        let switched = try XCTUnwrap(views(root).compactMap { $0 as? TextArtifactPreview }.first)
        let newBody = try XCTUnwrap(views(switched).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(wait { newBody.string == "Different artifact" })
    }
}
