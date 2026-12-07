import Foundation

protocol AIChatClient {
    var provider: AIProvider { get }
    /// One cheap call that both proves a key works and fills the model picker.
    func listModels(apiKey: String) async throws -> [AIModel]
    func streamReply(_ request: AIChatRequest, apiKey: String) -> AsyncThrowingStream<AIStreamEvent, Error>
}

extension AIChatClient {
    /// Shared plumbing: open the stream, turn a non-2xx response into an
    /// `AIError`, and hand each event object to the provider's reader.
    func events(
        for urlRequest: URLRequest,
        transport: AITransport,
        apiKey: String,
        read: @escaping (_ event: [String: Any], _ state: inout StreamState) throws -> [AIStreamEvent]
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let provider = self.provider
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (lines, response) = try await transport.lines(for: urlRequest)
                    guard (200..<300).contains(response.statusCode) else {
                        var body = ""
                        for try await line in lines { body += line }
                        throw AIError.from(status: response.statusCode, body: Data(body.utf8), provider: provider, apiKey: apiKey)
                    }
                    var state = StreamState()
                    for try await line in lines {
                        guard let event = SSE.object(fromLine: line) else { continue }
                        for output in try read(event, &state) {
                            continuation.yield(output)
                            if case .finished = output { state.didFinish = true }
                        }
                        if state.didFinish { break }
                    }
                    if !state.didFinish {
                        // The connection closed without the provider's closing event.
                        throw AIError.network
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// What a provider's reader remembers between events of one reply.
struct StreamState {
    var stopReason: String?
    var refusal = ""
    var didFinish = false
}

// MARK: - Claude

struct AnthropicClient: AIChatClient {
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let defaultModelID = "claude-opus-5-5"
    /// Models that accept the `fallbacks` parameter, which lets Anthropic
    /// re-run a request its safety classifiers declined on another Claude model.
    static let fallbackModelIDs: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]
    /// Room for thinking plus a long reply; streaming avoids timeouts.
    static let preferredMaxTokens = 64_000

    let provider = AIProvider.anthropic
    let transport: AITransport
    var baseURL = AIProvider.anthropic.defaultBaseURL

    func listModels(apiKey: String) async throws -> [AIModel] {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/models"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        var request = URLRequest(url: components.url!)
        applyHeaders(to: &request, apiKey: apiKey)
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw AIError.from(status: response.statusCode, body: data, provider: provider, apiKey: apiKey)
        }
        return try Self.models(from: data)
    }

    static func models(from data: Data) throws -> [AIModel] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else {
            throw AIError.invalidResponse(.anthropic)
        }
        return rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return AIModel(
                provider: .anthropic,
                modelID: id,
                name: (row["display_name"] as? String) ?? id,
                maxOutputTokens: row["max_tokens"] as? Int
            )
        }
    }

    func urlRequest(for chat: AIChatRequest, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        applyHeaders(to: &request, apiKey: apiKey)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "model": chat.model.modelID,
            "max_tokens": min(Self.preferredMaxTokens, chat.model.maxOutputTokens ?? Self.preferredMaxTokens),
            "stream": true,
            "system": chat.system,
            // The system prompt holds the entry and repeats every turn.
            "cache_control": ["type": "ephemeral"],
            "messages": chat.messages.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        if Self.fallbackModelIDs.contains(chat.model.modelID) {
            request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    func streamReply(_ chat: AIChatRequest, apiKey: String) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let request: URLRequest
        do {
            request = try urlRequest(for: chat, apiKey: apiKey)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: AIError.invalidResponse(.anthropic)) }
        }
        return events(for: request, transport: transport, apiKey: apiKey) { event, state in
            try Self.read(event, state: &state, apiKey: apiKey)
        }
    }

    static func read(_ event: [String: Any], state: inout StreamState, apiKey: String) throws -> [AIStreamEvent] {
        switch event["type"] as? String {
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String, !text.isEmpty else {
                return []
            }
            return [.text(text)]
        case "message_delta":
            let delta = event["delta"] as? [String: Any]
            if let reason = delta?["stop_reason"] as? String {
                state.stopReason = reason
            }
            let details = (delta?["stop_details"] ?? event["stop_details"]) as? [String: Any]
            if let explanation = details?["explanation"] as? String {
                state.refusal = explanation
            }
            return []
        case "message_stop":
            switch state.stopReason {
            case "refusal": return [.finished(.refused(state.refusal.isEmpty ? nil : state.refusal))]
            case "max_tokens", "model_context_window_exceeded": return [.finished(.truncated)]
            default: return [.finished(.complete)]
            }
        case "error":
            let error = event["error"] as? [String: Any]
            let message = AIError.scrub((error?["message"] as? String) ?? "", apiKey: apiKey)
            switch error?["type"] as? String {
            case "overloaded_error": throw AIError.overloaded(.anthropic)
            case "rate_limit_error": throw AIError.rateLimited(.anthropic)
            case "authentication_error", "permission_error": throw AIError.invalidKey(.anthropic)
            default: throw AIError.api(provider: .anthropic, status: 500, message: message)
            }
        default:
            return []
        }
    }

    private func applyHeaders(to request: inout URLRequest, apiKey: String) {
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
    }
}

