import Foundation

public enum VarScope: String, Codable, CaseIterable, Sendable {
    case environment, collection, globals

    public var title: String {
        switch self {
        case .environment: return "Environment"
        case .collection: return "Collection"
        case .globals: return "Globals"
        }
    }
}

public struct VariablesFile: Codable, Equatable, Sendable {
    public var environment: [String: String] = [:]
    public var collection: [String: String] = [:]
    public var globals: [String: String] = [:]
    public init() {}

    public subscript(scope: VarScope) -> [String: String] {
        get {
            switch scope {
            case .environment: return environment
            case .collection: return collection
            case .globals: return globals
            }
        }
        set {
            switch scope {
            case .environment: environment = newValue
            case .collection: collection = newValue
            case .globals: globals = newValue
            }
        }
    }
}

/// Postman's variable scopes, shared by every request and script of a run and kept between launches.
/// Lookup order for {{name}} and pm.variables.get: local → environment → collection → globals.
public final class VariableStore: @unchecked Sendable {
    private let lock = NSLock()
    private var file: VariablesFile
    /// Bumped on every change so the UI and the saver can tell something happened.
    public private(set) var version = 0

    public init(_ file: VariablesFile = VariablesFile()) { self.file = file }

    public func get(_ scope: VarScope, _ key: String) -> String? { lock.withLock { file[scope][key] } }

    public func set(_ scope: VarScope, _ key: String, _ value: String) {
        lock.withLock { file[scope][key] = value; version += 1 }
    }

    public func unset(_ scope: VarScope, _ key: String) {
        lock.withLock { if file[scope].removeValue(forKey: key) != nil { version += 1 } }
    }

    public func clear(_ scope: VarScope) { lock.withLock { file[scope] = [:]; version += 1 } }

    public func replaceAll(_ scope: VarScope, _ values: [String: String]) {
        lock.withLock { file[scope] = values; version += 1 }
    }

    public func all(_ scope: VarScope) -> [String: String] { lock.withLock { file[scope] } }

    public func snapshot() -> (file: VariablesFile, version: Int) { lock.withLock { (file, version) } }

    public func lookup(_ key: String, locals: [String: String] = [:]) -> String? {
        if let v = locals[key] { return v }
        return lock.withLock { file.environment[key] ?? file.collection[key] ?? file.globals[key] }
    }

    /// Replaces {{name}} and Postman dynamic variables ({{$guid}}, {{$timestamp}}, …); unknown ones stay as they are.
    public func replaceIn(_ text: String, locals: [String: String] = [:]) -> String {
        guard text.contains("{{") else { return text }
        var current = text
        for _ in 0..<5 {   // values may themselves contain {{other}}
            let next = Self.pattern.stringByReplacing(in: current) { name in
                if name.hasPrefix("$") { return Self.dynamic(String(name.dropFirst())) }
                return self.lookup(name, locals: locals)
            }
            if next == current { break }
            current = next
        }
        return current
    }

    private static let pattern = VarPattern()

    static func dynamic(_ name: String) -> String? {
        switch name {
        case "guid", "randomUUID": return UUID().uuidString.lowercased()
        case "uuidv1", "timeUUID": return UUIDv1.make()
        case "timestamp": return String(Int(Date().timeIntervalSince1970))
        case "isoTimestamp":
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: Date())
        case "randomInt": return String(Int.random(in: 0...1000))
        case "randomBoolean": return Bool.random() ? "true" : "false"
        case "randomAlphaNumeric": return String("abcdefghijklmnopqrstuvwxyz0123456789".randomElement()!)
        case "randomEmail":
            let user = String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
            return "\(user)@example.com"
        case "randomPhoneNumber": return String(format: "%03d-%03d-%04d", Int.random(in: 200...999), Int.random(in: 0...999), Int.random(in: 0...9999))
        default: return nil
        }
    }

    // MARK: Persistence

    /// Reads saved variables; an unreadable file is moved aside, never overwritten.
    public static func load(from url: URL) -> VariablesFile {
        guard let data = try? Data(contentsOf: url) else { return VariablesFile() }
        if let f = try? JSONDecoder().decode(VariablesFile.self, from: data) { return f }
        let aside = url.deletingLastPathComponent().appendingPathComponent("variables-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return VariablesFile()
    }

    public static func save(_ file: VariablesFile, to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SecureFile.write(e.encode(file), to: url)
    }
}

/// {{ name }} finder; names cannot contain braces.
struct VarPattern {
    private let regex = try! NSRegularExpression(pattern: #"\{\{\s*([^{}]+?)\s*\}\}"#)

    func stringByReplacing(in text: String, _ value: (String) -> String?) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            out += value(name) ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
