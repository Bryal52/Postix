import Foundation

/// What the hover card over a {{variable}} shows.
public struct VariableInfo: Equatable, Sendable {
    public var name: String
    /// nil when the variable is not defined anywhere.
    public var value: String?
    /// "Environment · Dev", "Collection · Bank", "Globals", "Flow", "Dynamic" or "" when not defined.
    public var scope: String
    public var secret = false
    public var dynamic = false

    public init(name: String, value: String?, scope: String, secret: Bool = false, dynamic: Bool = false) {
        self.name = name; self.value = value; self.scope = scope; self.secret = secret; self.dynamic = dynamic
    }
}

public enum VariableHint {
    /// One place variables come from, in the order Send looks: flow/local → environment → collection → globals.
    public struct Layer: Sendable {
        public var scope: String
        public var values: [EnvVariable]
        public init(_ scope: String, _ values: [EnvVariable]) { self.scope = scope; self.values = values }
    }

    /// The {{name}} that covers a UTF-16 offset of `text` (braces included), with its range.
    public static func token(at offset: Int, in text: String) -> (name: String, range: NSRange)? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where NSLocationInRange(offset, m.range) {
            let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : (name, m.range)
        }
        return nil
    }

    /// Where `name` comes from right now: the first layer that has it enabled; script rows are not variables.
    public static func info(_ name: String, layers: [Layer]) -> VariableInfo {
        if name.hasPrefix("$") {
            let sample = VariableStore.dynamic(String(name.dropFirst()))
            return VariableInfo(name: name, value: sample, scope: sample == nil ? "" : "Dynamic", dynamic: true)
        }
        for layer in layers {
            if let v = layer.values.last(where: { $0.enabled && !$0.type.isScript && $0.key == name }) {
                return VariableInfo(name: name, value: v.value, scope: layer.scope, secret: v.type == .secret)
            }
        }
        return VariableInfo(name: name, value: nil, scope: "")
    }

    private static let regex = try! NSRegularExpression(pattern: #"\{\{([^{}]+)\}\}"#)
}
