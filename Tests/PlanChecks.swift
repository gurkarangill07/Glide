import Foundation
import CryptoKit
import Security

// Every identity and credential here is made for one test run. No browser,
// real Keychain item, remote provider, or screen data is used.
private func fakeHTTP(_ url:URL, _ data:Data, status:Int = 200) -> (Data,URLResponse) {
    (data,HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:nil)!)
}
private func json(_ object:Any) throws -> Data { try JSONSerialization.data(withJSONObject:object) }

private struct FakeIdentity {
    let privateKey: SecKey
    let publicSet: Data
    init() throws {
        let attrs = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits:2048] as CFDictionary
        guard let key = SecKeyCreateRandomKey(attrs,nil),
              let pub = SecKeyCopyPublicKey(key),let der = SecKeyCopyExternalRepresentation(pub,nil) as Data? else {
            throw GlideError("Test RSA key creation failed")
        }
        privateKey = key
        // A 2048-bit RSA key uses a 257-byte signed modulus and exponent 65537.
        precondition(der.count == 270 && der[8] == 0)
        let n = PlanOAuth.base64(der.subdata(in:9..<265))
        publicSet = try json(["keys":[["kid":"test","kty":"RSA","alg":"RS256","n":n,"e":"AQAB"]]])
    }
    func sign(_ client:String, _ nonce:String, subject:String = "test-person", expiry:Double = 3600) throws -> String {
        let header = try PlanOAuth.base64(json(["alg":"RS256","kid":"test"]))
        let payload:PlanOAuth.Object = ["iss":PlanOAuth.issuer,"sub":subject,"aud":client,"nonce":nonce,"email":"test@example.invalid",
                                       "exp":Date().timeIntervalSince1970 + expiry]
        let content = header + "." + (try PlanOAuth.base64(json(payload)))
        let signature = SecKeyCreateSignature(privateKey,.rsaSignatureMessagePKCS1v15SHA256,Data(content.utf8) as CFData,nil)!
        return content + "." + PlanOAuth.base64(signature as Data)
    }
}

