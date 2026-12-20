import CryptoKit
import Foundation

// MARK: OAuth 2.0

/// A token from an OAuth 2.0 server.
public struct OAuthToken: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var tokenType: String?
    public var scope: String?
    public var expiresAt: Date?
    public var obtainedAt = Date()

    public init(accessToken: String, refreshToken: String? = nil, tokenType: String? = nil, scope: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.tokenType = tokenType
        self.scope = scope; self.expiresAt = expiresAt
    }

    /// Expired, or expires within `margin` seconds (a token about to run out would fail mid-request).
    public func isExpired(now: Date = Date(), margin: TimeInterval = 30) -> Bool {
        guard let e = expiresAt else { return false }
        return e.timeIntervalSince(now) <= margin
    }
}

public enum OAuthError: Error, LocalizedError, Equatable {
    case missing(String)
    case server(String)
    case needsBrowser
    case badCallback(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let what): return "OAuth 2.0: \(what) is empty"
        case .server(let m): return "OAuth 2.0 server: \(m)"
        case .needsBrowser: return "OAuth 2.0: no token yet. Open Authorization and press Get New Access Token."
        case .badCallback(let m): return "OAuth 2.0: \(m)"
        }
    }
}

public enum OAuth2 {
    /// A loopback address (RFC 8252): Postix listens there for the browser's redirect.
    public static let defaultCallback = "http://127.0.0.1:53682/callback"

    /// The auth settings with {{variables}} filled in.
    public static func resolved(_ a: RequestAuth, _ fill: (String) -> String) -> RequestAuth {
        var r = a
        r.oauthAuthURL = fill(a.oauthAuthURL).trimmingCharacters(in: .whitespaces)
        r.oauthTokenURL = fill(a.oauthTokenURL).trimmingCharacters(in: .whitespaces)
        r.oauthCallbackURL = fill(a.oauthCallbackURL).trimmingCharacters(in: .whitespaces)
        r.oauthClientId = fill(a.oauthClientId); r.oauthClientSecret = fill(a.oauthClientSecret)
        r.oauthScope = fill(a.oauthScope); r.username = fill(a.username); r.password = fill(a.password)
        r.oauthHeaderPrefix = fill(a.oauthHeaderPrefix)
        return r
    }

    /// Which saved token belongs to these (filled-in) settings: same server, client, scope, grant and user.
    public static func tokenKey(_ a: RequestAuth) -> String {
        let id = [a.oauthTokenURL, a.oauthClientId, a.oauthScope, a.oauthGrant.rawValue, a.oauthGrant == .password ? a.username : ""].joined(separator: "\n")
        return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    // PKCE (RFC 7636)
    public static func makeVerifier() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var g = SystemRandomNumberGenerator()
        return String((0..<64).map { _ in chars[Int(g.next() % UInt64(chars.count))] })
    }

    public static func challenge(_ verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64urlForTests(_ d: some Sequence<UInt8>) -> String { base64url(Data(d)) }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func form(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Where to send the browser for the authorization code grant.
    public static func authorizationURL(_ a: RequestAuth, state: String, verifier: String?) throws -> URL {
        guard !a.oauthAuthURL.isEmpty else { throw OAuthError.missing("Auth URL") }
        guard !a.oauthClientId.isEmpty else { throw OAuthError.missing("Client ID") }
        var q = [("response_type", "code"), ("client_id", a.oauthClientId), ("redirect_uri", a.oauthCallbackURL)]
        if !a.oauthScope.isEmpty { q.append(("scope", a.oauthScope)) }
        q.append(("state", state))
        if let v = verifier { q += [("code_challenge", challenge(v)), ("code_challenge_method", "S256")] }
        let query = q.map { "\(form($0.0))=\(form($0.1))" }.joined(separator: "&")
        let base = a.oauthAuthURL
        guard let u = URL(string: base + (base.contains("?") ? "&" : "?") + query), let scheme = u.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { throw OAuthError.badCallback("Auth URL must start with https://") }
        return u
    }

    /// The code (or the server's error) in the URL the browser was sent back to.
    public static func code(fromCallback text: String, state: String) throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), let items = c.queryItems, !items.isEmpty else {
            // Just the code, pasted by hand.
            if !t.isEmpty, !t.contains(" "), !t.contains("/") { return t }
            throw OAuthError.badCallback("no code in the redirect")
        }
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let e = v("error") { throw OAuthError.server([e, v("error_description")].compactMap { $0 }.joined(separator: ": ")) }
        guard v("state") == state else { throw OAuthError.badCallback("the redirect's state doesn't match (not this sign-in?)") }
        guard let code = v("code"), !code.isEmpty else { throw OAuthError.badCallback("no code in the redirect") }
        return code
    }

