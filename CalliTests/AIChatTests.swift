import Foundation
import Testing

// MARK: - Fakes. No test here touches URLSession, the Keychain or a real key.

private let dummyKey = "dummy-key-for-tests"

private final class MemorySecrets: AISecretStore {
    var items: [String: Data] = [:]
    var failWrites = false
    var failReads = false

    func get(account: String) throws -> Data? {
        if failReads { throw CocoaError(.fileReadNoPermission) }
        return items[account]
    }
    func set(_ data: Data, account: String) throws {
        if failWrites { throw CocoaError(.fileWriteNoPermission) }
        items[account] = data
    }
    func delete(account: String) throws { items[account] = nil }
}

private final class FakeTransport: AITransport {
    var status = 200
    var body = Data()
    var lines: [String] = []
    var sent: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(request)
        return (body, response(for: request))
    }

    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        sent.append(request)
        let lines = self.lines
        let stream = AsyncThrowingStream<String, Error> { continuation in
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        }
        return (stream, response(for: request))
    }

    private func response(for request: URLRequest) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}

/// A client whose replies are scripted per call.
private final class FakeClient: AIChatClient {
    enum Step {
        case events([AIStreamEvent])
        case failing(after: [AIStreamEvent], AIError)
        /// Yields the events, then waits until the consumer goes away.
        case hanging(after: [AIStreamEvent])
    }

    let provider: AIProvider
    var models: [AIModel] = []
    var listError: AIError?
    /// Runs while a model-list call is "in flight", to stage races.
    var onList: (() -> Void)?
    var steps: [Step] = []
    private(set) var requests: [AIChatRequest] = []
    private(set) var keysSeen: [String] = []

    init(provider: AIProvider) {
        self.provider = provider
    }

    func listModels(apiKey: String) async throws -> [AIModel] {
        keysSeen.append(apiKey)
        onList?()
        if let listError { throw listError }
        return models
    }

    func streamReply(_ request: AIChatRequest, apiKey: String) -> AsyncThrowingStream<AIStreamEvent, Error> {
        requests.append(request)
        let step = steps.isEmpty ? Step.events([.finished(.complete)]) : steps.removeFirst()
        return AsyncThrowingStream { continuation in
            switch step {
            case .events(let events):
                events.forEach { continuation.yield($0) }
                continuation.finish()
            case .failing(let events, let error):
                events.forEach { continuation.yield($0) }
                continuation.finish(throwing: error)
            case .hanging(let events):
                events.forEach { continuation.yield($0) }
            }
        }
    }
}

