import Foundation
import Network

/// Online / Offline. Postix starts Offline on every launch: only local destinations (this Mac, the local
/// network) are reached until the user switches to Online. Never persisted.
public enum NetworkMode {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _online = false

    public static var isOnline: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _online }
        set { lock.lock(); _online = newValue; lock.unlock() }
    }

    /// Why a request to `url` isn't sent right now; nil when it may go.
    public static func blockReason(for url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else { return nil }
        return blockReason(host: host)
    }

    /// Why `host` can't be reached right now; nil when it may.
    public static func blockReason(host: String) -> String? {
        // The mode switched off in Settings → Features: Postix works online.
        if isOnline || !Feature.networkMode.isOn || isLocal(host) { return nil }
        return message(host)
    }

    public static func message(_ host: String) -> String {
        "Postix is Offline, so it doesn't send requests to \(host). Switch to Online (top right) to send it."
    }

    /// Called whenever something was not sent because of Offline (the app shows a hint at the switch).
    nonisolated(unsafe) public static var onBlocked: (@Sendable () -> Void)?
    public static func blocked() { onBlocked?() }

    /// The marker the UI looks for to tell an Offline block from a real failure.
    public static let marker = "Postix is Offline"
    public static func isOfflineBlock(_ error: String?) -> Bool { error?.hasPrefix(marker) == true }

    /// This Mac or the local network: allowed even Offline.
    public static func isLocal(_ rawHost: String) -> Bool {
        var h = rawHost.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty { return true }
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
        if let v4 = ipv4(h) {
            let (a, b) = (v4[0], v4[1])
            return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || v4 == [0, 0, 0, 0]
        }
        if h.contains(":") {
            if let zone = h.firstIndex(of: "%") { h = String(h[..<zone]) }
            guard let v6 = IPv6Address(h) else { return false }
            let b = [UInt8](v6.rawValue)
            if b.allSatisfy({ $0 == 0 }) { return true }                                  // ::
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }            // ::1
            if b[0] & 0xFE == 0xFC { return true }                                        // fc00::/7
            if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return true }                        // fe80::/10
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {     // ::ffff:a.b.c.d
                return isLocal("\(b[12]).\(b[13]).\(b[14]).\(b[15])")
            }
            return false
        }
        // A single-label name ("nas", "printer"): the local network.
        return !h.contains(".")
    }

    static func ipv4(_ h: String) -> [Int]? {
        let p = h.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        let n = p.compactMap { Int($0) }
        guard n.count == 4, n.allSatisfy({ (0...255).contains($0) }), p.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        return n
    }

    // MARK: Network check

    /// Replaced in tests: answers whether the internet can be reached. The real one never runs in selftest.
    nonisolated(unsafe) public static var probe: @Sendable () async -> Bool = { await realProbe() }

    /// Asked by the user ("Check network"), so it runs in Offline mode too.
    public static func checkNetwork() async -> Bool { await probe() }

    static func realProbe() async -> Bool {
        guard await pathSatisfied() else { return false }
        var r = URLRequest(url: URL(string: "https://captive.apple.com/hotspot-detect.html")!)
        r.httpMethod = "HEAD"
        r.timeoutInterval = 5
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        config.waitsForConnectivity = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, resp) = try? await session.data(for: r), let http = resp as? HTTPURLResponse else { return false }
        return (200..<400).contains(http.statusCode)
    }

    static func pathSatisfied() async -> Bool {
        await withCheckedContinuation { k in
            let m = NWPathMonitor()
            let once = Once()
            m.pathUpdateHandler = { p in
                if once.fire() { m.cancel(); k.resume(returning: p.status == .satisfied) }
            }
            m.start(queue: DispatchQueue(label: "postix.netcheck"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if once.fire() { m.cancel(); k.resume(returning: false) }
            }
        }
    }

    final class Once: @unchecked Sendable {
        private let l = NSLock()
        private var done = false
        func fire() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true }
    }
}
