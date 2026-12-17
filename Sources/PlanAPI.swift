import Foundation

struct PlanModel: Identifiable, Equatable {
    let id: String
    let name: String
    static func catalog(_ data: Data) throws -> [PlanModel] {
        guard let result = try JSONSerialization.jsonObject(with:data) as? PlanOAuth.Object,
              let models = result["models"] as? [PlanOAuth.Object] else {
            throw GlideError("ChatGPT returned an unexpected model catalog. Reconnect your account.")
        }
        var seen = Set<String>()
        let all = models.compactMap { object -> PlanModel? in
            guard object["visibility"] as? String == "list", let slug = object["slug"] as? String,
                  !slug.isEmpty, seen.insert(slug).inserted else { return nil }
            return PlanModel(id:slug,name:object["display_name"] as? String ?? slug)
        }
        guard !all.isEmpty else { throw GlideError("No models are available for this ChatGPT plan or workspace.") }
        return all
    }
    static func preferred(_ models:[PlanModel], current:String) -> PlanModel? {
        if let saved = models.first(where:{$0.id == current}) { return saved }
        if let fast = models.first(where:{ $0.id == Provider.openAI.defaultModel }) { return fast }
        return models.first(where:{ $0.id.hasSuffix("-sol") || $0.id.hasSuffix("-mini") }) ?? models.first
    }
}

// Never execute a partial response. Usage and account errors can arrive after text deltas.
struct PlanStream {
    private var text = ""
    private static let interrupted = GlideError("The ChatGPT stream ended early. No action was taken.")
    static func failure(_ error:PlanOAuth.Object?, status:Int = 0) -> GlideError {
        let code = error?["code"] as? String ?? ""
        switch code {
        case "subscription_sharing_user_not_eligible": return GlideError("Your ChatGPT account or workspace isn’t eligible for plan usage.")
        case "subscription_sharing_usage_limit_exceeded", "subscription_sharing_usage_unavailable":
            return GlideError("ChatGPT plan usage is unavailable or limited. Check Manage usage in Settings.")
        case "model_not_found", "model_not_allowed": return GlideError("Refresh the model list and choose a model available to your ChatGPT account.")
        default:
            switch status {
            case 401: return GlideError("Reconnect your ChatGPT account in Settings.")
            case 403: return GlideError("ChatGPT denied this request. Check plan access and model availability.")
            case 429: return GlideError("ChatGPT limit reached. Check Manage usage in Settings.")
            case 300...399: return GlideError("ChatGPT redirect blocked.")
            case 400...599: return GlideError("ChatGPT request failed (\(status)). Check your model and plan.")
            default: return interrupted
            }
        }
    }
    mutating func feed(_ line:String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let data = String(line.dropFirst(5)).clean
        if data == "[DONE]" { throw Self.interrupted }
        guard let event = try? JSONSerialization.jsonObject(with:Data(data.utf8)) as? PlanOAuth.Object else { throw Self.interrupted }
        let response = event["response"] as? PlanOAuth.Object
        switch event["type"] as? String {
        case "response.output_text.delta":
            guard let delta = event["delta"] as? String, text.utf8.count + delta.utf8.count <= 1_048_576 else { throw Self.interrupted }
            text += delta
        case "response.completed":
            if let status = response?["status"] as? String, status != "completed" { throw Self.interrupted }
            if let error = response?["error"] as? PlanOAuth.Object { throw Self.failure(error) }
            if let output = response?["output"] as? [PlanOAuth.Object] {
                let content = output.filter { $0["type"] as? String == "message" }
                    .flatMap { $0["content"] as? [PlanOAuth.Object] ?? [] }
                let full = content.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
                if !full.isEmpty { text = full }
            }
            guard !text.clean.isEmpty else { throw Self.interrupted }
            return text.clean
        case "error","response.failed","response.incomplete":
            throw Self.failure(response?["error"] as? PlanOAuth.Object ?? event["error"] as? PlanOAuth.Object ?? event)
        default: break
        }
        return nil
    }
}

struct PlanAPI {
    let config: ModelConfig
    var transport: ModelClient.Transport? = nil
    var access: (String?,String?) async throws -> String = { id,rejected in
        try await PlanAccounts.shared.access(id,replacing:rejected)
    }
    func catalog() async throws -> [PlanModel] {
        try PlanModel.catalog(await request(body:nil))
    }
    func complete(system:String,prompt:String,jpeg:Data?) async throws -> String {
        guard !config.model.clean.isEmpty else { throw GlideError("Choose a ChatGPT model in Settings.") }
        var parts: [PlanOAuth.Object] = []
        if config.vision, let jpeg {
            parts.append(["type":"input_image","image_url":"data:image/jpeg;base64," + jpeg.base64EncodedString()])
        }
        parts.append(["type":"input_text","text":prompt])
        var body:PlanOAuth.Object = ["model":config.model,"instructions":system,"store":false,"stream":true,
                                     "input":[["role":"user","content":parts]]]
        if config.model == "gpt-6.1-terra" { body["reasoning"] = ["effort":"none"] }
        let data = try await request(body:body)
        return String(decoding:data, as:UTF8.self)
    }
    private func request(body:PlanOAuth.Object?) async throws -> Data {
        guard config.provider == .chatGPT, config.baseURL == PlanOAuth.resource else { throw PlanOAuth.invalid }
        var rejected: String?
        for _ in 0..<2 {
            try Task.checkCancellation()
            let token = try await access(config.accountID,rejected)
            try Task.checkCancellation()
            let path = body == nil ? "/models" : "/responses"
            var req = URLRequest(url:URL(string:PlanOAuth.resource + path)!,timeoutInterval:body == nil ? 15 : 90)
            req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            req.setValue(body == nil ? "application/json" : "text/event-stream",forHTTPHeaderField:"Accept")
            if let body {
                req.httpMethod = "POST"
                req.setValue("application/json",forHTTPHeaderField:"Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject:body, options:[.withoutEscapingSlashes])
            }
            var stream = PlanStream()
            let status: Int
            var bytes = Data()
            if let transport {
                let (data,response) = try await transport(req)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200, body != nil {
                    for line in String(decoding:data,as:UTF8.self).components(separatedBy:.newlines) {
                        try Task.checkCancellation()
                        if let text = try stream.feed(line) { return Data(text.utf8) }
                    }
                    throw PlanStream.failure(nil)
                }
                bytes = data
            } else if body != nil {
                let (chunks,response) = try await ModelClient.session.bytes(for:req)
                defer { chunks.task.cancel() }
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 {
                    for try await line in chunks.lines {
                        try Task.checkCancellation()
                        if let text = try stream.feed(line) { return Data(text.utf8) }
                    }
                    throw PlanStream.failure(nil)
                }
                for try await byte in chunks {
                    if bytes.count >= 32768 { break }
                    bytes.append(byte)
                }
            } else {
                let (data,response) = try await ModelClient.session.data(for:req)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
                bytes = data
            }
            try Task.checkCancellation()
            if status == 200 { return bytes }
            if status == 401, rejected == nil { rejected = token; continue }
            let json = (try? JSONSerialization.jsonObject(with:bytes)) as? PlanOAuth.Object
            throw PlanStream.failure(json?["error"] as? PlanOAuth.Object ?? json,status:status)
        }
        throw PlanStream.failure(nil,status:401)
    }
}