private func collect(_ stream: AsyncThrowingStream<AIStreamEvent, Error>) async throws -> [AIStreamEvent] {
    var events: [AIStreamEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

private func body(of request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private let opus = AIModel(provider: .anthropic, modelID: "claude-opus-5-5", name: "Claude Opus 5.5", maxOutputTokens: 128_000)
private let gpt = AIModel(provider: .openAI, modelID: "gpt-test", name: "gpt-test", maxOutputTokens: nil)

private func makeDefaults() -> UserDefaults {
    let name = "calli-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("calli-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Wire formats

struct AIWireTests {
    @Test func sseReadsOneJSONObjectPerDataLine() {
        #expect(SSE.object(fromLine: "data: {\"type\":\"ping\"}")?["type"] as? String == "ping")
        #expect(SSE.object(fromLine: "data:{\"type\":\"ping\"}")?["type"] as? String == "ping")
        #expect(SSE.payload(fromLine: "event: message_stop") == nil)
        #expect(SSE.payload(fromLine: "data: [DONE]") == nil)
        #expect(SSE.payload(fromLine: "") == nil)
        #expect(SSE.object(fromLine: "data: not json") == nil)
    }

    @Test func claudeRequestCarriesTheKeyOnlyInItsHeader() throws {
        let client = AnthropicClient(transport: FakeTransport())
        let chat = AIChatRequest(model: opus, system: "prompt and entry", messages: [
            AIChatMessage(role: .user, text: "hi"),
            AIChatMessage(role: .assistant, text: "hello"),
            AIChatMessage(role: .user, text: "more"),
        ])
        let request = try client.urlRequest(for: chat, apiKey: dummyKey)

        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == dummyKey)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(!String(decoding: try #require(request.httpBody), as: UTF8.self).contains(dummyKey))

        let json = try body(of: request)
        #expect(json["model"] as? String == "claude-opus-5-5")
        #expect(json["stream"] as? Bool == true)
        #expect(json["system"] as? String == "prompt and entry")
        #expect(json["max_tokens"] as? Int == 64_000)
        #expect(json["fallbacks"] as? String == "default")
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["user", "assistant", "user"])
        #expect(messages.last?["content"] == "more")
    }

    @Test func claudeRequestRespectsSmallModelsAndSkipsFallbacksWhereUnsupported() throws {
        let small = AIModel(provider: .anthropic, modelID: "claude-haiku-4-5", name: "Haiku", maxOutputTokens: 8_192)
        let request = try AnthropicClient(transport: FakeTransport())
            .urlRequest(for: AIChatRequest(model: small, system: "s", messages: []), apiKey: dummyKey)
        let json = try body(of: request)
        #expect(json["max_tokens"] as? Int == 8_192)
        #expect(json["fallbacks"] == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test func claudeStreamYieldsTextThenFinish() async throws {
        let transport = FakeTransport()
        transport.lines = [
            "event: message_start",
            "data: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_1\"}}",
            "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hidden\"}}",
            "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hel\"}}",
            "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"lo\"}}",
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":2}}",
            "data: {\"type\":\"message_stop\"}",
        ]
        let events = try await collect(AnthropicClient(transport: transport)
            .streamReply(AIChatRequest(model: opus, system: "s", messages: []), apiKey: dummyKey))
        #expect(events == [.text("Hel"), .text("lo"), .finished(.complete)])
    }

    @Test func claudeStreamReportsRefusalAndLengthLimit() async throws {
        let transport = FakeTransport()
        transport.lines = [
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\",\"stop_details\":{\"type\":\"refusal\",\"explanation\":\"Not this one.\"}}}",
            "data: {\"type\":\"message_stop\"}",
        ]
        let client = AnthropicClient(transport: transport)
        let request = AIChatRequest(model: opus, system: "s", messages: [])
        #expect(try await collect(client.streamReply(request, apiKey: dummyKey)) == [.finished(.refused("Not this one."))])

        transport.lines = [
            "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"partial\"}}",
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"}}",
            "data: {\"type\":\"message_stop\"}",
        ]
        #expect(try await collect(client.streamReply(request, apiKey: dummyKey)) == [.text("partial"), .finished(.truncated)])
    }

    @Test func claudeStreamErrorsBecomeTypedFailures() async {
        let transport = FakeTransport()
        let client = AnthropicClient(transport: transport)
        let request = AIChatRequest(model: opus, system: "s", messages: [])

        transport.lines = ["data: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}"]
        await #expect(throws: AIError.overloaded(.anthropic)) {
            _ = try await collect(client.streamReply(request, apiKey: dummyKey))
        }

        // A connection that closes without the closing event is a failure, not a finished reply.
        transport.lines = ["data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"half\"}}"]
        await #expect(throws: AIError.network) {
            _ = try await collect(client.streamReply(request, apiKey: dummyKey))
        }

        transport.status = 401
        transport.lines = ["{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key \(dummyKey)\"}}"]
        await #expect(throws: AIError.invalidKey(.anthropic)) {
            _ = try await collect(client.streamReply(request, apiKey: dummyKey))
        }
    }

    @Test func openAIRequestUsesBearerAuthAndDoesNotStore() throws {
        let request = try OpenAIClient(transport: FakeTransport()).urlRequest(
            for: AIChatRequest(model: gpt, system: "prompt", messages: [AIChatMessage(role: .user, text: "hi")]),
            apiKey: dummyKey
        )
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(dummyKey)")
        #expect(!String(decoding: try #require(request.httpBody), as: UTF8.self).contains(dummyKey))
        let json = try body(of: request)
        #expect(json["model"] as? String == "gpt-test")
        #expect(json["instructions"] as? String == "prompt")
        #expect(json["stream"] as? Bool == true)
        #expect(json["store"] as? Bool == false)
        #expect((json["input"] as? [[String: String]])?.first == ["role": "user", "content": "hi"])
    }

    @Test func openAIStreamYieldsTextRefusalsAndFailures() async throws {
        let transport = FakeTransport()
        let client = OpenAIClient(transport: transport)
        let request = AIChatRequest(model: gpt, system: "s", messages: [])

        transport.lines = [
            "data: {\"type\":\"response.created\"}",
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}",
            "data: {\"type\":\"response.output_text.delta\",\"delta\":\" there\"}",
            "data: {\"type\":\"response.completed\",\"response\":{}}",
        ]
        #expect(try await collect(client.streamReply(request, apiKey: dummyKey)) == [.text("Hi"), .text(" there"), .finished(.complete)])

        transport.lines = [
            "data: {\"type\":\"response.refusal.delta\",\"delta\":\"I can't\"}",
            "data: {\"type\":\"response.completed\",\"response\":{}}",
        ]
        #expect(try await collect(client.streamReply(request, apiKey: dummyKey)) == [.finished(.refused("I can't"))])

        transport.lines = ["data: {\"type\":\"response.incomplete\",\"response\":{\"incomplete_details\":{\"reason\":\"max_output_tokens\"}}}"]
        #expect(try await collect(client.streamReply(request, apiKey: dummyKey)) == [.finished(.truncated)])

        transport.lines = ["data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"slow down\"}}}"]
        await #expect(throws: AIError.rateLimited(.openAI)) {
            _ = try await collect(client.streamReply(request, apiKey: dummyKey))
        }
    }

    @Test func modelListsAreParsedAndFiltered() throws {
        let claude = try AnthropicClient.models(from: Data("""
        {"data":[{"id":"claude-opus-5-5","display_name":"Claude Opus 5.5","max_tokens":128000},{"id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5"}],"has_more":false}
        """.utf8))
        #expect(claude.map(\.modelID) == ["claude-opus-5-5", "claude-haiku-5-5"])
        #expect(claude.first?.name == "Claude Opus 5.5")
        #expect(claude.first?.maxOutputTokens == 128_000)
        #expect(claude.last?.maxOutputTokens == nil)

        let openAI = try OpenAIClient.models(from: Data("""
        {"data":[{"id":"gpt-old","created":100},{"id":"text-embedding-3-large","created":900},{"id":"gpt-new","created":300},{"id":"gpt-new-audio-preview","created":400},{"id":"gpt-image-2","created":500}]}
        """.utf8))
        #expect(openAI.map(\.modelID) == ["gpt-new", "gpt-old"])

        #expect(throws: AIError.invalidResponse(.openAI)) { try OpenAIClient.models(from: Data("[]".utf8)) }
        #expect(throws: AIError.invalidResponse(.anthropic)) { try AnthropicClient.models(from: Data("nope".utf8)) }
    }

    @Test func errorsNeverRepeatTheKey() {
        let echoed = Data("{\"error\":{\"message\":\"Incorrect API key provided: \(dummyKey)\"}}".utf8)
        // Authentication failures use Calli's own wording.
        let auth = AIError.from(status: 401, body: echoed, provider: .openAI, apiKey: dummyKey)
        #expect(auth == .invalidKey(.openAI))
        #expect(!auth.userMessage.contains(dummyKey))
        // Any other message has the key removed before it is shown.
        let other = AIError.from(status: 400, body: echoed, provider: .openAI, apiKey: dummyKey)
        #expect(!other.userMessage.contains(dummyKey))
        #expect(other.userMessage.contains("[key removed]"))
        #expect(AIError.from(status: 429, body: Data(), provider: .anthropic, apiKey: dummyKey) == .rateLimited(.anthropic))
        #expect(AIError.from(status: 529, body: Data(), provider: .anthropic, apiKey: dummyKey) == .overloaded(.anthropic))
        #expect(AIError.api(provider: .openAI, status: 503, message: "").isRetryable)
        #expect(!AIError.invalidKey(.openAI).isRetryable)
    }

    @Test func markdownSplitsHeadingsFromParagraphs() {
        let blocks = ChatMarkdown.blocks("## What I see\nYou **already** know.\nSecond line.\n\n#hashtag is not a heading\n")
        #expect(blocks.map(\.isHeading) == [true, false, false])
        #expect(String(blocks[0].text.characters) == "What I see")
        #expect(String(blocks[1].text.characters) == "You already know.\nSecond line.")
        #expect(String(blocks[2].text.characters) == "#hashtag is not a heading")
        #expect(ChatMarkdown.blocks("  \n\n").isEmpty)
    }
}

