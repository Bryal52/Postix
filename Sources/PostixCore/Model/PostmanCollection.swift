import Foundation

public enum CollectionImportError: LocalizedError {
    case notJSON, notCollection
    public var errorDescription: String? {
        switch self {
        case .notJSON: return "The file is not JSON"
        case .notCollection: return "This is not a Postman collection (no info and item)"
        }
    }
}

/// Postman Collection v2.1 (`*.postman_collection.json`): import and export.
extension RequestCollection {
    static let schemaV21 = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

    public init(postman data: Data) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CollectionImportError.notJSON }
        guard let info = obj["info"] as? [String: Any], let items = obj["item"] as? [Any] else { throw CollectionImportError.notCollection }
        self.init(name: (info["name"] as? String) ?? "Collection")
        if let s = info["_postman_id"] as? String, let u = UUID(uuidString: s) { id = u }
        description = PM.description(info["description"])
        variables = (obj["variable"] as? [[String: Any]] ?? []).map {
            KV(PM.text($0["key"]), PM.text($0["value"]), enabled: !(($0["disabled"] as? Bool) ?? false))
        }
        scripts = PM.scripts(obj["event"])
        // Requests without their own auth inherit the nearest parent's (Postman's "inherit auth from parent").
        let auth = PM.auth(obj["auth"]) ?? RequestAuth()
        self.items = items.compactMap { PM.item($0, inherited: auth) }
    }

    public func postmanJSON() throws -> Data {
        var obj: [String: Any] = [
            "info": ["_postman_id": id.uuidString.lowercased(), "name": name, "schema": Self.schemaV21]
                .merging(description.isEmpty ? [:] : ["description": description]) { a, _ in a },
            "item": items.map(PM.export),
        ]
        if !variables.isEmpty {
            obj["variable"] = variables.map { v -> [String: Any] in
                var row: [String: Any] = ["key": v.key, "value": v.value]
                if !v.enabled { row["disabled"] = true }
                return row
            }
        }
        let ev = PM.events(scripts)
        if !ev.isEmpty { obj["event"] = ev }
        return try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public var postmanFileName: String {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe.isEmpty ? "Collection" : safe).postman_collection.json"
    }
}

/// Postman JSON ↔ Postix model helpers.
enum PM {
    static func text(_ any: Any?) -> String {
        switch any {
        case let s as String: return s
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        case nil, is NSNull: return ""
        case let other?:
            if let d = try? JSONSerialization.data(withJSONObject: other) { return String(decoding: d, as: UTF8.self) }
            return "\(other)"
        }
    }

    /// A description is a string, or {"content": "...", "type": "text/markdown"}.
    static func description(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let o = any as? [String: Any] { return text(o["content"]) }
        return ""
    }

    static func item(_ any: Any, inherited: RequestAuth) -> CollectionItem? {
        guard let o = any as? [String: Any] else { return nil }
        let name = (o["name"] as? String) ?? "Untitled"
        let id = (o["id"] as? String).flatMap(UUID.init(uuidString:))
        if let children = o["item"] as? [Any] {
            let auth = Self.auth(o["auth"]) ?? inherited
            var f = Folder(name: name, scripts: scripts(o["event"]), items: children.compactMap { item($0, inherited: auth) })
            if let id { f.id = id }
            f.description = description(o["description"])
            return .folder(f)
        }
        guard let reqAny = o["request"] else { return nil }
        var r = SavedRequest(name: name, spec: request(reqAny, inherited: inherited), scripts: scripts(o["event"]))
        // Postix's own gRPC requests ride along under a key Postman ignores.
        if let g = o["postixGrpc"], let d = try? JSONSerialization.data(withJSONObject: g), let spec = try? JSONDecoder().decode(GrpcSpec.self, from: d) {
            r.spec.grpc = spec
            r.spec.method = "GRPC"
        }
        if let id { r.id = id }
        r.examples = examples(o["response"], fallback: r.spec)
        // Postman keeps a request's description on its "request"; some exports put it on the item.
        r.description = description((reqAny as? [String: Any])?["description"])
        if r.description.isEmpty { r.description = description(o["description"]) }
        if let pbb = o["protocolProfileBehavior"] as? [String: Any] {
            if let f = pbb["followRedirects"] as? Bool { r.spec.settings.followRedirects = f }
            if let s = pbb["strictSSL"] as? Bool { r.spec.settings.verifySSL = s }
        }
        return .request(r)
    }

