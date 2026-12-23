import SwiftUI

struct UniSettingsView: View {
    @Bindable var model: Workspace
    @AppStorage(GoogleDocsCopy.preference) private var copyDocs = false
    @State private var proposedDays = 7
    @State private var confirmingChange = false

    var body: some View {
        Form {
            Section("New conversations") {
                Picker("Provider", selection: $model.preferences.provider) {
                    Text("Follow CCS").tag(UniProvider.follow)
                    ForEach(model.enabledProviders, id: \.self) { Text($0.label).tag($0) }
                    if model.preferences.provider != .follow, !model.enabledProviders.contains(model.preferences.provider) {
                        Text(model.preferences.provider.label + " (disabled)").tag(model.preferences.provider).disabled(true)
                    }
                }
                Picker("Reasoning effort", selection: $model.preferences.effort) {
                    ForEach(Effort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("History", selection: $model.preferences.retention) {
                    ForEach(Retention.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("Auto shows investigations and tool use in Sessions. Simple edits stay in Asks. Workspace shows every new session. Temporary skips saved history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("History and topics") {
                Picker("Remove quick asks after", selection: days) {
                    ForEach([1, 7, 14, 30], id: \.self) { number in
                        Text(number == 1 ? "1 day" : "\(number) days").tag(number)
                    }
                }
                Toggle("Start a session for typed Quick ask follow-ups", isOn: $model.preferences.autoPromote)
                Toggle("Expand Quick asks by default", isOn: $model.preferences.showQuickInCCS)
                Toggle("Suggest related topics", isOn: $model.preferences.suggestTopics)
                Text("Search includes quick asks until they expire. Keep or pin an ask to save it. Only items you choose go into a topic.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Tools") {
                Picker("Claude permissions", selection: $model.preferences.permissions) {
                    Text("Auto").tag(AskPermissions.auto)
                    Text("Manual").tag(AskPermissions.manual)
                }
                Text(model.preferences.permissions == .auto
                     ? "For research, CCS preapproves specific Slack, Jira and GitHub read tools in Claude for that request only. Claude can still require approval."
                     : "CCS adds no permissions to Claude. Tools you’ve already allowed in Claude can run without a prompt.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Public web", selection: $model.preferences.web) {
                    ForEach(WebMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Allow subagents in sessions", isOn: $model.preferences.allowAgents)
                Text("Codex sessions follow Codex permissions.").font(.caption).foregroundStyle(.secondary)
                WorkTools(tools: $model.preferences.workTools)
                Text("Public searches can send terms outside the provider. Turning web off still sends submitted material to the selected model.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Results") {
                Toggle("Show time, tokens and available cost estimates", isOn: $model.preferences.showUsage)
                Toggle("Alert me if a request fails", isOn: $model.preferences.alertOnFailure)
            }
            Section("Google Docs in Chrome") {
                Toggle("Use Chrome Copy automatically when Ask can’t read a selection", isOn: $copyDocs)
                Text("CCS reads your clipboard to try to restore it. Clipboard managers may keep the selection. Leave this off to choose Copy from Docs each time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Keyboard shortcuts") {
                LabeledContent("Search CCS", value: model.shortcut)
                LabeledContent("Ask about selected text", value: model.askShortcutAvailable ? "⌥⇧Space" : "Use the Ask button")
                LabeledContent("Start a dated session", value: model.shortcut + " twice")
                LabeledContent("Select a screen area", value: "⇧⌥4")
                LabeledContent("Close Ask", value: "Esc or ⌘W")
                LabeledContent("Back to search", value: "⌘K")
                LabeledContent("New question", value: "⌘N")
                LabeledContent("Attach a file", value: "⌘I")
                LabeledContent("Paste text as context", value: "⇧⌘V")
                LabeledContent("Toggle public web for this request", value: "⌘G")
                LabeledContent("Ask", value: "↩")
                LabeledContent("Insert a new line", value: "⇧↩")
                LabeledContent("Copy the last answer", value: "⇧⌘C")
                LabeledContent("Open the last answer as HTML", value: "⌘O")
                LabeledContent("Open session or transcript", value: "⌘↩")
            }
        }
        .formStyle(.grouped)
        .alert("Shorten quick ask history?", isPresented: $confirmingChange) {
            Button("Cancel", role: .cancel) {}
            Button("Shorten history", role: .destructive) {
                model.preferences.quickDays = proposedDays
            }
        } message: {
            Text("Quick asks older than the new limit will be removed. Saved conversations are unaffected.")
        }
    }

    private var days: Binding<Int> {
        Binding(get: { model.preferences.quickDays }, set: { number in
            if number < model.preferences.quickDays {
                proposedDays = number
                confirmingChange = true
            }
            else { model.preferences.quickDays = number }
        })
    }
}

/// Keep grants separate from partial text as the user types.
private struct WorkTools: View {
    @Binding var tools: String
    @State private var draft = ""

    private var validation: String? {
        let names = draft.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
        if names.count > 64 || Set(names.compactMap { $0.split(separator: ".").first }).count > 8 {
            return "Choose up to 64 tools across up to eight servers."
        }
        if !names.allSatisfy(NativeWorkTools.accepts) {
            return "Use exact server.tool names with get, search, list, read or fetch."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Codex reads for Quick and Temporary asks").fontWeight(.medium)
            Text("List exact read tools from trusted HTTPS MCP servers configured in Codex. Separate server.tool names with commas. Leave blank for no work tools.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("github.get_issue, slack.search_messages", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
                .accessibilityLabel("Approved Codex work tools")
            if draft != tools {
                if let validation {
                    Text(validation).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button("Revert") { draft = tools }
                    Button("Apply") {
                        draft = draft.trimmed
                        tools = draft
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(validation != nil)
                }
            }
        }
        .onAppear { draft = tools }
    }
}
