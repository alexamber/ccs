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

    func testSearchIncludesCollapsedPathsAndSkipsGeneratedFoldersAndLinks() throws {
        let root = try fixture(["src/Domain/Module.swift", "test/Module.swift", "Module.swift",
                                "node_modules/Module.swift", ".git/Module.swift", ".build/Module.swift"])
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Module-link.swift"),
                                                  withDestinationURL: root.appendingPathComponent("Module.swift"))
        let search = WorkspaceFileSearch()
        let matches = try results("MODULE", in: root, using: search)
        XCTAssertEqual(matches.nodes.map(\.relativePath), ["Module.swift", "test/Module.swift", "src/Domain/Module.swift"])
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
