import AppKit

/// Pane shortcuts and the Workspace menu stay available in every layout.
enum WorkspacePane: CaseIterable {
    case sidebar, document, terminal, sessions

    var title: String {
        switch self {
        case .sidebar: return "Sidebar"
        case .document: return "Document"
        case .terminal: return "Terminal"
        case .sessions: return "Sessions"
        }
    }

    var key: String {
        switch self {
        case .sidebar: return "b"
        case .document: return "0"
        case .terminal: return "j"
        case .sessions: return "k"
        }
    }

    var action: Selector {
        switch self {
        case .sidebar: return #selector(ReportDesk.toggleSidebar)
        case .document: return #selector(ReportDesk.toggleArtifact)
        case .terminal: return #selector(ReportDesk.toggleTerminal)
        case .sessions: return #selector(ReportDesk.toggleChooser)
        }
    }
}

/// AppKit can treat borderless title-bar buttons as draggable background.
final class WorkspaceTitleButton: PlainButton {
    var fileURL: URL?
    var configureFileMenu: ((FileContextMenu) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let commands = super.menu(for: event)
        guard let menu = FileContextMenu(url: fileURL, including: commands) else { return commands }
        configureFileMenu?(menu)
        return menu
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if imagePosition == .imageLeading { size.width += 10 }
        return size
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered && isEnabled && imagePosition == .imageLeading {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Each title browses its list. Only the pane button changes document visibility.
final class WorkspaceHeader: NSStackView {
    let topic = WorkspaceTitleButton(), artifact = WorkspaceTitleButton(), session = WorkspaceTitleButton()

    let agents = WorkspaceTitleButton()
    let previewToggle = WorkspaceTitleButton()

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 10
        layoutTitlebar(fullScreen: false)
        setAccessibilityLabel("Workspace navigation")
        topic.title = "No topic"
        topic.setAccessibilityLabel("Workspace topic")
        topic.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        artifact.title = "Files"
        artifact.setAccessibilityLabel("Files")
        artifact.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        artifact.symbolConfiguration = .init(paletteColors: [.systemGray])
        session.title = "Sessions"
        session.identifier = .init("pane.sessions")
        session.setAccessibilityLabel("Sessions")
        session.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: nil)

        func addName(_ button: PlainButton, minimum: CGFloat, maximum: CGFloat, compression: Float) {
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.cell?.lineBreakMode = .byTruncatingMiddle
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.setContentCompressionResistancePriority(.init(rawValue: compression), for: .horizontal)
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: minimum).isActive = true
            button.widthAnchor.constraint(lessThanOrEqualToConstant: maximum).isActive = true
            addArrangedSubview(button)
        }
        addName(topic, minimum: 58, maximum: 210, compression: 252)
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.alphaValue = 0.65
        divider.heightAnchor.constraint(equalToConstant: 12).isActive = true
        addArrangedSubview(divider)
        addName(artifact, minimum: 84, maximum: 290, compression: 251)
        previewToggle.identifier = .init("pane.document")
        previewToggle.widthAnchor.constraint(equalToConstant: 26).isActive = true
        previewToggle.heightAnchor.constraint(equalToConstant: 26).isActive = true
        addArrangedSubview(previewToggle)
        setCustomSpacing(3, after: artifact)

        // Keep the session next to the unicorn when it docks at the trailing edge.
        addArrangedSubview(NSView())
        agents.title = "Agents"
        agents.image = NSImage(systemSymbolName: "person.2", accessibilityDescription: nil)
        agents.toolTip = "View linked Codex agents (read only)"
        agents.setAccessibilityLabel("Agents")
        agents.isHidden = true
        addName(agents, minimum: 70, maximum: 96, compression: 253)
        addName(session, minimum: 76, maximum: 380, compression: 250)
        // Leave room for the session name when all three labels are long.
        topic.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.19).isActive = true
        artifact.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.26).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func layoutTitlebar(fullScreen: Bool) {
        edgeInsets = NSEdgeInsets(top: 4, left: fullScreen ? 14 : 92, bottom: 6, right: 10)
    }

    override var mouseDownCanMoveWindow: Bool { true }

    func updateBrowser(section: WorkspaceBrowser.Section?, topicPath: String?, topicHelp: String,
                       document: URL?, visible: Bool) {
        for (button, tab, path, help) in [
            (topic, WorkspaceBrowser.Section.topics, topicPath, topicHelp),
            (artifact, .files, document?.path, "Right-click for document options")
        ] {
            let open = section == tab
            let action = (open ? "Hide " : "Show ") + tab.title
            button.toolTip = [action, path, help].compactMap { $0 }.joined(separator: "\n")
            button.setAccessibilityHelp(button.toolTip)
            button.setAccessibilityExpanded(open)
            button.restingTint = open ? .labelColor : .secondaryLabelColor
        }
        if previewToggle.isHidden != (document == nil) {
            previewToggle.isHidden = document == nil
            setCustomSpacing(document == nil ? spacing : 3, after: artifact)
        }
        guard document != nil else { return }
        let action = visible ? "Hide Document (⌘0)" : "Show Document (⌘0)"
        if previewToggle.toolTip != action {
            let symbol = visible ? "rectangle.lefthalf.filled" : "rectangle.split.2x1"
            WorkspaceControls.icon(previewToggle, symbol, action)
            previewToggle.setAccessibilityExpanded(visible)
            previewToggle.restingTint = visible ? .labelColor : .secondaryLabelColor
        }
    }

    func updateSession(title: String?, status: ReportSessionPicker.Status?, open: Bool, starting: Bool, canHide: Bool) {
        let label = starting ? "Starting…" : title ?? "Sessions"
        if session.title != label { session.title = label }
        session.isEnabled = !starting
        session.setAccessibilityExpanded(open)
        session.setAccessibilityLabel(starting ? label : title.map { "Sessions, " + $0 } ?? label)
        session.restingTint = open ? .labelColor : .secondaryLabelColor
        let action = open ? (canHide ? "Hide Sessions (⌘K)" : "Search Sessions") : "Show Sessions (⌘K)"
        let help = [starting ? "Opening a session…" : action, title, status?.title, "Right-click for session actions"]
            .compactMap { $0 }.joined(separator: "\n")
        if session.toolTip != help {
            session.toolTip = help
            session.setAccessibilityHelp(help)
            // A one-color palette flattens the filled symbol into a solid block.
            // Keep the list cutouts legible and show pane state with the title.
            var image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: nil)
            if let status, status.activity != .unknown || status.group == .finished || status.hasDraft {
                image = image?.withSymbolConfiguration(.init(paletteColors: [status.color]))
            }
            session.image = image
        }
    }
}
