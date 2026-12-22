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
    @State private var response = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(prompt.isApproval ? "Permission requested" : "Question from " + model.provider.label,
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
                    }.labelsHidden()
                }
            }
            HStack(spacing: 10) {
                Button("Stop request") { model.cancel() }.foregroundStyle(.secondary)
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
        .padding(18)
    }

    private func reply(_ answer: String?) {
        model.resolvePrompt(prompt.id, thread: model.current, answer: answer)
    }
}
