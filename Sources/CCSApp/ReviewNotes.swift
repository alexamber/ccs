import AppKit

struct ReviewSelection: Equatable {
    struct Anchor: Equatable {
        let section: Int64
        let offset: Int
        let rendered: Bool
    }
    let url: URL
    let location: String
    let excerpt: String
    var anchor: Anchor? = nil
    var title: String { url.lastPathComponent + " · " + location }
}

/// Each running terminal owns its drafts, even while detached from its window.
final class ReviewNotes {
    struct Note {
        let selection: ReviewSelection
        var comment: String
        var included = true
    }
    private(set) var notes = [Note]()
    var count: Int { notes.filter(\.included).count }

    func add(_ selection: ReviewSelection, comment: String) {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        notes.append(Note(selection: selection, comment: comment))
    }
    func edit(_ index: Int, comment: String) {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        notes[index].comment = comment
    }
    func remove(_ index: Int) { notes.remove(at: index) }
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
        if deliver(safe) { notes.removeAll(where: \.included) }
    }
}

final class ReviewNotesPanel: NSViewController, NSTextFieldDelegate {
    private let notes: ReviewNotes
    private var selection: ReviewSelection?
    private var editing: Int?
    private let input = NSTextField()
    private let save = NSButton()
    private let width: CGFloat = 356
    private final class TopAlignedStack: NSStackView {
        override var isFlipped: Bool { true }
    }
    private let stack = TopAlignedStack()
    private let heading = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    var onNavigate: ((ReviewSelection) -> Void)?
    var highlightedIndex: Int?
    private var destinations = [NSButton]()
    var onDismiss: (() -> Void)?
    var onChange: (() -> Void)?

