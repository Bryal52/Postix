import AppKit
import ObjectiveC

/// For --ui-check and --render-preview: no window of this process may be seen, whoever opens it.
/// The checks' own windows sit far off screen, but popovers, menus, sheets and hover cards are windows of their own,
/// and macOS moves those back onto the nearest screen corner. So every window is made transparent right before it is
/// shown and stays that way. Pictures are drawn from the views and don't depend on it.
enum QuietWindows {
    /// Windows that were shown inside a screen (and would have been visible), by class: for the check to report.
    nonisolated(unsafe) static var caught: Set<String> = []
    nonisolated(unsafe) private static var on = false

    @MainActor static func start() {
        guard !on else { return }
        on = true
        swap(#selector(setter: NSWindow.alphaValue), #selector(NSWindow.quiet_setAlphaValue(_:)))
        swap(#selector(NSWindow.order(_:relativeTo:)), #selector(NSWindow.quiet_order(_:relativeTo:)))
        swap(#selector(NSWindow.orderFront(_:)), #selector(NSWindow.quiet_orderFront(_:)))
        swap(#selector(NSWindow.orderFrontRegardless), #selector(NSWindow.quiet_orderFrontRegardless))
        swap(#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.quiet_makeKeyAndOrderFront(_:)))
        swap(#selector(NSWindow.addChildWindow(_:ordered:)), #selector(NSWindow.quiet_addChildWindow(_:ordered:)))
    }

    private static func swap(_ a: Selector, _ b: Selector) {
        guard let x = class_getInstanceMethod(NSWindow.self, a), let y = class_getInstanceMethod(NSWindow.self, b) else { return }
        method_exchangeImplementations(x, y)
    }
}

extension NSWindow {
    fileprivate func hush() {
        alphaValue = 0
        if !(self is OffscreenWindow) {
            hasShadow = false
            if NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) { QuietWindows.caught.insert(String(describing: type(of: self))) }
        }
    }
    @objc fileprivate func quiet_setAlphaValue(_ v: CGFloat) { quiet_setAlphaValue(0) }
    @objc fileprivate func quiet_order(_ place: NSWindow.OrderingMode, relativeTo other: Int) { if place != .out { hush() }; quiet_order(place, relativeTo: other) }
    @objc fileprivate func quiet_orderFront(_ s: Any?) { hush(); quiet_orderFront(s) }
    @objc fileprivate func quiet_orderFrontRegardless() { hush(); quiet_orderFrontRegardless() }
    @objc fileprivate func quiet_makeKeyAndOrderFront(_ s: Any?) { hush(); quiet_makeKeyAndOrderFront(s) }
    @objc fileprivate func quiet_addChildWindow(_ w: NSWindow, ordered: NSWindow.OrderingMode) { w.hush(); quiet_addChildWindow(w, ordered: ordered) }
}
