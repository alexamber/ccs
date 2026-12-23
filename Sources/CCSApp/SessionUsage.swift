import AppKit
import CCSCore

/// Use the most recent provider measurement, never cumulative billed tokens
/// as a proxy for the size of the next prompt.
struct SessionUsage: Equatable {
    var tokens: Int?
    var capacity: Int?
    var limits: [String] = []
    var measured: Date?
    var resets: [Date] = []

    func withClaudeLimits(_ report: ClaudeLimits?, now: Date = Date()) -> Self {
        guard let report else { return self }
        var result = self
        let windows = report.remaining(at: now)
        result.limits = windows.map { "\($0.period) \($0.percentage)% left" }
        result.resets = windows.map(\.reset)
        return result
    }

    var context: String? {
        guard let tokens else { return nil }
        guard let capacity, capacity > 0 else { return "\(tokens.formatted()) tokens" }
        return "Context \(Int((100 * Double(tokens) / Double(capacity)).rounded()))%"
    }

    static func read(_ url: URL, provider: Provider, now: Date = Date()) -> Self {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return Self() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return Self() }
        let count = min(max(0, info.st_size), 1_048_576)
        guard (try? handle.seek(toOffset: UInt64(info.st_size - count))) != nil,
              let data = try? handle.read(upToCount: Int(count)) else { return Self() }
        let prefix = provider == .codex ? Data(#""token_count""#.utf8) : Data(#""assistant""#.utf8)
        for line in data.split(separator: 10).reversed() where line.count < 262144 && line.prefix(512).range(of: prefix) != nil {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            var value = Self()
            if let time = record["timestamp"] as? String {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                value.measured = formatter.date(from: time) ?? ISO8601DateFormatter().date(from: time)
            }
            if provider == .claude {
                guard record["type"] as? String == "assistant", let message = record["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any], usage["input_tokens"] != nil else { continue }
                value.tokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"]
                    .compactMap { usage[$0] as? Int }.filter { (0...1_000_000_000).contains($0) }.reduce(0, +)
            } else {
                guard record["type"] as? String == "event_msg", let payload = record["payload"] as? [String: Any],
                      payload["type"] as? String == "token_count" else { continue }
                if let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any] {
                    value.tokens = last["total_tokens"] as? Int
                    value.capacity = info["model_context_window"] as? Int
                }
                if let limits = payload["rate_limits"] as? [String: Any] {
                    for key in ["primary", "secondary"] {
                        guard let window = limits[key] as? [String: Any], let minutes = window["window_minutes"] as? Int,
                              minutes > 0, let percent = window["used_percent"] as? Double, (0...100).contains(percent),
                              let reset = window["resets_at"] as? Double, reset > now.timeIntervalSince1970 else { continue }
                        let period = minutes % 1440 == 0 ? "\(minutes / 1440)d" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
                        value.limits.append("\(period) limit \(Int(percent.rounded()))% used")
                    }
                }
            }
            if value.tokens != nil || !value.limits.isEmpty { return value }
        }
        return Self()
    }
}

/// A slim footer below the terminal leaves the provider's input and status rows untouched.
final class SessionFooter: NSView {
    let comments = PlainButton()
    let draft = PlainButton()
    private let label = NSTextField(labelWithString: "")
    private var measurement = SessionUsage()
    private var key: String?
    private var reading = false
    private var nextRead = Date.distantPast
    static let height: CGFloat = 25

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        comments.image = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: nil)
        comments.imagePosition = .imageLeading
        comments.toolTip = "Review comments for the next prompt (⇧⌘J)"
        comments.setAccessibilityLabel("Review comments for the next prompt")
        comments.controlSize = .small
        comments.title = ""
        comments.font = .systemFont(ofSize: 11, weight: .medium)
        comments.isHidden = true
        draft.controlSize = .small
        draft.isHidden = true
        draft.toolTip = "Copy or discard an unfinished prompt from this session"
        let actions = NSStackView(views: [draft, comments])
        actions.spacing = 6
        for view in [label, actions] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            actions.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func display(_ item: ReportRunningSession, record: Session?) {
        draft.isHidden = item.recoveredDraft == nil
        if !draft.isHidden { draft.title = "Recovered draft" }
        let total = item.notes.notes.count, selected = item.notes.count
        comments.isHidden = total == 0
        let count = selected == total ? "\(total)" : "\(selected) of \(total)"
        let title = total == 0 ? "" : count + (total == 1 ? " comment" : " comments")
        if comments.title != title {
            comments.title = title
            comments.restingTint = selected > 0 ? .controlAccentColor : .secondaryLabelColor
            comments.setAccessibilityValue(title)
        }
        if key != item.key {
            key = item.key; nextRead = .distantPast; measurement = SessionUsage()
        }
        let hint = item.showsAskContinuationHint ? "Ask paused · Review the last step. Type “continue” if needed." : nil
        if let message = item.notes.recoveryWarning ?? hint {
            renderedUsage = nil
            label.stringValue = message
            label.toolTip = message
            return
        }
        let turns = record?.turns
        let usage = measurement.withClaudeLimits(item.claudeStatus?.limits)
        if renderedUsage != usage || renderedTurns != turns {
            renderedUsage = usage
            renderedTurns = turns
            render(usage, turns: turns)
        }
        readUsage(item, record: record)
    }
    private var renderedUsage: SessionUsage?
    private var renderedTurns: Int?
    private func render(_ measurement: SessionUsage, turns: Int?) {
        var parts = [measurement.context].compactMap { $0 } + measurement.limits
        if let count = turns, count > 0 { parts.append(count == 1 ? "1 prompt" : "\(count) prompts") }
        if parts.isEmpty { parts.append("Usage unavailable") }
        label.stringValue = parts.joined(separator: "   ·   ")
        var detail = [label.stringValue]
        if let tokens = measurement.tokens, let capacity = measurement.capacity {
            detail.append("\(tokens.formatted()) of \(capacity.formatted()) context tokens")
        }
        for (limit, reset) in zip(measurement.limits, measurement.resets) {
            detail.append(limit + " · resets " + reset.formatted(date: .abbreviated, time: .shortened))
        }
        if let measured = measurement.measured { detail.append("Tokens reported " + measured.formatted()) }
        label.toolTip = detail.joined(separator: "\n")
    }

    private func readUsage(_ item: ReportRunningSession, record: Session?) {
        guard !reading, Date() >= nextRead, let record, let url = record.transcriptURL else { return }
        nextRead = Date().addingTimeInterval(6)
        reading = true
        DispatchQueue.global(qos: .utility).async { [weak self, weak item] in
            let result = SessionUsage.read(url, provider: record.provider)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                guard let item, self.key == item.key else { return }
                self.measurement = result
                self.display(item, record: record)
            }
        }
    }
}
