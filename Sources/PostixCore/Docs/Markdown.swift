import Foundation

/// A small, safe Markdown → HTML renderer for descriptions in the documentation.
/// Everything is HTML-escaped first; raw HTML in the text is shown as text, never run.
/// Covers what descriptions use: headings, paragraphs, lists, block quotes, code (fenced and inline),
/// tables, rules, links (http, https, mailto and #anchors only), bold, italic and strikethrough.
public enum Markdown {
    public static func html(_ source: String) -> String {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.enumerated().map { n, l -> String in
                let hardBreak = l.hasSuffix("  ") && n < paragraph.count - 1
                return inline(l.trimmingCharacters(in: .whitespaces)) + (hardBreak ? "<br>" : "")
            }.joined(separator: "\n")
            out.append("<p>\(text)</p>")
            paragraph = []
        }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            // Fenced code
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flushParagraph()
                let fence = String(t.prefix(3))
                let lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces).filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "+" }
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                i += 1
                let cls = lang.isEmpty ? "" : " class=\"language-\(lang)\""
                out.append("<pre><code\(cls)>\(escape(code.joined(separator: "\n")))</code></pre>")
                continue
            }
            if t.isEmpty { flushParagraph(); i += 1; continue }

            // Heading
            if let h = heading(t) {
                flushParagraph()
                out.append("<h\(h.level)>\(inline(h.text))</h\(h.level)>")
                i += 1; continue
            }
            // Rule
            if isRule(t) { flushParagraph(); out.append("<hr>"); i += 1; continue }

            // Table: a header row followed by a |---|---| row
            if t.hasPrefix("|") || (t.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1])),
               i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let head = cells(t)
                let aligns = cells(lines[i + 1]).map { c -> String in
                    let l = c.hasPrefix(":"), r = c.hasSuffix(":")
                    return l && r ? " style=\"text-align:center\"" : r ? " style=\"text-align:right\"" : ""
                }
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(cells(lines[i])); i += 1
                }
                func align(_ n: Int) -> String { n < aligns.count ? aligns[n] : "" }
                var h = "<table><thead><tr>"
                for (n, c) in head.enumerated() { h += "<th\(align(n))>\(inline(c))</th>" }
                h += "</tr></thead><tbody>"
                for r in rows {
                    h += "<tr>"
                    for n in 0..<head.count { h += "<td\(align(n))>\(inline(n < r.count ? r[n] : ""))</td>" }
                    h += "</tr>"
                }
                out.append(h + "</tbody></table>")
                continue
            }

            // Block quote
            if t.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while i < lines.count {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    guard q.hasPrefix(">") else { break }
                    quoted.append(String(q.dropFirst()).trimmingCharacters(in: .init(charactersIn: " ")))
                    i += 1
                }
                out.append("<blockquote>\(html(quoted.joined(separator: "\n")))</blockquote>")
                continue
            }

            // Lists
            if let first = listItem(line) {
                flushParagraph()
                let ordered = first.ordered
                var items: [String] = []
                while i < lines.count, let item = listItem(lines[i]), item.ordered == ordered {
                    var text = item.text
                    i += 1
                    // Continuation lines (indented, not a new item)
                    while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, listItem(lines[i]) == nil,
                          lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t") {
                        text += " " + lines[i].trimmingCharacters(in: .whitespaces); i += 1
                    }
                    items.append("<li>\(inline(text))</li>")
                }
                let tag = ordered ? "ol" : "ul"
                out.append("<\(tag)>\(items.joined())</\(tag)>")
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return out.joined(separator: "\n")
    }

    // MARK: Inline

    /// One line of text: code spans stay literal; the rest gets links and emphasis.
    public static func inline(_ s: String) -> String {
        var out = ""
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "`") {
            out += emphasis(escape(String(rest[..<open])))
            let after = rest.index(after: open)
            if let close = rest[after...].firstIndex(of: "`") {
                out += "<code>\(escape(String(rest[after..<close])))</code>"
                rest = rest[rest.index(after: close)...]
            } else {
                out += "`"
                rest = rest[after...]
            }
        }
        return out + emphasis(escape(String(rest)))
    }

    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#)
    private static let bold = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italic = try! NSRegularExpression(pattern: #"(?<![\w*])(\*|_)(?=\S)(.+?)(?<=\S)\1(?![\w*])"#)
    private static let strike = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)

    /// `s` is already escaped: no tag or quote can come from the text itself.
    static func emphasis(_ s: String) -> String {
        var t = s
        t = replace(link, in: t) { g in
            let url = g[2]
            let lower = url.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("#") else {
                return g[1]   // javascript: and the like: just the text
            }
            let ext = lower.hasPrefix("#") ? "" : " target=\"_blank\" rel=\"noopener noreferrer\""
            return "<a href=\"\(url)\"\(ext)>\(g[1])</a>"
        }
        t = replace(bold, in: t) { "<strong>\($0[2])</strong>" }
        t = replace(italic, in: t) { "<em>\($0[2])</em>" }
        t = replace(strike, in: t) { "<del>\($0[1])</del>" }
        return t
    }

    private static func replace(_ re: NSRegularExpression, in s: String, _ f: ([String]) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            out += f(groups)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    // MARK: Blocks

    private static func heading(_ t: String) -> (level: Int, text: String)? {
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ t: String) -> Bool {
        let c = t.replacingOccurrences(of: " ", with: "")
        guard c.count >= 3, let f = c.first, "-*_".contains(f) else { return false }
        return c.allSatisfy { $0 == f }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return false }
        return t.allSatisfy { "|:- \t".contains($0) } && cells(t).allSatisfy { $0.contains("-") }
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listItem(_ line: String) -> (ordered: Bool, text: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " {
            if isRule(t) { return nil }
            return (false, String(t.dropFirst(2)))
        }
        let digits = t.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 9 {
            let rest = t.dropFirst(digits.count)
            if let d = rest.first, d == "." || d == ")", rest.dropFirst().first == " " {
                return (true, String(rest.dropFirst(2)))
            }
        }
        return nil
    }

    // MARK: Escaping

    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }
}