// MARK: - Keys

struct AIKeyStoreTests {
    @Test func savedKeyWinsAndEnvironmentIsOnlyAFallback() throws {
        let secrets = MemorySecrets()
        let store = AIKeyStore(secrets: secrets, environment: ["ANTHROPIC_API_KEY": " env-key \n"])
        #expect(store.source(for: .anthropic) == .environment)
        #expect(store.key(for: .anthropic) == "env-key")
        #expect(store.source(for: .openAI) == .none)
        #expect(store.key(for: .openAI) == nil)

        try store.save("  \(dummyKey)\n", for: .anthropic)
        #expect(store.source(for: .anthropic) == .saved)
        #expect(store.key(for: .anthropic) == dummyKey)
        #expect(secrets.items["anthropic-api-key"] == Data(dummyKey.utf8))

        try store.remove(for: .anthropic)
        #expect(store.source(for: .anthropic) == .environment)
    }

    @Test func anUnreadableKeychainNeverFallsBackToTheEnvironment() throws {
        let secrets = MemorySecrets()
        let store = AIKeyStore(secrets: secrets, environment: ["ANTHROPIC_API_KEY": "env-key"])
        try store.save(dummyKey, for: .anthropic)

        // A locked Keychain is not the same as nothing saved: the environment
        // key could belong to another account.
        secrets.failReads = true
        #expect(store.source(for: .anthropic) == .unreadable)
        #expect(store.key(for: .anthropic) == nil)
        #expect(!AIKeySource.unreadable.isUsable)

        secrets.failReads = false
        #expect(store.key(for: .anthropic) == dummyKey)

        // Saved bytes that are not a key are also not "missing".
        secrets.items["anthropic-api-key"] = Data()
        #expect(store.source(for: .anthropic) == .unreadable)
        #expect(store.key(for: .anthropic) == nil)
    }
}

@MainActor
struct AIControllerTests {
    private func make(secrets: MemorySecrets = MemorySecrets()) -> (AIController, FakeClient, FakeClient, MemorySecrets) {
        let claude = FakeClient(provider: .anthropic)
        let openAI = FakeClient(provider: .openAI)
        let controller = AIController(
            keyStore: AIKeyStore(secrets: secrets, environment: [:]),
            clients: [claude, openAI],
            defaults: makeDefaults()
        )
        return (controller, claude, openAI, secrets)
    }

    @Test func aWorkingKeyIsSavedAndFillsThePicker() async {
        let (controller, claude, _, secrets) = make()
        let haiku = AIModel(provider: .anthropic, modelID: "claude-haiku-5-5", name: "Claude Haiku 5.5", maxOutputTokens: nil)
        claude.models = [haiku, opus]
        #expect(!controller.hasAnyKey)

        #expect(await controller.testAndSave(key: " \(dummyKey) ", for: .anthropic))
        #expect(claude.keysSeen == [dummyKey])
        #expect(secrets.items["anthropic-api-key"] == Data(dummyKey.utf8))
        #expect(controller.source(for: .anthropic) == .saved)
        #expect(controller.models == [haiku, opus])
        // Opus 5.5 is the default when the account lists it.
        #expect(controller.selectedModel == opus)
        #expect(controller.keyErrors[.anthropic] == nil)
    }

