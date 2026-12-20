import Foundation

/// Pretty XML: one element per line, indented; short text stays on its element's line. Nothing is reordered or re-escaped.
public enum XMLFormat {
    enum Token: Equatable { case open(String, String), close(String), empty(String), text(String), other(String) }

    /// XML rather than HTML (HTML has void tags like <br> that would never close).
    public static func looksLikeXML(_ s: String) -> Bool {
        let t = s.drop { $0.isWhitespace || $0 == "\u{FEFF}" }.prefix(200).lowercased()
        guard t.hasPrefix("<") else { return false }
        if t.hasPrefix("<!doctype html") || t.hasPrefix("<html") { return false }
        return true
    }

    static func tokens(_ s: String) -> [Token]? {
        var out: [Token] = []
        let c = Array(s.unicodeScalars)
        var i = 0
        func starts(_ p: String, at j: Int) -> Bool {
            let ps = Array(p.unicodeScalars)
            guard j + ps.count <= c.count else { return false }
            for k in 0..<ps.count where c[j + k] != ps[k] { return false }
            return true
        }
        func find(_ p: String, from j: Int) -> Int? {
            var k = j
            while k < c.count { if starts(p, at: k) { return k }; k += 1 }
            return nil
        }
        func str(_ a: Int, _ b: Int) -> String { var u = String.UnicodeScalarView(); u.append(contentsOf: c[a..<b]); return String(u) }
        while i < c.count {
            if c[i] == "<" {
                for (open, close) in [("<!--", "-->"), ("<![CDATA[", "]]>"), ("<?", "?>")] where starts(open, at: i) {
                    guard let e = find(close, from: i + open.count) else { return nil }
                    let end = e + close.count
                    out.append(open == "<![CDATA[" ? .text(str(i, end)) : .other(str(i, end))); i = end
                    break
                }
                if i < c.count, c[i] == "<", !starts("<!--", at: i), !starts("<![CDATA[", at: i), !starts("<?", at: i) {
                    // A tag: up to the '>' outside quotes.
                    var j = i + 1; var quote: Unicode.Scalar?
                    while j < c.count {
                        if let q = quote { if c[j] == q { quote = nil } }
                        else if c[j] == "\"" || c[j] == "'" { quote = c[j] }
                        else if c[j] == ">" { break }
                        j += 1
                    }
                    guard j < c.count else { return nil }
                    let tag = str(i, j + 1)
                    if tag.hasPrefix("<!") { out.append(.other(tag)) }
                    else if tag.hasPrefix("</") {
                        out.append(.close(String(tag.dropFirst(2).dropLast()).trimmingCharacters(in: .whitespaces)))
                    } else {
                        let name = String(tag.dropFirst().prefix { !$0.isWhitespace && $0 != "/" && $0 != ">" })
                        guard !name.isEmpty else { return nil }
                        out.append(tag.hasSuffix("/>") ? .empty(tag) : .open(name, tag))
                    }
                    i = j + 1
                }
            } else {
                let j = (i..<c.count).first { c[$0] == "<" } ?? c.count
                out.append(.text(str(i, j))); i = j
            }
        }
        return out
    }

    /// nil when it isn't well-formed enough to indent safely (then show it as it came).
    public static func pretty(_ s: String, indent: String = "  ") -> String? {
        guard looksLikeXML(s), let ts = tokens(s) else { return nil }
        var lines: [String] = []
        var stack: [String] = []
        var k = 0
        func pad() -> String { String(repeating: indent, count: stack.count) }
        while k < ts.count {
            switch ts[k] {
            case .text(let t):
                let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty { lines.append(pad() + v) }
            case .other(let t), .empty(let t): lines.append(pad() + t)
            case .open(let name, let tag):
                // <a>text</a> and <a></a> stay on one line
                if k + 2 < ts.count, case .text(let t) = ts[k + 1], case .close(let n) = ts[k + 2], n == name {
                    let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !v.contains("\n"), v.count < 200 { lines.append(pad() + tag + v + "</\(n)>"); k += 3; continue }
                }
                if k + 1 < ts.count, case .close(let n) = ts[k + 1], n == name { lines.append(pad() + tag + "</\(n)>"); k += 2; continue }
                lines.append(pad() + tag); stack.append(name)
            case .close(let name):
                guard stack.last == name else { return nil }
                stack.removeLast(); lines.append(pad() + "</\(name)>")
            }
            k += 1
        }
        guard stack.isEmpty, !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }
}
