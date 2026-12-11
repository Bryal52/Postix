import Foundation

/// A key/value row of a Postman-style table (query params, headers, form fields).
public struct KV: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var key: String
    public var value: String
    public var enabled = true
    /// form-data only: `value` is a file path.
    public var isFile = false

    public init(_ key: String = "", _ value: String = "", enabled: Bool = true, isFile: Bool = false) {
        self.key = key; self.value = value; self.enabled = enabled; self.isFile = isFile
    }
}

public enum AuthType: String, Codable, CaseIterable, Sendable {
    case none, bearer, basic, apiKey

    public var title: String {
        switch self {
        case .none: return "No Auth"
        case .bearer: return "Bearer Token"
        case .basic: return "Basic Auth"
        case .apiKey: return "API Key"
        }
    }
}

public struct RequestAuth: Codable, Equatable, Sendable {
    public var type = AuthType.none
    public var token = ""
    public var username = ""
    public var password = ""
    public var apiKey = ""
    public var apiValue = ""
    /// API Key goes into a header (true) or the query string (false).
    public var apiInHeader = true
    public init() {}
}

public enum BodyMode: String, Codable, CaseIterable, Sendable {
    case none, formData, urlencoded, raw, binary, graphql

    public var title: String {
        switch self {
        case .none: return "none"
        case .formData: return "form-data"
        case .urlencoded: return "x-www-form-urlencoded"
        case .raw: return "raw"
        case .binary: return "binary"
        case .graphql: return "GraphQL"
        }
    }
}

public enum RawLanguage: String, Codable, CaseIterable, Sendable {
    case text, javascript, json, html, xml

    public var title: String {
        switch self {
        case .text: return "Text"
        case .javascript: return "JavaScript"
        case .json: return "JSON"
        case .html: return "HTML"
        case .xml: return "XML"
        }
    }

    var contentType: String {
        switch self {
        case .text: return "text/plain"
        case .javascript: return "application/javascript"
        case .json: return "application/json"
        case .html: return "text/html"
        case .xml: return "application/xml"
        }
    }
}

public struct RequestBody: Codable, Equatable, Sendable {
    public var mode = BodyMode.none
    public var raw = ""
    public var language = RawLanguage.json
    public var form: [KV] = []
    public var urlencoded: [KV] = []
    public var binaryPath = ""
    public var graphqlQuery = ""
    public var graphqlVariables = ""
    public init() {}
}

public struct RequestSettings: Codable, Equatable, Sendable {
    public var verifySSL = true
    public var followRedirects = false
    /// Seconds; nil = 30.
    public var timeout: Double?
    public init() {}
}

/// A request as Postman shows it: method, URL, params, auth, headers, body, settings.
public struct RequestSpec: Codable, Equatable, Sendable {
    public var method = "GET"
    public var url = ""
    public var headers: [KV] = []
    public var auth = RequestAuth()
    public var body = RequestBody()
    public var settings = RequestSettings()

    public init() {}

    public static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    // MARK: Import from curl

