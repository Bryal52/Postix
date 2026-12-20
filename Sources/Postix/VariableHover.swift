import AppKit
import PostixCore
import SwiftUI

/// Hovering a {{variable}} in any field or editor shows its current value, like Postman.
/// The value is read at the moment the card is about to show (values change often), the card is
/// built and laid out off screen, then put on screen in one go: no animation, no resize, no flicker.
@MainActor
enum VariableHover {
    /// Where a name's value comes from right now (set by the window: AppModel.variableInfo).
    static var provider: ((String) -> VariableInfo)?
    /// How long the mouse rests on a variable before the card shows.
    static var delay: TimeInterval = 0.3
    /// "Add variable…" on the card of an undefined variable (set by the window).
    static var onAdd: ((String) -> Void)?

    private static var monitor: Any?
    private static var pending: DispatchWorkItem?
    private static var panel: NSPanel?
    /// The token the card is showing for, in window coordinates.
    private static var shownRect: NSRect?
    private static weak var shownWindow: NSWindow?

    struct Hit {
        var name: String
        var view: NSView
        /// The token's rect in `view` coordinates.
        var rect: NSRect
    }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { e in
            if e.type == .mouseMoved { moved(e) }
            else if !(e.window != nil && e.window === panel && (e.type == .leftMouseDown || e.type == .scrollWheel)) { hide() }   // clicks on the card's button
            return e
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { hide() }
        }
    }

    private static func moved(_ e: NSEvent) {
        guard let window = e.window, window !== panel else { return }
        let p = e.locationInWindow
        if let r = shownRect, shownWindow === window, r.insetBy(dx: -2, dy: -2).contains(p) { return }   // still on it
        // On the way from the variable to its card (to press "Add variable…"): keep it.
        if let r = shownRect, shownWindow === window, let pf = panel?.frame, panel?.isVisible == true {
            let card = window.convertFromScreen(pf)
            if r.union(card).insetBy(dx: -4, dy: -4).contains(p) && (card.insetBy(dx: -4, dy: -6).contains(p) || abs(p.x - r.midX) < max(r.width, card.width)) { return }
        }
        hide()
        let work = DispatchWorkItem { [weak window] in
            guard let window, window.isVisible else { return }
            let now = window.mouseLocationOutsideOfEventStream
            guard let hit = hit(in: window, at: now) else { return }
            show(hit, in: window)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    static func hide() {
        pending?.cancel(); pending = nil
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
        shownRect = nil; shownWindow = nil
    }

    // MARK: Finding the variable under the mouse

    /// The {{variable}} under a window point, if any, in a text view (editors, a field being edited) or a text field.
    static func hit(in window: NSWindow, at p: NSPoint) -> Hit? {
        guard let root = window.contentView?.superview ?? window.contentView, var v = root.hitTest(p) else { return nil }
        for _ in 0..<5 {
            if let tv = v as? NSTextView { return hit(tv, at: v.convert(p, from: nil) ) }
            if let f = v as? NSTextField {
                if let ed = f.currentEditor() as? NSTextView { return hit(ed, at: ed.convert(p, from: nil)) }
                return hit(f, at: f.convert(p, from: nil))
            }
            guard let s = v.superview else { break }
            v = s
        }
        return nil
    }

    private static func hit(_ tv: NSTextView, at p: NSPoint) -> Hit? {
        guard let lm = tv.layoutManager, let tc = tv.textContainer, !tv.string.isEmpty else { return nil }
        let o = tv.textContainerOrigin
        let pc = NSPoint(x: p.x - o.x, y: p.y - o.y)
        var frac: CGFloat = 0
        let g = lm.glyphIndex(for: pc, in: tc, fractionOfDistanceThroughGlyph: &frac)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(pc) else { return nil }
        let ci = lm.characterIndexForGlyph(at: g)
        guard let t = VariableHint.token(at: ci, in: tv.string) else { return nil }
        var r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: t.range, actualCharacterRange: nil), in: tc)
        r.origin.x += o.x; r.origin.y += o.y
        return Hit(name: t.name, view: tv, rect: r)
    }

    /// A field that isn't being edited draws its text itself: lay the same text out the same way to find the character.
    private static func hit(_ f: NSTextField, at p: NSPoint) -> Hit? {
        let text = f.stringValue
        guard !text.isEmpty, text.contains("{{"), let cell = f.cell else { return nil }
        let title = cell.titleRect(forBounds: f.bounds)
        let font = f.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 100_000, height: 1_000))
        tc.lineFragmentPadding = 2
        lm.addTextContainer(tc); storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let x = p.x - title.minX
        let used = lm.usedRect(for: tc)
        guard x >= 0, x <= used.maxX, p.y >= 0, p.y <= f.bounds.height else { return nil }
        var frac: CGFloat = 0
        let g = lm.glyphIndex(for: NSPoint(x: x, y: used.midY), in: tc, fractionOfDistanceThroughGlyph: &frac)
        let ci = lm.characterIndexForGlyph(at: g)
        guard let t = VariableHint.token(at: ci, in: text) else { return nil }
        let gr = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: t.range, actualCharacterRange: nil), in: tc)
        let r = NSRect(x: title.minX + gr.minX, y: 0, width: gr.width, height: f.bounds.height)
        guard r.minX <= f.bounds.maxX else { return nil }   // scrolled out of a clipped field
        return Hit(name: t.name, view: f, rect: r)
    }

    // MARK: The card

    static func show(_ hit: Hit, in window: NSWindow) {
        guard let info = provider?(hit.name) else { return }          // read now, not earlier: the value may just have changed
        let add: (() -> Void)? = info.value == nil && !info.dynamic && onAdd != nil && VariableHint.validName(hit.name) != nil
            ? { let n = hit.name; hide(); DispatchQueue.main.async { onAdd?(n) } } : nil
        let host = ClickableHost(rootView: VariableCard(info: info, onAdd: add))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()

        let p = panel ?? makePanel()
        panel = p
        p.contentView = host
        p.ignoresMouseEvents = add == nil       // only a card with "Add variable…" takes clicks
        p.appearance = window.effectiveAppearance
        let inWindow = hit.view.convert(hit.rect, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        var origin = NSPoint(x: onScreen.minX - 6, y: onScreen.minY - size.height - 4)        // just under the variable
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = onScreen.maxY + 4 }                           // no room below: above it
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        }
        p.setFrame(NSRect(origin: origin, size: size), display: true)                           // laid out and drawn before it shows
        window.addChildWindow(p, ordered: .above)
        p.orderFront(nil)
        shownRect = inWindow; shownWindow = window
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.ignoresMouseEvents = true
        p.animationBehavior = .none
        p.hidesOnDeactivate = true
        return p
    }

    /// The card as it is now (for the window check's screenshot).
    static var shownCard: NSView? { panel?.isVisible == true ? panel?.contentView : nil }
    /// True when the card shown has "Add variable…" (and so takes clicks).
    static var cardTakesClicks: Bool { panel?.isVisible == true && panel?.ignoresMouseEvents == false }
}

