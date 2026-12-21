import Foundation

/// A small YAML reader for API files (OpenAPI, Insomnia): block mappings and sequences, plain and quoted scalars,
/// block scalars (| >), flow collections ([a, b], {a: 1}), comments, anchors and aliases (&a, *a, <<: *a).
/// Gives the same values JSONSerialization does: [String: Any], [Any], String, Int, Double, Bool, NSNull.
public enum YAML {
    public struct ParseError: Error, LocalizedError {
        public let line: Int, message: String
        public var errorDescription: String? { "YAML, line \(line): \(message)" }
    }

    struct Line { let number: Int; let indent: Int; let text: String; let raw: String }

    public static func parse(_ text: String) throws -> Any {
        var p = Parser(text)
        return try p.document()
    }

    struct Parser {
        var lines: [Line] = []
        var i = 0
        var anchors: [String: Any] = [:]
        /// Aliases used so far: a file of nested aliases ("billion laughs") is refused instead of exploding.
        var aliases = 0
        mutating func countAlias() throws {
            aliases += 1
            if aliases > 10_000 { throw fail("too many aliases (*name): more than 10 000") }
        }

        init(_ text: String) {
            let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "  ").components(separatedBy: "\n")
            for (n, raw) in rawLines.enumerated() {
                let indent = raw.prefix { $0 == " " }.count
                lines.append(Line(number: n + 1, indent: indent, text: Self.stripComment(String(raw.dropFirst(indent))), raw: raw))
            }
        }

        static func stripComment(_ s: String) -> String {
            var quote: Character?; var prev: Character = " "
            for (k, ch) in s.enumerated() {
                if let q = quote { if ch == q { quote = nil } }
                else if ch == "\"" || ch == "'" { if prev == " " || prev == ":" || prev == "[" || prev == "{" || prev == "," || k == 0 || prev == "-" { quote = ch } }
                else if ch == "#" && (k == 0 || prev == " ") { return String(s.prefix(k)).trimmingCharacters(in: .whitespaces) }
                prev = ch
            }
            return s.trimmingCharacters(in: .whitespaces)
        }

        func fail(_ m: String) -> ParseError { ParseError(line: i < lines.count ? lines[i].number : lines.count, message: m) }

        mutating func skipBlank() {
            while i < lines.count, lines[i].text.isEmpty || lines[i].text == "---" || lines[i].text.hasPrefix("%") { i += 1 }
        }

        mutating func document() throws -> Any {
            skipBlank()
            guard i < lines.count else { return NSNull() }
            let v = try node(minIndent: 0)
            skipBlank()
            if i < lines.count, lines[i].text != "..." { throw fail("unexpected text: \(lines[i].text.prefix(40))") }
            return v
        }

        static func isSeqItem(_ t: String) -> Bool { t == "-" || t.hasPrefix("- ") }

        /// Where the key's colon is, if this line is "key: …" (quotes and brackets respected).
        static func keyColon(_ t: String) -> String.Index? {
            var quote: Character?; var depth = 0
            var idx = t.startIndex
            if t.hasPrefix("[") || t.hasPrefix("{") { return nil }
            while idx < t.endIndex {
                let ch = t[idx]
                if let q = quote { if ch == q { quote = nil } }
                else if (ch == "\"" || ch == "'") && idx == t.startIndex { quote = ch }
                else if ch == "[" || ch == "{" { depth += 1 } else if ch == "]" || ch == "}" { depth -= 1 }
                else if ch == ":" && depth <= 0 {
                    let next = t.index(after: idx)
                    if next == t.endIndex || t[next] == " " { return idx }
                }
                idx = t.index(after: idx)
            }
            return nil
        }

        mutating func node(minIndent: Int) throws -> Any {
            skipBlank()
            guard i < lines.count, lines[i].indent >= minIndent else { return NSNull() }
            let l = lines[i]
            if Self.isSeqItem(l.text) { return try sequence(indent: l.indent) }
            if Self.keyColon(l.text) != nil { return try mapping(indent: l.indent) }
            i += 1
            return try value(l.text, indent: l.indent - 1, line: l)
        }

