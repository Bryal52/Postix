import Foundation

/// Paths into JSON like `data.items[0].id` or `["a b"].x`: reading a value, and finding the path of a clicked spot.
public enum JSONPath {
    enum Segment: Equatable { case key(String), index(Int) }

    // MARK: Reading

    /// The value at `path`: strings without quotes, numbers/bools/null as text, objects and arrays as compact JSON.
    public static func value(_ path: String, in json: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed]),
              let segments = parse(path) else { return nil }
        var node: Any = root
        for s in segments {
            switch s {
            case .key(let k):
                guard let o = node as? [String: Any], let v = o[k] else { return nil }
                node = v
            case .index(let i):
                guard let a = node as? [Any], a.indices.contains(i) else { return nil }
                node = a[i]
            }
        }
        return text(node)
    }

    static func text(_ node: Any) -> String {
        switch node {
        case let s as String: return s
        case is NSNull: return "null"
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        default:
            let d = try? JSONSerialization.data(withJSONObject: node, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
            return d.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// `a.b[0]["c d"]` → segments; nil when the path is malformed.
    static func parse(_ path: String) -> [Segment]? {
        var out: [Segment] = []
        let c = Array(path)
        var i = 0
        var name = ""
        func flush() { if !name.isEmpty { out.append(.key(name)); name = "" } }
        while i < c.count {
            switch c[i] {
            case ".":
                flush(); i += 1
            case "[":
                flush()
                guard let close = c[(i + 1)...].firstIndex(of: "]") else { return nil }
                let inner = String(c[(i + 1)..<close])
                if inner.hasPrefix("\""), inner.hasSuffix("\""), inner.count >= 2 {
                    out.append(.key(String(inner.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")))
                } else if let n = Int(inner) {
                    out.append(.index(n))
                } else { return nil }
                i = close + 1
            default:
                name.append(c[i]); i += 1
            }
        }
        flush()
        return out
    }

    static func format(_ segments: [Segment]) -> String {
        var s = ""
        for seg in segments {
            switch seg {
            case .index(let i): s += "[\(i)]"
            case .key(let k):
                if k.range(of: #"^[A-Za-z_$][A-Za-z0-9_$]*$"#, options: .regularExpression) != nil {
                    s += s.isEmpty ? k : "." + k
                } else {
                    s += "[\"" + k.replacingOccurrences(of: "\"", with: "\\\"") + "\"]"
                }
            }
        }
        return s
    }

    // MARK: Clicking

    /// The path and value under a UTF-16 offset of a JSON text (a click in the response). A click on a key
    /// gives that key's value. Brackets, commas and whitespace give nil.
    public static func path(at offset: Int, in text: String) -> (path: String, value: String)? {
        let u = Array(text.utf16)
        var spots: [(range: Range<Int>, path: [Segment])] = []
        var i = 0
        var failed = false

        func ws() { while i < u.count, [32, 9, 10, 13].contains(u[i]) { i += 1 } }
        func string() -> String? {
            guard i < u.count, u[i] == 34 else { return nil }
            let start = i + 1
            i += 1
            while i < u.count, u[i] != 34 { if u[i] == 92 { i += 1 }; i += 1 }
            guard i < u.count else { failed = true; return nil }
            let raw = String(utf16CodeUnits: Array(u[start..<i]), count: i - start)
            i += 1
            return (try? JSONSerialization.jsonObject(with: Data(("\"" + raw + "\"").utf8), options: .fragmentsAllowed)) as? String ?? raw
        }
        func value(_ path: [Segment]) {
            ws()
            guard i < u.count, !failed else { failed = true; return }
            switch u[i] {
            case 123: // {
                i += 1; ws()
                if i < u.count, u[i] == 125 { i += 1; return }
                while i < u.count, !failed {
                    ws()
                    let keyStart = i
                    guard let key = string() else { failed = true; return }
                    spots.append((keyStart..<i, path + [.key(key)]))
                    ws()
                    guard i < u.count, u[i] == 58 else { failed = true; return }
                    i += 1
                    value(path + [.key(key)])
                    ws()
                    if i < u.count, u[i] == 44 { i += 1; continue }
                    if i < u.count, u[i] == 125 { i += 1; return }
                    failed = true; return
                }
            case 91: // [
                i += 1; ws()
                if i < u.count, u[i] == 93 { i += 1; return }
                var n = 0
                while i < u.count, !failed {
                    value(path + [.index(n)])
                    n += 1
                    ws()
                    if i < u.count, u[i] == 44 { i += 1; continue }
                    if i < u.count, u[i] == 93 { i += 1; return }
                    failed = true; return
                }
            case 34:
                let start = i
                _ = string()
                spots.append((start..<i, path))
            default: // number, true, false, null
                let start = i
                while i < u.count, ![44, 125, 93, 32, 9, 10, 13].contains(u[i]) { i += 1 }
                guard i > start else { failed = true; return }
                spots.append((start..<i, path))
            }
        }
        value([])
        guard let hit = spots.filter({ $0.range.contains(offset) }).last, !hit.path.isEmpty else { return nil }
        let p = format(hit.path)
        guard let v = JSONPath.value(p, in: Data(text.utf8)) else { return nil }
        return (p, v)
    }
}