// MARK: - OpenAI

struct OpenAIClient: AIChatClient {
    /// Model ids containing any of these are not text chat models.
    static let nonChatMarkers = [
        "audio", "realtime", "image", "tts", "transcribe", "whisper", "embedding",
        "moderation", "search", "instruct", "dall-e", "sora", "computer-use",
    ]

    let provider = AIProvider.openAI
    let transport: AITransport
    var baseURL = AIProvider.openAI.defaultBaseURL

    func listModels(apiKey: String) async throws -> [AIModel] {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw AIError.from(status: response.statusCode, body: data, provider: provider, apiKey: apiKey)
        }
        return try Self.models(from: data)
    }

    /// Keeps GPT text models, newest first.
    static func models(from data: Data) throws -> [AIModel] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else {
            throw AIError.invalidResponse(.openAI)
        }
        return rows
            .compactMap { row -> (id: String, created: Double)? in
                guard let id = row["id"] as? String, isChatModel(id) else { return nil }
                return (id, (row["created"] as? NSNumber)?.doubleValue ?? 0)
            }
            .sorted { ($0.created, $0.id) > ($1.created, $1.id) }
            .map { AIModel(provider: .openAI, modelID: $0.id, name: $0.id, maxOutputTokens: nil) }
    }

    static func isChatModel(_ id: String) -> Bool {
        let lowered = id.lowercased()
        guard lowered.hasPrefix("gpt-") || lowered.hasPrefix("chatgpt-") else { return false }
        return !nonChatMarkers.contains { lowered.contains($0) }
    }

    func urlRequest(for chat: AIChatRequest, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/responses"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": chat.model.modelID,
            "instructions": chat.system,
            "input": chat.messages.map { ["role": $0.role.rawValue, "content": $0.text] },
            "stream": true,
            // Journal text should not be kept on OpenAI's side for later retrieval.
            "store": false,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    func streamReply(_ chat: AIChatRequest, apiKey: String) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let request: URLRequest
        do {
            request = try urlRequest(for: chat, apiKey: apiKey)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: AIError.invalidResponse(.openAI)) }
        }
        return events(for: request, transport: transport, apiKey: apiKey) { event, state in
            try Self.read(event, state: &state, apiKey: apiKey)
        }
    }

    static func read(_ event: [String: Any], state: inout StreamState, apiKey: String) throws -> [AIStreamEvent] {
        switch event["type"] as? String {
        case "response.output_text.delta":
            guard let text = event["delta"] as? String, !text.isEmpty else { return [] }
            return [.text(text)]
        case "response.refusal.delta":
            state.refusal += (event["delta"] as? String) ?? ""
            return []
        case "response.completed":
            return [.finished(state.refusal.isEmpty ? .complete : .refused(state.refusal))]
        case "response.incomplete":
            let response = event["response"] as? [String: Any]
            let details = response?["incomplete_details"] as? [String: Any]
            if details?["reason"] as? String == "content_filter" {
                return [.finished(.refused(state.refusal.isEmpty ? nil : state.refusal))]
            }
            return [.finished(.truncated)]
        case "response.failed":
            let response = event["response"] as? [String: Any]
            throw failure(from: response?["error"] as? [String: Any], apiKey: apiKey)
        case "error":
            throw failure(from: (event["error"] as? [String: Any]) ?? event, apiKey: apiKey)
        default:
            return []
        }
    }

    private static func failure(from error: [String: Any]?, apiKey: String) -> AIError {
        let message = AIError.scrub((error?["message"] as? String) ?? "", apiKey: apiKey)
        switch error?["code"] as? String {
        case "rate_limit_exceeded": return .rateLimited(.openAI)
        case "invalid_api_key": return .invalidKey(.openAI)
        default: return .api(provider: .openAI, status: 500, message: message)
        }
    }
}
