import Foundation

enum Provider: String, Codable, CaseIterable {
    case chatGPT, gemini, anthropic, openAI, compatible

    var title: String {
        switch self {
        case .chatGPT: return "ChatGPT plan"
        case .openAI: return "OpenAI API"
        case .anthropic: return "Claude API"
        case .gemini: return "Gemini API"
        case .compatible: return "OpenAI compatible"
        }
    }

    var defaultURL: String {
        switch self {
        case .chatGPT: return PlanOAuth.resource
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .compatible: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .chatGPT: return ""
        case .openAI: return "gpt-6.1-terra"
        case .anthropic: return "claude-sonnet-5-5"
        case .gemini: return "gemini-3.5-flash-lite"
        case .compatible: return ""
        }
    }

    var requiresKey: Bool { self != .chatGPT && self != .compatible }
}

struct ModelConfig: Codable, Equatable {
    var provider: Provider
    var baseURL: String
    var model: String
    var accountID: String?
    var displayName: String?
    var vision: Bool
    var label: String {
        if provider == .chatGPT { return displayName.map { "ChatGPT · " + $0 } ?? "ChatGPT plan" }
        return model.isEmpty ? provider.title : model
    }

    init(provider: Provider) {
        self.provider = provider
        baseURL = provider.defaultURL
        model = provider.defaultModel
        vision = true
    }

    var isLoopback: Bool {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URLComponents(string: base, encodingInvalidCharacters: false)?.host else { return false }
        let h = host.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"[]."))
        return h == "localhost" || h == "::1" || h.hasPrefix("127.") || h == "0.0.0.0" || h.hasSuffix(".localhost")
    }

    func checkedEndpoint() throws -> URLComponents {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: base, encodingInvalidCharacters: false),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              (1...65535).contains(url.port ?? 443), url.url != nil else {
            throw ProviderError("Enter a base URL without credentials, query parameters or fragments.")
        }
        guard url.scheme?.lowercased() == "https", !isLoopback, !host.lowercased().hasSuffix(".localhost") else {
            throw ProviderError("Glide requires a remote HTTPS model endpoint.")
        }
        if provider != .compatible && base != provider.defaultURL {
            throw ProviderError("Choose the official provider address or use a compatible provider.")
        }
        return url
    }
}

