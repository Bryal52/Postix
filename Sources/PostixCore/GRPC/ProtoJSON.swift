import Foundation

/// JSON ⇄ protobuf binary for a message type, following the proto3 JSON mapping: lowerCamel or original
/// field names, int64 as strings, enums by name, bytes as base64, and the well-known types
/// (Timestamp, Duration, wrappers, Struct/Value/ListValue, Empty, FieldMask, Any).
public struct ProtoJSON {
    public let schema: ProtoSchema
    public init(schema: ProtoSchema) { self.schema = schema }

    // MARK: JSON → binary

    public func encode(json text: String, as type: String) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: Any
        if trimmed.isEmpty { value = [String: Any]() } else {
            do { value = try JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]) }
            catch { throw GrpcError.json("The message is not valid JSON: \(Self.jsonProblem(error))") }
        }
        return try encode(value, as: type, path: "")
    }

    static func jsonProblem(_ e: Error) -> String {
        (e as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? e.localizedDescription
    }

    func message(_ type: String) throws -> ProtoMessage {
        guard let m = schema.messages[type] else { throw GrpcError.schema("Unknown message type \(type)") }
        return m
    }

    public func encode(_ value: Any, as type: String, path: String) throws -> Data {
        if let wkt = try encodeWellKnown(value, type: type, path: path) { return wkt }
        let m = try message(type)
        guard let obj = value as? [String: Any] else { throw GrpcError.json("\(where_(path, type)) must be a JSON object") }
        var out = Data()
        var oneofSet: [Int: String] = [:]
        // Fields in number order, so the same JSON gives the same bytes.
        let pairs = try obj.map { key, v -> (ProtoField, Any) in
            guard let f = m.field(named: key) else {
                throw GrpcError.json("Unknown field \"\(key)\" in \(m.fullName)\(path.isEmpty ? "" : " at \(path)"). Fields: \(m.fields.map(\.jsonName).joined(separator: ", "))")
            }
            return (f, v)
        }.sorted { $0.0.number < $1.0.number }
        for (f, v) in pairs {
            let p = path.isEmpty ? f.jsonName : path + "." + f.jsonName
            if v is NSNull && !(f.typeName == "google.protobuf.Value") { continue }
            if let o = f.oneof, !f.proto3Optional {
                if let other = oneofSet[o] { throw GrpcError.json("\(p): only one of \(other) and \(f.jsonName) can be set (oneof \(m.oneofs[o]))") }
                oneofSet[o] = f.jsonName
            }
            try field(f, v, path: p, into: &out)
        }
        return out
    }

    func where_(_ path: String, _ type: String) -> String { path.isEmpty ? "The message (\(type))" : path }

    func field(_ f: ProtoField, _ v: Any, path: String, into out: inout Data) throws {
        if f.isRepeated, let entryType = f.typeName, schema.messages[entryType]?.isMapEntry == true {
            guard let obj = v as? [String: Any] else { throw GrpcError.json("\(path) must be a JSON object (map)") }
            let entry = try message(entryType)
            for (k, val) in obj.sorted(by: { $0.key < $1.key }) {
                var e = Data()
                try single(entry.fields[0], mapKey(k, entry.fields[0], path: path), path: path + "[\"\(k)\"]", into: &e)
                try single(entry.fields[1], val, path: path + "[\"\(k)\"]", into: &e)
                ProtoWire.bytes(f.number, e, into: &out)
            }
            return
        }
        if f.isRepeated {
            guard let arr = v as? [Any] else { throw GrpcError.json("\(path) must be an array") }
            if f.packed {
                var packed = Data()
                for (i, x) in arr.enumerated() { try scalar(f, x, path: "\(path)[\(i)]", into: &packed) }
                if !arr.isEmpty { ProtoWire.bytes(f.number, packed, into: &out) }
            } else {
                for (i, x) in arr.enumerated() { try single(f, x, path: "\(path)[\(i)]", into: &out) }
            }
            return
        }
        try single(f, v, path: path, into: &out)
    }

    func mapKey(_ k: String, _ f: ProtoField, path: String) throws -> Any {
        switch f.kind {
        case .string: return k
        case .bool:
            guard k == "true" || k == "false" else { throw GrpcError.json("\(path): map key \"\(k)\" must be true or false") }
            return k == "true"
        default: return k   // numbers are accepted as strings below
        }
    }

    /// One value with its tag.
    func single(_ f: ProtoField, _ v: Any, path: String, into out: inout Data) throws {
        switch f.kind {
        case .message, .group:
            ProtoWire.bytes(f.number, try encode(v, as: f.typeName ?? "", path: path), into: &out)
        case .string:
            guard let s = v as? String else { throw GrpcError.json("\(path) must be a string") }
            ProtoWire.bytes(f.number, Data(s.utf8), into: &out)
        case .bytes:
            ProtoWire.bytes(f.number, try Self.base64(v, path: path), into: &out)
        default:
            ProtoWire.tag(f.number, Self.wireType(f.kind), into: &out)
            try scalar(f, v, path: path, into: &out)
        }
    }

    static func wireType(_ k: ProtoField.Kind) -> Int {
        switch k {
        case .double, .fixed64, .sfixed64: return 1
        case .float, .fixed32, .sfixed32: return 5
        case .string, .bytes, .message: return 2
        case .group: return 3
        default: return 0
        }
    }

    /// The value alone (no tag): numbers, bools, enums.
    func scalar(_ f: ProtoField, _ v: Any, path: String, into out: inout Data) throws {
        switch f.kind {
        case .bool:
            guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw GrpcError.json("\(path) must be true or false") }
            ProtoWire.varint(n.boolValue ? 1 : 0, into: &out)
        case .enumeration:
            let e = schema.enums[f.typeName ?? ""]
            if let s = v as? String {
                guard let n = e?.number(s) else {
                    throw GrpcError.json("\(path): \"\(s)\" is not a value of \(f.typeName ?? "the enum"). Values: \(e?.values.map(\.name).joined(separator: ", ") ?? "")")
                }
                ProtoWire.varint(UInt64(bitPattern: Int64(n)), into: &out)
            } else {
                ProtoWire.varint(UInt64(bitPattern: Int64(try Self.int(v, path: path, min: Int64(Int32.min), max: Int64(Int32.max)))), into: &out)
            }
        case .int32: ProtoWire.varint(UInt64(bitPattern: Int64(try Self.int(v, path: path, min: Int64(Int32.min), max: Int64(Int32.max)))), into: &out)
        case .int64: ProtoWire.varint(UInt64(bitPattern: try Self.int(v, path: path, min: .min, max: .max)), into: &out)
        case .uint32: ProtoWire.varint(try Self.uint(v, path: path, max: UInt64(UInt32.max)), into: &out)
        case .uint64: ProtoWire.varint(try Self.uint(v, path: path, max: .max), into: &out)
        case .sint32: ProtoWire.varint(ProtoWire.zigzag32(Int32(try Self.int(v, path: path, min: Int64(Int32.min), max: Int64(Int32.max)))), into: &out)
        case .sint64: ProtoWire.varint(ProtoWire.zigzag64(try Self.int(v, path: path, min: .min, max: .max)), into: &out)
        case .fixed32: Self.le32(UInt32(try Self.uint(v, path: path, max: UInt64(UInt32.max))), into: &out)
        case .sfixed32: Self.le32(UInt32(bitPattern: Int32(try Self.int(v, path: path, min: Int64(Int32.min), max: Int64(Int32.max)))), into: &out)
        case .fixed64: Self.le64(try Self.uint(v, path: path, max: .max), into: &out)
        case .sfixed64: Self.le64(UInt64(bitPattern: try Self.int(v, path: path, min: .min, max: .max)), into: &out)
        case .float: Self.le32(Float(try Self.double(v, path: path)).bitPattern, into: &out)
        case .double: Self.le64(try Self.double(v, path: path).bitPattern, into: &out)
        default: throw GrpcError.json("\(path): \(f.kind.rawValue) can't be packed")
        }
    }

    static func le32(_ v: UInt32, into out: inout Data) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    static func le64(_ v: UInt64, into out: inout Data) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }

    static func int(_ v: Any, path: String, min: Int64, max: Int64) throws -> Int64 {
        var r: Int64?
        if let s = v as? String { r = Int64(s.trimmingCharacters(in: .whitespaces)) ?? Double(s).flatMap { $0.rounded() == $0 ? Int64(exactly: $0) : nil } }
        else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            if d.rounded() == d { r = n.int64Value; if Double(r!) != d && abs(d) < 9e15 { r = nil } }
        }
        guard let x = r else { throw GrpcError.json("\(path) must be a whole number") }
        guard x >= min && x <= max else { throw GrpcError.json("\(path): \(x) is out of range") }
        return x
    }
    static func uint(_ v: Any, path: String, max: UInt64) throws -> UInt64 {
        var r: UInt64?
        if let s = v as? String { r = UInt64(s.trimmingCharacters(in: .whitespaces)) }
        else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue >= 0, n.doubleValue.rounded() == n.doubleValue { r = n.uint64Value }
        guard let x = r else { throw GrpcError.json("\(path) must be a whole number ≥ 0") }
        guard x <= max else { throw GrpcError.json("\(path): \(x) is out of range") }
        return x
    }
    static func double(_ v: Any, path: String) throws -> Double {
        if let s = v as? String {
            switch s { case "NaN": return .nan; case "Infinity": return .infinity; case "-Infinity": return -.infinity; default: break }
            if let d = Double(s) { return d }
        } else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        throw GrpcError.json("\(path) must be a number")
    }
    static func base64(_ v: Any, path: String) throws -> Data {
        guard var s = v as? String else { throw GrpcError.json("\(path) must be a base64 string") }
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s) else { throw GrpcError.json("\(path) is not valid base64") }
        return d
    }

    // MARK: Well-known types, JSON → binary

    func encodeWellKnown(_ v: Any, type: String, path: String) throws -> Data? {
        var out = Data()
        switch type {
        case "google.protobuf.Timestamp":
            guard let s = v as? String, let (sec, nanos) = Self.parseTimestamp(s) else {
                throw GrpcError.json("\(where_(path, type)) must be an RFC 3339 time like \"2026-12-17T10:00:00Z\"")
            }
            if sec != 0 { ProtoWire.tag(1, 0, into: &out); ProtoWire.varint(UInt64(bitPattern: sec), into: &out) }
            if nanos != 0 { ProtoWire.tag(2, 0, into: &out); ProtoWire.varint(UInt64(bitPattern: Int64(nanos)), into: &out) }
            return out
        case "google.protobuf.Duration":
            guard let s = v as? String, s.hasSuffix("s"), let d = Decimal(string: String(s.dropLast())) else {
                throw GrpcError.json("\(where_(path, type)) must be a duration like \"1.5s\"")
            }
            let total = NSDecimalNumber(decimal: d).doubleValue
            let sec = Int64(total), nanos = Int32(((total - Double(sec)) * 1e9).rounded())
            if sec != 0 { ProtoWire.tag(1, 0, into: &out); ProtoWire.varint(UInt64(bitPattern: sec), into: &out) }
            if nanos != 0 { ProtoWire.tag(2, 0, into: &out); ProtoWire.varint(UInt64(bitPattern: Int64(nanos)), into: &out) }
            return out
        case "google.protobuf.FieldMask":
            guard let s = v as? String else { throw GrpcError.json("\(where_(path, type)) must be a string like \"a,b.c\"") }
            for p in s.split(separator: ",") where !p.isEmpty {
                let snake = p.reduce(into: "") { r, c in r += c.isUppercase ? "_" + c.lowercased() : String(c) }
                ProtoWire.bytes(1, Data(snake.utf8), into: &out)
            }
            return out
        case "google.protobuf.Empty":
            guard v is [String: Any] else { throw GrpcError.json("\(where_(path, type)) must be {}") }
            return out
        case "google.protobuf.Struct":
            guard let o = v as? [String: Any] else { throw GrpcError.json("\(where_(path, type)) must be a JSON object") }
            for (k, x) in o.sorted(by: { $0.key < $1.key }) {
                var e = Data()
                ProtoWire.bytes(1, Data(k.utf8), into: &e)
                ProtoWire.bytes(2, try structValue(x, path: path + "." + k), into: &e)
                ProtoWire.bytes(1, e, into: &out)
            }
            return out
        case "google.protobuf.Value":
            return try structValue(v, path: path)
        case "google.protobuf.ListValue":
            guard let a = v as? [Any] else { throw GrpcError.json("\(where_(path, type)) must be an array") }
            for (i, x) in a.enumerated() { ProtoWire.bytes(1, try structValue(x, path: "\(path)[\(i)]"), into: &out) }
            return out
        case "google.protobuf.Any":
            guard var o = v as? [String: Any], let url = o.removeValue(forKey: "@type") as? String else {
                throw GrpcError.json("\(where_(path, type)) needs \"@type\": \"type.googleapis.com/<message>\"")
            }
            let inner = String(url.split(separator: "/").last ?? "")
            guard schema.messages[inner] != nil else { throw GrpcError.json("\(path): unknown @type \(inner) — load its .proto") }
            let payload = Self.isWellKnownScalar(inner) ? try encode(o["value"] ?? NSNull(), as: inner, path: path) : try encode(o, as: inner, path: path)
            ProtoWire.bytes(1, Data(url.utf8), into: &out)
            ProtoWire.bytes(2, payload, into: &out)
            return out
        default:
            if let kind = Self.wrappers[type] {
                if v is NSNull { return out }
                let f = ProtoField(name: "value", jsonName: "value", number: 1, label: .optional, kind: kind, typeName: nil, packed: false)
                try single(f, v, path: path, into: &out)
                return out
            }
            return nil
        }
    }

    static func isWellKnownScalar(_ t: String) -> Bool {
        wrappers[t] != nil || ["google.protobuf.Timestamp", "google.protobuf.Duration", "google.protobuf.FieldMask",
                               "google.protobuf.Value", "google.protobuf.Struct", "google.protobuf.ListValue"].contains(t)
    }

    static let wrappers: [String: ProtoField.Kind] = [
        "google.protobuf.DoubleValue": .double, "google.protobuf.FloatValue": .float, "google.protobuf.Int64Value": .int64,
        "google.protobuf.UInt64Value": .uint64, "google.protobuf.Int32Value": .int32, "google.protobuf.UInt32Value": .uint32,
        "google.protobuf.BoolValue": .bool, "google.protobuf.StringValue": .string, "google.protobuf.BytesValue": .bytes,
    ]

    func structValue(_ v: Any, path: String) throws -> Data {
        var out = Data()
        switch v {
        case is NSNull: ProtoWire.tag(1, 0, into: &out); ProtoWire.varint(0, into: &out)
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): ProtoWire.tag(4, 0, into: &out); ProtoWire.varint(n.boolValue ? 1 : 0, into: &out)
        case let n as NSNumber: ProtoWire.tag(2, 1, into: &out); Self.le64(n.doubleValue.bitPattern, into: &out)
        case let s as String: ProtoWire.bytes(3, Data(s.utf8), into: &out)
        case let o as [String: Any]: ProtoWire.bytes(5, try encodeWellKnown(o, type: "google.protobuf.Struct", path: path) ?? Data(), into: &out)
        case let a as [Any]: ProtoWire.bytes(6, try encodeWellKnown(a, type: "google.protobuf.ListValue", path: path) ?? Data(), into: &out)
        default: throw GrpcError.json("\(path): unsupported JSON value")
        }
        return out
    }

    static func parseTimestamp(_ s: String) -> (Int64, Int32)? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        // Split fractional seconds ourselves: ISO8601DateFormatter keeps only milliseconds.
        var main = s, nanos: Int32 = 0
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let frac = String(s[s.index(after: dot)..<end])
            guard !frac.isEmpty, frac.count <= 9, frac.allSatisfy(\.isNumber) else { return nil }
            nanos = Int32(frac.padding(toLength: 9, withPad: "0", startingAt: 0)) ?? 0
            main = String(s[..<dot]) + String(s[end...])
        }
        guard let d = f.date(from: main) else { return nil }
        return (Int64(d.timeIntervalSince1970.rounded(.down)), nanos)
    }

    // MARK: Binary → JSON (pretty, fields in declaration order, defaults included)

    public func decode(_ data: Data, as type: String) throws -> String {
        let v = try decodeValue(data, as: type)
        return JSONText.render(v, indent: 0)
    }

    /// A JSON value tree keeping field order: `.object([(key, value)])`.
    public func decodeValue(_ data: Data, as type: String) throws -> JSONText {
        if let wkt = try decodeWellKnown(data, type: type) { return wkt }
        let m = try message(type)
        var values: [Int: [Any]] = [:]   // field number → raw values in wire order
        var r = ProtoWire.Reader(data)
        while !r.atEnd {
            let (num, wire) = try r.tag()
            guard let f = m.field(number: num) else { try r.skip(wire, field: num); continue }
            if f.packed || (f.isRepeated && f.packable && wire == 2) {
                if wire == 2 {
                    var p = ProtoWire.Reader(try r.lengthDelimited())
                    while !p.atEnd { values[num, default: []].append(try readScalar(f, &p)) }
                    continue
                }
            }
            switch wire {
            case 2 where f.kind == .message || f.kind == .string || f.kind == .bytes: values[num, default: []].append(try r.lengthDelimited())
            case 0, 1, 5: values[num, default: []].append(try readScalar(f, &r))
            default:
                try r.skip(wire, field: num)
            }
        }
        var obj: [(String, JSONText)] = []
        for f in m.fields {
            let raw = values[f.number] ?? []
            let inOneof = f.oneof != nil
            if f.isRepeated, let et = f.typeName, schema.messages[et]?.isMapEntry == true {
                let entry = try message(et)
                var pairs: [(String, JSONText)] = []
                for e in raw {
                    guard let d = e as? Data else { continue }
                    var keyText = "", value: JSONText?
                    var er = ProtoWire.Reader(d)
                    while !er.atEnd {
                        let (n, w) = try er.tag()
                        if n == 1 {
                            let kf = entry.fields[0]
                            let kv: Any = kf.kind == .string ? try er.lengthDelimited() : try readScalar(kf, &er)
                            keyText = keyString(try render(kf, kv))
                        } else if n == 2 {
                            let vf = entry.fields[1]
                            let vv: Any = (w == 2) ? try er.lengthDelimited() : try readScalar(vf, &er)
                            value = try render(vf, vv)
                        } else { try er.skip(w, field: n) }
                    }
                    let v: JSONText
                    if let value { v = value } else { v = try defaultValue(entry.fields[1]) }
                    pairs.append((keyText, v))
                }
                obj.append((f.jsonName, .object(pairs)))
            } else if f.isRepeated {
                obj.append((f.jsonName, .array(try raw.map { try render(f, $0) })))
            } else if let last = raw.last {
                var v: Any = last
                if f.kind == .message, raw.count > 1 { v = raw.compactMap { $0 as? Data }.reduce(Data(), +) }   // repeated occurrences merge
                obj.append((f.jsonName, try render(f, v)))
            } else if !inOneof {   // absent oneof members and proto3 `optional` stay out; everything else shows its default
                obj.append((f.jsonName, try defaultValue(f)))
            }
        }
        return .object(obj)
    }

    func keyString(_ v: JSONText) -> String {
        switch v { case .string(let s): return s; case .raw(let s): return s; default: return "" }
    }

    func readScalar(_ f: ProtoField, _ r: inout ProtoWire.Reader) throws -> Any {
        switch f.kind {
        case .double, .fixed64, .sfixed64: return try r.fixed64()
        case .float, .fixed32, .sfixed32: return try r.fixed32()
        case .string, .bytes, .message, .group: return try r.lengthDelimited()
        default: return try r.varint()
        }
    }

    func render(_ f: ProtoField, _ v: Any) throws -> JSONText {
        switch f.kind {
        case .message, .group: return try decodeValue(v as? Data ?? Data(), as: f.typeName ?? "")
        case .string: return .string(String(decoding: v as? Data ?? Data(), as: UTF8.self))
        case .bytes: return .string((v as? Data ?? Data()).base64EncodedString())
        case .bool: return .raw((v as? UInt64 ?? 0) != 0 ? "true" : "false")
        case .enumeration:
            let n = Int(Int32(truncatingIfNeeded: Int64(bitPattern: v as? UInt64 ?? 0)))
            if let name = schema.enums[f.typeName ?? ""]?.name(n) { return .string(name) }
            return .raw(String(n))
        case .int32: return .raw(String(Int32(truncatingIfNeeded: Int64(bitPattern: v as? UInt64 ?? 0))))
        case .uint32: return .raw(String(UInt32(truncatingIfNeeded: v as? UInt64 ?? 0)))
        case .int64: return .string(String(Int64(bitPattern: v as? UInt64 ?? 0)))
        case .uint64: return .string(String(v as? UInt64 ?? 0))
        case .sint32: return .raw(String(Int32(truncatingIfNeeded: ProtoWire.unzigzag(v as? UInt64 ?? 0))))
        case .sint64: return .string(String(ProtoWire.unzigzag(v as? UInt64 ?? 0)))
        case .fixed32: return .raw(String(v as? UInt32 ?? 0))
        case .sfixed32: return .raw(String(Int32(bitPattern: v as? UInt32 ?? 0)))
        case .fixed64: return .string(String(v as? UInt64 ?? 0))
        case .sfixed64: return .string(String(Int64(bitPattern: v as? UInt64 ?? 0)))
        case .float: return Self.number(Double(Float(bitPattern: v as? UInt32 ?? 0)), float: true)
        case .double: return Self.number(Double(bitPattern: v as? UInt64 ?? 0), float: false)
        }
    }

    static func number(_ d: Double, float: Bool) -> JSONText {
        if d.isNaN { return .string("NaN") }
        if d.isInfinite { return .string(d > 0 ? "Infinity" : "-Infinity") }
        if d.rounded() == d && abs(d) < 1e15 { return .raw(String(Int64(d))) }
        return .raw(float ? String(Float(d)) : String(d))
    }

    func defaultValue(_ f: ProtoField) throws -> JSONText {
        if f.isRepeated {
            if let t = f.typeName, schema.messages[t]?.isMapEntry == true { return .object([]) }
            return .array([])
        }
        switch f.kind {
        case .message, .group: return .raw("null")
        case .string, .bytes: return .string("")
        case .bool: return .raw("false")
        case .enumeration: return .string(schema.enums[f.typeName ?? ""]?.values.first?.name ?? "0")
        case .int64, .uint64, .sint64, .fixed64, .sfixed64: return .string("0")
        default: return .raw("0")
        }
    }

    func decodeWellKnown(_ d: Data, type: String) throws -> JSONText? {
        func fields() throws -> [Int: [Any]] {
            var r = ProtoWire.Reader(d), out: [Int: [Any]] = [:]
            while !r.atEnd {
                let (n, w) = try r.tag()
                switch w {
                case 0: out[n, default: []].append(try r.varint())
                case 1: out[n, default: []].append(try r.fixed64())
                case 2: out[n, default: []].append(try r.lengthDelimited())
                case 5: out[n, default: []].append(try r.fixed32())
                default: try r.skip(w, field: n)
                }
            }
            return out
        }
        switch type {
        case "google.protobuf.Timestamp":
            let f = try fields()
            let sec = Int64(bitPattern: f[1]?.last as? UInt64 ?? 0), nanos = Int32(truncatingIfNeeded: Int64(bitPattern: f[2]?.last as? UInt64 ?? 0))
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime]
            var s = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(sec)))
            if nanos != 0 {
                var frac = String(format: "%09d", nanos)
                while frac.hasSuffix("000") { frac.removeLast(3) }
                s = String(s.dropLast()) + "." + frac + "Z"
            }
            return .string(s)
        case "google.protobuf.Duration":
            let f = try fields()
            let sec = Int64(bitPattern: f[1]?.last as? UInt64 ?? 0), nanos = Int32(truncatingIfNeeded: Int64(bitPattern: f[2]?.last as? UInt64 ?? 0))
            if nanos == 0 { return .string("\(sec)s") }
            var frac = String(format: "%09d", abs(nanos))
            while frac.hasSuffix("000") { frac.removeLast(3) }
            return .string("\(sec == 0 && nanos < 0 ? "-" : "")\(sec).\(frac)s")
        case "google.protobuf.Empty": return .object([])
        case "google.protobuf.FieldMask":
            let f = try fields()
            let paths = (f[1] ?? []).compactMap { $0 as? Data }.map { String(decoding: $0, as: UTF8.self) }.map(ProtoField.jsonName)
            return .string(paths.joined(separator: ","))
        case "google.protobuf.Struct":
            let f = try fields()
            var pairs: [(String, JSONText)] = []
            for e in (f[1] ?? []).compactMap({ $0 as? Data }) {
                var r = ProtoWire.Reader(e), k = "", v: JSONText = .raw("null")
                while !r.atEnd {
                    let (n, w) = try r.tag()
                    if n == 1 { k = String(decoding: try r.lengthDelimited(), as: UTF8.self) }
                    else if n == 2 { v = try decodeWellKnown(try r.lengthDelimited(), type: "google.protobuf.Value") ?? .raw("null") }
                    else { try r.skip(w, field: n) }
                }
                pairs.append((k, v))
            }
            return .object(pairs.sorted { $0.0 < $1.0 })
        case "google.protobuf.ListValue":
            let f = try fields()
            return .array(try (f[1] ?? []).compactMap { $0 as? Data }.map { try decodeWellKnown($0, type: "google.protobuf.Value") ?? .raw("null") })
        case "google.protobuf.Value":
            let f = try fields()
            if f[1] != nil { return .raw("null") }
            if let n = f[2]?.last as? UInt64 { return Self.number(Double(bitPattern: n), float: false) }
            if let s = f[3]?.last as? Data { return .string(String(decoding: s, as: UTF8.self)) }
            if let b = f[4]?.last as? UInt64 { return .raw(b != 0 ? "true" : "false") }
            if let s = f[5]?.last as? Data { return try decodeWellKnown(s, type: "google.protobuf.Struct") }
            if let s = f[6]?.last as? Data { return try decodeWellKnown(s, type: "google.protobuf.ListValue") }
            return .raw("null")
        case "google.protobuf.Any":
            let f = try fields()
            let url = String(decoding: f[1]?.last as? Data ?? Data(), as: UTF8.self)
            let inner = String(url.split(separator: "/").last ?? "")
            let payload = f[2]?.last as? Data ?? Data()
            guard schema.messages[inner] != nil else {
                return .object([("@type", .string(url)), ("value", .string(payload.base64EncodedString()))])
            }
            let v = try decodeValue(payload, as: inner)
            if Self.isWellKnownScalar(inner) { return .object([("@type", .string(url)), ("value", v)]) }
            if case .object(let pairs) = v { return .object([("@type", .string(url))] + pairs) }
            return v
        default:
            if let kind = Self.wrappers[type] {
                let f = ProtoField(name: "value", jsonName: "value", number: 1, label: .optional, kind: kind, typeName: nil, packed: false)
                var r = ProtoWire.Reader(d), v: Any?
                while !r.atEnd {
                    let (n, w) = try r.tag()
                    if n == 1 { v = try readScalar(f, &r) } else { try r.skip(w, field: n) }
                }
                return v == nil ? try defaultValue(f) : try render(f, v!)
            }
            return nil
        }
    }

    // MARK: Example message

    /// A JSON message with every field filled with a sample value — the starting point in the editor.
    public func example(_ type: String, depth: Int = 0) -> String { JSONText.render(exampleValue(type, depth: depth), indent: 0) }

    func exampleValue(_ type: String, depth: Int) -> JSONText {
        switch type {
        case "google.protobuf.Timestamp": return .string("2026-01-01T00:00:00Z")
        case "google.protobuf.Duration": return .string("1s")
        case "google.protobuf.Empty": return .object([])
        case "google.protobuf.FieldMask": return .string("")
        case "google.protobuf.Struct": return .object([])
        case "google.protobuf.Value": return .raw("null")
        case "google.protobuf.ListValue": return .array([])
        case "google.protobuf.Any": return .object([("@type", .string("type.googleapis.com/"))])
        default: break
        }
        if let k = Self.wrappers[type] { return sample(ProtoField(name: "v", jsonName: "v", number: 1, label: .optional, kind: k, typeName: nil, packed: false), depth: depth) }
        guard let m = schema.messages[type] else { return .object([]) }
        var pairs: [(String, JSONText)] = []
        var usedOneof: Set<Int> = []
        for f in m.fields {
            if let o = f.oneof, !f.proto3Optional { if usedOneof.contains(o) { continue }; usedOneof.insert(o) }
            if f.isRepeated, let t = f.typeName, let e = schema.messages[t], e.isMapEntry {
                pairs.append((f.jsonName, .object([(keyString(sample(e.fields[0], depth: depth)), sample(e.fields[1], depth: depth))])))
            } else if f.isRepeated {
                pairs.append((f.jsonName, .array([sample(f, depth: depth)])))
            } else {
                pairs.append((f.jsonName, sample(f, depth: depth)))
            }
        }
        return .object(pairs)
    }

    func sample(_ f: ProtoField, depth: Int) -> JSONText {
        switch f.kind {
        case .message, .group: return depth > 3 ? .object([]) : exampleValue(f.typeName ?? "", depth: depth + 1)
        case .string: return .string(f.name == "key" ? "key" : "")
        case .bytes: return .string("")
        case .bool: return .raw("false")
        case .enumeration: return .string(schema.enums[f.typeName ?? ""]?.values.first(where: { $0.number != 0 })?.name ?? schema.enums[f.typeName ?? ""]?.values.first?.name ?? "")
        case .int64, .uint64, .sint64, .fixed64, .sfixed64: return .string("0")
        default: return .raw("0")
        }
    }
}

/// JSON with key order kept, rendered with two-space indents.
public indirect enum JSONText: Equatable, Sendable {
    case object([(String, JSONText)])
    case array([JSONText])
    case string(String)
    /// A number, true/false or null, written as is.
    case raw(String)

    public static func == (a: JSONText, b: JSONText) -> Bool { render(a, indent: 0) == render(b, indent: 0) }

    public static func render(_ v: JSONText, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent + 1), end = String(repeating: "  ", count: indent)
        switch v {
        case .raw(let s): return s
        case .string(let s): return quote(s)
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { pad + render($0, indent: indent + 1) }.joined(separator: ",\n") + "\n" + end + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            return "{\n" + o.map { pad + quote($0.0) + ": " + render($0.1, indent: indent + 1) }.joined(separator: ",\n") + "\n" + end + "}"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