    static func request(_ any: Any, inherited: RequestAuth) -> RequestSpec {
        var s = RequestSpec()
        // Postman follows redirects unless told not to.
        s.settings.followRedirects = true
        if let url = any as? String { s.url = url; s.auth = inherited; return s }
        guard let o = any as? [String: Any] else { return s }
        s.method = ((o["method"] as? String) ?? "GET").uppercased()
        if let u = o["url"] as? String { s.url = u } else if let u = o["url"] as? [String: Any] { s.url = text(u["raw"]) }
        s.headers = (o["header"] as? [[String: Any]] ?? []).map {
            KV(text($0["key"]), text($0["value"]), enabled: !(($0["disabled"] as? Bool) ?? false))
        }
        s.auth = auth(o["auth"]) ?? inherited
        if let b = o["body"] as? [String: Any] { s.body = body(b) }
        return s
    }

    static func body(_ b: [String: Any]) -> RequestBody {
        var body = RequestBody()
        func rows(_ any: Any?) -> [KV] {
            (any as? [[String: Any]] ?? []).map { r in
                let file = (r["type"] as? String) == "file"
                let src = r["src"].map { ($0 as? [Any])?.first.map { text($0) } ?? text($0) }
                return KV(text(r["key"]), file ? (src ?? "") : text(r["value"]),
                          enabled: !((r["disabled"] as? Bool) ?? false), isFile: file)
            }
        }
        switch b["mode"] as? String {
        case "raw":
            body.mode = .raw
            body.raw = text(b["raw"])
            let lang = (((b["options"] as? [String: Any])?["raw"] as? [String: Any])?["language"] as? String) ?? "text"
            body.language = RawLanguage(rawValue: lang) ?? .text
        case "urlencoded": body.mode = .urlencoded; body.urlencoded = rows(b["urlencoded"])
        case "formdata": body.mode = .formData; body.form = rows(b["formdata"])
        case "file":
            body.mode = .binary
            body.binaryPath = text((b["file"] as? [String: Any])?["src"])
        case "graphql":
            body.mode = .graphql
            let g = b["graphql"] as? [String: Any]
            body.graphqlQuery = text(g?["query"])
            body.graphqlVariables = text(g?["variables"])
        default: break
        }
        return body
    }

