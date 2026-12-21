import Foundation

/// Collections from other tools: OpenAPI 3 and Swagger 2 (JSON or YAML), Insomnia (v4 JSON, v5 YAML) and HAR.
public enum ForeignImport {
    public struct Result {
        public var collection: RequestCollection
        public var environments: [RequestEnvironment] = []
        public var format: String
    }

    public enum Failure: Error, LocalizedError {
        case unknown, empty(String)
        public var errorDescription: String? {
            switch self {
            case .unknown: return "Not a format Postix can import (Postman, OpenAPI/Swagger, Insomnia, HAR or curl)"
            case .empty(let f): return "\(f): no requests in the file"
            }
        }
    }

    /// The file as JSON, or YAML when it isn't JSON.
    public static func document(_ data: Data) -> Any? {
        if let j = try? JSONSerialization.jsonObject(with: data) { return j }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        let head = text.prefix(4000)
        guard head.contains("openapi:") || head.contains("swagger:") || head.contains("insomnia") || head.contains("paths:") else { return nil }
        return try? YAML.parse(text)
    }

    /// nil when it isn't one of these formats; throws when it is but holds nothing usable.
    public static func importFile(_ data: Data) throws -> Result? {
        guard let o = document(data) as? [String: Any] else { return nil }
        let r: Result
        if o["openapi"] != nil || (o["swagger"] as? String)?.hasPrefix("2") == true || (o["swagger"] as? Double) == 2 { var imp = OpenAPIImport(o); r = imp.run() }
        else if o["_type"] as? String == "export", o["resources"] is [Any] { r = insomnia4(o) }
        else if (o["type"] as? String)?.hasPrefix("collection.insomnia.rest") == true { r = insomnia5(o) }
        else if let log = o["log"] as? [String: Any], log["entries"] is [Any] { r = har(log) }
        else { return nil }
        guard !r.collection.allRequests.isEmpty else { throw Failure.empty(r.format) }
        return r
    }

    // MARK: helpers

