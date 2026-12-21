import AppKit
import CCSCore

extension SessionActivity {
    func tint(unattended: Bool) -> NSColor {
        switch self {
        case .attention: return .systemPurple
        case .busy: return .systemYellow
        case .ready: return unattended ? .systemPurple : .systemGreen
        case .unknown: return .secondaryLabelColor
        }
    }
}

extension Session {
    /// Use the history fields already loaded for search. Only visible rows ask
    /// for snippets, including while a large history is being filtered.
    var pickerExcerpt: String? {
        for value in [recap, last, provider == .codex ? prompts : ""] where !value.isEmpty {
            let text = cleanText(String(value.prefix(160)))
            guard !text.isEmpty, text != title, !title.hasPrefix(text) else { continue }
            if !title.isEmpty, text.hasPrefix(title) { continue }
            return text
        }
        return nil
    }
}

extension SessionActivity.Highlight {
    var symbolName: String {
        self == .attention ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
    }
}

final class PickerSurface: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}

final class PickerPanel: NSPanel {
    var onFocusChange: (() -> Void)?
    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let changed = super.makeFirstResponder(responder)
        if changed { onFocusChange?() }
        return changed
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class PickerRow: NSTableRowView {
    var activeSelection: (() -> Bool)?
    override func drawSelection(in dirtyRect: NSRect) {
        let active = activeSelection?() ?? true
        (active ? NSColor.controlAccentColor.withAlphaComponent(0.22) : NSColor.labelColor.withAlphaComponent(0.07)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 7, yRadius: 7).fill()
    }
}

final class StatusDot: NSView {
    let color: NSColor
    let hasDraft: Bool

    private let highlight: SessionActivity.Highlight?

    init(color: NSColor, hasDraft: Bool, highlight: SessionActivity.Highlight? = nil) {
        self.highlight = highlight
        self.color = color
        self.hasDraft = hasDraft
        super.init(frame: .zero)
        if let highlight, let image = NSImage(systemSymbolName: highlight.symbolName, accessibilityDescription: nil) {
            let symbol = NSImageView(image: image)
            symbol.imageScaling = .scaleProportionallyUpOrDown
            symbol.contentTintColor = color
            symbol.setAccessibilityElement(false)
            addSubview(symbol)
        }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        let margin: CGFloat = hasDraft ? 1.5 : 0
        subviews.first?.frame = bounds.insetBy(dx: margin, dy: margin)
    }
    override func draw(_ dirtyRect: NSRect) {
        if highlight != nil {
            if hasDraft {
                let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
                color.setStroke()
                ring.stroke()
            }
            return
        }
        let diameter: CGFloat = 7.7
        let dot = NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                         width: diameter, height: diameter)
        let centerDiameter: CGFloat = hasDraft ? 2.5 : diameter
        let inset = (diameter - centerDiameter) / 2
        let center = dot.insetBy(dx: inset, dy: inset)
        color.setFill()
        NSBezierPath(ovalIn: center).fill()
        if hasDraft {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            color.setStroke()
            ring.stroke()
        }
    }
}

