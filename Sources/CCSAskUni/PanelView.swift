import SwiftUI

let iris = Color(nsColor: .controlAccentColor)

private struct IconAction: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    init(_ symbol: String, _ help: String, action: @escaping () -> Void) {
        self.symbol = symbol; self.help = help; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hovering ? 0.075 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityLabel(help).help(help)
    }
}

struct PanelView: View {
    @Bindable var model: Workspace
    var onBack: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 15).padding(.top, 12).padding(.bottom, 10)
            if model.showingAccess {
                AccessPane(model: model)
            } else if model.editing {
                CaptureEditor(model: model)
            } else if let prompt = model.prompt {
                Divider()
                AskQuestionView(model: model, prompt: prompt).id(prompt.id)
            } else if let request = model.thread?.workspaceRequest {
                Divider()
                if !model.busy, let thread = model.thread, !thread.turns.isEmpty {
                    Transcript(model: model, thread: thread).id(thread.id)
                    Divider()
                }
                WorkspaceContinuation(model: model, request: request)
            } else {
                if let thread = model.thread {
                    Divider()
                    Transcript(model: model, thread: thread).id(thread.id)
                    Divider()
                }
                if let warning = model.message {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.purple)
                        Text(warning).font(.callout).lineLimit(3).help(warning)
                        Spacer()
                        IconAction("xmark", "Dismiss") { model.banner(nil) }
                    }.padding(.horizontal, 16).padding(.vertical, 6)
                      .background(.purple.opacity(0.08))
                }
                if model.busy {
                    Working(model: model)
                } else {
                    InputPane(model: model).id(model.current)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
            .strokeBorder(.primary.opacity(0.12), lineWidth: 0.7).allowsHitTesting(false))
        .tint(iris)
        .buttonStyle(.plain)
    }

    @ViewBuilder private var toolbar: some View {
        if model.confirmingDelete {
            HStack {
                Text(model.thread == nil ? "Discard this draft?" :
                        model.thread?.nativeKey != nil ? "Remove from Uni? Provider history remains." :
                        "Delete this ask and its local briefs?")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                Button("Cancel") { model.confirmingDelete = false }.padding(.horizontal, 8)
                Button("Remove", role: .destructive) {
                    let id = model.current
                    model.deleteCurrent()
                    if model.current != id { onBack() }
                }.foregroundStyle(.red).padding(.horizontal, 6)
            }.frame(height: 30)
        } else {
            HStack(spacing: 6) {
                if model.editing || model.showingAccess {
                    IconAction("chevron.left", "Back  ·  Esc") { model.escape() }
                } else {
                    IconAction("chevron.left", "Back to search  ·  ⌘K", action: onBack)
                }
                if let notice = model.notice, !model.editing && !model.showingAccess {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium)).lineLimit(2).help(notice)
                } else {
                    Text(model.header)
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if !model.editing && !model.showingAccess {
                    if model.busy && model.canOpenInCCS {
                        Button { model.openInCCS() } label: {
                            HStack(spacing: 4) {
                                Text("Open in workspace")
                                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 6)
                            .frame(height: 27).contentShape(Rectangle())
                        }
                        .help(model.runs[model.current]?.retention == .quick
                              ? "Keep this quick ask and follow it in the workspace  ·  ⌘↩"
                              : "Follow this request in the workspace  ·  ⌘↩")
                    } else if model.interruptedSession != nil && model.thread?.nativeKey == nil {
                        Button("Open session ↗") { model.openInCCS() }.help("Continue in CCS  ·  ⌘↩")
                    } else if let thread = model.thread, thread.workspaceRequest == nil, !model.busy {
                        ThreadActions(model: model, thread: thread).fixedSize()
                    }
                    if model.thread != nil || model.draft.ready || model.busy {
                        IconAction("square.and.pencil", "New question  ·  ⌘N") { model.newQuestion() }
                    }
                    Menu {
                        Button("Ask settings…    ⌘,") { model.openSettings() }
                        Button("Mac permissions…") { model.setAccessVisible(true) }
                        if !model.busy && (model.thread != nil || model.draft.ready) {
                            Divider()
                            if model.thread?.asksOnly == true && model.thread?.workspaceRequest == nil {
                                Button("Add to workspace") { model.keep() }
                            }
                            if let thread = model.thread, thread.retention != .saved {
                                Button("Pin conversation") { model.togglePin() }
                            }
                            Button(model.thread == nil ? "Discard draft…" : "Remove from Uni…", role: .destructive) {
                                model.confirmingDelete = true
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 26, height: 28).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .tint(Color(nsColor: .secondaryLabelColor))
                    .help("More options").accessibilityLabel("More options")
                }
                IconAction("xmark", model.editing || model.showingAccess ? "Close Ask  ·  ⌘W" : "Close Ask  ·  Esc or ⌘W") { model.close() }
            }
            .frame(height: 30)
        }
    }
}

