import CCSCore
import AppKit
import Observation

struct Draft: Equatable {
    var question = ""
    var context = ""
    var image: Data?
    var origin = ""
    var missedSelectionIn: String?
    var web = false
    var webChoice: WebMode?
    var effort: Effort?
    var provider: UniProvider?
    var retention: Retention?
    var format = OutputFormat.auto
    var quickAction: String?
    var hasCapture: Bool { image != nil || !context.trimmed.isEmpty }
    var ready: Bool { hasCapture || !question.trimmed.isEmpty }

    var requestContext: String {
        guard image != nil else { return context.trimmed }
        return ["[Image supplied for this turn]", context.trimmed].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var label: String {
        (question.trimmed.isEmpty ? (context.trimmed.isEmpty ? "Image" : context) : question).singleLine.clipped(98)
    }
}

@MainActor @Observable
final class Workspace {
    typealias Respond = ([Turn], String, String, Data?, Bool, OutputFormat) async throws -> Answer
    let archive: Archive
    private let respond: Respond?
    private let defaults: UserDefaults?
    var native: (UniRequest) async throws -> UniResponse = NativeEngine.answer
    var environment = ProcessInfo.processInfo.environment
    var enabledProviders = [UniProvider.claude, .codex]
    var preferred = UniProvider.codex
    var onOpen: (Session?, URL?) -> Bool = { _, _ in false }
    var onPreferences: () -> Void = {}
    var ownsSession: (String) -> Bool = { _ in false }
    var onChanged: () -> Void = {}
    var preferences: UniPreferences {
        didSet {
            cachedPlan = nil
            if let defaults { preferences.save(defaults) }
            if oldValue.quickDays != preferences.quickDays { expire() }
            if oldValue.showQuickInCCS != preferences.showQuickInCCS { onChanged() }
            if oldValue.suggestTopics != preferences.suggestTopics { refreshTopics() }
            onResize()
        }
    }
    private(set) var topics = [SessionTopic]()
    private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?
    private var topicRefresh: Task<Void, Never>?
    private var topicSave: Task<Void, Never>?
    var provider: UniProvider {
        if let existing = thread?.provider { return existing == .codex ? .codex : .claude }
        let choice = draft.provider ?? preferences.provider
        if choice == .follow { return preferred }
        return choice
    }
    // SwiftUI can redraw several controls for one keystroke. Reuse the
    // decision for submission too, without caching selected text or images.
    @ObservationIgnored private var cachedPlan: UniPlan?
    var plan: UniPlan {
        let input = draft, history = thread, policy = preferences
        if let cachedPlan { return cachedPlan }
        let result = UniPlan(input, thread: history, preferences: policy)
        cachedPlan = result
        return result
    }
    var retention: Retention { plan.retention }
    var webChoice: WebMode { draft.webChoice ?? (draft.web ? .on : preferences.web) }
    var effort: Effort { draft.effort ?? preferences.effort }
    var canOpenInCCS: Bool { (thread != nil || interruptedSession != nil) && !busy }
    private var inFlight = [UUID: Session]()
    var interruptedSession: Session? { busy ? nil : inFlight[current] }
    private var previews = [UUID: AskPreview]()
    var currentPreview: AskPreview? { previews[current] }
    private var progress = [UUID: String]()
    var currentProgress: String? { progress[current] }
    private var questions = [UUID: PendingAsk]()
    var waitingIDs: Set<UUID> { Set(questions.keys) }
    var prompt: AskPrompt? { questions[current]?.prompt }
    private(set) var suggestion: SessionTopic?
    var pending: [UUID] {
        Array(questions.keys) + warnings.keys.filter {
            questions[$0] == nil && (drafts[$0]?.ready == true || conversations[$0] != nil)
        }
    }
    func openSettings() { onPreferences() }

