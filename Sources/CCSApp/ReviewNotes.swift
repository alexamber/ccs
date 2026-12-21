import AppKit

struct ReviewSelection: Equatable, Codable {
    struct Anchor: Equatable, Codable {
        let section: Int64
        let offset: Int
        let rendered: Bool
    }
    struct HTMLRange: Equatable, Codable {
        // Child indexes from document.body, followed by the DOM offset.
        let start: [Int]
        let end: [Int]
    }
    let url: URL
    let location: String
    let excerpt: String
    var anchor: Anchor? = nil
    var htmlRange: HTMLRange? = nil
    var title: String { url.lastPathComponent + " · " + location }
}

final class SelectionCommentButton: NSButton {
    init() {
        super.init(frame: .zero)
        title = "Comment"
        bezelStyle = .push
        bezelColor = .controlAccentColor
        controlSize = .small
        image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        imagePosition = .imageLeading
        sizeToFit()
        toolTip = "Comment on selection for the next prompt (⇧⌘M)"
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func addToMenu(_ menu: NSMenu) {
        let item = NSMenuItem(title: "Add Comment", action: action, keyEquivalent: "m")
        item.keyEquivalentModifierMask = [.command, .shift]
        item.image = image
        item.target = target
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        menu.insertItem(item, at: 0)
    }
}

/// Each running terminal owns its drafts, even while detached from its window.
final class ReviewNotes {
    struct Note: Codable {
        let selection: ReviewSelection
        var comment: String
        var included = false
        private enum CodingKeys: String, CodingKey { case selection, comment }
    }

    private(set) var recoveryWarning: String?
    private(set) var isSavedLocally = false
    private var revision = 0
    private var save: ((_ removed: Bool) -> Void)?
    var supportsRecovery: Bool { save != nil }

    func recover(using store: ReviewNoteRecovery, key: String, provider: String, onChange: @escaping () -> Void) {
        guard notes.isEmpty, save == nil, let ref = WorkspaceSessionHistory.Reference(key),
              ref.provider.rawValue == provider.lowercased(), ref.key == key.lowercased() else { return }
        do {
            notes = try store.load(ref)
            isSavedLocally = !notes.isEmpty
        } catch {
            recoveryWarning = "Couldn’t load saved comments. New comments are temporary."
            return
        }
        save = { [weak self] removed in
            guard let self else { return }
            self.revision += 1
            self.isSavedLocally = false
            store.save(self.notes, for: ref, removed: removed) { [weak self, revision = self.revision] saved in
                guard let self, self.revision == revision else { return }
                self.isSavedLocally = saved && !self.notes.isEmpty
                self.recoveryWarning = saved ? nil : "Couldn’t save changes to review comments."
                onChange()
            }
        }
    }
    private(set) var notes = [Note]()
    var count: Int { notes.filter(\.included).count }

    func add(_ selection: ReviewSelection, comment: String) {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        notes.append(Note(selection: selection, comment: comment, included: true))
        save?(false)
    }
    func edit(_ index: Int, comment: String) {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        notes[index].comment = comment
        save?(false)
    }
    func remove(_ index: Int) {
        notes.remove(at: index)
        save?(true)
    }
    func include(_ index: Int, _ value: Bool) { notes[index].included = value }

    /// Keep terminal control characters (especially a pasted bracket terminator)
    /// out of the byte stream. Never manufacture a Return or use the clipboard.
    func sendSelected(_ deliver: (String) -> Bool) {
        let parts = notes.filter(\.included).map { note in
            let source = note.selection
            return "\(source.url.path) · \(source.location)\nSelected text:\n\(source.excerpt)\nComment: \(note.comment)"
        }
        guard !parts.isEmpty else { return }
        let text = "\n\nReview comments:\n" + parts.joined(separator: "\n\n")
        let safe = String(text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
        })
        if deliver(safe) {
            notes.removeAll(where: \.included)
            save?(true)
        }
    }
}

final class ReviewNotesPanel: NSViewController, NSTextFieldDelegate {
    private final class TopAlignedStack: NSStackView {
        override var isFlipped: Bool { true }
    }

