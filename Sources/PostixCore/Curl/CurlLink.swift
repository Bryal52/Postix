import Foundation

/// `postix://curl?c=<curl as base64url, no padding>` — another app (Snifix) opens a request in a new Postix tab.
/// The tab is only filled in; nothing is sent until the user presses Send, since a web page can open such a link too.
public enum CurlLink {
    public static let scheme = "postix"

    /// The curl command carried by the link (`c` base64url, or `curl` as plain text), nil for any other link.
    public static func curl(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == "curl",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        if let encoded = items.first(where: { $0.name == "c" })?.value {
            var b64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
            guard let data = Data(base64Encoded: b64), let text = String(data: data, encoding: .utf8) else { return nil }
            return text
        }
        return items.first(where: { $0.name == "curl" })?.value
    }

    public static func url(for curl: String) -> URL? {
        let b64 = Data(curl.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "\(scheme)://curl?c=\(b64)")
    }
}
