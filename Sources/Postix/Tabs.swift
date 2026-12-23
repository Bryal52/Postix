import AppKit
import Foundation
import PostixCore

/// Sections under the URL bar, as in Postman.
enum EditorTab: String, CaseIterable, Identifiable, Codable {
    case params = "Params", auth = "Authorization", headers = "Headers", body = "Body", scripts = "Scripts", settings = "Settings"
    /// The saved request's description (Markdown), for the exported documentation. Request tabs only.
    case docs = "Docs"
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        self = EditorTab(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .params
    }
}

enum ScriptPane: String, Codable { case pre, post }

/// What a tab shows: a request, or an editor for something in the sidebar.
enum TabKind: Codable, Equatable, Hashable {
    case request
    case environment(UUID)
    case globals
    /// Collection or folder settings: variables (collection only) and scripts.
    case collection(UUID)
    case folder(UUID)
    /// Collection Runner for a collection or a folder.
    case runner(UUID)
    /// A flow: steps run one after another.
    case flow(UUID)
    /// A saved response example, read-only.
    case example(UUID)
    /// The mock server of a collection.
    case mock(UUID)
}

/// Chrome's tab-group colours.
enum GroupColor: String, Codable, CaseIterable, Identifiable {
    case grey, blue, red, yellow, green, pink, purple, cyan, orange
    var id: String { rawValue }

    var title: String {
        switch self {
        case .grey: return "Grey"
        case .blue: return "Blue"
        case .red: return "Red"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .pink: return "Pink"
        case .purple: return "Purple"
        case .cyan: return "Cyan"
        case .orange: return "Orange"
        }
    }

    var hex: UInt32 {
        switch self {
        case .grey: return 0x5F6368
        case .blue: return 0x1A73E8
        case .red: return 0xD93025
        case .yellow: return 0xF9AB00
        case .green: return 0x1E8E3E
        case .pink: return 0xD01884
        case .purple: return 0x9334E6
        case .cyan: return 0x007B83
        case .orange: return 0xFA903E
        }
    }

    /// A coloured circle for menus (not a template image, so it keeps its colour).
    var dot: NSImage {
        let v = hex
        let color = NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        let img = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

struct TabGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var color = GroupColor.blue
    var collapsed = false
}

/// One tab. For a request: its fields and scripts, and — when opened from a collection — where to save it back.
struct RequestTab: Codable, Identifiable, Equatable {
    struct Source: Codable, Equatable, Hashable {
        var collectionId: UUID
        var requestId: UUID
    }

    /// What the request looked like when last saved (to show the "unsaved" dot).
    struct Saved: Codable, Equatable {
        var name: String
        var spec: RequestSpec
        var scripts: Scripts
    }

    var id = UUID()
    var kind = TabKind.request
    /// The request's name (from the collection), or what the user typed on the tab.
    var customName: String?
    var spec = RequestSpec()
    var scripts = Scripts()
    var editor = EditorTab.params
    var scriptPane: ScriptPane?
    var groupId: UUID?
    var source: Source?
    var saved: Saved?

    var request: RequestSpec {
        get { spec }
        set { spec = newValue }
    }

    var isDirty: Bool {
        guard kind == .request else { return false }
        guard let saved else { return source == nil ? false : true }
        return saved.spec != spec || saved.scripts != scripts || saved.name != (customName ?? "")
    }

    /// Not in a collection yet, or changed since it was saved: the tab shows "*Name".
    var isUnsaved: Bool { kind == .request && (source == nil || isDirty) }

    /// "POST /pay", or the custom name.
    var name: String {
        if let n = customName?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        guard let m = method else { return "New Request" }
        return "\(m) \(path)"
    }

    /// Tab title without the method (shown next to a coloured method badge).
    var title: String {
        if let n = customName?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        return method == nil ? "New Request" : path
    }

    var method: String? {
        guard kind == .request else { return nil }
        if spec.isGrpc { return "GRPC" }   // its address is in the gRPC part, not in `url`
        return spec.url.trimmingCharacters(in: .whitespaces).isEmpty && source == nil ? nil : spec.method
    }

    private var path: String {
        let u = spec.url.trimmingCharacters(in: .whitespaces)
        let p = u.components(separatedBy: "?")[0]
            .replacingOccurrences(of: #"^[a-zA-Z]+://[^/]*"#, with: "", options: .regularExpression)
        return p.isEmpty ? u.replacingOccurrences(of: #"^[a-zA-Z]+://"#, with: "", options: .regularExpression) : p
    }

    /// Nothing typed: closing it loses nothing.
    var isEmpty: Bool {
        kind != .request || (source == nil && customName == nil && spec.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scripts.isEmpty)
    }

    mutating func markSaved() {
        saved = Saved(name: customName ?? "", spec: spec, scripts: scripts)
    }
}

struct TabsFile: Codable {
    var tabs: [RequestTab]
    var selected: UUID?
    var groups: [TabGroup]?
}

enum TabStore {
    static var fileURL: URL { WorkspaceStore.defaultDirectory.appendingPathComponent("tabs.json") }

    /// Open tabs hold unsaved requests (URLs, tokens typed into fields), so the file is encrypted like the rest.
    static func load() -> TabsFile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let plain = SealedFile.isSealed(data) ? DataKey.app.flatMap { SealedFile.open(data, key: $0) } : data
        guard let plain else { Log.error("store", "tabs.json could not be decrypted: the tabs start empty and the file is kept"); keepUnreadable(); return nil }
        return try? JSONDecoder().decode(TabsFile.self, from: plain)
    }

    static func save(_ f: TabsFile) throws {
        let plain = try JSONEncoder().encode(f)
        let key = Features.encryptFiles ? DataKey.app : nil
        try SecureFile.write(key.map { try SealedFile.seal(plain, key: $0) } ?? plain, to: fileURL)
    }

    /// A tabs file this Mac user can't decrypt is moved aside before it would be overwritten.
    private static func keepUnreadable() {
        let aside = fileURL.deletingLastPathComponent().appendingPathComponent("tabs-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: fileURL, to: aside)
    }
}
