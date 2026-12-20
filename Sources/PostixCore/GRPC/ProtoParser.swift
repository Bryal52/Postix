import Foundation

/// Reads .proto source (proto2 / proto3) into a `ProtoSchema`. Options are read only where they change
/// the wire format or JSON names (`packed`, `json_name`, `map_entry`); everything else is skipped.
public enum ProtoParser {
    /// Loads `file` and everything it imports. Imports are looked up next to the file, then in `importPaths`,
    /// then among the well-known types built in (google/protobuf/*.proto). An import that can't be found is a
    /// warning, not an error: many only bring options (google/api/annotations.proto).
    public static func load(file: URL, importPaths: [URL] = []) throws -> ProtoSchema {
        let roots = [file.deletingLastPathComponent()] + importPaths
        let main = file.lastPathComponent
        return try load(main: main, source: try String(contentsOf: file, encoding: .utf8)) { name in
            for r in roots {
                let u = r.appendingPathComponent(name)
                if let s = try? String(contentsOf: u, encoding: .utf8) { return s }
            }
            return nil
        }
    }

    /// The same from text, with a resolver for imports (tests, pasted .proto).
    public static func load(main: String, source: String, resolve: (String) -> String? = { _ in nil }) throws -> ProtoSchema {
        var parsed: [ParsedFile] = []
        var warnings: [String] = []
        var queue: [(String, String)] = [(main, source)]
        var seen: Set<String> = [main]
        while !queue.isEmpty {
            let (name, src) = queue.removeFirst()
            let f: ParsedFile
            do { var parser = try Parser(name: name, source: src); f = try parser.parseFile() } catch let e as GrpcError { throw e } catch {
                throw GrpcError.schema("\(name): \(error.localizedDescription)")
            }
            parsed.append(f)
            for imp in f.imports where !seen.contains(imp) {
                seen.insert(imp)
                if let s = resolve(imp) ?? WellKnown.sources[imp] {
                    queue.append((imp, s))
                } else {
                    warnings.append("Import not found: \(imp)")
                }
            }
        }
        var schema = try link(parsed)
        schema.warnings += warnings
        return schema
    }

    // MARK: Parse tree

    final class ParsedFile {
        var name: String
        var package = ""
        var proto3 = false
        var imports: [String] = []
        var messages: [PMessage] = []
        var enums: [PEnum] = []
        var services: [PService] = []
        init(name: String) { self.name = name }
    }
    final class PMessage {
        var name: String
        var fields: [PField] = []
        var nested: [PMessage] = []
        var enums: [PEnum] = []
        var oneofs: [String] = []
        var isMapEntry = false
        init(name: String) { self.name = name }
    }
    struct PField {
        var name: String
        var number: Int
        var label: ProtoField.Label
        var type: String
        var oneof: Int?
        var proto3Optional = false
        var packed: Bool?
        var jsonName: String?
    }
    struct PEnum { var name: String; var values: [(name: String, number: Int)] }
    struct PService { var name: String; var methods: [(name: String, input: String, output: String, cs: Bool, ss: Bool)] }

    // MARK: Tokens

    enum Token: Equatable {
        case ident(String), number(String), string(String), symbol(Character)
    }

    struct Parser {
        let name: String
        var toks: [(Token, Int)] = []
        var i = 0

        init(name: String, source: String) throws {
            self.name = name
            toks = try Self.tokenize(source)
        }

