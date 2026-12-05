import Foundation

/// Drives one chat panel: loads the entry's saved chat, streams replies and
/// saves every turn to disk.
@MainActor
final class ChatViewModel: ObservableObject {
    struct Failure: Equatable {
        let message: String
        let canRetry: Bool
        /// Another provider's model the person can switch this reply to.
        let alternate: AIModel?
    }

    static let kickoffText = "Here is my entry. Tell me what you think."
    static let followUpGuidance = """
    The person may now ask follow-up questions about this entry. Answer them directly in the same voice. \
    Use the opening line only in your first reply.
    """

    @Published private(set) var session: ChatSession?
    @Published private(set) var streamingText = ""
    @Published private(set) var isResponding = false
    @Published private(set) var failure: Failure?
    @Published private(set) var entriesWithChats: Set<String> = []

    private let controller: AIController
    private let store: ChatSessionStore
    private let now: () -> Date
    private var entryText: () -> String = { "" }
    private var prompt: (AIProvider) -> String = { _ in "" }
    private var task: Task<Void, Never>?
    /// Bumped whenever a reply is superseded, so a late result is ignored.
    private var generation = 0

    init(controller: AIController, store: ChatSessionStore, now: @escaping () -> Date = Date.init) {
        self.controller = controller
        self.store = store
        self.now = now
        entriesWithChats = store.entriesWithChats()
    }

    /// Opens the latest chat for an entry, or starts one and asks for first thoughts.
    func open(entryFilename: String, prompt: @escaping (AIProvider) -> String, entryText: @escaping () -> String) {
        stop()
        self.prompt = prompt
        self.entryText = entryText
        failure = nil
        if let saved = store.latest(forEntry: entryFilename) {
            session = saved
        } else {
            startSession(entryFilename: entryFilename)
        }
    }

    /// Starts over for the same entry. The previous chat stays on disk.
    func newChat() {
        guard let entryFilename = session?.entryFilename else { return }
        stop()
        failure = nil
        startSession(entryFilename: entryFilename)
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding, session != nil else { return }
        dropCutOffReply()
        appendTurn(ChatTurn(role: .user, text: text, date: now()))
        respond()
    }

    /// Asks again for the reply that failed. A partly written reply is thrown
    /// away, so the retry is a fresh response.
    func retry(using model: AIModel? = nil) {
        guard !isResponding, session != nil else { return }
        dropCutOffReply()
        respond(using: model)
    }

    /// Stops the reply in progress and keeps what arrived.
    func stop() {
        guard isResponding else { return }
        generation += 1
        task?.cancel()
        task = nil
        finishReply(text: streamingText, note: .stopped, model: nil)
    }

    /// Waits for the reply in progress to end. Used by tests.
    func waitForReply() async {
        await task?.value
    }

    func deleteChats(forEntry entryFilename: String) {
        if session?.entryFilename == entryFilename {
            stop()
            session = nil
        }
        try? store.deleteAll(forEntry: entryFilename)
        entriesWithChats = store.entriesWithChats()
    }

    func systemPrompt(for provider: AIProvider) -> String {
        [prompt(provider), entryText(), "---", Self.followUpGuidance]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private func startSession(entryFilename: String) {
        let date = now()
        session = ChatSession(entryFilename: entryFilename, createdAt: date, updatedAt: date)
        appendTurn(ChatTurn(role: .user, text: Self.kickoffText, date: date, isKickoff: true), persist: false)
        respond()
    }

    private func respond(using override: AIModel? = nil) {
        guard session != nil else { return }
        generation += 1
        let current = generation
        failure = nil
        streamingText = ""
        isResponding = true
        task = Task { [weak self] in
            guard let self else { return }
            // A key that Settings never tested (one from the environment, say)
            // has no model list yet, so fetch it before choosing a model.
            if self.controller.needsModelRefresh {
                await self.controller.refreshModels()
                guard self.generation == current, !Task.isCancelled else { return }
            }
            guard let model = override ?? self.controller.selectedModel else {
                self.finishReply(text: "", note: nil, model: nil)
                self.failure = Failure(message: "Pick a model in Settings first.", canRetry: false, alternate: nil)
                return
            }
            guard let key = self.controller.keyStore.key(for: model.provider),
                  let client = self.controller.client(for: model.provider),
                  let session = self.session else {
                self.finishReply(text: "", note: nil, model: nil)
                self.failure = Failure(message: AIError.missingKey(model.provider).userMessage, canRetry: false, alternate: nil)
                return
            }
            let request = AIChatRequest(
                model: model,
                system: self.systemPrompt(for: model.provider),
                messages: session.wireMessages
            )
            var text = ""
            var finish: AIFinishReason?
            do {
                for try await event in client.streamReply(request, apiKey: key) {
                    guard self.generation == current else { return }
                    switch event {
                    case .text(let piece):
                        text += piece
                        self.streamingText = text
                    case .finished(let reason):
                        finish = reason
                    }
                }
                guard self.generation == current, !Task.isCancelled else { return }
                self.complete(text: text, finish: finish ?? .complete, model: model)
            } catch {
                guard self.generation == current, !Task.isCancelled else { return }
                self.fail(text: text, error: error, model: model)
            }
        }
    }

    private func complete(text: String, finish: AIFinishReason, model: AIModel) {
        switch finish {
        case .complete:
            finishReply(text: text, note: nil, model: model)
        case .truncated:
            finishReply(text: text, note: .lengthLimit, model: model)
        case .refused(let explanation):
            finishReply(text: text, note: .declined, model: model)
            failure = Failure(
                message: explanation ?? "\(model.provider.label) declined to answer this.",
                canRetry: false,
                alternate: controller.alternateModel(to: model.provider)
            )
        }
    }

    private func fail(text: String, error: Error, model: AIModel) {
        let aiError = (error as? AIError) ?? .network
        let alternate = controller.alternateModel(to: model.provider)
        if text.isEmpty {
            // Nothing arrived, so retrying or switching provider is safe.
            finishReply(text: "", note: nil, model: model)
            failure = Failure(message: aiError.userMessage, canRetry: true, alternate: alternate)
        } else {
            // Part of the reply is on screen. Keep it, and never switch provider mid-reply.
            finishReply(text: text, note: .cutOff, model: model)
            failure = Failure(message: "The reply was cut off. \(aiError.userMessage)", canRetry: true, alternate: nil)
        }
    }

    private func finishReply(text: String, note: ChatTurn.Note?, model: AIModel?) {
        isResponding = false
        streamingText = ""
        task = nil
        guard !text.isEmpty else { return }
        appendTurn(ChatTurn(role: .assistant, text: text, date: now(), model: model?.name, note: note))
    }

    private func dropCutOffReply() {
        guard let last = session?.turns.last, last.role == .assistant, last.note == .cutOff else { return }
        session?.turns.removeLast()
        persist()
    }

    private func appendTurn(_ turn: ChatTurn, persist shouldPersist: Bool = true) {
        session?.turns.append(turn)
        session?.updatedAt = turn.date
        if shouldPersist { persist() }
    }

    private func persist() {
        guard let session else { return }
        // A chat is written once it holds more than the hidden opener.
        guard session.turns.contains(where: { !$0.isKickoff }) else { return }
        try? store.save(session)
        entriesWithChats.insert(session.entryFilename)
    }
}