private struct WorkspaceContinuation: View {
    let model: Workspace
    let request: WorkspaceRequest

    var body: some View {
        let provider = model.provider.label
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: request.label)
                .font(.system(size: 14, weight: .medium)).lineLimit(2)
            if model.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Continuing in \(provider)…").fontWeight(.medium)
                }
                Text(request.live == true
                    ? "Opening the pending request in the CCS workspace."
                    : "Opening the same conversation in the CCS workspace.").foregroundStyle(.secondary)
            } else {
                Text(model.warning ?? (request.pending
                    ? "This step needs your input in the CCS workspace."
                    : "This conversation continues in the CCS workspace."))
                    .foregroundStyle(.secondary).lineLimit(3)
                HStack {
                    Spacer()
                    Button { model.openInCCS() } label: {
                        HStack(spacing: 8) {
                            Text("Continue in \(provider)")
                            Image(systemName: "return")
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: model.warning == nil ? 134 : 156, alignment: .leading)
    }
}

private struct ThreadActions: View {
    let model: Workspace
    let thread: Conversation

    var body: some View {
        HStack(spacing: 5) {
            if thread.retention == .saved {
                IconAction(thread.pinned == true ? "pin.fill" : "pin",
                           thread.pinned == true ? "Unpin conversation" : "Pin conversation") { model.togglePin() }
            } else {
                Button { model.keep() } label: {
                    HStack(spacing: 5) {
                        Text(thread.retention == .quick ? "Quick · \(model.preferences.quickDays)d" : "Temporary").foregroundStyle(.secondary)
                        Text("Keep").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                    }
                    .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 26)
                    .background(iris.opacity(0.09), in: Capsule())
                }
                .help(thread.retention == .quick
                      ? "Kept locally until expiry. Choose Keep to save permanently."
                      : "Save this temporary conversation in history")
            }
            if model.canOpenInCCS {
                Button { model.openInCCS() } label: {
                    HStack(spacing: 4) {
                        Text(thread.nativeKey != nil ? "Open session" :
                                thread.retention == .saved ? "Open transcript" : "Save & open transcript")
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 5).frame(height: 27).contentShape(Rectangle())
                }
                .help(thread.nativeKey != nil
                      ? "Continue in the full workspace with the session’s tools  ·  ⌘↩"
                      : "Keep the conversation and open its transcript. This ask has no provider session yet.  ·  ⌘↩")
            }
        }
    }
}

private struct AccessPane: View {
    let model: Workspace
    @State private var askedSelection = false
    @State private var askedScreen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Accessibility", symbol: "highlighter",
                detail: model.askShortcutAvailable ? "Read highlighted text with ⌥⇧Space" : "Read highlighted text when you click the unicorn",
                enabled: model.access, requested: askedSelection, settings: "Accessibility") {
                askedSelection = true
                Capture.requestAccess()
            }
            Divider()
            row("Screen & System Audio Recording", symbol: "viewfinder", detail: "Capture only the area you draw with ⇧⌥4",
                enabled: model.screenAccess, requested: askedScreen, settings: "ScreenCapture") {
                askedScreen = true
                Capture.requestScreenAccess()
            }
            Divider()
            Text(model.access && model.screenAccess
                 ? "Both shortcuts have access. Try selecting some text or drawing a box."
                 : "CCS hides while you approve access. Reopen the picker to recheck permissions.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Show app in Finder") {
                    model.handOffPermission {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }.foregroundStyle(Color.accentColor)
                Spacer()
                Button("Recheck") { model.refreshAccess() }.buttonStyle(.bordered)
                Button("Done") { model.setAccessVisible(false) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20).padding(.top, 5)
        .task(id: model.isVisible) {
            guard model.isVisible else { return }
            while !Task.isCancelled && !(model.access && model.screenAccess) {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                model.refreshAccess()
            }
        }
    }

    private func row(_ title: String, symbol: String, detail: String, enabled: Bool,
                     requested: Bool, settings: String, request: @escaping @MainActor () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 26).font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if enabled {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                if !requested {
                    Button("Enable") { model.handOffPermission(request) }.buttonStyle(.bordered)
                }
                Button("Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + settings) {
                        model.handOffPermission { NSWorkspace.shared.open(url) }
                    }
                }.foregroundStyle(Color.accentColor)
            }
        }
    }
}

