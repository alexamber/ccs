import AppKit
import CCSCore
import CCSAskUni

/// A provider session and its compact conversation can both lead to one row.
/// Only the provider-qualified ID can connect them. Titles and folders cannot.
struct PaletteRow: Equatable {
    var session: Session?
    var entry: PaletteEntry?
    var label = ""
    var topic: SessionTopic?
    var artifact: SessionArtifact?
    var excerpt: String?
    var key: String? {
        if let artifact { return "file:" + artifact.url.path }
        return session?.key ?? entry.map { "uni:" + $0.id.uuidString } ?? topic.map { "topic:" + $0.folder }
    }
    var selectable: Bool { key != nil }
    var timestamp: Double { artifact?.modifiedAt.timeIntervalSince1970 ?? max(session?.mtime ?? 0, entry?.date.timeIntervalSince1970 ?? 0) }

    // A linked provider session and its Ask can both publish activity.
    // Use the same precedence for ordering and for the visible indicator.
    var activity: SessionActivity {
        let native = SessionActivity(status: session?.status ?? "")
        if entry?.failed == true || native == .attention { return .attention }
        return entry?.running == true ? .busy : native
    }

    func highlight(finished: Bool) -> SessionActivity.Highlight? {
        activity.highlight(finished: finished || entry?.unread == true)
    }

    /// Reserve space for each kind in a mixed search. Rank groups by their
    /// best result and retain the original ordering for equal scores.
    static func searchResults(_ chats: [PaletteRow], query: String, topics: [SessionTopic],
                              files: [SessionArtifact], contentMatches: [String: String] = [:],
                              asksOnly: Bool = false) -> [PaletteRow] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func rank(_ row: PaletteRow) -> Int {
            guard !terms.isEmpty else { return 0 }
            let name = row.artifact?.name ?? row.topic?.name ?? row.entry?.title ?? row.session?.displayTitle ?? ""
            let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            if name.compare(query, options: opts) == .orderedSame { return 0 }
            if name.range(of: query, options: opts.union(.anchored)) != nil { return 1 }
            if terms.allSatisfy({ name.localizedStandardContains($0) }) { return 2 }
            if row.excerpt != nil { return 3 }
            if let text = row.entry?.snippet ?? row.session?.pickerExcerpt,
               terms.allSatisfy({ text.localizedStandardContains($0) }) { return 3 }
            return 4
        }
        let topicRows = topics.map { PaletteRow(topic: $0) }
        let fileRows = files.map { PaletteRow(artifact: $0, excerpt: contentMatches[$0.url.path]) }
        var groups: [(label: String, score: Int, rows: [PaletteRow])] = []
        for (label, items) in [("Topics", topicRows), ("Files", fileRows), (asksOnly ? "Asks" : "Chats", chats.filter(\.selectable))] {
            let scored = items.map { (rank($0), $0) }.sorted { $0.0 < $1.0 }
            if let top = scored.first { groups.append((label, top.0, scored.map { $0.1 })) }
        }
        groups.sort { $0.score < $1.score }
        var results = [PaletteRow](), rest = [PaletteRow]()
        for group in groups {
            let limit = groups.count == 1 ? group.rows.count : 2
            results.append(PaletteRow(label: group.label))
            results.append(contentsOf: group.rows.prefix(limit))
            if group.rows.count > limit {
                rest.append(PaletteRow(label: "More " + group.label.lowercased()))
                rest.append(contentsOf: group.rows.dropFirst(limit))
            }
        }
        return results + rest
    }

    static func combined(_ base: [SessionRow], sessions: [Session], entries: [PaletteEntry],
                         recent: Bool, searching: Bool, finished: Set<String>) -> [PaletteRow] {
        let local = Dictionary(entries.compactMap { item in item.nativeKey.map { ($0, item) } },
                               uniquingKeysWith: { first, _ in first })
        let native = Dictionary(sessions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = Set(base.compactMap { $0.session?.key })
        var list = base.map { row in
            PaletteRow(session: row.session, entry: row.session.flatMap { local[$0.key] }, label: row.label)
        }
        let additional = entries.filter { !visible.contains($0.nativeKey ?? "") }.map {
            PaletteRow(session: $0.nativeKey.flatMap { native[$0] }, entry: $0)
        }
        if !recent {
            if !additional.isEmpty { list = [PaletteRow(label: "Conversations")] + additional + list }
            return list
        }

        // Preserve the timestamp order and the provider's Earlier and file-reference sections.
        let split = list.firstIndex(where: { !$0.selectable }) ?? list.endIndex
        let current = (Array(list[..<split]) + additional).sorted { $0.timestamp > $1.timestamp }
        var groups = [[PaletteRow]](repeating: [], count: 4)
        for row in current {
            switch row.highlight(finished: row.session.map { finished.contains($0.key) } == true) {
            case .attention: groups[0].append(row)
            case .finished: groups[1].append(row)
            case nil: groups[row.entry?.pinned == true ? 2 : 3].append(row)
            }
        }
        var result = [PaletteRow]()
        let titles = ["Needs attention", "Finished while away", "Pinned", searching ? "Conversations" : "Recent"]
        for (index, group) in groups.enumerated() where !group.isEmpty {
            result.append(PaletteRow(label: titles[index]))
            result.append(contentsOf: group)
        }
        return result + list[split...]
    }
}

