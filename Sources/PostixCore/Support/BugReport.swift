import Foundation

/// "Report a bug": a prefilled GitHub issue that the person reads and submits themselves.
/// The issue is public, so nothing personal goes in: log lines lose host names, quoted names and the home folder.
public enum BugReport {
    public static let repository = "Bryal52/Postix"
    /// GitHub refuses very long "new issue" links; stay well below its limit.
    public static let maxURLLength = 7_500
    public static let logLines = 200

    public struct Report: Equatable {
        public var title: String
        public var body: String
    }

    /// The text of the issue. `log` is the raw log file text; only its last `logLines` lines are used, cleaned.
    public static func build(description: String, version: String, system: String, log: String, home: String = NSHomeDirectory()) -> Report {
        let what = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = what.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let title = firstLine.isEmpty ? "Bug report" : String(firstLine.prefix(80))
        let lines = log.split(separator: "\n", omittingEmptySubsequences: true).suffix(logLines).map { clean(String($0), home: home) }
        var body = "### What happened\n\n\(what.isEmpty ? "_(describe what you did and what went wrong)_" : what)\n\n"
        body += "### Environment\n\n- Postix \(version)\n- \(system)\n"
        if !lines.isEmpty {
            body += "\n### Log (last \(lines.count) lines, host names and names hidden)\n\n```\n" + lines.joined(separator: "\n") + "\n```\n"
        }
        return Report(title: title, body: body)
    }

    /// Hides what could identify the person or their company in one log line.
    public static func clean(_ line: String, home: String = NSHomeDirectory()) -> String {
        var s = line
        if !home.isEmpty, home != "/" { s = s.replacingOccurrences(of: home, with: "~") }
        s = s.replacingOccurrences(of: #"/Users/[^/\s"]+"#, with: "/Users/‹user›", options: .regularExpression)
        // Any URL keeps its scheme and path, not its host or query
        s = s.replacingOccurrences(of: #"([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\s"?#]+"#, with: "$1‹host›", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\?[^\s"]*"#, with: "?‹query›", options: .regularExpression)
        // Names of collections, requests, environments and flows are written in quotes
        s = s.replacingOccurrences(of: #""[^"\n]*""#, with: "\"‹name›\"", options: .regularExpression)
        s = s.replacingOccurrences(of: #"environment: (?!none\b|No Environment\b)[^,)\n]+"#, with: "environment: ‹name›", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, with: "‹email›", options: .regularExpression)
        return s
    }

    /// The "new issue" link. When it would be too long, the oldest log lines are dropped first.
    public static func issueURL(_ r: Report, repository: String = repository) -> URL {
        func make(_ body: String) -> URL {
            var c = URLComponents(string: "https://github.com/\(repository)/issues/new")!
            c.queryItems = [URLQueryItem(name: "title", value: r.title), URLQueryItem(name: "body", value: body), URLQueryItem(name: "labels", value: "bug")]
            // URLComponents leaves "+" and "&"-safe characters alone; encode them so GitHub reads them literally
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return c.url!
        }
        var body = r.body
        var url = make(body)
        while url.absoluteString.count > maxURLLength {
            guard let log = body.range(of: "### Log ("), let start = body.range(of: "```\n", range: log.upperBound..<body.endIndex), let end = body.range(of: "\n```", range: start.upperBound..<body.endIndex) else {
                body = String(body.prefix(max(0, body.count - 500)))
                url = make(body)
                continue
            }
            let logText = body[start.upperBound..<end.lowerBound]
            var lines = logText.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count <= 1 {
                body.removeSubrange(log.lowerBound..<end.upperBound)
                body += "_(log left out: too long for a link)_\n"
            } else {
                lines.removeFirst(max(1, lines.count / 5))
                body.replaceSubrange(logText.startIndex..<logText.endIndex, with: lines.joined(separator: "\n"))
            }
            url = make(body)
        }
        return url
    }

    /// The last part of a log file, without reading a huge file whole.
    public static func readLog(_ url: URL, maxBytes: Int = 256 * 1024) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0)
        let data = (try? h.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if size > UInt64(maxBytes), let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
        return text
    }

    public static var systemDescription: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "Apple silicon"
        #else
        let arch = "Intel"
        #endif
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(arch))"
    }
}