    /// nil = no auth given here (inherit); "noauth" = explicitly none.
    static func auth(_ any: Any?) -> RequestAuth? {
        guard let o = any as? [String: Any], let type = o["type"] as? String else { return nil }
        func get(_ key: String) -> String {
            let list = o[type] as? [[String: Any]] ?? []
            return text(list.first { ($0["key"] as? String) == key }?["value"])
        }
        var a = RequestAuth()
        switch type {
        case "bearer": a.type = .bearer; a.token = get("token")
        case "basic": a.type = .basic; a.username = get("username"); a.password = get("password")
        case "apikey":
            a.type = .apiKey; a.apiKey = get("key"); a.apiValue = get("value")
            a.apiInHeader = get("in") != "query"
        case "digest": a.type = .digest; a.username = get("username"); a.password = get("password")
        case "jwt":
            a.type = .jwt
            a.jwtAlgorithm = JWTAlgorithm(rawValue: get("algorithm").uppercased()) ?? .hs256
            a.jwtSecret = get("secret"); a.jwtSecretBase64 = get("isSecretBase64Encoded") == "true"
            a.jwtPrivateKey = get("privateKey")
            if !get("payload").isEmpty { a.jwtPayload = get("payload") }
            if !get("header").isEmpty { a.jwtHeader = get("header") }
            a.jwtInHeader = get("addTokenTo") != "queryParam"
            if !get("headerPrefix").isEmpty || get("addTokenTo") == "header" { a.jwtHeaderPrefix = get("headerPrefix") }
            if !get("queryParamKey").isEmpty { a.jwtQueryKey = get("queryParamKey") }
        case "ntlm":
            a.type = .ntlm; a.username = get("username"); a.password = get("password")
            a.ntlmDomain = get("domain"); a.ntlmWorkstation = get("workstation")
        case "awsv4":
            a.type = .awsV4; a.awsAccessKey = get("accessKey"); a.awsSecretKey = get("secretKey")
            if !get("region").isEmpty { a.awsRegion = get("region") }
            if !get("service").isEmpty { a.awsService = get("service") }
            a.awsSessionToken = get("sessionToken")
        case "oauth2":
            a.type = .oauth2
            switch get("grant_type") {
            case "client_credentials": a.oauthGrant = .clientCredentials
            case "password_credentials": a.oauthGrant = .password
            default: a.oauthGrant = .authorizationCode
            }
            a.oauthPKCE = get("grant_type") == "authorization_code_with_pkce" || get("grant_type").isEmpty
            a.oauthAuthURL = get("authUrl"); a.oauthTokenURL = get("accessTokenUrl")
            if !get("redirect_uri").isEmpty { a.oauthCallbackURL = get("redirect_uri") }
            a.oauthClientId = get("clientId"); a.oauthClientSecret = get("clientSecret"); a.oauthScope = get("scope")
            a.oauthClientAuthHeader = get("client_authentication") != "body"
            if !get("headerPrefix").isEmpty { a.oauthHeaderPrefix = get("headerPrefix") }
            a.username = get("username"); a.password = get("password")
        case "noauth": a.type = .none
        case "inherit": return nil
        default: return nil   // ntlm, hawk…: not supported, fall back to the parent's
        }
        return a
    }

    /// Postman's auth parameter list, keys sorted (a stable file).
    static func pairs(_ d: [String: String]) -> [[String: Any]] {
        d.keys.sorted().map { ["key": $0, "value": d[$0]!, "type": "string"] }
    }

    static func scripts(_ any: Any?) -> Scripts {
        var s = Scripts()
        for e in any as? [[String: Any]] ?? [] {
            let script = e["script"] as? [String: Any]
            let code: String
            if let lines = script?["exec"] as? [Any] { code = lines.map { text($0) }.joined(separator: "\n") } else { code = text(script?["exec"]) }
            switch e["listen"] as? String {
            case "prerequest": s.pre = code
            case "test": s.post = code
            default: break
            }
        }
        return s
    }

