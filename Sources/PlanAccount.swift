import Foundation
import AppKit

struct PlanCredentials: Codable {
    var access: String
    var refresh: String?
    var idToken: String
    var scopes: Set<String>
    var expires: Date
    var enabled: Bool { scopes.contains(PlanOAuth.direct) }
    init(response: PlanOAuth.Object, previous: PlanCredentials? = nil, now: Date = Date()) throws {
        guard let access = response["access_token"] as? String, !access.isEmpty,
              access.utf8.allSatisfy({ (33...126).contains($0) }),
              (response["token_type"] as? String)?.lowercased() == "bearer",
              let ttl = (response["expires_in"] as? NSNumber)?.doubleValue, ttl > 0,
              let idToken = previous?.idToken ?? response["id_token"] as? String,
              !idToken.isEmpty else { throw PlanOAuth.invalid }
        self.access = access
        self.refresh = response["refresh_token"] as? String ?? previous?.refresh
        self.idToken = idToken
        if let granted = response["scope"] as? String {
            scopes = Set(granted.split(whereSeparator:\.isWhitespace).map(String.init))
        } else { scopes = previous?.scopes ?? [] }
        self.expires = now.addingTimeInterval(ttl)
    }
}

struct PlanProfile: Codable, Identifiable {
    let id: String
    var subject: String?
    var email: String?
    var credentials: PlanCredentials?
    var enabled: Bool { credentials?.enabled == true }
    var label: String { (email ?? "ChatGPT account") + " · " + String(id.suffix(6)) }
}

@MainActor final class PlanAccounts: ObservableObject {
    static let shared = PlanAccounts()
    static let missing = GlideError("Choose Continue with ChatGPT in Model settings and allow plan usage.")
    static let disabled = GlideError("ChatGPT plan usage is off. Enable it in Model settings with an eligible Plus or Pro account.")
    private static let registry = "glide.chatgpt.clients"
    @Published private(set) var profiles: [PlanProfile] = []
    private var renewing: [String:Task<PlanCredentials,Error>] = [:]
    private var signingOut = Set<String>()
    private var loaded = false
    private let defaults: UserDefaults
    private let send: ModelClient.Transport
    private let read: (String) throws -> String
    private let write: (String,String) throws -> Void

    init(defaults: UserDefaults = .standard, transport: ModelClient.Transport? = nil,
         read: @escaping (String) throws -> String = { try Credentials.read(named:$0) },
         write: @escaping (String,String) throws -> Void = { try Credentials.write($1,named:$0) }) {
        self.defaults = defaults
        self.send = transport ?? { try await ModelClient.session.data(for:$0) }
        self.read = read
        self.write = write
    }
    func load() throws {
        guard !loaded else { return }
        let clients = defaults.stringArray(forKey:Self.registry) ?? []
        var restored: [PlanProfile] = []
        for client in clients {
            let saved = try read("chatgpt.plan." + client)
            if saved.isEmpty { continue }
            let p = try JSONDecoder().decode(PlanProfile.self,from:Data(saved.utf8))
            guard p.id == client else { throw PlanOAuth.invalid }
            restored.append(p)
        }
        profiles = restored
        loaded = true
    }
    private func save(_ profile:PlanProfile) throws {
        let record = try JSONEncoder().encode(profile)
        try write("chatgpt.plan." + profile.id,String(decoding:record,as:UTF8.self))
        if let i = profiles.firstIndex(where:{ $0.id == profile.id }) { profiles[i] = profile }
        else { profiles.append(profile) }
        defaults.set(profiles.map(\.id),forKey:Self.registry)
    }
    func profile(_ id:String?) -> PlanProfile? { profiles.first { $0.id == id } }
    private var hostID: String {
        let name = "glide.chatgpt.host"
        if let existing = defaults.string(forKey:name), existing.hasPrefix("urn:uuid:"),
           UUID(uuidString:String(existing.dropFirst(9))) != nil { return existing }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        defaults.set(id,forKey:name)
        return id
    }

    private func request(_ endpoint:String, _ data:[String:String]? = nil) async throws -> (Int,Data) {
        var req = URLRequest(url:URL(string:endpoint)!,timeoutInterval:20)
        if let data {
            req.httpMethod = "POST"
            req.httpBody = Data(PlanOAuth.form(data).utf8)
            req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        }
        let (body,response) = try await send(req)
        guard let http = response as? HTTPURLResponse, body.count < 1024 * 1024 else { throw PlanOAuth.invalid }
        return (http.statusCode,body)
    }

