import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class ArtifactBrowserTests: XCTestCase {
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        struct Timeout: Error {}
        let deadline = Date().addingTimeInterval(2)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for browser results", file: file, line: line)
                throw Timeout()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
    private func file(_ folder: String) -> SessionArtifact {
        SessionArtifact(url: URL(fileURLWithPath: folder + "/report.html"), relativePath: "report.html", modifiedAt: Date())
    }
    private func key(_ code: UInt16, window: NSWindow, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    func testFolderActionUsesCurrentFolderAndNeverOpensOnSelection() {
        _ = NSApplication.shared
        var opened = [URL](), dismissed = 0
        let button = FolderButton(opener: { opened.append($0); return true })
        let browser = ArtifactBrowser(folderButton: button, loader: { _, done in done(ArtifactSnapshot()) })
        browser.onOpened = { dismissed += 1 }
        browser.show(folder: "/tmp/first")
        browser.show(folder: "/tmp/Łódź team's workspace")
        XCTAssertTrue(opened.isEmpty)
        button.openFolder()
        XCTAssertEqual(opened.map(\.path), ["/tmp/Łódź team's workspace"])
        XCTAssertEqual(dismissed, 1)
        browser.show(folder: nil)
        XCTAssertFalse(button.isEnabled)
        button.openFolder(); XCTAssertEqual(opened.count, 1)
        browser.cancel()
    }

    func testUnavailableFolderDoesNotDismissTheBrowser() {
        _ = NSApplication.shared
        var dismissed = false
        let button = FolderButton(opener: { _ in false })
        let browser = ArtifactBrowser(folderButton: button, loader: { _, done in done(ArtifactSnapshot()) })
        browser.onOpened = { dismissed = true }
        browser.show(folder: "/missing")
        button.openFolder()
        XCTAssertFalse(dismissed)
        XCTAssertTrue(button.toolTip?.contains("Couldn’t open") == true)
        browser.cancel()
    }

    func testRapidSelectionCoalescesRequestsAndDiscardsStaleFiles() throws {
        _ = NSApplication.shared
        var requests = [(String, (ArtifactSnapshot) -> Void)]()
        let browser = ArtifactBrowser(loader: { requests.append(($0, $1)) })
        browser.show(folder: "/a"); browser.show(folder: "/b")
        try waitFor { requests.count == 1 }
        XCTAssertEqual(requests.map(\.0), ["/b"])
        browser.show(folder: "/c")
        try waitFor { requests.count == 2 }
        requests[0].1(ArtifactSnapshot(files: [file("/b")]))
        XCTAssertTrue(browser.files.isEmpty)
        requests[1].1(ArtifactSnapshot(files: [file("/c")]))
        XCTAssertEqual(browser.files.map(\.url.path), ["/c/report.html"])
        browser.show(folder: "/d")
        try waitFor { requests.count == 3 }
        browser.cancel()
        requests[2].1(ArtifactSnapshot(files: [file("/d")]))
        XCTAssertTrue(browser.files.isEmpty, "Hidden views discard in-flight results")
    }

    func testPickerFollowsSelectionAndRoutesFileKeyboardActions() throws {
        _ = NSApplication.shared
        var opened = [String]()
        let browser = ArtifactBrowser(sharedSearch: true, loader: { folder, done in
            let second = SessionArtifact(url: URL(fileURLWithPath: folder + "/notes.md"), relativePath: "notes.md", modifiedAt: Date())
            done(ArtifactSnapshot(files: [self.file(folder), second]))
        }, opener: { opened.append($0.url.path); return true })
        let sessions = [Session(id: "a", cwd: "/a", mtime: Date().timeIntervalSince1970, title: "First project"),
                        Session(id: "b", cwd: "/b", mtime: Date().timeIntervalSince1970, title: "Second project")]
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(),
                          loadHistory: { $0(.success(HistorySnapshot(sessions: sessions, issues: [:], installedProviders: [.claude]))) }, artifactBrowser: browser)
        popup.show(); defer { popup.hide(restoreFocus: false) }
        try waitFor { browser.files.count == 2 }
        XCTAssertEqual(browser.folder, popup.selected?.cwd)
        if let directory = ProcessInfo.processInfo.environment["CCS_UI_ARTIFACT_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let view = try XCTUnwrap(popup.panel.contentView)
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                popup.panel.appearance = NSAppearance(named: appearance)
                view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("picker-files-\(name).png"))
            }
        }
        func fields(_ view: NSView) -> [NSSearchField] { (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let search = try XCTUnwrap(fields(popup.panel.contentView!).first)
        XCTAssertTrue(popup.handle(key(124, window: popup.panel)), "Right from an empty search moves to files")
        XCTAssertTrue(browser.filesFocused)
        XCTAssertTrue(popup.panel.makeFirstResponder(search))
        search.stringValue = "project"
        popup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try waitFor { browser.isGlobalSearch }
        XCTAssertTrue(browser.isGlobalSearch)
        XCTAssertTrue(browser.files.isEmpty)
        popup.toggleFileScope()
        try waitFor { browser.files.count == 2 }
        XCTAssertFalse(browser.isGlobalSearch)
        XCTAssertEqual(browser.files.first?.url.lastPathComponent, "report.html")
        let previous = popup.selected?.id
        XCTAssertFalse(popup.handle(key(124, window: popup.panel)), "Right edits a nonempty search field")
        XCTAssertFalse(popup.handle(key(124, window: popup.panel, modifiers: .shift)), "Shift-Right selects search text")
        XCTAssertTrue(popup.panel.firstResponder === search.currentEditor())
        XCTAssertTrue(popup.handle(key(125, window: popup.panel)))
        XCTAssertTrue(popup.panel.firstResponder is NSTableView)
        try waitFor { browser.files.first?.url.deletingLastPathComponent().path == popup.selected?.cwd }
        XCTAssertEqual(search.stringValue, "project")
        XCTAssertFalse(browser.isGlobalSearch)
        popup.reload()
        try waitFor { browser.files.count == 2 }
        XCTAssertFalse(browser.isGlobalSearch)
        XCTAssertNotEqual(popup.selected?.id, previous)
        XCTAssertEqual(browser.files.first?.url.deletingLastPathComponent().path, popup.selected?.cwd)
        XCTAssertFalse(popup.handle(key(124, window: popup.panel, modifiers: .shift)))
        XCTAssertTrue(popup.handle(key(124, window: popup.panel)))
        let fileTable = popup.panel.firstResponder
        XCTAssertTrue(fileTable is NSTableView)
        fileTable?.keyDown(with: key(49, window: popup.panel))
        let preview = try XCTUnwrap(popup.panel.contentView!.subviews.compactMap { $0 as? FilePreview }.first)
        XCTAssertEqual(preview.file.name, "report.html")
        XCTAssertTrue(popup.handle(key(124, window: popup.panel)))
        XCTAssertEqual(preview.file.name, "notes.md")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(popup.handle(key(53, window: popup.panel)))
        XCTAssertTrue(popup.panel.firstResponder === fileTable)
        fileTable?.keyDown(with: key(123, window: popup.panel))
        XCTAssertFalse(popup.panel.firstResponder === fileTable, "Left returns to the session list")
        XCTAssertTrue(popup.handle(key(124, window: popup.panel)))
        XCTAssertFalse(popup.handle(key(36, window: popup.panel)), "The picker must not activate a session while its files have focus")
        popup.panel.firstResponder?.keyDown(with: key(36, window: popup.panel))
        XCTAssertEqual(opened, [browser.files[1].url.path])
        XCTAssertFalse(popup.panel.isVisible)
    }

    func testFailedOpenKeepsBrowserAndAllFilesAvailable() throws {
        _ = NSApplication.shared
        var opened = false
        let browser = ArtifactBrowser(visibleRowLimit: 3, loader: { _, done in
            done(ArtifactSnapshot(files: (1...5).map { self.file("/project/\($0)") }))
        }, opener: { _ in false })
        browser.onOpened = { opened = true }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser
        browser.show(folder: "/project")
        try waitFor { browser.files.count == 5 }
        XCTAssertEqual(browser.files.count, 5)
        XCTAssertTrue(browser.focusFiles())
        browser.openSelected()
        XCTAssertFalse(opened)
        XCTAssertEqual(browser.files.count, 5)
    }
    func testTopicFilesIncludeLinkedSessionFoldersWithoutScanningHomeOrUnrelatedSessions() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = TopicLibrary(environment: ["HOME": home.path])
        let topic = try library.create("Field notes")
        var old = Session(id: "old", cwd: "/older", mtime: 1)
        old.topic = topic
        var shared = Session(id: "shared", cwd: CCSPaths.home, mtime: 2)
        shared.topic = topic
        let snapshot = HistorySnapshot(sessions: [old, shared, Session(id: "other", cwd: "/other", mtime: 3)],
                                       issues: [:], installedProviders: [.claude], topicCatalog: try library.load())
        var loaded = [String]()
        let browser = ArtifactBrowser(loader: { folder, done in
            loaded.append(folder)
            done(ArtifactSnapshot(files: [self.file(folder)]))
        })
        let popup = Popup(engine: Engine(environment: { [:] }), settings: Settings(),
            loadHistory: { $0(.success(snapshot)) }, artifactBrowser: browser)
        popup.show()
        defer { popup.hide(restoreFocus: false) }
        popup.updateQuery("Field")
        popup.activateSelected(fresh: false)
        try waitFor { browser.files.count == 2 }
        XCTAssertEqual(browser.folder, topic.folder)
        XCTAssertEqual(loaded, [URL(fileURLWithPath: topic.folder).standardizedFileURL.path, "/older"])
        XCTAssertEqual(browser.files.count, 2)
        popup.updateQuery("/older/")
        try waitFor { browser.files.count == 1 }
        XCTAssertEqual(browser.files.map(\.url.path), ["/older/report.html"])
    }

    func testGlobalPickerSearchIncludesOldFoldersRespectsProvidersAndOpensFiles() throws {
        _ = NSApplication.shared
        var loaded = [String](), opened = [String]()
        let browser = ArtifactBrowser(loader: { folder, done in
            loaded.append(folder); done(ArtifactSnapshot(files: [self.file(folder)]))
        }, opener: { opened.append($0.url.path); return true })
        let sessions = [Session(id: "recent", cwd: "/recent", mtime: Date().timeIntervalSince1970, title: "Current topic"),
                        Session(id: "old", cwd: "/old", mtime: 1, title: "Previous topic"),
                        Session(id: "shared", cwd: "/old", mtime: 1, title: "Same workspace"),
                        Session(id: "codex", cwd: "/excluded", mtime: 1, title: "Other provider", provider: .codex)]
        var preferences = Settings(); preferences.enabledProviders = [.claude, .codex]; preferences.providerFilter = .claude
        let popup = Popup(engine: Engine(environment: { [:] }), settings: preferences,
            loadHistory: { $0(.success(HistorySnapshot(sessions: sessions, issues: [:], installedProviders: [.claude, .codex]))) }, artifactBrowser: browser)
        popup.show(); defer { popup.hide(restoreFocus: false) }
        try waitFor { browser.files.count == 1 }
        func fields(_ view: NSView) -> [NSSearchField] { (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let search = try XCTUnwrap(fields(popup.panel.contentView!).first)
        loaded = []; search.stringValue = "report.html"
        popup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try waitFor { browser.files.count == 2 }
        XCTAssertTrue(browser.isGlobalSearch); XCTAssertNil(popup.selected)
        XCTAssertEqual(Set(browser.files.map(\.url.path)), ["/recent/report.html", "/old/report.html"])
        XCTAssertEqual(loaded.filter { $0 == "/old" }.count, 1); XCTAssertFalse(loaded.contains("/excluded"))
        XCTAssertTrue(popup.handle(key(125, window: popup.panel)))
        XCTAssertTrue(popup.panel.firstResponder is NSTableView, "Down must reach file-only results")
        let find = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: popup.panel.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(popup.handle(find))
        XCTAssertTrue(popup.panel.firstResponder === search.currentEditor(), "Command-F returns from files to the main search")
        if let directory = ProcessInfo.processInfo.environment["CCS_UI_ARTIFACT_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = popup.panel.contentView!; popup.panel.appearance = NSAppearance(named: appearance)
                try waitFor { browser.files.count == 2 }
                view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("global-artifact-search-" + name + ".png"))
            }
        }
        search.stringValue = ""; popup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try waitFor { !browser.isGlobalSearch && browser.folder == "/recent" }
        XCTAssertFalse(browser.isGlobalSearch); XCTAssertEqual(browser.folder, "/recent")
        search.stringValue = "old report"; popup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try waitFor { browser.files.count == 1 }
        XCTAssertEqual(browser.files.map(\.url.path), ["/old/report.html"])
        XCTAssertTrue(popup.handle(key(36, window: popup.panel)))
        XCTAssertEqual(opened, ["/old/report.html"]); XCTAssertFalse(popup.panel.isVisible)
    }
    func testPartialPathAddsHistoricalSessionsWithoutReplacingOrdinaryResultsOrFileAction() throws {
        _ = NSApplication.shared
        let now = Date().timeIntervalSince1970
        let current = Session(id: "a", cwd: "/work", mtime: now, title: "Quarterly planning")
        let author = Session(id: "b", cwd: "/work", mtime: 1, title: "Prepared figures", provider: .codex)
        let other = Session(id: "c", cwd: "/work", mtime: 1, title: "Unrelated")
        let reference = ReportReference(path: "/work/reports/Quarterly.html", action: .created)
        var reads = [String](), opened = [String]()
        let file = SessionArtifact(url: URL(fileURLWithPath: reference.path), relativePath: "reports/Quarterly.html", modifiedAt: Date())
        let browser = ArtifactBrowser(loader: { _, done in done(ArtifactSnapshot(files: [file])) },
                                      opener: { opened.append($0.url.path); return true })
        var settings = Settings()
        settings.enabledProviders = [.claude, .codex]; settings.providerFilter = .all
        let popup = Popup(engine: Engine(environment: { [:] }), settings: settings, loadHistory: {
            $0(.success(HistorySnapshot(sessions: [current, author, other], issues: [:], installedProviders: [.claude, .codex])))
        }, artifactBrowser: browser, reportLoader: { session, _, done in
            reads.append(session.key); done(.success(session.key == author.key ? [reference] : []))
        })
        popup.show(); defer { popup.hide(restoreFocus: false) }
        func fields(_ view: NSView) -> [NSSearchField] { (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let search = try XCTUnwrap(fields(popup.panel.contentView!).first)
        func query(_ q: String) {
            search.stringValue = q
            popup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        }
        query("quart")
        try waitFor { reads.count == 3 && !browser.files.isEmpty }
        XCTAssertEqual(popup.selected?.key, current.key)
        popup.move(1); XCTAssertEqual(popup.selected?.key, author.key)
        query("orts/QUART")
        try waitFor { !browser.files.isEmpty && popup.selected?.key == author.key }
        XCTAssertEqual(popup.selected?.key, author.key)
        XCTAssertTrue(browser.isGlobalSearch)
        XCTAssertEqual(browser.files.map(\.url.path), [reference.path])
        XCTAssertEqual(reads.count, 3, "Editing the query must reuse indexed references")
        browser.openSelected()
        XCTAssertEqual(opened, [reference.path])
    }

    func testGlobalSearchDiscardsLateResultsAfterReturningToFolderOrClosing() throws {
        _ = NSApplication.shared
        var requests = [(String, (ArtifactSnapshot) -> Void)]()
        let browser = ArtifactBrowser(loader: { requests.append(($0, $1)) })
        browser.showSearch(query: "report", folders: ["/a", "/b"])
        try waitFor { requests.count == 1 }
        browser.show(folder: "/current")
        try waitFor { requests.count == 2 }
        requests[0].1(ArtifactSnapshot(files: [file("/a")]))
        XCTAssertEqual(requests.count, 2, "Cancelled global discovery must not continue to the next folder")
        requests[1].1(ArtifactSnapshot(files: [file("/current")]))
        XCTAssertEqual(browser.files.map(\.url.path), ["/current/report.html"])
        browser.showSearch(query: "report", folders: ["/late"])
        try waitFor { requests.count == 3 }
        browser.cancel()
        requests[2].1(ArtifactSnapshot(files: [file("/late")]))
        XCTAssertTrue(browser.files.isEmpty)
    }
    func testProgressiveFileResultsStayUnderThePointerUntilTheQueryChanges() throws {
        _ = NSApplication.shared
        var requests = [(String, (ArtifactSnapshot) -> Void)](), opened: URL?
        let browser = ArtifactBrowser(loader: { requests.append(($0, $1)) }, opener: { opened = $0.url; return true })
        browser.showSearch(query: "report", folders: ["/a", "/b"])
        try waitFor { requests.count == 1 }
        let first = SessionArtifact(url: URL(fileURLWithPath: "/a/report.html"), relativePath: "report.html", modifiedAt: Date(timeIntervalSince1970: 1))
        let later = SessionArtifact(url: URL(fileURLWithPath: "/b/report.html"), relativePath: "report.html", modifiedAt: Date(timeIntervalSince1970: 2))
        requests[0].1(ArtifactSnapshot(files: [first]))
        try waitFor { requests.count == 2 }
        browser.noteInteraction()
        requests[1].1(ArtifactSnapshot(files: [later]))
        XCTAssertEqual(browser.files.map(\.url), [first.url, later.url], "A late newer result must not displace a row under the pointer")
        browser.openSelected(); XCTAssertEqual(opened, first.url)
        browser.showSearch(query: "html", folders: ["/a", "/b"])
        try waitFor { browser.files.count == 2 }
        XCTAssertEqual(browser.files.map(\.url), [later.url, first.url], "A new query restores normal recency order")
    }
}
