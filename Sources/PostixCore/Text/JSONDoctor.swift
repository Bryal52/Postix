import Foundation

/// A problem in a JSON body: where it is and what is wrong.
public struct JSONIssue: Error, Equatable, Sendable {
    /// UTF-16 offset of the character to point at.
    public let offset: Int
    /// 1-based line.
    public let line: Int
    public let message: String
}

/// Checks JSON bodies and repairs common mistakes (brackets, commas, quotes, comments).
/// Postman variables are allowed: {{var}} as a value, or inside strings.
public enum JSONDoctor {
    /// nil when the text is valid JSON (or empty).
    public static func check(_ text: String) -> JSONIssue? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let r = text.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{201C}\u{201D}\u{2018}\u{2019}")) {
            let offset = text.utf16.distance(from: text.utf16.startIndex, to: r.lowerBound.samePosition(in: text.utf16) ?? text.utf16.startIndex)
            let line = text[..<r.lowerBound].filter { $0 == "\n" }.count + 1
            return JSONIssue(offset: offset, line: line, message: "Smart quotes instead of plain ones")
        }
        let d = Doctor(text, strict: true)
        do { _ = try d.document(); return nil } catch let issue as JSONIssue { return issue } catch { return nil }
    }

    /// The repaired JSON, formatted, and what was changed; nil when there is nothing JSON-like to repair.
    public static func fix(_ text: String) -> (text: String, changes: [String])? {
        let d = Doctor(text, strict: false)
        guard let root = try? d.document() else { return nil }
        return (serialize(root, indent: 0), d.changes)
    }

    // MARK: - Tree

    indirect enum Node {
        case object([(key: String, value: Node)])
        case array([Node])
        case raw(String)
    }

    static func serialize(_ n: Node, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let inner = String(repeating: "  ", count: indent + 1)
        switch n {
        case .raw(let s): return s
        case .array(let items):
            if items.isEmpty { return "[]" }
            return "[\n" + items.map { inner + serialize($0, indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "]"
        case .object(let items):
            if items.isEmpty { return "{}" }
            return "{\n" + items.map { inner + $0.key + ": " + serialize($0.value, indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "}"
        }
    }

    // MARK: - Parser (strict: first problem throws; tolerant: problems are repaired and listed)

    final class Doctor {
        let u: [UInt16]
        let ns: NSString
        let strict: Bool
        var p = 0
        var changes: [String] = []
        /// Brackets currently open (123 = {, 91 = [).
        var open: [UInt16] = []

        init(_ text: String, strict: Bool) {
            var t = text
            let smart = ["\u{201C}": "\"", "\u{201D}": "\"", "\u{2018}": "'", "\u{2019}": "'"]
            if smart.keys.contains(where: { t.contains($0) }) {
                if !strict { for (k, v) in smart { t = t.replacingOccurrences(of: k, with: v) } }
            }
            ns = t as NSString
            u = Array(t.utf16)
            self.strict = strict
            if !strict, t != text { changes.append("Smart quotes replaced with plain ones") }
        }

        func line(_ at: Int) -> Int {
            var n = 1
            for i in 0..<min(at, u.count) where u[i] == 10 { n += 1 }
            return n
        }

        /// A problem: in strict mode stop here; otherwise remember the repair.
        func note(_ problem: String, _ repair: String, at: Int) throws {
            if strict { throw JSONIssue(offset: min(at, max(u.count - 1, 0)), line: line(at), message: problem) }
            changes.append("Line \(line(at)): \(repair)")
        }

        var atEnd: Bool { p >= u.count }
        var c: UInt16 { u[p] }
        func peek(_ k: Int = 1) -> UInt16? { p + k < u.count ? u[p + k] : nil }
        func text(_ a: Int, _ b: Int) -> String { ns.substring(with: NSRange(location: a, length: b - a)) }

        static func isIdent(_ c: UInt16) -> Bool {
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36 || c > 127
        }

        func skip() throws {
            while !atEnd {
                switch c {
                case 32, 9, 10, 13: p += 1
                case 47 where peek() == 47:
                    try note("Comments are not allowed in JSON", "removed a comment", at: p)
                    while !atEnd, c != 10 { p += 1 }
                case 47 where peek() == 42:
                    try note("Comments are not allowed in JSON", "removed a comment", at: p)
                    p += 2
                    while !atEnd, !(c == 42 && peek() == 47) { p += 1 }
                    p = min(p + 2, u.count)
                default: return
                }
            }
        }

        func document() throws -> Node {
            try skip()
            guard !atEnd, let root = try value() else {
                throw JSONIssue(offset: p, line: line(p), message: "No JSON value")
            }
            try skip()
            if !atEnd {
                let onlyClosers = u[p...].allSatisfy { [125, 93, 32, 9, 10, 13].contains($0) }
                try note(onlyClosers ? "Extra closing bracket \(Character(Unicode.Scalar(c)!))" : "Extra text after JSON",
                         onlyClosers ? "removed extra closing brackets at the end" : "removed extra text at the end", at: p)
                p = u.count
            }
            return root
        }

        func value() throws -> Node? {
            try skip()
            guard !atEnd else { return nil }
            switch c {
            case 123 where peek() == 123: return .raw(variable())
            case 123: return try object()
            case 91: return try array()
            case 34, 39: return .raw(try string())
            case 45, 48...57:
                let a = p
                p += 1
                while !atEnd, (c >= 48 && c <= 57) || [46, 101, 69, 43, 45].contains(c) { p += 1 }
                let number = text(a, p)
                if number.range(of: #"^-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?$"#, options: .regularExpression) == nil {
                    try note("Invalid number \(number)", "put invalid number \(number) in quotes", at: a)
                    return .raw(Self.quote(number))
                }
                return .raw(number)
            default:
                guard Self.isIdent(c) else { return nil }
                let a = p
                while !atEnd, Self.isIdent(c) { p += 1 }
                let word = text(a, p)
                if ["true", "false", "null"].contains(word) { return .raw(word) }
                try note("Value \(word) must be in quotes", "put value \(word) in quotes", at: a)
                return .raw(Self.quote(word))
            }
        }

        /// {{name}} stays as written.
        func variable() -> String {
            let a = p
            while !atEnd, !(c == 125 && peek() == 125) { p += 1 }
            p = min(p + 2, u.count)
            return text(a, p)
        }

        func string() throws -> String {
            let q = c
            let a = p
            if q == 39 { try note("JSON strings need double quotes", "replaced single quotes with double quotes", at: p) }
            p += 1
            var body = ""
            var start = p
            while !atEnd, c != q, c != 10 {
                if c == 92 { p = min(p + 2, u.count); continue }
                p += 1
            }
            body = text(start, min(p, u.count))
            if atEnd || c == 10 {
                try note("Unclosed quote", "closed the quote", at: a)
            } else {
                p += 1
            }
            start = 0
            if q == 39 {
                body = body.replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\"", with: "\\\"")
            }
            return "\"" + body + "\""
        }

        static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

        /// A closer that belongs to an outer bracket: this one is missing its own closer.
        func closesOuter(_ closer: UInt16) -> Bool {
            let opener: UInt16 = closer == 125 ? 123 : 91
            return open.dropLast().contains(opener)
        }

        func object() throws -> Node {
            let start = p
            p += 1
            open.append(123)
            defer { open.removeLast() }
            var items: [(key: String, value: Node)] = []
            while true {
                try skip()
                if atEnd { try note("Unclosed {", "added } at the end", at: start); break }
                if c == 125 { p += 1; break }
                if c == 93 {
                    if closesOuter(93) { try note("Unclosed {", "added }", at: start); break }
                    try note("Expected } but found ]", "replaced ] with }", at: p); p += 1; break
                }
                if c == 44 { try note("Extra comma", "removed an extra comma", at: p); p += 1; continue }
                // Key
                var key: String
                let keyAt = p
                if c == 34 || c == 39 { key = try string() }
                else if c == 123, peek() == 123 { key = variable() }
                else if Self.isIdent(c) {
                    while !atEnd, Self.isIdent(c) { p += 1 }
                    let word = text(keyAt, p)
                    try note("Key \(word) must be in double quotes", "put key \(word) in quotes", at: keyAt)
                    key = Self.quote(word)
                } else {
                    try note("Unexpected character \(Character(Unicode.Scalar(c) ?? " "))", "removed extra character \(Character(Unicode.Scalar(c) ?? " "))", at: p)
                    p += 1
                    continue
                }
                try skip()
                if !atEnd, c == 58 { p += 1 } else { try note("No colon after key \(key)", "added a colon after \(key)", at: p) }
                var val = try value()
                if val == nil { try note("No value for key \(key)", "added null for \(key)", at: p); val = .raw("null") }
                items.append((key, val!))
                try skip()
                if atEnd { continue }
                if c == 44 {
                    let comma = p
                    p += 1
                    try skip()
                    if !atEnd, c == 125 { try note("Extra comma before }", "removed the comma before }", at: comma) }
                } else if c != 125 && c != 93 {
                    try note("Missing comma", "added a comma", at: p)
                }
            }
            return .object(items)
        }

        func array() throws -> Node {
            let start = p
            p += 1
            open.append(91)
            defer { open.removeLast() }
            var items: [Node] = []
            while true {
                try skip()
                if atEnd { try note("Unclosed [", "added ] at the end", at: start); break }
                if c == 93 { p += 1; break }
                if c == 125 {
                    if closesOuter(125) { try note("Unclosed [", "added ]", at: start); break }
                    try note("Expected ] but found }", "replaced } with ]", at: p); p += 1; break
                }
                if c == 44 { try note("Extra comma", "removed an extra comma", at: p); p += 1; continue }
                guard let v = try value() else {
                    try note("Unexpected character \(Character(Unicode.Scalar(c) ?? " "))", "removed an extra character", at: p)
                    p += 1
                    continue
                }
                items.append(v)
                try skip()
                if atEnd { continue }
                if c == 44 {
                    let comma = p
                    p += 1
                    try skip()
                    if !atEnd, c == 93 { try note("Extra comma before ]", "removed the comma before ]", at: comma) }
                } else if c != 93 && c != 125 {
                    try note("Missing comma", "added a comma", at: p)
                }
            }
            return .array(items)
        }
    }
}
