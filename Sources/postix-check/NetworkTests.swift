import Foundation
import PostixCore

extension Tests {
    /// Settings → Certificates & Proxy: client certificates (mTLS) against a real TLS server that demands one,
    /// and a custom proxy (plain HTTP and CONNECT tunnels, login, bypass list), all on 127.0.0.1.
    static func networkTests() {
        // Matching and the proxy dictionary
        let c = ClientCertificate(host: "*.bank.test:8443", path: "/x.p12")
        expect(c.matches(host: "api.bank.test", port: 8443) && !c.matches(host: "api.bank.test", port: 443)
               && !c.matches(host: "bank.test.evil", port: 8443), "network: wildcard certificate host with port")
        expect(ClientCertificate(host: "https://API.test/", path: "").matches(host: "api.test", port: 443), "network: host typed as a URL still matches")
        expect(!ClientCertificate(host: "api.test", path: "", enabled: false).matches(host: "api.test", port: nil), "network: a switched-off certificate is not used")
        var px = ProxySettings()
        expect(px.dictionary == nil, "network: system proxy keeps macOS settings")
        px.mode = .none
        expect(px.dictionary?.isEmpty == true, "network: no proxy is an empty dictionary")
        px.mode = .custom; px.host = "proxy.test"; px.port = 3128; px.bypass = "intranet.test, *.corp.test"
        let d = px.dictionary ?? [:]
        expect(d[kCFNetworkProxiesHTTPProxy as String] as? String == "proxy.test" && d[kCFNetworkProxiesHTTPSPort as String] as? Int == 3128
               && (d[kCFNetworkProxiesExceptionsList as String] as? [String])?.contains("localhost") == true
               && (d[kCFNetworkProxiesExceptionsList as String] as? [String])?.contains("*.corp.test") == true, "network: custom proxy dictionary with bypass list")

        // Settings file holds no passwords
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-net-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let vault = MemoryVault()
        let cfgFile = dir.appendingPathComponent("network.json")
        let cfg = NetworkConfig(file: cfgFile, vault: vault)
        var s = NetworkSettings()
        s.certificates = [ClientCertificate(host: "localhost", path: "/nowhere.p12")]
        s.proxy.username = "alice"
        cfg.settings = s
        cfg.setPassphrase("pass-in-vault", for: s.certificates[0].id)
        cfg.proxyPassword = "proxy-pass-in-vault"
        let saved = (try? String(contentsOf: cfgFile, encoding: .utf8)) ?? ""
        expect(saved.contains("/nowhere.p12") && !saved.contains("pass-in-vault") && vault.all.count == 2, "network: passwords go to the Keychain, not network.json")
        expect(NetworkConfig(file: cfgFile, vault: vault).settings == s, "network: settings load back")
        cfg.removeCertificate(s.certificates[0].id)
        expect(cfg.settings.certificates.isEmpty && vault.all.count == 1, "network: removing a certificate removes its password")

        guard FileManager.default.isExecutableFile(atPath: openssl) else {
            print("  note: openssl not found, mTLS/proxy network checks skipped"); return
        }
        guard let pki = TestPKI(dir: dir) else { expect(false, "network: test certificates could not be made"); return }

        // mTLS: a server that demands a client certificate
        let mtlsPort = freePort()
        guard let mtls = TLSServer(port: mtlsPort, pki: pki, requireClientCert: true) else { expect(false, "network: mTLS server did not start"); return }
        defer { mtls.stop() }
        let url = URL(string: "https://localhost:\(mtlsPort)/")!
        let insecure = TransportOptions(insecure: true)   // the server's certificate comes from a throwaway CA
        func send(_ cfg: NetworkConfig?, _ u: URL = url) -> String {
            wait {
                do { return "status \(try await URLSessionTransport(network: cfg).send(URLRequest(url: u, timeoutInterval: 10), options: insecure).status)" }
                catch { return error.localizedDescription }
            }
        }
        let none = NetworkConfig(file: nil, vault: MemoryVault())
        let noCert = send(none)
        expect(noCert.contains("client certificate") && noCert.contains("Settings"), "network: no certificate → clear message: \(noCert)")

        let mt = NetworkConfig(file: nil, vault: MemoryVault())
        let row = ClientCertificate(host: "localhost:\(mtlsPort)", path: pki.p12.path)
        mt.settings = NetworkSettings(certificates: [row])
        mt.setPassphrase(pki.p12Password, for: row.id)
        expect(send(mt) == "status 200", "network: with the client certificate the mTLS server answers 200")

        mt.setPassphrase("wrong", for: row.id)
        let wrong = send(mt)
        expect(wrong.contains("wrong password"), "network: wrong certificate password is explained: \(wrong)")
        mt.setPassphrase(pki.p12Password, for: row.id)
        var moved = mt.settings; moved.certificates[0].path = dir.appendingPathComponent("missing.p12").path; mt.settings = moved
        let missing = send(mt)
        expect(missing.contains("can't read"), "network: unreadable certificate file is explained: \(missing)")
        var notP12 = mt.settings; notP12.certificates[0].path = pki.caPem.path; mt.settings = notP12
        let bad = send(mt)
        expect(bad.contains("not a .p12"), "network: a non-PKCS#12 file is explained: \(bad)")

        // Proxy: plain HTTP is forwarded by the proxy, HTTPS goes through a CONNECT tunnel to a TLS server
        let tlsPort = freePort()
        guard let tls = TLSServer(port: tlsPort, pki: pki, requireClientCert: false) else { expect(false, "network: TLS server did not start"); return }
        defer { tls.stop() }
        guard let proxy = TestProxy(tunnelTo: tlsPort) else { expect(false, "network: test proxy did not start"); return }
        defer { proxy.stop() }
        let pc = NetworkConfig(file: nil, vault: MemoryVault())
        var ps = NetworkSettings()
        ps.proxy.mode = .custom; ps.proxy.host = "127.0.0.1"; ps.proxy.port = Int(proxy.port)
        pc.settings = ps
        // *.postix-proxy.test does not exist: only the proxy can answer for it
        let plain = send(pc, URL(string: "http://api.postix-proxy.test/hello")!)
        expect(plain == "status 200" && proxy.seen.contains { $0.hasPrefix("GET http://api.postix-proxy.test/hello") }, "network: HTTP goes through the proxy: \(plain)")
        let tunnel = send(pc, URL(string: "https://api.postix-proxy.test/")!)
        expect(tunnel == "status 200" && proxy.seen.contains { $0.hasPrefix("CONNECT api.postix-proxy.test:443") }, "network: HTTPS goes through a CONNECT tunnel: \(tunnel)")

        let before = proxy.seen.count
        ps.proxy.bypass = "*.postix-proxy.test"; pc.settings = ps
        let bypassed = send(pc, URL(string: "http://api.postix-proxy.test/hello")!)
        expect(proxy.seen.count == before && bypassed.contains("Could not find host"), "network: bypassed hosts skip the proxy: \(bypassed)")
        ps.proxy.bypass = ""; pc.settings = ps

        // Proxy logins (407) are not tested here on purpose: when a proxy refuses a login, macOS may show its own
        // "proxy authentication" dialog on the user's screen, outside the app. Never run a 407 proxy in tests.

        // Proxy not running
        ps.proxy.port = Int(freePort()); pc.settings = ps
        let down = send(pc, URL(string: "http://api.postix-proxy.test/hello")!)
        expect(down.contains("Could not reach the proxy"), "network: proxy not running is explained: \(down)")
    }

