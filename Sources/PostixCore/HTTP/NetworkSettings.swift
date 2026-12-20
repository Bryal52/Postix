import Foundation
import Security

/// A client certificate (mTLS) for one host: a .p12 / .pfx file. Its password lives in the Keychain, never in the file.
public struct ClientCertificate: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// "api.bank.test", "*.bank.test", optionally with ":port".
    public var host = ""
    /// Path to the .p12 / .pfx file.
    public var path = ""
    public var enabled = true

    public init(id: UUID = UUID(), host: String = "", path: String = "", enabled: Bool = true) {
        self.id = id; self.host = host; self.path = path; self.enabled = enabled
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// The host pattern and the port, if one was given ("api.test:8443" → ("api.test", 8443)).
    public var pattern: (host: String, port: Int?) {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["https://", "http://"] where h.hasPrefix(prefix) { h.removeFirst(prefix.count) }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        if let colon = h.lastIndex(of: ":"), let p = Int(h[h.index(after: colon)...]) { return (String(h[..<colon]), p) }
        return (h, nil)
    }

    /// Exact host, or "*.domain" for any subdomain of it; the port must match when one is given.
    public func matches(host: String, port: Int?) -> Bool {
        let (h, p) = pattern
        guard enabled, !h.isEmpty else { return false }
        if let p, let port, p != port { return false }
        let host = host.lowercased()
        if h.hasPrefix("*.") { return host.hasSuffix(String(h.dropFirst(1))) }
        return host == h
    }
}

public enum ProxyMode: String, Codable, CaseIterable, Sendable {
    /// The proxy set in macOS System Settings (what Postix always did).
    case system
    /// Straight to the server, ignoring any system proxy.
    case none
    /// The proxy below.
    case custom

    public var title: String {
        switch self {
        case .system: return "System proxy"
        case .none: return "No proxy"
        case .custom: return "Custom proxy"
        }
    }
}

public struct ProxySettings: Codable, Equatable, Sendable {
    public var mode: ProxyMode = .system
    public var host = ""
    public var port = 8080
    /// Which traffic goes through the custom proxy (as Postman's "Proxy type" boxes).
    public var forHTTP = true
    public var forHTTPS = true
    /// Basic auth to the proxy; the password is in the Keychain.
    public var username = ""
    /// Hosts that skip the proxy, comma separated: "intranet.test, *.corp.test". localhost always does.
    public var bypass = ""

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(ProxyMode.self, forKey: .mode)) ?? .system
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 8080
        forHTTP = try c.decodeIfPresent(Bool.self, forKey: .forHTTP) ?? true
        forHTTPS = try c.decodeIfPresent(Bool.self, forKey: .forHTTPS) ?? true
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        bypass = try c.decodeIfPresent(String.self, forKey: .bypass) ?? ""
    }

    public static let alwaysBypassed = ["localhost", "127.0.0.1", "::1"]

    public var bypassList: [String] {
        let mine = bypass.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Self.alwaysBypassed + mine.filter { !Self.alwaysBypassed.contains($0) }
    }

    /// For URLSessionConfiguration.connectionProxyDictionary: nil keeps the system proxy, [:] means none.
    public var dictionary: [AnyHashable: Any]? {
        switch mode {
        case .system: return nil
        case .none: return [:]
        case .custom:
            let h = host.trimmingCharacters(in: .whitespaces)
            guard !h.isEmpty, (1...65535).contains(port) else { return [:] }
            var d: [AnyHashable: Any] = [kCFNetworkProxiesExceptionsList as String: bypassList]
            if forHTTP {
                d[kCFNetworkProxiesHTTPEnable as String] = 1
                d[kCFNetworkProxiesHTTPProxy as String] = h
                d[kCFNetworkProxiesHTTPPort as String] = port
            }
            if forHTTPS {
                d[kCFNetworkProxiesHTTPSEnable as String] = 1
                d[kCFNetworkProxiesHTTPSProxy as String] = h
                d[kCFNetworkProxiesHTTPSPort as String] = port
            }
            return d
        }
    }
}

public struct NetworkSettings: Codable, Equatable, Sendable {
    public var certificates: [ClientCertificate] = []
    public var proxy = ProxySettings()

    public init(certificates: [ClientCertificate] = [], proxy: ProxySettings = ProxySettings()) {
        self.certificates = certificates; self.proxy = proxy
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        certificates = try c.decodeIfPresent([ClientCertificate].self, forKey: .certificates) ?? []
        proxy = try c.decodeIfPresent(ProxySettings.self, forKey: .proxy) ?? ProxySettings()
    }
}

/// Settings → Certificates & Proxy, as every request sees them: Send, Runner, Flows, OAuth, pm.sendRequest.
/// Saved to network.json next to the workspace (hosts, paths, proxy address); passwords go to the Keychain.
public final class NetworkConfig: @unchecked Sendable {
    public static let shared = NetworkConfig(
        file: WorkspaceStore.defaultDirectory.appendingPathComponent("network.json"),
        vault: KeychainVault(service: "com.umid.postix.network"))

