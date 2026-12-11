import AppKit
import PostixCore
import SwiftUI

/// Colours for `PostixCore.Syntax` tokens, in the spirit of Atom One Light / One Dark.
extension Syntax {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
    }

    static func color(_ k: Kind) -> NSColor {
        switch k {
        case .key: return adaptive(0xD5306B, 0xF07C9A)
        case .string: return adaptive(0x2E8B3A, 0x98C379)
        case .number: return adaptive(0xB75E00, 0xE5A564)
        case .literal: return adaptive(0x0B7FC0, 0x56B6C2)
        case .keyword: return adaptive(0x9A2FB4, 0xC678DD)
        case .comment: return adaptive(0x8A8F98, 0x7F848E)
        case .punct: return adaptive(0x6B7280, 0x8B93A1)
        case .variable: return adaptive(0xE8590C, 0xFFB86B)
        case .flag: return adaptive(0x2F6FE4, 0x61AFEF)
        case .property: return adaptive(0x2F6FE4, 0x61AFEF)
        case .tag: return adaptive(0xD5306B, 0xE06C75)
        }
    }

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)

    /// Colours an editor's text in place (keeps the cursor and undo).
    static func apply(to storage: NSTextStorage, _ lang: CodeLanguage) {
        let text = storage.string
        let full = NSRange(location: 0, length: (text as NSString).length)
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
        for (r, k) in tokens(text, lang) where NSMaxRange(r) <= full.length {
            storage.addAttribute(.foregroundColor, value: color(k), range: r)
            if k == .variable { storage.addAttribute(.font, value: bold, range: r) }
            if k == .comment { storage.addAttribute(.obliqueness, value: 0.12, range: r) }
        }
        storage.endEditing()
    }

    /// The same colours for a read-only SwiftUI Text.
    static func attributed(_ text: String, _ lang: CodeLanguage, limit: Int = 40_000) -> AttributedString {
        var a = AttributedString(text)
        a.font = .system(size: 11.5, design: .monospaced)
        guard (text as NSString).length <= limit else { return a }
        for (r, k) in tokens(text, lang) {
            guard let range = Range(r, in: text), let lower = AttributedString.Index(range.lowerBound, within: a),
                  let upper = AttributedString.Index(range.upperBound, within: a) else { continue }
            a[lower..<upper].foregroundColor = Color(nsColor: color(k))
            if k == .variable { a[lower..<upper].font = .system(size: 11.5, weight: .semibold, design: .monospaced) }
        }
        return a
    }
}
