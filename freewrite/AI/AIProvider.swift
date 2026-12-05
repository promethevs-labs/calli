import Foundation

/// The services the in-app chat can talk to.
enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case anthropic
    case openAI = "openai"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .anthropic: return "Claude"
        case .openAI: return "OpenAI"
        }
    }

    /// Account name under the `com.calli.secrets` Keychain service.
    var keychainAccount: String {
        switch self {
        case .anthropic: return "anthropic-api-key"
        case .openAI: return "openai-api-key"
        }
    }

    var environmentVariable: String {
        switch self {
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .openAI: return "OPENAI_API_KEY"
        }
    }

    var defaultBaseURL: URL {
        switch self {
        case .anthropic: return URL(string: "https://api.anthropic.com")!
        case .openAI: return URL(string: "https://api.openai.com")!
        }
    }
}

/// One model a person can pick, as listed by its provider.
struct AIModel: Codable, Hashable, Identifiable {
    let provider: AIProvider
    let modelID: String
    let name: String
    /// The provider's output cap, when it reports one.
    let maxOutputTokens: Int?

    /// Stable across launches; saved as the chosen model.
    var id: String { "\(provider.rawValue):\(modelID)" }
}

/// Where a provider's key comes from. The key itself never leaves `AIKeyStore`.
enum AIKeySource: Equatable {
    case saved
    case environment
    case none
    /// Something is saved but the Keychain would not hand it over.
    case unreadable

    /// A key that can actually be used for a request.
    var isUsable: Bool { self == .saved || self == .environment }
}

struct AIChatMessage: Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    let role: Role
    let text: String
}

struct AIChatRequest: Equatable {
    let model: AIModel
    let system: String
    let messages: [AIChatMessage]
}

enum AIFinishReason: Equatable {
    case complete
    /// The reply hit the provider's length limit.
    case truncated
    /// The provider declined to answer.
    case refused(String?)
}

enum AIStreamEvent: Equatable {
    case text(String)
    case finished(AIFinishReason)
}

/// Failures shown to the person. Messages never contain a key.
enum AIError: Error, Equatable {
    case missingKey(AIProvider)
    case unreadableKey(AIProvider)
    case invalidKey(AIProvider)
    case rateLimited(AIProvider)
    case overloaded(AIProvider)
    case network
    case api(provider: AIProvider, status: Int, message: String)
    case invalidResponse(AIProvider)

    /// Worth trying again unchanged.
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .overloaded, .network: return true
        case .api(_, let status, _): return status >= 500
        case .missingKey, .unreadableKey, .invalidKey, .invalidResponse: return false
        }
    }

    var userMessage: String {
        switch self {
        case .missingKey(let provider):
            return "Add a \(provider.label) API key in Settings first."
        case .unreadableKey(let provider):
            return "Couldn't read your saved \(provider.label) key from the Keychain. Unlock it, or replace the key in Settings."
        case .invalidKey(let provider):
            return "\(provider.label) didn't accept that key. Check it and try again."
        case .rateLimited(let provider):
            return "\(provider.label) is rate limiting this key. Wait a moment and try again."
        case .overloaded(let provider):
            return "\(provider.label) is overloaded right now. Try again in a moment."
        case .network:
            return "Couldn't reach the network. Check your connection and try again."
        case .api(let provider, let status, let message):
            return message.isEmpty ? "\(provider.label) returned an error (\(status))." : message
        case .invalidResponse(let provider):
            return "\(provider.label) sent a reply Calli couldn't read."
        }
    }

    /// Builds the error for a non-2xx response. Authentication failures get a
    /// fixed message because providers echo part of the key in theirs.
    static func from(status: Int, body: Data, provider: AIProvider, apiKey: String) -> AIError {
        switch status {
        case 401, 403: return .invalidKey(provider)
        case 429: return .rateLimited(provider)
        case 529: return .overloaded(provider)
        default:
            return .api(provider: provider, status: status, message: errorMessage(in: body, apiKey: apiKey))
        }
    }

    /// Both providers wrap failures as `{"error": {"message": "..."}}`.
    static func errorMessage(in body: Data, apiKey: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let message = error["message"] as? String else {
            return ""
        }
        return scrub(message, apiKey: apiKey)
    }

    static func scrub(_ message: String, apiKey: String) -> String {
        guard !apiKey.isEmpty else { return message }
        return message.replacingOccurrences(of: apiKey, with: "[key removed]")
    }
}