    static func str(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as Int: return String(n)
        case let d as Double: return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case let b as Bool: return b ? "true" : "false"
        default: return ""
        }
    }
    static func list(_ v: Any?) -> [[String: Any]] { (v as? [Any] ?? []).compactMap { $0 as? [String: Any] } }

    /// Insomnia's {{ _.name }} and {{name}} → {{name}}.
    static func insomniaVars(_ s: String) -> String {
        s.replacingOccurrences(of: #"\{\{\s*_\.([A-Za-z0-9_.\-]+)\s*\}\}"#, with: "{{$1}}", options: .regularExpression)
            .replacingOccurrences(of: #"\{\{\s*([A-Za-z0-9_.\-]+)\s*\}\}"#, with: "{{$1}}", options: .regularExpression)
    }

    static func appendQuery(_ url: String, _ pairs: [(String, String)]) -> String {
        guard !pairs.isEmpty else { return url }
        return url + (url.contains("?") ? "&" : "?") + pairs.map { $1.isEmpty ? $0 : "\($0)=\($1)" }.joined(separator: "&")
    }

    static func language(_ mime: String, _ text: String) -> RawLanguage { RequestSpec.language(contentType: mime.lowercased(), text: text) }

    static func flatEnv(_ data: Any?, prefix: String = "") -> [EnvVariable] {
        guard let d = data as? [String: Any] else { return [] }
        return d.keys.sorted().flatMap { k -> [EnvVariable] in
            if let nested = d[k] as? [String: Any] { return flatEnv(nested, prefix: prefix + k + ".") }
            return [EnvVariable(prefix + k, insomniaVars(str(d[k])))]
        }
    }

    // MARK: Insomnia v4 (JSON export)

    static func insomniaAuth(_ a: [String: Any]?) -> RequestAuth {
        var r = RequestAuth()
        guard let a, a["disabled"] as? Bool != true else { return r }
        let s: (String) -> String = { insomniaVars(str(a[$0])) }
        switch str(a["type"]) {
        case "bearer": r.type = .bearer; r.token = s("token")
        case "basic": r.type = .basic; r.username = s("username"); r.password = s("password")
        case "digest": r.type = .digest; r.username = s("username"); r.password = s("password")
        case "apikey": r.type = .apiKey; r.apiKey = s("key"); r.apiValue = s("value"); r.apiInHeader = str(a["addTo"]) != "queryParams"
        case "iam":
            r.type = .awsV4; r.awsAccessKey = s("accessKeyId"); r.awsSecretKey = s("secretAccessKey"); r.awsSessionToken = s("sessionToken")
            if !s("region").isEmpty { r.awsRegion = s("region") }
            if !s("service").isEmpty { r.awsService = s("service") }
        case "oauth2":
            r.type = .oauth2
            switch str(a["grantType"]) {
            case "client_credentials": r.oauthGrant = .clientCredentials
            case "password": r.oauthGrant = .password
            default: r.oauthGrant = .authorizationCode
            }
            r.oauthAuthURL = s("authorizationUrl"); r.oauthTokenURL = s("accessTokenUrl"); r.oauthClientId = s("clientId")
            r.oauthClientSecret = s("clientSecret"); r.oauthScope = s("scope"); r.username = s("username"); r.password = s("password")
            if !s("redirectUrl").isEmpty { r.oauthCallbackURL = s("redirectUrl") }
            r.oauthPKCE = a["usePkce"] as? Bool ?? true
            r.oauthClientAuthHeader = str(a["credentialsInBody"]) != "true"
        default: break
        }
        return r
    }

    static func insomniaRequest(_ o: [String: Any]) -> SavedRequest {
        var s = RequestSpec()
        s.method = str(o["method"]).isEmpty ? "GET" : str(o["method"]).uppercased()
        let params = list(o["parameters"]).filter { $0["disabled"] as? Bool != true }.map { (insomniaVars(str($0["name"])), insomniaVars(str($0["value"]))) }
        s.url = appendQuery(insomniaVars(str(o["url"])), params)
        s.headers = list(o["headers"]).filter { !str($0["name"]).isEmpty }
            .map { KV(insomniaVars(str($0["name"])), insomniaVars(str($0["value"])), enabled: $0["disabled"] as? Bool != true) }
        s.auth = insomniaAuth(o["authentication"] as? [String: Any])
        if let b = o["body"] as? [String: Any] {
            let mime = str(b["mimeType"]).lowercased()
            let fields = list(b["params"])
            if mime.contains("x-www-form-urlencoded") {
                s.body.mode = .urlencoded
                s.body.urlencoded = fields.map { KV(insomniaVars(str($0["name"])), insomniaVars(str($0["value"])), enabled: $0["disabled"] as? Bool != true) }
            } else if mime.contains("multipart/form-data") {
                s.body.mode = .formData
                s.body.form = fields.map { f in
                    let isFile = str(f["type"]) == "file"
                    return KV(insomniaVars(str(f["name"])), isFile ? str(f["fileName"]) : insomniaVars(str(f["value"])), enabled: f["disabled"] as? Bool != true, isFile: isFile)
                }
            } else if mime.contains("graphql") {
                s.body.mode = .graphql
                if let j = try? JSONSerialization.jsonObject(with: Data(str(b["text"]).utf8)) as? [String: Any] {
                    s.body.graphqlQuery = str(j["query"])
                    if let v = j["variables"], !(v is NSNull), let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]) {
                        s.body.graphqlVariables = String(decoding: d, as: UTF8.self)
                    }
                }
            } else if !str(b["text"]).isEmpty {
                s.body.mode = .raw
                s.body.raw = insomniaVars(str(b["text"]))
                s.body.language = language(mime, s.body.raw)
                s.headers.removeAll { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame && $0.value.lowercased() == mime && mime.contains("json") }
            } else if mime == "application/octet-stream", !str(b["fileName"]).isEmpty {
                s.body.mode = .binary; s.body.binaryPath = str(b["fileName"])
            }
        }
        let name = str(o["name"]).isEmpty ? "\(s.method) \(s.url)" : str(o["name"])
        return SavedRequest(name: name, spec: s)
    }

    static func insomnia4(_ o: [String: Any]) -> Result {
        let res = list(o["resources"])
        let workspace = res.first { str($0["_type"]) == "workspace" }
        let rootId = str(workspace?["_id"])
        var children: [String: [[String: Any]]] = [:]
        for r in res { children[str(r["parentId"]), default: []].append(r) }
        func sortKey(_ r: [String: Any]) -> Double { (r["metaSortKey"] as? Double) ?? Double(r["metaSortKey"] as? Int ?? 0) }
        func items(_ parent: String, depth: Int = 0) -> [CollectionItem] {
            guard depth < 40 else { return [] }
            return (children[parent] ?? []).sorted { sortKey($0) < sortKey($1) }.compactMap { r in
                switch str(r["_type"]) {
                case "request": return .request(insomniaRequest(r))
                case "request_group": return .folder(Folder(name: str(r["name"]), items: items(str(r["_id"]), depth: depth + 1)))
                default: return nil
                }
            }
        }
        var top = items(rootId)
        if rootId.isEmpty || top.isEmpty {
            // No workspace record: start from the groups and requests nobody else contains.
            let ids = Set(res.map { str($0["_id"]) })
            top = res.filter { ["request", "request_group"].contains(str($0["_type"])) && !ids.contains(str($0["parentId"])) }
                .sorted { sortKey($0) < sortKey($1) }
                .compactMap { r in str(r["_type"]) == "request" ? .request(insomniaRequest(r)) : .folder(Folder(name: str(r["name"]), items: items(str(r["_id"])))) }
        }
        var c = RequestCollection(name: str(workspace?["name"]).isEmpty ? "Insomnia" : str(workspace?["name"]), items: top)
        let envs = res.filter { str($0["_type"]) == "environment" }
        let envIds = Set(envs.map { str($0["_id"]) })
        let base = envs.first { env in str(env["parentId"]) == rootId || (!envIds.contains(str(env["parentId"])) && str(env["parentId"]).hasPrefix("wrk")) }
        if let base { c.variables = flatEnv(base["data"]).map { KV($0.key, $0.value) } }
        let subs = envs.filter { base != nil && str($0["parentId"]) == str(base?["_id"]) }
            .map { RequestEnvironment(name: str($0["name"]), values: flatEnv($0["data"])) }
        return Result(collection: c, environments: subs, format: "Insomnia")
    }

    // MARK: Insomnia v5 (YAML)

    static func insomnia5(_ o: [String: Any]) -> Result {
        func items(_ list: [[String: Any]], depth: Int = 0) -> [CollectionItem] {
            guard depth < 40 else { return [] }
            return list.compactMap { r in
                if let kids = r["children"] as? [Any] {
                    return .folder(Folder(name: str(r["name"]), items: items(kids.compactMap { $0 as? [String: Any] }, depth: depth + 1)))
                }
                guard r["url"] != nil || r["method"] != nil else { return nil }
                return .request(insomniaRequest(r))
            }
        }
        var c = RequestCollection(name: str(o["name"]).isEmpty ? "Insomnia" : str(o["name"]), items: items(list(o["collection"])))
        var envs: [RequestEnvironment] = []
        if let e = o["environments"] as? [String: Any] {
            c.variables = flatEnv(e["data"]).map { KV($0.key, $0.value) }
            envs = list(e["subEnvironments"]).map { RequestEnvironment(name: str($0["name"]), values: flatEnv($0["data"])) }
        }
        return Result(collection: c, environments: envs, format: "Insomnia")
    }

    // MARK: HAR

    static func har(_ log: [String: Any]) -> Result {
        let skip: Set<String> = ["content-length", "accept-encoding", "host", "connection"]
        let requests: [CollectionItem] = list(log["entries"]).compactMap { e in
            guard let r = e["request"] as? [String: Any], !str(r["url"]).isEmpty else { return nil }
            var s = RequestSpec()
            s.method = str(r["method"]).isEmpty ? "GET" : str(r["method"]).uppercased()
            s.url = str(r["url"])
            s.headers = list(r["headers"]).filter { !str($0["name"]).hasPrefix(":") && !skip.contains(str($0["name"]).lowercased()) }
                .map { KV(str($0["name"]), str($0["value"])) }
            if let p = r["postData"] as? [String: Any] {
                let mime = str(p["mimeType"]).lowercased()
                let params = list(p["params"])
                if mime.contains("multipart/form-data"), !params.isEmpty {
                    s.body.mode = .formData
                    s.body.form = params.map { KV(str($0["name"]), $0["fileName"] != nil ? str($0["fileName"]) : str($0["value"]), isFile: $0["fileName"] != nil) }
                    s.headers.removeAll { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }
                } else if mime.contains("x-www-form-urlencoded") {
                    s.body.mode = .urlencoded
                    s.body.urlencoded = !params.isEmpty ? params.map { KV(str($0["name"]), str($0["value"])) } : (RequestSpec.formPairs(str(p["text"])) ?? [])
                } else if !str(p["text"]).isEmpty {
                    s.body.mode = .raw; s.body.raw = str(p["text"]); s.body.language = language(mime, s.body.raw)
                }
            }
            let path = URLComponents(string: s.url)?.path ?? s.url
            return .request(SavedRequest(name: "\(s.method) \(path.isEmpty ? "/" : path)", spec: s))
        }
        let title = str(list(log["pages"]).first?["title"])
        return Result(collection: RequestCollection(name: title.isEmpty ? "HAR import" : title, items: requests), format: "HAR")
    }
}