/// The card's button works on the first click, though the card's panel never becomes key.
private final class ClickableHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct VariableCard: View {
    let info: VariableInfo
    var onAdd: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(info.name).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Brand.accent)
                Spacer(minLength: 12)
                if !info.scope.isEmpty {
                    Text(info.scope).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Palette.surfaceAlt))
                }
            }
            value
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(minWidth: 180, maxWidth: 380, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
        .foregroundStyle(Palette.text)
    }

    @ViewBuilder
    private var value: some View {
        if let v = info.value {
            if info.dynamic {
                Text("New on every Send, e.g. \(v)").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else if info.secret {
                Text(String(repeating: "•", count: min(max(v.count, 6), 16)) + "  secret").font(.system(size: 12, design: .monospaced))
            } else if v.isEmpty {
                Text("Empty value").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                Text(v).font(.system(size: 12, design: .monospaced))
                    .lineLimit(4).truncationMode(.middle)
                if v.count > 200 { Text("\(v.count) characters").font(.system(size: 10.5)).foregroundStyle(.tertiary) }
            }
        } else {
            Text(info.dynamic ? "Unknown dynamic variable" : "Not defined in the environment, collection or globals")
                .font(.system(size: 11.5)).foregroundStyle(Brand.red)
            if let onAdd {
                Button { onAdd() } label: { Label("Add variable…", systemImage: "plus.circle.fill").font(.system(size: 11.5, weight: .medium)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Brand.accent)
                    .padding(.top, 2)
            }
        }
    }
}