    public enum Step: Sendable { case grant(code: String?, verifier: String?), refresh(String) }

    /// The token request (POST, form body) for a grant or a refresh.
    public static func tokenRequest(_ a: RequestAuth, _ step: Step) throws -> URLRequest {
        guard !a.oauthTokenURL.isEmpty else { throw OAuthError.missing("Access Token URL") }
        guard let url = URL(string: a.oauthTokenURL), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw OAuthError.badCallback("Access Token URL must start with https://")
        }
        var p: [(String, String)] = []
        switch step {
        case .refresh(let rt): p = [("grant_type", "refresh_token"), ("refresh_token", rt)]
        case .grant(let code, let verifier):
            switch a.oauthGrant {
            case .clientCredentials: p = [("grant_type", "client_credentials")]
            case .password:
                guard !a.username.isEmpty else { throw OAuthError.missing("Username") }
                p = [("grant_type", "password"), ("username", a.username), ("password", a.password)]
            case .authorizationCode:
                guard let code else { throw OAuthError.needsBrowser }
                p = [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", a.oauthCallbackURL)]
                if let verifier { p.append(("code_verifier", verifier)) }
            }
            if !a.oauthScope.isEmpty, a.oauthGrant != .authorizationCode { p.append(("scope", a.oauthScope)) }
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if a.oauthClientAuthHeader {
            let creds = "\(form(a.oauthClientId)):\(form(a.oauthClientSecret))"
            r.setValue("Basic " + Data(creds.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        } else {
            p.append(("client_id", a.oauthClientId))
            if !a.oauthClientSecret.isEmpty { p.append(("client_secret", a.oauthClientSecret)) }
        }
        r.httpBody = Data(p.map { "\(form($0.0))=\(form($0.1))" }.joined(separator: "&").utf8)
        return r
    }

    /// The token in a token response (JSON, or form-encoded like GitHub's old style).
    public static func parseToken(_ r: HTTPResponse, keepRefresh: String? = nil, now: Date = Date()) throws -> OAuthToken {
        var o: [String: Any] = [:]
        if let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] { o = j }
        else if let s = String(data: r.body, encoding: .utf8), s.contains("=") {
            for part in s.split(separator: "&") {
                let kv = part.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
                if kv.count == 2 { o[kv[0]] = kv[1] }
            }
        }
        if let e = o["error"] as? String {
            throw OAuthError.server([e, o["error_description"] as? String].compactMap { $0 }.joined(separator: ": "))
        }
        guard (200..<300).contains(r.status), let at = o["access_token"] as? String, !at.isEmpty else {
            throw OAuthError.server(r.status >= 300 ? "HTTP \(r.status)" : "no access_token in the answer")
        }
        var expires: Date?
        if let n = o["expires_in"] as? Double { expires = now.addingTimeInterval(n) }
        else if let s = o["expires_in"] as? String, let n = Double(s) { expires = now.addingTimeInterval(n) }
        return OAuthToken(accessToken: at, refreshToken: (o["refresh_token"] as? String) ?? keepRefresh,
                          tokenType: o["token_type"] as? String, scope: o["scope"] as? String, expiresAt: expires)
    }

    /// Asks the server for a token (grant or refresh) and keeps it.
    public static func fetch(_ a: RequestAuth, _ step: Step, transport: HTTPTransport, store: OAuthTokenStore, insecure: Bool = false) async throws -> OAuthToken {
        let req = try tokenRequest(a, step)
        let res = try await transport.send(req, options: TransportOptions(insecure: insecure, followRedirects: false))
        var keep: String?
        if case .refresh(let rt) = step { keep = rt }
        let token = try parseToken(res, keepRefresh: keep)
        store.set(token, for: tokenKey(a))
        Log.info("oauth", "Token received (\(a.oauthGrant.rawValue)\(keep == nil ? "" : ", refreshed"))")
        return token
    }

    /// The token to send with a request: the saved one, refreshed or fetched by itself when allowed.
    public static func token(for a: RequestAuth, transport: HTTPTransport, store: OAuthTokenStore, insecure: Bool = false) async throws -> OAuthToken {
        let key = tokenKey(a)
        if let t = store.token(for: key), !t.isExpired() { return t }
        if a.oauthAutoRefresh {
            if let rt = store.token(for: key)?.refreshToken {
                if let t = try? await fetch(a, .refresh(rt), transport: transport, store: store, insecure: insecure) { return t }
            }
            if a.oauthGrant != .authorizationCode {
                return try await fetch(a, .grant(code: nil, verifier: nil), transport: transport, store: store, insecure: insecure)
            }
        }
        if let t = store.token(for: key) { return t }   // expired, no way to renew: send it, the server will say
        throw OAuthError.needsBrowser
    }
}

/// OAuth 2.0 tokens, kept apart from collections and always encrypted (key in the Keychain).
public final class OAuthTokenStore: @unchecked Sendable {
    private var tokens: [String: OAuthToken] = [:]
    private let lock = NSLock()
    private let file: URL?
    private let key: SymmetricKey?

    /// In memory only (tests), or saved to `file` sealed with `key`.
    public init(file: URL? = nil, key: SymmetricKey? = nil) {
        self.file = file; self.key = key
        if let file, let key, let data = try? Data(contentsOf: file), let plain = SealedFile.open(data, key: key),
           let t = try? JSONDecoder().decode([String: OAuthToken].self, from: plain) { tokens = t }
    }

    /// The app's store (set at launch); in memory until then.
    nonisolated(unsafe) public static var shared = OAuthTokenStore()

    public func token(for key: String) -> OAuthToken? { lock.lock(); defer { lock.unlock() }; return tokens[key] }

    public func set(_ token: OAuthToken?, for key: String) {
        lock.lock(); tokens[key] = token; let snapshot = tokens; lock.unlock()
        save(snapshot)
    }

    public func removeAll() { lock.lock(); tokens = [:]; lock.unlock(); save([:]) }

    private func save(_ t: [String: OAuthToken]) {
        guard let file, let key else { return }
        guard let data = try? JSONEncoder().encode(t), let sealed = try? SealedFile.seal(data, key: key) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sealed.write(to: file, options: [.atomic])
    }
}

// MARK: Digest (RFC 7616)

public enum DigestAuth {
    public struct Challenge: Equatable, Sendable {
        public var realm = "", nonce = "", opaque: String?, algorithm = "MD5", qop: String?
    }

    /// The Digest challenge in a 401's WWW-Authenticate header.
    public static func challenge(_ header: String) -> Challenge? {
        let h = header.trimmingCharacters(in: .whitespaces)
        guard h.lowercased().hasPrefix("digest ") else { return nil }
        var p: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"([A-Za-z0-9_-]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^,\s]+))"#)
        let ns = h as NSString
        for m in re.matches(in: h, range: NSRange(location: 7, length: ns.length - 7)) {
            let k = ns.substring(with: m.range(at: 1)).lowercased()
            let v = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 3))
            p[k] = v
        }
        guard let nonce = p["nonce"] else { return nil }
        var c = Challenge()
        c.realm = p["realm"] ?? ""; c.nonce = nonce; c.opaque = p["opaque"]; c.algorithm = p["algorithm"] ?? "MD5"
        if let q = p["qop"] { c.qop = q.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains("auth") ? "auth" : nil }
        return c
    }