    @Test func aRejectedReplacementKeepsTheWorkingKey() async {
        let (controller, claude, _, secrets) = make()
        claude.models = [opus]
        await controller.testAndSave(key: dummyKey, for: .anthropic)

        claude.listError = .invalidKey(.anthropic)
        #expect(await controller.testAndSave(key: "another-dummy", for: .anthropic) == false)
        #expect(secrets.items["anthropic-api-key"] == Data(dummyKey.utf8))
        #expect(controller.source(for: .anthropic) == .saved)
        #expect(controller.selectedModel == opus)
        #expect(controller.keyErrors[.anthropic] == AIError.invalidKey(.anthropic).userMessage)
        #expect(controller.keyErrors[.anthropic]?.contains("another-dummy") == false)

        #expect(await controller.testAndSave(key: "   ", for: .openAI) == false)
        #expect(controller.keyErrors[.openAI] == "Paste a key first.")
    }

    @Test func keychainFailuresAreReportedWithoutClaimingSuccess() async {
        let secrets = MemorySecrets()
        secrets.failWrites = true
        let (controller, claude, _, _) = make(secrets: secrets)
        claude.models = [opus]
        #expect(await controller.testAndSave(key: dummyKey, for: .anthropic) == false)
        #expect(controller.source(for: .anthropic) == .none)
        #expect(controller.models.isEmpty)
    }

    @Test func removingAKeyDropsItsModelsAndMovesTheSelection() async {
        let (controller, claude, openAI, _) = make()
        claude.models = [opus]
        openAI.models = [gpt]
        await controller.testAndSave(key: dummyKey, for: .anthropic)
        await controller.testAndSave(key: dummyKey, for: .openAI)
        #expect(controller.selectedModel == opus)
        #expect(controller.alternateModel(to: .anthropic) == gpt)

        controller.removeKey(for: .anthropic)
        #expect(controller.models == [gpt])
        #expect(controller.selectedModel == gpt)
        #expect(controller.alternateModel(to: .openAI) == nil)

        controller.removeKey(for: .openAI)
        #expect(controller.selectedModel == nil)
        #expect(!controller.hasAnyKey)
    }

    @Test func aRefreshThatFinishesAfterTheKeyChangedIsDiscarded() async {
        let (controller, claude, _, secrets) = make()
        claude.models = [opus]
        await controller.testAndSave(key: dummyKey, for: .anthropic)

        // While the refresh for the old key is in flight, the key is replaced.
        let stale = AIModel(provider: .anthropic, modelID: "old-account-model", name: "Old", maxOutputTokens: nil)
        claude.models = [stale]
        claude.onList = { secrets.items["anthropic-api-key"] = Data("replacement-dummy".utf8) }
        let error = await controller.refreshModels()

        #expect(error == nil)
        #expect(controller.models == [opus])
        #expect(controller.selectedModel == opus)
    }

    @Test func refreshReportsTheFirstFailureAndKeepsTheCachedList() async {
        let (controller, claude, _, _) = make()
        claude.models = [opus]
        await controller.testAndSave(key: dummyKey, for: .anthropic)
        claude.listError = .rateLimited(.anthropic)
        #expect(await controller.refreshModels() == .rateLimited(.anthropic))
        #expect(controller.models == [opus])
    }
}

// MARK: - Sessions

struct ChatSessionStoreTests {
    private let entry = "[6910BBDE-75FC-415C-ABB9-C76644B037B2]-[2026-02-20-08-01-04].md"

    @Test func savesReadableFilesAndReturnsTheNewestChat() throws {
        let root = makeTempDirectory()
        let store = ChatSessionStore(entriesDirectory: root)
        #expect(store.latest(forEntry: entry) == nil)
        #expect(store.entriesWithChats().isEmpty)

        var first = ChatSession(entryFilename: entry, createdAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 1_000))
        first.turns = [ChatTurn(role: .user, text: "one", date: Date(timeIntervalSince1970: 1_000))]
        var second = ChatSession(entryFilename: entry, createdAt: Date(timeIntervalSince1970: 2_000), updatedAt: Date(timeIntervalSince1970: 2_000))
        second.turns = [ChatTurn(role: .assistant, text: "two", date: Date(timeIntervalSince1970: 2_000), model: "Claude Opus 5.5", note: .stopped)]
        try store.save(second)
        try store.save(first)

        #expect(store.latest(forEntry: entry) == second)
        #expect(store.entriesWithChats() == [entry])

