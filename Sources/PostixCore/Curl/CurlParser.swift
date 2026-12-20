import Foundation

public struct Header: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    public init(_ name: String, _ value: String) { self.name = name; self.value = value }
}

/// What a pasted curl command asks for, ready to be turned into a URLRequest.
public struct CurlRequest: Equatable, Sendable {
    public var url: URL
    public var method: String
    public var headers: [Header]
    public var body: Data?
    public var insecure = false
    public var followRedirects = false
    public var timeout: Double?
    /// Flags the parser understood but cannot honour, shown under the input field.
    public var warnings: [String] = []

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func urlRequest(defaultTimeout: Double = 30) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                           timeoutInterval: timeout ?? defaultTimeout)
        r.httpMethod = method
        r.httpShouldHandleCookies = false
        for h in headers { r.addValue(h.value, forHTTPHeaderField: h.name) }
        r.httpBody = body
        return r
    }
}

public struct FormField: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public var isFile: Bool
    public init(name: String, value: String, isFile: Bool) { self.name = name; self.value = value; self.isFile = isFile }
}

/// A parsed curl command before {{variables}} are filled in. Scripts see and change this form.
public struct CurlTemplate: Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [Header]
    public var body: Data?
    public var insecure = false
    public var followRedirects = false
    public var timeout: Double?
    public var warnings: [String] = []
    /// "user:password" from -u or Basic auth; turned into an Authorization header after {{variables}} are filled.
    public var basicAuth: String?
    /// -F fields as written (the multipart body is already in `body`); used when importing into the form editor.
    public var formFields: [FormField] = []
    /// Headers from the command that macOS sets on its own (Content-Length, Accept-Encoding); kept to show, not to send.
    public var droppedHeaders: [Header] = []
    /// `-d @file` / `--data-binary @file` / `--json @file` when files are not read at parse time: the path, read on Send.
    public var bodyFile: String?

    public var usesVariables: Bool {
        url.contains("{{") || headers.contains { $0.name.contains("{{") || $0.value.contains("{{") }
            || (body.map { String(decoding: $0, as: UTF8.self).contains("{{") } ?? false)
    }

    /// Takes what a Pre-request script changed in `pm.request`.
    public mutating func apply(_ r: ScriptRequest, original: ScriptRequest) {
        url = r.url
        method = r.method.isEmpty ? method : r.method.uppercased()
        headers = r.headers
        if r.body != original.body { body = r.body.map { Data($0.utf8) } }
    }

    /// Fills {{variables}} in the URL, headers and a text body, then checks the URL.
    public func resolve(_ fill: (String) -> String = { $0 }) throws -> CurlRequest {
        var u = fill(url).trimmingCharacters(in: .whitespaces)
        if !u.contains("://") { u = "http://" + u }
        guard let parsed = URL(string: u, encodingInvalidCharacters: true), parsed.host != nil, !(parsed.host ?? "").isEmpty else {
            throw CurlParseError.badURL(fill(url))
        }
        // Only the web: file:// would read local files (a script could then send them anywhere), ftp/data are not HTTP.
        guard let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw CurlParseError.unsupportedScheme(parsed.scheme ?? "")
        }
        guard Self.isToken(method) else { throw CurlParseError.badMethod(method) }
        var b = body
        if let data = body, let text = String(data: data, encoding: .utf8), text.contains("{{") { b = Data(fill(text).utf8) }
        var hs = headers.map { Header(fill($0.name).trimmingCharacters(in: .whitespaces), fill($0.value)) }
        if let a = basicAuth, !hs.contains(where: { $0.name.caseInsensitiveCompare("Authorization") == .orderedSame }) {
            hs.append(Header("Authorization", "Basic " + Data(fill(a).utf8).base64EncodedString()))
        }
        // A line break in a header (often from a {{variable}}) would smuggle in extra headers.
        if let h = hs.first(where: { $0.name.contains(where: \.isNewline) || $0.value.contains(where: \.isNewline) || !Self.isToken($0.name) }) {
            throw CurlParseError.badHeader(h.name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return CurlRequest(url: parsed, method: method,
                           headers: hs,
                           body: b, insecure: insecure, followRedirects: followRedirects,
                           timeout: timeout, warnings: warnings)
    }

    /// An HTTP token (method or header name): letters, digits and !#$%&'*+-.^_`|~ only.
    static func isToken(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { c in
            c.isASCII && (CharacterSet.alphanumerics.contains(c) || "!#$%&'*+-.^_`|~".unicodeScalars.contains(c))
        }
    }
}

