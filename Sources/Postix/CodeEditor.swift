import AppKit
import PostixCore
import SwiftUI

/// Plain-text code editor: monospaced, no smart quotes/dashes/autocorrect (they break curl and JavaScript).
/// `insertRequest` inserts text at the cursor when it changes (used by the snippet menu).
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var editable = true
    var placeholder = ""
    var insertRequest: InsertRequest?
    var language: CodeLanguage = .plain
    /// Line numbers on the left; for JSON and JavaScript also fold arrows (Postman-style).
    var lineNumbers = false
    /// A character to mark as an error (red underline, red line number).
    var errorOffset: Int? = nil
    /// Preview/test only: fold the blocks that start on these lines (0-based) right away.
    var foldLines: [Int] = []
    /// Read-only editors: a click (no selection) at this UTF-16 offset.
    var onClick: ((Int) -> Void)? = nil

    private var folding: Bool { lineNumbers && (language == .json || language == .javascript) }

    struct InsertRequest: Equatable { var id = UUID(); var text: String }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Layer colours don't follow the appearance by themselves: resolve the border for the current one.
    /// Big texts lay out only what is on screen, so multi-megabyte bodies open and scroll without a pause.
    /// Small ones lay out whole: with partial layout the line-number ruler could keep re-measuring a text
    /// whose estimated height flips between two values, redrawing forever.
    static func layoutMode(_ tv: NSTextView, length: Int) {
        let partial = length > 100_000
        if tv.layoutManager?.allowsNonContiguousLayout != partial { tv.layoutManager?.allowsNonContiguousLayout = partial }
    }

    static func paintBorder(_ scroll: NSScrollView) {
        scroll.effectiveAppearance.performAsCurrentDrawingAppearance {
            scroll.layer?.borderColor = Palette.nsBorder.cgColor
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let fc = context.coordinator.folding
        let tv = fc.textView
        let scroll = NSScrollView()
        scroll.documentView = tv
        tv.isRichText = false
        Self.layoutMode(tv, length: (text as NSString).length)
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = .textColor
        tv.backgroundColor = Palette.nsSurface
        tv.insertionPointColor = Brand.nsAccent
        tv.typingAttributes = [.font: Syntax.font, .foregroundColor: NSColor.labelColor]
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.delegate = context.coordinator
        tv.string = text
        context.coordinator.synced = text
        tv.isEditable = editable
        context.coordinator.highlight(tv)
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 7
        scroll.layer?.borderWidth = 1
        Self.paintBorder(scroll)
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.nsSurface
        fc.enabled = folding
        if lineNumbers {
            scroll.verticalRulerView = FoldGutter(scrollView: scroll, controller: fc)
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
        }
        for l in foldLines.sorted(by: >) { fc.toggle(line: l) }
        context.coordinator.placeholder(in: tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        Self.paintBorder(scroll)
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.isEditable = editable
        // `text` is usually the very string last applied or typed: Swift compares that in O(1), while
        // `tv.string != text` read the whole text view back — 5 MB on every SwiftUI update with a big response open.
        let stale = text != c.synced && tv.string != text
        c.synced = text
        if stale { Self.layoutMode(tv, length: (text as NSString).length); tv.string = text; c.highlight(tv); c.folding.textChanged() }
        else if c.highlightedLanguage != language { c.highlight(tv); c.folding.enabled = folding }
        else if c.markedError != errorOffset { c.highlight(tv) }
        if let req = insertRequest, req != c.lastInsert {
            c.lastInsert = req
            if editable {
                var snippet = req.text
                let range = tv.selectedRange()
                let ns = tv.string as NSString
                if range.location > 0, ns.character(at: range.location - 1) != 10 { snippet = "\n" + snippet }
                tv.window?.makeFirstResponder(tv)
                tv.insertText(snippet + "\n", replacementRange: range)
            }
        }
        c.placeholder(in: tv)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        var lastInsert: InsertRequest?
        var highlightedLanguage: CodeLanguage?
        var markedError: Int?
        /// The text the view holds as far as SwiftUI knows: last applied or last typed.
        var synced: String?
        var pendingHighlight: DispatchWorkItem?
        let folding = FoldingController()
        private var label: NSTextField?

        func highlight(_ tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            highlightedLanguage = parent.language
            Syntax.apply(to: storage, parent.language)
            markedError = parent.errorOffset
            if let o = parent.errorOffset, storage.length > 0 {
                let at = min(max(o, 0), storage.length - 1)
                let red = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.27, alpha: 1)
                storage.addAttributes([.backgroundColor: red.withAlphaComponent(0.22),
                                       .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                       .underlineColor: red], range: NSRange(location: at, length: 1))
                folding.errorOffset = at
            } else {
                folding.errorOffset = nil
            }
            tv.typingAttributes = [.font: Syntax.font, .foregroundColor: NSColor.labelColor]
        }

        init(_ p: CodeEditor) { parent = p; lastInsert = p.insertRequest }

        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? NSTextView, !parent.editable, let onClick = parent.onClick else { return }
            let r = tv.selectedRange()
            if r.length == 0, r.location < (tv.string as NSString).length { onClick(r.location) }
        }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            // Small texts are coloured on every keystroke; big ones once typing pauses, so typing stays instant.
            pendingHighlight?.cancel()
            if (tv.string as NSString).length < 20_000 {
                highlight(tv)
            } else {
                let work = DispatchWorkItem { [weak self, weak tv] in if let self, let tv { self.highlight(tv) } }
                pendingHighlight = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
            folding.textChanged()
            let typed = tv.string
            synced = typed
            parent.text = typed
            placeholder(in: tv)
        }

        func placeholder(in tv: NSTextView) {
            if label == nil, !parent.placeholder.isEmpty {
                let l = NSTextField(wrappingLabelWithString: parent.placeholder)
                l.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                l.textColor = .placeholderTextColor
                l.translatesAutoresizingMaskIntoConstraints = false
                tv.addSubview(l)
                NSLayoutConstraint.activate([
                    l.leadingAnchor.constraint(equalTo: tv.leadingAnchor, constant: 11),
                    l.topAnchor.constraint(equalTo: tv.topAnchor, constant: 6),
                    l.trailingAnchor.constraint(lessThanOrEqualTo: tv.trailingAnchor, constant: -8),
                ])
                label = l
            }
            label?.isHidden = !tv.string.isEmpty
        }
    }
}
