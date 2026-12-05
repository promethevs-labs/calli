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
    /// One read of a provider's key, keeping "nothing saved" apart from "the
    /// Keychain could not be read".
    private enum Lookup {
        case saved(String)
        case environment(String)
        case none
        case unreadable
    }

    let secrets: AISecretStore
    let environment: [String: String]

    init(secrets: AISecretStore, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.secrets = secrets
        self.environment = environment
    }

    /// A saved key wins. The environment is used only when nothing is saved.
    /// A Keychain that cannot be read is reported as such and never falls back
    /// to the environment, which could be a different account.
    func source(for provider: AIProvider) -> AIKeySource {
        switch lookup(for: provider) {
        case .saved: return .saved
        case .environment: return .environment
        case .none: return .none
        case .unreadable: return .unreadable
        }
    }

    /// For the AI clients only. Do not pass the result to views or logs.
    func key(for provider: AIProvider) -> String? {
        switch lookup(for: provider) {
        case .saved(let key), .environment(let key): return key
        case .none, .unreadable: return nil
        }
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

    private func lookup(for provider: AIProvider) -> Lookup {
        do {
            if let data = try secrets.get(account: provider.keychainAccount) {
                guard let key = String(data: data, encoding: .utf8), !key.isEmpty else {
                    return .unreadable
                }
                return .saved(key)
            }
        } catch {
            return .unreadable
        }
        if let key = environment[provider.environmentVariable].map(Self.normalized), !key.isEmpty {
            return .environment(key)
        }
        return .none
    }
}
