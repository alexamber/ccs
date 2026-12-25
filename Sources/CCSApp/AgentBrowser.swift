import AppKit
import SwiftUI
import CCSCore

private actor AgentReader {
    private let transcript = AgentTranscript()
    func agents(_ index: CodexAgents, parent: String) throws -> [CodexAgent] {
        try index.children(of: parent)
    }
    func messages(_ agent: CodexAgent) throws -> [AgentEntry] { try transcript.read(agent) }
}

/// The popover owns only a parent ID and read-only history. Selecting a row
/// cannot reach session launch, topic filing or the terminal input path.
struct AgentBrowser: View {
    let parent: Session
    let index: CodexAgents
    let close: () -> Void
    @State private var reader = AgentReader()
    @State private var agents = [CodexAgent]()
    @State private var selected: String?
    @State private var loaded = false
    @State private var error: String?
    @State private var expanded = false

    static func sections(_ agents: [CodexAgent]) -> (working: [CodexAgent], past: [CodexAgent]) {
        // Keep a branch together when only a grandchild is working.
        var live = Set(agents.filter { $0.state == .working }.map(\.id))
        for agent in agents.reversed() where live.contains(agent.id) { live.insert(agent.parent) }
        var working = [CodexAgent](), past = [CodexAgent](), open = false
        for agent in agents {
            if agent.depth == 0 { open = live.contains(agent.id) }
            if open { working.append(agent) } else { past.append(agent) }
        }
        return (working, past)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Label("Agents", systemImage: "person.2").font(.headline)
                Text(parent.displayTitle).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Label("Read only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Close").keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            if let error {
                ContentUnavailableView("Agent history unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if agents.isEmpty {
                ContentUnavailableView("No linked agents", systemImage: "person.2",
                    description: Text("Agents linked to this conversation will appear here."))
            } else {
                HStack(spacing: 0) {
                    sidebar.frame(width: 247)
                    Divider()
                    if let agent = agents.first(where: { $0.id == selected }) {
                        AgentMessages(agent: agent, reader: reader).id(agent.id)
                    } else {
                        Text("Choose an agent").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .frame(width: 740, height: 470)
        .task {
            while !Task.isCancelled {
                do {
                    let result = try await reader.agents(index, parent: parent.id)
                    guard !Task.isCancelled else { return }
                    let moved = agents.first(where: { $0.id == selected })?.state == .working
                        && result.first(where: { $0.id == selected })?.state != .working
                    if result != agents { agents = result }
                    if !result.contains(where: { $0.id == selected }) {
                        selected = result.first(where: { $0.state == .working })?.id ?? result.first?.id
                    }
                    if moved || !loaded && !result.contains(where: { $0.state == .working }) { expanded = true }
                    error = nil
                    loaded = true
                } catch { self.error = error.localizedDescription }
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    private var sidebar: some View {
        let sections = Self.sections(agents)
        return List(selection: $selected) {
            if !sections.working.isEmpty {
                Section("Working · \(agents.filter { $0.state == .working }.count)") { rows(sections.working) }
            }
            if !sections.past.isEmpty {
                DisclosureGroup("History · \(sections.past.count)", isExpanded: $expanded) { rows(sections.past) }
            }
        }.listStyle(.sidebar)
    }

    private func rows(_ values: [CodexAgent]) -> some View {
        ForEach(values) { agent in
            HStack(spacing: 7) {
                if agent.depth > 0 { Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.name).fontWeight(.medium).lineLimit(2)
                    HStack(spacing: 4) {
                        Circle().fill(agent.state == .working ? Color.orange : .secondary).frame(width: 6, height: 6)
                        Text(agent.state.rawValue)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.leading, CGFloat(min(agent.depth, 5)) * 9).padding(.vertical, 3)
                .tag(agent.id).help(agent.task)
        }
    }
}

private struct AgentMessages: View {
    let agent: CodexAgent
    let reader: AgentReader
    @State private var entries = [AgentEntry]()
    @State private var issue: String?
    @State private var loaded = false
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(agent.name).font(.headline).lineLimit(1)
                Spacer()
                Toggle("Follow", isOn: $follow).toggleStyle(.switch).controlSize(.small)
            }.padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !agent.task.isEmpty && entries.first?.label != "Task" {
                            Text(agent.task).foregroundStyle(.secondary)
                        }
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.label).font(.caption.bold()).foregroundStyle(.secondary)
                                Text(verbatim: entry.text)
                                    .font(entry.label == "Command" ? .system(.caption, design: .monospaced) : .body)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let issue { Text(issue).foregroundStyle(.secondary) }
                        else if !loaded { ProgressView().controlSize(.small) }
                        else if entries.isEmpty { Text("No messages recorded yet.").foregroundStyle(.secondary) }
                        Color.clear.frame(height: 1).id("end")
                    }.textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: entries.last?.id) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: follow) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            while !Task.isCancelled {
                do {
                    let lines = try await reader.messages(agent)
                    guard !Task.isCancelled else { return }
                    if lines != entries { entries = lines }
                    issue = nil
                } catch { issue = error.localizedDescription }
                loaded = true
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }
}

extension AgentBrowser {
    static func popover(parent: Session, environment: [String: String]) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView:
            AgentBrowser(parent: parent, index: CodexAgents(environment: environment)) { [weak popover] in popover?.close() })
        return popover
    }
}
