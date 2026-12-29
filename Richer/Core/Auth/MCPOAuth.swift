import AppKit
import CryptoKit

// Display only. Never use these observations to grant access. Endpoints
// get a new server ID when edited, and credentials have their own revision.
@MainActor @Observable final class PluginAuthentication {
    enum Status { case authorized, configured, required, reconnect, unchecked }
    static let shared = PluginAuthentication()
    private static let key = "richer.pluginAuthResults"
    private var results = UserDefaults.standard.dictionary(forKey:key) as? [String:Bool] ?? [:]

    private func identity(_ server:MCPServer) -> String {
        server.account + "." + (server.credentialRevision?.uuidString ?? "-") + (server.hasToken ? ".token" : "")
    }

    func status(_ server:MCPServer) -> Status? {
        guard !server.local, server.plugin == nil else { return nil }
        if let accepted = results[identity(server)] {
            if !accepted { return server.hasToken ? .reconnect : .required }
            return server.hasToken ? .authorized : nil
        }
        if server.hasToken { return server.oauth == true ? .authorized : .configured }
        return (server.oauthClientID ?? "").isEmpty ? .unchecked : .required
    }

    func record(_ server:MCPServer, accepted:Bool) {
        guard !server.local, server.plugin == nil, !Task.isCancelled else { return }
        let id = identity(server)
        guard results[id] != accepted else { return }
        results[id] = accepted
        if results.count > 128, let stale = results.keys.first(where:{ $0 != id }) {
            results.removeValue(forKey:stale)
        }
        UserDefaults.standard.set(results,forKey:Self.key)
    }
}

struct MCPLoginRequired: LocalizedError {
    var challenge: String = ""
    var errorDescription:String? { String(localized:"Select the plugin in Plugins → Installed and click Connect to sign in.") }

    func field(_ name:String) -> String? {
        let pattern = "(?i)(?:^|[ ,])" + NSRegularExpression.escapedPattern(for:name) + "\\s*=\\s*\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern:pattern),
              let match = regex.firstMatch(in:challenge,range:NSRange(challenge.startIndex...,in:challenge)),
              let range = Range(match.range(at:1),in:challenge) else { return nil }
        return String(challenge[range])
    }
}

/// Public native client, with one resource and issuer per server. No shared browser cookies or HTTP redirects.
struct MCPOAuth {
    typealias Object = [String:Any]
    struct Credentials: Codable {
        let endpoint:String
        let resource:String
        let tokenURL:URL
        let clientID:String
        let access:String
        let refresh:String?
        let expires:Date?
    }
    let endpoint:String
    let resource:String
    let issuer:URL
    let scope:String?
    let clientID:String?

    private static func sameOrigin(_ a:URL,_ b:URL) -> Bool {
        a.scheme == b.scheme && a.host?.lowercased() == b.host?.lowercased()
            && (a.port ?? (a.scheme == "https" ? 443 : 80)) == (b.port ?? (b.scheme == "https" ? 443 : 80))
    }