    static let openssl = ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/openssl"

    /// A port nobody listens on right now.
    static func freePort() -> UInt16 {
        let s = socket(AF_INET, SOCK_STREAM, 0); defer { close(s) }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        return UInt16(bigEndian: a.sin_port)
    }

    static func connectLocal(_ port: UInt16) -> Int32? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = port.bigEndian
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r == 0 { return s }
        close(s); return nil
    }
}

/// A throwaway CA, a server certificate for localhost and a client certificate in a .p12, made with openssl.
struct TestPKI {
    let caPem: URL, serverPem: URL, serverKey: URL, p12: URL
    let p12Password = "postix-test-pass"

    init?(dir: URL) {
        func f(_ n: String) -> String { dir.appendingPathComponent(n).path }
        let steps: [[String]] = [
            ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", f("ca.key"), "-out", f("ca.pem"), "-days", "2", "-subj", "/CN=Postix Test CA"],
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", f("srv.key"), "-out", f("srv.csr"), "-subj", "/CN=localhost"],
            ["x509", "-req", "-in", f("srv.csr"), "-CA", f("ca.pem"), "-CAkey", f("ca.key"), "-set_serial", "1", "-out", f("srv.pem"), "-days", "2"],
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", f("cli.key"), "-out", f("cli.csr"), "-subj", "/CN=postix-client"],
            ["x509", "-req", "-in", f("cli.csr"), "-CA", f("ca.pem"), "-CAkey", f("ca.key"), "-set_serial", "2", "-out", f("cli.pem"), "-days", "2"],
            ["pkcs12", "-export", "-in", f("cli.pem"), "-inkey", f("cli.key"), "-out", f("cli.p12"), "-passout", "pass:\(p12Password)"],
        ]
        for args in steps {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Tests.openssl)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
        }
        caPem = URL(fileURLWithPath: f("ca.pem")); serverPem = URL(fileURLWithPath: f("srv.pem"))
        serverKey = URL(fileURLWithPath: f("srv.key")); p12 = URL(fileURLWithPath: f("cli.p12"))
    }
}