        let folder = root.appendingPathComponent("Chats/[6910BBDE-75FC-415C-ABB9-C76644B037B2]-[2026-02-20-08-01-04]")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files.count == 2)
        #expect(files.allSatisfy { $0.hasSuffix(".json") })
        // Nothing is written beside the entries, where the loader would see it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Chats"])
        let text = try String(contentsOf: folder.appendingPathComponent(files[1]), encoding: .utf8)
        #expect(text.contains("\"text\" : \"two\""))

        try store.deleteAll(forEntry: entry)
        #expect(store.latest(forEntry: entry) == nil)
        #expect(store.entriesWithChats().isEmpty)
        try store.deleteAll(forEntry: entry)
    }

    @Test func namesThatCouldLeaveTheChatsFolderAreRefused() {
        let store = ChatSessionStore(entriesDirectory: makeTempDirectory())
        for bad in ["", "../escape.md", "a/b.md", "..md", ".hidden.md", "/etc/passwd"] {
            #expect(store.folder(forEntry: bad) == nil)
            let session = ChatSession(entryFilename: bad, createdAt: Date(), updatedAt: Date())
            #expect(throws: (any Error).self) { try store.save(session) }
        }
        #expect(store.folder(forEntry: entry) != nil)
    }
}

// MARK: - Chat flow

@MainActor
struct ChatViewModelTests {
    private let entry = "[6910BBDE-75FC-415C-ABB9-C76644B037B2]-[2026-02-20-08-01-04].md"

    private struct Rig {
        let chat: ChatViewModel
        let controller: AIController
        let claude: FakeClient
        let openAI: FakeClient
        let store: ChatSessionStore
    }