private struct InputPane: View {
    @Bindable var model: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.draft.hasCapture { attachment }
            else if !model.access && model.thread == nil {
                HStack(spacing: 8) {
                    Text(model.askShortcutAvailable ? "Select text in any app, then press ⌥⇧Space" :
                         "Select text in any app, then click the unicorn.").lineLimit(1)
                    Spacer()
                    Button("Enable selection") { model.setAccessVisible(true) }
                        .fontWeight(.medium).foregroundStyle(Color.accentColor)
                        .help("Allow macOS Accessibility access for reading selected text")
                }
                .font(.system(size: 12)).padding(10)
                .background(.primary.opacity(0.047), in: RoundedRectangle(cornerRadius: 10))
            }
            else if let app = model.draft.missedSelectionIn, model.thread == nil {
                HStack(spacing: 10) {
                    Text("No text attached from " + app).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let copy = model.onDocsCopy {
                        Button("Copy from Docs", action: copy)
                            .help("CCS reads your clipboard to try to restore it. Clipboard managers may keep the selection.")
                    } else {
                        Button("Paste as context") { model.pasteContext() }
                            .help("Attach copied text  ·  ⇧⌘V")
                    }
                    Button("Capture area") { model.onRegion(true) }
                        .help("Select part of the screen  ·  ⇧⌥4")
                }
                .font(.system(size: 12)).padding(10)
                .background(.primary.opacity(0.047), in: RoundedRectangle(cornerRadius: 10))
            }
            ZStack(alignment: .topLeading) {
                if model.draft.question.isEmpty {
                    Text(model.thread != nil ? "Ask a follow-up…" :
                         model.draft.hasCapture ? "Ask a question, or press Return to explain…" : "Ask anything, or attach copied text with ⇧⌘V…")
                        .font(.system(size: 18)).foregroundStyle(.secondary.opacity(0.85)).padding(.top, 3)
                        .allowsHitTesting(false)
                }
                Composer(text: $model.draft.question, focusID: model.focusID, size: 18,
                         submit: { model.submit() }, attach: { model.pasteImage($0) })
            }
            .frame(minHeight: 40, maxHeight: model.thread == nil ? .infinity : 53)
            if model.draft.hasCapture && model.thread == nil && model.draft.question.trimmed.isEmpty {
                HStack(spacing: 7) {
                    suggestion("Proofread", symbol: "checkmark", prompt: "Fix typos and grammar. Return only the corrected text.")
                    suggestion("Translate", symbol: "translate", prompt: "Translate this into English. Return just the translation.")
                    suggestion("Explain", symbol: "text.alignleft", prompt: "Explain this in plain language. What matters most?")
                    suggestion("Investigate", symbol: "magnifyingglass", prompt: "Investigate this. Compare the evidence, identify gaps and recommend the next check.")
                    suggestion("Draft reply", symbol: "arrowshape.turn.up.left", prompt: "Draft a concise reply in the language and tone of the selection. Return just the draft.")
                }
            }
            HStack(spacing: 8) {
                IconAction("viewfinder", "Select an area  ·  ⇧⌥4") { model.onRegion(true) }
                IconAction("paperclip", "Add text file or image  ·  ⌘I") { model.onImport() }
                RequestControlsView(model: model)
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(.white)
                        .background(model.draft.ready ? iris : Color.secondary.opacity(0.32), in: Circle())
                }.disabled(!model.draft.ready).help("Send to \(model.provider.label)  ·  Return").accessibilityLabel("Ask")
            }
        }
        .padding(.horizontal, 18).padding(.top, model.thread == nil ? 4 : 12).padding(.bottom, 15)
    }

    private func suggestion(_ name: String, symbol: String, prompt: String) -> some View {
        Button { model.quick(name, prompt: prompt) } label: {
            Label(name, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8).frame(height: 27)
                .background(iris.opacity(0.12), in: Capsule())
        }
        .help("Send to " + model.provider.label + " · " + prompt)
    }

    private var attachment: some View {
        HStack(spacing: 8) {
            Button {
                model.editing = true; model.onResize()
            } label: {
                HStack(spacing: 10) {
                    if let data = model.draft.image, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 56, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    } else {
                        Image(systemName: "text.quote").font(.system(size: 16)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.draft.origin).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        Text(model.draft.context.trimmed.isEmpty ? "Image attached" : model.draft.context.singleLine)
                            .font(.system(size: 13)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.help("Inspect or edit what \(model.provider.label) receives")
            IconAction("xmark.circle.fill", "Remove context") { model.removeCapture() }
        }.padding(.horizontal, 10).frame(height: 54)
         .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CaptureEditor: View {
    @Bindable var model: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data = model.draft.image, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 145)
                HStack {
                    Text("Image and text go to \(model.provider.label). Remove the image to send only text.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove image") { model.draft.image = nil }.foregroundStyle(Color.accentColor)
                }.font(.caption)
            }
            TextEditor(text: $model.draft.context).font(.body).scrollContentBackground(.hidden)
                .padding(9).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button("Remove context") { model.removeCapture() }
                if model.draft.image == nil && model.draft.question.trimmed.isEmpty && !model.draft.context.trimmed.isEmpty {
                    Button("Use as question") { model.useSelectionAsQuestion() }
                        .help("Move the selected text into the question field for review")
                }
                Spacer()
                Button("Done") { model.escape() }.buttonStyle(.borderedProminent)
            }
        }.padding(.horizontal, 18).padding(.bottom, 16)
    }
}

