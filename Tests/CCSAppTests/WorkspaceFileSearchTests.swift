import AppKit
import XCTest
@testable import CCSApp

final class WorkspaceFileSearchTests: XCTestCase {
    private func fixture(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        return root
    }

    private func results(_ query: String, in root: URL, using search: WorkspaceFileSearch) throws -> WorkspaceFileSearch.Results {
        let done = expectation(description: "Search " + query)
        var found: WorkspaceFileSearch.Results?
        search.find(query, in: root) { result in
            XCTAssertTrue(Thread.isMainThread)
            found = result
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        return try XCTUnwrap(found)
    }

    func testSearchIncludesGeneratedFilesAndTreatsLinksAsLeaves() throws {
        let root = try fixture(["src/Domain/Module.swift", "test/Module.swift", "Module.swift",
                                "node_modules/Module.swift", ".git/Module.swift", ".build/Module.swift"])
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Module-link.swift"),
                                                  withDestinationURL: root.appendingPathComponent("Module.swift"))
        let search = WorkspaceFileSearch()
        let matches = try results("MODULE", in: root, using: search)
        XCTAssertEqual(Set(matches.nodes.map(\.relativePath)), ["Module.swift", "test/Module.swift", "src/Domain/Module.swift",
            ".git/Module.swift", "node_modules", "node_modules/Module.swift", ".build/Module.swift", "Module-link.swift"])
        XCTAssertTrue(matches.nodes.first { $0.relativePath == "Module-link.swift" }?.isLink == true)
        XCTAssertFalse(matches.partial)
        let nested = try results("src/domain module", in: root, using: search)
        XCTAssertEqual(nested.nodes.map(\.relativePath), ["src/Domain/Module.swift"])
        let folder = try results("Domain", in: root, using: search)
        XCTAssertEqual(folder.nodes.first?.relativePath, "src/Domain")
        XCTAssertTrue(folder.nodes.first?.isFolder == true)
    }

