import AppKit
import CCSCore

/// Shared by the session chooser, Topics pane and launcher. The host owns the
/// actual operation so cancelling or leaving the field never creates a folder.
final class TopicCreationForm: NSStackView, NSTextFieldDelegate {
    static let preferredWidth: CGFloat = 228
    static let preferredHeight: CGFloat = 82

    let nameField = NSTextField()
    let confirm: NSButton
    let cancel = PlainButton(title: "Cancel", target: nil, action: nil)
    var onCreate: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let hint = NSTextField(labelWithString: "")
    private let guidance: String
    private var existingNames: [String] = []
    private var completed = false

    init(attaching: Bool) {
        confirm = NSButton(title: attaching ? "Create & Attach" : "Create", target: nil, action: nil)
        guidance = attaching ? "Attach this session to a new topic." : "Create a new topic folder."
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        nameField.placeholderString = "Topic name"
        nameField.setAccessibilityLabel("Topic name")
        nameField.delegate = self
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.font = .systemFont(ofSize: 11)
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancel.font = .systemFont(ofSize: 12)
        cancel.target = self
        cancel.action = #selector(cancelOperation(_:))
        confirm.controlSize = .small
        confirm.bezelStyle = .rounded
        confirm.target = self
        confirm.action = #selector(submit)
        let actions = NSStackView(views: [NSView(), cancel, confirm])
        actions.alignment = .centerY
        for control in [nameField, hint, actions] {
            addArrangedSubview(control)
            control.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        heightAnchor.constraint(equalToConstant: Self.preferredHeight).isActive = true
        validate()
    }

    required init?(coder: NSCoder) { fatalError() }

    func prepare(existingNames: [String], suggestedName: String = "") {
        completed = false
        nameField.stringValue = suggestedName
        update(existingNames: existingNames)
    }

    func update(existingNames: [String]) {
        self.existingNames = existingNames
        validate()
    }

    func focus() {
        window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    private var name: String { nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func validate() {
        let name = self.name
        let problem: String?
        if name.isEmpty { problem = nil }
        else if name.utf8.count > 160 { problem = "Choose a shorter topic name." }
        else if name.hasPrefix(".") { problem = "Start without a period." }
        else if !TopicLibrary.isValidName(name) { problem = "Avoid /, : and line breaks." }
        else if existingNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            problem = "This topic already exists."
        } else { problem = nil }
        hint.stringValue = problem ?? guidance
        hint.textColor = problem == nil ? .secondaryLabelColor : .systemRed
        nameField.setAccessibilityHelp(hint.stringValue)
        confirm.isEnabled = !completed && !name.isEmpty && problem == nil
    }

    @objc func submit() {
        validate()
        guard confirm.isEnabled, let onCreate else { return }
        completed = true
        confirm.isEnabled = false
        onCreate(name)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !completed else { return }
        completed = true
        confirm.isEnabled = false
        onCancel?()
    }

    func controlTextDidChange(_ obj: Notification) { validate() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): submit()
        case #selector(NSResponder.cancelOperation(_:)): cancelOperation(nil)
        default: return false
        }
        return true
    }
}