        static func tokenize(_ s: String) throws -> [(Token, Int)] {
            var out: [(Token, Int)] = []
            let c = Array(s.unicodeScalars)
            var i = 0, line = 1
            func isIdent(_ u: Unicode.Scalar) -> Bool { CharacterSet.alphanumerics.contains(u) || u == "_" || u == "." }
            while i < c.count {
                let u = c[i]
                if u == "\n" { line += 1; i += 1; continue }
                if CharacterSet.whitespaces.contains(u) || u == "\r" { i += 1; continue }
                if u == "/" && i + 1 < c.count && c[i + 1] == "/" { while i < c.count && c[i] != "\n" { i += 1 }; continue }
                if u == "/" && i + 1 < c.count && c[i + 1] == "*" {
                    i += 2
                    while i + 1 < c.count && !(c[i] == "*" && c[i + 1] == "/") { if c[i] == "\n" { line += 1 }; i += 1 }
                    i += 2; continue
                }
                if u == "\"" || u == "'" {
                    let q = u; i += 1
                    var str = ""
                    while i < c.count && c[i] != q {
                        if c[i] == "\\" && i + 1 < c.count {
                            i += 1
                            switch c[i] { case "n": str += "\n"; case "t": str += "\t"; case "r": str += "\r"; default: str.unicodeScalars.append(c[i]) }
                        } else { str.unicodeScalars.append(c[i]) }
                        i += 1
                    }
                    guard i < c.count else { throw GrpcError.schema("line \(line): unterminated string") }
                    i += 1
                    // Adjacent strings join, as in C.
                    if case .string(let prev)? = out.last?.0 { out[out.count - 1].0 = .string(prev + str) } else { out.append((.string(str), line)) }
                    continue
                }
                if CharacterSet.decimalDigits.contains(u) || (u == "-" && i + 1 < c.count && CharacterSet.decimalDigits.contains(c[i + 1])) {
                    var n = String(u); i += 1
                    while i < c.count && (CharacterSet.alphanumerics.contains(c[i]) || c[i] == "." || ((c[i] == "+" || c[i] == "-") && (n.last == "e" || n.last == "E"))) {
                        n.unicodeScalars.append(c[i]); i += 1
                    }
                    out.append((.number(n), line)); continue
                }
                if CharacterSet.letters.contains(u) || u == "_" || u == "." {
                    var n = ""
                    while i < c.count && isIdent(c[i]) { n.unicodeScalars.append(c[i]); i += 1 }
                    out.append((.ident(n), line)); continue
                }
                out.append((.symbol(Character(u)), line)); i += 1
            }
            return out
        }

        var line: Int { i < toks.count ? toks[i].1 : (toks.last?.1 ?? 1) }
        func fail(_ s: String) -> GrpcError { .schema("\(name), line \(line): \(s)") }
        var peek: Token? { i < toks.count ? toks[i].0 : nil }

        mutating func next() throws -> Token {
            guard i < toks.count else { throw fail("unexpected end of file") }
            defer { i += 1 }
            return toks[i].0
        }
        mutating func ident() throws -> String {
            guard case .ident(let s) = try next() else { i -= 1; throw fail("expected a name") }
            return s
        }
        mutating func expect(_ c: Character) throws {
            guard case .symbol(let s) = try next(), s == c else { i -= 1; throw fail("expected \"\(c)\"") }
        }
        mutating func accept(_ c: Character) -> Bool {
            if case .symbol(let s)? = peek, s == c { i += 1; return true }
            return false
        }
        mutating func acceptIdent(_ w: String) -> Bool {
            if case .ident(let s)? = peek, s == w { i += 1; return true }
            return false
        }
        mutating func int() throws -> Int {
            let t = try next()
            guard case .number(let n) = t else { i -= 1; throw fail("expected a number") }
            if n.lowercased().hasPrefix("0x") || n.lowercased().hasPrefix("-0x") {
                let neg = n.hasPrefix("-")
                guard let v = Int(n.dropFirst(neg ? 3 : 2), radix: 16) else { throw fail("bad number \(n)") }
                return neg ? -v : v
            }
            guard let v = Int(n) else { throw fail("bad number \(n)") }
            return v
        }
        /// Skips one statement up to its `;`, or a `{ … }` block.
        mutating func skipStatement() throws {
            var depth = 0
            while true {
                let t = try next()
                if case .symbol("{") = t { depth += 1 }
                if case .symbol("}") = t { depth -= 1; if depth == 0 { return } }
                if case .symbol(";") = t, depth == 0 { return }
            }
        }
        /// `[a = 1, (custom).x = { … }]` → the plain ones we care about.
        mutating func fieldOptions() throws -> [String: String] {
            var out: [String: String] = [:]
            guard accept("[") else { return out }
            while true {
                var key = ""
                if accept("(") { key = "(" + (try ident()) + ")"; try expect(")") }
                if case .ident(let s)? = peek { key += s; i += 1 }
                try expect("=")
                var value = ""
                switch try next() {
                case .ident(let s), .number(let s), .string(let s): value = s
                case .symbol("{"):
                    i -= 1
                    var depth = 0
                    repeat {
                        let t = try next()
                        if case .symbol("{") = t { depth += 1 }
                        if case .symbol("}") = t { depth -= 1 }
                    } while depth > 0
                case .symbol(let c): throw fail("unexpected \"\(c)\" in options")
                }
                out[key] = value
                if accept(",") { continue }
                try expect("]")
                return out
            }
        }