@MainActor func planChecks() async throws {
    let original = #"{"model":{"provider":"ollama","baseURL":"http://127.0.0.1:11434","model":"old","vision":true},"pace":"Fast","shortcut":"⌃ ⌥ Space","startOllama":true,"instructions":"Use Safari","presets":{}}"#
    let prefs = Preferences.decode(Data(original.utf8))
    precondition(prefs.model.provider == .chatGPT && prefs.model.model.isEmpty && prefs.instructions == "Use Safari" && prefs.pace == .fast)
    precondition(Preferences().model.provider == .chatGPT)
    var prior = Preferences()
    prior.model.model = "test-sol"
    prior.model.accountID = "synthetic"
    prior.shortcut = .letter
    var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prior)) as! [String:Any]
    old.removeValue(forKey:"mode")
    let migrated = Preferences.decode(try json(old))
    precondition(migrated == prior && migrated.mode == .auto)
    prior.mode = .review
    let restored = Preferences.decode(try JSONEncoder().encode(prior))
    precondition(restored == prior)
    let attempt = PlanOAuth.Attempt(host:"urn:uuid:" + UUID().uuidString,client:nil,consent:false)
    let redirect = "http://127.0.0.1:55555/auth/callback"
    let url = attempt.start(redirect)
    precondition(url.host == "auth.openai.com" && !url.absoluteString.contains(attempt.verifier) && url.absoluteString.contains("dynamic_agent_client"))
    let challenge = Data(SHA256.hash(data:Data(attempt.verifier.utf8)))
    precondition(attempt.challenge == PlanOAuth.base64(challenge))
    let invalid = try attempt.read("/auth/callback?code=x&state=wrong&client_id=bad")
    precondition(invalid == nil)
    let prefix = "/auth/callback?state=" + attempt.state
    precondition((try? attempt.read(prefix + "&error=access_denied")) == nil)
    precondition((try? attempt.read(prefix + "&code=x")) == nil)
    precondition((try? attempt.read(prefix + "&code=x&client_id=dynamic_agent_client")) == nil)
    let cb = try attempt.read(prefix + "&code=x&client_id=registered")!
    precondition(attempt.exchange(cb,redirect:redirect)["client_id"] == "registered")
    let returning = PlanOAuth.Attempt(host:attempt.host,client:"registered",consent:true)
    precondition((try? returning.read("/auth/callback?state=" + returning.state + "&code=x&client_id=other")) == nil)
    precondition(!returning.start(redirect).absoluteString.contains("agent_name_hint"))
    let signer = try FakeIdentity()
    let token = try signer.sign("registered",attempt.nonce)
    let valid = try PlanOAuth.verify(token,client:"registered",nonce:attempt.nonce,keyset:signer.publicSet)
    precondition(valid.subject == "test-person")
    let expired = try signer.sign("registered",attempt.nonce,expiry:-10)
    for (jwt,id,nonce) in [(token,"registered","wrong"),(token,"other",attempt.nonce),(expired,"registered",attempt.nonce),(token + "AA","registered",attempt.nonce)] {
        precondition((try? PlanOAuth.verify(jwt,client:id,nonce:nonce,keyset:signer.publicSet)) == nil)
    }
    let configData:PlanOAuth.Object = ["token_type":"bearer","expires_in":3600,"id_token":token,"access_token":"temporary","scope":"openid email"]
    let withoutPermission = try PlanCredentials(response:configData)
    precondition(!withoutPermission.enabled)
    var config = ModelConfig(provider:.chatGPT)
    config.accountID = "registered"
    config.model = "test-sol"
    let frame = Data([7,8,9,10])
    let success = """
    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"Hello "}

    data: {"type":"response.output_text.delta","delta":"world"}

    data: {"type":"response.completed","response":{"status":"completed"}}

    data: [DONE]
    """
    var count = 0
    let transport:ModelClient.Transport = { req in
        count += 1
        let url = req.url!
        precondition(req.value(forHTTPHeaderField:"Authorization") == "Bearer testing")
        precondition(url.host == "api.openai.com")
        if req.httpMethod == "GET" {
            precondition(url.path == "/v1/models")
            return fakeHTTP(url, Data(#"{"models":[{"slug":"z","visibility":"list","display_name":"Zed"},{"slug":"hidden","visibility":"hidden"},{"slug":"test-sol","visibility":"list","display_name":"Quick"}]}"#.utf8))
        }
        precondition(url.path == "/v1/responses")
        let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! PlanOAuth.Object
        precondition(body["store"] as? Bool == false && body["stream"] as? Bool == true)
        precondition(body["instructions"] as? String == "system" && body["model"] as? String == "test-sol")
        let input = body["input"] as! [PlanOAuth.Object]
        let parts = input[0]["content"] as! [PlanOAuth.Object]
        if parts.last?["text"] as? String == "frame" {
            precondition(parts[0]["image_url"] as? String == "data:image/jpeg;base64," + frame.base64EncodedString())
        } else { precondition(parts.count == 1 && parts[0]["type"] as? String == "input_text") }
        return fakeHTTP(url,Data(success.utf8))
    }
    var api = PlanAPI(config:config,transport:transport,access:{ _,_ in "testing" })
    let choices = try await api.catalog()
    precondition(choices.map(\.id) == ["z","test-sol"] && choices.last?.name == "Quick")
    precondition(PlanModel.preferred(choices,current:"")?.id == "test-sol")
    let expanded = choices + [PlanModel(id:"gpt-6.1-terra",name:"Terra")]
    precondition(PlanModel.preferred(expanded,current:"")?.name == "Terra")
    precondition(PlanModel.preferred(expanded,current:"z")?.name == "Zed")
    let result = try await api.complete(system:"system",prompt:"frame",jpeg:frame)
    precondition(result == "Hello world")
    config.vision = false
    api = PlanAPI(config:config,transport:transport,access:{ _,_ in "testing" })
    let plain = try await api.complete(system:"system",prompt:"only text",jpeg:frame)
    precondition(plain == "Hello world" && count == 3)
    config.baseURL = "https://example.invalid/v1"
    let blocked = PlanAPI(config:config,transport:transport,access:{ _,_ in preconditionFailure("Access token requested for a custom host.") })
    let rejected = try? await blocked.catalog()
    precondition(rejected == nil)
    for final in ["", "data: [DONE]", #"data: {"type":"response.incomplete"}"#,
                  #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#] {
        api.transport = { req in
            let partial = #"data: {"type":"response.output_text.delta","delta":"{\"kind\":\"click\",\"x\":10,\"y\":10}"}"#
            return fakeHTTP(req.url!,Data((partial+"\n\n"+final).utf8))
        }
        let leaked = try? await api.complete(system:"system",prompt:"abc",jpeg:nil)
        precondition(leaked == nil)
    }
    var retries = 0
    api.access = { _,previous in previous == nil ? "first" : "second" }
    api.transport = { req in
        retries += 1
        let auth = req.value(forHTTPHeaderField:"Authorization")
        if auth == "Bearer first" { return fakeHTTP(req.url!,Data(),status:401) }
        precondition(auth == "Bearer second")
        return fakeHTTP(req.url!,Data(success.utf8))
    }
    let renewed = try await api.complete(system:"test",prompt:"test",jpeg:nil)
    precondition(renewed == "Hello world" && retries == 2)
    if CommandLine.arguments.contains("--callback") {
        try await signInChecks(signer)
        print("Loopback, sign-in, renewal, account isolation and sign-out passed")
    }
}

@MainActor private func signInChecks(_ signer:FakeIdentity) async throws {
    let suite = "local.glide.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    var store:[String:String] = [:]
    var challenge = "",nonce = "",callback = "",host = ""
    var hostCount = 0, renewals = 0, revocations = 0
    var subject = "first"
    let accounts = PlanAccounts(defaults:defaults,transport:{ req in
        let url = req.url!
        guard url.absoluteString != PlanOAuth.jwks else { return fakeHTTP(url,signer.publicSet) }
        let form = URLComponents(string:"?" + String(decoding:req.httpBody!,as:UTF8.self))!.queryItems!
        let parameters = Dictionary(uniqueKeysWithValues:form.map { ($0.name,$0.value ?? "") })
        precondition(parameters["client_id"] == "oaiapp_test")
        if url.absoluteString == PlanOAuth.revoke {
            precondition(parameters["token"] == "replacement")
            revocations += 1
            return fakeHTTP(url,Data())
        }
        precondition(url.absoluteString == PlanOAuth.tokens && parameters["resource"] == PlanOAuth.resource)
        if parameters["grant_type"] == "refresh_token" {
            renewals += 1
            precondition(parameters["refresh_token"] == "original")
            try await Task.sleep(for:.milliseconds(20))
            return fakeHTTP(url,try json(["access_token":"renewed","refresh_token":"replacement","token_type":"Bearer","expires_in":3600]))
        }
        precondition(parameters["redirect_uri"] == callback)
        let verifier = parameters["code_verifier"]!
        precondition(PlanOAuth.base64(Data(SHA256.hash(data:Data(verifier.utf8)))) == challenge)
        let id = try signer.sign("oaiapp_test",nonce,subject:subject)
        let fields:PlanOAuth.Object = ["id_token":id,"scope":"openid resource.invoke chatgpt.tokens.use.direct",
            "refresh_token":"original","access_token":"test","token_type":"Bearer","expires_in":2]
        return fakeHTTP(url,try json(fields))
    },read:{ store[$0] ?? "" },write:{ store[$0] = $1 })
    let open: (URL)->Bool = { url in
        let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
        let p = Dictionary(uniqueKeysWithValues:fields.map { ($0.name,$0.value ?? "") })
        callback = p["redirect_uri"]!
        challenge = p["code_challenge"]!
        nonce = p["nonce"]!
        if host.isEmpty { host = p["ext_agent_host_id"]! }
        precondition(host == p["ext_agent_host_id"] && host.hasPrefix("urn:uuid:"))
        precondition(callback.hasPrefix("http://127.0.0.1:") && callback.hasSuffix("/auth/callback"))
        hostCount += 1
        precondition(p["client_id"] == (hostCount == 1 ? PlanOAuth.initial : "oaiapp_test"))
        let target = callback
        Task {
            do {
                let bad = URL(string:target + "?code=wrong&state=fake")!
                let (_,response) = try await URLSession.shared.data(from:bad)
                precondition((response as? HTTPURLResponse)?.statusCode == 400)
                let correct = URL(string:target + "?code=mock&state=" + p["state"]! + "&client_id=oaiapp_test")!
                let (_,sent) = try await URLSession.shared.data(from:correct)
                precondition((sent as? HTTPURLResponse)?.statusCode == 200)
            } catch { print("Synthetic callback failed",error.localizedDescription); exit(1) }
        }
        return true
    }
    let connected = try await accounts.connect(nil,open:open)
    precondition(connected.enabled && connected.subject == "first")
    async let one = accounts.access(connected.id)
    async let two = accounts.access(connected.id)
    let both = try await [one,two]
    precondition(both == ["renewed","renewed"] && renewals == 1)
    subject = "second"
    let wrong = try? await accounts.connect(connected.id,open:open)
    precondition(wrong == nil && accounts.profile(connected.id)?.subject == "first")
    let signedOut = try await accounts.signOut(connected.id)
    precondition(signedOut && revocations == 1 && accounts.profile(connected.id)?.credentials == nil)
    precondition(store.values.allSatisfy { !$0.contains("replacement") })
    let stopped = try? await accounts.access(connected.id)
    precondition(stopped == nil)
    let canceled = Task { try await accounts.connect(connected.id,open:{ _ in true }) }
    try await Task.sleep(for:.milliseconds(80))
    canceled.cancel()
    do { _ = try await canceled.value; preconditionFailure("Ignored cancellation") } catch is CancellationError {}
}
