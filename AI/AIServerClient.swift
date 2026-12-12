import Foundation

/// Your private AI server (PrivateServer/Chat.php).
struct AIServerAccount: Codable, Equatable {
    var url: URL
    var streaming: Bool = true
    var model: String?
}

struct AIChatMessage: Sendable {
    enum Part: Sendable {
        case text(String)
        case imageJPEG(Data)
    }

    let role: String   // "system" | "user" | "assistant"
    let parts: [Part]

    init(role: String, content: String) {
        self.role = role
        self.parts = [.text(content)]
    }

    init(role: String, parts: [Part]) {
        self.role = role
        self.parts = parts
    }

    /// OpenAI chat format: plain string for text-only, array of parts when images are included.
    var json: [String: Any] {
        if parts.count == 1, case .text(let text) = parts[0] {
            return ["role": role, "content": text]
        }
        let content: [[String: Any]] = parts.map { part in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .imageJPEG(let data):
                return ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + data.base64EncodedString()]]
            }
        }
        return ["role": role, "content": content]
    }
}

enum AIServerError: LocalizedError {
    case invalidURL
    case unauthorized
    case notFound
    case insecureURL
    case unreachable(String)
    case server(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL: "That URL doesn't look right. Example: https://example.com/PrivateServer/Chat.php"
        case .unauthorized: "Wrong token. Check $ACCESS_TOKEN in Chat.php."
        case .notFound: "Chat.php wasn't found at that URL."
        case .insecureURL: "iOS only allows https:// addresses. Use https for your server."
        case .unreachable(let d): "Can't reach your AI server (\(d))."
        case .server(let m): "AI server: \(m)"
        case .badResponse: "The AI server sent a response the app couldn't read."
        }
    }
}

struct AIServerClient: Sendable {
    let url: URL
    let token: String
    let streaming: Bool
    /// Model to ask for (your server must allow it, see Config.php). nil = server default.
    var model: String? = nil
    /// Ask the model to skip "thinking" (cheaper, for background sorting).
    var noThinking = false

    func with(model: String?, noThinking: Bool = false) -> AIServerClient {
        var c = self
        let m = model?.trimmingCharacters(in: .whitespaces) ?? ""
        c.model = m.isEmpty ? nil : m
        c.noThinking = noThinking
        return c
    }

    static func normalizedURL(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), url.host != nil else { return nil }
        return url
    }

    /// GET → checks the token. Returns the server's default model name.
    func ping() async throws -> String? {
        var request = baseRequest()
        request.httpMethod = "GET"
        let (data, response) = try await load(request)
        try check(response, data)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["ok"] as? Bool == true else {
            throw AIServerError.badResponse
        }
        return json["model"] as? String
    }

    /// Waits for the full reply.
    func complete(_ messages: [AIChatMessage]) async throws -> String {
        let (data, response) = try await load(chatRequest(messages, stream: false))
        try check(response, data)
        guard let text = Self.fullContent(data) else { throw AIServerError.badResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Streams text pieces. If streaming is off (or the server doesn't stream), yields the full reply once.
    func stream(_ messages: [AIChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if !streaming {
                        continuation.yield(try await complete(messages))
                        continuation.finish()
                        return
                    }
                    let (bytes, response) = try await bytes(chatRequest(messages, stream: true))
                    let http = response as? HTTPURLResponse
                    let isEventStream = http?.value(forHTTPHeaderField: "Content-Type")?.contains("event-stream") == true

                    if http?.statusCode != 200 || !isEventStream {
                        // Error, or a host that returned the whole reply as plain JSON.
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        try check(response, data)
                        guard let text = Self.fullContent(data) else { throw AIServerError.badResponse }
                        continuation.yield(text)
                        continuation.finish()
                        return
                    }

                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                        if let error = json["error"] as? [String: Any] {
                            throw AIServerError.server(error["message"] as? String ?? "Unknown error")
                        }
                        if let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let piece = delta["content"] as? String, !piece.isEmpty {
                            continuation.yield(piece)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - HTTP

    private func baseRequest() -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: "X-Access-Token") // for hosts that strip Authorization
        return request
    }

    private func chatRequest(_ messages: [AIChatMessage], stream: Bool) throws -> URLRequest {
        var request = baseRequest()
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "messages": messages.map(\.json),
            "stream": stream,
        ]
        if let model { body["model"] = model }
        if noThinking, let model, model.lowercased().contains("qwen") {
            body["enable_thinking"] = false   // Qwen 3.x: no hidden reasoning tokens
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await URLSession.shared.data(for: request) }
        catch { throw Self.map(error) }
    }

    private func bytes(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        do { return try await URLSession.shared.bytes(for: request) }
        catch { throw Self.map(error) }
    }

    private static func map(_ error: Error) -> Error {
        if let e = error as? URLError {
            if e.code == .appTransportSecurityRequiresSecureConnection { return AIServerError.insecureURL }
            if e.code == .cancelled { return CancellationError() }
            return AIServerError.unreachable(e.localizedDescription)
        }
        return error
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw AIServerError.badResponse }
        switch http.statusCode {
        case 200: return
        case 401: throw AIServerError.unauthorized
        case 404: throw AIServerError.notFound
        default:
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = (json?["error"] as? [String: Any])?["message"] as? String
                ?? json?["error"] as? String
                ?? "HTTP \(http.statusCode)"
            throw AIServerError.server(message)
        }
    }

    private static func fullContent(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { return nil }
        return message["content"] as? String
    }
}