/// A compact two-line result with a quiet origin and activity indicator.
final class PaletteCell: NSView {
    init(_ row: PaletteRow, finished: Bool, open: Bool) {
        super.init(frame: .zero)
        let item = row.entry, session = row.session
        var title = row.artifact?.name ?? item?.title ?? session?.displayTitle ?? row.topic?.name ?? ""
        if title.isEmpty { title = "New question" }
        let folder = session.flatMap { UUID(uuidString: $0.folderTitle) == nil ? $0.folderTitle : nil }
        let fallback = row.artifact.map { shortPath($0.url.deletingLastPathComponent().path) }
            ?? (row.topic == nil ? "" : "Browse topic")
        let detail = row.excerpt ?? item?.snippet ?? session?.pickerExcerpt ?? session?.topic?.name ?? folder ?? fallback
        let status: (String, NSColor, String)
        if let highlight = row.highlight(finished: finished) {
            let action = item?.failed == true ? "Ask needs attention" : SessionActivity.description(for: session)
            status = (highlight.symbolName, .systemPurple, highlight == .finished ? "Finished while away" : action)
        } else if row.activity == .busy {
            status = ("ellipsis.circle", row.activity.tint(unattended: false), row.activity.title)
        } else if open && row.activity == .ready {
            status = ("circle.fill", row.activity.tint(unattended: false), row.activity.title)
        } else if item?.draft == true { status = ("square.and.pencil", .secondaryLabelColor, "Draft") }
        else if item?.pinned == true { status = ("pin.fill", .controlAccentColor, "Pinned") }
        else if item?.quick == true { status = ("timer", .secondaryLabelColor, "Quick ask") }
        else if row.artifact != nil { status = ("doc.text", .secondaryLabelColor, "File") }
        else if row.topic != nil { status = ("folder", .controlAccentColor, "Topic") }
        else if open { status = ("terminal", .secondaryLabelColor, "Open · Status unavailable") }
        else { status = ("bubble.left", .secondaryLabelColor, "Conversation") }
        let icon = NSImageView(image: NSImage(systemSymbolName: status.0, accessibilityDescription: status.2) ?? NSImage())
        icon.contentTintColor = status.1
        icon.toolTip = status.2
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .medium)
        let excerpt = NSTextField(labelWithString: detail.replacingOccurrences(of: "\n", with: " "))
        excerpt.font = .systemFont(ofSize: 11.5)
        excerpt.textColor = .secondaryLabelColor
        for label in [heading, excerpt] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        if let file = row.artifact {
            if row.excerpt == nil { excerpt.lineBreakMode = .byTruncatingMiddle }
            toolTip = file.url.path
        }
        let texts = NSStackView(views: detail.isEmpty ? [heading] : [heading, excerpt])
        texts.setContentHuggingPriority(.init(rawValue: 1), for: .horizontal)
        texts.setHuggingPriority(.init(rawValue: 1), for: .horizontal)
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        let origin = row.artifact?.kind ?? item?.provider?.title ?? session?.provider.title
        let meta = [item?.draft == true ? "Draft" : nil, item?.promoted == true ? "Saved" : nil,
                    row.excerpt == nil ? nil : "Content", origin,
                    row.timestamp > 0 ? ageString(row.timestamp) : nil].compactMap { $0 }.joined(separator: "  ·  ")
        let time = NSTextField(labelWithString: meta)
        time.font = .systemFont(ofSize: 11); time.textColor = .secondaryLabelColor
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(rawValue: 1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(rawValue: 1), for: .horizontal)
        let strip = NSStackView(views: [icon, texts, spacer, time])
        strip.alignment = .centerY; strip.spacing = 12
        strip.distribution = .fill
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip)
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            strip.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            texts.widthAnchor.constraint(greaterThanOrEqualToConstant: 50)
        ])
        setAccessibilityElement(true)
        setAccessibilityLabel([title, detail, status.2, meta].joined(separator: ", "))
    }
    required init?(coder: NSCoder) { fatalError() }
}
