import Foundation

/// HTTP as the AI clients see it. Tests inject an in-memory version.
protocol AITransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Returns the response head and the body as text lines as they arrive.
    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse)
}

/// Construct only at the application boundary.
final class URLSessionAITransport: NSObject, AITransport, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw AIError.network }
            return (data, response)
        } catch let error as AIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.mapped(error)
        }
    }

    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else { throw AIError.network }
            let stream = AsyncThrowingStream<String, Error> { continuation in
                let task = Task {
                    do {
                        for try await line in bytes.lines {
                            continuation.yield(line)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: Self.mapped(error))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return (stream, response)
        } catch let error as AIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.mapped(error)
        }
    }

    /// Requests carry the API key in a header, so never follow a redirect to
    /// wherever a response points.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    private static func mapped(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return CancellationError()
        }
        return AIError.network
    }
}

/// Server-sent events as both providers send them: one JSON object per
/// `data:` line. `URLSession`'s line sequence drops blank lines, so events
/// are read per data line instead of per blank-line-terminated block.
enum SSE {
    static func payload(fromLine line: String) -> Data? {
        guard line.hasPrefix("data:") else { return nil }
        let value = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value != "[DONE]" else { return nil }
        return Data(value.utf8)
    }

    static func object(fromLine line: String) -> [String: Any]? {
        guard let data = payload(fromLine: line) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
