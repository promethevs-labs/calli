import Foundation

/// The live chat for one journal entry: loads its saved chat, streams replies
/// and saves every turn to disk. `ChatRegistry` hands out exactly one per
/// entry, so every window showing that entry's chat sees and writes the same
/// conversation.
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
    /// The model of the latest reply attempt. "Try again" stays on it, so a
    /// reply the person moved to another provider is never moved back for them.
    @Published private(set) var modelInUse: AIModel?
    /// True while the chat on screen is newer than the copy on disk.
    @Published private(set) var hasUnsavedChanges = false

    let entryFilename: String
    private let controller: AIController
    private let store: ChatSessionStore
    private let now: () -> Date
    private let onSaved: (String) -> Void
    /// Set when the entry was deleted. Nothing is written after that, so a
    /// reply still in flight cannot bring the chat back.
    private var isInvalidated = false
    private var entryText: () -> String = { "" }
    private var prompt: (AIProvider) -> String = { _ in "" }
    private var task: Task<Void, Never>?
    /// Bumped whenever a reply is superseded, so a late result is ignored.
    private var generation = 0

    init(
        entryFilename: String,
        controller: AIController,
        store: ChatSessionStore,
        now: @escaping () -> Date = Date.init,
        onSaved: @escaping (String) -> Void = { _ in }
    ) {
        self.entryFilename = entryFilename
        self.controller = controller
        self.store = store
        self.now = now
        self.onSaved = onSaved
    }

    /// Shows the chat: the one already in memory, else the latest on disk,
    /// else a new one that asks for first thoughts. A reply in progress keeps
    /// running, so a second window opening the same chat just joins it.
    func open(prompt: @escaping (AIProvider) -> String, entryText: @escaping () -> String) {
        guard !isInvalidated else { return }
        self.prompt = prompt
        self.entryText = entryText

        if let session {
            // Memory is the truth while this chat is live. Retry a save that
            // failed earlier, and bring back "Try again" if it applies.
            if hasUnsavedChanges { persist() }
            if !isResponding, failure == nil { restoreRetry(for: session) }
            return
        }

        if let saved = store.latest(forEntry: entryFilename) {
            session = saved
            restoreRetry(for: saved)
        } else {
            startSession()
        }
    }

    /// Starts over for the same entry. The previous chat stays on disk.
    func newChat() {
        guard !isInvalidated, session != nil else { return }
        stop()
        failure = nil
        modelInUse = nil
        startSession()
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

    /// Ends this chat for good once its entry's chats were deleted: the reply
    /// in flight is dropped and nothing is written again.
    func invalidate() {
        isInvalidated = true
        generation += 1
        task?.cancel()
        task = nil
        isResponding = false
        streamingText = ""
        session = nil
        failure = nil
        hasUnsavedChanges = false
    }

    func systemPrompt(for provider: AIProvider) -> String {
        [prompt(provider), entryText(), "---", Self.followUpGuidance]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private func startSession() {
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
        guard session != nil, !isInvalidated else { return }
        // Read the key state fresh: the Keychain may have been unlocked, or a
        // key added, since the last look.
        controller.reloadKeySources()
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
                // Before offering "Try with ...", make sure the other provider's
                // models are known. A key Settings never tested has none listed.
                if text.isEmpty, self.controller.needsModelRefresh {
                    await self.controller.refreshModels()
                    guard self.generation == current, !Task.isCancelled else { return }
                }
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
        guard let session, !isInvalidated else { return }
        // A chat is written once it holds more than the hidden opener.
        guard session.turns.contains(where: { !$0.isKickoff }) else { return }
        do {
            try store.save(session)
            hasUnsavedChanges = false
            onSaved(session.entryFilename)
        } catch {
            hasUnsavedChanges = true
        }
    }
}

/// Hands out the one live chat per entry and tracks which entries have saved
/// chats. Shared by every window, so two windows on the same entry share a
/// conversation instead of overwriting each other's copy, and deleting an
/// entry reaches a chat that another window still has open.
@MainActor
final class ChatRegistry: ObservableObject {
    @Published private(set) var entriesWithChats: Set<String>

    private let controller: AIController
    private let store: ChatSessionStore
    private let now: () -> Date
    private var live: [String: ChatViewModel] = [:]

    init(controller: AIController, store: ChatSessionStore, now: @escaping () -> Date = Date.init) {
        self.controller = controller
        self.store = store
        self.now = now
        entriesWithChats = store.entriesWithChats()
    }

    func chat(forEntry entryFilename: String) -> ChatViewModel {
        if let existing = live[entryFilename] {
            return existing
        }
        let chat = ChatViewModel(
            entryFilename: entryFilename,
            controller: controller,
            store: store,
            now: now,
            onSaved: { [weak self] filename in self?.entriesWithChats.insert(filename) }
        )
        live[entryFilename] = chat
        return chat
    }

    /// Removes an entry's chats from disk and ends its live chat, wherever it
    /// is open. Returns false when the files could not be removed, in which
    /// case nothing changes and the caller should keep the entry.
    @discardableResult
    func deleteChats(forEntry entryFilename: String) -> Bool {
        do {
            try store.deleteAll(forEntry: entryFilename)
        } catch {
            return false
        }
        live.removeValue(forKey: entryFilename)?.invalidate()
        entriesWithChats = store.entriesWithChats()
        return true
    }
}
