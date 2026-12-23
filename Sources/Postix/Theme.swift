import AppKit
import PostixCore
import SwiftUI

/// The app speaks English whatever the system language is.
enum EN {
    static let locale = Locale(identifier: "en_US")

    /// "219 B", "1.2 KB", "3.4 MB" — as Postman shows sizes.
    static func bytes(_ n: Int) -> String {
        let units = ["B", "KB", "MB", "GB"]
        var v = Double(n), i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(n) B" : String(format: "%.1f %@", v, units[i])
    }
}

/// A colour with a light and a dark value (follows the window's appearance).
func dynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(name: nil) { a in
        let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}

/// Postix's design tokens: neutral graphite surfaces, one calm blue accent, muted signal colours.
/// Every view takes its colours from here, so light and dark stay consistent.
enum Palette {
    // Surfaces, from the back of the window to the front
    static let nsRail = dynamic(0xECECEF, 0x111214)
    static let nsSidebar = dynamic(0xF4F4F6, 0x16171A)
    static let nsChrome = dynamic(0xE9E9EC, 0x131416)      // strip behind the tabs
    static let nsPage = dynamic(0xFAFAFB, 0x1B1C1F)        // main area, selected tab
    static let nsSurface = dynamic(0xFFFFFF, 0x212226)     // editors, tables, fields
    static let nsSurfaceAlt = dynamic(0xF6F6F8, 0x26272C)  // table headers, gutters
    static let nsBorder = dynamic(0xE2E2E7, 0x2F3036)
    static let nsBorderStrong = dynamic(0xCFCFD6, 0x3D3E46)

    static let rail = Color(nsColor: nsRail)
    static let sidebar = Color(nsColor: nsSidebar)
    static let chrome = Color(nsColor: nsChrome)
    static let page = Color(nsColor: nsPage)
    static let surface = Color(nsColor: nsSurface)
    static let surfaceAlt = Color(nsColor: nsSurfaceAlt)
    static let border = Color(nsColor: nsBorder)
    static let borderStrong = Color(nsColor: nsBorderStrong)

    // Text
    static let text = Color(nsColor: dynamic(0x1B1C20, 0xE8E9EC))
    static let textSecondary = Color(nsColor: dynamic(0x62636C, 0x9B9DA6))
    static let textTertiary = Color(nsColor: dynamic(0x9A9BA3, 0x6A6C75))

    // States
    static let hover = Color(nsColor: dynamic(0xE7E7EC, 0x24252A))
    static let selected = Color(nsColor: dynamic(0xE3E7FB, 0x262B44))
    /// Kept for views brought over from Curlix.
    static let strip = chrome

    /// HTTP methods: muted, readable on both themes.
    static func method(_ m: String) -> Color {
        switch m {
        case "GET": return Color(nsColor: dynamic(0x1F8A5B, 0x4CC38A))
        case "GRPC": return Brand.teal
        case "POST": return Color(nsColor: dynamic(0xB86E00, 0xF0B04B))
        case "PUT": return Color(nsColor: dynamic(0x2D63C8, 0x6EA0F5))
        case "PATCH": return Color(nsColor: dynamic(0x7A4FD0, 0xA98BFA))
        case "DELETE": return Color(nsColor: dynamic(0xC4372C, 0xF07167))
        default: return textSecondary
        }
    }
}

/// The strip at the top of the window that macOS keeps for dragging the window (where the title bar was).
/// Clicks there don't reach SwiftUI controls, so nothing clickable goes in it.
let titleBarHeight: CGFloat = 28

/// Signal colours and the accent.
enum Brand {
    static let nsAccent = dynamic(0x3E5BD8, 0x7B91F5)
    static let accent = Color(nsColor: nsAccent)
    /// Fill of solid buttons: deep enough for white text in both themes.
    static let fill = Color(nsColor: dynamic(0x3E5BD8, 0x4A5FD6))

    static let blue = Color(nsColor: dynamic(0x2D63C8, 0x6EA0F5))
    static let purple = Color(nsColor: dynamic(0x7A4FD0, 0xA98BFA))
    static let green = Color(nsColor: dynamic(0x1F8A5B, 0x4CC38A))
    static let red = Color(nsColor: dynamic(0xC4372C, 0xF07167))
    static let amber = Color(nsColor: dynamic(0xB86E00, 0xF0B04B))
    static let teal = Color(nsColor: dynamic(0x14807A, 0x4FC4BC))

    static func status(_ code: Int?) -> Color {
        guard let c = code else { return red }
        switch c {
        case 200..<300: return green
        case 300..<400: return blue
        case 400..<500: return amber
        default: return red
        }
    }

