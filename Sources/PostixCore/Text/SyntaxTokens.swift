import Foundation

/// Languages the tokenizer knows.
public enum CodeLanguage: Sendable { case plain, json, javascript, shell, markup }

/// Syntax tokens for highlighting, independent of any UI: a UI maps each kind to its own colour.
public enum Syntax {
    public enum Kind: Sendable { case key, string, number, literal, keyword, comment, punct, variable, flag, property, tag }

    // MARK: Tokens

    public static func tokens(_ text: String, _ lang: CodeLanguage) -> [(NSRange, Kind)] {
        let ns = text as NSString
        guard ns.length < 400_000 else { return [] }
        var out: [(NSRange, Kind)] = []
        switch lang {
        case .plain: break
        case .json: out = json(ns)
        case .javascript: out = regexTokens(text, jsPattern, jsKinds)
        case .shell: out = regexTokens(text, shellPattern, shellKinds)
        case .markup: out = regexTokens(text, markupPattern, markupKinds)
        }
        // {{variables}} on top of everything, as Postman highlights them.
        for m in variable.matches(in: text, range: NSRange(location: 0, length: ns.length)) { out.append((m.range, .variable)) }
        return out
    }

    private static let variable = try! NSRegularExpression(pattern: #"\{\{[^{}\n]+\}\}"#)

    private static let jsPattern = try! NSRegularExpression(pattern: [
        #"(//[^\n]*|/\*[\s\S]*?\*/)"#,                                   // 1 comment
        #"("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)"#,  // 2 string
        #"\b(\d+(?:\.\d+)?)\b"#,                                         // 3 number
        #"\b(const|let|var|function|return|if|else|for|while|do|async|await|new|typeof|instanceof|try|catch|finally|throw|of|in|switch|case|break|continue|delete)\b"#, // 4 keyword
        #"\b(true|false|null|undefined|this|NaN)\b"#,                    // 5 literal
        #"\b(pm|console|postman|CryptoJS|require|JSON|Math|tests|responseBody)\b"#, // 6 globals
        #"\.([A-Za-z_]\w*)(?=\s*\()"#,                                   // 7 method call
    ].joined(separator: "|"))
    private static let jsKinds: [Int: Kind] = [1: .comment, 2: .string, 3: .number, 4: .keyword, 5: .literal, 6: .key, 7: .property]

    private static let shellPattern = try! NSRegularExpression(pattern: [
        #"(#[^\n]*)"#,                                                   // 1 comment
        #"('(?:[^'])*'|"(?:\\.|[^"\\])*"|\$'(?:\\.|[^'\\])*')"#,         // 2 string
        #"(?:^|(?<=\s))(--?[A-Za-z][\w.-]*)"#,                           // 3 flag
        #"^\s*(curl)\b"#,                                                // 4 command
    ].joined(separator: "|"), options: [.anchorsMatchLines])
    private static let shellKinds: [Int: Kind] = [1: .comment, 2: .string, 3: .flag, 4: .keyword]

    private static let markupPattern = try! NSRegularExpression(pattern: [
        #"(<!--[\s\S]*?-->)"#,                                           // 1 comment
        #"("[^"]*"|'[^']*')"#,                                           // 2 attribute value
        #"(</?[A-Za-z][\w:.-]*|/?>)"#,                                   // 3 tag
        #"\s([A-Za-z_:][\w:.-]*)(?==)"#,                                 // 4 attribute name
    ].joined(separator: "|"))
    private static let markupKinds: [Int: Kind] = [1: .comment, 2: .string, 3: .tag, 4: .property]

    private static func regexTokens(_ text: String, _ re: NSRegularExpression, _ kinds: [Int: Kind]) -> [(NSRange, Kind)] {
        var out: [(NSRange, Kind)] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
            for g in 1..<m.numberOfRanges where m.range(at: g).location != NSNotFound {
                if let k = kinds[g] { out.append((m.range(at: g), k)) }
                break
            }
        }
        return out
    }

    private static func json(_ ns: NSString) -> [(NSRange, Kind)] {
        var out: [(NSRange, Kind)] = []
        let length = ns.length
        var i = 0
        while i < length {
            let c = ns.character(at: i)
            switch c {
            case 34: // "
                var j = i + 1
                while j < length {
                    let d = ns.character(at: j)
                    if d == 92 { j += 2; continue }
                    if d == 34 || d == 10 { break }
                    j += 1
                }
                let end = min(j + 1, length)
                var k = end
                while k < length, [32, 9, 10, 13].contains(ns.character(at: k)) { k += 1 }
                out.append((NSRange(location: i, length: end - i), k < length && ns.character(at: k) == 58 ? .key : .string))
                i = end
            case 45, 48...57:
                var j = i + 1
                while j < length, let u = UnicodeScalar(ns.character(at: j)), "0123456789.eE+-".unicodeScalars.contains(u) { j += 1 }
                out.append((NSRange(location: i, length: j - i), .number))
                i = j
            case 116, 102, 110: // true false null
                var j = i
                while j < length, let u = UnicodeScalar(ns.character(at: j)), CharacterSet.letters.contains(u) { j += 1 }
                out.append((NSRange(location: i, length: max(j - i, 1)), .literal))
                i = max(j, i + 1)
            case 123, 125, 91, 93, 44, 58:
                out.append((NSRange(location: i, length: 1), .punct))
                i += 1
            default:
                i += 1
            }
        }
        return out
    }

    /// Guess for response bodies.
    public static func detect(_ text: String) -> CodeLanguage {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") || t.hasPrefix("[") { return .json }
        if t.hasPrefix("<") { return .markup }
        return .plain
    }
}
