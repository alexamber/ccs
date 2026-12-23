import SwiftUI

/// The response belongs to a single provider request even if the user switches
/// threads, dismisses the palette or stops the job while a prompt is visible.
@MainActor final class PendingAsk {
    let prompt: AskPrompt
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ prompt: AskPrompt, _ continuation: CheckedContinuation<String?, Never>) {
        self.prompt = prompt
        self.continuation = continuation
    }

    func finish(_ answer: String?) {
        continuation?.resume(returning: answer)
        continuation = nil
    }
}

struct AskQuestionView: View {
    let model: Workspace
    let prompt: AskPrompt
    let threadID: UUID
    let providerName: String
    let compact: Bool
    @State private var response = ""

    @MainActor init(model: Workspace, prompt: AskPrompt, threadID: UUID? = nil,
                    providerName: String? = nil, compact: Bool = false) {
        self.model = model
        self.prompt = prompt
        self.threadID = threadID ?? model.current
        self.providerName = providerName ?? model.provider.label
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            let approval = compact ? providerName + " · Permission requested" : "Permission requested"
            Label(prompt.isApproval ? approval : "Question from " + providerName,
                  systemImage: prompt.isApproval ? "hand.raised" : "questionmark.bubble")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.purple)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: prompt.title).font(.system(size: 15, weight: .semibold))
                    if !prompt.detail.isEmpty {
                        Text(verbatim: prompt.detail)
                            .font(.system(size: 13, design: prompt.isApproval ? .monospaced : .default))
                    }
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !prompt.isApproval {
                if prompt.options.isEmpty {
                    TextField("Your answer", text: $response).textFieldStyle(.roundedBorder)
                        .onSubmit { if !response.trimmed.isEmpty { reply(response) } }
                } else {
                    Picker("Answer", selection: $response) {
                        Text("Choose…").tag("")
                        ForEach(prompt.options.indices, id: \.self) { i in
                            Text(verbatim: prompt.options[i]).tag(prompt.options[i])
                        }
                    }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 10) {
                Button(compact ? "Stop" : "Stop request") {
                    guard model.questions[threadID]?.prompt.id == prompt.id else { return }
                    model.cancel(threadID)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Button(prompt.isApproval ? "Deny" : "Skip") { reply(nil) }.buttonStyle(.bordered)
                if prompt.isApproval {
                    Button("Allow once") { reply("allow") }.buttonStyle(.borderedProminent)
                } else {
                    Button("Reply") { reply(response) }.buttonStyle(.borderedProminent)
                        .disabled(response.trimmed.isEmpty)
                }
            }
        }
        .padding(compact ? 8 : 18)
    }

    private func reply(_ answer: String?) {
        model.resolvePrompt(prompt.id, thread: threadID, answer: answer)
    }
}