    private static func checked(_ value:String?, origin:URL) throws -> URL {
        guard let value, let url = URL(string:value), url.host != nil, sameOrigin(url,origin),
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw TaskIssue(String(localized:"Unexpected OAuth endpoint."))
        }
        return url
    }

    private static func json(_ request:URLRequest) async throws -> Object {
        let session = DirectConnection.session()
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw TaskIssue("OAuth HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 512_000 else { throw TaskIssue("OAuth metadata too large.") }
            data.append(byte)
        }
        guard let result = try JSONSerialization.jsonObject(with:data) as? Object else { throw URLError(.cannotParseResponse) }
        return result
    }

    private static func metadata(_ base:URL,_ paths:[String]) async throws -> Object {
        var seen = Set<String>()
        for path in paths where seen.insert(path).inserted {
            try Task.checkCancellation()
            var parts = URLComponents(url:base,resolvingAgainstBaseURL:false)
            parts?.path = path
            guard let url = parts?.url else { continue }
            if let result = try? await json(URLRequest(url:url)) { return result }
        }
        throw TaskIssue(String(localized:"OAuth metadata unavailable. Check the URL or use a Bearer token."))
    }

    static func discover(_ server:MCPServer, challenge:MCPLoginRequired) async throws -> Self {
        try server.validate()
        guard !server.local, let url = URL(string:server.endpoint) else { throw URLError(.badURL) }
        let doc:Object
        if let hint = challenge.field("resource_metadata") {
            doc = try await json(URLRequest(url:try checked(hint,origin:url)))
        } else {
            let path = "/.well-known/oauth-protected-resource"
            doc = try await metadata(url,[path + url.path,path])
        }
        let resource = try checked(doc["resource"] as? String,origin:url)
        let path = resource.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        guard resource.query == nil, path.isEmpty || url.path == "/" + path || url.path.hasPrefix("/" + path + "/"),
              let raw = (doc["authorization_servers"] as? [String])?.first,
              let issuer = URL(string:raw), let host = issuer.host, !host.isEmpty,
              issuer.user == nil, issuer.password == nil, issuer.fragment == nil, issuer.query == nil,
              issuer.scheme == "https" || sameOrigin(issuer,url) else {
            throw TaskIssue(String(localized:"Unexpected OAuth endpoint."))
        }
        let scope = challenge.field("scope") ?? (doc["scopes_supported"] as? [String])?.joined(separator:" ")
        return Self(endpoint:server.endpoint,resource:resource.absoluteString,issuer:issuer,scope:scope,clientID:server.oauthClientID)
    }

    private static func form(_ values:[String:String]) -> String {
        let safe = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return values.map { key,value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters:safe) ?? "") }
            .joined(separator:"&")
    }

    @MainActor func login(open: @MainActor (URL) async throws -> Void = { url in
        guard NSWorkspace.shared.open(url) else { throw URLError(.cannotOpenFile) }
    }) async throws -> Credentials {
        let path = issuer.path == "/" ? "" : issuer.path
        let oidc = "/.well-known/openid-configuration"
        let doc = try await Self.metadata(issuer,["/.well-known/oauth-authorization-server" + path,oidc + path,path + oidc])
        guard doc["issuer"] as? String == issuer.absoluteString,
              (doc["code_challenge_methods_supported"] as? [String])?.contains("S256") == true else {
            throw TaskIssue(String(localized:"OAuth issuer mismatch or missing PKCE support."))
        }
        let authorize = try Self.checked(doc["authorization_endpoint"] as? String,origin:issuer)
        let token = try Self.checked(doc["token_endpoint"] as? String,origin:issuer)
        let state = try ChatGPTAuth.random()
        let verifier = try ChatGPTAuth.random()
        let listener = try OAuthLoopback(state:state)
        defer { listener.stop() }
        let redirect = try await listener.start()
        let client:String
        if let clientID, !clientID.isEmpty { client = clientID }
        else {
            guard let registration = doc["registration_endpoint"] as? String else {
                throw TaskIssue(String(localized:"This server needs a registered public client ID. Enter it in Edit."))
            }
            var request = URLRequest(url:try Self.checked(registration,origin:issuer))
            request.httpMethod = "POST"
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject:[
                "client_name":"Richer","redirect_uris":[redirect],"token_endpoint_auth_method":"none",
                "grant_types":["authorization_code","refresh_token"],"response_types":["code"]
            ] as Object)
            let registered = try await Self.json(request)
            guard let identifier = registered["client_id"] as? String, !identifier.isEmpty else { throw URLError(.cannotParseResponse) }
            client = identifier
        }
        var params = ["client_id":client,"redirect_uri":redirect,"response_type":"code","state":state,
                      "resource":resource,"code_challenge_method":"S256",
                      "code_challenge":ChatGPTAuth.base64URL(Data(SHA256.hash(data:Data(verifier.utf8))))]
        if let scope, !scope.isEmpty { params["scope"] = scope }
        guard var parts = URLComponents(url:authorize,resolvingAgainstBaseURL:false),
              !(parts.queryItems ?? []).contains(where:{ params[$0.name] != nil }) else { throw URLError(.badURL) }
        parts.percentEncodedQuery = [parts.percentEncodedQuery,Self.form(params)].compactMap { $0 }.joined(separator:"&")
        guard let url = parts.url else { throw URLError(.badURL) }
        try Task.checkCancellation()
        try await open(url)
        let fields = try await listener.result()
        guard fields["error"] == nil, let code = fields["code"], !code.isEmpty,
              fields["iss"] == nil || fields["iss"] == issuer.absoluteString else {
            throw TaskIssue(String(localized:"Authorization was cancelled or rejected."))
        }
        return try await Self.exchange(endpoint:endpoint, resource:resource, token:token, client:client,
            values:["grant_type":"authorization_code","code":code,"redirect_uri":redirect,"code_verifier":verifier])
    }

    static func renew(_ previous:Credentials) async throws -> Credentials {
        guard let refresh = previous.refresh else { throw MCPLoginRequired() }
        return try await exchange(endpoint:previous.endpoint,resource:previous.resource,token:previous.tokenURL,
            client:previous.clientID,values:["grant_type":"refresh_token","refresh_token":refresh])
    }

    private static func exchange(endpoint:String,resource:String,token:URL,client:String,values:[String:String]) async throws -> Credentials {
        var request = URLRequest(url:token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(form(values.merging(["client_id":client,"resource":resource]) { _,new in new }).utf8)
        let reply = try await json(request)
        guard let access = reply["access_token"] as? String, !access.isEmpty,
              (reply["token_type"] as? String)?.lowercased() == "bearer",
              access.rangeOfCharacter(from:.controlCharacters) == nil else { throw MCPLoginRequired() }
        return Credentials(endpoint:endpoint,resource:resource,tokenURL:token,clientID:client,access:access,
            refresh:reply["refresh_token"] as? String ?? values["refresh_token"],
            expires:(reply["expires_in"] as? NSNumber).map { Date().addingTimeInterval($0.doubleValue) })
    }
}

