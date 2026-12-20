import AppKit
import PostixCore

/// TextKit 1 stack for a code editor with foldable blocks: folded text stays in the text,
/// its glyphs are just not laid out, and a "⋯" pill marks the spot.
final class FoldingController: NSObject, NSLayoutManagerDelegate {
    let storage = NSTextStorage()
    let layoutManager = FoldingLayoutManager()
    let container: NSTextContainer
    let textView: NSTextView
    var enabled = false { didSet { textChanged() } }
    /// Called when folds or lines change (the gutter redraws).
    var onChange: (() -> Void)?

    private(set) var regions: [FoldRegion] = []
    /// open bracket offset → close bracket offset
    private(set) var folds: [Int: Int] = [:]
    /// Outermost hidden ranges, sorted.
    private(set) var hidden: [NSRange] = []
    private(set) var lineStarts: [Int] = [0]
    /// Character with a syntax problem; its line gets a red number in the gutter.
    var errorOffset: Int? { didSet { if errorOffset != oldValue { onChange?() } } }
    var errorLine: Int? { errorOffset.map { line(of: $0) } }

    override init() {
        container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), textContainer: container)
        super.init()
        layoutManager.delegate = self
        layoutManager.controller = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    /// Call after every change of the text: folds are opened (positions moved), regions and lines recomputed.
    func textChanged() {
        let s = textView.string as NSString
        var starts = [0]
        var r = s.range(of: "\n")
        while r.location != NSNotFound {
            starts.append(r.location + 1)
            r = s.range(of: "\n", range: NSRange(location: r.location + 1, length: s.length - r.location - 1))
        }
        lineStarts = starts
        regions = enabled && s.length < 300_000 ? FoldModel.regions(textView.string) : []
        if !folds.isEmpty { folds = [:]; rebuildHidden(invalidate: NSRange(location: 0, length: s.length)) }
        onChange?()
    }

    func line(of char: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= char { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func region(startingOn line: Int) -> FoldRegion? { regions.first { $0.line == line } }

    func isFolded(_ r: FoldRegion) -> Bool { folds[r.open] != nil }

    func toggle(_ r: FoldRegion) {
        if folds[r.open] != nil { folds[r.open] = nil } else { folds[r.open] = r.close }
        rebuildHidden(invalidate: NSRange(location: r.open, length: r.close - r.open + 1))
    }

    @discardableResult
    func toggle(line: Int) -> Bool {
        guard let r = region(startingOn: line) else { return false }
        toggle(r)
        return true
    }

    private func rebuildHidden(invalidate range: NSRange) {
        var ranges: [NSRange] = []
        for (open, close) in folds.sorted(by: { $0.key < $1.key }) where close > open + 1 {
            let r = NSRange(location: open + 1, length: close - open - 1)
            if let last = ranges.last, NSMaxRange(last) >= NSMaxRange(r) { continue }   // inside an outer fold
            ranges.append(r)
        }
        hidden = ranges
        let all = NSRange(location: 0, length: storage.length)
        let r = NSIntersectionRange(range, all)
        layoutManager.invalidateGlyphs(forCharacterRange: r, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
        textView.needsDisplay = true
        onChange?()
    }

    private func hiddenRange(containing c: Int) -> NSRange? {
        for r in hidden where NSLocationInRange(c, r) { return r }
        return nil
    }

    // MARK: NSLayoutManagerDelegate

    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard !hidden.isEmpty else { return 0 }
        var changed: [NSLayoutManager.GlyphProperty]?
        for i in 0..<range.length {
            let c = characterIndexes[i]
            guard let r = hiddenRange(containing: c) else { continue }
            if changed == nil { changed = Array(UnsafeBufferPointer(start: props, count: range.length)) }
            // The first hidden character becomes the "⋯" box; the rest take no space.
            changed![i] = c == r.location ? .controlCharacter : .null
        }
        guard let p = changed else { return 0 }
        p.withUnsafeBufferPointer { buf in
            lm.setGlyphs(glyphs, properties: buf.baseAddress!, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        }
        return range.length
    }

    func layoutManager(_ lm: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt c: Int) -> NSLayoutManager.ControlCharacterAction {
        if let r = hiddenRange(containing: c) { return c == r.location ? .whitespace : .zeroAdvancement }
        return action
    }

    func layoutManager(_ lm: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for tc: NSTextContainer,
                       proposedLineFragment: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: glyphPosition.x, y: 0, width: 26, height: proposedLineFragment.height)
    }
}

/// Draws the "⋯" pill where a block is folded.
final class FoldingLayoutManager: NSLayoutManager {
    weak var controller: FoldingController?

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let c = controller, let tc = textContainers.first else { return }
        for r in c.hidden {
            let g = glyphIndexForCharacter(at: r.location)
            guard NSLocationInRange(g, glyphsToShow) else { continue }
            var box = boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
            box.origin.x += origin.x
            box.origin.y += origin.y
            let pill = NSRect(x: box.minX + 2, y: box.midY - 7, width: 22, height: 14)
            Brand.nsAccent.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
            let dots = NSAttributedString(string: "⋯", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor(srgbRed: 0.91, green: 0.35, blue: 0.05, alpha: 1),
            ])
            let size = dots.size()
            dots.draw(at: NSPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2))
        }
    }
}

