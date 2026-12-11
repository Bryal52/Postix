import Foundation

/// What a row of an environment holds.
public enum EnvValueType: String, Codable, CaseIterable, Sendable {
    /// A plain variable, `{{key}}`.
    case `default`
    /// A variable whose value the UI hides.
    case secret
    /// JavaScript run before every request while this environment is selected.
    case preScript = "pre-script"
    /// JavaScript run after every response while this environment is selected.
    case postScript = "post-script"

    public var title: String {
        switch self {
        case .default: return "Default"
        case .secret: return "Secret"
        case .preScript: return "Pre-request Script"
        case .postScript: return "Post-response Script"
        }
    }

    public var isScript: Bool { self == .preScript || self == .postScript }
}

/// One row of the environment table: Variable | Value, with a type and an on/off checkbox.
public struct EnvVariable: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var key: String
    public var value: String
    public var type: EnvValueType = .default
    public var enabled = true

    public init(_ key: String = "", _ value: String = "", type: EnvValueType = .default, enabled: Bool = true) {
        self.key = key; self.value = value; self.type = type; self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case id, key, value, type, enabled }

    /// Older Postix files stored rows as `KV` (no type): they load as plain variables.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        type = (try? c.decodeIfPresent(EnvValueType.self, forKey: .type)) ?? .default
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public enum EnvironmentImportError: LocalizedError {
    case notJSON, noValues
    public var errorDescription: String? {
        switch self {
        case .notJSON: return "The file is not JSON"
        case .noValues: return "The file has no variable list (values): it is not a Postman environment"
        }
    }
}

/// A named set of environment variables (Dev, Stage, Prod…), plus scripts that run with every request.
public struct RequestEnvironment: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var values: [EnvVariable] = []

    public init(name: String, values: [EnvVariable] = []) { self.name = name; self.values = values }

    /// `{{variables}}`: enabled Default and Secret rows.
    public var dictionary: [String: String] {
        Dictionary(values.filter { $0.enabled && !$0.type.isScript && !$0.key.isEmpty }.map { ($0.key, $0.value) },
                   uniquingKeysWith: { _, b in b })
    }

    /// Enabled script rows in table order, one `Scripts` each, so an error names its own row.
    /// The runner puts them before the collection's scripts.
    public var scriptChain: [Scripts] {
        values.filter { $0.enabled && $0.type.isScript }.compactMap { row in
            let s = row.type == .preScript ? Scripts(pre: row.value) : Scripts(post: row.value)
            return s.isEmpty ? nil : s
        }
    }

    /// Brings back what scripts did (`pm.environment.set/unset`): changed values, new variables at the end,
    /// unset ones removed. Types, disabled rows and scripts stay as they were.
    public mutating func update(from store: [String: String]) {
        values.removeAll { $0.enabled && !$0.type.isScript && !$0.key.isEmpty && store[$0.key] == nil }
        var seen = Set<String>()
        for i in values.indices where values[i].enabled && !values[i].type.isScript {
            if let v = store[values[i].key] { values[i].value = v; seen.insert(values[i].key) }
        }
        let known = Set(values.filter { !$0.type.isScript }.map(\.key))
        for key in store.keys.sorted() where !seen.contains(key) && !known.contains(key) {
            values.append(EnvVariable(key, store[key]!))
        }
    }
}

// MARK: - Postman files

extension RequestEnvironment {
    /// Postman knows only "default" and "secret": a script row goes out as a plain variable holding the code,
    /// and this extra key (Postman ignores it) brings the type back on import into Postix.
    static let postixTypeKey = "_postix_type"

    /// Reads `*.postman_environment.json` (or a globals export).
    public init(postman data: Data) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw EnvironmentImportError.notJSON }
        guard let rows = obj["values"] as? [[String: Any]] else { throw EnvironmentImportError.noValues }
        name = (obj["name"] as? String) ?? "Environment"
        if let s = obj["id"] as? String, let uuid = UUID(uuidString: s) { id = uuid }
        values = rows.map { row in
            var v = EnvVariable(Self.text(row["key"]), Self.text(row["value"]))
            v.enabled = (row["enabled"] as? Bool) ?? true
            if let ours = (row[Self.postixTypeKey] as? String).flatMap(EnvValueType.init(rawValue:)) {
                v.type = ours
            } else {
                v.type = (row["type"] as? String) == "secret" ? .secret : .default   // "default", "text", "any", none
            }
            return v
        }
    }

    /// The file Postman's "Import" accepts.
    public func postmanJSON(exportedAt: Date = Date()) throws -> Data {
        let rows: [[String: Any]] = values.map { v in
            var row: [String: Any] = ["key": v.key, "value": v.value, "enabled": v.enabled,
                                      "type": v.type == .secret ? "secret" : "default"]
            if v.type.isScript { row[Self.postixTypeKey] = v.type.rawValue }
            return row
        }
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let obj: [String: Any] = [
            "id": id.uuidString.lowercased(),
            "name": name,
            "values": rows,
            "_postman_variable_scope": "environment",
            "_postman_exported_at": date.string(from: exportedAt),
            "_postman_exported_using": "Postix",
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public var postmanFileName: String {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe.isEmpty ? "Environment" : safe).postman_environment.json"
    }

    private static func text(_ any: Any?) -> String {
        switch any {
        case let s as String: return s
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        case nil, is NSNull: return ""
        case let other?:
            if let d = try? JSONSerialization.data(withJSONObject: other) { return String(decoding: d, as: UTF8.self) }
            return "\(other)"
        }
    }
}
