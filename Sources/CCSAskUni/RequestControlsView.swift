import SwiftUI

extension Retention {
    // Quick is an outcome of Auto, never a way to force work into the popup.
    static let destinations: [Retention] = [.auto, .saved, .temporary]
}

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

        history = draft.ready ? plan.retention : draft.retention ?? thread?.retention ?? model.preferences.retention
        historyBadge = history == .auto || (thread != nil && !draft.ready) ? nil : history.label
        let historyHint: String
        switch history {
        case .auto:
            historyHint = "Short edits, translations and summaries stay here. Other requests start a workspace session."
        case .quick:
            let days = model.preferences.quickDays
            historyHint = "Answer here. Kept in Asks for \(days == 1 ? "one day" : "\(days) days")."
        case .temporary:
            historyHint = "Answer here without saving the conversation."
        case .saved:
            historyHint = thread?.retention == .quick
                ? "Start a \(provider) workspace session with the earlier text."
                : "Continue in a \(provider) workspace session. Find it in Sessions or Asks."
        }
        let webHint = web ? "Public web on. Search terms may leave the provider." :
            plan.automaticWeb ? "Automatic public web search when needed." :
            plan.useTerminal ? "Ask \(provider) to avoid public web searches." : "Public web off."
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
                .fixedSize().help(summary.help)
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
            destination(summary)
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

    @ViewBuilder private func destination(_ summary: RequestSummary) -> some View {
        if model.thread == nil || model.thread?.retention == .quick {
            let followUp = model.thread != nil
            let fallback = followUp ? Retention.auto : model.preferences.retention
            let choice = Binding(get: { model.draft.retention ?? fallback },
                                 set: { model.draft.retention = $0 == fallback ? nil : $0 })
            Menu("Destination · " + choice.wrappedValue.label) {
                Picker("Destination", selection: choice) {
                    ForEach(Retention.destinations, id: \.self) { target in
                        if !followUp || target != .temporary { Text(target.label).tag(target) }
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Text("Auto keeps short text tasks here.")
                Text(followUp ? "Workspace includes earlier text." : "Temporary skips saved history.")
            }
        } else {
            Text("Destination · " + summary.history.label)
        }
    }
}
