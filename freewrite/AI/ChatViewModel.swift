import Foundation

/// Drives one chat panel: loads the entry's saved chat, streams replies and
/// saves every turn to disk. Each writing window owns one.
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
    /// The model of the latest reply attempt. "Try again" stays on it, so a
    /// reply the person moved to another provider is never moved back for them.
    @Published private(set) var modelInUse: AIModel?
    /// True while the chat on screen is newer than the copy on disk.
    @Published private(set) var hasUnsavedChanges = false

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
        entriesWithChats = store.entriesWithChats()

        // A chat that could not be written is only in memory. Keep it rather
        // than replacing it with an older copy from disk.
        if hasUnsavedChanges, session?.entryFilename == entryFilename {
            persist()
            return
        }

        failure = nil
        modelInUse = nil
        if let saved = store.latest(forEntry: entryFilename) {
            session = saved
            hasUnsavedChanges = false
            restoreRetry(for: saved)
        } else {
            startSession(entryFilename: entryFilename)
        }
    }

    /// Starts over for the same entry. The previous chat stays on disk.
    func newChat() {
        guard let entryFilename = session?.entryFilename else { return }
        stop()
        failure = nil
        modelInUse = nil
        startSession(entryFilename: entryFilename)
    }

    /// Sends a follow-up. A reply that was cut off stays in the conversation,
    /// so "continue from there" has something to continue from.
    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding, session != nil else { return }
        appendTurn(ChatTurn(role: .user, text: text, date: now()))
        respond()
    }

    /// Asks again for the reply that failed, on the model that was answering
    /// unless another is given. A partly written reply is thrown away, so the
    /// retry is a fresh response.
    func retry(using model: AIModel? = nil) {
        guard !isResponding, session != nil else { return }
        dropCutOffReply()
        respond(using: model ?? modelInUse)
    }

    /// Stops the reply in progress and keeps what arrived.
    func stop() {
        guard isResponding else { return }
        generation += 1
        task?.cancel()
        task = nil
        finishReply(text: streamingText, note: .stopped, model: modelInUse)
    }

    /// Waits for the reply in progress to end. Used by tests.
    func waitForReply() async {
        await task?.value
    }

    /// Removes an entry's chats. Returns false when they could not be removed,
    /// so the caller can keep the entry and let the person try again.
    @discardableResult
    func deleteChats(forEntry entryFilename: String) -> Bool {
        do {
            try store.deleteAll(forEntry: entryFilename)
        } catch {
            return false
        }
        if session?.entryFilename == entryFilename {
            stop()
            session = nil
            failure = nil
            hasUnsavedChanges = false
        }
        entriesWithChats = store.entriesWithChats()
        return true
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
        hasUnsavedChanges = false
        appendTurn(ChatTurn(role: .user, text: Self.kickoffText, date: date, isKickoff: true), persist: false)
        respond()
    }

    /// A saved chat that ended on a cut-off reply, or on a question nothing
    /// answered, gets its "Try again" back when it is reopened.
    private func restoreRetry(for session: ChatSession) {
        guard let last = session.turns.last else { return }
        if last.role == .assistant, last.note == .cutOff {
            failure = Failure(message: "The reply was cut off.", canRetry: true, alternate: nil)
        } else if last.role == .user {
            failure = Failure(message: "This message has no reply yet.", canRetry: true, alternate: nil)
        }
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
            var refreshError: AIError?
            if override == nil, self.controller.selectedModel == nil, self.controller.needsModelRefresh {
                refreshError = await self.controller.refreshModels()
                guard self.generation == current, !Task.isCancelled else { return }
            }
            guard let model = override ?? self.controller.selectedModel else {
                self.finishReply(text: "", note: nil, model: nil)
                self.failure = self.noModelFailure(refreshError: refreshError)
                return
            }
            self.modelInUse = model
            guard let key = self.controller.keyStore.key(for: model.provider),
                  let client = self.controller.client(for: model.provider),
                  let session = self.session else {
                let unreadable = self.controller.keyStore.source(for: model.provider) == .unreadable
                let error: AIError = unreadable ? .unreadableKey(model.provider) : .missingKey(model.provider)
                self.finishReply(text: "", note: nil, model: nil)
                self.failure = Failure(message: error.userMessage, canRetry: unreadable, alternate: nil)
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

    /// Why no model could be chosen: the real reason when the model list
    /// could not be fetched, otherwise a pointer to Settings.
    private func noModelFailure(refreshError: AIError?) -> Failure {
        if let refreshError {
            return Failure(message: refreshError.userMessage, canRetry: true, alternate: nil)
        }
        if let provider = AIProvider.allCases.first(where: { controller.source(for: $0) == .unreadable }) {
            return Failure(message: AIError.unreadableKey(provider).userMessage, canRetry: true, alternate: nil)
        }
        return Failure(message: "Add an API key in Settings first.", canRetry: false, alternate: nil)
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

    /// Writes the chat. A failed write is remembered, shown in the panel and
    /// tried again on the next change; the entry is only marked as having a
    /// chat once a write has succeeded.
    private func persist() {
        guard let session else { return }
        // A chat is written once it holds more than the hidden opener.
        guard session.turns.contains(where: { !$0.isKickoff }) else { return }
        do {
            try store.save(session)
            hasUnsavedChanges = false
            entriesWithChats.insert(session.entryFilename)
        } catch {
            hasUnsavedChanges = true
        }
    }
}
