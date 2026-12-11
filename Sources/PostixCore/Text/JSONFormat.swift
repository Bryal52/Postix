import Foundation

public enum JSONFormat {
    /// Re-indents JSON without reordering keys (as Postman's Beautify); {{variables}} stay intact.
    /// Works on UTF-8 bytes: JSON's structure is all ASCII, so multi-byte text inside strings is copied as is.
    public static func pretty(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{") || t.hasPrefix("[") else { return s }
        let b = Array(t.utf8)
        let n = b.count
        let quote: UInt8 = 0x22, backslash: UInt8 = 0x5C, openBrace: UInt8 = 0x7B, closeBrace: UInt8 = 0x7D
        let openBracket: UInt8 = 0x5B, closeBracket: UInt8 = 0x5D, comma: UInt8 = 0x2C, colon: UInt8 = 0x3A
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }

        var out: [UInt8] = []
        out.reserveCapacity(n + n / 2)
        var depth = 0
        var i = 0
        func newline() {
            out.append(0x0A)
            if depth > 0 { for _ in 0..<depth { out.append(0x20); out.append(0x20) } }
        }
        while i < n {
            let c = b[i]
            switch c {
            case quote:
                var j = i + 1
                while j < n, b[j] != quote { j += b[j] == backslash ? 2 : 1 }
                out.append(contentsOf: b[i...min(j, n - 1)])
                i = j + 1
                continue
            case openBrace where i + 1 < n && b[i + 1] == openBrace:
                var j = i
                while j + 1 < n, !(b[j] == closeBrace && b[j + 1] == closeBrace) { j += 1 }
                out.append(contentsOf: b[i...min(j + 1, n - 1)])
                i = j + 2
                continue
            case openBrace, openBracket:
                var j = i + 1
                while j < n, isSpace(b[j]) { j += 1 }
                if j < n, b[j] == (c == openBrace ? closeBrace : closeBracket) { out.append(c); out.append(b[j]); i = j + 1; continue }
                out.append(c); depth += 1; newline()
            case closeBrace, closeBracket:
                depth -= 1; newline(); out.append(c)
            case comma:
                out.append(c); newline()
            case colon:
                out.append(colon); out.append(0x20)
            default:
                if !isSpace(c) { out.append(c) }
            }
            i += 1
        }
        return depth == 0 ? String(decoding: out, as: UTF8.self) : s
    }
}
