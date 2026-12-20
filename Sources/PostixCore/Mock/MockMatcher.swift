import Foundation

/// Picks the saved example that answers a request to the mock server.
///
/// Rules (as Postman's mock server):
/// - method and path must match; the host and anything like `{{baseUrl}}` in front are ignored;
/// - a path segment that is `{{var}}` or `:param` matches any value;
/// - when several examples fit, the one with more literal segments wins, then the one whose query matches best;
/// - header `x-mock-response-name` picks an example by name;
/// - no match: 404 with the list of routes.
public struct MockMatcher: Sendable {
    public struct Route: Sendable, Equatable {
        public var requestName: String
        public var example: ResponseExample
        public var method: String
        /// Path segments; nil = matches any segment.
        public var segments: [String?]
        public var query: [(String, String?)]
        public var pathText: String

        public static func == (a: Route, b: Route) -> Bool { a.example == b.example && a.requestName == b.requestName }
    }

    public struct Reply: Sendable, Equatable {
        public var status: Int
        public var headers: [Header]
        public var body: Data
        /// The example used, nil for "no match".
        public var exampleName: String?
    }

    public let routes: [Route]

    public init(collection: RequestCollection) {
        routes = collection.allExamples.map { r, e in
            let url = e.request.url.isEmpty ? r.spec.url : e.request.url
            let (segs, query) = Self.template(url)
            return Route(requestName: r.name, example: e, method: (e.request.method.isEmpty ? r.spec.method : e.request.method).uppercased(),
                         segments: segs, query: query,
                         pathText: "/" + segs.enumerated().map { i, s in s ?? Self.rawSegments(url)[safe: i] ?? "*" }.joined(separator: "/"))
        }
    }

    // MARK: Matching

    public func match(method: String, target: String, headers: [Header]) -> Reply {
        let (path, query) = Self.split(target)
        let segs = path.split(separator: "/", omittingEmptySubsequences: true).map { Self.decode(String($0)) }
        let m = method.uppercased()
        let fits = routes.filter { r in
            (r.method == m || (m == "HEAD" && r.method == "GET")) && r.segments.count == segs.count &&
                zip(r.segments, segs).allSatisfy { t, s in t == nil || t == s }
        }
        if let wanted = headers.first(where: { $0.name.caseInsensitiveCompare("x-mock-response-name") == .orderedSame })?.value
            .trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            let named = fits.first { $0.example.name.caseInsensitiveCompare(wanted) == .orderedSame }
                ?? routes.first { $0.example.name.caseInsensitiveCompare(wanted) == .orderedSame }
            if let named { return reply(named, head: m == "HEAD") }
        }
        let best = fits.enumerated().max { a, b in
            let sa = score(a.element, query), sb = score(b.element, query)
            return sa != sb ? sa < sb : a.offset > b.offset   // ties: the first one
        }
        if let best { return reply(best.element, head: m == "HEAD") }
        return notFound(method: m, path: "/" + segs.joined(separator: "/"))
    }

    private func score(_ r: Route, _ query: [String: String]) -> (Int, Int, Int) {
        let literal = r.segments.filter { $0 != nil }.count
        var hits = 0, misses = 0
        for (k, v) in r.query {
            if let got = query[k] {
                if v == nil || v == got { hits += 1 } else { misses += 1 }
            } else { misses += 1 }
        }
        return (literal, hits, -misses)
    }

    private func reply(_ r: Route, head: Bool) -> Reply {
        let skip: Set<String> = ["content-length", "transfer-encoding", "connection", "content-encoding", "keep-alive"]
        let body = r.example.bodyData
        var hs = r.example.headers.filter { !skip.contains($0.name.lowercased()) }
        hs.append(Header("Content-Length", "\(body.count)"))
        return Reply(status: r.example.status, headers: hs, body: head ? Data() : body, exampleName: r.example.name)
    }

    private func notFound(method: String, path: String) -> Reply {
        let list = routes.map { "\($0.method) \($0.pathText) → \($0.example.status) (\($0.example.name))" }
        let obj: [String: Any] = [
            "error": "No example matches \(method) \(path)",
            "hint": list.isEmpty
                ? "This collection has no saved examples. Send a request, then use “Save as Example” on its response."
                : "Add an example for this route, or call one of the routes below. Header x-mock-response-name picks an example by name.",
            "routes": list,
        ]
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return Reply(status: 404, headers: [Header("Content-Type", "application/json; charset=utf-8"), Header("Content-Length", "\(body.count)")],
                     body: body, exampleName: nil)
    }

    // MARK: Parsing saved URLs

    /// Path segments of a saved URL with the host part removed; variables become wildcards.
    static func template(_ url: String) -> ([String?], [(String, String?)]) {
        let raw = rawSegments(url)
        let segs: [String?] = raw.map { s in
            (s.hasPrefix(":") || s.contains("{{")) ? nil : decode(s)
        }
        let q = url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? url
        var query: [(String, String?)] = []
        if let i = q.firstIndex(of: "?") {
            for pair in q[q.index(after: i)...].split(separator: "&") where !pair.isEmpty {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let k = decode(String(kv[0]))
                let v = kv.count > 1 ? String(kv[1]) : ""
                query.append((k, v.contains("{{") ? nil : decode(v)))
            }
        }
        return (segs, query)
    }

    static func rawSegments(_ url: String) -> [String] {
        var s = url.trimmingCharacters(in: .whitespaces)
        if let i = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<i]) }
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]); s = s.firstIndex(of: "/").map { String(s[$0...]) } ?? "" }
        else if !s.hasPrefix("/") { s = s.firstIndex(of: "/").map { String(s[$0...]) } ?? "" }   // host or {{baseUrl}} in front
        return s.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func split(_ target: String) -> (String, [String: String]) {
        var t = target
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]); t = t.firstIndex(of: "/").map { String(t[$0...]) } ?? "/" }
        let parts = t.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var q: [String: String] = [:]
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                q[decode(String(kv[0]))] = kv.count > 1 ? decode(String(kv[1])) : ""
            }
        }
        return (String(parts[0]), q)
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