    static func events(_ s: Scripts) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func add(_ listen: String, _ code: String) {
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            out.append(["listen": listen, "script": ["type": "text/javascript", "exec": code.components(separatedBy: "\n")]])
        }
        add("prerequest", s.pre)
        add("test", s.post)
        return out
    }

    static func export(_ item: CollectionItem) -> [String: Any] {
        switch item {
        case .folder(let f):
            var o: [String: Any] = ["name": f.name, "id": f.id.uuidString.lowercased(), "item": f.items.map(export)]
            if !f.description.isEmpty { o["description"] = f.description }
            let ev = events(f.scripts)
            if !ev.isEmpty { o["event"] = ev }
            return o
        case .request(let r):
            var req = export(r.spec)
            if !r.description.isEmpty { req["description"] = r.description }
            var o: [String: Any] = ["name": r.name, "id": r.id.uuidString.lowercased(), "request": req]
            let ev = events(r.scripts)
            if !ev.isEmpty { o["event"] = ev }
            o["protocolProfileBehavior"] = ["followRedirects": r.spec.settings.followRedirects, "strictSSL": r.spec.settings.verifySSL]
            if !r.examples.isEmpty { o["response"] = r.examples.map(export(example:)) }
            if let g = r.spec.grpc, let d = try? JSONEncoder().encode(g), let j = try? JSONSerialization.jsonObject(with: d) { o["postixGrpc"] = j }
            return o
        }
    }

    static func export(_ s: RequestSpec) -> [String: Any] {
        func rows(_ kv: [KV]) -> [[String: Any]] {
            kv.map { v in
                var r: [String: Any] = ["key": v.key]
                if v.isFile { r["type"] = "file"; r["src"] = v.value } else { r["value"] = v.value; r["type"] = "text" }
                if !v.enabled { r["disabled"] = true }
                return r
            }
        }
        var o: [String: Any] = ["method": s.method, "url": s.url, "header": rows(s.headers).map { r -> [String: Any] in
            var h = r; h.removeValue(forKey: "type"); return h
        }]
        let a = s.auth
        switch a.type {
        case .none: o["auth"] = ["type": "noauth"]
        case .bearer: o["auth"] = ["type": "bearer", "bearer": [["key": "token", "value": a.token, "type": "string"]]]
        case .basic: o["auth"] = ["type": "basic", "basic": [["key": "username", "value": a.username, "type": "string"],
                                                           ["key": "password", "value": a.password, "type": "string"]]]
        case .apiKey: o["auth"] = ["type": "apikey", "apikey": [["key": "key", "value": a.apiKey, "type": "string"],
                                                               ["key": "value", "value": a.apiValue, "type": "string"],
                                                               ["key": "in", "value": a.apiInHeader ? "header" : "query", "type": "string"]]]
        case .digest: o["auth"] = ["type": "digest", "digest": Self.pairs(["username": a.username, "password": a.password])]
        case .jwt: o["auth"] = ["type": "jwt", "jwt": Self.pairs(["algorithm": a.jwtAlgorithm.rawValue, "secret": a.jwtSecret,
                                                                   "isSecretBase64Encoded": a.jwtSecretBase64 ? "true" : "false",
                                                                   "privateKey": a.jwtPrivateKey, "payload": a.jwtPayload, "header": a.jwtHeader,
                                                                   "addTokenTo": a.jwtInHeader ? "header" : "queryParam",
                                                                   "headerPrefix": a.jwtHeaderPrefix, "queryParamKey": a.jwtQueryKey])]
        case .ntlm: o["auth"] = ["type": "ntlm", "ntlm": Self.pairs(["username": a.username, "password": a.password,
                                                                     "domain": a.ntlmDomain, "workstation": a.ntlmWorkstation])]
        case .awsV4: o["auth"] = ["type": "awsv4", "awsv4": Self.pairs(["accessKey": a.awsAccessKey, "secretKey": a.awsSecretKey, "region": a.awsRegion,
                                                                         "service": a.awsService, "sessionToken": a.awsSessionToken])]
        case .oauth2:
            let grant: String
            switch a.oauthGrant {
            case .clientCredentials: grant = "client_credentials"
            case .password: grant = "password_credentials"
            case .authorizationCode: grant = a.oauthPKCE ? "authorization_code_with_pkce" : "authorization_code"
            }
            o["auth"] = ["type": "oauth2", "oauth2": Self.pairs(["grant_type": grant, "authUrl": a.oauthAuthURL, "accessTokenUrl": a.oauthTokenURL,
                                                                 "redirect_uri": a.oauthCallbackURL, "clientId": a.oauthClientId, "clientSecret": a.oauthClientSecret,
                                                                 "scope": a.oauthScope, "client_authentication": a.oauthClientAuthHeader ? "header" : "body",
                                                                 "headerPrefix": a.oauthHeaderPrefix, "username": a.username, "password": a.password])]
        }
        let b = s.body
        switch b.mode {
        case .none: break
        case .raw: o["body"] = ["mode": "raw", "raw": b.raw, "options": ["raw": ["language": b.language.rawValue]]]
        case .urlencoded: o["body"] = ["mode": "urlencoded", "urlencoded": rows(b.urlencoded)]
        case .formData: o["body"] = ["mode": "formdata", "formdata": rows(b.form)]
        case .binary: o["body"] = ["mode": "file", "file": ["src": b.binaryPath]]
        case .graphql: o["body"] = ["mode": "graphql", "graphql": ["query": b.graphqlQuery, "variables": b.graphqlVariables]]
        }
        return o
    }
}