private struct Working: View {
    let model: Workspace
    var body: some View {
        let preview = model.currentPreview
        let status = preview?.isAnswer == true ? "Finishing…" : model.currentProgress ??
            (model.retention == .quick ? "Working on a quick ask…" : "Working…")
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: model.draft.label)
                .font(.system(size: 14, weight: .medium)).lineLimit(preview == nil ? 3 : 1)
                .foregroundStyle(preview == nil ? Color.primary : Color.secondary)
            if let preview {
                Text(verbatim: preview.text).font(.system(size: preview.isAnswer ? 16 : 14))
                    .lineLimit(model.thread == nil ? 3 : 2).help(preview.text)
            }
            HStack(spacing: 9) {
                Circle().fill(.yellow).frame(width: 8, height: 8)
                Text((model.runs[model.current]?.session.provider.title ?? model.provider.label) + " · " + status)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                if let start = model.runs[model.current]?.started {
                    Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                Button("Hide  ⌘W") { model.close() }.foregroundStyle(.secondary)
                Button("Stop") { model.cancel() }.buttonStyle(.bordered)
            }
            if preview == nil {
                Text("You can keep working. Check progress with \(model.shortcut).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18).frame(maxHeight: model.thread == nil ? .infinity : 138)
    }
}

private struct Transcript: View {
    let model: Workspace
    let thread: Conversation
    @State private var expanded = Set<UUID>()

    private func expandedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: {
            if $0 { expanded.insert(id) } else { expanded.remove(id) }
        })
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(thread.turns) { turn in
                        VStack(alignment: .leading, spacing: 10) {
                            if !turn.question.isEmpty {
                                Text(turn.quickAction ?? turn.question).font(.system(size: 14, weight: .medium))
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                            if !turn.context.isEmpty {
                                DisclosureGroup(isExpanded: expandedBinding(turn.id)) {
                                    Text(turn.context).font(.callout).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } label: {
                                    Text(turn.context.singleLine).lineLimit(1).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            Text(turn.answer.summary).font(.system(size: 16)).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            if turn.id == model.matchTurn && !model.query.trimmed.isEmpty {
                                if let passage = Archive.snippet(Conversation(turns: [turn]), query: model.query),
                                   !turn.answer.summary.contains(passage), !turn.question.contains(passage) {
                                    Label(passage, systemImage: "magnifyingglass")
                                        .font(.callout).textSelection(.enabled).padding(8)
                                        .background(iris.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            if turn.hasBrief {
                                Button { model.openBrief(turn) } label: {
                                    HStack {
                                        Image(systemName: "doc.richtext").font(.title2)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Open brief").fontWeight(.semibold)
                                            Text("Local HTML").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                    }.padding(11).background(iris.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                            if !turn.answer.sources.isEmpty {
                                DisclosureGroup("Sources (\(turn.answer.sources.count))") {
                                    ForEach(turn.answer.sources.indices, id: \.self) { index in
                                        let link = turn.answer.sources[index]
                                        if let url = link.destination {
                                            Link(link.title + " · " + (url.host ?? ""), destination: url)
                                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                                        }
                                    }
                                }.font(.callout)
                            }
                            HStack(spacing: 12) {
                                Button { model.copy(turn) } label: {
                                    Label(model.copied == turn.id ? "Copied" : "Copy", systemImage: model.copied == turn.id ? "checkmark" : "doc.on.doc")
                                }
                                .help(turn.id == thread.turns.last?.id ? "Copy last answer  ·  ⇧⌘C" : "Copy this answer")
                                if !turn.hasBrief {
                                    Button("Open as HTML") { model.openBrief(turn) }
                                        .help(turn.id == thread.turns.last?.id ? "Open last answer as HTML  ·  ⌘O" : "Open as HTML")
                                }
                                TopicButton(model: model, turn: turn, thread: thread)
                                Spacer(minLength: 0)
                                if turn.web { Image(systemName: "globe") }
                                if let origin = turn.origin { Text(origin).lineLimit(1) }
                                Text(turn.date, style: .time)
                            }.font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            if model.preferences.showUsage, let usage = turn.usage {
                                UsageLine(usage: usage, provider: model.provider)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).id(turn.id)
                        if turn.id != thread.turns.last?.id { Divider() }
                    }
                }.padding(19)
            }
            .onChange(of: thread.turns.count, initial: true) { _, _ in
                let target = model.matchTurn ?? thread.turns.last?.id
                if let target { DispatchQueue.main.async { reader.scrollTo(target, anchor: .top) } }
            }
        }
    }
}