        mutating func sequence(indent: Int) throws -> [Any] {
            var out: [Any] = []
            while true {
                skipBlank()
                guard i < lines.count, lines[i].indent == indent, Self.isSeqItem(lines[i].text) else { break }
                let l = lines[i]
                let content = l.text == "-" ? "" : String(l.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if content.isEmpty {
                    i += 1
                    out.append(try node(minIndent: indent + 1))
                } else if Self.isSeqItem(content) || Self.keyColon(content) != nil {
                    // "- key: v" (and the lines under it) or "- - x": the content is a node at its own column.
                    let col = l.indent + (l.text.count - content.count)
                    lines[i] = Line(number: l.number, indent: col, text: content, raw: l.raw)
                    out.append(try node(minIndent: col))
                } else {
                    i += 1
                    out.append(try value(content, indent: indent, line: l))
                }
            }
            return out
        }

        mutating func mapping(indent: Int) throws -> [String: Any] {
            var out: [String: Any] = [:]
            while true {
                skipBlank()
                guard i < lines.count, lines[i].indent == indent, !Self.isSeqItem(lines[i].text), let colon = Self.keyColon(lines[i].text) else { break }
                let l = lines[i]
                let key = Self.unquoteKey(String(l.text[..<colon]).trimmingCharacters(in: .whitespaces))
                var rest = String(l.text[l.text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                i += 1
                var anchor: String?
                if rest.hasPrefix("&") {
                    let name = rest.dropFirst().prefix { !$0.isWhitespace }
                    anchor = String(name); rest = String(rest.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
                }
                if rest.hasPrefix("!") { rest = String(rest.drop { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces) }   // tags: ignored
                var v: Any
                if rest.isEmpty {
                    skipBlank()
                    if i < lines.count, lines[i].indent > indent { v = try node(minIndent: indent + 1) }
                    else if i < lines.count, lines[i].indent == indent, Self.isSeqItem(lines[i].text) { v = try sequence(indent: indent) }
                    else { v = NSNull() }
                } else {
                    v = try value(rest, indent: indent, line: l)
                }
                if let anchor { anchors[anchor] = v }
                if key == "<<" {
                    for m in (v as? [Any] ?? [v]) { for (k, x) in m as? [String: Any] ?? [:] where out[k] == nil { out[k] = x } }
                } else { out[key] = v }
            }
            return out
        }

        static func unquoteKey(_ k: String) -> String {
            if k.count >= 2, (k.hasPrefix("\"") && k.hasSuffix("\"")) { return unescapeDouble(String(k.dropFirst().dropLast())) }
            if k.count >= 2, (k.hasPrefix("'") && k.hasSuffix("'")) { return String(k.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }
            return k
        }

        /// A value written after "key:" or "- ", at `indent` (lines under it belong to it when deeper).
        mutating func value(_ text: String, indent: Int, line: Line) throws -> Any {
            var t = text
            if t.hasPrefix("*") { try countAlias(); return anchors[String(t.dropFirst())] ?? NSNull() }
            var anchor: String?
            if t.hasPrefix("&") {
                let name = t.dropFirst().prefix { !$0.isWhitespace }
                anchor = String(name); t = String(t.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
                if t.isEmpty { let v = try node(minIndent: indent + 1); anchors[anchor!] = v; return v }
            }
            let v: Any
            if t.hasPrefix("|") || t.hasPrefix(">") { v = blockScalar(t, indent: indent) }
            else if t.hasPrefix("[") || t.hasPrefix("{") {
                // A flow collection, maybe over several lines.
                var all = t
                while !Self.balanced(all), i < lines.count { all += " " + lines[i].text; i += 1 }
                var f = Flow(Array(all), anchors: anchors)
                v = try f.parse()
            } else if t.hasPrefix("\"") {
                var all = t
                while !Self.closedDouble(all), i < lines.count { all += lines[i].text.isEmpty ? "\n" : " " + lines[i].text; i += 1 }
                v = Self.unescapeDouble(String(all.dropFirst().dropLast()))
            } else if t.hasPrefix("'") {
                var all = t
                while !Self.closedSingle(all), i < lines.count { all += " " + lines[i].text; i += 1 }
                v = String(all.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            } else {
                // A plain scalar; deeper lines that follow fold into it.
                var all = t
                while i < lines.count, lines[i].indent > indent, !lines[i].text.isEmpty, Self.keyColon(lines[i].text) == nil, !Self.isSeqItem(lines[i].text) {
                    all += " " + lines[i].text; i += 1
                }
                v = Self.scalar(all)
            }
            if let anchor { anchors[anchor] = v }
            return v
        }

        mutating func blockScalar(_ header: String, indent: Int) -> String {
            let folded = header.hasPrefix(">")
            let chomp: Character? = header.contains("-") ? "-" : header.contains("+") ? "+" : nil
            var body: [String] = []
            var blockIndent: Int?
            while i < lines.count {
                let raw = lines[i].raw
                let ind = raw.prefix { $0 == " " }.count
                let isBlank = raw.trimmingCharacters(in: .whitespaces).isEmpty
                if !isBlank && ind <= indent { break }
                if !isBlank && blockIndent == nil { blockIndent = ind }
                body.append(isBlank ? "" : String(raw.dropFirst(min(ind, blockIndent ?? ind))))
                i += 1
            }
            while chomp != "+", body.last == "" { body.removeLast() }
            var s: String
            if folded {
                s = ""
                for (k, ln) in body.enumerated() {
                    if k > 0 { s += (ln.isEmpty || body[k - 1].isEmpty || ln.hasPrefix(" ")) ? "\n" : " " }
                    s += ln
                }
            } else { s = body.joined(separator: "\n") }
            return chomp == "-" ? s : s + "\n"
        }

        static func balanced(_ s: String) -> Bool {
            var depth = 0; var quote: Character?
            for ch in s {
                if let q = quote { if ch == q { quote = nil } }
                else if ch == "\"" || ch == "'" { quote = ch }
                else if ch == "[" || ch == "{" { depth += 1 } else if ch == "]" || ch == "}" { depth -= 1 }
            }
            return depth <= 0
        }
        static func closedDouble(_ s: String) -> Bool {
            guard s.count >= 2, s.hasSuffix("\"") else { return false }
            var backslashes = 0
            for ch in s.dropLast().reversed() { if ch == "\\" { backslashes += 1 } else { break } }
            return backslashes % 2 == 0
        }
        static func closedSingle(_ s: String) -> Bool {
            guard s.count >= 2, s.hasSuffix("'") else { return false }
            let inner = s.dropFirst().dropLast()
            return inner.replacingOccurrences(of: "''", with: "").contains("'") == false
        }

        static func unescapeDouble(_ s: String) -> String {
            var out = ""; var it = s.makeIterator()
            while let ch = it.next() {
                guard ch == "\\", let n = it.next() else { out.append(ch); continue }
                switch n {
                case "n": out += "\n"
                case "t": out += "\t"
                case "r": out += "\r"
                case "0": out += "\0"
                case "\"": out += "\""
                case "\\": out += "\\"
                case "/": out += "/"
                case " ": out += " "
                case "u", "x":
                    var hex = ""
                    for _ in 0..<(n == "u" ? 4 : 2) { if let h = it.next() { hex.append(h) } }
                    if let code = UInt32(hex, radix: 16), let u = Unicode.Scalar(code) { out.unicodeScalars.append(u) }
                default: out.append("\\"); out.append(n)
                }
            }
            return out
        }

        static func scalar(_ s: String) -> Any {
            switch s {
            case "", "~", "null", "Null", "NULL": return NSNull()
            case "true", "True", "TRUE": return true
            case "false", "False", "FALSE": return false
            default: break
            }
            if s.range(of: #"^[-+]?[0-9]+$"#, options: .regularExpression) != nil, let n = Int(s.replacingOccurrences(of: "+", with: "")) { return n }
            if s.range(of: #"^[-+]?([0-9]+\.[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?$"#, options: .regularExpression) != nil, let d = Double(s) { return d }
            return s
        }
    }

    /// [a, "b", {c: 1}] and {a: 1, b: [x, y]}.
    struct Flow {
        let c: [Character]; var i = 0; let anchors: [String: Any]
        init(_ c: [Character], anchors: [String: Any]) { self.c = c; self.anchors = anchors }
        var aliases = 0
        mutating func countAlias() throws {
            aliases += 1
            if aliases > 10_000 { throw ParseError(line: 0, message: "too many aliases (*name): more than 10 000") }
        }
        mutating func ws() { while i < c.count, c[i] == " " || c[i] == "\n" { i += 1 } }
        mutating func parse() throws -> Any { ws(); return try item() }
        mutating func item() throws -> Any {
            ws()
            guard i < c.count else { return NSNull() }
            if c[i] == "[" {
                i += 1; var a: [Any] = []
                while true {
                    ws(); if i < c.count, c[i] == "]" { i += 1; break }
                    a.append(try item()); ws()
                    if i < c.count, c[i] == "," { i += 1; continue }
                    if i < c.count, c[i] == "]" { i += 1; break }
                    throw ParseError(line: 0, message: "a flow list is not closed")
                }
                return a
            }
            if c[i] == "{" {
                i += 1; var o: [String: Any] = [:]
                while true {
                    ws(); if i < c.count, c[i] == "}" { i += 1; break }
                    let k = try item(); ws()
                    var v: Any = NSNull()
                    if i < c.count, c[i] == ":" { i += 1; v = try item(); ws() }
                    o["\(k)"] = v
                    if i < c.count, c[i] == "," { i += 1; continue }
                    if i < c.count, c[i] == "}" { i += 1; break }
                    throw ParseError(line: 0, message: "a flow map is not closed")
                }
                return o
            }
            if c[i] == "\"" || c[i] == "'" {
                let q = c[i]; i += 1; var s = ""
                while i < c.count {
                    if q == "'" && c[i] == "'" && i + 1 < c.count && c[i + 1] == "'" { s.append("'"); i += 2; continue }
                    if q == "\"" && c[i] == "\\" && i + 1 < c.count { s.append(c[i]); s.append(c[i + 1]); i += 2; continue }
                    if c[i] == q { i += 1; break }
                    s.append(c[i]); i += 1
                }
                return q == "\"" ? Parser.unescapeDouble(s) : s
            }
            var s = ""
            while i < c.count, !",]}".contains(c[i]), !(c[i] == ":" && (i + 1 >= c.count || c[i + 1] == " ")) { s.append(c[i]); i += 1 }
            s = s.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("*") { try countAlias(); return anchors[String(s.dropFirst())] ?? NSNull() }
            return Parser.scalar(s)
        }
    }
}