private struct ProviderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// A redirect could forward the screenshot or a provider-specific authentication
// header to a different endpoint. Require the final base URL in settings.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ModelClient {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)
    private typealias JSON = [String: Any]
    private let config: ModelConfig
    private let key: String
    private let send: Transport

    static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForResource = 120
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        return URLSession(configuration: settings, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(config: ModelConfig, key: String, transport: Transport? = nil) {
        self.config = config
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        send = transport ?? { try await Self.session.data(for: $0) }
    }

    func models() async throws -> [String] {
        let provider = config.provider
        if provider == .chatGPT { return try await PlanAPI(config:config).catalog().map(\.id) }
        let result = try await request("models")
        let field = provider == .gemini ? "models" : "data"
        guard let entries = result[field] as? [JSON] else {
            throw ProviderError("This endpoint cannot list models. Check the base URL or enter a model ID.")
        }
        let names = entries.compactMap { entry -> String? in
            switch provider {
            case .gemini:
                if let methods = entry["supportedGenerationMethods"] as? [String],
                   !methods.contains("generateContent") { return nil }
                return (entry["name"] as? String).map(Self.geminiID)
            default: return entry["id"] as? String
            }
        }
        return Set(names.filter { !$0.isEmpty }).sorted()
    }

    private static func geminiID(_ name: String) -> String {
        name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
    }

    func complete(system: String, prompt: String, jpeg: Data?) async throws -> String {
        try Task.checkCancellation()
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw ProviderError("Enter a model ID in Settings.") }
        let image = config.vision && config.provider != .chatGPT ? jpeg?.base64EncodedString() : nil
        var parts = [JSON]()
        let reply: JSON
        switch config.provider {
        case .chatGPT:
            return try await PlanAPI(config:config).complete(system:system,prompt:prompt,jpeg:jpeg)
        case .openAI:
            if let image { parts.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(image)"]) }
            parts.append(["type": "input_text", "text": prompt])
            let input: [JSON] = [["role": "user", "content": parts]]
            var body: JSON = ["model": model, "instructions": system, "input": input, "store": false]
            if model == Provider.openAI.defaultModel {
                body["reasoning"] = ["effort": "none"]
            }
            reply = try await request("responses", body)
        case .anthropic:
            if let image {
                parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image]])
            }
            parts.append(["type": "text", "text": prompt])
            let messages: [JSON] = [["role": "user", "content": parts]]
            reply = try await request("messages", ["model": model, "system": system, "messages": messages, "max_tokens": 4096])
        case .gemini:
            let id = Self.geminiID(model)
            guard id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
                throw ProviderError("Enter the Gemini model ID without a URL.")
            }
            if let image { parts.append(["inlineData": ["mimeType": "image/jpeg", "data": image]]) }
            parts.append(["text": prompt])
            let contents: [JSON] = [["role": "user", "parts": parts]]
            reply = try await request("models/\(id):generateContent",
                                      ["systemInstruction": ["parts": [["text": system]]], "contents": contents, "generationConfig":["responseMimeType":"application/json"]])
        case .compatible:
            var user: JSON = ["role": "user", "content": prompt]
            if let image {
                parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(image)"]])
                parts.append(["type": "text", "text": prompt])
                user["content"] = parts
            }
            let messages: [JSON] = [["role": "system", "content": system], user]
            reply = try await request("chat/completions", ["model": model, "messages": messages, "stream": false])
        }
        try Task.checkCancellation()
        return try readText(reply)
    }

    private func readText(_ result: JSON) throws -> String {
        let text: String?
        let incomplete = ProviderError("\(config.provider.title) stopped before completing the reply. Try a shorter request.")
        switch config.provider {
        case .chatGPT:
            throw ProviderError("ChatGPT requires a completed stream.")
        case .openAI:
            if let status = result["status"] as? String, status != "completed" { throw incomplete }
            let messages = (result["output"] as? [JSON] ?? []).filter { $0["type"] as? String == "message" }
            let blocks = messages.flatMap { $0["content"] as? [JSON] ?? [] }
            text = blocks.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
        case .anthropic:
            if let reason = result["stop_reason"] as? String, !["end_turn", "stop_sequence"].contains(reason) { throw incomplete }
            let blocks = result["content"] as? [JSON] ?? []
            text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .gemini:
            let candidate = (result["candidates"] as? [JSON])?.first
            if let reason = candidate?["finishReason"] as? String, reason != "STOP" { throw incomplete }
            let parts = (candidate?["content"] as? JSON)?["parts"] as? [JSON] ?? []
            text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        case .compatible:
            let choice = (result["choices"] as? [JSON])?.first
            if let reason = choice?["finish_reason"] as? String, !["stop", "eos", "end_turn"].contains(reason) {
                throw incomplete
            }
            let content = (choice?["message"] as? JSON)?["content"]
            text = content as? String ?? (content as? [JSON])?.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined()
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            throw ProviderError("\(config.provider.title) returned no text. Check the model and its input support.")
        }
        return trimmed
    }

    private func request(_ path: String, _ body: JSON? = nil) async throws -> JSON {
        try Task.checkCancellation()
        var url = try config.checkedEndpoint()
        let provider = config.provider
        if provider.requiresKey && key.isEmpty { throw ProviderError("Enter a \(provider.title) API key in Settings.") }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ProviderError("Check the API key for spaces or invalid characters.")
        }
        while url.percentEncodedPath.hasSuffix("/") { url.percentEncodedPath.removeLast() }
        url.percentEncodedPath += "/" + path
        if body == nil {
            if provider == .gemini { url.query = "pageSize=1000" }
            if provider == .anthropic { url.query = "limit=100" }
        }
        guard let target = url.url else { throw ProviderError("Check the provider base URL.") }
        var request = URLRequest(url: target, timeoutInterval: body == nil ? 15 : 90)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        }
        switch provider {
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        default:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if (error as? URLError)?.code == .timedOut {
                throw ProviderError("\(provider.title) took too long to reply. Try a faster model or check the connection.")
            }
            let hint = "Check your connection and the base URL."
            throw ProviderError("Couldn’t connect to \(provider.title). \(hint)")
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ProviderError("Expected an HTTP response.") }
        // Never display a server error body. It can echo credentials or screen contents.
        let status = http.statusCode
        let parsed = try? JSONSerialization.jsonObject(with: data) as? JSON
        if !(200...299).contains(status) || (parsed?["error"] != nil && !(parsed?["error"] is NSNull)) {
            let reason: String
            switch status {
            case 300...399: reason = "Redirect blocked. Enter the final base URL."
            case 401, 403: reason = "Check your API key and model access."
            case 404: reason = "Check the base URL and model ID."
            case 413: reason = "The request was too large. Try a shorter task or a model with a larger context."
            case 429: reason = "Rate or usage limit reached. Check your quota and retry later."
            case 500...599: reason = "The server failed to process the request. Check its status and model availability."
            default: reason = "Check the model ID, endpoint and image support."
            }
            throw ProviderError("\(provider.title) (\(status)) · \(reason)")
        }
        guard let parsed else { throw ProviderError("\(provider.title) returned invalid JSON. Check the base URL.") }
        return parsed
    }
}