final class SessionCell: NSTableCellView {
    var onAcceptSuggestion: (() -> Void)?
    @objc private func acceptSuggestion() { onAcceptSuggestion?() }
    var onManageTopic: ((NSButton) -> Void)?
    @objc private func manageTopic(_ sender: NSButton) { onManageTopic?(sender) }
    var onOpenTopic: (() -> Void)?
    @objc private func openTopic() { onOpenTopic?() }
    init(session s: Session, recent: Bool, terminalOpen: Bool? = nil, unattended: Bool = false, references: [ReportReference] = [], possibleDraft: Bool = false, topicActions: Bool = false, suggested: SessionTopic? = nil) {
        super.init(frame: .zero)
        let confirmed = terminalOpen == true
        let activity = confirmed ? SessionActivity(status: s.status) : .unknown
        let highlight = confirmed ? activity.highlight(finished: unattended) : nil
        let status: String
        if confirmed {
            status = highlight == .finished ? "Finished while away" : SessionActivity.description(for: s)
        } else {
            status = terminalOpen == false ? "No confirmed Terminal tab" : "Terminal status unavailable"
        }
        let icon: NSView
        if confirmed {
            icon = StatusDot(color: highlight == nil ? activity.tint(unattended: false) : .systemPurple, hasDraft: possibleDraft, highlight: highlight)
        } else {
            let symbol = terminalOpen == nil && !s.isSaved ? "questionmark.circle" : "circle"
            let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: status)!)
            image.contentTintColor = activity.tint(unattended: unattended)
            icon = image
        }
        icon.toolTip = possibleDraft ? status + " · Likely unsent input" : status
        let title = NSTextField(labelWithString: s.displayTitle); title.font = .systemFont(ofSize: 13, weight: .medium); title.lineBreakMode = .byTruncatingTail
        let badge = NSTextField(labelWithString: " \(s.provider.title) ")
        badge.font = .systemFont(ofSize: 9, weight: .semibold); badge.textColor = s.provider == .codex ? .systemTeal : .systemOrange
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        let heading = title
        let excerpt = s.pickerExcerpt
        let sub = NSTextField(labelWithString: [s.name.map { "[\($0)]" }, excerpt, recent ? shortPath(s.cwd) : nil].compactMap { $0 }.joined(separator: " · "))
        if let ref = references.first {
            sub.stringValue = ref.action.label + " · " + shortPath(ref.path) + (references.count > 1 ? " (+\(references.count - 1))" : "")
            toolTip = references.map { $0.action.label + " · " + $0.path }.joined(separator: "\n")
        }
        sub.font = .systemFont(ofSize: 11); sub.textColor = .secondaryLabelColor; sub.lineBreakMode = references.isEmpty ? .byTruncatingTail : .byTruncatingMiddle
        let subtitle = NSStackView(views: [badge]); subtitle.spacing = 5
        if let topic = s.topic {
            let link = PlainButton(title: topic.name, target: self, action: #selector(openTopic))
            link.font = .systemFont(ofSize: 11, weight: .medium); link.restingTint = .controlAccentColor
            link.cell?.lineBreakMode = .byTruncatingTail; link.toolTip = "Open " + topic.name
            link.setAccessibilityLabel("Open topic " + topic.name)
            subtitle.addArrangedSubview(link)
        }
        subtitle.addArrangedSubview(sub)
        let text = NSStackView(views: [heading, subtitle]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 2
        let stats = NSTextField(labelWithString: s.turns > 0 || (s.cost ?? 0) > 0 ? s.statistics : "")
        stats.font = .monospacedDigitSystemFont(ofSize: 11, weight: s.isLarge ? .semibold : .regular); stats.textColor = s.isLarge ? .systemPurple : .secondaryLabelColor
        let age = NSTextField(labelWithString: ageString(s.mtime)); age.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); age.textColor = .secondaryLabelColor; age.alignment = .right
        age.setContentCompressionResistancePriority(.required, for: .horizontal)
        let action = PlainButton(image: NSImage(systemSymbolName: s.topic == nil ? "tag" : "tag.fill", accessibilityDescription: nil)!, target: self, action: #selector(manageTopic(_:)))
        action.restingTint = s.topic == nil ? .secondaryLabelColor : .controlAccentColor
        action.toolTip = s.topic.map { "Manage topic · " + $0.name } ?? "File in topic (⌘T)"
        action.setAccessibilityLabel((action.toolTip ?? "") + " · " + s.displayTitle)
        action.isHidden = !topicActions
        for view in [icon, text, stats, age, action] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        var detailEdge = age.leadingAnchor
        if let suggested {
            let button = NSButton(title: "File in " + suggested.name, target: self, action: #selector(acceptSuggestion))
            button.controlSize = .small; button.bezelStyle = .rounded; button.cell?.lineBreakMode = .byTruncatingTail
            button.toolTip = "This conversation references a file in " + suggested.folder
            button.translatesAutoresizingMaskIntoConstraints = false; addSubview(button)
            NSLayoutConstraint.activate([button.trailingAnchor.constraint(equalTo: age.leadingAnchor, constant: -4),
                button.centerYAnchor.constraint(equalTo: centerYAnchor), button.widthAnchor.constraint(lessThanOrEqualToConstant: 132)])
            detailEdge = button.leadingAnchor
        }
        NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 12), icon.heightAnchor.constraint(equalToConstant: 12),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: stats.leadingAnchor, constant: -12),
            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5), action.centerYAnchor.constraint(equalTo: centerYAnchor),
            action.widthAnchor.constraint(equalToConstant: topicActions ? 24 : 0), action.heightAnchor.constraint(equalToConstant: 24),
            age.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -3), age.centerYAnchor.constraint(equalTo: centerYAnchor), age.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            stats.trailingAnchor.constraint(equalTo: detailEdge, constant: -10), stats.centerYAnchor.constraint(equalTo: centerYAnchor)])
        stats.setContentCompressionResistancePriority(.required, for: .horizontal)
        let accessibility: [String?] = [
            possibleDraft ? "Draft, likely unsent input" : nil,
            s.displayTitle, s.provider.title, status,
            references.isEmpty ? excerpt : sub.stringValue, shortPath(s.cwd),
            s.provider == .claude ? "\(s.turns) prompts" : nil
        ]
        setAccessibilityLabel(accessibility.compactMap { $0 }.joined(separator: ", "))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
