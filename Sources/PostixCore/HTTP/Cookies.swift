import Foundation

/// A cookie the server set (the response's Cookies tab).
public struct Cookie: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(domain)\(path)\(name)" }
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expires: Date?
    public var httpOnly = false
    public var secure = false

    /// One `Set-Cookie` value; domain and path default to the request URL's.
    public static func parse(setCookie: String, url: URL) -> Cookie? {
        let parts = setCookie.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, let eq = first.firstIndex(of: "=") else { return nil }
        let name = String(first[..<eq]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        var c = Cookie(name: name, value: String(first[first.index(after: eq)...]), domain: url.host ?? "", path: "/")
        for attr in parts.dropFirst() {
            let kv = attr.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let key = kv[0].lowercased(), val = kv.count > 1 ? kv[1] : ""
            switch key {
            case "domain" where !val.isEmpty: c.domain = val
            case "path" where !val.isEmpty: c.path = val
            case "expires": c.expires = c.expires ?? httpDate(val)
            case "max-age": if let s = Double(val) { c.expires = Date().addingTimeInterval(s) }
            case "httponly": c.httpOnly = true
            case "secure": c.secure = true
            default: break
            }
        }
        return c
    }

    public static func from(headers: [Header], url: URL) -> [Cookie] {
        headers.filter { $0.name.caseInsensitiveCompare("Set-Cookie") == .orderedSame }
            .compactMap { parse(setCookie: $0.value, url: url) }
    }

    private static func httpDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE, dd-MMM-yyyy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
