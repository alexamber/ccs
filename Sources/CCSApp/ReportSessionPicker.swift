import AppKit
import CCSCore

/// The panel belongs to ReportDesk. This controller only chooses a session key.
final class ReportSessionPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let filters = SessionFilters()
    var onRefresh: (() -> Void)?
    var onProviderSetup: (() -> Void)?
    var installedProviders: [Provider]?
    var onQueryChange: (() -> Void)?
    var onNewInFolder: ((Session) -> Void)?
    var onManageTopic: ((Session, NSView) -> Void)?
    var onFiles: ((Session) -> Void)?
    var references: ((Session, String) -> [ReportReference])?
    var query: String { filter.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    var onChoose: ((String) -> Void)?
    var onChangeScope: (() -> Void)?
    private let scope = NSSegmentedControl(labels: ["Related", "All sessions"], trackingMode: .selectOne, target: nil, action: nil)
    var allSessions: Bool { scope.selectedSegment == 1 }
    var onCancel: (() -> Void)?
    private(set) var hasInteracted = false

    // Keep open sessions sorted together by recency, but show their actual activity.
    struct Status: Equatable {
        enum Group: Int { case attention, live, saved }
        let group: Group
        let activity: SessionActivity

        init(live: Bool = true, status: String, finished: Bool) {
            activity = SessionActivity(status: status)
            if !live { group = .saved }
            else if (finished && activity != .busy) || activity == .attention { group = .attention }
            else { group = .live }
        }

        var color: NSColor {
            switch group {
            case .attention: return .systemPurple
            case .live: return activity.tint(unattended: false)
            case .saved: return .systemGray
            }
        }

        var title: String {
            switch group {
            case .attention: return activity == .attention ? activity.title : "Finished while away"
            case .live: return activity.title
            case .saved: return "Saved session"
            }
        }
    }

    private struct Item: Equatable {
        let key: String, title: String, detail: String, state: String, searchText: String

        let indicator: Status, touched: Double
        var record: Session?
        var heading: String?
        var reference: String?
        var selectable: Bool { heading == nil }

        init(key: String, title: String, folder: String, home: String, provider: String, kind: String, touched: Double,
             reason: String? = nil, topic: String? = nil, status: String = "unknown", unattended: Bool = false, active: String?, remembered: String?) {
            self.key = key
            self.touched = touched
            indicator = Status(live: kind != "Saved", status: status, finished: unattended)
            self.title = title
            let current = key == active, previous = key == remembered && !current
            state = current ? "Current" : previous ? "Last used" : kind
            detail = [topic, shortPath(folder, home: home)]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            searchText = [title, detail, state, provider, reason ?? "", indicator.title, topic ?? "", folder].joined(separator: " ")
        }
    }

    // Search progress and activity callbacks can repeat the entire history.
    // Reuse formatted rows, but always reapply filters and file references.
    private struct Rows {
        let open, saved: [(Session, String)]
        let embedded: [(key: String, title: String, folder: String, provider: String, elsewhere: Bool)]
        let metadata: [String: Session]
        let finished: Set<String>
        let active, remembered: String?
        let home: String

        func sameSavedRows(as other: Rows) -> Bool {
            home == other.home && saved.elementsEqual(other.saved, by: ==)
        }

        func sameLiveRows(as other: Rows) -> Bool {
            active == other.active && remembered == other.remembered &&
                finished == other.finished && metadata == other.metadata &&
                embedded.elementsEqual(other.embedded, by: ==) && open.elementsEqual(other.open, by: ==)
        }

        func changedLabels(from previous: Rows?) -> Set<String> {
            guard let previous else { return [] }
            var keys = Set<String>()
            if active != previous.active { keys.formUnion([active, previous.active].compactMap { $0 }) }
            if remembered != previous.remembered { keys.formUnion([remembered, previous.remembered].compactMap { $0 }) }
            return keys
        }
    }

    private var savedItems = [Item]()
    private var savedKeys = Set<String>()
    private var needsInitialSelection = false
    private var liveKeys = Set<String>()
    private var lastRows: Rows?
    var finished = Set<String>()
    var embeddedMetadata = [String: Session]()
    private let filter = NSSearchField(), table = Table(), create = NSButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let empty = SessionEmptyState(hasStatus: true)
    private var matchesProvider = false
    private var liveItems = [Item](), visible = [Item]()
    private var scrolling = false
    private var deferredRefresh: (() -> Void)?
    private var wheelDeadline: TimeInterval = 0
    private var idleTimer: Timer?
    private var searching = true, selecting = false
    private var failure: String?, warning: String?
    private var filingMessage: String?
    private var filingTimer: Timer?

    override func loadView() {
        filters.onChange = { [weak self] in
            self?.hasInteracted = true
            self?.onQueryChange?()
            self?.applyFilter(reorder: true)
            self?.focus()
        }
        filter.setAccessibilityLabel("Filter sessions by name, provider, folder, topic or status")
        filter.delegate = self
        create.identifier = NSUserInterfaceItemIdentifier("new")
        create.title = "New"
        create.keyEquivalent = "n"
        create.keyEquivalentModifierMask = .command
        if create.toolTip == nil { setNewSessionLabel("New session", help: "New session (⌘T or ⌘N)") }
        create.target = self
        create.action = #selector(newSession)
        let toolbar = filters.searchRow(filter, new: create)

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session")))
        table.headerView = nil
        table.style = .inset
        // The workspace behind the list is a solid window background. Give
        // AppKit an opaque scrolling surface even in a full-screen Space.
        table.backgroundColor = .windowBackgroundColor
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 44
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Related sessions")
        table.picker = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = table.backgroundColor
        scroll.drawsBackground = true
        NotificationCenter.default.addObserver(self, selector: #selector(startScrolling(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(endScrolling(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 4
        status.lineBreakMode = .byWordWrapping
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if scope.selectedSegment < 0 { useRelatedScope() }
        scope.controlSize = .small
        let bar = NSStackView(views: [scope] + filters.toolbarItems)
        bar.spacing = 7
        bar.alignment = .centerY
        scope.target = self
        scope.action = #selector(changeScope)
        scope.setAccessibilityLabel("Session scope")
        scope.setToolTip("Sessions related to this topic or artifact", forSegment: 0)
        scope.setToolTip("Live and saved conversations across all topics", forSegment: 1)
        view = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 480))
        for subview in [toolbar, bar, scroll, status] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            status.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            bar.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            status.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 5),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        empty.install(in: view, over: scroll)
        empty.onAction = { [weak self] mode in self?.recoverSessions(mode) }
    }

    // Observe the scroll view instead of overriding the document view's
    // scrollWheel(with:). AppKit can then use responsive scrolling.
    @objc private func startScrolling(_ notification: Notification) {
        hasInteracted = true
        scrolling = true
    }

    @objc private func endScrolling(_ notification: Notification) {
        scrolling = false
        flushRefresh()
    }

    // Discrete wheels need not send live-scroll notifications. Momentum can
    // also continue past a gesture boundary. Keep the event path timer-free.
    func noteWheel(at point: NSPoint) {
        guard let scroll = table.enclosingScrollView,
              scroll.bounds.contains(scroll.convert(point, from: nil)) else { return }
        hasInteracted = true
        wheelDeadline = CACurrentMediaTime() + 0.12
    }

    private func flushRefresh() {
        guard !scrolling, let update = deferredRefresh, idleTimer == nil else { return }
        let remaining = wheelDeadline - CACurrentMediaTime()
        if remaining > 0 {
            idleTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
                self?.idleTimer = nil
                self?.flushRefresh()
            }
            return
        }
        deferredRefresh = nil
        update()
    }

    // Only coalesce background notifications. Filtering and explicit choices
    // must still take effect immediately, even during trackpad momentum.
    func refreshWhenIdle(_ update: @escaping () -> Void) {
        deferredRefresh = update
        flushRefresh()
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        filters.layout(for: view.bounds.width)
        let hint = view.bounds.width < 465 ? "Search sessions" : "Search sessions, topics and files"
        if filter.placeholderString != hint { filter.placeholderString = hint }
        let title = filters.compactNew ? "" : "New"
        if create.title != title { create.title = title }
    }

    func setNewSessionLabel(_ label: String, help: String) {
        create.setAccessibilityLabel(label)
        create.toolTip = help
    }

    func apply(_ settings: Settings) {
        filters.apply(settings)
        if isViewLoaded { applyFilter(); view.needsLayout = true }
    }

    func useRelatedScope() { scope.selectedSegment = 0 }
    func useAllSessionsScope() { scope.selectedSegment = 1 }

    @objc private func changeScope() {
        hasInteracted = true
        showError(nil)
        onChangeScope?()
        applyFilter(reorder: true)
        focus()
    }

    func focus() { view.window?.makeFirstResponder(filter) }

    func reset(updatingRows: Bool = false) {
        scrolling = false
        wheelDeadline = 0
        idleTimer?.invalidate()
        idleTimer = nil
        deferredRefresh = nil
        filingMessage = nil
        hasInteracted = false
        filters.resetOpenOnly()
        filter.stringValue = ""
        table.deselectAll(nil)
        // showChooser immediately supplies a fresh snapshot. Avoid rebuilding
        // the previously visible 5,000 rows just to discard them again.
        needsInitialSelection = true
        if !updatingRows { applyFilter() }
    }

    func showError(_ message: String?) {
        failure = message
        updateStatus()
    }

    func showFilingResult(_ message: String) {
        filingTimer?.invalidate()
        filingMessage = message
        updateStatus()
        filingTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            self?.filingMessage = nil
            self?.updateStatus()
        }
    }

    func update(open: [(Session, String)], saved: [(Session, String)], active: String?, remembered: String?,
                searching: Bool, selecting: Bool, warning: String? = nil,
                embedded: [(key: String, title: String, folder: String, provider: String, elsewhere: Bool)] = []) {
        self.warning = warning
        self.searching = searching
        if self.selecting != selecting {
            table.enumerateAvailableRowViews { row, _ in
                guard let cell = row.view(atColumn: 0) as? Cell else { return }
                cell.filesButton.isEnabled = !selecting
                cell.tagButton.isEnabled = !selecting
            }
        }
        self.selecting = selecting
        if selecting { failure = nil }
        table.setAccessibilityLabel(allSessions ? "All sessions" : "Related sessions")
        filters.enabled = !selecting
        scope.isEnabled = !selecting
        create.isEnabled = !selecting
        table.isEnabled = !selecting
        filter.isEnabled = !selecting
        // Reading ProcessInfo.environment for every row copies the environment
        // thousands of times on the main thread during a history refresh.
        let home = CCSPaths.home
        let rows = Rows(open: open, saved: saved, embedded: embedded, metadata: embeddedMetadata,
                        finished: finished, active: active, remembered: remembered, home: home)
        let sameSaved = lastRows?.sameSavedRows(as: rows) == true
        if sameSaved, lastRows?.sameLiveRows(as: rows) == true {
            applyFilter()
            return
        }
        let changedLabels = rows.changedLabels(from: lastRows)
        lastRows = rows
        var seen = Set<String>()
        liveItems.removeAll(keepingCapacity: true)
        for row in embedded where seen.insert(row.key).inserted {
            liveItems.append(Item(key: row.key, title: row.title, folder: row.folder, home: home, provider: row.provider,
                              kind: row.elsewhere ? "Other window" : "Running", touched: embeddedMetadata[row.key]?.mtime ?? 0, topic: embeddedMetadata[row.key]?.topic?.name, status: embeddedMetadata[row.key]?.status ?? "unknown", unattended: finished.contains(row.key), active: active, remembered: remembered))
            liveItems[liveItems.count - 1].record = embeddedMetadata[row.key] ?? Session(id: String(row.key.split(separator: ":").last ?? ""), cwd: row.folder, title: row.title, provider: Provider(rawValue: row.provider.lowercased()) ?? .codex)
        }
        func makeItem(_ session: Session, _ reason: String, kind: String) -> Item {
            var item = Item(key: session.key, title: session.terminalTitle, folder: session.cwd, home: home,
                            provider: session.provider.title, kind: kind, touched: session.mtime, reason: reason,
                            topic: session.topic?.name, status: session.status, unattended: finished.contains(session.key),
                            active: active, remembered: remembered)
            item.record = session
            return item
        }
        func precedes(_ a: Item, _ b: Item) -> Bool {
            if a.indicator.group != b.indicator.group { return a.indicator.group.rawValue < b.indicator.group.rawValue }
            return a.touched != b.touched ? a.touched > b.touched : a.key < b.key
        }
        for (session, reason) in open where seen.insert(session.key).inserted {
            let kind: String
            if session.provider == .claude, let live = session.live {
                kind = live.kind == "background" ? "Attach" : "In Claude"
            } else { kind = "External" }
            liveItems.append(makeItem(session, reason, kind: kind))
        }
        liveItems.sort(by: precedes)
        // A switch between two running sessions does not change saved titles.
        // Invalidate only if ownership or a label affects a saved row.
        let changedKeys = liveKeys.symmetricDifference(seen).union(changedLabels)
        liveKeys = seen
        if !sameSaved || !savedKeys.isDisjoint(with: changedKeys) {
            savedItems.removeAll(keepingCapacity: true)
            savedKeys.removeAll(keepingCapacity: true)
            for (session, reason) in saved {
                let key = session.key
                if savedKeys.insert(key).inserted, !liveKeys.contains(key) {
                    savedItems.append(makeItem(session, reason, kind: "Saved"))
                }
            }
            savedItems.sort(by: precedes)
        }
        applyFilter()
    }

    private func applyFilter(reorder: Bool = false) {
        let reorder = reorder || needsInitialSelection
        needsInitialSelection = false
        let text = query
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let selection = filters.selection
        matchesProvider = false
        var ordinary = [Item](), hits = [Item]()
        let saved = selection.openOnly ? [] : savedItems
        ordinary.reserveCapacity(liveItems.count + saved.count)
        for var item in [liveItems, saved].joined() {
            let open = item.indicator.group != .saved
            guard let record = item.record, selection.includes(record, open: open) else { continue }
            matchesProvider = true
            let inRange = selection.inRange(item.touched, open: open)
            let reference = text.isEmpty ? nil : references?(record, text).first
            item.reference = reference.map { $0.action.label + " · " + URL(fileURLWithPath: $0.path).lastPathComponent }
            if inRange && (terms.isEmpty || record.matches(text) || terms.allSatisfy({ item.searchText.localizedStandardContains($0) })) {
                ordinary.append(item)
            } else if reference != nil { hits.append(item) }
        }
        var matches = [Item]()
        func addGroup(_ name: String, _ rows: [Item]) {
            guard var heading = rows.first else { return }
            heading.heading = name
            matches.append(heading)
            matches.append(contentsOf: rows)
        }
        if filters.recent { matches = ordinary }
        else {
            let folders = Dictionary(grouping: ordinary, by: { $0.record?.cwd ?? "" })
            let order = folders.mapValues { $0.map(\.touched).max() ?? 0 }
            let home = CCSPaths.home
            for path in folders.keys.sorted(by: { order[$0] == order[$1] ? $0 < $1 : order[$0]! > order[$1]! }) {
                addGroup(shortPath(path, home: home), folders[path] ?? [])
            }
        }
        addGroup("Sessions referencing matching files · all dates", hits)
        if !reorder, matches.count == visible.count, matches.elementsEqual(visible, by: { $0.key == $1.key && $0.heading == $1.heading }) {
            // An offscreen status update should never force AppKit to discard
            // the visible cells, recompute all heights or move the selection.
            var dirty = IndexSet()
            for row in matches.indices where matches[row] != visible[row] { dirty.insert(row) }
            visible = matches
            if !dirty.isEmpty { table.reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integer: 0)) }
        } else {
            let oldRow = table.selectedRow
            let selected = visible.indices.contains(oldRow) && visible[oldRow].selectable ? visible[oldRow].key : nil
            let wasVisible = selected != nil && table.visibleRect.intersects(table.rect(ofRow: oldRow))
            let initial = reorder || visible.isEmpty
            visible = matches
            table.reloadData()
            // Return must not open another session if a refresh removed the selection.
            if let index = visible.firstIndex(where: { $0.selectable && $0.key == selected }) ?? (initial ? visible.firstIndex(where: \.selectable) : nil) {
                table.selectRowIndexes([index], byExtendingSelection: false)
                if initial || (wasVisible && index != oldRow) { table.scrollRowToVisible(index) }
            } else { table.deselectAll(nil) }
        }
        updateStatus()
    }

    private func updateStatus() {
        let message: String
        if selecting { message = "Opening session…" }
        else if let failure { message = failure }
        else if let filingMessage { message = filingMessage }
        else if searching { message = allSessions ? "Loading sessions…" : "Looking for related sessions…" }
        else if let warning { message = warning }
        else if visible.isEmpty && filters.openOnly { message = "No open sessions here. Press Esc to show saved sessions." }
        else if visible.isEmpty { message = liveItems.isEmpty && savedItems.isEmpty ? (allSessions ? "No sessions yet." : "No related sessions yet.") : "No matching sessions." }
        else {
            let count = visible.lazy.filter(\.selectable).count
            message = "\(count) " + (count == 1 ? "session" : "sessions") + " · ↵ Open · ⌥⌘T Topic"
        }
        if status.stringValue != message {
            status.stringValue = message
            status.toolTip = message
        }
        guard visible.isEmpty, !selecting, !searching, failure == nil, filingMessage == nil else {
            empty.show(nil)
            return
        }
        empty.show(.resolve(filters: filters, installed: installedProviders, query: query,
                            hasSessions: !liveItems.isEmpty || !savedItems.isEmpty, matchesProvider: matchesProvider,
                            scoped: !allSessions))
    }

    private func recoverSessions(_ mode: SessionEmptyState.Mode) {
        guard !selecting else { return }
        hasInteracted = true
        switch mode {
        case .setup: onProviderSetup?(); return
        case .first: newSession(); return
        case .search, .searchingFiles: escape()
        case .allSessions: useAllSessionsScope(); changeScope()
        case .saved: filters.toggleOpenOnly()
        case .providers: filters.selectProvider(.all)
        case .dates: filters.showAllDates()
        case .retry: onRefresh?()
        case .loading: return
        }
        focus()
    }

    func controlTextDidChange(_ notification: Notification) {
        hasInteracted = true
        onQueryChange?()
        applyFilter(reorder: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1)
        case #selector(NSResponder.insertNewline(_:)): choose(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): escape()
        default: return false
        }
        return true
    }

    private func moveSelection(_ step: Int) {
        hasInteracted = true
        guard let row = SessionNavigation.row(from: table.selectedRow, by: step, count: visible.count,
                                             selectable: { visible[$0].selectable }) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    var hasFocus: Bool {
        guard let responder = view.window?.firstResponder else { return false }
        return responder === filter.currentEditor() || (responder as? NSView)?.isDescendant(of: view) == true
    }

    func handle(_ event: NSEvent) -> Bool {
        guard !selecting, hasFocus else { return false }
        if filters.handle(event) { return true }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let row = table.selectedRow
        let selected = visible.indices.contains(row) && visible[row].selectable ? visible[row].record : nil
        switch (flags, event.keyCode) {
        case (.command, 3): focus(); filter.selectText(nil)
        case (.command, 15): onRefresh?()
        case ([.command, .option], 17):
            if let selected { manage(selected, row: row) }
            else { showFilingResult("Select a session to assign a topic.") }
        case (.shift, 36), (.shift, 76): if let selected { onNewInFolder?(selected) }
        case ([], 121): moveSelection(10)
        case ([], 116): moveSelection(-10)
        case ([], 115): moveSelection(-visible.count)
        case ([], 119): moveSelection(visible.count)
        case ([], 124) where view.window?.firstResponder === table || query.isEmpty:
            if let selected { onFiles?(selected) }
        default: return false
        }
        return true
    }

    private func manage(_ session: Session, row: Int) {
        guard !selecting, row >= 0 else { return }
        table.scrollRowToVisible(row)
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? Cell {
            table.selectRowIndexes([row], byExtendingSelection: false)
            onManageTopic?(session, cell.tagButton)
        }
    }

    private func escape() {
        if filter.stringValue.isEmpty {
            if filters.openOnly { filters.toggleOpenOnly() } else { onCancel?() }
        }
        else { filter.stringValue = ""; onQueryChange?(); applyFilter(reorder: true); focus() }
    }

    @objc private func newSession() {
        hasInteracted = true
        if !selecting { onChoose?("new") }
    }
    @objc private func clicked() {
        let row = table.clickedRow
        guard visible.indices.contains(row), table.pressedKey == visible[row].key else { return }
        choose(row)
    }
    private func choose(_ row: Int) {
        hasInteracted = true
        guard !selecting, visible.indices.contains(row), visible[row].selectable else { return }
        onChoose?(visible[row].key)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { visible[row].selectable }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { !visible[row].selectable }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { visible[row].selectable ? 44 : 26 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let heading = visible[row].heading {
            let label = tableView.makeView(withIdentifier: Cell.headingID, owner: self) as? NSTextField
                ?? NSTextField(labelWithString: "")
            label.identifier = Cell.headingID
            label.stringValue = heading
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = heading
            return label
        }
        let cell = tableView.makeView(withIdentifier: Cell.id, owner: self) as? Cell ?? Cell()
        let item = visible[row]
        cell.setText(item)
        let tagImage = item.record?.topic == nil ? Cell.tag : Cell.filedTag
        if cell.tagButton.image !== tagImage { cell.tagButton.image = tagImage }
        cell.tagButton.restingTint = item.record?.topic == nil ? .secondaryLabelColor : .controlAccentColor
        let topicHelp = item.record?.topic.map { "Manage topic · " + $0.name + " (⌥⌘T)" } ?? "Assign topic (⌥⌘T)"
        if cell.tagButton.toolTip != topicHelp { cell.tagButton.toolTip = topicHelp }
        if cell.tagButton.isEnabled == selecting { cell.tagButton.isEnabled = !selecting }
        if cell.filesButton.isEnabled == selecting { cell.filesButton.isEnabled = !selecting }
        cell.manage = { [weak self, weak cell] in
            guard let self, let cell, let record = item.record else { return }
            self.manage(record, row: self.table.row(for: cell))
        }
        cell.files = { [weak self] in if let session = item.record { self?.onFiles?(session) } }
        let symbol = item.indicator.group == .saved ? Cell.saved : Cell.live
        if cell.symbol.image !== symbol { cell.symbol.image = symbol }
        if cell.symbol.contentTintColor != item.indicator.color { cell.symbol.contentTintColor = item.indicator.color }
        var help = [item.title, item.detail, item.state, item.indicator.title]
        if let provider = item.record?.provider { help.insert(provider.title, at: 1) }
        if item.record?.provider == .claude, let live = item.record?.live {
            if live.kind == "interactive" { help.append("Switch to its terminal. To continue here, run /bg there and select this session again.") }
            if live.kind == "background" { help.append("Attach this background session in CCS.") }
        }
        cell.toolTip = help.joined(separator: "\n")
        cell.press = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.choose(self.table.row(for: cell))
        }
        return cell
    }

    private final class Table: NSTableView {
        weak var picker: ReportSessionPicker?
        var pressedKey: String?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            picker?.hasInteracted = true
            let down = row(at: convert(event.locationInWindow, from: nil))
            if let picker, picker.visible.indices.contains(down) { pressedKey = picker.visible[down].key }
            defer { pressedKey = nil }
            super.mouseDown(with: event)
        }
        override func keyDown(with event: NSEvent) {
            picker?.hasInteracted = true
            switch event.keyCode {
            case 36, 76: picker?.choose(selectedRow)
            case 53: picker?.escape()
            case 3 where event.modifierFlags.contains(.command): picker?.focus()
            default: super.keyDown(with: event)
            }
        }
    }

    private final class Cell: NSTableCellView {
        static let id = NSUserInterfaceItemIdentifier("ReportSession")
        static let headingID = NSUserInterfaceItemIdentifier("ReportSessionHeading")
        static let tag = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        static let filedTag = NSImage(systemSymbolName: "tag.fill", accessibilityDescription: nil)
        static let saved = NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
        static let live = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        private var title = "", detail = "", state = "", age = ""
        private var provider: Provider?
        let symbol = NSImageView()
        let tagButton = PlainButton(), filesButton = PlainButton()
        var press: (() -> Void)?, manage: (() -> Void)?, files: (() -> Void)?
        @objc private func fileTopic() { manage?() }
        @objc private func showFiles() { files?() }

        init() {
            super.init(frame: .zero)
            identifier = Self.id
            symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
            symbol.contentTintColor = .secondaryLabelColor
            for (button, icon, action, label) in [(tagButton, "tag", #selector(fileTopic), "Manage session topic (⌥⌘T)"),
                                                   (filesButton, "folder", #selector(showFiles), "Browse session files")] {
                button.imagePosition = .imageOnly
                button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
                button.target = self; button.action = action
                button.setAccessibilityLabel(label); button.toolTip = label
            }
            // Paint the labels directly. Keep the native buttons for
            // hover, keyboard control and accessibility.
            canDrawSubviewsIntoLayer = true
            for view in [symbol, tagButton, filesButton] { addSubview(view) }
        }

        func setText(_ item: Item) {
            title = item.title
            provider = item.record?.provider
            detail = item.reference.map { $0 + " · " + item.detail } ?? item.detail
            state = item.state
            age = item.touched > 0 ? ageString(item.touched) : ""
            setAccessibilityLabel(item.searchText)
            setAccessibilityValue([item.reference, age].compactMap { $0 }.joined(separator: " "))
            needsDisplay = true
        }

        override var isFlipped: Bool { true }

        override var backgroundStyle: NSView.BackgroundStyle {
            didSet { if backgroundStyle != oldValue { needsDisplay = true } }
        }

        private struct Styles {
            let title, detail, state, age, claude, codex: [NSAttributedString.Key: Any]

            init(emphasized: Bool) {
                func style(_ font: NSFont, _ color: NSColor, right: Bool = false,
                           truncation: NSLineBreakMode = .byTruncatingTail) -> [NSAttributedString.Key: Any] {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineBreakMode = truncation
                    if right { paragraph.alignment = .right }
                    return [.font: font, .paragraphStyle: paragraph,
                            .foregroundColor: emphasized ? NSColor.alternateSelectedControlTextColor : color]
                }
                title = style(.systemFont(ofSize: NSFont.systemFontSize, weight: .medium), .labelColor)
                detail = style(.systemFont(ofSize: NSFont.smallSystemFontSize), .secondaryLabelColor, truncation: .byTruncatingMiddle)
                state = style(.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium), .secondaryLabelColor, right: true)
                age = style(.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .secondaryLabelColor, right: true)
                let badge = NSFont.systemFont(ofSize: 10, weight: .semibold)
                claude = style(badge, .systemOrange)
                codex = style(badge, .systemTeal)
            }
        }
        private static let normal = Styles(emphasized: false)
        private static let selected = Styles(emphasized: true)

        override func layout() {
            super.layout()
            // The two lines and action columns have fixed metrics. Avoid
            // rebuilding a constraint graph as each row enters the viewport.
            let middle = floor(bounds.midY)
            let right = bounds.maxX - 2
            tagButton.frame = NSRect(x: right - 25, y: middle - 15, width: 25, height: 30)
            filesButton.frame = NSRect(x: right - 50, y: middle - 15, width: 25, height: 30)
            symbol.frame = NSRect(x: 6, y: middle - 9, width: 17, height: 18)
        }

        override func draw(_ dirtyRect: NSRect) {
            let style = backgroundStyle == .emphasized ? Self.selected : Self.normal
            let middle = floor(bounds.midY)
            let end = bounds.maxX - 57
            let x = max(31, end - 65)
            let leading = max(0, x - 39)
            let trailing = max(0, end - x)
            (title as NSString).draw(in: NSRect(x: 31, y: middle - 17, width: leading, height: 17), withAttributes: style.title)
            var subtitle = NSRect(x: 31, y: middle + 2, width: leading, height: 15)
            if let provider {
                let width: CGFloat = provider == .codex ? 34 : 38
                (provider.title as NSString).draw(in: NSRect(x: 31, y: middle + 3, width: min(width, leading), height: 14),
                                                   withAttributes: provider == .codex ? style.codex : style.claude)
                subtitle.origin.x += width + 4
                subtitle.size.width = max(0, leading - width - 4)
            }
            (detail as NSString).draw(in: subtitle, withAttributes: style.detail)
            (state as NSString).draw(in: NSRect(x: x, y: middle - 15, width: trailing, height: 15), withAttributes: style.state)
            (age as NSString).draw(in: NSRect(x: x, y: middle + 2, width: trailing, height: 15), withAttributes: style.age)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func accessibilityPerformPress() -> Bool { press?(); return true }
    }
}