        // MARK: Grammar

        mutating func parseFile() throws -> ParsedFile {
            let f = ParsedFile(name: name)
            while let t = peek {
                guard case .ident(let w) = t else {
                    if accept(";") { continue }
                    throw fail("unexpected symbol")
                }
                switch w {
                case "syntax":
                    i += 1; try expect("=")
                    guard case .string(let s) = try next() else { throw fail("expected syntax string") }
                    f.proto3 = s == "proto3"
                    try expect(";")
                case "edition":
                    i += 1; try skipStatement(); f.proto3 = true
                case "package":
                    i += 1; f.package = try ident(); try expect(";")
                case "import":
                    i += 1
                    _ = acceptIdent("public") || acceptIdent("weak")
                    guard case .string(let s) = try next() else { throw fail("expected import path") }
                    f.imports.append(s); try expect(";")
                case "option", "extend": i += 1; try skipStatement()
                case "message": i += 1; f.messages.append(try message(proto3: f.proto3))
                case "enum": i += 1; f.enums.append(try enumeration())
                case "service": i += 1; f.services.append(try service())
                default: throw fail("unexpected \"\(w)\"")
                }
            }
            return f
        }

        mutating func message(proto3: Bool) throws -> PMessage {
            let m = PMessage(name: try ident())
            try expect("{")
            try body(m, proto3: proto3, oneof: nil)
            return m
        }

        mutating func body(_ m: PMessage, proto3: Bool, oneof: Int?) throws {
            while !accept("}") {
                if accept(";") { continue }
                let w = try ident()
                switch w {
                case "message" where oneof == nil: m.nested.append(try message(proto3: proto3))
                case "enum" where oneof == nil: m.enums.append(try enumeration())
                case "option", "reserved", "extensions", "extend": try skipStatement()
                case "oneof" where oneof == nil:
                    let n = try ident()
                    m.oneofs.append(n)
                    try expect("{")
                    try body(m, proto3: proto3, oneof: m.oneofs.count - 1)
                case "map":
                    try expect("<")
                    let k = try ident(); try expect(",")
                    let v = try ident(); try expect(">")
                    let n = try ident(); try expect("=")
                    let num = try int()
                    let opts = try fieldOptions()
                    try expect(";")
                    let entry = PMessage(name: Self.camel(n) + "Entry")
                    entry.isMapEntry = true
                    entry.fields = [PField(name: "key", number: 1, label: .optional, type: k),
                                    PField(name: "value", number: 2, label: .optional, type: v)]
                    m.nested.append(entry)
                    m.fields.append(PField(name: n, number: num, label: .repeated, type: entry.name, jsonName: opts["json_name"]))
                case "group": throw fail("groups are not supported")
                default:
                    var label: ProtoField.Label = .optional, type = w, p3opt = false
                    if w == "repeated" { label = .repeated; type = try ident() }
                    else if w == "required" { label = .required; type = try ident() }
                    else if w == "optional" { type = try ident(); p3opt = proto3 }
                    let n = try ident()
                    try expect("=")
                    let num = try int()
                    let opts = try fieldOptions()
                    try expect(";")
                    var f = PField(name: n, number: num, label: label, type: type, oneof: oneof, jsonName: opts["json_name"])
                    f.proto3Optional = p3opt
                    if let p = opts["packed"] { f.packed = p == "true" }
                    if p3opt { m.oneofs.append("_" + n); f.oneof = m.oneofs.count - 1 }
                    m.fields.append(f)
                }
            }
        }