    private(set) var conversations: [UUID: Conversation] = [:] { didSet { cachedPlan = nil } }
    private var drafts: [UUID: Draft] = [:] { didSet { cachedPlan = nil } }
    private var draftDates: [UUID: Date] = [:]
    private(set) var jobs: [UUID: Task<Void, Never>] = [:]
    private var warnings: [UUID: String] = [:]
    private(set) var unread: Set<UUID> = []
    private(set) var pendingPromotions: Set<UUID> = []
    private(set) var current = UUID() { didSet { cachedPlan = nil } }
    private(set) var matchTurn: UUID?
    private(set) var focusID = 0
    private(set) var copied: UUID?
    var isVisible = false
    private(set) var query = ""
    var failedIDs: Set<UUID> { Set(warnings.keys) }
    func paletteDrafts() -> [(id: UUID, draft: Draft, date: Date)] {
        drafts.compactMap { id, input in
            guard input.ready else { return nil }
            return (id, input, draftDates[id] ?? .distantPast)
        }
    }
    var editing = false
    var confirmingDelete = false
    var access = false
    var screenAccess = false
    private(set) var showingAccess = false
    var startupMessage: String?
    var onResize: () -> Void = {}
    var onStatus: () -> Void = {}
    var onClose: () -> Void = {}
    var onRegion: (Bool) -> Void = { _ in }
    var onImport: () -> Void = {}
    var onDocsCopy: (() -> Void)?
    var shortcut = "⌥Space"
    var askShortcutAvailable = true
    var shortcutWarning = ""
    var header: String {
        if showingAccess { return "Mac permissions" }
        if editing { return "Review context" }
        guard let thread, thread.turns.count > 1 else { return "Ask Uni" }
        return thread.title
    }

    init(archive: Archive = Archive(), defaults: UserDefaults? = nil, respond: Respond? = nil) {
        self.defaults = defaults
        self.preferences = defaults.map(UniPreferences.load) ?? UniPreferences()
        self.archive = archive
        self.respond = respond
        do {
            var skipped = false
            let all = try archive.load { _ in skipped = true }
            for thread in all { conversations[thread.id] = thread }
            expire()
            if skipped { startupMessage = "Some saved threads could not be read." }
        } catch {
            startupMessage = "Can’t read local history. " + error.localizedDescription
        }
    }