// MARK: OpenAPI 3 / Swagger 2

struct OpenAPIImport {
    let root: [String: Any]
    let swagger2: Bool
    var variables: [String: String] = [:]
    var variableOrder: [String] = []

    init(_ root: [String: Any]) {
        self.root = root
        swagger2 = root["swagger"] != nil && root["openapi"] == nil
    }

    static let methods = ["get", "post", "put", "patch", "delete", "head", "options"]
    final class Budget { var left = 0 }
    let budget = Budget()

    mutating func addVar(_ name: String, _ value: String) {
        if variables[name] == nil { variableOrder.append(name); variables[name] = value }
        else if variables[name]!.isEmpty, !value.isEmpty { variables[name] = value }
    }

    /// Follows "$ref": "#/…" inside the file (a few levels deep at most).
    func deref(_ v: Any?, depth: Int = 0) -> [String: Any]? {
        guard var o = v as? [String: Any] else { return nil }
        var d = depth
        while let ref = o["$ref"] as? String, d < 12 {
            guard ref.hasPrefix("#/") else { return [:] }
            var cur: Any? = root
            for part in ref.dropFirst(2).split(separator: "/") {
                let key = part.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
                cur = (cur as? [String: Any])?[key]
            }
            guard let next = cur as? [String: Any] else { return [:] }
            o = next; d += 1
        }
        return o
    }