        static func camel(_ s: String) -> String {
            ProtoField.jsonName(s).prefix(1).uppercased() + ProtoField.jsonName(s).dropFirst()
        }

        mutating func enumeration() throws -> PEnum {
            var e = PEnum(name: try ident(), values: [])
            try expect("{")
            while !accept("}") {
                if accept(";") { continue }
                let w = try ident()
                if w == "option" || w == "reserved" { try skipStatement(); continue }
                try expect("=")
                let n = try int()
                _ = try fieldOptions()
                try expect(";")
                e.values.append((w, n))
            }
            return e
        }

        mutating func service() throws -> PService {
            var s = PService(name: try ident(), methods: [])
            try expect("{")
            while !accept("}") {
                if accept(";") { continue }
                let w = try ident()
                if w != "rpc" { try skipStatement(); continue }
                let n = try ident()
                try expect("(")
                let cs = acceptIdent("stream")
                let input = try ident()
                try expect(")")
                guard acceptIdent("returns") else { throw fail("expected \"returns\"") }
                try expect("(")
                let ss = acceptIdent("stream")
                let output = try ident()
                try expect(")")
                if case .symbol("{")? = peek { try skipStatement() } else { try expect(";") }
                s.methods.append((n, input, output, cs, ss))
            }
            return s
        }
    }

    // MARK: Linking: full names and type references

    static let scalars: [String: ProtoField.Kind] = [
        "double": .double, "float": .float, "int64": .int64, "uint64": .uint64, "int32": .int32, "fixed64": .fixed64,
        "fixed32": .fixed32, "bool": .bool, "string": .string, "bytes": .bytes, "uint32": .uint32, "sfixed32": .sfixed32,
        "sfixed64": .sfixed64, "sint32": .sint32, "sint64": .sint64,
    ]