/// `openssl s_server -www` on 127.0.0.1; with `requireClientCert` the handshake fails without a certificate from the test CA.
final class TLSServer {
    private let process = Process()

    init?(port: UInt16, pki: TestPKI, requireClientCert: Bool) {
        process.executableURL = URL(fileURLWithPath: Tests.openssl)
        var args = ["s_server", "-accept", "127.0.0.1:\(port)", "-cert", pki.serverPem.path, "-key", pki.serverKey.path, "-www", "-quiet"]
        if requireClientCert { args += ["-Verify", "1", "-CAfile", pki.caPem.path] }
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        for _ in 0..<100 {   // up to 5 s for it to listen
            if let s = Tests.connectLocal(port) { close(s); return }
            usleep(50_000)
        }
        stop(); return nil
    }

    func stop() { if process.isRunning { process.terminate(); process.waitUntilExit() } }
}

/// A tiny HTTP proxy on 127.0.0.1: answers absolute-URI requests itself and tunnels CONNECT to a local TLS port.
/// With `credentials` set ("user:pass") it wants Basic Proxy-Authorization and answers 407 otherwise.
final class TestProxy: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let tunnelPort: UInt16
    private let lock = NSLock()
    private var _seen: [String] = []
    private var _credentials: String?
    private var stopped = false
    var seen: [String] { lock.withLock { _seen } }
    var credentials: String? {
        get { lock.withLock { _credentials } }
        set { lock.withLock { _credentials = newValue } }
    }

    init?(tunnelTo tunnelPort: UInt16) {
        self.tunnelPort = tunnelPort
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
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() {
        lock.withLock { stopped = true }
        shutdown(listener, SHUT_RDWR); close(listener)
    }

    private func acceptLoop() {
        while true {
            let c = accept(listener, nil, nil)
            if c < 0 { return }
            if lock.withLock({ stopped }) { close(c); return }
            Thread.detachNewThread { [self] in handle(c) }
        }
    }

    private func readHead(_ fd: Int32) -> String? {
        var buf = [UInt8](); var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            buf.append(byte)
            if buf.count >= 4, buf.suffix(4) == [13, 10, 13, 10] { return String(decoding: buf, as: UTF8.self) }
            if buf.count > 64 << 10 { return nil }
        }
        return nil
    }

    private func write(_ fd: Int32, _ text: String) { _ = text.utf8CString.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count - 1) } }

    private func handle(_ c: Int32) {
        while let head = readHead(c) {
            let lines = head.components(separatedBy: "\r\n")
            let requestLine = lines.first ?? ""
            lock.withLock { _seen.append(requestLine) }
            if let want = credentials {
                let given = lines.first { $0.lowercased().hasPrefix("proxy-authorization:") }
                    .map { String($0.dropFirst("proxy-authorization:".count)).trimmingCharacters(in: .whitespaces) }
                if given != "Basic " + Data(want.utf8).base64EncodedString() {
                    write(c, "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"postix-test\"\r\nContent-Length: 0\r\n\r\n")
                    continue   // keep-alive: the client retries on this connection with a login
                }
            }
            if requestLine.hasPrefix("CONNECT ") {
                guard let up = Tests.connectLocal(tunnelPort) else { write(c, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n"); break }
                write(c, "HTTP/1.1 200 Connection Established\r\n\r\n")
                pipe(c, up)
                return
            }
            let body = "via postix test proxy"
            write(c, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        }
        close(c)
    }

    /// Copies both ways until either side closes.
    private func pipe(_ a: Int32, _ b: Int32) {
        let done = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            done.enter()
            Thread.detachNewThread {
                var buf = [UInt8](repeating: 0, count: 16 << 10)
                while true {
                    let n = read(from, &buf, buf.count)
                    if n <= 0 { break }
                    if Darwin.write(to, buf, n) != n { break }
                }
                shutdown(to, SHUT_WR)
                done.leave()
            }
        }
        done.wait()
        close(a); close(b)
    }
}
