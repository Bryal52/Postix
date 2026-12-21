import CryptoKit
import Foundation

/// A cookie as Postix keeps it (Postman's cookie jar).
public struct StoredCookie: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    /// Without a leading dot.
    public var domain: String
    public var path: String
    public var expires: Date?
    public var secure: Bool
    public var httpOnly: Bool
    /// Set without a Domain attribute: only for exactly this host.
    public var hostOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/", expires: Date? = nil,
                secure: Bool = false, httpOnly: Bool = false, hostOnly: Bool = true) {
        self.name = name; self.value = value; self.domain = domain.lowercased(); self.path = path.isEmpty ? "/" : path
        self.expires = expires; self.secure = secure; self.httpOnly = httpOnly; self.hostOnly = hostOnly
    }

    func isExpired(_ now: Date) -> Bool { expires.map { $0 <= now } ?? false }

    func matches(_ url: URL, now: Date) -> Bool {
        guard !isExpired(now), let host = url.host?.lowercased() else { return false }
        let domainOK = hostOnly ? host == domain : (host == domain || host.hasSuffix("." + domain))
        guard domainOK else { return false }
        if secure, url.scheme?.lowercased() != "https" { return false }
        let p = url.path.isEmpty ? "/" : url.path
        return p == path || p.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }
}

/// Cookies from responses, sent back on later requests to the same site, readable and writable from scripts
/// (pm.cookies, pm.cookies.jar()). Kept between launches; encrypted like the other data files when that is on.
/// Values never go to the log.
public final class CookieJar: @unchecked Sendable {
    public static var defaultFile: URL { WorkspaceStore.defaultDirectory.appendingPathComponent("cookies.json") }

    private let lock = NSLock()
    private var cookies: [StoredCookie] = []
    private let file: URL?
    private let keySource: (() -> SymmetricKey?)?
    private var loaded = false
    /// Bumped on every change (the UI can tell).
    public private(set) var version = 0

    /// - file: nil keeps the jar in memory only (tests, one-off runs).
    /// - key: when it returns a key, the file is written sealed (AES-GCM).
    public init(file: URL? = nil, key: (() -> SymmetricKey?)? = nil) {
        self.file = file; self.keySource = key
        if file == nil { loaded = true }
    }

    /// The app's jar: next to the workspace, sealed when data-file encryption is on.
    public static let app = CookieJar(file: CookieJar.defaultFile, key: { Features.encryptFiles ? DataKey.app : nil })

    // MARK: Reading and writing

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let file, var data = try? Data(contentsOf: file) else { return }
        if SealedFile.isSealed(data) {
            guard let k = DataKey.app, let plain = SealedFile.open(data, key: k) else {
                let aside = file.deletingLastPathComponent().appendingPathComponent("cookies-unreadable-\(Int(Date().timeIntervalSince1970)).bin")
                try? FileManager.default.moveItem(at: file, to: aside)
                Log.error("cookies", "Could not decrypt the cookie jar: moved aside as \(aside.lastPathComponent)")
                return
            }
            data = plain
        }
        cookies = ((try? JSONDecoder().decode([StoredCookie].self, from: data)) ?? []).filter { !$0.isExpired(Date()) }
    }

    private func save() {
        guard let file else { return }
        guard let json = try? JSONEncoder().encode(cookies) else { return }
        let out = (keySource?()).flatMap { try? SealedFile.seal(json, key: $0) } ?? json
        do { try SecureFile.write(out, to: file) } catch { Log.error("cookies", "Could not save the cookie jar: \(error.localizedDescription)") }
    }

    private func change(_ body: (inout [StoredCookie]) -> Void) {
        lock.withLock {
            loadIfNeeded()
            body(&cookies)
            version += 1
            save()
        }
    }

    // MARK: From responses, to requests

    /// Keeps the cookies a response set (Set-Cookie, joined or one per header).
    /// A domain cookies must not be set for: one label ("com"), or a common public second level ("co.uk", "com.uz").
    static func publicSuffixLike(_ domain: String) -> Bool {
        let labels = domain.lowercased().split(separator: ".")
        if labels.count <= 1 { return true }
        let second: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "mil", "int", "biz", "info", "nom", "ltd", "plc", "me", "sch"]
        return labels.count == 2 && second.contains(String(labels[0]))
    }

    public func store(_ headers: [Header], from url: URL, now: Date = Date()) {
        let sets = headers.filter { $0.name.caseInsensitiveCompare("Set-Cookie") == .orderedSame }.map(\.value)
        guard !sets.isEmpty else { return }
        var parsed: [HTTPCookie] = []
        for s in sets { parsed += HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": s], for: url) }
        guard !parsed.isEmpty else { return }
        change { list in
            for c in parsed {
                let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                let raw = sets.first { $0.contains(c.name + "=") } ?? ""
                let hostOnly = !raw.lowercased().contains("domain=")
                // No "supercookies": a Domain= that is a top-level or public second-level domain (com, uz, co.uk…)
                // would follow the user to every API under it.
                if !hostOnly && Self.publicSuffixLike(d) { continue }
                let new = StoredCookie(name: c.name, value: c.value, domain: d, path: c.path, expires: c.expiresDate,
                                       secure: c.isSecure, httpOnly: c.isHTTPOnly, hostOnly: hostOnly)
                list.removeAll { $0.name == new.name && $0.domain == new.domain && $0.path == new.path }
                if !new.isExpired(now) { list.append(new) }   // an expiry in the past deletes it
            }
        }
    }

    /// Cookies to send to `url`, longest path first (RFC 6265 order).
    public func cookies(for url: URL, now: Date = Date()) -> [StoredCookie] {
        lock.withLock {
            loadIfNeeded()
            return cookies.filter { $0.matches(url, now: now) }.sorted { $0.path.count > $1.path.count }
        }
    }

    /// The Cookie header for `url`, or nil when there's nothing to send.
    public func header(for url: URL) -> String? {
        let list = cookies(for: url)
        return list.isEmpty ? nil : list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    // MARK: pm.cookies.jar()

    public func set(_ url: URL, name: String, value: String, path: String = "/", expires: Date? = nil, secure: Bool = false, httpOnly: Bool = false) {
        guard let host = url.host?.lowercased(), !name.isEmpty else { return }
        change { list in
            list.removeAll { $0.name == name && $0.domain == host && $0.path == path }
            list.append(StoredCookie(name: name, value: value, domain: host, path: path, expires: expires, secure: secure, httpOnly: httpOnly, hostOnly: true))
        }
    }

    public func unset(_ url: URL, name: String) {
        let match = cookies(for: url).filter { $0.name == name }
        guard !match.isEmpty else { return }
        change { list in list.removeAll { match.contains($0) } }
    }

    /// Removes every cookie that would be sent to `url`.
    public func clear(_ url: URL) {
        let match = cookies(for: url)
        guard !match.isEmpty else { return }
        change { list in list.removeAll { match.contains($0) } }
    }

    public func all() -> [StoredCookie] { lock.withLock { loadIfNeeded(); return cookies } }

    public func removeAll() { change { $0 = [] } }

    /// Removes the cookies of one domain (Manage Cookies).
    public func remove(domain: String) { change { list in list.removeAll { $0.domain == domain.lowercased() } } }
}