    /// Fast is green, slow is red.
    /// The longer, the redder: a smooth scale, so 300 ms and 400 ms already look different.
    static func duration(_ ms: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let (r, g, b) = durationRGB(ms, dark: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
    }

    /// (ms, light, dark): green → lime → amber → orange → red.
    private static let durationStops: [(Double, UInt32, UInt32)] = [
        (100, 0x1F8A5B, 0x4CC38A), (300, 0x6E9A1E, 0xA9C84A), (600, 0xB86E00, 0xF0B04B),
        (1200, 0xD2541C, 0xF28A4E), (2500, 0xC4372C, 0xF07167),
    ]

    static func durationRGB(_ ms: Double, dark: Bool) -> (CGFloat, CGFloat, CGFloat) {
        func rgb(_ v: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
        }
        let stops = durationStops.map { ($0.0, rgb(dark ? $0.2 : $0.1)) }
        guard ms > stops[0].0 else { return stops[0].1 }
        for (lo, hi) in zip(stops, stops.dropFirst()) where ms < hi.0 {
            let t = CGFloat((ms - lo.0) / (hi.0 - lo.0))
            return (lo.1.0 + (hi.1.0 - lo.1.0) * t, lo.1.1 + (hi.1.1 - lo.1.1) * t, lo.1.2 + (hi.1.2 - lo.1.2) * t)
        }
        return stops[stops.count - 1].1
    }

    /// "312 ms", "4 870 ms", "12.4 s".
    static func durationText(_ ms: Double) -> String {
        ms < 10_000 ? String(format: "%.0f ms", ms) : String(format: "%.1f s", ms / 1000)
    }
}

/// Auto / Light / Dark, kept between launches.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    static let key = "appearance"

    var title: String {
        switch self {
        case .system: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    static var current: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }

    /// Switches the whole app, AppKit views included.
    @MainActor
    static func apply(_ a: Appearance) {
        UserDefaults.standard.set(a.rawValue, forKey: key)
        switch a {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
        Log.info("app", "Appearance: \(a.title)")
    }
}

/// Secondary action next to the solid one: same height, quiet surface and border.
struct QuietButtonStyle: ButtonStyle {
    /// An icon-only button: a 34 × 34 square.
    var square = false

    func makeBody(configuration: Configuration) -> some View {
        QuietButton(configuration: configuration, square: square)
    }

    private struct QuietButton: View {
        let configuration: ButtonStyleConfiguration
        let square: Bool
        @Environment(\.isEnabled) private var enabled
        @UIState private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Palette.text)
                .padding(.horizontal, square ? 0 : 12)
                .frame(width: square ? 34 : nil, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(hover || configuration.isPressed ? Palette.hover : Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
                .opacity(enabled ? 1 : 0.5)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .onHover { hover = $0 }
        }
    }
}

/// A menu that pops up under the mouse from a plain button (SwiftUI's Menu reserves room for its arrow and
/// shifts the label off centre).
@MainActor
enum PopupMenu {
    private final class Target: NSObject {
        let action: () -> Void
        init(_ a: @escaping () -> Void) { action = a }
        @objc func run() { action() }
    }

    static func show(_ items: [(String, () -> Void)], checked: String? = nil) {
        let menu = NSMenu()
        var targets: [Target] = []
        for (title, action) in items {
            let t = Target(action)
            targets.append(t)
            let item = NSMenuItem(title: title, action: #selector(Target.run), keyEquivalent: "")
            item.target = t
            if title == checked { item.state = .on }
            menu.addItem(item)
        }
        withExtendedLifetime(targets) {
            _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

/// "+ Add variable": a clear, small accent button for adding a table row.
struct AddRowButton: View {
    let title: String
    let action: () -> Void
    @UIState private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Brand.accent)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(Brand.accent.opacity(hover ? 0.16 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.accent.opacity(0.35)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hover = $0 }
    }
}

/// A search field in Postix's style.
struct SearchField: View {
    @Binding var text: String
    var placeholder = "Search"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textTertiary)
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 12.5))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textTertiary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.border))
    }
}

/// A coloured capsule with tinted background (status codes, test results, methods).
struct Pill: View {
    let text: String
    let color: Color
    var size: CGFloat = 11

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
            .overlay(Capsule().stroke(color.opacity(0.25), lineWidth: 0.5))
            .lineLimit(1)
            .fixedSize()
    }
}

/// A counter tile: tinted card with a coloured number.
struct StatTile: View {
    let title: String
    let value: String
    let color: Color
    var icon: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(color.opacity(0.9))
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(minWidth: 86, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.22), lineWidth: 0.75))
    }
}

/// The main action button: one solid colour, darker on hover and press.
struct SolidButtonStyle: ButtonStyle {
    var color: Color = Brand.fill

    func makeBody(configuration: Configuration) -> some View {
        SolidButton(configuration: configuration, color: color)
    }

    private struct SolidButton: View {
        let configuration: ButtonStyleConfiguration
        let color: Color
        @Environment(\.isEnabled) private var enabled
        @UIState private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(color)
                        .overlay(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(configuration.isPressed ? 0.18 : (hover ? 0.08 : 0))))
                )
                .opacity(enabled ? 1 : 0.5)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
    }
}

/// The clipboard, one place.
enum Clipboard {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// A small copy icon that turns into a green check for a moment after copying.
struct CopyButton: View {
    var help: String
    let text: () -> String
    @UIState private var done = false

    var body: some View {
        Button {
            Clipboard.copy(text())
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { done = false }
        } label: {
            Image(systemName: done ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(done ? Brand.green : Palette.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(done ? "Copied" : help)
        .accessibilityLabel(help)
    }
}