    func connect(_ existingID:String?, enable:Bool = false,
                 open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws -> PlanProfile {
        try load()
        if let existingID, profile(existingID) == nil { throw Self.missing }
        let attempt = PlanOAuth.Attempt(host:hostID,client:existingID,consent:enable)
        let listener = SignInListener(attempt)
        let callback = try await listener.run(open:open)
        try Task.checkCancellation()
        var connection = profile(callback.client) ?? PlanProfile(id:callback.client)
        // Retain the registration even if the one-time code has expired.
        if profile(callback.client) == nil { try save(connection) }
        let (status,body) = try await request(PlanOAuth.tokens,attempt.exchange(callback,redirect:listener.redirect))
        guard status == 200, let response = try JSONSerialization.jsonObject(with:body) as? PlanOAuth.Object else {
            throw GlideError("Couldn’t finish ChatGPT sign-in (\(status)). Reconnect this account.")
        }
        let creds = try PlanCredentials(response:response)
        let (keyStatus,keys) = try await request(PlanOAuth.jwks)
        guard keyStatus == 200 else { throw PlanOAuth.invalid }
        let identity = try PlanOAuth.verify(creds.idToken,client:callback.client,nonce:attempt.nonce,keyset:keys)
        guard connection.subject == nil || connection.subject == identity.subject else {
            throw GlideError("This sign-in returned another account. Use Add account to keep your connections separate.")
        }
        try Task.checkCancellation()
        connection.subject = identity.subject
        connection.email = identity.email
        connection.credentials = creds
        try save(connection)
        return connection
    }

    func access(_ id:String?, replacing rejected:String? = nil) async throws -> String {
        try load()
        try Task.checkCancellation()
        guard let id, !signingOut.contains(id), let current = profile(id), let creds = current.credentials else { throw Self.missing }
        guard creds.enabled else { throw Self.disabled }
        if creds.expires.timeIntervalSinceNow > 90, rejected != creds.access { return creds.access }
        let task: Task<PlanCredentials,Error>
        if let existing = renewing[id] { task = existing }
        else {
            task = Task { @MainActor in
                defer { self.renewing[id] = nil }
                guard let token = creds.refresh, !token.isEmpty else { throw Self.missing }
                let form = ["grant_type":"refresh_token","client_id":id,"refresh_token":token,"resource":PlanOAuth.resource]
                let (code,body) = try await self.request(PlanOAuth.tokens,form)
                guard var latest = self.profile(id), latest.credentials?.access == creds.access else { throw CancellationError() }
                let fields = (try? JSONSerialization.jsonObject(with:body)) as? PlanOAuth.Object ?? [:]
                if code != 200 {
                    let error = fields["error"] as? String ?? ""
                    if ["invalid_grant","invalid_refresh_token","token_expired","refresh_token_expired","refresh_token_invalidated","refresh_token_reused"].contains(error) {
                        latest.credentials = nil
                        try self.save(latest)
                        throw GlideError("ChatGPT sign-in expired. Reconnect your account in Settings.")
                    }
                    throw GlideError("ChatGPT couldn’t renew this connection (\(code)). Please try again.")
                }
                let updated = try PlanCredentials(response:fields,previous:creds)
                latest.credentials = updated
                try self.save(latest)
                guard updated.enabled else { throw Self.disabled }
                return updated
            }
            renewing[id] = task
        }
        let updated = try await task.value
        try Task.checkCancellation()
        guard !signingOut.contains(id) else { throw CancellationError() }
        return updated.access
    }

    func signOut(_ id:String) async throws -> Bool {
        signingOut.insert(id)
        defer { signingOut.remove(id) }
        if let refresh = renewing[id] { _ = await refresh.result }
        guard var p = profile(id) else { throw Self.missing }
        let token = p.credentials?.refresh
        p.credentials = nil
        try save(p)
        guard let token else { return true }
        for retry in 0...1 {
            if retry == 1 { try? await Task.sleep(for:.milliseconds(450)) }
            if let (code,_) = try? await request(PlanOAuth.revoke,["token":token,"token_type_hint":"refresh_token","client_id":id]) {
                if code == 200 { return true }
                if code < 500 { break }
            }
        }
        return false
    }
}