/// Line numbers and fold arrows to the left of the code.
final class FoldGutter: NSRulerView {
    private weak var controller: FoldingController?
    private var hoverLine: Int?
    /// Line numbers drawn last time (1-based), for the UI check.
    private(set) var drawnNumbers: [Int] = []

    init(scrollView: NSScrollView, controller: FoldingController) {
        self.controller = controller
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = controller.textView
        ruleThickness = 46
        controller.onChange = { [weak self] in self?.needsDisplay = true }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// Own drawing only: the system ruler adds a dark baseline that runs past the editor.
    override func draw(_ dirtyRect: NSRect) {
        Palette.nsSurfaceAlt.setFill()
        bounds.fill()
        Palette.nsBorder.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let c = controller else { return }
        let tv = c.textView, lm = c.layoutManager, tc = c.container

        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let inset = tv.textContainerOrigin
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        var lastLine = -1
        drawnNumbers = []
        func drawLine(_ line: Int, _ frag: NSRect) {
            drawnNumbers.append(line + 1)
            let y = self.convert(NSPoint(x: 0, y: frag.minY + inset.y), from: tv).y
            let isError = c.errorLine == line
            let red = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.27, alpha: 1)
            if isError {
                red.withAlphaComponent(0.12).setFill()
                NSRect(x: 0, y: y, width: self.ruleThickness - 1, height: frag.height).fill()
            }
            let number = NSAttributedString(string: "\(line + 1)", attributes: [
                .font: isError ? NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold) : numberFont,
                .foregroundColor: isError ? red : NSColor.tertiaryLabelColor,
            ])
            let size = number.size()
            number.draw(at: NSPoint(x: self.ruleThickness - 18 - size.width, y: y + (frag.height - size.height) / 2))
            if let r = c.region(startingOn: line) {
                let folded = c.isFolded(r)
                let name = folded ? "chevron.right" : "chevron.down"
                let config = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .bold)
                if let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    let tint: NSColor = folded ? Brand.nsAccent
                        : (self.hoverLine == line ? .secondaryLabelColor : .tertiaryLabelColor)
                    let tinted = NSImage(size: img.size, flipped: false) { rect in
                        img.draw(in: rect)
                        tint.set()
                        rect.fill(using: .sourceAtop)
                        return true
                    }
                    let s = tinted.size
                    tinted.draw(in: NSRect(x: self.ruleThickness - 14, y: y + (frag.height - s.height) / 2, width: s.width, height: s.height))
                }
            }
        }
        lm.enumerateLineFragments(forGlyphRange: glyphs) { frag, _, _, glyphRange, _ in
            let line = c.line(of: lm.characterIndexForGlyph(at: glyphRange.location))
            guard line != lastLine else { return }   // wrapped continuation of the same line
            lastLine = line
            drawLine(line, frag)
        }
        // The empty line after a final newline (or an empty editor) has no glyphs: AppKit lays it out separately.
        let extra = lm.extraLineFragmentRect
        if extra.height > 0, extra.offsetBy(dx: 0, dy: inset.y).intersects(visible), c.lineStarts.count - 1 != lastLine {
            drawLine(c.lineStarts.count - 1, extra)
        }
    }

    private func line(at event: NSEvent) -> Int? {
        guard let c = controller else { return nil }
        let p = c.textView.convert(event.locationInWindow, from: nil)
        let inset = c.textView.textContainerOrigin
        let g = c.layoutManager.glyphIndex(for: NSPoint(x: 0, y: p.y - inset.y), in: c.container)
        guard c.storage.length > 0 else { return nil }
        return c.line(of: c.layoutManager.characterIndexForGlyph(at: g))
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = controller, let l = line(at: event) else { return }
        if c.toggle(line: l) { needsDisplay = true }
    }

    override func mouseMoved(with event: NSEvent) {
        let l = line(at: event)
        if l != hoverLine { hoverLine = l; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) { hoverLine = nil; needsDisplay = true }
}