    var draft: Draft {
        get { drafts[current] ?? Draft() }
        set {
            let previous = draft
            drafts[current] = newValue
            if previous.question != newValue.question { drafts[current]?.quickAction = nil }
            if !previous.ready && newValue.ready { draftDates[current] = Date() }
            if previous.hasCapture != newValue.hasCapture { onResize() }
        }
    }
    var thread: Conversation? { conversations[current] }
    var busy: Bool { jobs[current] != nil }
    var warning: String? { warnings[current] }
    var panelHeight: CGFloat {
        if showingAccess { return 292 }
        if editing { return 430 }
        if let prompt {
            let text = (prompt.title + "\n" + prompt.detail) as NSString
            let rect = text.boundingRect(with: NSSize(width: 480, height: 500),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)])
            let controls: CGFloat = prompt.isApproval ? 208 : 248
            return min(438, controls + ceil(rect.height))
        }
        let notice: CGFloat = message == nil ? 0 : 62
        if let thread, let turn = thread.turns.first {
            let capture: CGFloat = draft.hasCapture && !busy ? 64 : 0
            guard thread.turns.count == 1, !busy else { return 518 + capture + notice }
            func measured(_ text: String, size: CGFloat) -> CGFloat {
                if text.isEmpty { return 0 }
                let box = (text as NSString).boundingRect(with: NSSize(width: 496, height: 900),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: NSFont.systemFont(ofSize: size)])
                return ceil(box.height * 1.17) + 10
            }
            let height = 284 + measured(turn.answer.summary, size: 16) + measured(turn.question, size: 14)
                + (turn.hasBrief ? 64 : 0) + (turn.context.isEmpty ? 0 : 30)
                + (turn.answer.sources.isEmpty ? 0 : 34)
            return min(562, max(356, height)) + capture + notice
        }
        if busy { return 200 }
        let hint = (!access || draft.missedSelectionIn != nil) && !draft.hasCapture
        return 172 + (draft.hasCapture ? 88 : 0) + (hint ? 46 : 0) + notice
    }
    var message: String? {
        warning ?? startupMessage ?? (shortcutWarning.isEmpty ? nil : shortcutWarning)
    }

    func banner(_ text: String?) {
        warnings[current] = text
        if text == nil { startupMessage = nil; shortcutWarning = "" }
        onResize(); onStatus()
    }

    func focus() { focusID &+= 1 }
    func setAccessVisible(_ visible: Bool) {
        showingAccess = visible
        confirmingDelete = false
        if visible { refreshAccess() }
        else { acknowledgeCurrent(); onStatus() }
        onResize()
        focus()
    }

    func refreshAccess() {
        access = Capture.hasAccess
        if showingAccess { screenAccess = Capture.hasScreenAccess }
    }

    /// macOS can present the alert after the request returns. Keep the pane
    /// hidden until the user calls Uni back, even for asynchronous prompts.
    func handOffPermission(_ action: @escaping @MainActor () -> Void) {
        guard showingAccess, isVisible else { return }
        close()
        DispatchQueue.main.async { action() }
    }

    func presented() {
        isVisible = true
        refreshAccess()
        acknowledgeCurrent()
        onResize(); focus(); onStatus()
    }

    func close() {
        isVisible = false
        confirmingDelete = false
        onClose()
    }

    func escape() {
        if showingAccess { setAccessVisible(false) }
        else if confirmingDelete { confirmingDelete = false }
        else if editing { editing = false; focus(); onResize() }
        else { close() }
    }

    /// A highlighted passage can be offered for attachment on Back without becoming
    /// a new history entry every time the palette is invoked. Keep typed drafts.
    func endPresentation() {
        for (id, input) in drafts where input.hasCapture && input.question.trimmed.isEmpty &&
            conversations[id] == nil && jobs[id] == nil && warnings[id] == nil {
            discardMemory(id)
        }
    }

    func newQuestion(context: String = "", origin: String = "", image: Data? = nil) {
        if !busy && ((!draft.ready && thread == nil) || thread?.retention == .temporary) {
            discardMemory(current)
        }
        current = UUID()
        draft = Draft(context: context, image: image, origin: origin)
        showThread()
    }

    func attach(_ text: String, image: Data? = nil, origin: String) {
        guard !busy else { return }
        if draft.image != nil && image != nil {
            banner("One image per question. Remove the current capture or start a new question.")
            return
        }
        let combined = [draft.context.trimmed, text.trimmed].filter { !$0.isEmpty }.joined(separator: "\n\n")
        draft.missedSelectionIn = nil
        draft.context = combined
        if let image { draft.image = image }
        draft.origin = draft.origin.isEmpty ? origin : "Combined context"
        banner(nil)
        focus()
    }

    func pasteContext() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.trimmed.isEmpty else {
            banner("Copy some text first, then choose Paste as context.")
            return
        }
        attach(text, origin: "Pasted text")
    }

    func useSelectionAsQuestion() {
        guard !busy, draft.image == nil, draft.question.trimmed.isEmpty, !draft.context.trimmed.isEmpty else { return }
        draft.question = draft.context
        removeCapture()
        onResize()
    }

    func removeCapture() {
        draft.image = nil; draft.context = ""; draft.origin = ""
        editing = false; banner(nil); focus()
    }

    func open(_ id: UUID) {
        guard conversations[id] != nil || drafts[id] != nil else { return }
        if id != current && thread?.retention == .temporary && !busy { discardMemory(current) }
        current = id
        showThread()
    }

    private func showThread() {
        showingAccess = false
        matchTurn = nil
        query = ""
        editing = false; confirmingDelete = false
        copied = nil; notice = nil
        acknowledgeCurrent()
        suggestion = nil
        if defaults != nil && thread?.retention == .saved { refreshTopics() }
        focus(); onResize(); onStatus()
    }

    func canAttach(to target: UUID) -> Bool {
        draft.hasCapture && !busy && thread == nil && target != current &&
            conversations[target] != nil && jobs[target] == nil &&
            conversations[target]?.nativeKey.map(ownsSession) != true &&
            !(draft.image != nil && drafts[target]?.image != nil)
    }

    /// Opening a result never sends a question. Moving a capture requires the
    /// separate attachment action and always leaves it in the draft for review.
    func openFromPalette(_ id: UUID, query: String = "", attaching: Bool = false) {
        guard conversations[id] != nil || drafts[id] != nil else { return }
        if attaching {
            guard canAttach(to: id) else { return }
            let input = draft
            discardMemory(current)
            open(id)
            attach(input.context, image: input.image, origin: input.origin)
            if !input.question.trimmed.isEmpty {
                draft.question = [draft.question, input.question].filter { !$0.trimmed.isEmpty }.joined(separator: "\n")
            }
            // Combining drafts must preserve an explicit opt-out from either one.
            let webOff = input.webChoice == .off || draft.webChoice == .off
            draft.web = false
            draft.webChoice = webOff ? .off : nil
            draft.quickAction = nil
        } else {
            open(id)
        }
        self.query = query.trimmed
        if !self.query.isEmpty, let thread { matchTurn = Archive.matchTurn(thread, query: self.query) }
    }

    func quick(_ name: String, prompt question: String) {
        guard draft.question.trimmed.isEmpty, draft.hasCapture, !busy else { return }
        draft.question = question
        draft.quickAction = name
        submit()
    }

    func resolvePrompt(_ token: UUID, thread id: UUID, answer: String?) {
        guard let waiting = questions[id], waiting.prompt.id == token else { return }
        questions[id] = nil
        waiting.finish(answer)
        if current == id { onResize() }
        onStatus(); onChanged()
    }

    private func interaction(for id: UUID, provider: CCSCore.Provider, directory: URL) -> AskInteraction {
        AskInteraction(onStart: { [weak self] nativeID in
            guard let self, self.jobs[id] != nil, !Task.isCancelled,
                  UUID(uuidString: nativeID) != nil else { return }
            self.inFlight[id] = Session(id: nativeID, cwd: directory.path, mtime: Date().timeIntervalSince1970,
                                        title: self.drafts[id]?.label ?? "Ask Uni", provider: provider)
        }, onProgress: { [weak self] label in
            guard let self, self.jobs[id] != nil, !Task.isCancelled else { return }
            self.progress[id] = label.singleLine.clipped(90)
        }, onPreview: { [weak self] preview in
            guard let self, self.jobs[id] != nil, !Task.isCancelled else { return }
            self.previews[id] = preview
        }, onPrompt: { [weak self] prompt in
            guard let self, self.jobs[id] != nil, self.questions[id] == nil else { return nil }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                    self.questions[id] = PendingAsk(prompt, continuation)
                    if self.current == id { self.onResize() }
                    self.onStatus(); self.onChanged()
                }
            } onCancel: { [weak self] in
                Task { @MainActor in self?.resolvePrompt(prompt.id, thread: id, answer: nil) }
            }
        })
    }

    private func failed(_ id: UUID, error: Error) {
        warnings[id] = error.localizedDescription
        finish(id)
    }

    /// Only acknowledge an answer when its thread is on screen. A background
    /// promotion stays marked in the palette until that exact conversation opens.
    private func acknowledgeCurrent() {
        guard isVisible, !showingAccess, !editing else { return }
        unread.remove(current)
        if pendingPromotions.remove(current) != nil {
            let destination = thread?.nativeKey != nil ? provider.label : "history"
            toast("Saved to " + destination + " · Previous text included")
        }
    }

    private func finish(_ id: UUID) {
        jobs[id] = nil
        progress[id] = nil
        previews[id] = nil
        if id == current && isVisible && !showingAccess && !editing {
            acknowledgeCurrent()
            focus(); onResize()
        } else { unread.insert(id) }
        onStatus()
        onChanged()
    }

    func cancel() {
        jobs.removeValue(forKey: current)?.cancel()
        if let prompt { resolvePrompt(prompt.id, thread: current, answer: nil) }
        progress[current] = nil
        previews[current] = nil
        onChanged()
        focus(); onResize(); onStatus()
    }

    private func discardMemory(_ id: UUID) {
        drafts[id] = nil; draftDates[id] = nil; warnings[id] = nil
        unread.remove(id)
        pendingPromotions.remove(id)
        inFlight[id] = nil
        conversations[id] = nil
        onStatus()
    }

    func deleteCurrent() {
        guard !busy else { return }
        confirmingDelete = false
        do {
            if let thread { try archive.delete(thread) }
            discardMemory(current)
            newQuestion()
            onChanged()
        } catch { banner("Can’t remove this thread. " + error.localizedDescription) }
    }

    func copy(_ turn: Turn) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(turn.answer.summary, forType: .string)
        copied = turn.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.7))
            if self?.copied == turn.id { self?.copied = nil }
        }
    }

    func openBrief(_ turn: Turn) {
        if thread?.retention == .temporary {
            banner("Keep this conversation before writing an HTML file to disk.")
            return
        }
        if let item = thread, item.retention == .quick, preferences.autoPromote, !retain(item) { return }
        do {
            let url = try archive.brief(for: turn)
            if !NSWorkspace.shared.open(url) { banner("Couldn’t open the local HTML brief.") }
        } catch { banner(error.localizedDescription) }
    }
}

