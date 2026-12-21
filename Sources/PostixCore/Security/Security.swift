import Foundation

/// URLs and headers made safe to write into the log: query values and passwords in the URL are hidden.
public enum Redact {
    /// `https://u:p@h/p?token=abc&page=2` → `https://u:***@h/p?token=***&page=***`. Names stay, values go.
    public static func url(_ s: String) -> String {
        // By hand, not URLComponents: the text stays as typed ({{variables}} included), only values are hidden.
        var head = s, fragment = ""
        if let h = head.firstIndex(of: "#") { fragment = String(head[h...]); head = String(head[..<h]) }
        head = head.replacingOccurrences(of: #"(://[^/?#@:]+):[^/?#@]*@"#, with: "$1:***@", options: .regularExpression)
        guard let q = head.firstIndex(of: "?") else { return head + fragment }
        let names = head[head.index(after: q)...].split(separator: "&", omittingEmptySubsequences: false)
            .map { $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
        return String(head[..<q]) + "?" + names.map { "\($0)=***" }.joined(separator: "&") + fragment
    }

    /// Headers that must not follow a redirect to another site (curl drops them the same way).
    public static let credentialHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization"]

    /// The redirected request without credentials when it leaves the original site (scheme, host or port change).
    public static func redirect(_ new: URLRequest, from original: URL?) -> URLRequest {
        guard let to = new.url, let from = original, !sameOrigin(from, to) else { return new }
        var r = new
        for name in r.allHTTPHeaderFields?.keys.map({ $0 }) ?? [] where credentialHeaders.contains(name.lowercased()) {
            r.setValue(nil, forHTTPHeaderField: name)
        }
        return r
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ u: URL) -> Int? { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : (u.scheme?.lowercased() == "http" ? 80 : nil)) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }
}

/// Postix's files hold tokens and secrets: only the user may read them (folders 0700, files 0600).
public enum SecureFile {
    public static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    public static func write(_ data: Data, to url: URL) throws {
        try makeDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Tightens a folder written by an older version: the folder and everything in it.
    public static func tighten(_ dir: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for case let u as URL in e {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            try? fm.setAttributes([.posixPermissions: isDir ? 0o700 : 0o600], ofItemAtPath: u.path)
        }
    }
}

/// What an imported collection or environment will do on its own, said once at import time.
public enum ImportNotes {
    public static func of(_ c: RequestCollection) -> String? {
        func has(_ s: Scripts) -> Bool { !s.pre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !s.post.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let requests = c.allRequests
        let scripts = (has(c.scripts) ? 1 : 0) + c.allFolders.filter { has($0.scripts) }.count + requests.filter { has($0.scripts) }.count
        let files = requests.filter { r in
            (r.spec.body.mode == .binary && !r.spec.body.binaryPath.isEmpty)
                || (r.spec.body.mode == .formData && r.spec.body.form.contains { $0.enabled && $0.isFile && !$0.value.isEmpty })
        }.count
        // Server certificates not checked (HTTP "verify SSL" off, gRPC "allow self-signed"): anyone on the network could
        // read or change those requests.
        let unchecked = requests.filter { !$0.spec.settings.verifySSL || $0.spec.grpc?.insecure == true }.count
        return note(scripts: scripts, files: files, unchecked: unchecked)
    }

    public static func of(_ e: RequestEnvironment) -> String? {
        note(scripts: e.values.filter { $0.enabled && $0.type.isScript && !$0.value.isEmpty }.count, files: 0)
    }

    static func note(scripts: Int, files: Int, unchecked: Int = 0) -> String? {
        var parts: [String] = []
        if scripts > 0 { parts.append("\(scripts) script\(scripts == 1 ? "" : "s") that run on Send and can read your variables") }
        if files > 0 { parts.append("\(files) request\(files == 1 ? "" : "s") that upload local files") }
        if unchecked > 0 { parts.append("\(unchecked) request\(unchecked == 1 ? "" : "s") that don't check the server's certificate") }
        return parts.isEmpty ? nil : "Has " + parts.joined(separator: " and ") + ". Review them if the file is not yours."
    }
}