actor MCPTokenStore {
    static let shared = MCPTokenStore()
    private var refreshing = [String:Task<String,Error>]()
    private let read:(String)->String?
    private let write:(String,String)->Bool

    init(read:@escaping (String)->String? = { KeychainStore.shared.read(account:$0) },
         write:@escaping (String,String)->Bool = { KeychainStore.shared.save($0,account:$1) }) {
        self.read = read
        self.write = write
    }

    func save(_ credentials:MCPOAuth.Credentials, server:MCPServer) throws {
        let value = String(decoding:try JSONEncoder().encode(credentials),as:UTF8.self)
        guard credentials.endpoint == server.endpoint, write(value,server.account) else {
            throw TaskIssue("Keychain save failed.")
        }
    }

    func access(_ server:MCPServer, rejected:String? = nil) async throws -> String {
        let key = server.account
        guard let raw = read(key),
              let saved = try? JSONDecoder().decode(MCPOAuth.Credentials.self,from:Data(raw.utf8)),
              saved.endpoint == server.endpoint else { throw MCPLoginRequired() }
        if let pending = refreshing[key] { return try await pending.value }
        if saved.access != rejected && (saved.expires?.timeIntervalSinceNow ?? 3600) > 30 { return saved.access }
        let task = Task<String,Error> {
            let updated:MCPOAuth.Credentials
            do { updated = try await MCPOAuth.renew(saved) } catch { throw MCPLoginRequired() }
            guard read(key) == raw else { throw MCPLoginRequired() }
            try save(updated,server:server)
            return updated.access
        }
        refreshing[key] = task
        defer { refreshing[key] = nil }
        return try await task.value
    }
}