extension Workspace {
    func pasteImage(_ data: Data, title: String = "Pasted image") {
        guard data.count <= 40_000_000, let rep = NSBitmapImageRep(data: data),
              let png = rep.representation(using: .png, properties: [:]), png.count < 12 * 1_024 * 1_024 else {
            banner("Please use a smaller image, under 12 MB as PNG.")
            return
        }
        attach("", image: png, origin: title)
    }
}

extension Workspace {
    func expire(now: Date = Date()) {
        var changed = false
        for item in Array(conversations.values) where item.expired(at: now, days: preferences.quickDays) {
            guard jobs[item.id] == nil, drafts[item.id]?.ready != true,
                  !(item.id == current && isVisible) else { continue }
            do {
                try archive.delete(item)
                discardMemory(item.id)
                changed = true
            } catch { startupMessage = "Couldn’t remove an expired quick ask. Check history permissions." }
        }
        if changed { onChanged() }
    }

    private func toast(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    @discardableResult private func retain(_ source: Conversation, pin: Bool? = nil) -> Bool {
        var item = source
        item.kind = .saved
        item.hiddenFromWorkspace = false
        if let pin { item.pinned = pin }
        do {
            if item.nativeKey != nil { _ = try archive.prepareSession(item.id, asksOnly: false) }
            try archive.save(item)
            conversations[item.id] = item
            onChanged(); onResize()
            if defaults != nil { refreshTopics() }
            return true
        } catch { banner("Couldn’t save conversation. " + error.localizedDescription); return false }
    }

    func keep() {
        guard let thread, !busy, retain(thread) else { return }
        toast(thread.nativeKey == nil ? "Saved to history" : "Added to workspace")
    }

    func togglePin() {
        guard let thread, !busy else { return }
        let pin = thread.pinned != true
        if retain(thread, pin: pin) { toast(pin ? "Pinned" : "Unpinned") }
    }

    func openInCCS() {
        guard canOpenInCCS else { return }
        if let interruptedSession, interruptedSession.key != thread?.nativeKey {
            do {
                _ = try archive.prepareSession(current, asksOnly: false)
                if onOpen(interruptedSession, nil) { close() } else { banner("Couldn’t open the CCS workspace.") }
            } catch { banner(error.localizedDescription) }
            return
        }
        guard let item = thread else { return }
        if (item.retention != .saved || item.asksOnly) && !retain(item) { return }
        do {
            let opened: Bool
            if let id = item.sessionID, let provider = item.provider, let path = item.directory {
                let session = Session(id: id, cwd: path, mtime: item.updated.timeIntervalSince1970, title: item.title,
                                      turns: item.turns.count, provider: provider)
                opened = onOpen(session, nil)
            } else {
                // Quick and legacy chats have no native ID. Show their transcript for review.
                opened = onOpen(nil, try archive.handoff(item))
            }
            if opened { close() } else { banner("Couldn’t open the CCS workspace.") }
        } catch { banner(error.localizedDescription) }
    }

    func refreshTopics() {
        topicRefresh?.cancel()
        let env = environment, active = current, history = Array(conversations.values)
        let suggest = preferences.suggestTopics
        topicRefresh = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                UniTopics.snapshot(history, active: active, suggest: suggest, environment: env)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.topics = snapshot?.topics ?? []
            self.suggestion = self.current == active ? snapshot?.suggestion : nil
            guard let snapshot else { return }
            var changed = false
            for update in snapshot.changes {
                guard var item = self.conversations[update.id], item.nativeKey == update.nativeKey,
                      self.jobs[item.id] == nil, self.topicSave == nil else { continue }
                item.topicFolder = update.topicFolder
                if update.topicFolder != nil, item.hiddenFromWorkspace == true {
                    item.hiddenFromWorkspace = false
                    _ = try? self.archive.prepareSession(item.id, asksOnly: false)
                }
                self.conversations[item.id] = item
                try? self.archive.save(item)
                changed = true
            }
            if changed { self.onChanged() }
        }
    }