    public init(curl: String) throws {
        let t = try CurlParser.parseTemplate(curl, readFiles: false)
        method = t.method
        url = t.url
        var hs = t.headers
        func header(_ name: String) -> String? { hs.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }

        if let a = t.basicAuth {
            auth.type = .basic
            let parts = a.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            auth.username = String(parts.first ?? "")
            auth.password = parts.count > 1 ? String(parts[1]) : ""
        }

        if let path = t.bodyFile {
            body.mode = .binary
            body.binaryPath = path
        } else if !t.formFields.isEmpty {
            body.mode = .formData
            body.form = t.formFields.map { KV($0.name, $0.value, isFile: $0.isFile) }
            hs.removeAll { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame && $0.value.lowercased().hasPrefix("multipart/") }
        } else if let data = t.body {
            let type = header("Content-Type")?.lowercased() ?? ""
            if let text = String(data: data, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksJSON = (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) && (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil
                if looksJSON, type == "application/x-www-form-urlencoded" {
                    // curl's default type for -d, not what the JSON body means: let raw JSON set its own.
                    hs.removeAll { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
                }
                if !looksJSON, type.contains("x-www-form-urlencoded"), let pairs = Self.formPairs(text) {
                    body.mode = .urlencoded
                    body.urlencoded = pairs
                } else {
                    body.mode = .raw
                    body.raw = text
                    body.language = Self.language(contentType: type, text: text)
                }
            } else {
                body.mode = .raw
                body.raw = String(decoding: data, as: UTF8.self)
                body.language = .text
            }
        }

        // Content-Length / Accept-Encoding stay visible, switched off: macOS sets them itself.
        headers = hs.map { KV($0.name, $0.value) } + t.droppedHeaders.map { KV($0.name, $0.value, enabled: false) }
        settings.verifySSL = !t.insecure
        settings.followRedirects = t.followRedirects
        settings.timeout = t.timeout
    }

    static func formPairs(_ text: String) -> [KV]? {
        guard !text.isEmpty, !text.contains("\n"),
              text.split(separator: "&").allSatisfy({ $0.contains("=") }) else { return nil }
        let pairs = text.split(separator: "&", omittingEmptySubsequences: true).map { part -> KV in
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ s: Substring) -> String {
                let plus = s.replacingOccurrences(of: "+", with: " ")
                return plus.removingPercentEncoding ?? plus
            }
            return KV(decode(kv[0]), kv.count > 1 ? decode(kv[1]) : "")
        }
        return pairs.isEmpty ? nil : pairs
    }

    static func language(contentType: String, text: String) -> RawLanguage {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if contentType.contains("json") || t.hasPrefix("{") || t.hasPrefix("[") { return .json }
        if contentType.contains("xml") || t.hasPrefix("<?xml") { return .xml }
        if contentType.contains("html") || t.lowercased().hasPrefix("<!doctype html") || t.lowercased().hasPrefix("<html") { return .html }
        if contentType.contains("javascript") { return .javascript }
        return .text
    }

    // MARK: Query params ⇄ URL

    /// The URL's query as rows (values kept as written, like Postman).
    public var params: [KV] {
        get {
            guard let q = url.firstIndex(of: "?") else { return [] }
            var query = String(url[url.index(after: q)...])
            if let hash = query.firstIndex(of: "#") { query = String(query[..<hash]) }
            return query.split(separator: "&", omittingEmptySubsequences: true).map { part in
                let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return KV(String(kv[0]), kv.count > 1 ? String(kv[1]) : "")
            }
        }
        set {
            var base = url
            var hash = ""
            if let h = base.firstIndex(of: "#") { hash = String(base[h...]); base = String(base[..<h]) }
            if let q = base.firstIndex(of: "?") { base = String(base[..<q]) }
            let query = newValue.filter { $0.enabled && !($0.key.isEmpty && $0.value.isEmpty) }
                .map { $0.value.isEmpty && $0.key.isEmpty ? "" : "\($0.key)=\($0.value)" }
                .joined(separator: "&")
            url = base + (query.isEmpty ? "" : "?" + query) + hash
        }
    }

    // MARK: Build

    /// Keeps {{variables}} for later; percent-encodes everything else that a form value needs.
    static func formEncode(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~{}$")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func jsonString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        let arr = String(decoding: data, as: UTF8.self)
        return String(arr.dropFirst().dropLast())
    }

    /// The request ready for scripts and {{variables}}.
    public func template() throws -> CurlTemplate {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        var hs = headers.filter { $0.enabled && !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { Header($0.key.trimmingCharacters(in: .whitespaces), $0.value) }
        func has(_ n: String) -> Bool { hs.contains { $0.name.caseInsensitiveCompare(n) == .orderedSame } }

        var basic: String?
        switch auth.type {
        case .none: break
        case .bearer: if !has("Authorization") { hs.append(Header("Authorization", "Bearer \(auth.token)")) }
        case .basic: basic = "\(auth.username):\(auth.password)"
        case .apiKey:
            let key = auth.apiKey.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                if auth.apiInHeader { if !has(key) { hs.append(Header(key, auth.apiValue)) } }
                else { u += (u.contains("?") ? "&" : "?") + "\(key)=\(Self.formEncode(auth.apiValue))" }
            }
        }

        var data: Data?
        switch body.mode {
        case .none: break
        case .raw:
            data = Data(body.raw.utf8)
            if !has("Content-Type") { hs.append(Header("Content-Type", body.language.contentType)) }
        case .urlencoded:
            data = Data(body.urlencoded.filter { $0.enabled && !$0.key.isEmpty }
                .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }.joined(separator: "&").utf8)
            if !has("Content-Type") { hs.append(Header("Content-Type", "application/x-www-form-urlencoded")) }
        case .formData:
            let boundary = "----PostixBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            var b = Data()
            for f in body.form where f.enabled && !f.key.isEmpty {
                b.append(Data("--\(boundary)\r\n".utf8))
                if f.isFile {
                    let path = (f.value as NSString).expandingTildeInPath
                    guard let file = FileManager.default.contents(atPath: path) else { throw CurlParseError.unreadableFile(f.value) }
                    b.append(Data("Content-Disposition: form-data; name=\"\(f.key)\"; filename=\"\((path as NSString).lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
                    b.append(file)
                } else {
                    b.append(Data("Content-Disposition: form-data; name=\"\(f.key)\"\r\n\r\n".utf8))
                    b.append(Data(f.value.utf8))
                }
                b.append(Data("\r\n".utf8))
            }
            b.append(Data("--\(boundary)--\r\n".utf8))
            data = b
            hs.removeAll { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            hs.append(Header("Content-Type", "multipart/form-data; boundary=\(boundary)"))
        case .binary:
            let path = (body.binaryPath as NSString).expandingTildeInPath
            if !path.isEmpty {
                guard let file = FileManager.default.contents(atPath: path) else { throw CurlParseError.unreadableFile(body.binaryPath) }
                data = file
            }
        case .graphql:
            let vars = body.graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines)
            data = Data("{\"query\":\(Self.jsonString(body.graphqlQuery)),\"variables\":\(vars.isEmpty ? "{}" : vars)}".utf8)
            if !has("Content-Type") { hs.append(Header("Content-Type", "application/json")) }
        }
        hs.removeAll { ["content-length", "accept-encoding"].contains($0.name.lowercased()) }

        guard !u.isEmpty else { throw CurlParseError.noURL }
        var t = CurlTemplate(url: u, method: method.uppercased(), headers: hs, body: data)
        t.basicAuth = basic
        t.insecure = !settings.verifySSL
        t.followRedirects = settings.followRedirects
        t.timeout = settings.timeout
        return t
    }

    // MARK: Export

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The request as a curl command (for copying and for history).
    public func curlString() -> String {
        // A URL starting with "-" would be read by curl as an option (e.g. -o writes a file).
        var lines = ["curl " + (url.hasPrefix("-") ? "--url " : "") + Self.quote(url)]
        let hasBody = body.mode != .none
        if !((method == "GET" && !hasBody) || (method == "POST" && hasBody)) {
            // Quoted: a method from an imported file like "GET; rm -rf ~" must stay one word in the shell.
            lines.append("-X " + (CurlTemplate.isToken(method) ? method : Self.quote(method)))
        }
        for h in headers where h.enabled && !h.key.isEmpty { lines.append("-H " + Self.quote("\(h.key): \(h.value)")) }
        switch auth.type {
        case .none: break
        case .bearer: lines.append("-H " + Self.quote("Authorization: Bearer \(auth.token)"))
        case .basic: lines.append("-u " + Self.quote("\(auth.username):\(auth.password)"))
        case .apiKey:
            if auth.apiInHeader, !auth.apiKey.isEmpty { lines.append("-H " + Self.quote("\(auth.apiKey): \(auth.apiValue)")) }
        }
        func hasHeader(_ n: String) -> Bool { headers.contains { $0.enabled && $0.key.caseInsensitiveCompare(n) == .orderedSame } }
        switch body.mode {
        case .none: break
        case .raw:
            if !hasHeader("Content-Type") { lines.append("-H " + Self.quote("Content-Type: \(body.language.contentType)")) }
            lines.append("--data-raw " + Self.quote(body.raw))
        case .urlencoded:
            for f in body.urlencoded where f.enabled && !f.key.isEmpty {
                lines.append("--data-urlencode " + Self.quote("\(f.key)=\(f.value)"))
            }
        case .formData:
            for f in body.form where f.enabled && !f.key.isEmpty {
                // Text fields go as --form-string: with -F, a value starting with @ or < makes curl read a local file.
                lines.append(f.isFile ? "-F " + Self.quote("\(f.key)=@\(f.value)") : "--form-string " + Self.quote("\(f.key)=\(f.value)"))
            }
        case .binary:
            if !body.binaryPath.isEmpty { lines.append("--data-binary " + Self.quote("@" + body.binaryPath)) }
        case .graphql:
            if !hasHeader("Content-Type") { lines.append("-H " + Self.quote("Content-Type: application/json")) }
            let vars = body.graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("--data-raw " + Self.quote("{\"query\":\(Self.jsonString(body.graphqlQuery)),\"variables\":\(vars.isEmpty ? "{}" : vars)}"))
        }
        if !settings.verifySSL { lines.append("-k") }
        if settings.followRedirects { lines.append("-L") }
        if let t = settings.timeout { lines.append("-m \(t.formatted(.number.grouping(.never)))") }
        return lines.joined(separator: " \\\n  ")
    }

    /// A pasted curl may have lost its line breaks (single-line field): "\ " left between flags is just a space.
    /// A curl pasted or imported by hand: line breaks fixed, a JSON body beautified (as Postman's Beautify).
    public init(pastedCurl text: String) throws {
        try self.init(curl: Self.normalizePastedCurl(text))
        if body.mode == .raw, body.language == .json { body.raw = JSONFormat.pretty(body.raw) }
    }

    public static func normalizePastedCurl(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\\[ \t]*\r?\n"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=\s)\\[ \t]+(?=-|'|"|$)"#, with: " ", options: .regularExpression)
        return t
    }

    /// Headers that go out without being in the table (Postman's "hidden" headers):
    /// what Authorization and Body add, plus what macOS sets. {{variables}} are left as written.
    public func autoHeaders(userAgent: String = "Postix (CFNetwork, set by macOS)") -> [Header] {
        let own = Set(headers.filter { $0.enabled }.map { $0.key.trimmingCharacters(in: .whitespaces).lowercased() })
        guard let t = try? template() else { return [] }
        var out = t.headers.filter { !own.contains($0.name.lowercased()) }
        if let b = t.basicAuth, !t.headers.contains(where: { $0.name.lowercased() == "authorization" }) {
            out.append(Header("Authorization", "Basic " + Data(b.utf8).base64EncodedString()))
        }
        func has(_ n: String) -> Bool { own.contains(n) || out.contains { $0.name.lowercased() == n } }
        var host = t.url
        if let r = host.range(of: "://") { host = String(host[r.upperBound...]) }
        host = String(host.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        if !host.isEmpty { out.insert(Header("Host", host), at: 0) }
        if let b = t.body { out.append(Header("Content-Length", "\(b.count)")) }
        if !has("user-agent") { out.append(Header("User-Agent", userAgent)) }
        if !has("accept") { out.append(Header("Accept", "*/*")) }
        out.append(Header("Accept-Encoding", "gzip, deflate, br"))
        out.append(Header("Connection", "keep-alive"))
        return out
    }

    public static func looksLikeCurl(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("curl ") || t.hasPrefix("curl\t") || t.hasPrefix("curl\n")
    }
}