    func testNewSearchCancelsOldResultsAndLimitsAreReported() throws {
        let root = try fixture((0..<12).map { "item-\($0).md" })
        let search = WorkspaceFileSearch(entryLimit: 10, resultLimit: 3)
        search.find("old", in: root) { _ in XCTFail("Canceled search published results") }
        let matches = try results("item", in: root, using: search)
        XCTAssertTrue(matches.partial)
        XCTAssertEqual(matches.count, 10)
        XCTAssertEqual(matches.nodes.count, 3)
        let next = try fixture(["other/item.swift"])
        let replaced = try results("item", in: next, using: search)
        XCTAssertFalse(replaced.partial)
        XCTAssertEqual(replaced.nodes.map(\.relativePath), ["other/item.swift"])
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    func testSearchSelectionFollowsTheChosenURLAcrossTabsAndRefresh() throws {
        _ = NSApplication.shared
        let root = try fixture(["reports/a.md", "reports/b.md", "notes.md"]).resolvingSymlinksInPath()
        let files = ["reports/a.md", "reports/b.md", "notes.md"].map { root.appendingPathComponent($0) }
        let entries = files.map { WorkspaceBrowser.Entry(title: $0.lastPathComponent, url: $0, symbol: "doc",
                                                          detail: $0.deletingLastPathComponent().lastPathComponent) }
        let browser = WorkspaceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 440),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        defer { window.orderOut(nil) }
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? FileTableView }.first)
        let field = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        func selected() -> String? { table.menuForRow?(table.selectedRow)?.url.standardizedFileURL.path }
        func search(_ text: String) {
            field.stringValue = text
            browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func key(_ code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            table.keyDown(with: event)
        }
        browser.setFileRoot(root)
        browser.onSection = { [weak browser] section in browser?.present(section) }
        var opened = [String]()
        browser.onSelect = { [weak browser] _, file in
            if let file { opened.append(file.standardizedFileURL.path) }
            browser?.update(.artifacts, entries: entries, selected: file)
        }
        browser.update(.artifacts, entries: entries, selected: nil)
        browser.present(.artifacts)
        XCTAssertEqual(table.selectedRow, -1)
        search("reports md")
        XCTAssertEqual(table.numberOfRows, 2)
        window.makeFirstResponder(table)
        table.selectRowIndexes([1], byExtendingSelection: false)
        try key(36)
        XCTAssertEqual(opened, [files[1].path])
        XCTAssertEqual(selected(), files[1].path)
        browser.update(.artifacts, entries: entries.reversed(), selected: files[1])
        XCTAssertEqual(selected(), files[1].path)
        let menu = try XCTUnwrap(table.menuForRow?(1))
        let action = try XCTUnwrap(menu.item(withTitle: "Show in Files"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        XCTAssertEqual(browser.section, .files)
        XCTAssertTrue(waitForUI { selected() == files[0].path })
        XCTAssertEqual(opened.count, 1)
        try key(123)
        XCTAssertEqual(selected(), root.appendingPathComponent("reports").path)
        try key(124)
        XCTAssertEqual(selected(), files[0].path)
        browser.update(.artifacts, entries: entries, selected: files[2])
        XCTAssertEqual(selected(), files[2].path)
        search("reports md")
        XCTAssertTrue(waitForUI { table.numberOfRows == 2 })
        table.selectRowIndexes([1], byExtendingSelection: false)
        try key(36)
        XCTAssertEqual(selected(), files[1].path)
        XCTAssertEqual(opened.last, files[1].path)
    }

    func testSwitchingTabsRestoresEachFilterHighlightAndScrollUntilTheScopeChanges() throws {
        _ = NSApplication.shared
        let paths = (1...42).map { "notes/Entry-\($0).md" }
        let root = try fixture(paths).resolvingSymlinksInPath()
        let browser = WorkspaceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 360),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        defer { window.orderOut(nil) }
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? FileTableView }.first)
        let field = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        let entries = paths.map { WorkspaceBrowser.Entry(title: $0, url: root.appendingPathComponent($0), symbol: "doc") }
        func search(_ text: String) {
            field.stringValue = text
            browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func selected() -> URL? { table.menuForRow?(table.selectedRow)?.url }
        browser.setFileRoot(root)
        browser.update(.artifacts, entries: entries, selected: entries[0].url)
        browser.updateTopics([], selected: nil, root: "/topics", issue: nil, mode: .unavailable("No session"))
        browser.onSection = { [weak browser] section in browser?.present(section) }
        browser.present(.artifacts)
        search("Entry")
        table.selectRowIndexes([25], byExtendingSelection: false)
        table.scrollRowToVisible(25)
        let offset = table.visibleRect.minY
        XCTAssertGreaterThan(offset, 0)
        browser.present(.files)
        XCTAssertEqual(field.stringValue, "")
        search("notes md")
        XCTAssertTrue(waitForUI { table.numberOfRows == entries.count })
        table.selectRowIndexes([19], byExtendingSelection: false)
        table.scrollRowToVisible(19)
        let nested = try XCTUnwrap(selected())
        let treeOffset = table.visibleRect.minY
        XCTAssertGreaterThan(treeOffset, 0)
        browser.present(.topics)
        search("Other")
        browser.present(.artifacts)
        XCTAssertEqual(field.stringValue, "Entry")
        XCTAssertEqual(selected(), entries[25].url)
        XCTAssertEqual(table.visibleRect.minY, offset, accuracy: 1)
        browser.present(.files)
        XCTAssertEqual(field.stringValue, "notes md")
        XCTAssertTrue(waitForUI {
            views(browser).contains { ($0 as? NSTextField)?.stringValue.contains("42 matches") == true }
        })
        XCTAssertEqual(selected(), nested)
        XCTAssertEqual(table.visibleRect.minY, treeOffset, accuracy: 1)
        browser.present(.topics)
        XCTAssertEqual(field.stringValue, "Other")
        browser.present(.artifacts)
        let menu = try XCTUnwrap(table.menuForRow?(7))
        let reveal = try XCTUnwrap(menu.item(withTitle: "Show in Files"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(reveal.action), to: menu, from: reveal))
        XCTAssertEqual(browser.section, .files)
        XCTAssertEqual(field.stringValue, "")
        XCTAssertTrue(waitForUI { selected()?.standardizedFileURL.path == entries[7].url?.path },
                      "Expected \(entries[7].title), got \(selected()?.path ?? "no selection") in \(table.numberOfRows) rows")
        search("Entry-4.md")
        browser.present(.artifacts)
        browser.update(.artifacts, entries: entries, selected: entries[22].url)
        browser.present(.files)
        XCTAssertTrue(field.stringValue.isEmpty)
        XCTAssertTrue(waitForUI { selected()?.standardizedFileURL.path == entries[22].url?.path },
                      "Expected \(entries[22].title), got \(selected()?.path ?? "no selection") in \(table.numberOfRows) rows")
        search("Entry")
        browser.setFileRoot(try fixture(["Elsewhere.md"]))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertTrue(waitForUI { table.numberOfRows == 1 })
        browser.resetNavigation()
        for tab in WorkspaceBrowser.Section.allCases {
            browser.present(tab)
            XCTAssertTrue(field.stringValue.isEmpty)
        }
    }

    func testReturningFromAnotherFolderAndSwitchingSessionsWithTheSameRoot() throws {
        _ = NSApplication.shared
        let root = try fixture(["Home.md"])
        let outside = try fixture(["Report.md"]).appendingPathComponent("Report.md")
        let browser = WorkspaceBrowser()
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? FileTableView }.first)
        let more = try XCTUnwrap(views(browser).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "sidebarActions" })
        let back = try XCTUnwrap(more.menu?.item(withTitle: "Return to Session Folder"))
        browser.setFileRoot(root)
        browser.onSection = { [weak browser] section in browser?.present(section) }
        browser.update(.artifacts, entries: [.init(title: "Report.md", url: outside, symbol: "doc")], selected: outside)
        func firstName() -> String? { table.menuForRow?(0)?.url.lastPathComponent }
        for manual in [true, false] {
            browser.present(.artifacts)
            let menu = try XCTUnwrap(table.menuForRow?(0))
            let reveal = try XCTUnwrap(menu.item(withTitle: "Show in Files"))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(reveal.action), to: menu, from: reveal))
            XCTAssertTrue(waitForUI { browser.section == .files && firstName() == "Report.md" })
            XCTAssertFalse(back.isHidden)
            if manual {
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(back.action), to: back.target, from: back))
            } else {
                browser.resetNavigation()
                browser.setFileRoot(root)
            }
            XCTAssertTrue(waitForUI { firstName() == "Home.md" && back.isHidden })
        }
    }

    func testKeepingAndRemovingArtifactsLeavesFilesAndTheReaderIntact() throws {
        _ = NSApplication.shared
        let root = try fixture(["Plan.md", "CLAUDE.md", "BRIEF.md", "src/main.swift"]).resolvingSymlinksInPath()
        let file = root.appendingPathComponent("Plan.md")
        let home = root.deletingLastPathComponent()
        let suite = "ccs-test-files-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let desk = ReportDesk(engine: Engine(environment: { ["HOME": home.path, "PATH": "/usr/bin:/bin"] }), defaults: defaults)
        defer { _ = desk.prepareForTermination {} }
        XCTAssertTrue(desk.open(file, nearby: []))
        desk.showArtifactMenu()
        let browser = try XCTUnwrap(views(try XCTUnwrap(desk.header.window?.contentView)).compactMap { $0 as? WorkspaceBrowser }.first)
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? FileTableView }.first)
        let more = try XCTUnwrap(views(browser).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "sidebarActions" })
        let refresh = try XCTUnwrap(more.menu?.item(withTitle: "Refresh Artifacts"))
        XCTAssertNotNil(more.menu?.item(withTitle: "Open File…"))
        func rescan() throws {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(refresh.action), to: refresh.target, from: refresh))
        }
        XCTAssertTrue(waitForUI { refresh.isEnabled && table.numberOfRows == 0 })
        let second = root.appendingPathComponent("New report.html")
        try "Updated".write(to: second, atomically: true, encoding: .utf8)
        try rescan()
        XCTAssertTrue(waitForUI { refresh.isEnabled && table.numberOfRows == 0 })
        func change(_ title: String, _ url: URL) throws {
            let paths = (0..<table.numberOfRows).map { table.menuForRow?($0)?.url.standardizedFileURL.path }
            let row = try XCTUnwrap(paths.firstIndex(of: url.standardizedFileURL.path), "Expected \(url.path) for \(title), got \(paths)")
            let menu = try XCTUnwrap(table.menuForRow?(row))
            let action = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: menu, from: action))
        }
        desk.toggleFiles()
        XCTAssertTrue(waitForUI { table.numberOfRows == 5 })
        try change("Keep as Artifact", file)
        try change("Keep as Artifact", second)
        desk.header.artifact.performClick(nil)
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertEqual(table.menuForRow?(table.selectedRow)?.url.standardizedFileURL.path, file.standardizedFileURL.path)
        try change("Remove from Artifacts", file)
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(desk.header.artifact.fileURL, file)
        try FileManager.default.removeItem(at: second)
        try rescan()
        XCTAssertTrue(waitForUI { refresh.isEnabled && table.numberOfRows == 0 })
        XCTAssertEqual(desk.header.artifact.fileURL, file)
    }

    func testBrowserOpensHiddenFileAndRevealsItWithoutLosingKeyboardNavigation() throws {
        _ = NSApplication.shared
        let root = try fixture(["src/views/Panel.swift", "test/Panel.swift"])
        let browser = WorkspaceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 440),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        defer { window.orderOut(nil) }
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? NSTableView }.first)
        let field = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        func selectedPath() -> String? {
            guard let url = browser.tableView(table, pasteboardWriterForRow: table.selectedRow) as? NSURL else { return nil }
            return (url as URL).resolvingSymlinksInPath().path
        }
        func type(_ text: String) {
            field.stringValue = text
            browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func key(_ command: Selector) {
            XCTAssertTrue(browser.control(field, textView: NSTextView(), doCommandBy: command))
        }
        var opened = [String]()
        browser.onSelect = { section, url in
            XCTAssertEqual(section, .files)
            if let url { opened.append(url.resolvingSymlinksInPath().path) }
        }
        browser.setFileRoot(root)
        browser.present(.files)
        browser.layoutSubtreeIfNeeded()
        XCTAssertTrue(waitForUI { table.numberOfRows == 2 })
        let canonical = root.resolvingSymlinksInPath()
        let file = canonical.appendingPathComponent("src/views/Panel.swift").path
        type("src/views/pan")
        guard waitForUI({ table.numberOfRows == 1 && selectedPath() == file }) else {
            return XCTFail("Expected a single search result for \(file), got \(String(describing: selectedPath()))")
        }
        table.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(views(row).contains { ($0 as? NSTextField)?.stringValue == "src/views" })
        let reveal = try XCTUnwrap(views(row).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Show in Tree" })
        XCTAssertFalse(reveal.isBordered)
        reveal.performClick(nil)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(field.stringValue.isEmpty)
        guard waitForUI({ table.numberOfRows == 4 && selectedPath() == file }) else {
            return XCTFail("Show in Tree left \(table.numberOfRows) rows with \(String(describing: selectedPath())) selected")
        }
        key(#selector(NSResponder.moveLeft(_:)))
        XCTAssertEqual(selectedPath(), canonical.appendingPathComponent("src/views").path)
        key(#selector(NSResponder.moveRight(_:)))
        XCTAssertEqual(selectedPath(), file)
        type("test/panel")
        let other = canonical.appendingPathComponent("test/Panel.swift").path
        XCTAssertTrue(waitForUI { selectedPath() == other })
        key(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened, [other])
        browser.cancelOperation(nil)
        XCTAssertTrue(waitForUI { field.stringValue.isEmpty && table.numberOfRows == 5 && selectedPath() == other })
        XCTAssertFalse(browser.isHidden)
    }
}
