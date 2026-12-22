import SwiftUI

extension Draft {
    var hasRequestOverrides: Bool {
        provider != nil || effort != nil || retention != nil || webChoice != nil || web || format != .auto
    }

    mutating func resetRequestOverrides() {
        provider = nil
        effort = nil
        retention = nil
        webChoice = nil
        web = false
        format = .auto
    }
}

/// Keep the recipient and the consequences of sending visible even with the menu closed.
struct RequestSummary {
    let provider: String
    let effort: String
    let effortDetail: String
    let history: Retention
    let historyBadge: String?
    let web: Bool
    let webBadge: String?
    let formatBadge: String?
    let help: String

    @MainActor init(_ model: Workspace) {
        let draft = model.draft
        let plan = model.plan
        let thread = model.thread
        provider = model.provider.label
        effort = model.effort == .auto ? "Auto" : plan.effort.label
        effortDetail = model.effort == .auto && draft.ready ? "Auto (\(plan.effort.label))" : effort
        web = plan.web
        webBadge = plan.web ? "Web" : draft.webChoice == .off ? "Web off" : nil
        formatBadge = draft.format == .auto ? nil : draft.format == .html ? "HTML" : "Text"

        let choosingAction = thread == nil && draft.question.trimmed.isEmpty &&
            (draft.retention ?? model.preferences.retention) == .auto
        history = choosingAction ? .auto : plan.retention
        let historyHint: String
        switch history {
        case .auto:
            historyBadge = nil
            historyHint = "Type a question for a resumable session in Asks. Simple shortcuts use Quick asks."
        case .quick:
            historyBadge = thread == nil || draft.ready ? "Quick ask" : nil
            let days = model.preferences.quickDays
            historyHint = "Kept locally for \(days == 1 ? "one day" : "\(days) days"). No saved provider session."
        case .temporary:
            historyBadge = thread == nil ? "Temporary" : nil
            historyHint = "Temporary. No saved local or provider session."
        case .saved:
            if thread?.retention == .quick {
                historyBadge = "Will keep"
                historyHint = "This follow-up will save the conversation and include earlier text."
            } else {
                historyBadge = thread == nil ? (plan.asksOnly ? "Asks" : "Workspace") : nil
                historyHint = plan.asksOnly
                    ? "Resumable in Asks. Open or pin to show in the workspace."
                    : "Saved in the CCS workspace."
            }
        }
        let webHint = web ? "Public web on. Search terms may leave the provider." :
            plan.automaticWeb ? "Automatic public web search when needed." : "Public web off."
        help = "\(provider) · \(effortDetail) effort · \(draft.format.label) output\n\(webHint)  ⌘G\n\(historyHint)"
    }
}

struct RequestControlsView: View {
    @Bindable var model: Workspace

    var body: some View {
        let summary = RequestSummary(model)
        Spacer(minLength: 0)
        // macOS reduces a native menu label to one image and one string.
        // Keep the consequences visible alongside the options button.
        if let history = summary.historyBadge {
            Text(history)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(summary.history == .saved ? iris : Color.secondary)
                .fixedSize().help(summary.help)
        }
        if let web = summary.webBadge {
            Label(web, systemImage: "globe")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(summary.web ? iris : Color.secondary)
                .fixedSize().help("Public web · " + model.webChoice.label + "  ·  ⌘G")
        }
        Menu {
            provider(summary)
            Menu("Reasoning effort · " + summary.effortDetail) {
                Picker("Reasoning effort", selection: $model.draft.effort) {
                    Text("Default · " + model.preferences.effort.label).tag(Effort?.none)
                    ForEach(Effort.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }.pickerStyle(.inline).labelsHidden()
            }
            Menu("Output · " + model.draft.format.label) {
                Picker("Output", selection: $model.draft.format) {
                    ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            }
            Divider()
            Menu("Public web · " + (model.plan.automaticWeb ? "Auto" : summary.web ? "On" : "Off")) {
                Picker("Public web", selection: $model.draft.webChoice) {
                    Text("Default · " + model.preferences.web.label).tag(WebMode?.none)
                    ForEach(WebMode.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Text("Toggle for this request  ⌘G")
                Text("Search terms can leave the provider.")
            }
            history(summary)
            Divider()
            if model.draft.hasRequestOverrides {
                Button("Reset request options") { model.draft.resetRequestOverrides() }
            }
            Button("Ask settings…") { model.openSettings() }
        } label: {
            Text([summary.provider, summary.effort, summary.formatBadge].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(model.draft.hasRequestOverrides ? iris : Color(nsColor: .labelColor))
        .fixedSize()
        .padding(.horizontal, 10).frame(height: 27)
        .background(.primary.opacity(0.06), in: Capsule())
        .help(summary.help)
        .accessibilityLabel("Request options")
        .accessibilityValue(summary.help)
    }

    @ViewBuilder private func provider(_ summary: RequestSummary) -> some View {
        if model.thread != nil || model.enabledProviders == [model.provider] {
            Text("Provider · " + summary.provider)
        } else {
            Menu("Provider · " + summary.provider) {
                Picker("Provider", selection: $model.draft.provider) {
                    Text("Default · " + model.preferences.provider.label).tag(UniProvider?.none)
                    ForEach(model.enabledProviders, id: \.self) { Text($0.label).tag(Optional($0)) }
                    if let provider = model.draft.provider, !model.enabledProviders.contains(provider) {
                        Text(provider.label + " (disabled)").tag(Optional(provider)).disabled(true)
                    }
                }.pickerStyle(.inline).labelsHidden()
            }
        }
    }

    @ViewBuilder private func history(_ summary: RequestSummary) -> some View {
        if model.thread == nil {
            Menu("History · " + summary.history.label) {
                Picker("History", selection: $model.draft.retention) {
                    Text("Default · " + model.preferences.retention.label).tag(Retention?.none)
                    ForEach(Retention.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Text("Quick asks skip provider history.")
                Text("Temporary asks skip saved history.")
            }
        } else if model.thread?.retention == .quick {
            Menu("History · " + (summary.history == .saved ? "Will keep" : "Quick ask")) {
                Picker("History", selection: $model.draft.retention) {
                    Text("Automatic").tag(Retention?.none)
                    Text("Stay a quick ask").tag(Optional(Retention.quick))
                    Text("Save to workspace").tag(Optional(Retention.saved))
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Text("Saving includes earlier text.")
            }
        } else {
            Text("History · " + (model.thread?.asksOnly == true ? "Asks" : summary.history.label))
        }
    }
}