    static func link(_ files: [ParsedFile]) throws -> ProtoSchema {
        var messageNames: Set<String> = [], enumNames: Set<String> = []
        func collect(_ m: PMessage, _ scope: String) {
            let full = scope.isEmpty ? m.name : scope + "." + m.name
            messageNames.insert(full)
            for n in m.nested { collect(n, full) }
            for e in m.enums { enumNames.insert(full + "." + e.name) }
        }
        for f in files {
            for m in f.messages { collect(m, f.package) }
            for e in f.enums { enumNames.insert(f.package.isEmpty ? e.name : f.package + "." + e.name) }
        }
        /// Protobuf scoping: innermost scope first, then outwards.
        func resolve(_ t: String, scope: String) -> String? {
            if t.hasPrefix(".") { let a = String(t.dropFirst()); return messageNames.contains(a) || enumNames.contains(a) ? a : nil }
            var parts = scope.split(separator: ".").map(String.init)
            while true {
                let cand = (parts + [t]).joined(separator: ".")
                if messageNames.contains(cand) || enumNames.contains(cand) { return cand }
                if parts.isEmpty { return nil }
                parts.removeLast()
            }
        }

        var s = ProtoSchema()
        func add(_ m: PMessage, _ scope: String, proto3: Bool) throws {
            let full = scope.isEmpty ? m.name : scope + "." + m.name
            var pm = ProtoMessage(fullName: full, fields: [], oneofs: m.oneofs, isMapEntry: m.isMapEntry)
            for f in m.fields {
                var kind: ProtoField.Kind, typeName: String?
                if let k = scalars[f.type] { kind = k } else {
                    guard let r = resolve(f.type, scope: full) else { throw GrpcError.schema("Unknown type \"\(f.type)\" in \(full).\(f.name)") }
                    typeName = r
                    kind = messageNames.contains(r) ? .message : .enumeration
                }
                var pf = ProtoField(name: f.name, jsonName: f.jsonName ?? ProtoField.jsonName(f.name), number: f.number, label: f.label,
                                    kind: kind, typeName: typeName, oneof: f.oneof, proto3Optional: f.proto3Optional, packed: false)
                pf.packed = f.label == .repeated && pf.packable && (f.packed ?? proto3)
                pm.fields.append(pf)
            }
            s.messages[full] = pm
            for n in m.nested { try add(n, full, proto3: proto3) }
            for e in m.enums { s.enums[full + "." + e.name] = ProtoEnum(fullName: full + "." + e.name, values: e.values) }
        }
        for f in files {
            s.files.append(f.name)
            for m in f.messages { try add(m, f.package, proto3: f.proto3) }
            for e in f.enums {
                let full = f.package.isEmpty ? e.name : f.package + "." + e.name
                s.enums[full] = ProtoEnum(fullName: full, values: e.values)
            }
            for sv in f.services {
                let full = f.package.isEmpty ? sv.name : f.package + "." + sv.name
                var svc = ProtoService(fullName: full, methods: [])
                for m in sv.methods {
                    guard let i = resolve(m.input, scope: full), messageNames.contains(i) else { throw GrpcError.schema("Unknown type \"\(m.input)\" in rpc \(m.name)") }
                    guard let o = resolve(m.output, scope: full), messageNames.contains(o) else { throw GrpcError.schema("Unknown type \"\(m.output)\" in rpc \(m.name)") }
                    svc.methods.append(ProtoMethod(service: full, name: m.name, input: i, output: o, clientStreaming: m.cs, serverStreaming: m.ss))
                }
                s.services.append(svc)
            }
        }
        return s
    }

    /// The google/protobuf types most APIs use, so their imports work with no files around.
    enum WellKnown {
        static let sources: [String: String] = [
            "google/protobuf/empty.proto": "syntax = \"proto3\"; package google.protobuf; message Empty {}",
            "google/protobuf/timestamp.proto": "syntax = \"proto3\"; package google.protobuf; message Timestamp { int64 seconds = 1; int32 nanos = 2; }",
            "google/protobuf/duration.proto": "syntax = \"proto3\"; package google.protobuf; message Duration { int64 seconds = 1; int32 nanos = 2; }",
            "google/protobuf/field_mask.proto": "syntax = \"proto3\"; package google.protobuf; message FieldMask { repeated string paths = 1; }",
            "google/protobuf/any.proto": "syntax = \"proto3\"; package google.protobuf; message Any { string type_url = 1; bytes value = 2; }",
            "google/protobuf/struct.proto": """
                syntax = "proto3"; package google.protobuf;
                message Struct { map<string, Value> fields = 1; }
                message Value { oneof kind { NullValue null_value = 1; double number_value = 2; string string_value = 3; bool bool_value = 4; Struct struct_value = 5; ListValue list_value = 6; } }
                enum NullValue { NULL_VALUE = 0; }
                message ListValue { repeated Value values = 1; }
                """,
            "google/protobuf/wrappers.proto": """
                syntax = "proto3"; package google.protobuf;
                message DoubleValue { double value = 1; } message FloatValue { float value = 1; }
                message Int64Value { int64 value = 1; } message UInt64Value { uint64 value = 1; }
                message Int32Value { int32 value = 1; } message UInt32Value { uint32 value = 1; }
                message BoolValue { bool value = 1; } message StringValue { string value = 1; } message BytesValue { bytes value = 1; }
                """,
        ]
    }
}
