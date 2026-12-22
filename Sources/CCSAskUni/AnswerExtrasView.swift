import SwiftUI
import CCSCore

struct UsageLine: View {
    let usage: UniUsage
    let provider: UniProvider

    private var scope: String { provider == .codex ? "session" : "turn" }

    private func duration(_ milliseconds: Int) -> String {
        if milliseconds < 1000 { return "\(milliseconds) ms" }
        return (Double(milliseconds) / 1000).formatted(.number.precision(.fractionLength(1))) + " s"
    }

    private var cost: String {
        if let dollars = usage.costUSD, dollars.isFinite {
            let value = dollars.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))
            return "Session est. \(value)"
        }
        if let credits = usage.estimatedCredits, credits.isFinite {
            let value = credits.formatted(.number.precision(.fractionLength(0...4)))
            return "Session est. \(value) credits"
        }
        return "Cost unavailable"
    }

    private var tokenCount: String? {
        guard let input = usage.input, let output = usage.output else { return nil }
        let tokens = input.addingReportingOverflow(output)
        guard !tokens.overflow else { return nil }
        return tokens.partialValue.formatted(.number.notation(.compactName)) + " \(scope) tokens"
    }

    private var details: String {
        var lines = ["Total time · " + duration(usage.milliseconds)]
        if let first = usage.firstResponseMilliseconds { lines.append("First response · " + duration(first)) }
        if let input = usage.input { lines.append("\(scope.capitalized) input · \(input.formatted()) tokens") }
        if let output = usage.output { lines.append("\(scope.capitalized) output · \(output.formatted()) tokens") }
        lines.append(cost)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let effort = usage.effort.map { Effort(rawValue: $0)?.label ?? $0 }
        let info = [usage.model ?? provider.label, effort, duration(usage.milliseconds), tokenCount, cost]
            .compactMap { $0 }.joined(separator: "  ·  ")
        Text(info).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .help(details).accessibilityHint(details)
    }
}

struct TopicButton: View {
    let model: Workspace
    let turn: Turn
    let thread: Conversation
    @State private var choosing = false

    private var suggested: SessionTopic? {
        thread.turns.last?.id == turn.id && model.preferences.suggestTopics ? model.suggestion : nil
    }

    var body: some View {
        let linked = model.topics.first { $0.folder == thread.topicFolder }
        let name = linked?.name ?? suggested?.name
        Button {
            model.refreshTopics()
            choosing = true
        } label: {
            Label(name ?? "Save to topic", systemImage: linked == nil ? "folder.badge.plus" : "folder")
                .lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                .foregroundStyle(suggested != nil ? Color.accentColor : .secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(model.busy)
        .help(suggested.map { "Suggested topic · " + $0.name } ?? "Choose a topic and what to save")
        .onChange(of: model.isVisible) { _, visible in if !visible { choosing = false } }
        .sheet(isPresented: $choosing) {
            SaveTopicView(model: model, turn: turn, thread: thread, suggested: suggested)
        }
    }
}

private struct SaveTopicView: View {
    let model: Workspace
    let turn: Turn
    let thread: Conversation
    let suggested: SessionTopic?
    @Environment(\.dismiss) private var dismiss
    @State private var folder: String?
    @State private var choice = TopicSave.answer
    @State private var finding = ""

    private var selected: SessionTopic? {
        model.topics.first { $0.folder == (folder ?? thread.topicFolder ?? suggested?.folder) }
    }

    private var detail: String {
        switch choice {
        case .conversation:
            if thread.retention != .saved {
                return "Keeps the entire conversation in history and links it to this topic."
            }
            return "Links the conversation to the topic. The session folder stays in place."
        case .answer:
            return "Saves this answer and its sources as text. The original selection is omitted."
        case .finding:
            return "Only the edited text below will be saved."
        case .html:
            return "Creates a local HTML file with this answer and its sources."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Save to topic").font(.headline)
            if model.topics.isEmpty {
                Text("Create a topic in CCS to keep answers, findings and conversations together.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Topic", selection: Binding(get: { selected?.folder ?? "" }, set: { folder = $0 })) {
                    Text("Choose a topic…").tag("")
                    ForEach(model.topics, id: \.folder) { topic in
                        Text(topic.name + (topic.folder == suggested?.folder ? " · Suggested" : "")).tag(topic.folder)
                    }
                }
                Picker("Save", selection: $choice) {
                    ForEach(TopicSave.allCases, id: \.self) { item in
                        Label(item.label, systemImage: item.symbol).tag(item)
                    }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if choice == .finding {
                    TextEditor(text: $finding)
                        .accessibilityLabel("Finding or decision")
                        .scrollContentBackground(.hidden).padding(8)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        .frame(height: 106)
                }
                if let selected {
                    Text(selected.folder).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(selected.folder)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                if !model.topics.isEmpty {
                    Button("Save") {
                        guard let selected, thread.id == model.current else { return }
                        dismiss()
                        model.saveTopic(choice, turn: turn, topic: selected, finding: finding)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || model.busy || (choice == .finding && finding.trimmed.isEmpty))
                }
            }
        }
        .padding(18).frame(width: 358)
        .onAppear { finding = turn.answer.summary }
    }
}