    static func hash(_ s: String, _ algorithm: String) -> String {
        let a = algorithm.uppercased()
        if a.hasPrefix("SHA-256") { return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        return Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The Authorization header answering the challenge.
    public static func authorization(_ c: Challenge, method: String, uri: String, username: String, password: String,
                                     cnonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), nc: Int = 1) -> String {
        let alg = c.algorithm
        var ha1 = hash("\(username):\(c.realm):\(password)", alg)
        if alg.lowercased().hasSuffix("-sess") { ha1 = hash("\(ha1):\(c.nonce):\(cnonce)", alg) }
        let ha2 = hash("\(method):\(uri)", alg)
        let ncs = String(format: "%08x", nc)
        let response = c.qop != nil ? hash("\(ha1):\(c.nonce):\(ncs):\(cnonce):auth:\(ha2)", alg) : hash("\(ha1):\(c.nonce):\(ha2)", alg)
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var parts = ["username=\(q(username))", "realm=\(q(c.realm))", "nonce=\(q(c.nonce))", "uri=\(q(uri))", "algorithm=\(alg)"]
        if c.qop != nil { parts += ["qop=auth", "nc=\(ncs)", "cnonce=\(q(cnonce))"] }
        parts.append("response=\(q(response))")
        if let o = c.opaque { parts.append("opaque=\(q(o))") }
        return "Digest " + parts.joined(separator: ", ")
    }

    /// The request URI as Digest wants it: path and query, as sent.
    public static func uri(_ url: URL) -> String {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = (c?.percentEncodedPath).flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        return path + (c?.percentEncodedQuery.map { "?" + $0 } ?? "")
    }
}

// MARK: AWS Signature v4

public enum AWSSigV4 {
    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func enc(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        allowed.remove(charactersIn: "")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Signs the request: adds X-Amz-Date (and the session token, the payload hash for S3) and Authorization.
    public static func sign(_ r: inout CurlRequest, accessKey: String, secretKey: String, region: String, service: String,
                            sessionToken: String = "", date: Date = Date()) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = f.string(from: date)
        let day = String(amzDate.prefix(8))
        let s3 = service.lowercased() == "s3"
        let payload = hex(SHA256.hash(data: r.body ?? Data()))
        func drop(_ n: String) { r.headers.removeAll { $0.name.caseInsensitiveCompare(n) == .orderedSame } }
        for n in ["Authorization", "X-Amz-Date", "X-Amz-Security-Token", "X-Amz-Content-Sha256"] { drop(n) }
        r.headers.append(Header("X-Amz-Date", amzDate))
        if !sessionToken.isEmpty { r.headers.append(Header("X-Amz-Security-Token", sessionToken)) }
        if s3 { r.headers.append(Header("X-Amz-Content-Sha256", payload)) }

        let c = URLComponents(url: r.url, resolvingAgainstBaseURL: false)
        let host = (r.url.host ?? "") + (r.url.port.map { ":\($0)" } ?? "")
        let segments = (c?.path ?? "/").split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var path = segments.map { s3 ? enc($0) : enc(enc($0)) }.joined(separator: "/")
        if path.isEmpty { path = "/" }
        let pairs: [(String, String)] = (c?.queryItems ?? []).map { (enc($0.name), enc($0.value ?? "")) }
        let sortedPairs = pairs.sorted { (a: (String, String), b: (String, String)) -> Bool in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
        let query = sortedPairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        var hs: [String: String] = ["host": host]
        for h in r.headers {
            let n = h.name.lowercased()
            guard n == "content-type" || n.hasPrefix("x-amz-") else { continue }
            let v = h.value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            hs[n] = hs[n].map { $0 + "," + v } ?? v
        }
        let names = hs.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonical = [r.method.uppercased(), path, query, names.map { "\($0):\(hs[$0]!)\n" }.joined(), signed, payload].joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        func hmac(_ key: Data, _ s: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key))) }
        var k = hmac(Data("AWS4\(secretKey)".utf8), day)
        k = hmac(k, region); k = hmac(k, service); k = hmac(k, "aws4_request")
        let signature = hex(hmac(k, toSign))
        r.headers.append(Header("Authorization", "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signed), Signature=\(signature)"))
    }
}