    private func make(withOpenAI: Bool = false) async -> Rig {
        let claude = FakeClient(provider: .anthropic)
        claude.models = [opus]
        let openAI = FakeClient(provider: .openAI)
        openAI.models = [gpt]
        let controller = AIController(
            keyStore: AIKeyStore(secrets: MemorySecrets(), environment: [:]),
            clients: [claude, openAI],
            defaults: makeDefaults()
        )
        await controller.testAndSave(key: dummyKey, for: .anthropic)
        if withOpenAI { await controller.testAndSave(key: dummyKey, for: .openAI) }
        let store = ChatSessionStore(entriesDirectory: makeTempDirectory())
        // A clock that ticks one whole second per reading, so saved dates read back equal.
        var tick = 0.0
        let clock: () -> Date = {
            tick += 1
            return Date(timeIntervalSince1970: 1_800_000_000 + tick)
        }
        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: store, now: clock)
        return Rig(chat: chat, controller: controller, claude: claude, openAI: openAI, store: store)
    }

    private func open(_ rig: Rig, entryText: String = "my journal entry") {
        rig.chat.open(prompt: { "prompt for \($0.label)" }, entryText: { entryText })
    }

    @Test func openingANewChatAsksForThoughtsAndSavesTheReply() async throws {
        let rig = await make()
        rig.claude.steps = [.events([.text("hey, "), .text("thanks"), .finished(.complete)])]
        open(rig)
        #expect(rig.chat.isResponding)
        await rig.chat.waitForReply()

        let request = try #require(rig.claude.requests.first)
        #expect(request.model == opus)
        #expect(request.system.hasPrefix("prompt for Claude\n\nmy journal entry"))
        #expect(request.system.contains(ChatViewModel.followUpGuidance))
        #expect(request.messages == [AIChatMessage(role: .user, text: ChatViewModel.kickoffText)])

        #expect(!rig.chat.isResponding)
        #expect(rig.chat.failure == nil)
        // The opener is kept for the provider but not drawn.
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["hey, thanks"])
        #expect(rig.chat.session?.visibleTurns.first?.model == "Claude Opus 5.5")
        #expect(rig.store.latest(forEntry: entry) == rig.chat.session)
        #expect(rig.store.entriesWithChats() == [entry])
    }

    @Test func followUpsSendTheWholeConversationAndReopeningSendsNothing() async throws {
        let rig = await make()
        rig.claude.steps = [.events([.text("first"), .finished(.complete)]), .events([.text("second"), .finished(.complete)])]
        open(rig)
        await rig.chat.waitForReply()
        rig.chat.send("  why?  ")
        await rig.chat.waitForReply()

        #expect(rig.claude.requests.count == 2)
        #expect(rig.claude.requests[1].messages == [
            AIChatMessage(role: .user, text: ChatViewModel.kickoffText),
            AIChatMessage(role: .assistant, text: "first"),
            AIChatMessage(role: .user, text: "why?"),
        ])
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["first", "why?", "second"])

        // Coming back to the entry shows the saved chat without another request.
        let reopened = ChatViewModel(entryFilename: entry, controller: rig.controller, store: rig.store)
        reopened.open(prompt: { _ in "p" }, entryText: { "e" })
        #expect(!reopened.isResponding)
        #expect(reopened.session?.visibleTurns.map(\.text) == ["first", "why?", "second"])
        #expect(rig.claude.requests.count == 2)

        rig.chat.send("   ")
        #expect(rig.claude.requests.count == 2)
    }

    @Test func aFailureBeforeAnyTextOffersRetryAndTheOtherProvider() async {
        let rig = await make(withOpenAI: true)
        rig.claude.steps = [.failing(after: [], .overloaded(.anthropic))]
        open(rig)
        await rig.chat.waitForReply()

        #expect(rig.chat.failure == ChatViewModel.Failure(message: AIError.overloaded(.anthropic).userMessage, canRetry: true, alternate: gpt))
        #expect(rig.chat.session?.visibleTurns.isEmpty == true)
        #expect(rig.store.latest(forEntry: entry) == nil)

        rig.openAI.steps = [.events([.text("from the other one"), .finished(.complete)])]
        rig.chat.retry(using: gpt)
        await rig.chat.waitForReply()
        #expect(rig.openAI.requests.first?.system.hasPrefix("prompt for OpenAI") == true)
        #expect(rig.chat.failure == nil)
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["from the other one"])
        #expect(rig.chat.session?.visibleTurns.first?.model == "gpt-test")
    }

    @Test func aFailureMidReplyKeepsThePartialAndRetryStartsFresh() async {
        let rig = await make(withOpenAI: true)
        rig.claude.steps = [.failing(after: [.text("half a thou")], .network)]
        open(rig)
        await rig.chat.waitForReply()

        let partial = rig.chat.session?.visibleTurns.first
        #expect(partial?.text == "half a thou")
        #expect(partial?.note == .cutOff)
        #expect(rig.chat.failure?.canRetry == true)
        // Never switch provider once part of a reply is on screen.
        #expect(rig.chat.failure?.alternate == nil)

        rig.claude.steps = [.events([.text("a whole thought"), .finished(.complete)])]
        rig.chat.retry()
        await rig.chat.waitForReply()
        #expect(rig.claude.requests.last?.messages == [AIChatMessage(role: .user, text: ChatViewModel.kickoffText)])
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["a whole thought"])
        #expect(rig.store.latest(forEntry: entry)?.visibleTurns.map(\.text) == ["a whole thought"])
    }

    @Test func stoppingKeepsWhatArrived() async throws {
        let rig = await make()
        rig.claude.steps = [.hanging(after: [.text("so far")])]
        open(rig)
        for _ in 0..<200 where rig.chat.streamingText.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(rig.chat.streamingText == "so far")

        rig.chat.stop()
        #expect(!rig.chat.isResponding)
        #expect(rig.chat.streamingText.isEmpty)
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["so far"])
        #expect(rig.chat.session?.visibleTurns.first?.note == .stopped)
        #expect(rig.chat.failure == nil)
    }

    @Test func refusalsAndLengthLimitsAreMarked() async {
        let rig = await make()
        rig.claude.steps = [.events([.finished(.refused(nil))]), .events([.text("long"), .finished(.truncated)])]
        open(rig)
        await rig.chat.waitForReply()
        #expect(rig.chat.failure == ChatViewModel.Failure(message: "Claude declined to answer this.", canRetry: false, alternate: nil))
        #expect(rig.chat.session?.visibleTurns.isEmpty == true)

        rig.chat.send("something else")
        await rig.chat.waitForReply()
        #expect(rig.chat.session?.visibleTurns.last?.note == .lengthLimit)
    }

    @Test func newChatKeepsTheOldOneOnDisk() async throws {
        let rig = await make()
        rig.claude.steps = [.events([.text("old"), .finished(.complete)]), .events([.text("new"), .finished(.complete)])]
        open(rig)
        await rig.chat.waitForReply()
        let oldID = try #require(rig.chat.session?.id)

        rig.chat.newChat()
        await rig.chat.waitForReply()
        #expect(rig.chat.session?.id != oldID)
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["new"])
        let folder = try #require(rig.store.folder(forEntry: entry))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        #expect(rig.store.latest(forEntry: entry)?.id == rig.chat.session?.id)
    }

    @Test func windowsOnTheSameEntryShareOneChat() async {
        let rig = await make()
        let registry = ChatRegistry(controller: rig.controller, store: rig.store)
        let windowA = registry.chat(forEntry: entry)
        let windowB = registry.chat(forEntry: entry)
        #expect(windowA === windowB)
        #expect(registry.chat(forEntry: "[other]-[2026-01-01-00-00-00].md") !== windowA)

        rig.claude.steps = [.events([.text("first"), .finished(.complete)]), .events([.text("second"), .finished(.complete)])]
        windowA.open(prompt: { _ in "p" }, entryText: { "e" })
        await windowA.waitForReply()
        // The second window joins the same conversation: no second opener is
        // sent, and what it sends is added to the one saved chat.
        windowB.open(prompt: { _ in "p" }, entryText: { "e" })
        #expect(rig.claude.requests.count == 1)
        windowB.send("from the other window")
        await windowB.waitForReply()
        #expect(rig.store.latest(forEntry: entry)?.visibleTurns.map(\.text) == ["first", "from the other window", "second"])
        #expect(registry.entriesWithChats == [entry])
    }

    @Test func deletingAnEntryEndsItsChatEvenMidReply() async throws {
        let rig = await make()
        let registry = ChatRegistry(controller: rig.controller, store: rig.store)
        let chat = registry.chat(forEntry: entry)
        rig.claude.steps = [.events([.text("saved"), .finished(.complete)]), .hanging(after: [.text("still writing")])]
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()
        chat.send("go on")
        for _ in 0..<200 where chat.streamingText.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let folder = try #require(rig.store.folder(forEntry: entry))
        #expect(FileManager.default.fileExists(atPath: folder.path))

        // Another window deletes the entry while this reply is in flight.
        #expect(registry.deleteChats(forEntry: entry))
        #expect(registry.entriesWithChats.isEmpty)
        #expect(chat.session == nil)
        #expect(!chat.isResponding)

        // Nothing the old chat does afterwards can put the files back.
        chat.stop()
        chat.send("hello?")
        chat.retry()
        chat.newChat()
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(rig.claude.requests.count == 2)

        // Opening chat on that filename again starts clean.
        #expect(registry.chat(forEntry: entry) !== chat)
    }

    @Test func theOtherProviderIsOfferedEvenIfItsModelsWereNeverListed() async {
        // Claude was set up in Settings. OpenAI only has a key in the
        // environment, so its models have never been fetched.
        let claude = FakeClient(provider: .anthropic)
        claude.models = [opus]
        let openAI = FakeClient(provider: .openAI)
        openAI.models = [gpt]
        let controller = AIController(
            keyStore: AIKeyStore(secrets: MemorySecrets(), environment: ["OPENAI_API_KEY": dummyKey]),
            clients: [claude, openAI],
            defaults: makeDefaults()
        )
        await controller.testAndSave(key: dummyKey, for: .anthropic)
        #expect(controller.models == [opus])

        claude.steps = [.failing(after: [], .overloaded(.anthropic))]
        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: ChatSessionStore(entriesDirectory: makeTempDirectory()))
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()
        #expect(chat.failure?.alternate == gpt)
    }

    @Test func retryNoticesThatTheKeychainWasUnlocked() async {
        let secrets = MemorySecrets()
        secrets.items["anthropic-api-key"] = Data(dummyKey.utf8)
        secrets.failReads = true
        let claude = FakeClient(provider: .anthropic)
        claude.models = [opus]
        claude.steps = [.events([.text("hello"), .finished(.complete)])]
        let controller = AIController(
            keyStore: AIKeyStore(secrets: secrets, environment: [:]),
            clients: [claude, FakeClient(provider: .openAI)],
            defaults: makeDefaults()
        )
        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: ChatSessionStore(entriesDirectory: makeTempDirectory()))
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()
        #expect(chat.failure == ChatViewModel.Failure(message: AIError.unreadableKey(.anthropic).userMessage, canRetry: true, alternate: nil))

        // The person unlocks the Keychain and presses "Try again".
        secrets.failReads = false
        chat.retry()
        await chat.waitForReply()
        #expect(chat.failure == nil)
        #expect(controller.source(for: .anthropic) == .saved)
        #expect(chat.session?.visibleTurns.map(\.text) == ["hello"])
    }

    @Test func withoutAModelNothingIsSent() async {
        let rig = await make()
        rig.controller.removeKey(for: .anthropic)
        open(rig)
        await rig.chat.waitForReply()
        #expect(!rig.chat.isResponding)
        #expect(rig.chat.failure == ChatViewModel.Failure(message: "Add an API key in Settings first.", canRetry: false, alternate: nil))
        #expect(rig.claude.requests.isEmpty)
    }

    @Test func aFollowUpAfterACutOffReplyKeepsThatReply() async {
        let rig = await make()
        rig.claude.steps = [.failing(after: [.text("half a thou")], .network), .events([.text("...ght, finished"), .finished(.complete)])]
        open(rig)
        await rig.chat.waitForReply()

        rig.chat.send("continue from there")
        await rig.chat.waitForReply()
        // The partial reply is still context for the follow-up, and still saved.
        #expect(rig.claude.requests.last?.messages == [
            AIChatMessage(role: .user, text: ChatViewModel.kickoffText),
            AIChatMessage(role: .assistant, text: "half a thou"),
            AIChatMessage(role: .user, text: "continue from there"),
        ])
        #expect(rig.store.latest(forEntry: entry)?.visibleTurns.map(\.text) == ["half a thou", "continue from there", "...ght, finished"])
        #expect(rig.chat.failure == nil)
    }

    @Test func retryStaysOnTheProviderThePersonSwitchedTo() async {
        let rig = await make(withOpenAI: true)
        rig.claude.steps = [.failing(after: [], .overloaded(.anthropic))]
        open(rig)
        await rig.chat.waitForReply()
        #expect(rig.chat.modelInUse == opus)

        // "Try with OpenAI" starts a reply that is then cut off.
        rig.openAI.steps = [.failing(after: [.text("partly")], .network), .events([.text("whole"), .finished(.complete)])]
        rig.chat.retry(using: gpt)
        await rig.chat.waitForReply()
        #expect(rig.chat.modelInUse == gpt)
        #expect(rig.chat.failure?.alternate == nil)

        // "Try again" must not move the reply back to Claude on its own.
        rig.chat.retry()
        await rig.chat.waitForReply()
        #expect(rig.claude.requests.count == 1)
        #expect(rig.openAI.requests.count == 2)
        #expect(rig.chat.modelInUse == gpt)
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["whole"])
        #expect(rig.chat.session?.visibleTurns.first?.model == "gpt-test")
    }

    @Test func reopeningAnUnfinishedChatBringsBackTryAgain() async {
        let rig = await make()
        rig.claude.steps = [.failing(after: [.text("half")], .network)]
        open(rig)
        await rig.chat.waitForReply()

        let reopened = ChatViewModel(entryFilename: entry, controller: rig.controller, store: rig.store)
        reopened.open(prompt: { _ in "p" }, entryText: { "e" })
        #expect(reopened.session?.visibleTurns.first?.note == .cutOff)
        #expect(reopened.failure == ChatViewModel.Failure(message: "The reply was cut off.", canRetry: true, alternate: nil))

        rig.claude.steps = [.events([.text("whole"), .finished(.complete)])]
        reopened.retry()
        await reopened.waitForReply()
        #expect(reopened.session?.visibleTurns.map(\.text) == ["whole"])
        #expect(reopened.failure == nil)

        // A question that never got an answer also keeps its retry.
        rig.claude.steps = [.failing(after: [], .overloaded(.anthropic))]
        reopened.send("and then?")
        await reopened.waitForReply()
        let again = ChatViewModel(entryFilename: entry, controller: rig.controller, store: rig.store)
        again.open(prompt: { _ in "p" }, entryText: { "e" })
        #expect(again.failure == ChatViewModel.Failure(message: "This message has no reply yet.", canRetry: true, alternate: nil))
    }

    @Test func aFailedSaveIsShownKeptInMemoryAndRetried() async throws {
        let rig = await make()
        // A plain file where the Chats folder should be makes every write fail.
        try Data().write(to: rig.store.directory)
        rig.claude.steps = [.events([.text("first"), .finished(.complete)]), .events([.text("second"), .finished(.complete)])]
        open(rig)
        await rig.chat.waitForReply()

        #expect(rig.chat.hasUnsavedChanges)
        #expect(rig.store.latest(forEntry: entry) == nil)

        // Reopening the panel keeps the unsaved chat instead of starting over.
        open(rig)
        #expect(!rig.chat.isResponding)
        #expect(rig.claude.requests.count == 1)
        #expect(rig.chat.session?.visibleTurns.map(\.text) == ["first"])

        // Once the disk works again, the next change saves everything.
        try FileManager.default.removeItem(at: rig.store.directory)
        rig.chat.send("more")
        await rig.chat.waitForReply()
        #expect(!rig.chat.hasUnsavedChanges)
        #expect(rig.store.entriesWithChats() == [entry])
        #expect(rig.store.latest(forEntry: entry)?.visibleTurns.map(\.text) == ["first", "more", "second"])
    }

    @Test func aFailedModelListShowsTheRealErrorWithRetry() async {
        let claude = FakeClient(provider: .anthropic)
        claude.listError = .network
        let controller = AIController(
            keyStore: AIKeyStore(secrets: MemorySecrets(), environment: ["ANTHROPIC_API_KEY": dummyKey]),
            clients: [claude, FakeClient(provider: .openAI)],
            defaults: makeDefaults()
        )
        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: ChatSessionStore(entriesDirectory: makeTempDirectory()))
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()
        #expect(chat.failure == ChatViewModel.Failure(message: AIError.network.userMessage, canRetry: true, alternate: nil))

        claude.listError = nil
        claude.models = [opus]
        claude.steps = [.events([.text("hello"), .finished(.complete)])]
        chat.retry()
        await chat.waitForReply()
        #expect(chat.failure == nil)
        #expect(chat.session?.visibleTurns.map(\.text) == ["hello"])
    }

    @Test func anUnreadableKeyStopsTheReplyWithoutUsingAnotherKey() async {
        let secrets = MemorySecrets()
        let claude = FakeClient(provider: .anthropic)
        claude.models = [opus]
        let controller = AIController(
            keyStore: AIKeyStore(secrets: secrets, environment: ["ANTHROPIC_API_KEY": "env-key"]),
            clients: [claude, FakeClient(provider: .openAI)],
            defaults: makeDefaults()
        )
        await controller.testAndSave(key: dummyKey, for: .anthropic)
        secrets.failReads = true

        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: ChatSessionStore(entriesDirectory: makeTempDirectory()))
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()
        #expect(claude.requests.isEmpty)
        #expect(chat.failure == ChatViewModel.Failure(message: AIError.unreadableKey(.anthropic).userMessage, canRetry: true, alternate: nil))
    }

    @Test func aKeyWithNoModelListYetFetchesOneBeforeTheFirstReply() async {
        // A key that only exists in the environment was never tested in Settings.
        let claude = FakeClient(provider: .anthropic)
        claude.models = [opus]
        claude.steps = [.events([.text("hello"), .finished(.complete)])]
        let controller = AIController(
            keyStore: AIKeyStore(secrets: MemorySecrets(), environment: ["ANTHROPIC_API_KEY": dummyKey]),
            clients: [claude, FakeClient(provider: .openAI)],
            defaults: makeDefaults()
        )
        #expect(controller.selectedModel == nil)
        #expect(controller.needsModelRefresh)
        let chat = ChatViewModel(entryFilename: entry, controller: controller, store: ChatSessionStore(entriesDirectory: makeTempDirectory()))
        chat.open(prompt: { _ in "p" }, entryText: { "e" })
        await chat.waitForReply()

        #expect(claude.keysSeen == [dummyKey])
        #expect(controller.selectedModel == opus)
        #expect(!controller.needsModelRefresh)
        #expect(chat.session?.visibleTurns.map(\.text) == ["hello"])
    }
}
