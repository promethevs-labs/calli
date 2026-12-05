import Foundation

/// The small surface of the Keychain the key store needs, so tests can swap it.
protocol AISecretStore {
    func get(account: String) throws -> Data?
    func set(_ data: Data, account: String) throws
    func delete(account: String) throws
}

extension KeychainStore: AISecretStore {}

/// Holds provider API keys. Callers outside the AI clients only ever learn
/// where a key comes from, never its value, and nothing here logs.
struct AIKeyStore {
    let secrets: AISecretStore
    let environment: [String: String]

    init(secrets: AISecretStore, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.secrets = secrets
        self.environment = environment
    }

    /// A saved key wins. The environment is used only when nothing is saved.
    func source(for provider: AIProvider) -> AIKeySource {
        if savedKey(for: provider) != nil { return .saved }
        if environmentKey(for: provider) != nil { return .environment }
        return .none
    }

    /// For the AI clients only. Do not pass the result to views or logs.
    func key(for provider: AIProvider) -> String? {
        savedKey(for: provider) ?? environmentKey(for: provider)
    }

    func save(_ key: String, for provider: AIProvider) throws {
        try secrets.set(Data(Self.normalized(key).utf8), account: provider.keychainAccount)
    }

    func remove(for provider: AIProvider) throws {
        try secrets.delete(account: provider.keychainAccount)
    }

    /// Pasted keys often carry a trailing newline or spaces.
    static func normalized(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func savedKey(for provider: AIProvider) -> String? {
        guard let data = try? secrets.get(account: provider.keychainAccount),
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    private func environmentKey(for provider: AIProvider) -> String? {
        guard let key = environment[provider.environmentVariable].map(Self.normalized), !key.isEmpty else {
            return nil
        }
        return key
    }
}