    init(notes: ReviewNotes, selection: ReviewSelection?) {
        self.notes = notes
        self.selection = selection
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let size = NSSize(width: width, height: 120)
        view = NSView(frame: NSRect(origin: .zero, size: size))
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        view.addSubview(scroll)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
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
        save.setContentHuggingPriority(.required, for: .horizontal)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        reload()
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        if selection != nil { view.window?.makeFirstResponder(input) }
        else if let index = highlightedIndex, destinations.indices.contains(index) {
            let destination = destinations[index]
            let frame = stack.convert(destination.bounds, from: destination)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, frame.minY - 12)))
            view.window?.makeFirstResponder(destination)
        }
    }

    private func append(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
    }
    private func button(_ icon: String, _ label: String, _ action: Selector, index: Int = 0) -> NSButton {
        let button = PlainButton()
        WorkspaceControls.icon(button, icon, label)
        button.controlSize = .small
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.target = self
        button.action = action
        button.tag = index
        return button
    }

    private func excerpt(_ selection: ReviewSelection) {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let sample = selection.excerpt.prefix(161)
        if sample.count <= 160, sample.filter(\.isNewline).count < 4 {
            let field = NSTextField(wrappingLabelWithString: selection.excerpt)
            field.font = font
            field.textColor = .secondaryLabelColor
            field.preferredMaxLayoutWidth = width - 32
            field.isSelectable = true
            append(field)
            return
        }
        // Keep the entire selection inspectable without sizing the popover
        // or pushing the input field down by thousands of lines.
        let preview = NSTextView.scrollableTextView()
        preview.scrollerStyle = .overlay
        preview.borderType = .noBorder
        preview.drawsBackground = false
        let text = preview.documentView as! NSTextView
        text.isEditable = false
        text.drawsBackground = false
        text.font = font
        text.textColor = .secondaryLabelColor
        text.string = selection.excerpt
        text.setAccessibilityLabel("Selected text")
        text.layoutManager?.allowsNonContiguousLayout = true
        preview.heightAnchor.constraint(equalToConstant: 78).isActive = true
        append(preview)
    }

    private func composer(_ selection: ReviewSelection) {
        let name = NSTextField(labelWithString: selection.title)
        name.toolTip = selection.url.path
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        icon.contentTintColor = .controlAccentColor
        append(NSStackView(views: [icon, name, NSView(), button("xmark", "Cancel", #selector(cancel))]))
        excerpt(selection)
        save.title = editing == nil ? "Add" : "Save"
        input.stringValue = editing.map { notes.notes[$0].comment } ?? ""
        save.isEnabled = !input.stringValue.isEmpty
        append(NSStackView(views: [input, save]))
    }

    private func queue() {
        updateHeading()
        append(heading)
        for (index, note) in notes.notes.enumerated() {
            let line = NSBox()
            line.boxType = .separator
            append(line)
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            check.state = note.included ? .on : .off
            check.tag = index
            check.font = .systemFont(ofSize: 12, weight: .medium)
            check.toolTip = note.selection.url.path
            check.setAccessibilityLabel("Include \(note.selection.title) in next prompt")
            let jump = PlainButton(title: note.selection.title, target: self, action: #selector(navigate(_:)))
            jump.tag = index
            jump.alignment = .left
            jump.font = .systemFont(ofSize: 12, weight: highlightedIndex == index ? .bold : .medium)
            jump.restingTint = .linkColor
            jump.cell?.lineBreakMode = .byTruncatingMiddle
            jump.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            jump.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
            jump.imagePosition = .imageTrailing
            jump.toolTip = "Go to " + note.selection.url.path
            jump.setAccessibilityLabel("Go to " + note.selection.title)
            destinations.append(jump)
            let edit = button("pencil", "Edit comment", #selector(editNote(_:)), index: index)
            let remove = button("trash", "Remove comment", #selector(deleteNote(_:)), index: index)
            let row = NSStackView(views: [check, jump, NSView(), edit, remove])
            row.spacing = 4
            append(row)
            excerpt(note.selection)
            let comment = NSTextField(wrappingLabelWithString: note.comment)
            comment.font = .systemFont(ofSize: 13)
            comment.preferredMaxLayoutWidth = width - 32
            comment.isSelectable = true
            append(comment)
        }
    }

    @objc private func navigate(_ sender: NSButton) {
        guard notes.notes.indices.contains(sender.tag) else { return }
        let source = notes.notes[sender.tag].selection
        onDismiss?()
        onNavigate?(source)
    }

    private func reload() {
        destinations.removeAll()
        for child in stack.arrangedSubviews { stack.removeArrangedSubview(child); child.removeFromSuperview() }
        if let selection { composer(selection) } else { queue() }
        let size = NSSize(width: width, height: min(390, ceil(stack.fittingSize.height)))
        preferredContentSize = size
        view.setFrameSize(size)
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
    }

    func controlTextDidChange(_ obj: Notification) {
        save.isEnabled = !input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)) else { return false }
        cancel()
        return true
    }

    @objc private func cancel() {
        guard editing != nil else { onDismiss?(); return }
        editing = nil
        selection = nil
        reload()
    }

    @objc private func saveNote() {
        guard let selection, !input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let editing {
            notes.edit(editing, comment: input.stringValue)
            cancel()
        } else {
            notes.add(selection, comment: input.stringValue)
            onDismiss?()
        }
        onChange?()
    }

    @objc private func editNote(_ sender: NSButton) {
        editing = sender.tag
        selection = notes.notes[sender.tag].selection
        reload()
        view.window?.makeFirstResponder(input)
    }

    private func updateHeading() {
        heading.stringValue = "Next prompt · \(notes.count) of \(notes.notes.count) selected"
    }

    @objc private func toggle(_ sender: NSButton) {
        notes.include(sender.tag, sender.state == .on)
        updateHeading()
        onChange?()
    }

    @objc private func deleteNote(_ sender: NSButton) {
        highlightedIndex = nil
        notes.remove(sender.tag)
        if notes.notes.isEmpty { onDismiss?() } else { reload() }
        onChange?()
    }
}
