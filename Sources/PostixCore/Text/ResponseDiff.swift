import Foundation

/// "Was — now" between two responses: status, headers, and the body — field by field for JSON
/// (what was added, removed or changed, with its path), line by line for anything else.
public enum ResponseDiff {
    public enum Kind: String, Equatable, Sendable { case added, removed, changed }

    public struct Change: Equatable, Sendable, Identifiable {
        public var id: String { "\(kind.rawValue):\(path)" }
        /// `$.data.items[2].amount`, or a header name.
        public var path: String
        public var kind: Kind
        public var old: String?
        public var new: String?
    }

    public struct Line: Equatable, Sendable {
        public enum Op: Equatable, Sendable { case same, added, removed }
        public var op: Op
        public var text: String
        /// Line numbers on the left (old) and right (new) side.
        public var oldNumber: Int?
        public var newNumber: Int?
    }

    public struct Result: Equatable, Sendable {
        public var status: (old: Int, new: Int)?
        public var headers: [Change] = []
        /// Field changes when both bodies are JSON; nil otherwise.
        public var fields: [Change]?
        /// Both bodies pretty-printed and compared line by line.
        public var lines: [Line] = []
        /// The line diff was skipped: too large to compare quickly.
        public var linesTooLarge = false
        public var identical: Bool { status == nil && headers.isEmpty && (fields ?? []).isEmpty && !lines.contains { $0.op != .same } && !linesTooLarge }

        public static func == (a: Result, b: Result) -> Bool {
            a.status?.old == b.status?.old && a.status?.new == b.status?.new && a.headers == b.headers
                && a.fields == b.fields && a.lines == b.lines && a.linesTooLarge == b.linesTooLarge
        }
    }

    /// Headers that differ on every call by nature; left out unless `allHeaders`.
    public static let noisyHeaders: Set<String> = ["date", "age", "expires", "x-request-id", "x-amzn-requestid", "x-amz-cf-id",
                                                   "cf-ray", "x-trace-id", "traceparent", "set-cookie", "etag", "last-modified",
                                                   "x-runtime", "server-timing", "content-length", "keep-alive", "connection"]
    public static let maxLines = 20_000

    public static func compare(old: HTTPResponse, new: HTTPResponse, allHeaders: Bool = false) -> Result {
        var r = Result()
        if old.status != new.status { r.status = (old.status, new.status) }
        r.headers = headers(old.headers, new.headers, allHeaders: allHeaders)
        let a = parse(old.body), b = parse(new.body)
        if let a, let b { r.fields = json(a, b) }
        let oldText = text(old.body, parsed: a), newText = text(new.body, parsed: b)
        let ol = oldText.isEmpty ? [] : oldText.components(separatedBy: "\n")
        let nl = newText.isEmpty ? [] : newText.components(separatedBy: "\n")
        if ol.count > maxLines || nl.count > maxLines { r.linesTooLarge = ol != nl } else { r.lines = lines(ol, nl) }
        return r
    }

    // MARK: Headers

    static func headers(_ a: [Header], _ b: [Header], allHeaders: Bool) -> [Change] {
        func map(_ hs: [Header]) -> [String: (name: String, value: String)] {
            var d: [String: (String, String)] = [:]
            for h in hs {
                let k = h.name.lowercased()
                if !allHeaders && noisyHeaders.contains(k) { continue }
                d[k] = d[k].map { ($0.0, $0.1 + ", " + h.value) } ?? (h.name, h.value)
            }
            return d
        }
        let x = map(a), y = map(b)
        var out: [Change] = []
        for k in Set(x.keys).union(y.keys).sorted() {
            switch (x[k], y[k]) {
            case let (o?, n?) where o.value != n.value: out.append(Change(path: n.name, kind: .changed, old: o.value, new: n.value))
            case let (o?, nil): out.append(Change(path: o.name, kind: .removed, old: o.value, new: nil))
            case let (nil, n?): out.append(Change(path: n.name, kind: .added, old: nil, new: n.value))
            default: break
            }
        }
        return out
    }

    // MARK: JSON

    static func parse(_ d: Data) -> Any? {
        guard !d.isEmpty, let first = d.first(where: { ![0x20, 0x0A, 0x0D, 0x09].contains($0) }), first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
        else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }

    public static func json(_ a: Any, _ b: Any, path: String = "$") -> [Change] {
        switch (a, b) {
        case let (x as [String: Any], y as [String: Any]):
            var out: [Change] = []
            for k in Set(x.keys).union(y.keys).sorted() {
                let p = path + key(k)
                switch (x[k], y[k]) {
                case let (o?, n?): out += json(o, n, path: p)
                case let (o?, nil): out.append(Change(path: p, kind: .removed, old: render(o), new: nil))
                case let (nil, n?): out.append(Change(path: p, kind: .added, old: nil, new: render(n)))
                default: break
                }
            }
            return out
        case let (x as [Any], y as [Any]):
            var out: [Change] = []
            for i in 0..<max(x.count, y.count) {
                let p = "\(path)[\(i)]"
                if i < x.count, i < y.count { out += json(x[i], y[i], path: p) }
                else if i < x.count { out.append(Change(path: p, kind: .removed, old: render(x[i]), new: nil)) }
                else { out.append(Change(path: p, kind: .added, old: nil, new: render(y[i]))) }
            }
            return out
        default:
            let o = render(a), n = render(b)
            return o == n ? [] : [Change(path: path, kind: .changed, old: o, new: n)]
        }
    }

    static func key(_ k: String) -> String {
        let ident = !k.isEmpty && k.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" } && !(k.first!.isNumber)
        return ident ? "." + k : "[" + (render(k)) + "]"
    }

    /// Compact JSON for one value, cut to 300 characters. `true` and `1` stay different.
    static func render(_ v: Any) -> String {
        if v is NSNull { return "null" }
        if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "\(v)" }
        let s = String(decoding: d, as: UTF8.self)
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    // MARK: Lines

    static func text(_ d: Data, parsed: Any?) -> String {
        if let parsed, let p = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) {
            return String(decoding: p, as: UTF8.self)
        }
        let s = String(decoding: d, as: UTF8.self)
        if let x = XMLFormat.pretty(s) { return x }
        return s
    }

    public static func lines(_ a: [String], _ b: [String]) -> [Line] {
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in diff {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var out: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { out.append(Line(op: .removed, text: a[i], oldNumber: i + 1, newNumber: nil)); i += 1 }
            else if j < b.count, inserted.contains(j) { out.append(Line(op: .added, text: b[j], oldNumber: nil, newNumber: j + 1)); j += 1 }
            else if i < a.count, j < b.count { out.append(Line(op: .same, text: b[j], oldNumber: i + 1, newNumber: j + 1)); i += 1; j += 1 }
            else if i < a.count { out.append(Line(op: .removed, text: a[i], oldNumber: i + 1, newNumber: nil)); i += 1 }
            else { out.append(Line(op: .added, text: b[j], oldNumber: nil, newNumber: j + 1)); j += 1 }
        }
        return out
    }
}
