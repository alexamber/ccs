import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class SessionSwitchTests: XCTestCase {
    private func targets() -> [TerminalSwitchTarget] {
        zip(["a", "b", "c"], ["Review terminal tab spec", "Interview questions", "Architecture cheat sheet"]).enumerated().map { index, value in
            TerminalSwitchTarget(session: Session(id: value.0, cwd: "/projects/" + value.0, title: value.1, provider: .codex),
                                 tab: TerminalTabSnapshot(output: "/dev/ttys00\(index)\n0\n0\n900\n600\n\(value.1)")!)
        }
    }
    private var menu: SessionOverview!
    private var bubble: TerminalSessionPopup!
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        menu = SessionOverview()
        bubble = TerminalSessionPopup()
        bubble.configureFloating(enabled: true, allSpaces: true)
    }
    override func tearDown() {
        menu.close(); bubble.hide()
        menu = nil; bubble = nil
        super.tearDown()
    }
    private func snapshot(_ values: [TerminalSwitchTarget]) -> TerminalActivitySnapshot {
        TerminalActivitySnapshot(context: TerminalSwitchContext(targets: values, currentKey: nil))
    }

    func testReleaseCommitsOnceInMenuOrderWithWrapAndReverse() {
        let rows = targets()
        var held = true, committed = [String]()
        let selection = expectation(description: "Selected once on Option release")
        menu.onSelect = { committed.append($0.key); XCTAssertEqual($1.count, 3); selection.fulfill() }
        let generation = menu.show(anchor: bubble.panel.contentView!, cached: snapshot(Array(rows.reversed())))
        menu.beginSwitch(step: 1, optionHeld: { held })
        XCTAssertNil(menu.highlighted)
        menu.commitSwitch()
        XCTAssertTrue(committed.isEmpty)
        menu.supplyOrigin(tty: rows[0].tab.tty, generation: generation)
        XCTAssertEqual(menu.highlighted?.key, rows[1].key)
        menu.cycle(2); XCTAssertEqual(menu.highlighted?.key, rows[0].key)
        menu.cycle(-1); XCTAssertEqual(menu.highlighted?.key, rows[2].key)
        menu.supplyOrigin(tty: nil, generation: generation)
        menu.supply(snapshot(rows), finished: [], generation: generation)
        XCTAssertEqual(menu.highlighted?.key, rows[2].key)
        held = false
        wait(for: [selection], timeout: 2)
        XCTAssertEqual(committed, [rows[2].key]); XCTAssertFalse(menu.isShown)
    }

    func testQuickReverseWhileLoadingPreservesAllKeystrokes() {
        let rows = targets()
        var committed = [String]()
        let selection = expectation(description: "Selected after loading")
        menu.onSelect = { target, _ in committed.append(target.key); selection.fulfill() }
        let generation = menu.show(anchor: bubble.panel.contentView!)
        menu.beginSwitch(step: -1, optionHeld: { false })
        menu.cycle(-1)
        menu.supplyOrigin(tty: rows[0].tab.tty, generation: generation)
        menu.commitSwitch()
        XCTAssertTrue(committed.isEmpty)
        menu.supply(snapshot(rows), finished: [], generation: generation)
        wait(for: [selection], timeout: 2)
        XCTAssertEqual(committed, [rows[1].key])
    }

    func testAlreadyOpenMenuCyclesWithinFilterAndSkipsUnavailableRows() throws {
        var rows = targets()
        rows = rows.enumerated().map { index, target in
            var session = target.session!
            session.title = index == 1 ? "Unrelated" : "Review item"
            return TerminalSwitchTarget(session: session, tab: target.tab)
        }
        let generation = menu.show(anchor: bubble.panel.contentView!, cached: snapshot(rows))
        menu.search.stringValue = "Review"
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertEqual(menu.visibleKeys, [rows[0].key, rows[2].key])
        menu.beginSwitch(step: 1, fromSelection: true, optionHeld: { true })
        XCTAssertEqual(menu.generation, generation)
        XCTAssertEqual(menu.highlighted?.key, rows[2].key)
        menu.supply(snapshot([rows[2]]), finished: [], generation: generation)
        menu.cycle(1); XCTAssertEqual(menu.highlighted?.key, rows[2].key)
        menu.onSelect = { _, _ in XCTFail("Escape must cancel even when the list is filtered") }
        let table = try XCTUnwrap(bubble.panel.firstResponder as? NSTableView)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
            timestamp: 0, windowNumber: bubble.panel.windowNumber, context: nil, characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        table.keyDown(with: escape)
        XCTAssertFalse(menu.isShown); XCTAssertFalse(menu.isSwitching)
        menu.commitSwitch()
    }

    func testStaleOriginCannotSelectInReopenedMenu() {
        let rows = targets()
        var committed = [String]()
        let selection = expectation(description: "Selected using current origin")
        menu.onSelect = { target, _ in committed.append(target.key); selection.fulfill() }
        let old = menu.show(anchor: bubble.panel.contentView!, cached: snapshot(rows))
        menu.beginSwitch(step: 1, optionHeld: { false })
        menu.close()
        let current = menu.show(anchor: bubble.panel.contentView!, cached: snapshot(rows))
        menu.beginSwitch(step: 1, optionHeld: { false })
        menu.supplyOrigin(tty: rows[2].tab.tty, generation: old)
        menu.commitSwitch()
        XCTAssertTrue(committed.isEmpty)
        menu.supplyOrigin(tty: rows[1].tab.tty, generation: current)
        wait(for: [selection], timeout: 2)
        XCTAssertEqual(committed, [rows[2].key])
    }

    func testUnconfirmedTabCanCommitWithoutConversation() {
        let target = TerminalSwitchTarget(session: nil, tab: targets()[0].tab, processID: 123)
        let committed = expectation(description: "Unconfirmed tab selected on Option release")
        menu.onSelect = { choice, sessions in
            XCTAssertEqual(choice.key, target.key)
            XCTAssertTrue(sessions.isEmpty)
            committed.fulfill()
        }
        let generation = menu.show(anchor: bubble.panel.contentView!, cached: snapshot([target]))
        menu.beginSwitch(step: -1, optionHeld: { false })
        menu.supplyOrigin(tty: nil, generation: generation)
        wait(for: [committed], timeout: 2)
    }
}
