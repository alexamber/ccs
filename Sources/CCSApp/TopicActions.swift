import AppKit
import CCSCore

/// A stable entry point in Uni. Choosing a destination is a separate click.
final class TopicActions: NSButton {
    let choices = NSView()
    private lazy var buttonWidth = widthAnchor.constraint(equalToConstant: 36)
    private var choicesHeight: NSLayoutConstraint!
    private(set) var chooser: TopicChooser?
    var onLayout: (() -> Void)?
    private var catalog: TopicCatalog?, session: Session?, suggestion: SessionTopic?
    private var evidenceRequest: Operation?
    private var busy = false
    var engine: Engine?
    var onBrowse: ((SessionTopic) -> Void)?
    var onChange: ((Session, TopicCatalog) -> Void)?

    init() {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .rounded
        image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        imagePosition = .imageOnly
        cell?.lineBreakMode = .byTruncatingTail
        font = .systemFont(ofSize: 12, weight: .medium)
        target = self; action = #selector(toggleChooser)
        keyEquivalent = "t"; keyEquivalentModifierMask = .command
        isEnabled = false
        buttonWidth.isActive = true
        choices.isHidden = true
        choicesHeight = choices.heightAnchor.constraint(equalToConstant: 0)
        choicesHeight.isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func display(_ next: Session?, catalog newCatalog: TopicCatalog?) {
        let topic = next.flatMap { newCatalog?.topic(for: $0) }
        let changed = next?.key != session?.key || catalog?.topics != newCatalog?.topics
            || topic != session.flatMap { catalog?.topic(for: $0) }
        session = next; catalog = newCatalog
        if changed {
            closeChooser()
            evidenceRequest?.cancel(); suggestion = nil
            if let next, let newCatalog, !newCatalog.topics.isEmpty, topic == nil {
                let operation = Operation(); evidenceRequest = operation
                engine?.loadTopicSuggestion(next, catalog: newCatalog, operation: operation) { [weak self] result in
                    guard !operation.isCancelled else { return }
                    self?.suggestion = try? result.get()
                }
            }
        }
        title = topic?.name ?? ""
        imagePosition = topic == nil ? .imageOnly : .imageLeading
        buttonWidth.constant = min(136, max(36, ceil(intrinsicContentSize.width)))
        toolTip = topic.map { "Manage topic · " + $0.name + " (⌘T)" } ?? "Choose a topic for this session (⌘T)"
        setAccessibilityLabel(toolTip)
        isEnabled = !busy && next != nil && newCatalog != nil
    }

    @objc private func toggleChooser() {
        if chooser != nil { closeChooser(); return }
        guard !busy, let session, let catalog else { return }
        let current = catalog.applying(to: session)
        let controller = TopicChooser(session: current, catalog: catalog, showCurrent: true, suggestion: suggestion)
        controller.onCancel = { [weak self] in self?.closeChooser() }
        controller.onResize = { [weak self] size in
            self?.choicesHeight.constant = size.height
            self?.onLayout?()
        }
        controller.list.onPick = { [weak self, weak controller] choice in
            guard let self, let controller, self.chooser === controller, self.session?.key == current.key else { return }
            self.closeChooser()
            switch choice {
            case .all: break
            case .topic(let topic, _) where topic == current.topic: self.onBrowse?(topic)
            case .topic(let topic, _): self.perform(for: current) { try $0.fileFromPicker(current, in: topic.folder) }
            case .create(let name): self.perform(for: current) { try $0.fileFromPicker(current, in: name) }
            case .remove: self.perform(for: current) { try $0.undoDisplayedFiling(current) }
            }
        }
        chooser = controller
        let view = controller.view
        view.translatesAutoresizingMaskIntoConstraints = false
        choices.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: choices.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: choices.trailingAnchor),
            view.topAnchor.constraint(equalTo: choices.topAnchor),
            view.bottomAnchor.constraint(equalTo: choices.bottomAnchor),
        ])
        choices.isHidden = false
        onLayout?()
        if controller.field.isHidden { controller.list.focus { [weak self] in self?.closeChooser() } }
        else { window?.makeFirstResponder(controller.field) }
    }

    private func closeChooser() {
        guard let chooser else { return }
        chooser.view.removeFromSuperview()
        self.chooser = nil
        choices.isHidden = true
        onLayout?()
        window?.makeFirstResponder(self)
    }

    private func perform(for target: Session, _ work: @escaping (SessionService) throws -> Void) {
        guard !busy, let engine else { return }
        busy = true; isEnabled = false
        engine.perform({ service, _ in
            try work(service)
            return try service.topicLibrary.load()
        }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let catalog):
                if self.session?.key == target.key { self.display(target, catalog: catalog) }
                self.onChange?(target, catalog)
            case .failure(let error): showError(error, window: self.window)
            }
            self.isEnabled = self.session != nil && self.catalog != nil
        }
    }
}

extension SessionService {
    func applyTopicChoice(_ choice: PickerTopics.Choice, to session: Session) throws -> TopicCatalog {
        switch choice {
        case .all: break
        case .remove: try undoDisplayedFiling(session)
        case .create(let name): try fileFromPicker(session, in: name)
        case .topic(let topic, _): try fileFromPicker(session, in: topic.folder)
        }
        return try topicLibrary.load()
    }

    func fileFromPicker(_ session: Session, in name: String) throws {
        let current = try filingSession(key: session.key)
        guard current.topic == session.topic else { throw CCSError.message("This session’s topic changed. Choose it again.") }
        let topic = try topicLibrary.create(name)
        if case .waiting = try joinTopic(topic, session: current) { try scheduleTopicFiling(current.key) }
        UserDefaults.standard.set(topic.folder, forKey: "lastFiledTopic")
    }

    func undoDisplayedFiling(_ session: Session) throws {
        try undoTopic(key: session.key, displayed: session)
        if case .waiting = try completeTopicFiling(key: session.key) { try scheduleTopicFiling(session.key) }
    }
}
