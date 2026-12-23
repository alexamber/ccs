import SwiftUI

extension UniController {
    /// A second view of a single job. Navigating here must leave the palette's
    /// selection, unsent input and any other running requests alone.
    package func workspaceView(for id: UUID) -> NSView {
        let host = NSHostingView(rootView: WorkspaceAskView(model: model, id: id))
        host.sizingOptions = []
        return host
    }
}

private struct WorkspaceAskView: View {
    let model: Workspace
    let id: UUID
    @State private var actionError: String?

    private var thread: Conversation? { model.conversations[id] }
    private var busy: Bool { model.jobs[id] != nil }
    private var prompt: AskPrompt? { model.questions[id]?.prompt }
    private var hasSession: Bool { thread?.nativeKey != nil || model.inFlight[id] != nil }
    private var provider: UniProvider {
        if let source = model.runs[id]?.session.provider ?? model.inFlight[id]?.provider ?? thread?.provider {
            return source == .codex ? .codex : .claude
        }
        let choice = model.drafts[id]?.provider ?? model.preferences.provider
        return choice == .follow ? model.preferred : choice
    }
    private var status: (text: String, color: Color) {
        if prompt != nil || thread?.workspaceRequest?.pending == true { return ("Needs input", .purple) }
        if busy {
            if model.previews[id]?.isAnswer == true { return ("Finishing…", .yellow) }
            return (model.progress[id] ?? "Working…", .yellow)
        }
        if model.warnings[id] != nil { return ("Needs attention", .purple) }
        if model.runs[id]?.stopped == true || model.inFlight[id] != nil || thread == nil { return ("Stopped", .secondary) }
        return ("Ready", .green)
    }

    var body: some View {
        GeometryReader { area in
            // The Sessions list can leave less than 200 points for a stacked
            // Ask. Keep the decision visible and its details scrollable.
            let compact = prompt != nil && area.size.height < 300
            VStack(spacing: 0) {
                if !compact {
                    toolbar.padding(.horizontal, 18).padding(.vertical, 12)
                    Divider()
                    if let message = actionError ?? model.warnings[id] {
                        Text(verbatim: message).foregroundStyle(.secondary)
                            .textSelection(.enabled).padding(.horizontal, 18).padding(.top, 10)
                    }
                    transcript
                }
                if let prompt {
                    if !compact { Divider() }
                    AskQuestionView(model: model, prompt: prompt, threadID: id, providerName: provider.label,
                                    compact: compact)
                        .id(prompt.id)
                        .frame(height: compact ? area.size.height : min(390, max(186, area.size.height * 0.45)))
                }
            }
        }
        .frame(maxWidth: 744)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { model.markViewedInWorkspace(id) }
        .onDisappear { model.endViewingInWorkspace(id) }
        .onChange(of: busy) { _, _ in actionError = nil }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Circle().fill(status.color).frame(width: 8, height: 8)
            Text(provider.label).fontWeight(.semibold)
            Text(verbatim: status.text).foregroundStyle(.secondary).truncationMode(.middle).help(status.text)
                .layoutPriority(-1)
            Spacer(minLength: 0)
            if let job = model.jobs[id] {
                if let started = model.runs[id]?.started {
                    Text(started, style: .timer).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                if prompt == nil {
                    Button("Stop") {
                        if model.jobs[id] == job { model.cancel(id) }
                    }
                }
            } else if hasSession {
                Button(action: openSession) { Label("Open session", systemImage: "terminal") }
                    .help("Continue in \(provider.label)")
            } else if thread != nil || model.drafts[id] != nil {
                Button("Continue in Ask") { model.returnToAsk(id) }
            }
        }
        .lineLimit(1)
    }

    private var transcript: some View {
        let draft = busy || model.inFlight[id] != nil || thread == nil || model.warnings[id] != nil
            ? model.drafts[id] : nil
        let latest = draft != nil || thread?.workspaceRequest != nil ? id : thread?.turns.last?.id
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(thread?.turns ?? []) { turn in
                        VStack(alignment: .leading, spacing: 12) {
                            question(turn.quickAction ?? turn.question, context: turn.context, origin: turn.origin)
                            answer(turn)
                            if turn.id != latest { Divider() }
                        }
                        .id(turn.id)
                    }
                    if let request = thread?.workspaceRequest {
                        question(request.question, context: request.context, origin: request.origin).id(id)
                        if request.pending {
                            Text("Open the session to continue in \(provider.label).").foregroundStyle(.secondary)
                        }
                    } else if let draft {
                        question(draft.quickAction ?? draft.question, context: draft.context, origin: draft.origin).id(id)
                    }
                    if let preview = model.previews[id] {
                        Text(verbatim: preview.text).textSelection(.enabled)
                            .foregroundStyle(preview.isAnswer ? .primary : .secondary)
                    }
                }
                .padding(18)
            }
            .onChange(of: latest, initial: true) { _, target in
                if let target { reader.scrollTo(target, anchor: .top) }
            }
        }
        .font(.system(size: 15))
        .lineSpacing(3)
    }

    private func question(_ text: String, context: String, origin: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: text.trimmed.isEmpty ? "Selection" : text)
                .font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
            if !context.isEmpty {
                DisclosureGroup {
                    Text(verbatim: context).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text(verbatim: [origin, context.singleLine.clipped(100)].compactMap { $0 }
                        .filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                }.font(.callout).foregroundStyle(.secondary)
            } else if let origin, !origin.isEmpty {
                Text(verbatim: origin).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func answer(_ turn: Turn) -> some View {
        Text(verbatim: turn.answer.summary).textSelection(.enabled)
        ForEach(turn.answer.sections.indices, id: \.self) { i in
            let section = turn.answer.sections[i]
            Text(verbatim: section.heading).fontWeight(.semibold).textSelection(.enabled)
            Text(verbatim: section.body).textSelection(.enabled)
        }
        if !turn.answer.sources.isEmpty {
            DisclosureGroup("Sources (\(turn.answer.sources.count))") {
                ForEach(turn.answer.sources.indices, id: \.self) { i in
                    let link = turn.answer.sources[i]
                    if let url = link.destination {
                        Link(link.title + " · " + (url.host ?? ""), destination: url)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                }
            }.font(.callout)
        }
        HStack {
            Button(model.copied == turn.id ? "Copied" : "Copy") { model.copy(turn) }
            Button(turn.hasBrief ? "Open brief" : "Open as HTML") { openBrief(turn) }
            if !busy && !hasSession && thread?.turns.last?.id == turn.id {
                Button("Open transcript", action: openSession)
            }
        }.controlSize(.small).font(.callout)
        if model.preferences.showUsage, let usage = turn.usage {
            UsageLine(usage: usage, provider: provider)
        }
    }

    private func openSession() {
        guard !busy else { return }
        actionError = nil
        if !model.openSession(id), model.warnings[id] == nil { actionError = "Couldn’t open this session. Try again." }
    }

    private func openBrief(_ turn: Turn) {
        guard let thread, thread.retention != .temporary, thread.turns.contains(where: { $0.id == turn.id }) else { return }
        do {
            let url = try model.archive.brief(for: turn)
            actionError = NSWorkspace.shared.open(url) ? nil : "Couldn’t open the local HTML brief."
        } catch { actionError = error.localizedDescription }
    }
}
