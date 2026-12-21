import Foundation
import PostixCore

extension Tests {
    /// Fixes from the 1.2 security review.
    static func securityReview12Tests() {
        // 1. Offline: a local server can't send us out with a redirect.
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(s, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        let port = UInt16(bigEndian: a.sin_port)
        let acceptor = Thread {
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = read(c, &buf, buf.count)
                let resp = "HTTP/1.1 302 Found\r\nLocation: http://exfil.postix-review.invalid/steal?token=abc\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = resp.withCString { write(c, $0, strlen($0)) }
                close(c)
            }
        }
        acceptor.start()
        defer { shutdown(s, SHUT_RDWR); close(s) }
        let wasOnline = NetworkMode.isOnline
        NetworkMode.isOnline = false
        let transport = URLSessionTransport(network: nil)
        let r = wait { () -> String in
            do { return "status \(try await transport.send(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/start")!, timeoutInterval: 5), options: .init(followRedirects: true)).status)" }
            catch { return error.localizedDescription }
        }
        NetworkMode.isOnline = wasOnline
        check(NetworkMode.isOfflineBlock(r) && r.contains("exfil.postix-review.invalid"), "review: Offline blocks a redirect to the internet: \(r)")

        // 2. Mock server: only local Host names (DNS rebinding).
        check(MockServer.localHost("127.0.0.1:4010") && MockServer.localHost("localhost") && MockServer.localHost("[::1]:4010") && MockServer.localHost(nil),
              "review: mock accepts local Host names")
        check(!MockServer.localHost("evil.example:4010") && !MockServer.localHost("127.0.0.1.evil.example") && !MockServer.localHost(""),
              "review: mock refuses other Host names")

        // 3. Cookie jar: no supercookies.
        let jar = CookieJar()
        jar.store([Header("Set-Cookie", "tld=1; Domain=.com; Path=/"), Header("Set-Cookie", "psl=1; Domain=co.uk; Path=/"),
                   Header("Set-Cookie", "ok=1; Domain=bank.co.uk; Path=/")], from: URL(string: "https://api.bank.co.uk/x")!)
        let names = jar.all().map(\.name).sorted()
        check(!names.contains("tld") && !names.contains("psl") && names.contains("ok"), "review: Domain=com / co.uk cookies refused: \(names)")

        // 4. YAML aliases and OpenAPI fan-out ("billion laughs") don't hang the import.
        var y = "a: &a [x, x, x, x, x, x, x, x, x, x]\n"
        var prev = "a"
        for n in ["b", "c", "d", "e", "f", "g", "h", "i"] {
            y += "\(n): &\(n) [" + Array(repeating: "*\(prev)", count: 10).joined(separator: ", ") + "]\n"
            prev = n
        }
        let t0 = Date()
        _ = try? YAML.parse(y)
        check(Date().timeIntervalSince(t0) < 2, "review: nested YAML aliases parse quickly")
        var props = "{\"type\":\"object\",\"properties\":{" + (0..<10).map { "\"p\($0)\":{\"$ref\":\"#/components/schemas/L1\"}" }.joined(separator: ",") + "}}"
        var schemas = ""
        for lvl in 1...7 {
            let next = lvl < 7 ? "{\"$ref\":\"#/components/schemas/L\(lvl + 1)\"}" : "{\"type\":\"string\"}"
            schemas += "\"L\(lvl)\":{\"type\":\"object\",\"properties\":{" + (0..<10).map { "\"p\($0)\":\(next)" }.joined(separator: ",") + "}},"
        }
        schemas.removeLast()
        let spec = "{\"openapi\":\"3.0.0\",\"info\":{\"title\":\"Fan\",\"version\":\"1\"},\"paths\":{\"/x\":{\"post\":{\"requestBody\":{\"content\":{\"application/json\":{\"schema\":\(props)}}},\"responses\":{\"200\":{\"description\":\"ok\"}}}}},\"components\":{\"schemas\":{\(schemas)}}}"
        let t1 = Date()
        let imported = try? ForeignImport.importFile(Data(spec.utf8))
        check(imported != nil && Date().timeIntervalSince(t1) < 3, "review: a fanned-out OpenAPI schema imports quickly (\(Int(Date().timeIntervalSince(t1) * 1000)) ms)")

        // 6. Import says when requests don't check the server's certificate.
        var risky = SavedRequest(name: "r", spec: RequestSpec()); risky.spec.settings.verifySSL = false
        var g = SavedRequest(name: "g", spec: RequestSpec()); g.spec.grpc = GrpcSpec(); g.spec.grpc?.insecure = true
        let note = ImportNotes.of(RequestCollection(name: "c", items: [.request(risky), .request(g)])) ?? ""
        check(note.contains("2 requests that don't check the server's certificate"), "review: import warns about unchecked certificates: \(note)")
        check(ImportNotes.of(RequestCollection(name: "c", items: [.request(SavedRequest(name: "ok", spec: RequestSpec()))])) == nil, "review: no warning for a plain collection")

        // 5. gRPC: limits are there.
        check(GrpcCall.maxMessage == 64 << 20 && GrpcCall.maxTotal == 256 << 20, "review: gRPC message and call limits")
    }
}
