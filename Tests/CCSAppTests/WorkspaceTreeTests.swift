import Foundation
import XCTest
@testable import CCSApp

final class WorkspaceTreeTests: XCTestCase {
    private func fixture(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        return root
    }

    func testAllNamesAreVisibleButLinksAndPackagesStayOpaque() throws {
        let root = try fixture([".git/hit.txt", ".env", ".DS_Store", "build/hit.txt", "Demo.app/Contents/hit.txt"])
        let link = root.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let nodes = try WorkspaceFileTree.list(root, depth: 0)
        XCTAssertEqual(Set(nodes.map(\.relativePath)), [".git", ".env", ".DS_Store", "build", "Demo.app", "loop"])
        let shortcut = try XCTUnwrap(nodes.first { $0.relativePath == "loop" })
        XCTAssertTrue(shortcut.isLink)
        XCTAssertFalse(shortcut.isFolder || shortcut.isRegularFile)
        let package = try XCTUnwrap(nodes.first { $0.relativePath == "Demo.app" })
        XCTAssertTrue(package.isPackage)
        XCTAssertFalse(package.isFolder || package.isRegularFile)
        XCTAssertThrowsError(try WorkspaceFileTree.list(link, depth: 1))
        XCTAssertThrowsError(try WorkspaceFileTree.list(package.url, depth: 1))
        let search = WorkspaceFileSearch()
        var result: WorkspaceFileSearch.Results?
        search.find("hit", in: root) { result = $0 }
        XCTAssertTrue(waitForUI { result != nil })
        let found = try XCTUnwrap(result)
        XCTAssertFalse(found.partial)
        XCTAssertEqual(Set(found.nodes.map(\.relativePath)), [".git/hit.txt", "build/hit.txt"])
    }

    func testWatchCoalescesOnlyVisibleFoldersAndReopeningReadsFreshChildren() throws {
        let root = try fixture(["src/first.txt"])
        let tree = WorkspaceFileTree()
        var rows = [WorkspaceFileTree.Node](), changes = 0
        tree.onChange = { nodes, _ in rows = nodes }
        tree.onDirectoryChange = { [weak tree] in
            XCTAssertTrue(Thread.isMainThread)
            changes += 1
            tree?.refresh()
        }
        tree.setRoot(root)
        tree.watching = true
        tree.refresh()
        XCTAssertTrue(waitForUI { !tree.isRefreshing && !rows.isEmpty })
        let directory = try XCTUnwrap(rows.first { $0.isFolder })
        for name in ["one", "two", "three"] { try Data().write(to: root.appendingPathComponent(name)) }
        XCTAssertTrue(waitForUI { rows.count == 4 })
        XCTAssertEqual(changes, 1)
        tree.toggle(directory.url, depth: 0)
        XCTAssertTrue(waitForUI { rows.contains { $0.relativePath == "src/first.txt" } })
        try Data().write(to: root.appendingPathComponent("src/second.txt"))
        XCTAssertTrue(waitForUI { rows.contains { $0.relativePath == "src/second.txt" } })
        tree.toggle(directory.url, depth: 0)
        let before = changes
        try FileManager.default.removeItem(at: root.appendingPathComponent("src/first.txt"))
        XCTAssertFalse(waitForUI(timeout: 0.4) { changes != before })
        tree.toggle(directory.url, depth: 0)
        XCTAssertTrue(waitForUI { rows.contains { $0.relativePath == "src/second.txt" } })
        XCTAssertFalse(rows.contains { $0.relativePath == "src/first.txt" })
        tree.watching = false
        try Data().write(to: root.appendingPathComponent("hidden"))
        XCTAssertFalse(waitForUI(timeout: 0.4) { changes != before })
    }
}
