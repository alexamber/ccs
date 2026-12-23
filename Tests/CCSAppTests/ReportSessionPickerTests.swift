import AppKit
import CCSCore
import XCTest
@testable import CCSApp

final class ReportSessionPickerTests: XCTestCase {
    private let current = Session(id: "1", cwd: "/projects/design", mtime: 20, title: "Overview", provider: .codex)
    private let previous = Session(id: "1", cwd: "/projects/metrics", mtime: 30, title: "Overview")
    private let other = Session(id: "2", cwd: "/projects/plan", mtime: 10, title: "Plan")

    private struct Panel {
        let picker = ReportSessionPicker()
        let table: NSTableView, filter: NSSearchField, create: NSButton
        let status: NSTextField

        init() throws {
            _ = NSApplication.shared
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let views = descendants(picker.view)
            table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.first)
            filter = try XCTUnwrap(views.compactMap { $0 as? NSSearchField }.first)
            create = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "new" })
            status = try XCTUnwrap(picker.view.subviews.compactMap { $0 as? NSTextField }.first)
            picker.view.setFrameSize(NSSize(width: 320, height: 240))
        }

        func type(_ text: String) {
            filter.stringValue = text
            picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        }

        func command(_ selector: Selector) {
            XCTAssertTrue(picker.control(filter, textView: NSTextView(), doCommandBy: selector))
        }

        func cell(_ row: Int) throws -> NSView {
            picker.view.layoutSubtreeIfNeeded()
            return try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        }
    }

    func testNarrowPickerKeepsProviderChoiceInFiltersAndCarriesItBackToTheToolbar() throws {
        let panel = try Panel()
        var settings = Settings()
        settings.enabledProviders = [.claude, .codex]
        settings.newProvider = .claude
        let controls = panel.picker.filters
        controls.onSave = { settings = $0 }
        panel.picker.apply(settings)
        func resize(_ width: CGFloat) {
            panel.picker.view.setFrameSize(NSSize(width: width, height: 240))
            panel.picker.view.layoutSubtreeIfNeeded()
        }
        resize(270)
        XCTAssertTrue(controls.newProvider.isHidden)
        XCTAssertFalse(controls.compact.isHidden)
        let menu = try XCTUnwrap(controls.compact.menu?.items.compactMap(\.submenu).first)
        let codex = try XCTUnwrap(menu.item(withTitle: Provider.codex.title))
        XCTAssertEqual(menu.item(withTitle: Provider.claude.title)?.state, .on)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(codex.action), to: codex.target, from: codex))
        XCTAssertEqual(settings.newProvider, .codex)
        XCTAssertEqual(settings.providerFilter, .all)
        XCTAssertTrue(controls.newProvider.isHidden)
        resize(360)
        XCTAssertTrue(controls.newProvider.isHidden)
        XCTAssertEqual(panel.create.imagePosition, .imageOnly)
        resize(510)
        XCTAssertFalse(controls.newProvider.isHidden)
        XCTAssertEqual(controls.newProvider.titleOfSelectedItem, Provider.codex.title)
        XCTAssertTrue(controls.compact.menu?.items.compactMap(\.submenu).isEmpty == true)
    }

    func testPickerFiltersAndFolderHeadersDoNotHideLiveSessionsOrOpenHeaders() throws {
        let panel = try Panel()
        var settings = Settings()
        settings.defaultDays = 1
        panel.picker.apply(settings)
        let controls = panel.picker.filters
        var choices = [String]()
        panel.picker.onChoose = { choices.append($0) }
        panel.picker.update(open: [(current, "")], saved: [(previous, ""), (other, "")],
                            active: current.key, remembered: nil, searching: false, selecting: false)
        XCTAssertEqual(panel.table.numberOfRows, 1)
        controls.ranges.selectItem(at: try XCTUnwrap(dateWindows.firstIndex(of: 0)))
        XCTAssertTrue(controls.ranges.sendAction(controls.ranges.action, to: controls.ranges.target))
        XCTAssertEqual(panel.table.numberOfRows, 3)
        controls.providers.selectedSegment = 2
        XCTAssertTrue(controls.providers.sendAction(controls.providers.action, to: controls.providers.target))
        XCTAssertEqual(panel.table.numberOfRows, 1)
        controls.grouping.selectedSegment = 1
        XCTAssertTrue(controls.grouping.sendAction(controls.grouping.action, to: controls.grouping.target))
        XCTAssertEqual(panel.table.numberOfRows, 2)
        XCTAssertFalse(panel.picker.tableView(panel.table, shouldSelectRow: 0))
        XCTAssertEqual(panel.table.selectedRow, 1)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [current.key])
        settings.defaultDays = 3
        panel.picker.apply(settings)
        panel.picker.references = { session, _ in
            session.key == self.previous.key ? [ReportReference(path: "/tmp/example.pdf", action: .created)] : []
        }
        panel.type("example.pdf")
        XCTAssertEqual(panel.table.numberOfRows, 2)
        let hit = try panel.cell(1)
        XCTAssertTrue((hit.accessibilityValue() as? String)?.contains("example.pdf") == true)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices.last, previous.key)
    }

    func testCurrentAndLastUsedLabelsDoNotOverrideActivityOrderAndOpenByProviderQualifiedKey() throws {
        let panel = try Panel()
        var choices = [String]()
        panel.picker.onChoose = { choices.append($0) }
        panel.picker.update(open: [(other, "Same folder"), (current, "Created")], saved: [(previous, "Read")],
                            active: current.key, remembered: previous.key, searching: false, selecting: false)
        XCTAssertEqual(panel.table.numberOfRows, 3)
        XCTAssertEqual(panel.table.selectedRow, 0)
        let first = try panel.cell(0), last = try panel.cell(2)
        XCTAssertTrue(first.accessibilityLabel()?.contains("Current") == true)
        XCTAssertTrue(first.accessibilityLabel()?.contains("Codex") == true)
        XCTAssertTrue(last.accessibilityLabel()?.contains("Last used") == true)
        XCTAssertTrue(last.accessibilityLabel()?.contains("/projects/metrics") == true)
        XCTAssertTrue(last.accessibilityPerformPress())
        XCTAssertEqual(choices, [previous.key])
        panel.type("design   CODEX  created")
        XCTAssertEqual(panel.table.numberOfRows, 1)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [previous.key, current.key])
    }

    func testSearchBatchesKeepSelectedIdentityAfterReorderingAndReturnNeverOpensAReplacement() throws {
        let panel = try Panel()
        var choices = [String]()
        panel.picker.onChoose = { choices.append($0) }
        panel.picker.update(open: [(current, "Same folder")], saved: [(previous, "Read")],
                            active: nil, remembered: nil, searching: true, selecting: false)
        panel.command(#selector(NSResponder.moveDown(_:)))
        panel.picker.update(open: [(other, "Edited"), (current, "Created")], saved: [(previous, "Read")],
                            active: nil, remembered: nil, searching: true, selecting: false)
        XCTAssertEqual(panel.table.selectedRow, 2)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [previous.key])
        panel.picker.update(open: [(other, "Edited"), (current, "Created")], saved: [],
                            active: other.key, remembered: nil, searching: false, selecting: false)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [previous.key])
        panel.picker.reset()
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [previous.key, current.key])
    }

    func testFileRowsKeepTheirOwnIdentityAlongsideSessions() throws {
        let panel = try Panel()
        var choices = [String](), opened = [URL]()
        panel.picker.onChoose = { choices.append($0) }
        panel.picker.onOpenFile = { opened.append($0.url) }
        let files = ["Atlas", "Archive"].map {
            SessionArtifact(url: URL(fileURLWithPath: "/topics/\($0)/Overview.md"),
                            relativePath: "Overview.md", modifiedAt: Date(timeIntervalSince1970: 1))
        }
        func results(_ batch: [SessionArtifact]) {
            panel.picker.setFileResults(ArtifactSearchSnapshot(files: batch, searched: 2, total: 2,
                incompleteFolders: 0, limited: false, searching: false))
            panel.picker.update(open: [(current, "")], saved: [], active: nil, remembered: nil,
                                searching: false, selecting: false)
        }
        panel.type("Overview")
        results([files[0]])
        XCTAssertEqual(panel.table.numberOfRows, 3)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [current.key])
        panel.command(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(panel.table.selectedRow, 2)
        results(files.reversed())
        XCTAssertEqual(panel.table.selectedRow, 3)
        XCTAssertEqual(try panel.cell(3).toolTip, files[0].url.path)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened, [files[0].url])
        XCTAssertEqual(choices, [current.key])
        panel.picker.filters.toggleOpenOnly()
        XCTAssertEqual(panel.table.numberOfRows, 1)
        panel.picker.filters.toggleOpenOnly()
        panel.type("Archive")
        results([files[1]])
        XCTAssertEqual(panel.table.numberOfRows, 2)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened.last, files[1].url)
        panel.command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(panel.table.numberOfRows, 1)
    }

    func testEscapeClearsThenCancelsAndOnlyExplicitCreateOpensANewSession() throws {
        let panel = try Panel()
        var choices = [String](), cancelled = false
        panel.picker.onChoose = { choices.append($0) }
        panel.picker.onCancel = { cancelled = true }
        panel.picker.update(open: [], saved: [(previous, "Read")], active: nil, remembered: nil,
                            searching: false, selecting: false)
        panel.type("no matches")
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(choices.isEmpty)
        XCTAssertEqual(panel.status.stringValue, "No matches here. Try All sessions.")
        panel.command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(cancelled)
        XCTAssertEqual(panel.filter.stringValue, "")
        XCTAssertEqual(panel.table.numberOfRows, 1)
        panel.command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(cancelled)
        panel.create.performClick(nil)
        XCTAssertEqual(choices, ["new"])
        panel.picker.update(open: [], saved: [(previous, "Read")], active: nil, remembered: nil,
                            searching: false, selecting: true)
        XCTAssertFalse(panel.create.isEnabled)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, ["new"])
    }

    func testHistoryFailureSurvivesReferenceBatchesUntilSuccessfulRefresh() throws {
        let panel = try Panel()
        let failure = "This conversation is open in Claude. Enter /bg there, then select it here to continue."
        panel.picker.showError(failure)
        panel.picker.update(open: [], saved: [], active: nil, remembered: nil, searching: true, selecting: false)
        panel.picker.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.status.stringValue, failure)
        XCTAssertGreaterThan(panel.status.bounds.height, 20)
        panel.picker.showError(nil)
        XCTAssertNotEqual(panel.status.stringValue, failure)
    }

    func testEmbeddedRowsTakePrecedenceAndRefreshOwnershipOnReopening() throws {
        let panel = try Panel()
        let saved = [(current, "Read"), (previous, "Read"), (other, "Same folder")]
        panel.picker.update(open: [(current, "Created"), (previous, "Read")],
                            saved: saved,
                            active: nil, remembered: nil, searching: false, selecting: false,
                            embedded: [(current.key, "Running session", current.cwd, current.provider.title, true)])
        XCTAssertEqual(panel.table.numberOfRows, 3)
        XCTAssertTrue(try panel.cell(1).accessibilityLabel()?.contains("Other window") == true)
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("External") == true)
        XCTAssertTrue(try panel.cell(2).accessibilityLabel()?.contains("Saved") == true)
        panel.type("other window")
        var key: String?
        panel.picker.onChoose = { key = $0 }
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(key, current.key)

        // Reuse the filtered chooser as the embedded session changes windows and then closes.
        func reopen(_ running: Session?, remembered: Session? = nil) {
            panel.picker.reset(updatingRows: true)
            panel.picker.update(open: [], saved: saved, active: running?.key, remembered: remembered?.key,
                                searching: false, selecting: false,
                                embedded: running.map { [($0.key, $0.title, $0.cwd, $0.provider.title, false)] } ?? [])
            XCTAssertEqual(panel.table.numberOfRows, 3)
            XCTAssertEqual(panel.table.selectedRow, 0)
        }
        reopen(current)
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("Current") == true)
        reopen(previous, remembered: current)
        XCTAssertTrue(try panel.cell(1).accessibilityLabel()?.contains("Last used") == true)
        reopen(nil)
        XCTAssertTrue(try panel.cell(1).accessibilityLabel()?.contains("Saved") == true)
        // Even an unchanged snapshot must restore a selection after reset.
        reopen(nil)
    }

    func testSessionMenuActsOnItsRowAndSwitchingClearsThePreviousError() throws {
        let panel = try Panel()
        func show(_ active: String?) {
            panel.picker.update(open: [(current, "Created")], saved: [(previous, "Read")],
                                active: active, remembered: nil, searching: true, selecting: false)
        }
        show(nil)
        panel.picker.showError("Session ended")
        XCTAssertFalse(panel.status.isHidden)
        show(current.key)
        XCTAssertTrue(panel.status.isHidden)
        XCTAssertTrue(panel.status.stringValue.isEmpty)
        let cell = try panel.cell(1)
        XCTAssertEqual(cell.subviews.compactMap { $0 as? NSButton }.count, 1)
        XCTAssertTrue(cell.toolTip?.contains(previous.cwd) == true)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(cell.menu(for: event))
        XCTAssertEqual(menu.items.map(\.title), ["Browse Session Files", "Assign Topic…"])
        var files: String?, topic: String?
        panel.picker.onFiles = { files = $0.key }
        panel.picker.onManageTopic = { session, _ in topic = session.key }
        for item in menu.items {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        XCTAssertEqual(files, previous.key)
        XCTAssertEqual(topic, previous.key)
    }

    func testTerminalActivityDefersBackgroundUpdatesWithoutSelectingASession() throws {
        let panel = try Panel()
        var calls = [Int]()
        let idle = expectation(description: "Latest refresh runs after input")
        panel.picker.deferBackgroundRefresh()
        panel.picker.refreshWhenIdle { calls.append(1) }
        panel.picker.refreshWhenIdle { calls.append(2); idle.fulfill() }
        XCTAssertTrue(calls.isEmpty)
        XCTAssertFalse(panel.picker.hasInteracted)
        wait(for: [idle], timeout: 1)
        XCTAssertEqual(calls, [2])
    }

    func testScrollCoalescesBackgroundChangesAndKeepsUnchangedCells() throws {
        let panel = try Panel()
        let scroll = try XCTUnwrap(panel.table.enclosingScrollView)
        XCTAssertTrue(type(of: panel.table).isCompatibleWithResponsiveScrolling)
        var calls = [Int]()
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertTrue(panel.picker.hasInteracted)
        for index in 1...4 {
            panel.picker.refreshWhenIdle { calls.append(index) }
        }
        XCTAssertTrue(calls.isEmpty)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertEqual(calls, [4])
        var live = other
        func update(_ kind: String, _ status: String, job: String = "") throws {
            live.live = try JSONDecoder().decode(LiveSession.self, from: Data("""
                {"sessionId":"2","id":"\(job)","kind":"\(kind)","status":"\(status)"}
                """.utf8))
            live.status = status
            panel.picker.update(open: [(live, "")], saved: [(current, "")], active: nil,
                                remembered: nil, searching: false, selecting: false)
        }
        try update("interactive", "busy")
        let saved = try panel.cell(1)
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("In Claude") == true)
        XCTAssertTrue(try panel.cell(0).toolTip?.contains("/bg") == true)
        try update("background", "idle")
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("In Claude") == true)
        XCTAssertTrue(try panel.cell(0).toolTip?.contains("job ID") == true)
        try update("background", "idle", job: "aa12")
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("Attach") == true)
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("Background") == true)
        XCTAssertTrue(try panel.cell(0).toolTip?.contains("⌘W detaches") == true)
        XCTAssertTrue(try panel.cell(1) === saved)
        panel.picker.update(open: [], saved: [(other, ""), (current, "")], active: nil,
                            remembered: nil, searching: false, selecting: false)
        XCTAssertEqual(panel.table.numberOfRows, 2)
        XCTAssertTrue(try panel.cell(1).accessibilityLabel()?.contains("Saved session") == true)
    }

    func testUnsentDraftChangesAnIdleIndicatorWithoutAProviderStatusChange() throws {
        let panel = try Panel()
        var session = current
        session.status = "idle"
        panel.picker.embeddedMetadata = [session.key: session]
        func render(_ draft: Bool) throws -> NSImageView {
            panel.picker.update(open: [], saved: [], active: session.key, remembered: nil, searching: false, selecting: false,
                                embedded: [(session.key, session.title, session.cwd, "Codex", false)],
                                drafts: draft ? [session.key] : [])
            let cell = try panel.cell(0)
            XCTAssertEqual(cell.accessibilityLabel()?.contains("Unsent draft"), draft)
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? NSImageView }.first)
        }
        let ready = try render(false).image
        let draft = try render(true)
        XCTAssertNotNil(draft.image)
        XCTAssertFalse(draft.image === ready)
        XCTAssertEqual(draft.contentTintColor, .systemBlue)
        XCTAssertEqual(try render(false).contentTintColor, .systemGreen)
        let busy = ReportSessionPicker.Status(status: "busy", finished: false, hasDraft: true)
        XCTAssertEqual(busy.color, .systemYellow)
        XCTAssertTrue(busy.title.contains("Working"))
        let attention = ReportSessionPicker.Status(status: "waiting", finished: false, hasDraft: true)
        XCTAssertEqual(attention.group, .attention)
        XCTAssertTrue(attention.title.contains("Unsent draft"))
    }

    func testActivityColorsAndTouchOrderIncludeInactiveConversations() throws {
        let panel = try Panel()
        panel.picker.useAllSessionsScope()
        var pending = current
        pending.status = "waiting_input"
        var done = previous
        done.status = "idle"
        let saved = Session(id: "s", cwd: "/old", mtime: 900, title: "Inactive")
        var working = other
        working.status = "active"
        var ready = Session(id: "idle", cwd: "/old", mtime: 9, title: "Free")
        ready.status = "idle"
        let unknown = Session(id: "unknown", cwd: "/new", mtime: 8, title: "Starting")
        panel.picker.finished = [done.key, saved.key, working.key]
        panel.picker.update(open: [(working, ""), (pending, ""), (done, ""), (ready, ""), (unknown, "")], saved: [(saved, "")],
                            active: other.key, remembered: saved.key, searching: false, selecting: false)
        XCTAssertEqual(panel.table.accessibilityLabel(), "All sessions")
        let cases: [(String, NSColor)] = [("Needs attention", .systemPurple), ("Finished while away", .systemPurple),
                                            ("Working", .systemYellow), ("Ready", .systemGreen),
                                            ("Status unavailable", .secondaryLabelColor), ("Saved session", .systemGray)]
        for (row, item) in cases.enumerated() {
            let cell = try panel.cell(row)
            XCTAssertTrue(cell.accessibilityLabel()?.contains(item.0) == true)
            XCTAssertEqual(cell.subviews.compactMap { $0 as? NSImageView }.first?.contentTintColor, item.1)
        }
    }

    func testRelatedWritersComeBeforeMentionsWithoutRetargetingReturnOnRefresh() throws {
        let panel = try Panel()
        let rows = [(previous, "Mentioned"), (other, "Edited")]
        var opened: String?
        panel.picker.onChoose = { opened = $0 }
        panel.picker.update(open: [(current, "Read")], saved: rows, active: nil, remembered: nil,
                            searching: true, selecting: false)
        XCTAssertEqual(panel.table.selectedRow, 0)
        let actions: [String: ReportReference.Action] = [current.key: .read, other.key: .edited, previous.key: .mentioned]
        panel.picker.update(open: [(current, "Read")], saved: rows, active: nil, remembered: nil,
                            searching: false, selecting: false, fileActions: actions)
        XCTAssertTrue((try panel.cell(0).accessibilityValue() as? String)?.contains("Edited this file") == true)
        XCTAssertEqual(panel.table.selectedRow, 1)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened, current.key)
        panel.picker.useAllSessionsScope()
        panel.picker.update(open: [(current, "Read")], saved: rows, active: nil, remembered: nil,
                            searching: false, selecting: false, fileActions: actions)
        XCTAssertTrue(try panel.cell(0).accessibilityLabel()?.contains("Codex") == true)
        XCTAssertFalse((try panel.cell(0).accessibilityValue() as? String)?.contains("this file") == true)
    }

    func testLiveAskSupersedesProviderHistoryUntilTerminalTakesOver() throws {
        let panel = try Panel()
        var choices = [String]()
        panel.picker.onChoose = { choices.append($0) }
        var ask = previous
        ask.title = "Investigate Dragonfruit"
        func update(_ status: String, terminal: Bool = false) {
            ask.status = status
            panel.picker.update(open: [(previous, "External"), (current, "Other provider")], saved: [(previous, "")],
                                active: nil, remembered: nil, searching: false, selecting: false,
                                embedded: terminal ? [(ask.key, "Attached terminal", ask.cwd, "Claude", false)] : [],
                                asks: [ask])
        }
        update("active")
        XCTAssertEqual(panel.table.numberOfRows, 2, "Deduplicate by provider and ID")
        panel.type("ask dragonfruit")
        XCTAssertEqual(panel.table.numberOfRows, 1)
        func indicator() throws -> NSImageView {
            let cell = try panel.cell(0)
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? NSImageView }.first)
        }
        XCTAssertEqual(try indicator().contentTintColor, .systemYellow)
        update("waiting")
        XCTAssertEqual(try indicator().contentTintColor, .systemPurple)
        panel.command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(choices, [ask.key])
        update("idle")
        XCTAssertEqual(try indicator().contentTintColor, .systemGreen)
        update("idle", terminal: true)
        XCTAssertEqual(panel.table.numberOfRows, 0)
        panel.type("attached")
        XCTAssertEqual(panel.table.numberOfRows, 1)
    }

    func testSessionExcerptDistinguishesSameTitleAndGivesFileEvidencePriority() throws {
        var record = previous
        record.last = "Revisit the new retention chart"
        let panel = try Panel()
        panel.picker.update(open: [(record, "Same folder")], saved: [], active: nil, remembered: nil,
                            searching: false, selecting: false)
        XCTAssertTrue((try panel.cell(0).accessibilityValue() as? String)?.contains(record.last) == true)
        panel.picker.update(open: [(record, "Edited")], saved: [], active: nil, remembered: nil,
                            searching: false, selecting: false, fileActions: [record.key: .edited])
        XCTAssertTrue((try panel.cell(0).accessibilityValue() as? String)?.contains("Edited this file") == true)
        record.last = record.title
        XCTAssertNil(record.pickerExcerpt)
        record.recap = "Weekly numbers"
        XCTAssertEqual(record.pickerExcerpt, "Weekly numbers")
    }

    func testEmbeddedWriterAndEarlierSearchRespectFilters() throws {
        let panel = try Panel()
        var settings = Settings()
        settings.defaultDays = 1
        panel.picker.apply(settings)
        panel.picker.embeddedMetadata = [other.key: other]
        panel.picker.update(open: [(current, "Read")], saved: [(previous, "Mentioned")],
                            active: nil, remembered: nil, searching: false, selecting: false,
                            embedded: [(other.key, other.title, other.cwd, "Claude", false)],
                            fileActions: [other.key: .wrote])
        XCTAssertTrue((try panel.cell(0).accessibilityValue() as? String)?.contains("Wrote this file") == true)
        panel.type("Overview")
        XCTAssertEqual(panel.table.numberOfRows, 3)
        XCTAssertFalse(panel.picker.tableView(panel.table, shouldSelectRow: 1))
        panel.picker.filters.toggleOpenOnly()
        XCTAssertEqual(panel.table.numberOfRows, 1)
    }

    func testInteractingBeforeHistoryArrivesSuppressesAutomaticPairingUntilReset() throws {
        let panel = try Panel()
        panel.picker.focus()
        XCTAssertFalse(panel.picker.hasInteracted)
        panel.command(#selector(NSResponder.moveDown(_:)))
        XCTAssertTrue(panel.picker.hasInteracted)
        panel.picker.reset()
        panel.type("design")
        panel.picker.update(open: [(current, "Created")], saved: [],
                            active: nil, remembered: current.key, searching: false, selecting: false)
        XCTAssertTrue(panel.picker.hasInteracted)
        panel.picker.reset()
        XCTAssertFalse(panel.picker.hasInteracted)
        XCTAssertEqual(panel.create.keyEquivalentModifierMask, .command)
    }
}