    /// Keep shortcuts local to the row link. Editing, selecting and copying text
    /// elsewhere in the popover continue to use AppKit's responder chain.
    private final class Destination: PlainButton {
        var handleKey: ((NSEvent) -> Bool)?
        override var acceptsFirstResponder: Bool { isEnabled }
        override func keyDown(with event: NSEvent) {
            if handleKey?(event) != true { super.keyDown(with: event) }
        }
    }

    private final class QuoteRule: NSView {
        var included = true { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            (included ? NSColor.controlAccentColor.withAlphaComponent(0.65) : .separatorColor).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
        }
    }

    private let notes: ReviewNotes
    private let selection: ReviewSelection?
    private var editing: Int?
    private let input = NSTextField()
    private let save = NSButton()
    private let width: CGFloat = 390
    private var contentWidth: CGFloat { width - 32 }
    private let stack = TopAlignedStack()
    private let summary = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var rows = [(view: NSView, check: NSButton, destination: Destination, rule: QuoteRule, comment: NSTextField)]()
    var highlightedIndex: Int?
    var onNavigate: ((ReviewSelection) -> Void)?
    var onDismiss: (() -> Void)?
    var onChange: (() -> Void)?

    init(notes: ReviewNotes, selection: ReviewSelection?) {
        self.notes = notes
        self.selection = selection
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 120))
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        view.addSubview(scroll)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        input.placeholderString = "Add a comment"
        input.setAccessibilityLabel("Comment on selection")
        input.bezelStyle = .roundedBezel
        input.delegate = self
        input.target = self
        input.action = #selector(saveNote)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        save.target = self
        save.action = #selector(saveNote)
        save.bezelStyle = .push
        save.bezelColor = .controlAccentColor
        save.image = NSImage(systemSymbolName: "return", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        save.imagePosition = .imageTrailing
        save.setContentHuggingPriority(.required, for: .horizontal)
        summary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        summary.textColor = .secondaryLabelColor
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if selection != nil { view.window?.makeFirstResponder(input) }
        else { focusRow(highlightedIndex ?? 0) }
    }

    private func append(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
    }

    private func button(_ icon: String, _ label: String, _ action: Selector, index: Int = 0) -> NSButton {
        let button = PlainButton()
        WorkspaceControls.icon(button, icon, label)
        button.controlSize = .small
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
        button.target = self
        button.action = action
        button.tag = index
        return button
    }

    private func heading(_ title: String, symbol: String, trailing: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .controlAccentColor
        let header = NSStackView(views: [icon, label, NSView(), trailing])
        header.spacing = 6
        return header
    }

    private func quote(_ excerpt: String, width: CGFloat, rule: QuoteRule) -> NSView {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let sample = excerpt.prefix(121)
        let source: NSView
        if sample.count <= 120, sample.filter(\.isNewline).count < 4 {
            let field = NSTextField(wrappingLabelWithString: excerpt)
            field.font = font
            field.textColor = .secondaryLabelColor
            field.lineBreakMode = .byCharWrapping
            field.preferredMaxLayoutWidth = width - 11
            field.isSelectable = true
            source = field
        } else {
            // Long selections stay inspectable without pushing the editor offscreen.
            let preview = NSTextView.scrollableTextView()
            preview.scrollerStyle = .overlay
            preview.borderType = .noBorder
            preview.drawsBackground = false
            let text = preview.documentView as! NSTextView
            text.isEditable = false
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.font = font
            text.textColor = .secondaryLabelColor
            text.string = excerpt
            text.setAccessibilityLabel("Selected text")
            text.layoutManager?.allowsNonContiguousLayout = true
            preview.heightAnchor.constraint(equalToConstant: 62).isActive = true
            source = preview
        }
        let line = NSStackView(views: [rule, source])
        line.spacing = 9
        line.alignment = .top
        rule.widthAnchor.constraint(equalToConstant: 2).isActive = true
        rule.heightAnchor.constraint(equalTo: source.heightAnchor).isActive = true
        source.widthAnchor.constraint(equalToConstant: width - 11).isActive = true
        return line
    }

    private func composer(_ selection: ReviewSelection) {
        let header = heading(selection.title, symbol: WorkspaceControls.fileSymbol(selection.url),
                             trailing: button("xmark", "Cancel", #selector(cancel)))
        header.toolTip = selection.url.path
        append(header)
        append(quote(selection.excerpt, width: contentWidth, rule: QuoteRule()))
        input.stringValue = ""
        append(input)
        let help = NSTextField(labelWithString: notes.supportsRecovery ? "Saved with selection on this Mac" : "Only in this session")
        help.toolTip = "Includes the selected text"
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        save.title = "Add to next prompt"
        save.isEnabled = false
        append(NSStackView(views: [help, NSView(), save]))
    }

    private func queue() {
        updateSummary()
        append(heading("Next prompt", symbol: "paperclip", trailing: summary))
        let hint = NSTextField(wrappingLabelWithString: notes.recoveryWarning ?? (notes.supportsRecovery
            ? "Comments and selections saved on this Mac reopen unchecked."
            : "Closing the terminal discards these comments."))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        append(hint)
        for (index, note) in notes.notes.enumerated() {
            let line = NSBox()
            line.boxType = .separator
            append(line)
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            check.state = note.included ? .on : .off
            check.tag = index
            check.toolTip = "Include the comment and selected text in the next prompt"
            check.setAccessibilityLabel("Include \(note.selection.title) in next prompt")
            let jump = Destination(title: note.selection.title, target: self, action: #selector(navigate(_:)))
            jump.tag = index
            jump.alignment = .left
            jump.cell?.lineBreakMode = .byTruncatingMiddle
            jump.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            jump.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
            jump.imagePosition = .imageTrailing
            jump.toolTip = "Go to " + note.selection.url.path + " (↩)"
            jump.setAccessibilityLabel("Go to " + note.selection.title)
            jump.setAccessibilityHelp("Use the arrow keys to select a comment, Space to include it and Return to go to the selection.")
            jump.handleKey = { [weak self] event in self?.handle(event, at: index) ?? false }
            let header: NSStackView
            if let editing {
                // Keep the entire row width for the comment and make the other
                // file names plain labels until the draft is saved or cancelled.
                let name = NSTextField(labelWithString: note.selection.title)
                name.font = .systemFont(ofSize: 12, weight: editing == index ? .semibold : .medium)
                name.textColor = editing == index ? .labelColor : .secondaryLabelColor
                name.lineBreakMode = .byTruncatingMiddle
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                header = NSStackView(views: [name, NSView()])
                if editing == index {
                    let cancel = PlainButton(title: "Cancel", target: self, action: #selector(cancel))
                    cancel.font = .systemFont(ofSize: 12)
                    cancel.toolTip = "Cancel edit (Esc)"
                    save.title = "Save"
                    save.controlSize = .small
                    save.isEnabled = true
                    header.addArrangedSubview(cancel)
                    header.addArrangedSubview(save)
                }
            } else {
                let edit = button("pencil", "Edit comment", #selector(editNote(_:)), index: index)
                let remove = button("trash", "Remove comment", #selector(deleteNote(_:)), index: index)
                header = NSStackView(views: [jump, NSView(), edit, remove])
            }
            header.spacing = 4
            let rule = QuoteRule()
            let comment = NSTextField(wrappingLabelWithString: note.comment)
            comment.font = .systemFont(ofSize: 13)
            comment.isSelectable = true
            let bodyWidth = contentWidth - 24
            comment.preferredMaxLayoutWidth = bodyWidth
            let body = NSStackView()
            body.orientation = .vertical
            body.alignment = .leading
            body.spacing = 5
            body.addArrangedSubview(header)
            body.addArrangedSubview(quote(note.selection.excerpt, width: bodyWidth, rule: rule))
            if editing == index {
                input.stringValue = note.comment
                body.addArrangedSubview(input)
            } else {
                body.addArrangedSubview(comment)
            }
            body.widthAnchor.constraint(equalToConstant: bodyWidth).isActive = true
            for child in body.arrangedSubviews { child.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
            let row = NSStackView(views: [check, body])
            row.spacing = 6
            row.alignment = .top
            check.widthAnchor.constraint(equalToConstant: 18).isActive = true
            check.heightAnchor.constraint(equalToConstant: 20).isActive = true
            rows.append((row, check, jump, rule, comment))
            styleRow(index)
            append(row)
        }
    }

    private func styleRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let row = rows[index]
        let included = row.check.state == .on
        row.destination.font = .systemFont(ofSize: 12, weight: highlightedIndex == index ? .bold : .medium)
        row.destination.restingTint = included || highlightedIndex == index ? .controlAccentColor : .secondaryLabelColor
        row.rule.included = included
        row.comment.textColor = included ? .labelColor : .secondaryLabelColor
    }

    private func focusRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let prior = highlightedIndex
        highlightedIndex = index
        if let prior { styleRow(prior) }
        styleRow(index)
        let row = rows[index]
        view.window?.makeFirstResponder(row.destination)
        let frame = stack.convert(row.view.bounds, from: row.view)
        let height = min(frame.height + 16, scroll.contentView.bounds.height)
        stack.scrollToVisible(NSRect(x: 0, y: max(0, frame.minY - 8), width: 1, height: height))
    }

    private func handle(_ event: NSEvent, at index: Int) -> Bool {
        guard rows.indices.contains(index), editing == nil,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 126: focusRow(max(0, index - 1))
        case 125: focusRow(min(rows.count - 1, index + 1))
        case 49:
            if !event.isARepeat { rows[index].check.performClick(nil); focusRow(index) }
        case 36, 76: navigate(rows[index].destination)
        case 53: cancel()
        default: return false
        }
        return true
    }

    @objc private func navigate(_ sender: NSButton) {
        guard notes.notes.indices.contains(sender.tag), editing == nil else { return }
        let source = notes.notes[sender.tag].selection
        onDismiss?()
        onNavigate?(source)
    }

    private func reload() {
        let origin = scroll.contentView.bounds.origin
        rows.removeAll()
        for child in stack.arrangedSubviews { stack.removeArrangedSubview(child); child.removeFromSuperview() }
        if let selection { composer(selection) } else { queue() }
        let size = NSSize(width: width, height: min(390, ceil(stack.fittingSize.height)))
        preferredContentSize = size
        view.setFrameSize(size)
        view.layoutSubtreeIfNeeded()
        let bottom = max(0, stack.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(origin.y, bottom)))
    }

    func controlTextDidChange(_ obj: Notification) {
        save.isEnabled = !input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        cancel()
        return true
    }

    @objc private func cancel() {
        guard let index = editing else { onDismiss?(); return }
        editing = nil
        reload()
        focusRow(index)
    }

    @objc private func saveNote() {
        let comment = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        if let editing, notes.notes.indices.contains(editing) {
            notes.edit(editing, comment: comment)
            cancel()
        } else if let selection {
            notes.add(selection, comment: comment)
            onDismiss?()
        } else { return }
        onChange?()
    }

    @objc private func editNote(_ sender: NSButton) {
        guard editing == nil, notes.notes.indices.contains(sender.tag) else { return }
        editing = sender.tag
        highlightedIndex = sender.tag
        reload()
        view.window?.makeFirstResponder(input)
        input.scrollToVisible(input.bounds.insetBy(dx: 0, dy: -10))
    }

    private func updateSummary() {
        summary.stringValue = "\(notes.count) of \(notes.notes.count) included"
        summary.toolTip = "Only checked comments and their selected text are attached to your next prompt."
    }

    @objc private func toggle(_ sender: NSButton) {
        guard notes.notes.indices.contains(sender.tag) else { return }
        notes.include(sender.tag, sender.state == .on)
        styleRow(sender.tag)
        updateSummary()
        onChange?()
    }

    @objc private func deleteNote(_ sender: NSButton) {
        guard editing == nil, notes.notes.indices.contains(sender.tag) else { return }
        notes.remove(sender.tag)
        if notes.notes.isEmpty { onDismiss?() }
        else {
            highlightedIndex = nil
            reload()
            focusRow(min(sender.tag, notes.notes.count - 1))
        }
        onChange?()
    }
}
