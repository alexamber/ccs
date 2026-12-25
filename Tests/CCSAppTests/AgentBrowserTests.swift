import AppKit
import XCTest
@testable import CCSCore
@testable import CCSApp

final class AgentBrowserTests: XCTestCase {
    func testWorkingGrandchildKeepsTheWholeBranchTogether() {
        let prior = CodexAgent(id: "old", parent: "root", name: "Research", task: "", path: "")
        let branch = CodexAgent(id: "branch", parent: "root", name: "Design", task: "", path: "")
        let child = CodexAgent(id: "child", parent: "branch", name: "Notes", task: "", path: "", depth: 1)
        let nested = CodexAgent(id: "nested", parent: "child", name: "Draft", task: "", path: "", depth: 2, state: .working)
        let sections = AgentBrowser.sections([prior, branch, child, nested])
        XCTAssertEqual(sections.working, [branch, child, nested])
        XCTAssertEqual(sections.past, [prior])
    }

    func testReadOnlyPopoverHasNoTerminalOrEditableField() throws {
        _ = NSApplication.shared
        let root = Session(id: "parent", cwd: "/tmp", provider: .codex)
        let popover = AgentBrowser.popover(parent: root, environment: ["HOME": "/nonexistent"])
        let content = try XCTUnwrap(popover.contentViewController?.view)
        func check(_ view: NSView) {
            XCTAssertFalse(view is ReportEmbeddedTerminal)
            XCTAssertFalse((view as? NSTextField)?.isEditable == true)
            view.subviews.forEach(check)
        }
        check(content)
    }
}