    /// A sample value for a schema: its example, default or enum, else made from its type.
    func sample(_ schemaAny: Any?, depth: Int = 0) -> Any {
        // Each sample may visit 20 000 schema nodes at most: aliases or $refs that fan out ("billion laughs")
        // would otherwise make millions.
        if depth == 0 { budget.left = 20_000 }
        budget.left -= 1
        guard budget.left > 0, depth < 8, let s = deref(schemaAny) else { return NSNull() }
        if let e = s["example"] { return e }
        if let e = s["default"] { return e }
        if let e = (s["enum"] as? [Any])?.first { return e }
        if let all = s["allOf"] as? [Any] {
            var merged: [String: Any] = [:]
            for part in all { if let o = sample(part, depth: depth + 1) as? [String: Any] { merged.merge(o) { a, _ in a } } }
            return merged
        }
        if let one = (s["oneOf"] as? [Any] ?? s["anyOf"] as? [Any])?.first { return sample(one, depth: depth + 1) }
        var type = s["type"] as? String ?? ""
        if let types = s["type"] as? [Any] { type = types.compactMap { $0 as? String }.first { $0 != "null" } ?? "" }
        if type.isEmpty { type = s["properties"] != nil ? "object" : s["items"] != nil ? "array" : "string" }
        switch type {
        case "object":
            var o: [String: Any] = [:]
            for (k, v) in s["properties"] as? [String: Any] ?? [:] { o[k] = sample(v, depth: depth + 1) }
            return o
        case "array": return [sample(s["items"], depth: depth + 1)]
        case "integer": return 0
        case "number": return 0
        case "boolean": return true
        default:
            switch s["format"] as? String ?? "" {
            case "date-time": return "2024-01-01T00:00:00Z"
            case "date": return "2024-01-01"
            case "email": return "user@example.com"
            case "uuid": return "3fa85f64-5717-4562-b3fc-2c963f66afa6"
            case "uri", "url": return "https://example.com"
            case "binary": return ""
            default: return "string"
            }
        }
    }

