import AppKit
import CCSCore

/// Opens immediately from recent state. Fresh status can replace an untouched
/// list; once navigation starts, rows stay under the same pointer/selection.
final class SessionOverview: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private final class Table: NSTableView {
        var onOpen: (() -> Void)?, onClose: (() -> Void)?, onInteract: (() -> Void)?, onSearch: (() -> Void)?
        private var pointerArea: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerArea { removeTrackingArea(pointerArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area); pointerArea = area
        }
        override func mouseEntered(with event: NSEvent) { onInteract?() }
        override func mouseDown(with event: NSEvent) { onInteract?(); super.mouseDown(with: event) }
        override func scrollWheel(with event: NSEvent) { onInteract?(); super.scrollWheel(with: event) }
        override func keyDown(with event: NSEvent) {
            onInteract?()
            if event.keyCode == 3 && event.modifierFlags.contains(.command) { onSearch?(); return }
            if event.keyCode == 126 && selectedRow <= 0 { onSearch?(); return }
            if event.keyCode == 53 { onClose?(); return }
            if event.keyCode == 36 || event.keyCode == 76 { onOpen?(); return }
            super.keyDown(with: event)
        }
    }
    let popover = UnicornMenu()
    private let table = Table(), scroll = NSScrollView()
    let search = NSSearchField()
    private let message = NSTextField(labelWithString: "Checking active sessions…")
    private let heading = NSTextField(labelWithString: "Active sessions")
    private let refreshButton = PlainButton()
    private var allTargets = [TerminalSwitchTarget](), targets = [TerminalSwitchTarget](), available = Set<String>(), finished = Set<String>()
    private var pending: TerminalActivitySnapshot?
    private let drafts: VisibleDrafts
    var embeddedDrafts: () -> Set<String> = { [] }
    private var latest: TerminalActivitySnapshot?
    private enum SwitchOrigin {
        case pending, tty(String?), selection(String?)
    }
    private var keysByTTY: [String: String]?
    private var origin: SwitchOrigin = .pending
    private var pendingSteps: Int?
    private var releaseTimer: Timer?
    private var previousApplication: NSRunningApplication?
    var isSwitching: Bool { releaseTimer != nil }
    var highlighted: TerminalSwitchTarget? { targets.indices.contains(table.selectedRow) ? targets[table.selectedRow] : nil }
    private var interacted = false
    private var openFirstWhenLoaded = false
    private var statusText = ""
    private var maximumListHeight: CGFloat = 408
    private var headingWidth: NSLayoutConstraint!
    private var headingHeight: NSLayoutConstraint!
    private var listHeight: NSLayoutConstraint!
    private(set) var generation = 0
    var onSelect: ((TerminalSwitchTarget, [Session]) -> Void)?, onBrowse: (() -> Void)?, onRefresh: (() -> Void)?
    var onClose: (() -> Void)?
    var isShown: Bool { popover.isShown }
    var visibleKeys: [String] { targets.map(\.key) }
    var visibleListHeight: CGFloat { listHeight.constant }
    var hasPendingReorder: Bool { pending != nil }
    var selectableKeys: Set<String> { available }

    init(drafts: VisibleDrafts = VisibleDrafts()) {
        self.drafts = drafts
        super.init()
        drafts.onUpdate = { [weak self] in
            guard let self, self.isShown, let latest = self.latest else { return }
            self.updateList(latest)
        }
        popover.onClose = { [weak self] in self?.menuClosed() }
        let controller = NSViewController(); controller.view = UnicornMenu.Card(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        popover.contentViewController = controller
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        message.font = .systemFont(ofSize: 10); message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        search.placeholderString = "Filter active sessions"
        search.controlSize = .small; search.delegate = self; search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("Filter active sessions by name, topic, folder, provider, or status")
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session")))
        table.headerView = nil; table.style = .plain; table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle; table.intercellSpacing = NSSize(width: 0, height: 2)
        table.rowHeight = 32
        table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(openClicked)
        table.onOpen = { [weak self] in self?.openSelected() }; table.onClose = { [weak self] in self?.cancel() }
        table.onInteract = { [weak self] in self?.noteInteraction() }
        table.onSearch = { [weak self] in
            guard let self else { return }
            self.popover.contentViewController?.view.window?.makeFirstResponder(self.search)
        }
        table.setAccessibilityLabel("Active sessions, attention and unread completions first, then drafts, working, ready, and unavailable")
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0); listHeight.isActive = true
        let browse = PlainButton(title: "All sessions…", target: self, action: #selector(browse))
        browse.restingTint = .linkColor; browse.font = .systemFont(ofSize: 11)
        browse.toolTip = "Open the session picker"
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh sessions")
        refreshButton.target = self; refreshButton.action = #selector(refreshList)
        refreshButton.toolTip = "Refresh sessions and their order"
        refreshButton.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [browse, spacer, refreshButton]); footer.alignment = .centerY
        let stack = NSStackView(views: [heading, search, message, scroll, footer])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false; controller.view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor, constant: -10)])
        headingWidth = heading.widthAnchor.constraint(equalTo: stack.widthAnchor)
        headingHeight = heading.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        NSLayoutConstraint.activate([headingWidth, headingHeight])
        for view in [search, message, scroll, footer] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }
    @discardableResult func show(anchor: NSView, cached: TerminalActivitySnapshot? = nil, finished: Set<String> = []) -> Int {
        endSwitch(); keysByTTY = cached.flatMap { $0.context.targets.isEmpty ? nil : $0.context.keysByTTY }
        generation += 1; interacted = false; pending = nil; allTargets = []; targets = []; available = []; self.finished = finished
        search.stringValue = ""
        let inCard = anchor.window?.delegate is TerminalSessionPopup
        headingWidth.constant = inCard ? -UnicornMenu.headerClearance : 0
        headingHeight.constant = inCard ? UnicornMenu.headerIconSize : 0
        maximumListHeight = min(408, max(102, (anchor.window?.screen?.visibleFrame.height ?? 700) - 210))
        latest = cached
        if let cached {
            drafts.check(cached.context.targets, embedded: embeddedDrafts())
            replaceList(sorted(cached))
        }
        else { table.reloadData(); heading.stringValue = "Active sessions" }
        statusText = cached == nil ? "Checking active sessions…" : "Recent sessions · updating…"
        updateMessage()
        resize()
        popover.showFromUnicorn(anchor)
        popover.contentViewController?.view.window?.makeFirstResponder(search)
        return generation
    }
    func noteInteraction() { interacted = true; openFirstWhenLoaded = false }
    func openFirst() {
        guard isShown else { return }
        if let row = targets.firstIndex(where: { available.contains($0.key) }) {
            openRow(row)
        } else if latest == nil {
            openFirstWhenLoaded = true
        } else {
            close()
        }
    }
    func supply(_ snapshot: TerminalActivitySnapshot, finished: Set<String>, generation: Int) {
        guard isShown, self.generation == generation else { return }
        self.finished = finished
        latest = snapshot
        drafts.check(snapshot.context.targets, embedded: embeddedDrafts())
        keysByTTY = snapshot.context.keysByTTY
        updateList(snapshot)
        if openFirstWhenLoaded {
            openFirstWhenLoaded = false
            openFirst()
        }
    }
    func firstActive(in snapshot: TerminalActivitySnapshot, finished: Set<String>) -> TerminalSwitchTarget? {
        SessionActivity.sorted(snapshot.context.targets, finished: finished,
                               drafts: drafts.keys.union(embeddedDrafts())).first
    }

    private func sorted(_ snapshot: TerminalActivitySnapshot) -> [TerminalSwitchTarget] {
        SessionActivity.sorted(snapshot.context.targets, finished: finished, drafts: drafts.keys)
    }
    private func updateList(_ snapshot: TerminalActivitySnapshot) {
        let fresh = sorted(snapshot)
        if interacted, !allTargets.isEmpty {
            let byKey = Dictionary(fresh.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            available = Set(byKey.keys)
            pending = allTargets.map(\.key) == fresh.map(\.key) ? nil : snapshot
            allTargets = allTargets.map { byKey[$0.key] ?? $0 }
            applyFilter()
        } else {
            replaceList(fresh)
        }
        statusText = fresh.isEmpty ? "No active Terminal sessions found." : pending == nil ? "Up to date" : "List changed · refresh to reorder"
        if !snapshot.context.isComplete { statusText = "Some Terminal tabs could not be checked." }
        if !snapshot.unavailableProviders.isEmpty {
            statusText = snapshot.unavailableProviders.map(\.title).joined(separator: ", ") + " status unavailable; some sessions may be missing."
        }
        updateMessage()
        refreshButton.restingTint = pending == nil ? .secondaryLabelColor : .controlAccentColor
        resolveSwitch()
    }
    private func replaceList(_ sorted: [TerminalSwitchTarget]) {
        allTargets = sorted
        available = Set(allTargets.map(\.key)); pending = nil
        applyFilter()
    }
    private func applyFilter() {
        let keep = targets.indices.contains(table.selectedRow) ? targets[table.selectedRow].key : nil
        let terms = search.stringValue.split(whereSeparator: \.isWhitespace).map(String.init)
        targets = allTargets.filter { target in
            let status = statusDescription(for: target)
            let text = [target.title, target.subtitle, target.session?.provider.title ?? "", target.session?.cwd ?? "", target.session?.status ?? "", status,
                        available.contains(target.key) && drafts.keys.contains(target.key) ? "draft" : "",
                        SessionActivity(status: target.session?.status ?? "unknown").title].joined(separator: " ")
            return terms.allSatisfy { text.localizedStandardContains($0) }
        }
        table.reloadData()
        let fallback = isSwitching ? nil : targets.firstIndex(where: { available.contains($0.key) })
        if let row = keep.flatMap({ key in targets.firstIndex { $0.key == key } }) ?? fallback {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else { table.deselectAll(nil) }
        resize(); updateMessage()
    }
    private func updateMessage() {
        heading.stringValue = search.stringValue.isEmpty ? "Active sessions · \(allTargets.count)" : "Active sessions · \(targets.count) of \(allTargets.count)"
        message.stringValue = !search.stringValue.isEmpty && targets.isEmpty ? "No active sessions match. Try a name, topic, folder, or status." : statusText
        message.toolTip = statusText
    }
    func controlTextDidChange(_ obj: Notification) { noteInteraction(); applyFilter() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.moveDown(_:)) { focusList(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { openSelected(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            guard !textView.hasMarkedText() else { return false }
            cancel()
            return true
        }
        return false
    }
    private func cancel() {
        let previous = previousApplication
        close()
        if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous.activate(options: [])
        }
    }
    func fail(_ error: Error, generation: Int) {
        guard isShown, self.generation == generation else { return }
        openFirstWhenLoaded = false
        if keysByTTY == nil { endSwitch() }
        statusText = allTargets.isEmpty ? "Couldn’t load sessions. Try refresh." : "Couldn’t refresh · showing recent sessions"
        updateMessage()
        message.toolTip = error.localizedDescription
    }
    func close() { endSwitch(); popover.close() }
    private func menuClosed() { openFirstWhenLoaded = false; drafts.clear(); endSwitch(); generation += 1; onClose?() }

    func beginSwitch(step: Int, fromSelection: Bool = false, previous: NSRunningApplication? = nil,
                     optionHeld: @escaping () -> Bool = { NSEvent.modifierFlags.contains(.option) }) {
        guard isShown, !isSwitching else { return }
        previousApplication = previous
        origin = fromSelection ? .selection(highlighted?.key) : .pending
        pendingSteps = step
        noteInteraction()
        table.deselectAll(nil)
        popover.contentViewController?.view.window?.makeFirstResponder(table)
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            guard let self, !optionHeld(), self.pendingSteps == nil else { return }
            self.commitSwitch()
        }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        resolveSwitch()
    }

    func supplyOrigin(tty: String?, generation: Int) {
        guard isShown, self.generation == generation, isSwitching, case .pending = origin else { return }
        origin = .tty(tty)
        resolveSwitch()
    }

    private func resolveSwitch() {
        guard let steps = pendingSteps, let keysByTTY else { return }
        let key: String?
        switch origin {
        case .pending: return
        case .tty(let tty): key = tty.flatMap { keysByTTY[$0] }
        case .selection(let selected): key = selected
        }
        pendingSteps = nil
        selectRelative(to: key, step: steps)
    }

    func cycle(_ step: Int) {
        if let steps = pendingSteps { pendingSteps = steps + step }
        else { selectRelative(to: highlighted?.key, step: step) }
    }

    private func selectRelative(to key: String?, step: Int) {
        let rows = targets.indices.filter { available.contains(targets[$0].key) }
        guard !rows.isEmpty else { return }
        let start = rows.firstIndex { targets[$0].key == key } ?? (step > 0 ? -1 : 0)
        let row = rows[((start + step) % rows.count + rows.count) % rows.count]
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func commitSwitch() {
        guard isShown, isSwitching, pendingSteps == nil else { return }
        guard let highlighted, available.contains(highlighted.key) else { close(); return }
        openSelected()
    }

    func endSwitch() {
        releaseTimer?.invalidate(); releaseTimer = nil
        previousApplication = nil; pendingSteps = nil; origin = .pending
    }
    deinit { releaseTimer?.invalidate() }
    private func resize() {
        listHeight.constant = min(CGFloat(targets.count * 34), maximumListHeight)
        popover.contentSize = NSSize(width: 400, height: 114 + max(0, headingHeight.constant - heading.intrinsicContentSize.height) + listHeight.constant)
    }
    private func focusList() {
        if !targets.isEmpty { popover.contentViewController?.view.window?.makeFirstResponder(table) }
    }
    @objc func refreshList() {
        interacted = false
        if let snapshot = pending {
            supply(snapshot, finished: finished, generation: generation)
        } else {
            message.stringValue = "Updating…"; onRefresh?()
        }
    }
    @objc private func browse() { close(); onBrowse?() }
    @objc private func openClicked() { openRow(table.clickedRow) }
    private func openSelected() { openRow(table.selectedRow) }
    func openRow(_ row: Int) {
        guard targets.indices.contains(row) else { return }
        let target = targets[row]
        guard available.contains(target.key) else { return }
        let sessions = allTargets.compactMap(\.session)
        close(); onSelect?(target, sessions)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { targets.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { available.contains(targets[row].key) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 32 }
    private func statusDescription(for target: TerminalSwitchTarget) -> String {
        guard available.contains(target.key) else { return "No longer confirmed" }
        let activity = SessionActivity(status: target.session?.status ?? "unknown")
        return activity.highlight(finished: finished.contains(target.key)) == .finished
            ? "Finished while away" : SessionActivity.description(for: target.session)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let target = targets[row], enabled = available.contains(targets[row].key)
        let activity = enabled ? SessionActivity(status: target.session?.status ?? "unknown") : .unknown
        let name = NSTextField(labelWithString: target.title); name.font = .systemFont(ofSize: 12, weight: .medium)
        name.textColor = enabled ? .labelColor : .secondaryLabelColor
        let status = statusDescription(for: target)
        let highlight = enabled ? activity.highlight(finished: finished.contains(target.key)) : nil
        let hasDraft = enabled && drafts.keys.contains(target.key)
        let subtitle = [highlight == nil ? "" : status, target.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = NSTextField(labelWithString: subtitle)
        detail.isHidden = subtitle.isEmpty
        detail.font = .systemFont(ofSize: 10); detail.textColor = .secondaryLabelColor
        let dot = StatusDot(color: highlight != nil ? .systemPurple : activity.tint(unattended: false),
                            hasDraft: hasDraft, highlight: highlight)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 12).isActive = true; dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
        let text = NSStackView(views: [name, detail]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 0
        let view = NSView(); text.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dot); view.addSubview(text)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            dot.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            text.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        for label in [name, detail] {
            label.lineBreakMode = .byTruncatingMiddle; label.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let description = [target.title, status, target.session?.provider.title, target.session?.topic.map { "Topic: " + $0.name },
                           target.session.map { shortPath($0.cwd) } ?? target.subtitle, hasDraft ? "Likely unsent input" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
        view.toolTip = description.joined(separator: "\n")
        view.setAccessibilityLabel(description.joined(separator: ", "))
        return view
    }
}