    public let file: URL?
    public let vault: SecretVault
    private let lock = NSLock()
    private var current: NetworkSettings
    private var gen = 0
    private var identities: [String: SecIdentity] = [:]

    public init(file: URL?, vault: SecretVault) {
        self.file = file
        self.vault = vault
        current = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(NetworkSettings.self, from: $0) } ?? NetworkSettings()
    }

    /// Changing it saves the file and makes the next request use the new settings.
    public var settings: NetworkSettings {
        get { lock.withLock { current } }
        set {
            let changed: Bool = lock.withLock {
                guard newValue != current else { return false }
                current = newValue; gen += 1; identities = [:]
                return true
            }
            if changed { save() }
        }
    }

    /// Bumped on every change: transports rebuild their sessions.
    public var generation: Int { lock.withLock { gen } }

    private func save() {
        guard let file else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(settings) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Whether a request to `url` goes through the custom proxy (not bypassed, its scheme switched on).
    public func viaCustomProxy(_ url: URL) -> Bool {
        let p = settings.proxy
        guard p.mode == .custom, !p.host.trimmingCharacters(in: .whitespaces).isEmpty, let host = url.host?.lowercased() else { return false }
        let https = url.scheme?.lowercased() == "https"
        guard https ? p.forHTTPS : p.forHTTP else { return false }
        return !p.bypassList.contains { pattern in
            let b = pattern.lowercased()
            if b.hasPrefix("*.") { return host.hasSuffix(String(b.dropFirst(1))) }
            if b.hasPrefix(".") { return host.hasSuffix(b) }
            return host == b
        }
    }

    // MARK: Secrets

    private static func certKey(_ id: UUID) -> String { "cert.\(id.uuidString)" }
    private static let proxyKey = "proxy.password"

    public func passphrase(for id: UUID) -> String { vault.get(Self.certKey(id)) ?? "" }

    /// Empty removes it. False when the Keychain refused it.
    @discardableResult public func setPassphrase(_ value: String, for id: UUID) -> Bool {
        lock.withLock { identities = [:]; gen += 1 }
        if value.isEmpty { vault.remove(Self.certKey(id)); return true }
        return vault.set(Self.certKey(id), value)
    }

    public var proxyPassword: String {
        get { vault.get(Self.proxyKey) ?? "" }
        set {
            lock.withLock { gen += 1 }
            if newValue.isEmpty { vault.remove(Self.proxyKey) } else { vault.set(Self.proxyKey, newValue) }
        }
    }

    /// Takes a certificate row out, with its password.
    public func removeCertificate(_ id: UUID) {
        vault.remove(Self.certKey(id))
        var s = settings
        s.certificates.removeAll { $0.id == id }
        settings = s
    }

    // MARK: Client certificates

    public enum CertificateError: Error, LocalizedError, Equatable {
        case unreadable(path: String, host: String)
        case wrongPassword(host: String)
        case notPKCS12(path: String)
        case noIdentity(path: String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let p, let h): return "Client certificate for \(h): can't read \(p). Check the path in Settings → Certificates & Proxy."
            case .wrongPassword(let h): return "Client certificate for \(h): wrong password. Fix it in Settings → Certificates & Proxy."
            case .notPKCS12(let p): return "Client certificate \(p) is not a .p12 / .pfx file (PKCS#12)."
            case .noIdentity(let p): return "Client certificate \(p) has no private key in it."
            }
        }
    }

    /// The certificate row for this host, if one is set up.
    public func certificate(host: String, port: Int?) -> ClientCertificate? {
        settings.certificates.first { $0.matches(host: host, port: port) }
    }

    /// The identity to answer a client-certificate request with: nil when no row matches the host.
    public func identity(host: String, port: Int?) -> Result<SecIdentity, CertificateError>? {
        guard let cert = certificate(host: host, port: port) else { return nil }
        let path = (cert.path as NSString).expandingTildeInPath
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheKey = "\(cert.id)|\(path)|\(mtime)"
        if let id = lock.withLock({ identities[cacheKey] }) { return .success(id) }
        let r = Self.loadIdentity(path: path, passphrase: passphrase(for: cert.id), host: host)
        if case .success(let id) = r { lock.withLock { identities[cacheKey] = id } }
        return r
    }

    /// Opens a PKCS#12 file in memory (it is not added to your Keychain).
    public static func loadIdentity(path: String, passphrase: String, host: String) -> Result<SecIdentity, CertificateError> {
        guard let data = FileManager.default.contents(atPath: path) else { return .failure(.unreadable(path: path, host: host)) }
        var opts: [String: Any] = [kSecImportExportPassphrase as String: passphrase]
        if #available(macOS 15, *) { opts[kSecImportToMemoryOnly as String] = true }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, opts as CFDictionary, &items)
        switch status {
        case errSecSuccess: break
        case errSecAuthFailed, errSecPkcs12VerifyFailure: return .failure(.wrongPassword(host: host))
        default: return .failure(.notPKCS12(path: path))
        }
        guard let first = (items as? [[String: Any]])?.first, let any = first[kSecImportItemIdentity as String] else {
            return .failure(.noIdentity(path: path))
        }
        return .success(any as! SecIdentity)   // CF type: the cast can't fail
    }
}
