import Foundation

/// A `{…}` or `[…]` block that spans several lines and can be folded.
public struct FoldRegion: Equatable, Sendable {
    /// UTF-16 offsets of the opening and closing bracket.
    public let open: Int
    public let close: Int
    /// 0-based lines of the brackets.
    public let line: Int
    public let endLine: Int
}

public enum FoldModel {
    /// Bracket pairs over several lines; brackets inside strings and comments do not count.
    public static func regions(_ text: String) -> [FoldRegion] {
        let u = Array(text.utf16)
        var out: [FoldRegion] = []
        var stack: [(ch: UInt16, at: Int, line: Int)] = []
        var line = 0
        var i = 0
        while i < u.count {
            let c = u[i]
            switch c {
            case 10: line += 1
            case 34, 39, 96: // " ' ` strings
                var j = i + 1
                while j < u.count, u[j] != c {
                    if u[j] == 92 { j += 1 } else if u[j] == 10, c != 96 { break } else if u[j] == 10 { line += 1 }
                    j += 1
                }
                i = j
            case 47 where i + 1 < u.count && u[i + 1] == 47: // // comment
                while i < u.count, u[i] != 10 { i += 1 }
                continue
            case 47 where i + 1 < u.count && u[i + 1] == 42: // /* comment */
                i += 2
                while i + 1 < u.count, !(u[i] == 42 && u[i + 1] == 47) { if u[i] == 10 { line += 1 }; i += 1 }
                i += 1
            case 123, 91: // { [
                stack.append((c, i, line))
            case 125, 93: // } ]
                let want: UInt16 = c == 125 ? 123 : 91
                if let k = stack.lastIndex(where: { $0.ch == want }) {
                    let o = stack[k]
                    stack.removeSubrange(k...)
                    if line > o.line { out.append(FoldRegion(open: o.at, close: i, line: o.line, endLine: line)) }
                }
            default: break
            }
            i += 1
        }
        return out.sorted { $0.open < $1.open }
    }
}

