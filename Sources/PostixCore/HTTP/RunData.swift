import Foundation

/// One row of a Collection Runner data file: `{{column}}` values and what pm.iterationData returns.
public struct RunDataRow: Equatable, Sendable {
    /// Text values for {{variables}}: numbers and booleans as written, objects and arrays as JSON.
    public var values: [String: String]
    /// The row as a JSON object for scripts (JSON files keep their types; CSV cells are strings).
    public var json: String
    /// Column order, for previews.
    public var keys: [String]

    public init(values: [String: String], json: String, keys: [String]) { self.values = values; self.json = json; self.keys = keys }
}

public enum RunDataError: Error, LocalizedError, Equatable {
    case empty
    case notArray
    case notObject(Int)
    case badJSON(String)
    case badCSV(String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "The data file has no rows"
        case .notArray: return "A JSON data file must be an array of objects: [{\"name\": \"value\"}, …]"
        case .notObject(let i): return "Row \(i + 1) of the JSON data file is not an object"
        case .badJSON(let m): return "The JSON data file can't be read: \(m)"
        case .badCSV(let m): return "The CSV data file can't be read: \(m)"
        }
    }
}

/// CSV (RFC 4180, first line = column names) or JSON (array of objects), as Postman's Runner reads them.
public enum RunData {
    public static func load(_ url: URL) throws -> [RunDataRow] {
        try parse(try Data(contentsOf: url), fileName: url.lastPathComponent)
    }

    public static func parse(_ data: Data, fileName: String) throws -> [RunDataRow] {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = fileName.lowercased().hasSuffix(".json") || (!fileName.lowercased().hasSuffix(".csv") && (trimmed.hasPrefix("[") || trimmed.hasPrefix("{")))
        let rows = isJSON ? try json(trimmed) : try csv(text)
        if rows.isEmpty { throw RunDataError.empty }
        return rows
    }

    // MARK: JSON

    static func json(_ source: String) throws -> [RunDataRow] {
        let any: Any
        do { any = try JSONSerialization.jsonObject(with: Data(source.utf8), options: [.fragmentsAllowed]) }
        catch { throw RunDataError.badJSON((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription) }
        guard let list = any as? [Any] else { throw RunDataError.notArray }
        return try list.enumerated().map { i, item in
            guard let o = item as? [String: Any] else { throw RunDataError.notObject(i) }
            var values: [String: String] = [:]
            for (k, v) in o { values[k] = text(of: v) }
            let raw = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return RunDataRow(values: values, json: raw, keys: o.keys.sorted())
        }
    }

    static func text(of v: Any) -> String {
        switch v {
        case let s as String: return s
        case is NSNull: return ""
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        default:
            return (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    // MARK: CSV

    /// RFC 4180: quoted fields may hold commas, quotes ("") and line breaks; CRLF or LF; the first record names the columns.
    public static func records(_ text: String) throws -> [[String]] {
        var records: [[String]] = []
        var field = "", record: [String] = []
        var inQuotes = false, quotedField = false, afterQuote = false
        var it = Array(text.unicodeScalars).makeIterator()
        var pending: Unicode.Scalar?
        func next() -> Unicode.Scalar? { if let p = pending { pending = nil; return p }; return it.next() }
        func endField() { record.append(field); field = ""; quotedField = false; afterQuote = false }
        func endRecord() { endField(); records.append(record); record = [] }
        while let c = next() {
            if inQuotes {
                if c == "\"" {
                    if let n = next() {
                        if n == "\"" { field.unicodeScalars.append("\"") } else { inQuotes = false; afterQuote = true; pending = n }
                    } else { inQuotes = false; afterQuote = true }
                } else { field.unicodeScalars.append(c) }
                continue
            }
            switch c {
            case ",": endField()
            case "\r":
                if let n = next(), n != "\n" { pending = n }
                endRecord()
            case "\n": endRecord()
            case "\"" where field.isEmpty && !quotedField: inQuotes = true; quotedField = true
            default:
                if afterQuote, c != " " { throw RunDataError.badCSV("text after a closing quote in line \(records.count + 1)") }
                if !afterQuote { field.unicodeScalars.append(c) }
            }
        }
        if inQuotes { throw RunDataError.badCSV("a quoted field is not closed") }
        if !field.isEmpty || !record.isEmpty || quotedField { endRecord() }
        // Blank lines carry no data
        return records.filter { !($0.count == 1 && $0[0].isEmpty) }
    }

    static func csv(_ text: String) throws -> [RunDataRow] {
        let recs = try records(text)
        guard let header = recs.first else { throw RunDataError.empty }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces) }
        return recs.dropFirst().map { r in
            var values: [String: String] = [:], keys: [String] = []
            for (i, name) in names.enumerated() where !name.isEmpty {
                values[name] = i < r.count ? r[i] : ""
                keys.append(name)
            }
            let raw = (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return RunDataRow(values: values, json: raw, keys: keys)
        }
    }
}
