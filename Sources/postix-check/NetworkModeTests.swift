import CryptoKit
import Foundation
import PostixCore

extension Tests {
    /// Offline (the default in the app): only this Mac and the local network are reached; Online sends everywhere.
    static func networkModeTests() {
        let wasOnline = NetworkMode.isOnline
        defer { NetworkMode.isOnline = wasOnline }
        NetworkMode.isOnline = false

        // Which hosts count as local
        let local = ["localhost", "LOCALHOST", "api.localhost", "printer.local", "nas", "127.0.0.1", "127.8.9.10", "10.0.0.5", "172.16.0.1",
                     "172.31.255.255", "192.168.1.20", "169.254.3.4", "0.0.0.0", "::1", "[::1]", "::", "fd12:3456::1", "fc00::1",
                     "fe80::1", "fe80::1%en0", "::ffff:192.168.1.1", "[::ffff:127.0.0.1]", "localhost."]
        let remote = ["api.bank.test", "example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "11.0.0.1", "169.255.0.1",
                      "2001:4860:4860::8888", "[2a00:1450::1]", "::ffff:8.8.8.8", "localhost.evil.com", "127.0.0.1.nip.io", "1.2.3"]
        for h in local { check(NetworkMode.isLocal(h), "offline: \(h) is local") }
        for h in remote { check(!NetworkMode.isLocal(h), "offline: \(h) is not local") }
        check(NetworkMode.blockReason(host: "api.bank.test") == "Postix is Offline, so it doesn't send requests to api.bank.test. Switch to Online (top right) to send it.",
              "offline: the reason says what to do")
        check(NetworkMode.isOfflineBlock(NetworkMode.blockReason(host: "x.com")) && !NetworkMode.isOfflineBlock("Could not connect"), "offline: the block is recognizable")
        NetworkMode.isOnline = true
        check(NetworkMode.blockReason(host: "api.bank.test") == nil, "online: nothing blocked")
        NetworkMode.isOnline = false

        // The transport refuses before connecting: a listener on a "remote-looking" name proves nothing arrived.
        // 127.0.0.1 still works Offline.
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(s, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        let port = UInt16(bigEndian: a.sin_port)
        let accepted = AcceptCounter()
        let acceptor = Thread {
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { return }
                accepted.add()
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = read(c, &buf, buf.count)
                let resp = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                _ = resp.withCString { write(c, $0, strlen($0)) }
                close(c)
            }
        }
        acceptor.start()
        defer { shutdown(s, SHUT_RDWR); close(s) }

        let transport = URLSessionTransport(network: nil)
        func send(_ url: String) -> String {
            wait {
                do { return "status \(try await transport.send(URLRequest(url: URL(string: url)!, timeoutInterval: 5), options: .init()).status)" }
                catch { return error.localizedDescription }
            }
        }
        let t0 = Date()
        let blocked = send("http://api.bank.test:\(port)/pay")
        check(NetworkMode.isOfflineBlock(blocked) && blocked.contains("api.bank.test") && Date().timeIntervalSince(t0) < 1, "offline: a remote request is refused at once: \(blocked)")
        check(send("http://127.0.0.1:\(port)/ok") == "status 200", "offline: this Mac still answers")
        check(accepted.count == 1, "offline: only the local request connected (\(accepted.count))")
        check(NetworkMode.isOfflineBlock(send("https://8.8.8.8/")), "offline: a public IP is refused")

        // pm.sendRequest goes through the same transport
        let store = VariableStore()
        let req = ScriptRequest(url: "http://127.0.0.1:\(port)/", method: "GET", headers: [], body: nil)
        let engine = ScriptEngine(pre: #"pm.sendRequest("https://api.bank.test/token", (e, r) => pm.environment.set("err", e ? String(e.message || e) : "none"));"#,
                                  post: "", store: store, transport: transport)
        _ = wait { await engine.run(.pre, request: req, locals: [:], iteration: 0) }
        check(NetworkMode.isOfflineBlock(store.get(.environment, "err")), "offline: pm.sendRequest gets the reason: \(store.get(.environment, "err") ?? "nil")")

        // Online: the same remote-looking host is tried for real (it doesn't exist, so DNS fails — but it was sent)
        NetworkMode.isOnline = true
        let online = send("http://postix-online-check.invalid/")
        check(!NetworkMode.isOfflineBlock(online) && online.contains("Could not find host"), "online: requests leave the Mac: \(online)")
        NetworkMode.isOnline = false

        // The network check is injectable and never hits the internet here
        let keep = NetworkMode.probe
        NetworkMode.probe = { true }
        check(wait { await NetworkMode.checkNetwork() }, "network check: available")
        NetworkMode.probe = { false }
        check(!wait { await NetworkMode.checkNetwork() }, "network check: not available")
        NetworkMode.probe = keep

        // The choice is remembered in an always-encrypted settings file
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.bin")
        let key = SymmetricKey(size: .bits256)
        let st = AppSettingsStore(file: file, key: { key })
        check(st.load() == .init(online: false), "settings: Offline when nothing is saved")
        check(st.save(.init(online: true)), "settings: saved")
        let bytes = (try? Data(contentsOf: file)) ?? Data()
        check(SealedFile.isSealed(bytes) && !String(decoding: bytes, as: UTF8.self).lowercased().contains("online"), "settings: the file is encrypted")
        check(AppSettingsStore(file: file, key: { key }).load().online, "settings: Online restored on the next launch")
        check(!AppSettingsStore(file: file, key: { nil }).save(.init(online: true)) && SealedFile.isSealed((try? Data(contentsOf: file)) ?? Data()),
              "settings: no key → nothing written, never plain")
        let other = AppSettingsStore(file: file, key: { SymmetricKey(size: .bits256) })
        check(other.load() == .init(online: false) && !FileManager.default.fileExists(atPath: file.path) && other.problem?.contains("settings-unreadable-") == true,
              "settings: unreadable → Offline, the file set aside")
        let aside = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("settings-unreadable-") }
        check(aside.count == 1, "settings: the unreadable file is kept")
        try? Data("{\"online\":true}".utf8).write(to: file)
        check(!AppSettingsStore(file: file, key: { key }).load().online, "settings: a plain (unencrypted) file is not trusted")
    }

    final class AcceptCounter: @unchecked Sendable {
        private let l = NSLock()
        private var n = 0
        func add() { l.lock(); n += 1; l.unlock() }
        var count: Int { l.lock(); defer { l.unlock() }; return n }
    }
}
