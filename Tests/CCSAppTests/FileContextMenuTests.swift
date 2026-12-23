import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class FileContextMenuTests: XCTestCase {
    func testOpenInDefaultAppUsesClickedLocalDocumentAndCurrentHandler() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + " Plan.html")
        try "<p>Report</p>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let commands = NSMenu()
        commands.addItem(withTitle: "Show Document", action: nil, keyEquivalent: "")
        var application = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        var opened = [URL]()
        func menu() throws -> FileContextMenu {
            try XCTUnwrap(FileContextMenu(url: file, including: commands, application: {
                XCTAssertEqual($0, file)
                return application
            }, opener: { opened.append($0); return true }))
        }
        let first = try menu()
        XCTAssertNotNil(first.item(withTitle: "Show Document"))
        let item = try XCTUnwrap(first.item(withTitle: "Open in Google Chrome"))
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(opened, [file])
        application = URL(fileURLWithPath: "/Applications/Safari.app")
        XCTAssertNotNil(try menu().item(withTitle: "Open in Safari"))
        XCTAssertNil(DefaultFileApp.title(for: file, application: { _ in nil }))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        XCTAssertFalse(DefaultFileApp.canOpen(file))
    }

    func testOnlyLocalDocumentsOfferExternalOpen() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("task.sh")
        let link = folder.appendingPathComponent("alias.html")
        try "#!/bin/sh".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        for url in [folder, script, link, folder.appendingPathComponent("missing.txt"),
                    try XCTUnwrap(URL(string: "https://example.com/report.html")),
                    try XCTUnwrap(URL(string: "file://elsewhere/tmp/report.html"))] {
            XCTAssertNil(DefaultFileApp.title(for: url, application: { _ in
                XCTFail("Should skip application lookup for \(url)")
                return nil
            }))
        }
    }

    func testExplicitExternalOpenBypassesWorkspaceAndUsesBrowserOpener() {
        _ = NSApplication.shared
        var opened = [SessionArtifact]()
        let browser = ArtifactBrowser(opener: { opened.append($0); return true })
        browser.onOpenReport = { _, _ in XCTFail("Explicit external open must skip the workspace"); return false }
        let file = SessionArtifact(url: URL(fileURLWithPath: "/tmp/plan.html"), relativePath: "plan.html", modifiedAt: Date())
        XCTAssertTrue(browser.open(file, external: true))
        XCTAssertEqual(opened, [file])
    }

    func testCopiesPlainTextAndKeepsTitleActions() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = URL(fileURLWithPath: "/tmp/Łódź/it's 100%.md")
        let existing = NSMenu()
        existing.addItem(withTitle: "Show Document", action: nil, keyEquivalent: "")
        let menu = try XCTUnwrap(FileContextMenu(url: file, including: existing, pasteboard: board))
        XCTAssertEqual(menu.items.first?.title, "Show Document")
        XCTAssertNotNil(menu.item(withTitle: "Reveal in Finder"))
        let copy = try XCTUnwrap(menu.item(withTitle: "Copy"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(copy.action), to: copy.target, from: copy))
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(files, [file])
        for (command, value) in [("Copy Filename", file.lastPathComponent), ("Copy Path", file.path)] {
            let item = try XCTUnwrap(menu.item(withTitle: command))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(board.string(forType: .string), value)
            XCTAssertNil(board.string(forType: .fileURL))
        }
        XCTAssertNotNil(FileContextMenu(url: file.deletingLastPathComponent(), folder: true)?.item(withTitle: "Copy Folder Name"))
        XCTAssertNil(FileContextMenu(url: URL(string: "https://example.com")))
    }

    func testTableCopyUsesSelectedFileAndFinderPasteboardType() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = URL(fileURLWithPath: "/tmp/Plan A.pdf")
        let browser = WorkspaceBrowser()
        browser.pinnedFiles = { [file] }
        browser.selectDocument(file)
        browser.present(.files)
        let table = try XCTUnwrap(browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? FileTableView }.first)
        table.menuForRow = { row in row == 1 ? FileContextMenu(url: file, pasteboard: board) : nil }
        XCTAssertTrue(NSApp.sendAction(#selector(NSText.copy(_:)), to: table, from: nil))
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(files, [file])
    }

    func testWorkspaceCommandCFromHighlightedSearchResultOrFocusedRow() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Quarterly report.md")
        try "Review".write(to: file, atomically: true, encoding: .utf8)
        let engine = Engine(environment: { ["HOME": folder.path, "PATH": "/bin:/usr/bin"] })
        let suite = "ccs-test-copy-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WorkspacePins(defaults: defaults).setPinned(true, url: file, scope: folder.standardizedFileURL.path)
        let desk = ReportDesk(engine: engine, defaults: defaults)
        defer { _ = desk.prepareForTermination {} }
        XCTAssertTrue(desk.open(file, nearby: []))
        desk.toggleFiles()
        let window = try XCTUnwrap(desk.header.window)
        let browser = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? WorkspaceBrowser }.first)
        let table = try XCTUnwrap(browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? FileTableView }.first)
        let actualMenu = try XCTUnwrap(table.menuForRow)
        table.menuForRow = { row in FileContextMenu(url: actualMenu(row)?.url, pasteboard: board) }
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c",
            isARepeat: false, keyCode: 8))
        let search = try XCTUnwrap(browser.subviews.compactMap { $0 as? NSSearchField }.first)
        window.makeFirstResponder(search)
        let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
        editor.string = "Quarterly"
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertFalse(browser.copyHighlightedFile())
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        for responder in [editor as NSView, table as NSView] {
            XCTAssertTrue(window.makeFirstResponder(responder))
            board.clearContents()
            XCTAssertTrue(window.performKeyEquivalent(with: key))
            let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            XCTAssertEqual(files, [file])
        }
    }

    func testMenuUsesClickedArtifactWithoutOpeningOrSelectingIt() throws {
        _ = NSApplication.shared
        let browser = WorkspaceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 440), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        defer { window.orderOut(nil) }
        let a = URL(fileURLWithPath: "/tmp/a/report.html"), b = URL(fileURLWithPath: "/tmp/b/report.html")
        browser.onSelect = { _, _ in XCTFail("Right-click opened an artifact") }
        browser.pinnedFiles = { [a, b] }
        browser.selectDocument(a)
        browser.present(.files)
        browser.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        func menu(at row: Int) throws -> FileContextMenu? {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            return table.menu(for: event) as? FileContextMenu
        }
        XCTAssertNil(try menu(at: 0))
        let snapshot = try XCTUnwrap(menu(at: 2))
        XCTAssertEqual(table.selectedRow, 1)
        browser.pinnedFiles = nil
        browser.refreshPins()
        XCTAssertEqual(snapshot.url, b)
    }
}
