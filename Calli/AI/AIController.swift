import Foundation

/// Owns API keys, the model list and the chosen model. Views read where a key
/// comes from and whether a test is running; they never receive a key back.
@MainActor
final class AIController: ObservableObject {
    static let selectedModelKey = "aiSelectedModel"
    static let cachedModelsKey = "aiModels"

    @Published private(set) var keySources: [AIProvider: AIKeySource] = [:]
    @Published private(set) var models: [AIModel] = []
    @Published private(set) var selectedModelID: String?
    @Published private(set) var testing: Set<AIProvider> = []
    @Published private(set) var keyErrors: [AIProvider: String] = [:]

    let keyStore: AIKeyStore
    private let clients: [AIProvider: AIChatClient]
    private let defaults: UserDefaults

    init(keyStore: AIKeyStore, clients: [AIChatClient], defaults: UserDefaults = .standard) {
        self.keyStore = keyStore
        self.clients = Dictionary(uniqueKeysWithValues: clients.map { ($0.provider, $0) })
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.cachedModelsKey),
           let cached = try? JSONDecoder().decode([AIModel].self, from: data) {
            models = cached
        }
        selectedModelID = defaults.string(forKey: Self.selectedModelKey)
        refreshKeySources()
        reconcileModels()
    }

    var hasAnyKey: Bool {
        AIProvider.allCases.contains { source(for: $0) != .none }
    }

    var selectedModel: AIModel? {
        models.first { $0.id == selectedModelID }
    }

    func source(for provider: AIProvider) -> AIKeySource {
        keySources[provider] ?? .none
    }

    func client(for provider: AIProvider) -> AIChatClient? {
        clients[provider]
    }

    func models(for provider: AIProvider) -> [AIModel] {
        models.filter { $0.provider == provider }
    }

    func selectModel(_ model: AIModel) {
        selectedModelID = model.id
        defaults.set(model.id, forKey: Self.selectedModelKey)
    }

    /// A model from another provider that has a key, for "try with" after a failure.
    func alternateModel(to provider: AIProvider) -> AIModel? {
        AIProvider.allCases
            .filter { $0 != provider }
            .compactMap { Self.defaultModel(in: models(for: $0)) }
            .first
    }

    /// Tests the key with one model-list call and saves it only if that works,
    /// so replacing a key never breaks a working setup.
    @discardableResult
    func testAndSave(key: String, for provider: AIProvider) async -> Bool {
        let key = AIKeyStore.normalized(key)
        guard !key.isEmpty else {
            keyErrors[provider] = "Paste a key first."
            return false
        }
        guard let client = clients[provider] else { return false }
        keyErrors[provider] = nil
        testing.insert(provider)
        defer { testing.remove(provider) }
        do {
            let listed = try await client.listModels(apiKey: key)
            do {
                try keyStore.save(key, for: provider)
            } catch {
                keyErrors[provider] = "Couldn't save the key to your Keychain."
                return false
            }
            replaceModels(listed, for: provider)
            refreshKeySources()
            reconcileModels()
            return true
        } catch let error as AIError {
            keyErrors[provider] = error.userMessage
            return false
        } catch {
            keyErrors[provider] = AIError.network.userMessage
            return false
        }
    }

    func removeKey(for provider: AIProvider) {
        do {
            try keyStore.remove(for: provider)
            keyErrors[provider] = nil
        } catch {
            keyErrors[provider] = "Couldn't remove the key from your Keychain."
        }
        refreshKeySources()
        reconcileModels()
    }

    func clearError(for provider: AIProvider) {
        keyErrors[provider] = nil
    }

    /// True when a provider has a usable key but no listed models yet, for
    /// example a key from the environment that Settings has never tested.
    var needsModelRefresh: Bool {
        AIProvider.allCases.contains { source(for: $0).isUsable && models(for: $0).isEmpty }
    }

    /// Refreshes the list for every provider that has a key. Failures keep the
    /// cached list; the first one is returned so a caller can show it.
    @discardableResult
    func refreshModels() async -> AIError? {
        refreshKeySources()
        var firstError: AIError?
        for provider in AIProvider.allCases {
            guard let key = keyStore.key(for: provider), let client = clients[provider] else { continue }
            do {
                let listed = try await client.listModels(apiKey: key)
                // The key may have been replaced or removed while this call was
                // in flight. Its answer then describes the wrong account.
                guard keyStore.key(for: provider) == key else { continue }
                replaceModels(listed, for: provider)
            } catch let error as AIError {
                firstError = firstError ?? error
            } catch {
                firstError = firstError ?? .network
            }
        }
        reconcileModels()
        return firstError
    }

    /// Claude defaults to Opus 5.5 when the account lists it. OpenAI's list is
    /// already newest first.
    static func defaultModel(in models: [AIModel]) -> AIModel? {
        models.first { $0.provider == .anthropic && $0.modelID == AnthropicClient.defaultModelID } ?? models.first
    }

    /// Re-reads where each provider's key comes from.
    func reloadKeySources() {
        let fresh = Dictionary(uniqueKeysWithValues: AIProvider.allCases.map { ($0, keyStore.source(for: $0)) })
        if fresh != keySources {
            keySources = fresh
        }
    }

    private func refreshKeySources() {
        reloadKeySources()
    }

    private func replaceModels(_ listed: [AIModel], for provider: AIProvider) {
        models = AIProvider.allCases.flatMap { $0 == provider ? listed : models(for: $0) }
    }

    /// Drops models whose provider has no key and keeps the selection valid.
    private func reconcileModels() {
        models = models.filter { source(for: $0.provider) != .none }
        if let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: Self.cachedModelsKey)
        }
        if selectedModel == nil {
            let fallback = AIProvider.allCases.compactMap { Self.defaultModel(in: models(for: $0)) }.first
            selectedModelID = fallback?.id
            defaults.set(fallback?.id, forKey: Self.selectedModelKey)
        }
    }
}