    func saveTopic(_ choice: TopicSave, turn: Turn, topic: SessionTopic, finding: String) {
        guard let item = thread, !busy, topicSave == nil else { return }
        let env = environment
        topicSave = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try UniTopics.save(choice, thread: item, turn: turn, topic: topic, finding: finding, environment: env) }
            }.value
            guard let self else { return }
            self.topicSave = nil
            do {
                let url = try result.get()
                if choice == .conversation, var stored = self.conversations[item.id] {
                    stored.topicFolder = topic.folder
                    guard self.retain(stored) else { return }
                }
                if self.current == item.id {
                    self.toast((url == nil ? "Linked to " : "Saved in ") + topic.name)
                }
                self.onChanged()
            } catch {
                self.warnings[item.id] = error.localizedDescription
                self.onResize(); self.onStatus()
            }
        }
    }

    /// Usage can arrive after the reply. Never charge another thread or a subsequent turn.
    private func updateCosts(_ id: UUID, session: String, turn: UUID, environment: [String: String]) {
        Task { [weak self] in
            let estimate = await Task.detached(priority: .utility) {
                try? CodexProvider(environment: environment).uniCosts(session)
            }.value
            guard let estimate, estimate.usd != nil || estimate.credits != nil,
                  let self, var item = self.conversations[id], item.sessionID == session,
                  item.turns.last?.id == turn, self.jobs[id] == nil else { return }
            let index = item.turns.count - 1
            item.turns[index].usage?.costUSD = estimate.usd
            item.turns[index].usage?.estimatedCredits = estimate.credits
            self.conversations[id] = item
            // An optional estimate must never obscure a successful answer.
            if FileManager.default.fileExists(atPath: item.directory ?? "") { try? self.archive.save(item) }
        }
    }

    func submit() {
        guard !busy, draft.ready else { return }
        if topicSave != nil { toast("Finishing topic save…"); return }
        let id = current, input = draft
        let previous = thread, choice = provider, policy = preferences
        let plan = self.plan
        guard let engine = CCSCore.Provider(rawValue: choice.rawValue), enabledProviders.contains(choice) else {
            banner("Enable this conversation’s provider in CCS settings."); return
        }
        if let key = previous?.nativeKey, ownsSession(key) {
            banner("This conversation is open in CCS. Continue there or close its terminal first."); return
        }
        if let interruptedSession, ownsSession(interruptedSession.key) {
            banner("Continue in the open workspace session."); return
        }
        let storage = archive, env = environment, call = native, test = respond
        warnings[id] = nil; copied = nil; notice = nil; editing = false; matchTurn = nil
        draftDates[id] = Date()
        jobs[id] = Task { [weak self] in
            let durable = plan.retention == .saved
            var scratch: URL?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            do {
                try Task.checkCancellation()
                let result: UniResponse
                var directory: String?
                if let test {
                    let answer = try await test(previous?.turns ?? [], input.question.trimmed, input.requestContext,
                                                input.image, plan.web, input.format)
                    result = UniResponse(answer: answer, usage: UniUsage(milliseconds: 0))
                } else {
                    let url: URL
                    if durable {
                        url = try storage.prepareSession(id, asksOnly: plan.asksOnly)
                        directory = url.path
                    } else {
                        url = FileManager.default.temporaryDirectory.appendingPathComponent("AskUni-" + UUID().uuidString)
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                                attributes: [.posixPermissions: 0o700])
                        scratch = url
                    }
                    let reads = policy.workTools.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
                    guard let bridge = self?.interaction(for: id, provider: engine, directory: url) else { return }
                    let request = UniRequest(turns: previous?.sessionID == nil ? previous?.turns ?? [] : [],
                        question: input.question.trimmed, context: input.requestContext, image: input.image, web: plan.web || plan.automaticWeb,
                        format: input.format, provider: engine, effort: plan.effort.rawValue, durable: durable,
                        sessionID: previous?.sessionID, directory: url, environment: env,
                        allowAgents: policy.allowAgents && durable,
                        workTools: !durable && engine == .codex && plan.research ? reads : [],
                        interaction: bridge)
                    result = try await call(request)
                    if let expected = previous?.sessionID, result.sessionID != expected {
                        throw CCSError.message("The provider returned a different session. Reopen the original in CCS.")
                    }
                }
                try Task.checkCancellation()
                let turn = Turn(question: input.question.trimmed, context: input.requestContext, answer: result.answer,
                                web: plan.web, format: input.format,
                                origin: input.origin.isEmpty ? nil : input.origin, quickAction: input.quickAction, usage: result.usage)
                guard let self else { return }
                var item = self.conversations[id] ?? Conversation(id: id)
                let promoted = item.retention == .quick && durable
                item.turns.append(turn)
                item.updated = turn.date
                item.provider = engine
                item.kind = plan.retention
                item.hiddenFromWorkspace = plan.asksOnly
                self.inFlight[id] = nil
                if durable { item.sessionID = result.sessionID; item.directory = directory }
                self.conversations[id] = item
                self.drafts[id] = nil; self.draftDates[id] = nil
                do {
                    if plan.retention != .temporary { try storage.save(item) }
                    if previous?.nativeKey == nil, item.nativeKey != nil, let folder = item.topicFolder {
                        let linked = item
                        try await Task.detached {
                            guard let topic = try UniTopics.available(environment: env).first(where: { $0.folder == folder }) else {
                                throw CCSError.message("Topic unavailable. Choose a topic to link this session.")
                            }
                            _ = try UniTopics.save(.conversation, thread: linked, turn: turn, topic: topic, finding: "", environment: env)
                        }.value
                    }
                    if promoted { self.pendingPromotions.insert(id) }
                } catch { self.warnings[id] = "Couldn’t finish saving this conversation. " + error.localizedDescription }
                if self.current == id && durable && self.defaults != nil { self.refreshTopics() }
                self.finish(id)
                if durable, engine == .codex, let session = item.sessionID, self.defaults != nil, policy.showUsage {
                    self.updateCosts(id, session: session, turn: turn.id, environment: env)
                }
            } catch {
                if !Task.isCancelled { self?.failed(id, error: error) }
            }
        }
        onResize(); onStatus()
    }
}
