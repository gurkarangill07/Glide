import Foundation

private typealias ProviderJSON = [String: Any]

private func providerResponse(_ url: URL, _ body: String, status: Int = 200) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
}

func providerChecks() async throws {
    let image = Data("synthetic screenshot".utf8)
    let encoded = image.base64EncodedString()
    let secret = "synthetic-test-key"
    for provider in Provider.allCases where provider != .chatGPT {
        var config = ModelConfig(provider: provider)
        if provider == .compatible {
            config.model = "org/model"
            config.baseURL = "https://example.invalid/api/v1/"
        }
        let saved = try JSONEncoder().encode(config)
        let restored = try JSONDecoder().decode(ModelConfig.self, from: saved)
        precondition(restored == config && !String(decoding: saved, as: UTF8.self).contains(secret))
        let model = config.model

        let transport: ModelClient.Transport = { request in
            let url = request.url!
            let header = provider == .anthropic ? "x-api-key" : provider == .gemini ? "x-goog-api-key" : "Authorization"
            precondition(request.value(forHTTPHeaderField: header) == (header == "Authorization" ? "Bearer \(secret)" : secret))
            precondition(!url.absoluteString.contains(secret))
            if provider == .anthropic { precondition(request.value(forHTTPHeaderField: "anthropic-version") != nil) }
            if request.httpMethod == "GET" {
                precondition(request.httpBody == nil && request.timeoutInterval == 15)
                switch provider {
                case .gemini:
                    precondition(url.path == "/v1beta/models")
                    return providerResponse(url, #"{"models":[{"name":"models/model-b","supportedGenerationMethods":["generateContent"]},{"name":"models/embedding","supportedGenerationMethods":["embedContent"]},{"name":"models/model-a"}]}"#)
                default:
                    precondition(url.path.hasSuffix("/v1/models"))
                    return providerResponse(url, #"{"data":[{"id":"model-b"},{"id":"model-a"},{"id":"model-a"}]}"#)
                }
            }
            precondition(request.httpMethod == "POST" && request.timeoutInterval == 90)
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let wire = String(decoding: request.httpBody!, as: UTF8.self)
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! ProviderJSON
            precondition(!wire.contains(secret) && wire.contains("control prompt"))
            let withImage = wire.contains("image prompt")
            precondition(wire.contains(encoded) == withImage)
            let messages = body["messages"] as? [ProviderJSON]
            if provider != .gemini { precondition(body["model"] as? String == model) }
            switch provider {
            case .chatGPT: preconditionFailure("ChatGPT plan traffic must never reach the generic provider transport.")
            case .openAI:
                precondition(url.path == "/v1/responses" && body["store"] as? Bool == false)
                precondition(body["instructions"] as? String == "control prompt")
                let input = body["input"] as! [ProviderJSON]
                let parts = input[0]["content"] as! [ProviderJSON]
                precondition(parts.last?["type"] as? String == "input_text")
                if withImage { precondition(parts[0]["image_url"] as? String == "data:image/jpeg;base64," + encoded) }
                return providerResponse(url, #"{"error":null,"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"ok"}]}]}"#)
            case .anthropic:
                precondition(url.path == "/v1/messages" && body["system"] as? String == "control prompt")
                let parts = messages?.first?["content"] as! [ProviderJSON]
                if withImage {
                    let source = parts[0]["source"] as! ProviderJSON
                    precondition(source["data"] as? String == encoded && source["media_type"] as? String == "image/jpeg")
                }
                return providerResponse(url, #"{"content":[{"type":"thinking","thinking":"ignore"},{"type":"text","text":"ok"}]}"#)
            case .gemini:
                precondition((body["generationConfig"] as? ProviderJSON)?["responseMimeType"] as? String == "application/json")
                precondition(url.path == "/v1beta/models/\(model):generateContent" && body["systemInstruction"] != nil)
                let contents = body["contents"] as! [ProviderJSON]
                let parts = contents[0]["parts"] as! [ProviderJSON]
                if withImage { precondition((parts[0]["inlineData"] as? ProviderJSON)?["data"] as? String == encoded) }
                return providerResponse(url, #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"ignore"},{"text":"ok"}]},"finishReason":"STOP"}]}"#)
            case .compatible:
                precondition(url.path == "/api/v1/chat/completions" && messages?.first?["role"] as? String == "system")
                if withImage {
                    let parts = messages?.last?["content"] as! [ProviderJSON]
                    precondition((parts[0]["image_url"] as? ProviderJSON)?["url"] as? String == "data:image/jpeg;base64," + encoded)
                } else { precondition(messages?.last?["content"] as? String == "text prompt") }
                return providerResponse(url, #"{"choices":[{"message":{"content":" ok "},"finish_reason":"stop"}]}"#)
            }
        }
        let client = ModelClient(config: config, key: secret, transport: transport)
        let names = try await client.models()
        precondition(names == ["model-a", "model-b"])
        let reply = try await client.complete(system: "control prompt", prompt: "image prompt", jpeg: image)
        precondition(reply == "ok")
        let plain = try await client.complete(system: "control prompt", prompt: "text prompt", jpeg: nil)
        precondition(plain == "ok")
        config.vision = false
        let ocr = ModelClient(config: config, key: secret, transport: transport)
        let replyOCR = try await ocr.complete(system: "control prompt", prompt: "text prompt", jpeg: image)
        precondition(replyOCR == "ok")
    }

    func mustFail(_ client: ModelClient, containing hint: String = "") async {
        do {
            _ = try await client.complete(system: "control prompt", prompt: "test", jpeg: image)
            preconditionFailure("Unexpected success")
        } catch {
            precondition(!error.localizedDescription.contains(secret))
            precondition(hint.isEmpty || error.localizedDescription.contains(hint))
        }
    }
    let unreachable: ModelClient.Transport = { _ in preconditionFailure("Unexpected network access") }
    var custom = ModelConfig(provider: .compatible)
    custom.baseURL = "https://example.invalid/v1"
    custom.model = "model"
    for base in ["http://127.0.0.1:11434","https://localhost","https://[::1]","http://localhost.example.org", "http://127.0.0.1@example.org", "ftp://127.0.0.1",
                 "https://example.org?key=bad", "https://example.org/#secret", "https://", "http://[::2]"] {
        var config = custom
        config.baseURL = base
        await mustFail(ModelClient(config: config, key: secret, transport: unreachable))
    }
    await mustFail(ModelClient(config: ModelConfig(provider: .openAI), key: "", transport: unreachable), containing: "API key")
    await mustFail(ModelClient(config: custom, key: "a\r\nBad: yes", transport: unreachable))
    var invalidID = ModelConfig(provider: .gemini)
    invalidID.model = "../not-a-model"
    await mustFail(ModelClient(config: invalidID, key: secret, transport: unreachable))
    for status in [307, 400, 401, 404, 429, 503] {
        let failed = ModelClient(config: custom, key: secret) { request in
            providerResponse(request.url!, "{\"error\":\"\(secret)\"}", status: status)
        }
        await mustFail(failed, containing: "\(status)")
    }
    for body in ["{}", "<html>", #"{"message":{"content":"partial"},"done_reason":"length"}"#] {
        await mustFail(ModelClient(config: custom, key: "") { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            return providerResponse(request.url!, body)
        })
    }
    await mustFail(ModelClient(config: custom, key: "") { _ in throw URLError(.timedOut) }, containing: "too long")
    let cancelled = ModelClient(config: custom, key: "") { _ in throw URLError(.cancelled) }
    do {
        _ = try await cancelled.models()
        preconditionFailure("Ignored cancellation")
    } catch is CancellationError {}
}