public enum CurlParseError: Error, LocalizedError, Equatable {
    case empty
    case notCurl
    case unterminatedQuote
    case missingValue(String)
    case noURL
    case badURL(String)
    case unreadableFile(String)
    case unsupportedScheme(String)
    case badMethod(String)
    case badHeader(String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "Paste a curl command"
        case .notCurl: return "The command must start with curl"
        case .unterminatedQuote: return "Unclosed quote"
        case .missingValue(let flag): return "Flag \(flag) has no value"
        case .noURL: return "The command has no URL"
        case .badURL(let s): return "Invalid URL: \(s)"
        case .unreadableFile(let p): return "Could not read file \(p)"
        case .unsupportedScheme(let s): return "Only http:// and https:// URLs can be sent (not \(s.isEmpty ? "this one" : s + "://"))"
        case .badMethod(let m): return "Invalid method: \(m.prefix(40))"
        case .badHeader(let h): return "Invalid header \"\(h.prefix(40))\": names are letters, digits and -, values can't contain line breaks"
        }
    }
}

public enum CurlParser {
    // MARK: Tokenizer (bash-like quoting, as produced by "Copy as cURL")

    public static func tokenize(_ input: String) throws -> [String] {
        let chars = Array(input.replacingOccurrences(of: "\r\n", with: "\n"))
        var tokens: [String] = []
        var cur = ""
        var inToken = false
        var i = 0

        func flush() {
            if inToken { tokens.append(cur) }
            cur = ""; inToken = false
        }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case " ", "\t", "\n", "\r":
                flush(); i += 1
            case "\\":
                if i + 1 < chars.count {
                    if chars[i + 1] != "\n" { cur.append(chars[i + 1]); inToken = true }
                    i += 2
                } else { i += 1 }
            case "'":
                inToken = true
                i += 1
                guard let end = chars[i...].firstIndex(of: "'") else { throw CurlParseError.unterminatedQuote }
                cur += String(chars[i..<end]); i = end + 1
            case "\"":
                inToken = true
                i += 1
                var closed = false
                while i < chars.count {
                    let d = chars[i]
                    if d == "\"" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < chars.count, "\"\\$`\n".contains(chars[i + 1]) {
                        if chars[i + 1] != "\n" { cur.append(chars[i + 1]) }
                        i += 2; continue
                    }
                    cur.append(d); i += 1
                }
                if !closed { throw CurlParseError.unterminatedQuote }
            case "$" where i + 1 < chars.count && chars[i + 1] == "'":
                inToken = true
                i += 2
                var closed = false
                var bytes: [UInt8] = []   // \xHH escapes may build multi-byte UTF-8
                func flushBytes() { if !bytes.isEmpty { cur += String(decoding: bytes, as: UTF8.self); bytes = [] } }
                while i < chars.count {
                    let d = chars[i]
                    if d == "'" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < chars.count {
                        let e = chars[i + 1]; i += 2
                        switch e {
                        case "n": flushBytes(); cur.append("\n")
                        case "t": flushBytes(); cur.append("\t")
                        case "r": flushBytes(); cur.append("\r")
                        case "a": flushBytes(); cur.append("\u{07}")
                        case "b": flushBytes(); cur.append("\u{08}")
                        case "e", "E": flushBytes(); cur.append("\u{1B}")
                        case "f": flushBytes(); cur.append("\u{0C}")
                        case "v": flushBytes(); cur.append("\u{0B}")
                        case "x":
                            let hex = String(chars[i..<min(i + 2, chars.count)].prefix { $0.isHexDigit })
                            if let v = UInt8(hex, radix: 16) { bytes.append(v); i += hex.count } else { flushBytes(); cur += "\\x" }
                        case "u", "U":
                            let n = e == "u" ? 4 : 8
                            let hex = String(chars[i..<min(i + n, chars.count)].prefix { $0.isHexDigit })
                            flushBytes()
                            if let v = UInt32(hex, radix: 16), let s = Unicode.Scalar(v) { cur.unicodeScalars.append(s); i += hex.count }
                            else { cur += "\\\(e)" }
                        default: flushBytes(); cur.append(e)   // \\ \' \" and anything else
                        }
                        continue
                    }
                    flushBytes(); cur.append(d); i += 1
                }
                flushBytes()
                if !closed { throw CurlParseError.unterminatedQuote }
            default:
                cur.append(c); inToken = true; i += 1
            }
        }
        flush()
        return tokens
    }

    // MARK: Flags

    private static let shortToLong: [Character: String] = [
        "X": "--request", "H": "--header", "d": "--data", "u": "--user", "b": "--cookie",
        "A": "--user-agent", "e": "--referer", "k": "--insecure", "L": "--location",
        "G": "--get", "I": "--head", "m": "--max-time", "F": "--form",
        // value-taking flags that are ignored
        "o": "--output", "w": "--write-out", "x": "--proxy", "c": "--cookie-jar", "r": "--range",
        "T": "--upload-file", "E": "--cert", "K": "--config", "U": "--proxy-user", "y": "--speed-time",
        "Y": "--speed-limit", "z": "--time-cond", "C": "--continue-at", "D": "--dump-header",
        "Q": "--quote", "t": "--telnet-option",
        // no-value flags that change nothing here
        "s": "--silent", "S": "--show-error", "v": "--verbose", "i": "--include", "f": "--fail",
        "N": "--no-buffer", "#": "--progress-bar", "4": "--ipv4", "6": "--ipv6", "n": "--netrc",
        "O": "--remote-name", "J": "--remote-header-name", "g": "--globoff", "q": "--disable",
        "j": "--junk-session-cookies", "l": "--list-only", "a": "--append", "Z": "--parallel",
        "0": "--http1.0", "2": "--sslv2", "3": "--sslv3",
    ]

    private static let takesValue: Set<String> = [
        "--request", "--header", "--data", "--data-raw", "--data-binary", "--data-ascii",
        "--data-urlencode", "--json", "--user", "--cookie", "--user-agent", "--referer", "--url",
        "--max-time", "--form", "--form-string", "--oauth2-bearer",
        "--output", "--write-out", "--proxy", "--cookie-jar", "--range", "--upload-file", "--cert",
        "--key", "--cacert", "--capath", "--config", "--proxy-user", "--speed-time", "--speed-limit",
        "--time-cond", "--continue-at", "--dump-header", "--quote", "--telnet-option",
        "--connect-timeout", "--retry", "--retry-delay", "--retry-max-time", "--max-redirs",
        "--resolve", "--interface", "--limit-rate", "--unix-socket", "--abstract-unix-socket",
        "--ciphers", "--connect-to", "--expect100-timeout", "--keepalive-time", "--max-filesize",
        "--stderr", "--trace", "--trace-ascii", "--variable", "--cert-type", "--key-type", "--pass",
        "--dns-servers", "--local-port", "--noproxy", "--preproxy", "--proxy-header", "--socks5",
        "--socks5-hostname", "--aws-sigv4", "--happy-eyeballs-timeout-ms", "--output-dir",
        "--proto", "--proto-redir", "--request-target", "--tls-max", "--user-agent",
    ]

    /// Ignored flags whose absence would surprise the user, so they get a warning.
    private static let notableIgnored: Set<String> = [
        "--proxy", "--upload-file", "--cert", "--key", "--cacert", "--config", "--unix-socket",
        "--resolve", "--connect-to", "--aws-sigv4", "--proxy-user", "--socks5", "--socks5-hostname",
    ]

    // MARK: Parser

    public static func parse(_ input: String) throws -> CurlRequest {
        try parseTemplate(input).resolve()
    }

    /// - readFiles: false for a pasted or imported command: `@file` stays a path the user sees (Body → binary,
    ///   form-data File rows) instead of being read silently, so a copied command can't pull a local file in unseen.
    public static func parseTemplate(_ input: String, readFiles: Bool = true) throws -> CurlTemplate {
        var tokens = try tokenize(input)
        if tokens.first == "$" { tokens.removeFirst() }
        if tokens.last == ";" { tokens.removeLast() }
        guard let first = tokens.first else { throw CurlParseError.empty }
        guard first == "curl" || first.hasSuffix("/curl") || first == "curl.exe" else { throw CurlParseError.notCurl }
        tokens.removeFirst()

        var explicitMethod: String?
        var headers: [Header] = []
        var data: [Data] = []
        var hasData = false
        var json = false
        var get = false, head = false
        var forms: [(name: String, value: String, isFile: Bool)] = []
        var urls: [String] = []
        var userAgent: String?, referer: String?, auth: String?
        var cookies: [String] = []
        var req = CurlTemplate(url: "", method: "GET", headers: [])
        var warnings: [String] = []

        func readFile(_ path: String, stripNewlines: Bool) throws -> Data {
            if path == "-" { throw CurlParseError.unreadableFile("stdin (@-)") }
            let expanded = (path as NSString).expandingTildeInPath
            guard var d = FileManager.default.contents(atPath: expanded) else { throw CurlParseError.unreadableFile(path) }
            if stripNewlines { d.removeAll { $0 == 0x0A || $0 == 0x0D } }
            return d
        }

        func apply(_ flag: String, _ value: String?) throws {
            let v = value ?? ""
            if !readFiles, v.hasPrefix("@"), ["--data", "--data-ascii", "--data-binary", "--json"].contains(flag) {
                hasData = true
                if flag == "--json" { json = true }
                req.bodyFile = String(v.dropFirst())
                return
            }
            switch flag {
            case "--request": explicitMethod = v.uppercased()
            case "--header":
                guard let colon = v.firstIndex(of: ":") else {
                    if v.hasSuffix(";") { headers.append(Header(String(v.dropLast()), "")) }
                    return
                }
                let name = v[..<colon].trimmingCharacters(in: .whitespaces)
                let val = v[v.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if val.isEmpty { headers.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
                else { headers.append(Header(name, val)) }
            case "--data", "--data-ascii":
                hasData = true
                data.append(v.hasPrefix("@") ? try readFile(String(v.dropFirst()), stripNewlines: true) : Data(v.utf8))
            case "--data-binary":
                hasData = true
                data.append(v.hasPrefix("@") ? try readFile(String(v.dropFirst()), stripNewlines: false) : Data(v.utf8))
            case "--data-raw":
                hasData = true; data.append(Data(v.utf8))
            case "--data-urlencode":
                hasData = true; data.append(Data(urlencodeArgument(v).utf8))
            case "--json":
                hasData = true; json = true
                data.append(v.hasPrefix("@") ? try readFile(String(v.dropFirst()), stripNewlines: false) : Data(v.utf8))
            case "--form", "--form-string":
                guard let eq = v.firstIndex(of: "=") else { warnings.append("Skipped a form field without '=': \(v)"); return }
                let name = String(v[..<eq])
                var val = String(v[v.index(after: eq)...])
                let isFile = flag == "--form" && val.hasPrefix("@")
                if isFile { val = String(val.dropFirst()).components(separatedBy: ";").first ?? "" }
                forms.append((name, val, isFile))
            case "--user": auth = v.contains(":") ? v : v + ":"
            case "--oauth2-bearer": headers.append(Header("Authorization", "Bearer \(v)"))
            case "--cookie":
                if v.contains("=") { cookies.append(v) } else { warnings.append("Cookie file '\(v)' is ignored") }
            case "--user-agent": userAgent = v
            case "--referer": referer = v.components(separatedBy: ";auto").first
            case "--url": urls.append(v)
            case "--insecure": req.insecure = true
            case "--location": req.followRedirects = true
            case "--get": get = true
            case "--head": head = true
            case "--max-time":
                guard let t = Double(v), t > 0 else { warnings.append("Invalid --max-time: \(v)"); return }
                req.timeout = t
            default:
                if notableIgnored.contains(flag) { warnings.append("Flag \(flag) is not supported and is ignored") }
            }
        }

        var i = 0
        func nextValue(for flag: String) throws -> String {
            i += 1
            guard i < tokens.count else { throw CurlParseError.missingValue(flag) }
            return tokens[i]
        }

        while i < tokens.count {
            let t = tokens[i]
            if t.hasPrefix("--"), t.count > 2 {
                if takesValue.contains(t) { try apply(t, try nextValue(for: t)) }
                else {
                    if !["--compressed", "--location-trusted"].contains(t), !isKnownNoValue(t) {
                        warnings.append("Unknown flag \(t) is ignored")
                    }
                    if t == "--location-trusted" { try apply("--location", nil) }
                    else { try apply(t, nil) }
                }
            } else if t.hasPrefix("-"), t.count > 1 {
                let letters = Array(t.dropFirst())
                var j = 0
                while j < letters.count {
                    guard let long = shortToLong[letters[j]] else {
                        warnings.append("Unknown flag -\(letters[j]) is ignored"); j += 1; continue
                    }
                    if takesValue.contains(long) {
                        let rest = String(letters[(j + 1)...])
                        try apply(long, rest.isEmpty ? try nextValue(for: "-\(letters[j])") : rest)
                        break
                    }
                    try apply(long, nil)
                    j += 1
                }
            } else {
                urls.append(t)
            }
            i += 1
        }

        // URL
        guard let rawURL = urls.first(where: { $0.contains("://") }) ?? urls.first else { throw CurlParseError.noURL }
        if urls.count > 1 { warnings.append("Several URLs found, using \(rawURL)") }
        var urlString = rawURL

        // Body
        var body: Data?
        if !forms.isEmpty {
            let boundary = "----PostixBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            var b = Data()
            for f in forms {
                b.append(Data("--\(boundary)\r\n".utf8))
                if f.isFile {
                    let fileData = readFiles ? try readFile(f.value, stripNewlines: false) : Data()
                    let fileName = (f.value as NSString).lastPathComponent
                    b.append(Data("Content-Disposition: form-data; name=\"\(f.name)\"; filename=\"\(fileName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
                    b.append(fileData)
                } else {
                    b.append(Data("Content-Disposition: form-data; name=\"\(f.name)\"\r\n\r\n".utf8))
                    b.append(Data(f.value.utf8))
                }
                b.append(Data("\r\n".utf8))
            }
            b.append(Data("--\(boundary)--\r\n".utf8))
            body = b
            headers.removeAll { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            headers.append(Header("Content-Type", "multipart/form-data; boundary=\(boundary)"))
        } else if hasData {
            let joined = data.reduce(into: Data()) { acc, part in
                if !acc.isEmpty { acc.append(UInt8(ascii: "&")) }
                acc.append(part)
            }
            if get {
                let q = String(decoding: joined, as: UTF8.self)
                if !q.isEmpty { urlString += (urlString.contains("?") ? "&" : "?") + q }
            } else {
                body = joined
            }
        }

        req.url = urlString

        // Method
        if let m = explicitMethod { req.method = m }
        else if head { req.method = "HEAD" }
        else if body != nil { req.method = "POST" }
        else { req.method = "GET" }

        // Headers
        func has(_ name: String) -> Bool { headers.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        if json {
            if !has("Content-Type") { headers.append(Header("Content-Type", "application/json")) }
            if !has("Accept") { headers.append(Header("Accept", "application/json")) }
        } else if body != nil, forms.isEmpty, !has("Content-Type") {
            headers.append(Header("Content-Type", "application/x-www-form-urlencoded"))
        }
        if let ua = userAgent, !has("User-Agent") { headers.append(Header("User-Agent", ua)) }
        if let r = referer, !has("Referer") { headers.append(Header("Referer", r)) }
        if !cookies.isEmpty, !has("Cookie") { headers.append(Header("Cookie", cookies.joined(separator: "; "))) }
        // -u stays separate so {{variables}} in it are filled before base64 (see resolve).
        if !has("Authorization") { req.basicAuth = auth }
        // macOS sets these itself; a copied Accept-Encoding (e.g. zstd) could leave the body undecoded.
        let auto = ["content-length", "accept-encoding"]
        req.droppedHeaders = headers.filter { auto.contains($0.name.lowercased()) }
        headers.removeAll { auto.contains($0.name.lowercased()) }

        req.headers = headers
        req.body = body
        req.warnings = warnings
        req.formFields = forms.map { FormField(name: $0.name, value: $0.value, isFile: $0.isFile) }
        return req
    }

    private static func isKnownNoValue(_ flag: String) -> Bool {
        if shortToLong.values.contains(flag) { return true }
        let extra: Set<String> = [
            "--http1.1", "--http2", "--http2-prior-knowledge", "--http3", "--http3-only", "--raw",
            "--tr-encoding", "--no-keepalive", "--path-as-is", "--ssl", "--ssl-reqd", "--tlsv1",
            "--tlsv1.0", "--tlsv1.1", "--tlsv1.2", "--tlsv1.3", "--no-progress-meter", "--fail-with-body",
            "--fail-early", "--no-sessionid", "--no-alpn", "--no-npn", "--digest", "--basic", "--ntlm",
            "--negotiate", "--anyauth", "--create-dirs", "--ignore-content-length", "--post301",
            "--post302", "--post303", "--styled-output", "--no-styled-output", "--disallow-username-in-url",
            "--ssl-no-revoke", "--proxy-insecure", "--tcp-nodelay", "--tcp-fastopen", "--retry-all-errors",
            "--retry-connrefused", "--location-trusted", "--compressed",
        ]
        return extra.contains(flag)
    }

    /// curl's --data-urlencode argument forms: "content", "=content", "name=content".
    static func urlencodeArgument(_ arg: String) -> String {
        if let eq = arg.firstIndex(of: "=") {
            let name = String(arg[..<eq])
            let content = urlencode(String(arg[arg.index(after: eq)...]))
            return name.isEmpty ? content : "\(name)=\(content)"
        }
        return urlencode(arg)
    }

    static func urlencode(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

public extension CurlRequest {
    init(url: URL, method: String, headers: [Header], body: Data? = nil) {
        self.init(url: url, method: method, headers: headers, body: body, insecure: false, followRedirects: false, timeout: nil, warnings: [])
    }
}
