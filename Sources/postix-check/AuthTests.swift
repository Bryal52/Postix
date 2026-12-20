import CryptoKit
import Foundation
import PostixCore
import Security

extension Tests {
    static func authMoreTests() {
        jwtTests()
        ntlmTests()
        cookieTests()
        runDataTests()
    }

    // MARK: - JWT

    static func jwtTests() {
        // jwt.io's HS256 example, byte for byte (key order kept as written)
        let io = try? JWT.sign(algorithm: .hs256, secret: "your-256-bit-secret",
                               payload: "{\n  \"sub\": \"1234567890\",\n  \"name\": \"John Doe\",\n  \"iat\": 1516239022\n}")
        check(io == "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
              "jwt: HS256 matches the jwt.io example: \(io ?? "nil")")

        func parts(_ t: String?) -> [String] { t?.split(separator: ".", omittingEmptySubsequences: false).map(String.init) ?? [] }
        func json(_ seg: String) -> [String: Any] {
            (JWT.base64Any(seg)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-jwt-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func openssl(_ args: [String], stdin: Data? = nil) -> (Int32, Data) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: Tests.openssl); p.arguments = args
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            let inp = Pipe(); if stdin != nil { p.standardInput = inp }
            guard (try? p.run()) != nil else { return (-1, Data()) }
            if let stdin { inp.fileHandleForWriting.write(stdin); try? inp.fileHandleForWriting.close() }
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, d)
        }
        func f(_ n: String) -> String { dir.appendingPathComponent(n).path }