extension AIController {
    /// The app's real controller: Keychain, URLSession and the two providers.
    static func live() -> AIController {
        let transport = URLSessionAITransport()
        var anthropic = AnthropicClient(transport: transport)
        var openAI = OpenAIClient(transport: transport)
        var keyStore = AIKeyStore(secrets: KeychainStore())
        #if DEBUG
        // Debug builds can point both providers at a fake server on this Mac
        // for UI checks. Only then, `-aiDebugFakeKeys YES` swaps the Keychain
        // for an in-memory store holding a fixed made-up key, so no real key
        // is ever read or sent during such a run.
        if let anthropicURL = localOverride(forKey: "aiBaseURLAnthropic"),
           let openAIURL = localOverride(forKey: "aiBaseURLOpenAI") {
            anthropic.baseURL = anthropicURL
            openAI.baseURL = openAIURL
            if UserDefaults.standard.bool(forKey: "aiDebugFakeKeys") {
                keyStore = AIKeyStore(secrets: DebugMemorySecrets(), environment: [:])
            }
        }
        #endif
        return AIController(keyStore: keyStore, clients: [anthropic, openAI])
    }

    #if DEBUG
    private static func localOverride(forKey key: String) -> URL? {
        guard let value = UserDefaults.standard.string(forKey: key),
              let url = URL(string: value),
              let host = url.host,
              ["127.0.0.1", "localhost"].contains(host) else {
            return nil
        }
        return url
    }
    #endif
}

#if DEBUG
/// Stands in for the Keychain during UI checks against a local fake server.
private final class DebugMemorySecrets: AISecretStore {
    static let fakeKey = "calli-fake-key"
    private var items: [String: Data] = Dictionary(
        uniqueKeysWithValues: AIProvider.allCases.map { ($0.keychainAccount, Data(fakeKey.utf8)) }
    )

    func get(account: String) throws -> Data? { items[account] }
    func set(_ data: Data, account: String) throws { items[account] = data }
    func delete(account: String) throws { items[account] = nil }
}
#endif
