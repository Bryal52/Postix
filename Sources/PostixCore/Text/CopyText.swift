import Foundation

/// What the copy buttons put on the clipboard: the part of a request or response that is on screen, as text.
public enum CopyText {
    /// "Name: value" per line; switched-off rows are left out.
    public static func pairs(_ rows: [KV], separator: String = ": ") -> String {
        rows.filter { $0.enabled && !$0.key.isEmpty }.map { "\($0.key)\(separator)\($0.value)" }.joined(separator: "\n")
    }

    public static func headers(_ rows: [Header]) -> String {
        rows.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// The request body as the Body tab shows it.
    public static func body(_ b: RequestBody) -> String {
        switch b.mode {
        case .none: return ""
        case .raw: return b.raw
        case .urlencoded: return pairs(b.urlencoded, separator: "=")
        case .formData: return b.form.filter { $0.enabled && !$0.key.isEmpty }
            .map { "\($0.key)=\($0.isFile ? "@" : "")\($0.value)" }.joined(separator: "\n")
        case .binary: return b.binaryPath
        case .graphql: return b.graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? b.graphqlQuery : b.graphqlQuery + "\n\n" + b.graphqlVariables
        }
    }

    public static func cookies(_ list: [Cookie]) -> String {
        list.map { "\($0.name)=\($0.value); Domain=\($0.domain); Path=\($0.path)" }.joined(separator: "\n")
    }

    public static func tests(_ list: [TestResult]) -> String {
        list.map { t in
            let mark = t.skipped == true ? "SKIP" : (t.passed ? "PASS" : "FAIL")
            return "\(mark) \(t.name)\(t.error.map { " — \($0)" } ?? "")"
        }.joined(separator: "\n")
    }
}
