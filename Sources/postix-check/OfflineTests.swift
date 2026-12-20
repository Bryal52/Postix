import Foundation
import PostixCore

extension Tests {
    /// Postix with no internet: nothing waits for a connection, local servers still answer,
    /// and a failed request says why (offline, no such host, nothing listening).
    static func offlineTests() {
        // Explanations for the errors macOS gives when Wi-Fi is off or the address is wrong
        let u = URL(string: "http://api.test:8080/x")!
        expect(URLSessionTransport.explain(URLError(.notConnectedToInternet), url: u, timeout: 30).hasPrefix("No internet connection"), "offline: says there is no internet")
        expect(URLSessionTransport.explain(URLError(.cannotFindHost), url: u, timeout: 30) == "Could not find host \"api.test\". Check the address, or your internet connection.", "offline: unknown host explained")
        expect(URLSessionTransport.explain(URLError(.cannotConnectToHost), url: u, timeout: 30).hasPrefix("Could not connect to api.test:8080"), "offline: nothing listening explained")
        expect(URLSessionTransport.explain(URLError(.timedOut), url: u, timeout: 12.5) == "No response in 12.5 s (timeout)", "offline: timeout explained")

        // A port nobody listens on: the real transport fails at once, it does not wait for connectivity
        let port: UInt16 = {
            let s = socket(AF_INET, SOCK_STREAM, 0); defer { close(s) }
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
            return UInt16(bigEndian: a.sin_port)   // closed again when this returns
        }()
        let closed = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!, timeoutInterval: 20)
        let start = Date()
        let r: String = wait { do { _ = try await URLSessionTransport().send(closed, options: .init()); return "sent" } catch { return error.localizedDescription } }
        expect(r.hasPrefix("Could not connect to 127.0.0.1:\(port)") && Date().timeIntervalSince(start) < 3,
               "offline: a closed local port fails at once with a clear reason (\(String(format: "%.2f", Date().timeIntervalSince(start))) s): \(r)")

        // .invalid never resolves (RFC 6761): the answer comes back quickly with or without internet
        let t2 = Date()
        let r2: String = wait { do { _ = try await URLSessionTransport().send(URLRequest(url: URL(string: "http://postix-offline-check.invalid/")!, timeoutInterval: 20), options: .init()); return "sent" } catch { return error.localizedDescription } }
        expect(r2.hasPrefix("Could not find host \"postix-offline-check.invalid\"") && Date().timeIntervalSince(t2) < 10, "offline: unknown host fails fast: \(r2)")
    }
}