        // HS384 / HS512 against openssl's HMAC; a Base64 secret
        for (alg, md) in [(JWTAlgorithm.hs384, "sha384"), (.hs512, "sha512")] {
            let t = parts(try? JWT.sign(algorithm: alg, secret: "s3cr3t-key", payload: #"{"a":1}"#))
            let (st, mac) = openssl(["dgst", "-\(md)", "-mac", "HMAC", "-macopt", "key:s3cr3t-key", "-binary"], stdin: Data((t.prefix(2).joined(separator: ".")).utf8))
            check(t.count == 3 && st == 0 && JWT.b64url(mac) == t[2], "jwt: \(alg.rawValue) signature equals openssl HMAC")
        }
        let b64 = try? JWT.sign(algorithm: .hs256, secret: Data("raw-key-bytes".utf8).base64EncodedString(), secretIsBase64: true, payload: #"{"a":1}"#)
        check(b64 == (try? JWT.sign(algorithm: .hs256, secret: "raw-key-bytes", payload: #"{"a":1}"#)), "jwt: Base64 secret is decoded")
        check((try? JWT.sign(algorithm: .hs256, secret: "%%%", secretIsBase64: true, payload: "{}")) == nil, "jwt: bad Base64 secret is refused")

        // iat, extra header, alg kept in step with the algorithm
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = parts(try? JWT.sign(algorithm: .hs256, secret: "k", payload: #"{"sub":"u1"}"#, header: #"{"kid":"key-7","alg":"none"}"#, addIat: true, now: now))
        check(t1.count == 3 && json(t1[1])["iat"] as? Int == 1_700_000_000 && json(t1[1])["sub"] as? String == "u1", "jwt: iat added when missing")
        check(t1.count == 3 && json(t1[0])["kid"] as? String == "key-7" && json(t1[0])["alg"] as? String == "HS256" && json(t1[0])["typ"] as? String == "JWT",
              "jwt: extra header kept, alg can't be overridden: \(t1.first.map(json) ?? [:])")
        let t2 = parts(try? JWT.sign(algorithm: .hs256, secret: "k", payload: #"{"iat":5}"#, addIat: true, now: now))
        check(t2.count == 3 && json(t2[1])["iat"] as? Int == 5, "jwt: an iat in the payload is kept")
        do { _ = try JWT.sign(algorithm: .hs256, secret: "k", payload: "{oops"); check(false, "jwt: bad payload refused") }
        catch { check((error as? JWTError).map { if case .payloadNotJSON = $0 { return true }; return false } == true, "jwt: bad payload explained: \(error.localizedDescription)") }
        check((try? JWT.sign(algorithm: .hs256, secret: "k", payload: "[1,2]")) == nil, "jwt: payload must be an object")
        let nested = parts(try? JWT.sign(algorithm: .hs256, secret: "k", payload: #"{"a":{"iat":1},"b":"x y"}"#, addIat: true, now: now))
        check(nested.count == 3 && json(nested[1])["iat"] as? Int == 1_700_000_000 && (json(nested[1])["b"] as? String) == "x y",
              "jwt: only a top-level iat counts; spaces inside strings kept")

        // RSA (PKCS#1 and PKCS#8), PS, EC — verified with openssl and the public key
        _ = openssl(["genrsa", "-traditional", "-out", f("rsa1.pem"), "2048"])
        _ = openssl(["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", f("rsa8.pem")])
        _ = openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", f("ec256.pem")])
        _ = openssl(["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-384", "-out", f("ec384.pem")])
        for k in ["rsa1", "rsa8", "ec256", "ec384"] { _ = openssl(["pkey", "-in", f("\(k).pem"), "-pubout", "-out", f("\(k).pub")]) }
        let pem = { (n: String) in (try? String(contentsOfFile: f("\(n).pem"), encoding: .utf8)) ?? "" }
        check(pem("rsa1").contains("BEGIN RSA PRIVATE KEY") && pem("rsa8").contains("BEGIN PRIVATE KEY") && pem("ec256").contains("BEGIN EC PRIVATE KEY"),
              "jwt: test keys made (PKCS#1, PKCS#8, SEC1)")
        func verify(_ token: String?, key: String, digest: String, pss: Bool = false, ec: Bool = false) -> Bool {
            let p = parts(token); guard p.count == 3, var sig = JWT.base64Any(p[2]) else { return false }
            if ec {   // JWS r‖s → DER for openssl
                if digest == "sha256", let s = try? P256.Signing.ECDSASignature(rawRepresentation: sig) { sig = s.derRepresentation }
                else if digest == "sha384", let s = try? P384.Signing.ECDSASignature(rawRepresentation: sig) { sig = s.derRepresentation }
                else { return false }
            }
            let sigFile = dir.appendingPathComponent("sig-\(UUID().uuidString)")
            try? sig.write(to: sigFile)
            var args = ["dgst", "-\(digest)", "-verify", f("\(key).pub"), "-signature", sigFile.path]
            if pss { args += ["-sigopt", "rsa_padding_mode:pss", "-sigopt", "rsa_pss_saltlen:-1"] }
            return openssl(args, stdin: Data((p[0] + "." + p[1]).utf8)).0 == 0
        }
        let payload = #"{"sub":"svc","scope":"payments"}"#
        check(verify(try? JWT.sign(algorithm: .rs256, privateKeyPEM: pem("rsa1"), payload: payload), key: "rsa1", digest: "sha256"), "jwt: RS256 (PKCS#1 key) verified by openssl")
        check(verify(try? JWT.sign(algorithm: .rs384, privateKeyPEM: pem("rsa8"), payload: payload), key: "rsa8", digest: "sha384"), "jwt: RS384 (PKCS#8 key) verified by openssl")
        check(verify(try? JWT.sign(algorithm: .rs512, privateKeyPEM: pem("rsa8"), payload: payload), key: "rsa8", digest: "sha512"), "jwt: RS512 verified by openssl")
        check(verify(try? JWT.sign(algorithm: .ps256, privateKeyPEM: pem("rsa1"), payload: payload), key: "rsa1", digest: "sha256", pss: true), "jwt: PS256 verified by openssl")
        check(verify(try? JWT.sign(algorithm: .ps512, privateKeyPEM: pem("rsa8"), payload: payload), key: "rsa8", digest: "sha512", pss: true), "jwt: PS512 verified by openssl")
        check(verify(try? JWT.sign(algorithm: .es256, privateKeyPEM: pem("ec256"), payload: payload), key: "ec256", digest: "sha256", ec: true), "jwt: ES256 (SEC1 key) verified by openssl")
        check(verify(try? JWT.sign(algorithm: .es384, privateKeyPEM: pem("ec384"), payload: payload), key: "ec384", digest: "sha384", ec: true), "jwt: ES384 (PKCS#8 key) verified by openssl")
        check(!verify(try? JWT.sign(algorithm: .rs256, privateKeyPEM: pem("rsa1"), payload: payload), key: "rsa8", digest: "sha256"), "jwt: the wrong public key does not verify")
        do { _ = try JWT.sign(algorithm: .rs256, privateKeyPEM: pem("ec256"), payload: payload); check(false, "jwt: EC key for RS256 refused") }
        catch { check(error.localizedDescription.contains("RSA"), "jwt: EC key for RS256 explained: \(error.localizedDescription)") }
        check((try? JWT.sign(algorithm: .es256, privateKeyPEM: "not a key", payload: payload)) == nil, "jwt: garbage key refused")

        // On Send: header with prefix, or a query param; {{variables}} filled; Postman round trip
        let seen = SeenBox()
        let mock = MockTransport { r in seen.add(r); return HTTPResponse(status: 200, headers: [], body: Data(), durationMs: 1) }
        let store = VariableStore()
        store.set(.environment, "secret", "env-secret"); store.set(.environment, "user", "u-42")
        var spec = RequestSpec(); spec.url = "https://api.test/me?x=1"
        spec.auth.type = .jwt; spec.auth.jwtSecret = "{{secret}}"; spec.auth.jwtPayload = #"{"sub":"{{user}}"}"#; spec.auth.jwtAddIat = false
        let ex = waitFor { await RequestRunner(store: store, transport: mock).run(.init(spec: spec)) }
        let auth = seen.last?.value(forHTTPHeaderField: "Authorization") ?? ""
        let expected = (try? JWT.sign(algorithm: .hs256, secret: "env-secret", payload: #"{"sub":"u-42"}"#)) ?? "?"
        check(ex?.error == nil && auth == "Bearer " + expected, "jwt: Send adds Authorization: Bearer <token> with variables filled: \(auth)")
        spec.auth.jwtInHeader = false; spec.auth.jwtQueryKey = "access_token"
        _ = waitFor { await RequestRunner(store: store, transport: mock).run(.init(spec: spec)) }
        let q = seen.last?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        check(q.first { $0.name == "x" }?.value == "1" && q.first { $0.name == "access_token" }?.value == expected
              && seen.last?.value(forHTTPHeaderField: "Authorization") == nil, "jwt: query param instead of a header")
        spec.auth.jwtPayload = "{bad"
        let bad = waitFor { await RequestRunner(store: store, transport: mock).run(.init(spec: spec)) }
        check(bad?.error?.contains("JWT payload") == true && bad?.response == nil, "jwt: a broken payload stops Send with a reason")

        var rt = RequestSpec(); rt.url = "https://x.test"; rt.auth.type = .jwt; rt.auth.jwtAlgorithm = .es256; rt.auth.jwtPrivateKey = "PEM"
        rt.auth.jwtPayload = #"{"a":1}"#; rt.auth.jwtHeader = #"{"kid":"k"}"#; rt.auth.jwtInHeader = false; rt.auth.jwtQueryKey = "t"
        let col = RequestCollection(name: "J", items: [.request(SavedRequest(name: "r", spec: rt))])
        let back = (try? RequestCollection(postman: col.postmanJSON()))?.allRequests.first?.spec.auth
        check(back?.type == .jwt && back?.jwtAlgorithm == .es256 && back?.jwtPrivateKey == "PEM" && back?.jwtHeader == #"{"kid":"k"}"#
              && back?.jwtInHeader == false && back?.jwtQueryKey == "t" && back?.jwtPayload == #"{"a":1}"#, "jwt: Postman export → import round trip")
        let postmanJWT = #"{"info":{"name":"P","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},"item":[{"name":"r","request":{"method":"GET","url":"https://x.test","auth":{"type":"jwt","jwt":[{"key":"algorithm","value":"HS512","type":"string"},{"key":"isSecretBase64Encoded","value":true,"type":"boolean"},{"key":"secret","value":"c2VjcmV0","type":"string"},{"key":"payload","value":"{\"a\":1}","type":"string"},{"key":"addTokenTo","value":"header","type":"string"},{"key":"headerPrefix","value":"JWT","type":"string"},{"key":"queryParamKey","value":"token","type":"string"},{"key":"header","value":"{}","type":"string"}]}}}]}"#
        let imp = (try? RequestCollection(postman: Data(postmanJWT.utf8)))?.allRequests.first?.spec.auth
        check(imp?.type == .jwt && imp?.jwtAlgorithm == .hs512 && imp?.jwtSecretBase64 == true && imp?.jwtHeaderPrefix == "JWT", "jwt: a Postman-made JWT auth imports")
        var saved = RequestSpec(); saved.auth.type = .jwt; saved.auth.jwtSecret = "s"; saved.auth.jwtAlgorithm = .ps256; saved.auth.jwtPrivateKey = "K"
        let enc = (try? JSONEncoder().encode(saved)).flatMap { try? JSONDecoder().decode(RequestSpec.self, from: $0) }
        check(enc?.auth.jwtAlgorithm == .ps256 && enc?.auth.jwtPrivateKey == "K", "jwt: saved and read back")
        check(saved.curlString().contains("Authorization: Bearer <JWT signed on Send>"), "jwt: copy as cURL shows where the token goes")
    }

    // MARK: - NTLM

    static func ntlmTests() {
        func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
        check(hex(MD4.hash(Data())) == "31d6cfe0d16ae931b73c59d7e0c089c0" && hex(MD4.hash(Data("abc".utf8))) == "a448017aaf21d8525fc10ae87aa6729d"
              && hex(MD4.hash(Data("message digest".utf8))) == "d9130a8164549fe818874806e1c7014b", "ntlm: MD4 test vectors (RFC 1320)")
        check(hex(NTLM.ntHash("Password")) == "a4f49c406510bdcab6824ee7c30fd852", "ntlm: NT hash (MS-NLMP 4.2.2.1.2)")
        check(hex(NTLM.ntowfv2(password: "Password", user: "User", domain: "Domain")) == "0c868a403bfd7a93a3001ef22ef02e3f", "ntlm: NTOWFv2 (MS-NLMP 4.2.4.1.1)")

        var rt = RequestSpec(); rt.url = "https://x.test"; rt.auth.type = .ntlm; rt.auth.username = "alice"; rt.auth.password = "pw"; rt.auth.ntlmDomain = "CORP"
        let back = (try? RequestCollection(postman: RequestCollection(name: "N", items: [.request(SavedRequest(name: "r", spec: rt))]).postmanJSON()))?.allRequests.first?.spec.auth
        check(back?.type == .ntlm && back?.username == "alice" && back?.ntlmDomain == "CORP", "ntlm: Postman round trip")
        check(rt.curlString().contains(#"--ntlm -u 'CORP\alice:pw'"#), "ntlm: copy as cURL: \(rt.curlString())")

        // A real handshake against a local NTLMv2 server, through the app's transport
        guard let server = NTLMTestServer(user: "alice", password: "Pa$$w0rd!", domain: "CORP") else { check(false, "ntlm: test server started"); return }
        defer { server.stop() }
        let transport = URLSessionTransport(network: nil)
        func send(_ password: String?, domain: String = "CORP") -> Execution? {
            var spec = RequestSpec(); spec.url = "http://127.0.0.1:\(server.port)/secure"
            if let password { spec.auth.type = .ntlm; spec.auth.username = "{{user}}"; spec.auth.password = password; spec.auth.ntlmDomain = domain }
            let store = VariableStore(); store.set(.environment, "user", "alice")
            return waitFor { await RequestRunner(store: store, transport: transport).run(.init(spec: spec)) }
        }
        let ok = send("Pa$$w0rd!")
        let okBody = ok?.response.map { String(decoding: $0.body, as: UTF8.self) } ?? (ok?.error ?? "nil")
        check(ok?.response?.status == 200 && okBody == #"hello CORP\alice"#, "ntlm: NTLMv2 handshake → 200: \(ok?.response?.status ?? -1) \(okBody) log: \(server.events)")
        check(server.sameConnection, "ntlm: all three legs on one connection")
        check(server.lastWasV2, "ntlm: the response was NTLMv2")
        let wrong = send("nope")
        check(wrong?.response?.status == 401, "ntlm: wrong password → the server's 401 is shown (\(wrong?.response?.status ?? -1), \(wrong?.error ?? "no error"))")
        let none = send(nil)
        check(none?.response?.status == 401, "ntlm: no NTLM auth set → 401, nothing sent for us")
    }
}

/// The last requests a MockTransport saw.
final class SeenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URLRequest] = []
    func add(_ r: URLRequest) { lock.withLock { all.append(r) } }
    var last: URLRequest? { lock.withLock { all.last } }
    var count: Int { lock.withLock { all.count } }
    var requests: [URLRequest] { lock.withLock { all } }
}

/// Runs async work from the synchronous selftest.
final class WaitBox<T>: @unchecked Sendable { var v: T?; init() {} }

func waitFor<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T? {
    let box = WaitBox<T>(), sem = DispatchSemaphore(value: 0)
    Task.detached { box.v = await work(); sem.signal() }
    return sem.wait(timeout: .now() + 30) == .timedOut ? nil : box.v
}

/// HTTP/1.1 on 127.0.0.1 that wants NTLM: 401 → Type 1 → 401 with a Type 2 challenge → Type 3, checked as NTLMv2.
final class NTLMTestServer: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let user: String, password: String, domain: String
    private let lock = NSLock()
    private var stopped = false
    private var _same = false, _v2 = false
    var sameConnection: Bool { lock.withLock { _same } }
    var lastWasV2: Bool { lock.withLock { _v2 } }
    private var _events: [String] = []
    var events: [String] { lock.withLock { _events } }
    private func note(_ s: String) { lock.withLock { _events.append(s) } }

    init?(user: String, password: String, domain: String) {
        self.user = user; self.password = password; self.domain = domain
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0,
              listen(s, 16) == 0 else { close(s); return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        listener = s
        port = UInt16(bigEndian: a.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(listener, nil, nil)
                if c < 0 { return }
                if lock.withLock({ stopped }) { close(c); return }
                Thread.detachNewThread { [self] in handle(c) }
            }
        }
    }

    func stop() { lock.withLock { stopped = true }; shutdown(listener, SHUT_RDWR); close(listener) }

    private func readHead(_ fd: Int32) -> String? {
        var buf = [UInt8](); var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            buf.append(byte)
            if buf.count >= 4, buf.suffix(4) == [13, 10, 13, 10] { return String(decoding: buf, as: UTF8.self) }
            if buf.count > 64 << 10 { return nil }
        }
        return nil
    }

    private func send(_ fd: Int32, _ status: String, _ headers: [String], body: String = "") {
        let text = "HTTP/1.1 \(status)\r\n" + (headers + ["Content-Length: \(body.utf8.count)", "Connection: keep-alive"]).map { $0 + "\r\n" }.joined() + "\r\n" + body
        _ = text.utf8CString.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count - 1) }
    }

    private func handle(_ c: Int32) {
        var challenge: Data?   // the Type 2 sent on THIS connection
        while let head = readHead(c) {
            let auth = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("authorization:") }
                .map { String($0.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces) } ?? ""
            note("c\(c) auth=\(auth.prefix(24))")
            let token = ["NTLM ", "Negotiate "].first { auth.hasPrefix($0) }.flatMap { Data(base64Encoded: String(auth.dropFirst($0.count))) }
            guard let token, let type = NTLM.messageType(token) else {
                send(c, "401 Unauthorized", ["WWW-Authenticate: NTLM"]); continue
            }
            if type == 1 {
                let ch = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
                challenge = ch
                let m = NTLM.challengeMessage(serverChallenge: ch, targetName: domain, computer: "SERVER")
                send(c, "401 Unauthorized", ["WWW-Authenticate: NTLM " + m.base64EncodedString()])
            } else if type == 3, let ch = challenge, let a = NTLM.parseAuthenticate(token) {
                let ok = a.user.lowercased() == user.lowercased() && NTLM.verify(a, password: password, serverChallenge: ch)
                lock.withLock { _same = true; _v2 = a.ntResponse.count > 24 }
                if ok { send(c, "200 OK", ["Content-Type: text/plain"], body: "hello \(a.domain)\\\(a.user)") }
                else { send(c, "401 Unauthorized", ["WWW-Authenticate: NTLM"]) }
                challenge = nil
            } else {
                // A Type 3 on a connection that never got our challenge: NTLM was split over connections.
                lock.withLock { _same = false }
                send(c, "401 Unauthorized", ["WWW-Authenticate: NTLM"])
            }
        }
        close(c)
    }
}
