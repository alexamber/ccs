import AppKit
import CCSCore

/// One reversible next step for the condition that actually hid the sessions.
/// The workspace already has a status line above its list.
final class SessionEmptyState: NSStackView {
    enum Mode: Equatable {
        case loading, retry, setup, search, searchingFiles, saved, providers, dates, allSessions, first(Provider)

        static func resolve(filters: SessionFilters, installed: [Provider]?, query: String,
                            hasSessions: Bool, matchesProvider: Bool, scoped: Bool,
                            searchingFiles: Bool = false) -> Self {
            if !query.isEmpty { return searchingFiles ? .searchingFiles : .search }
            if filters.openOnly { return .saved }
            if !hasSessions, installed?.contains(filters.settings.newProvider) == false { return .setup }
            if hasSessions, !matchesProvider, filters.settings.providerFilter != .all { return .providers }
            if matchesProvider, !filters.topicScope, filters.days > 0 { return .dates }
            if scoped { return .allSessions }
            return .first(filters.settings.newProvider)
        }

        var content: (title: String, detail: String?, action: String?) {
            switch self {
            case .loading: return ("Loading sessions…", nil, nil)
            case .retry: return ("Couldn’t load sessions", nil, "Try again")
            case .setup: return ("Set up a provider", "Choose an installed command or check how to set up Claude Code or Codex.", "Open Providers")
            case .search: return ("No matching sessions", nil, "Clear search")
            case .searchingFiles: return ("Searching session files…", nil, "Clear search")
            case .saved: return ("No open sessions here", nil, "Show saved sessions")
            case .providers: return ("No sessions for this provider", nil, "Show all providers")
            case .dates: return ("No sessions in this date range", nil, "Show all dates")
            case .allSessions: return ("No related sessions yet", nil, "Browse all sessions")
            case .first(let provider): return ("No sessions yet", "Start a conversation and find it here next time.", "New " + provider.title + " session")
            }
        }
    }

    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let action = PlainButton(title: "", target: nil, action: nil)
    private var mode: Mode?
    private let hasStatus: Bool
    var onAction: ((Mode) -> Void)?

    init(hasStatus: Bool) {
        self.hasStatus = hasStatus
        super.init(frame: .zero)
        isHidden = true
        orientation = .vertical
        alignment = .centerX
        spacing = 7
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 256
        action.identifier = .init("session-empty-action")
        action.restingTint = .controlAccentColor
        action.font = .systemFont(ofSize: 12, weight: .medium)
        action.target = self
        action.action = #selector(performAction)
        for item in [title, detail, action] { addArrangedSubview(item) }
        action.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func install(in parent: NSView, over scroll: NSScrollView) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: 270),
            widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -16)
        ])
    }

    func show(_ next: Mode?) {
        guard next != mode else { return }
        mode = next
        isHidden = next == nil
        guard let next else { return }
        let content = next.content
        title.stringValue = content.title
        title.isHidden = hasStatus && next != .setup
        detail.stringValue = content.detail ?? ""
        detail.isHidden = content.detail == nil
        action.title = content.action ?? ""
        action.isHidden = content.action == nil
        action.setAccessibilityLabel(content.action)
    }

    @objc private func performAction() {
        guard let mode, !isHidden, !action.isHidden else { return }
        onAction?(mode)
    }
}
