import Foundation
import CryptoKit
import Security
import Network
import AppKit

// A public client on this Mac. Credentials never come from other apps.
enum PlanOAuth {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let direct = "chatgpt.tokens.use.direct"
    static let initial = "dynamic_agent_client"
    static let manage = URL(string:"https://chatgpt.com/settings/usage")!
    static let authorize = issuer + "/api/accounts/authorize"
    static let tokens = issuer + "/api/accounts/oauth/token"
    static let revoke = issuer + "/api/accounts/oauth/revoke"
    static let jwks = issuer + "/.well-known/jwks.json"
    static let invalid = GlideError("Glide couldn’t verify the ChatGPT sign-in. Please try again.")
    static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func decode(_ input: String) throws -> Data {
        let raw = input.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        guard let data = Data(base64Encoded:raw + String(repeating:"=",count:(4 - raw.utf8.count % 4) % 4)), !data.isEmpty else { throw invalid }
        return data
    }
    static func random() -> String { base64(SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }) }
    static func form(_ values: [String:String]) -> String {
        var chars = CharacterSet.alphanumerics
        chars.insert(charactersIn:"-._~")
        return values.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters:chars) ?? "")
        }.joined(separator:"&")
    }
    struct Attempt {
        let host: String
        let client: String?
        let consent: Bool
        let state = random()
        let nonce = random()
        let verifier = random()
        var challenge: String { base64(Data(SHA256.hash(data:Data(verifier.utf8)))) }
        func start(_ redirect: String) -> URL {
            var query = ["client_id":client ?? initial,"ext_agent_host_id":host,"response_type":"code",
                         "redirect_uri":redirect,"scope":"openid profile email offline_access resource.invoke " + direct,
                         "resource":resource,"state":state,"nonce":nonce,"code_challenge_method":"S256","code_challenge":challenge]
            if client == nil { query["agent_name_hint"] = "Glide" }
            if consent { query["prompt"] = "consent" }
            return URL(string:authorize + "?" + form(query))!
        }
        struct Callback {
            let code: String
            let client: String
        }
        // Ignore unrelated requests, including the browser's favicon request.
        func read(_ path: String) throws -> Callback? {
            guard path.hasPrefix("/auth/callback?"), let url = URLComponents(string:path), url.path == "/auth/callback", url.fragment == nil else { return nil }
            var fields = [String:String]()
            for item in url.queryItems ?? [] {
                guard fields[item.name] == nil else { return nil }
                fields[item.name] = item.value ?? ""
            }
            guard fields["state"] == state else { return nil }
            if let error = fields["error"] {
                if error == "access_denied" { throw GlideError("ChatGPT sign-in was declined. No plan access was granted.") }
                throw GlideError("ChatGPT didn’t authorize Glide. Check your plan and workspace.")
            }
            guard let code = fields["code"], !code.isEmpty,
                  let issued = fields["client_id"] ?? client, issued != initial, !issued.isEmpty, issued.count <= 512,
                  client == nil || issued == client else { throw invalid }
            return Callback(code:code, client:issued)
        }
        func exchange(_ result: Callback, redirect:String) -> [String:String] {
            ["grant_type":"authorization_code","code":result.code,"client_id":result.client,"code_verifier":verifier,
             "redirect_uri":redirect,"resource":resource]
        }
    }

    // Convert the public JWK components into the PKCS#1 DER expected by Security.
    private static func der(_ tag:UInt8, _ bytes:Data) -> Data {
        let size = bytes.count
        if size < 128 { return Data([tag,UInt8(size)]) + bytes }
        if size < 256 { return Data([tag,0x81,UInt8(size)]) + bytes }
        return Data([tag,0x82,UInt8(size >> 8),UInt8(size & 255)]) + bytes
    }
    private static func integer(_ value:Data) -> Data {
        der(2, (value.first ?? 0) >= 128 ? Data([0]) + value : value)
    }
    struct Identity { let subject:String; let email:String? }
    typealias Object = [String:Any]
    static func verify(_ token:String, client:String, nonce:String, keyset:Data, now:Date = Date()) throws -> Identity {
        let parts = token.components(separatedBy:".")
        guard parts.count == 3, token.utf8.count < 65536,
              let header = try JSONSerialization.jsonObject(with:decode(parts[0])) as? Object,
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String,
              let document = try JSONSerialization.jsonObject(with:keyset) as? Object,
              let keys = document["keys"] as? [Object],
              let jwk = keys.first(where:{ $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
              jwk["use"] == nil || jwk["use"] as? String == "sig",
              jwk["alg"] == nil || jwk["alg"] as? String == "RS256",
              let n = jwk["n"] as? String, let e = jwk["e"] as? String else { throw invalid }
        let modulus = try decode(n), exponent = try decode(e)
        guard (256...1024).contains(modulus.count), exponent.count <= 8 else { throw invalid }
        let data = der(0x30,integer(modulus) + integer(exponent))
        let attributes = [kSecAttrKeyType:kSecAttrKeyTypeRSA, kSecAttrKeyClass:kSecAttrKeyClassPublic] as CFDictionary
        let message = Data((parts[0] + "." + parts[1]).utf8)
        guard let key = SecKeyCreateWithData(data as CFData,attributes,nil),
              SecKeyVerifySignature(key,.rsaSignatureMessagePKCS1v15SHA256,message as CFData,try decode(parts[2]) as CFData,nil),
              let claims = try JSONSerialization.jsonObject(with:decode(parts[1])) as? Object,
              claims["iss"] as? String == issuer, claims["nonce"] as? String == nonce,
              let subject = claims["sub"] as? String, !subject.isEmpty,
              let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970,
              (claims["nbf"] as? Double ?? 0) <= now.timeIntervalSince1970 + 30,
              (claims["iat"] as? Double ?? 0) <= now.timeIntervalSince1970 + 60 else { throw invalid }
        let audience = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
        guard audience.contains(client), (audience.count == 1 && claims["azp"] == nil) || claims["azp"] as? String == client else { throw invalid }
        return Identity(subject:subject,email:claims["email"] as? String)
    }
}

// The OS assigns a port on IPv4 loopback. One callback, a five-minute timeout,
// and no server outside an explicit sign-in attempt.
@MainActor final class SignInListener {
    private var listener: NWListener?
    private var waiter: CheckedContinuation<PlanOAuth.Attempt.Callback,Error>?
    private var timeout: Task<Void,Never>?
    private var connections: [ObjectIdentifier:NWConnection] = [:]
    private var received = false
    private(set) var redirect = ""
    let attempt: PlanOAuth.Attempt
    init(_ attempt: PlanOAuth.Attempt) { self.attempt = attempt }

    func run(open: @escaping (URL) -> Bool) async throws -> PlanOAuth.Attempt.Callback {
        try Task.checkCancellation()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback),port:.any)
        let server = try NWListener(using:parameters)
        listener = server
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                waiter = continuation
                server.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.waiter != nil, self.connections.count < 12 else { connection.cancel(); return }
                        self.connections[ObjectIdentifier(connection)] = connection
                        connection.start(queue:.main)
                        self.receive(connection,Data())
                        Task { @MainActor [weak self,weak connection] in
                            try? await Task.sleep(for:.seconds(6))
                            if let connection { self?.close(connection) }
                        }
                    }
                }
                server.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self,self.waiter != nil else { return }
                        switch state {
                        case .ready:
                            guard self.redirect.isEmpty, let port = self.listener?.port else { return }
                            self.redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
                            if !open(self.attempt.start(self.redirect)) {
                                self.finish(.failure(GlideError("Couldn’t open your browser for ChatGPT.")))
                            }
                        case .failed:
                            self.finish(.failure(GlideError("Unable to start the local sign-in callback.")))
                        default: break
                        }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for:.seconds(300)) } catch { return }
                    self?.finish(.failure(GlideError("Sign-in timed out. Please start again.")))
                }
                server.start(queue:.main)
            }
        }, onCancel:{ [weak self] in Task { @MainActor in self?.finish(.failure(CancellationError())) } })
    }
    private func close(_ c:NWConnection) {
        connections[ObjectIdentifier(c)] = nil
        c.cancel()
    }
    private func receive(_ c:NWConnection,_ existing:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] data,_,end,error in
            Task { @MainActor in
                guard let self else { c.cancel(); return }
                guard !self.received, self.waiter != nil, error == nil, let data else { self.close(c); return }
                let all = existing + data
                guard all.count <= 32768 else { self.close(c); return }
                guard let split = all.range(of:Data("\r\n\r\n".utf8)) else {
                    if end { self.close(c) } else { self.receive(c,all) }
                    return
                }
                let lines = String(decoding:all[..<split.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
                let first = (lines.first ?? "").split(separator:" ")
                let host = URL(string:self.redirect)?.port ?? 0
                guard first.count == 3, first[0] == "GET", lines.contains(where:{ $0.lowercased() == "host: 127.0.0.1:\(host)" }) else {
                    self.close(c); return
                }
                do {
                    if let result = try self.attempt.read(String(first[1])) {
                        self.respond(c,.success(result))
                    } else { self.respond(c,nil) }
                } catch { self.respond(c,.failure(error)) }
            }
        }
    }
    private func respond(_ c:NWConnection,_ outcome:Result<PlanOAuth.Attempt.Callback,Error>?) {
        if outcome != nil { received = true }
        let body = outcome == nil ? "Invalid sign-in callback." : "Return to Glide to check your connection. You can close this tab."
        let response = "HTTP/1.1 \(outcome == nil ? "400 Bad Request" : "200 OK")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        c.send(content:Data(response.utf8),completion:.contentProcessed { [weak self] _ in
            Task { @MainActor in
                self?.close(c)
                if let outcome { self?.finish(outcome) }
            }
        })
    }
    private func finish(_ result:Result<PlanOAuth.Attempt.Callback,Error>) {
        let pending = waiter
        waiter = nil
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        pending?.resume(with:result)
    }
}