    static func json(_ v: Any) -> String {
        if let s = v as? String { return s }
        guard JSONSerialization.isValidJSONObject(v) || v is [Any] || v is [String: Any],
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return ForeignImport.str(v) }
        return String(decoding: d, as: UTF8.self)
    }

    func baseURL() -> String {
        if swagger2 {
            let host = ForeignImport.str(root["host"])
            let scheme = (root["schemes"] as? [Any])?.first.map { ForeignImport.str($0) } ?? "https"
            let base = ForeignImport.str(root["basePath"])
            return host.isEmpty ? base : "\(scheme)://\(host)\(base == "/" ? "" : base)"
        }
        guard let server = ForeignImport.list(root["servers"]).first else { return "" }
        var url = ForeignImport.str(server["url"])
        for (k, v) in server["variables"] as? [String: Any] ?? [:] {
            url = url.replacingOccurrences(of: "{\(k)}", with: ForeignImport.str((v as? [String: Any])?["default"]))
        }
        if url.hasSuffix("/") { url.removeLast() }
        return url
    }

    /// The first security scheme the operation (or the file) asks for, as Postix auth.
    mutating func auth(_ op: [String: Any]) -> RequestAuth {
        var a = RequestAuth()
        let requirements = ForeignImport.list(op["security"] ?? root["security"])
        guard let name = requirements.first?.keys.sorted().first else { return a }
        let schemes = swagger2 ? root["securityDefinitions"] as? [String: Any] : (root["components"] as? [String: Any])?["securitySchemes"] as? [String: Any]
        guard let s = deref(schemes?[name]) else { return a }
        let scopes = (requirements.first?[name] as? [Any] ?? []).map { ForeignImport.str($0) }.joined(separator: " ")
        switch ForeignImport.str(s["type"]).lowercased() {
        case "http":
            if ForeignImport.str(s["scheme"]).lowercased() == "basic" { a.type = .basic; a.username = "{{username}}"; a.password = "{{password}}"; addVar("username", ""); addVar("password", "") }
            else if ForeignImport.str(s["scheme"]).lowercased() == "digest" { a.type = .digest; a.username = "{{username}}"; a.password = "{{password}}"; addVar("username", ""); addVar("password", "") }
            else { a.type = .bearer; a.token = "{{bearerToken}}"; addVar("bearerToken", "") }
        case "basic": a.type = .basic; a.username = "{{username}}"; a.password = "{{password}}"; addVar("username", ""); addVar("password", "")
        case "apikey":
            a.type = .apiKey; a.apiKey = ForeignImport.str(s["name"]); a.apiValue = "{{apiKey}}"; a.apiInHeader = ForeignImport.str(s["in"]) != "query"
            addVar("apiKey", "")
        case "oauth2":
            a.type = .oauth2
            a.oauthClientId = "{{clientId}}"; a.oauthClientSecret = "{{clientSecret}}"; addVar("clientId", ""); addVar("clientSecret", "")
            if swagger2 {
                a.oauthAuthURL = ForeignImport.str(s["authorizationUrl"]); a.oauthTokenURL = ForeignImport.str(s["tokenUrl"])
                switch ForeignImport.str(s["flow"]) {
                case "application": a.oauthGrant = .clientCredentials
                case "password": a.oauthGrant = .password
                default: a.oauthGrant = .authorizationCode
                }
            } else {
                let flows = s["flows"] as? [String: Any] ?? [:]
                if let f = flows["authorizationCode"] as? [String: Any] {
                    a.oauthGrant = .authorizationCode; a.oauthAuthURL = ForeignImport.str(f["authorizationUrl"]); a.oauthTokenURL = ForeignImport.str(f["tokenUrl"])
                } else if let f = flows["clientCredentials"] as? [String: Any] {
                    a.oauthGrant = .clientCredentials; a.oauthTokenURL = ForeignImport.str(f["tokenUrl"])
                } else if let f = flows["password"] as? [String: Any] {
                    a.oauthGrant = .password; a.oauthTokenURL = ForeignImport.str(f["tokenUrl"])
                }
            }
            a.oauthScope = scopes
            if a.oauthGrant == .password { a.username = "{{username}}"; a.password = "{{password}}"; addVar("username", ""); addVar("password", "") }
        default: break
        }
        return a
    }

    mutating func request(path: String, method: String, op: [String: Any], shared: [Any]) -> SavedRequest {
        var s = RequestSpec()
        s.method = method.uppercased()
        // Path parameters {id} become {{id}}.
        let urlPath = path.replacingOccurrences(of: #"\{([^}/]+)\}"#, with: "{{$1}}", options: .regularExpression)
        var params: [String: [String: Any]] = [:]
        var order: [String] = []
        for p in (shared + (op["parameters"] as? [Any] ?? [])) {
            guard let p = deref(p) else { continue }
            let key = "\(ForeignImport.str(p["in"])):\(ForeignImport.str(p["name"]))"
            if params[key] == nil { order.append(key) }
            params[key] = p
        }
        var query: [(String, String)] = []
        var form: [KV] = []
        var formIsMultipart = false
        for key in order {
            let p = params[key]!
            let name = ForeignImport.str(p["name"])
            let required = p["required"] as? Bool ?? false
            // A real value only: the parameter's own example, then its schema's example, default or first enum value.
            // Type placeholders ("string", 0) are not values, so those stay empty, like Postman leaves them for you to fill.
            let schema = deref(p["schema"])
            let example = p["example"] ?? (p["examples"] as? [String: Any])?.values.first.flatMap { ($0 as? [String: Any])?["value"] }
                ?? schema?["example"] ?? schema?["default"] ?? (schema?["enum"] as? [Any])?.first
                ?? (swagger2 ? (p["default"] ?? (p["enum"] as? [Any])?.first) : nil)
            let value = example.flatMap { ($0 is [Any] || $0 is [String: Any] || $0 is NSNull) ? nil : ForeignImport.str($0) } ?? ""
            switch ForeignImport.str(p["in"]) {
            case "path": addVar(name, value)
            case "query": if required || example != nil { query.append((name, value.isEmpty ? "" : value)) }
            case "header":
                if !["accept", "content-type", "authorization"].contains(name.lowercased()) { s.headers.append(KV(name, value, enabled: required)) }
            case "formData":
                let isFile = ForeignImport.str(p["type"]) == "file"
                formIsMultipart = formIsMultipart || isFile
                form.append(KV(name, isFile ? "" : value, enabled: true, isFile: isFile))
            case "body":
                s.body.mode = .raw; s.body.language = .json
                s.body.raw = Self.json(sample(p["schema"]))
            default: break
            }
        }
        // "name=" even when empty: a required parameter shows up as a slot to fill in.
        s.url = "{{baseUrl}}" + urlPath + (query.isEmpty ? "" : "?" + query.map { "\($0)=\($1)" }.joined(separator: "&"))
        if !form.isEmpty {
            let consumes = (op["consumes"] as? [Any] ?? root["consumes"] as? [Any] ?? []).map { ForeignImport.str($0) }
            if formIsMultipart || consumes.contains("multipart/form-data") { s.body.mode = .formData; s.body.form = form }
            else { s.body.mode = .urlencoded; s.body.urlencoded = form }
        }
        if let rb = deref(op["requestBody"]), let content = rb["content"] as? [String: Any] {
            let types = content.keys.sorted()
            let pick = types.first { $0.contains("json") } ?? types.first { $0.contains("x-www-form-urlencoded") }
                ?? types.first { $0.contains("multipart") } ?? types.first { $0.contains("xml") } ?? types.first
            if let mime = pick, let media = content[mime] as? [String: Any] {
                let example = media["example"] ?? (media["examples"] as? [String: Any]).flatMap { ex in ex.keys.sorted().first.flatMap { deref(ex[$0])?["value"] } }
                let value = example ?? sample(media["schema"])
                if mime.contains("x-www-form-urlencoded") || mime.contains("multipart") {
                    let schema = deref(media["schema"])
                    let props = (schema?["properties"] as? [String: Any] ?? [:])
                    let rows = props.keys.sorted().map { k -> KV in
                        let ps = deref(props[k])
                        let isFile = ForeignImport.str(ps?["format"]) == "binary"
                        let v = (value as? [String: Any])?[k] ?? sample(props[k])
                        return KV(k, isFile ? "" : ForeignImport.str(v), isFile: isFile && mime.contains("multipart"))
                    }
                    if mime.contains("multipart") { s.body.mode = .formData; s.body.form = rows } else { s.body.mode = .urlencoded; s.body.urlencoded = rows }
                } else {
                    s.body.mode = .raw
                    s.body.raw = Self.json(value)
                    s.body.language = mime.contains("json") ? .json : mime.contains("xml") ? .xml : mime.contains("html") ? .html : .text
                    if !mime.contains("json"), !mime.contains("xml"), !mime.contains("text/plain") { s.headers.append(KV("Content-Type", mime)) }
                }
            }
        }
        s.auth = auth(op)
        let name = [op["summary"], op["operationId"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "\(s.method) \(path)"
        return SavedRequest(name: name, spec: s)
    }

    mutating func run() -> ForeignImport.Result {
        let info = root["info"] as? [String: Any]
        let title = ForeignImport.str(info?["title"])
        addVar("baseUrl", baseURL())
        var byTag: [String: [SavedRequest]] = [:]
        var loose: [SavedRequest] = []
        let paths = root["paths"] as? [String: Any] ?? [:]
        for path in paths.keys.sorted() {
            guard let item = deref(paths[path]) else { continue }
            let shared = item["parameters"] as? [Any] ?? []
            for m in Self.methods {
                guard let op = item[m] as? [String: Any] else { continue }
                let r = request(path: path, method: m, op: op, shared: shared)
                if let tag = (op["tags"] as? [Any])?.first.map({ ForeignImport.str($0) }), !tag.isEmpty { byTag[tag, default: []].append(r) }
                else { loose.append(r) }
            }
        }
        let declared = ForeignImport.list(root["tags"]).map { ForeignImport.str($0["name"]) }
        let tagOrder = declared.filter { byTag[$0] != nil } + byTag.keys.filter { !declared.contains($0) }.sorted()
        var items: [CollectionItem] = tagOrder.map { .folder(Folder(name: $0, items: byTag[$0]!.map { .request($0) })) }
        items += loose.map { .request($0) }
        let vars = variableOrder.map { KV($0, variables[$0] ?? "") }
        return ForeignImport.Result(collection: RequestCollection(name: title.isEmpty ? (swagger2 ? "Swagger" : "OpenAPI") : title, variables: vars, items: items),
                                    format: swagger2 ? "Swagger 2" : "OpenAPI")
    }
}
