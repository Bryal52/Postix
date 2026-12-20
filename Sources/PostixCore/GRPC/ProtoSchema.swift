import Foundation

/// Message, enum and service definitions — from .proto files or from server reflection.
public struct ProtoSchema: Sendable, Equatable {
    public var messages: [String: ProtoMessage] = [:]
    public var enums: [String: ProtoEnum] = [:]
    public var services: [ProtoService] = []
    /// The files the definitions came from, by name ("payments.proto").
    public var files: [String] = []
    /// Non-fatal problems: imports that could not be found, unknown syntax pieces that were skipped.
    public var warnings: [String] = []

    public init() {}

    public var methods: [ProtoMethod] { services.flatMap(\.methods) }

    public func method(_ path: String) -> ProtoMethod? {
        let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return methods.first { $0.path == p }
    }

    public mutating func merge(_ other: ProtoSchema) {
        messages.merge(other.messages) { a, _ in a }
        enums.merge(other.enums) { a, _ in a }
        for s in other.services where !services.contains(where: { $0.fullName == s.fullName }) { services.append(s) }
        for f in other.files where !files.contains(f) { files.append(f) }
        warnings += other.warnings
    }
}

public struct ProtoMessage: Sendable, Equatable {
    public var fullName: String
    public var fields: [ProtoField]
    public var oneofs: [String] = []
    public var isMapEntry = false
    public func field(number: Int) -> ProtoField? { fields.first { $0.number == number } }
    /// By proto name or JSON name, as the JSON mapping accepts both.
    public func field(named n: String) -> ProtoField? { fields.first { $0.jsonName == n } ?? fields.first { $0.name == n } }
}

public struct ProtoField: Sendable, Equatable {
    public enum Label: Sendable, Equatable { case optional, required, repeated }
    public enum Kind: String, Sendable, Equatable {
        case double, float, int64, uint64, int32, fixed64, fixed32, bool, string, group, message, bytes, uint32,
             enumeration = "enum", sfixed32, sfixed64, sint32, sint64
    }
    public var name: String
    public var jsonName: String
    public var number: Int
    public var label: Label
    public var kind: Kind
    /// Message or enum full name (no leading dot) for `.message` / `.enumeration`.
    public var typeName: String?
    public var oneof: Int?
    /// `optional` in proto3: present-or-not, never a real oneof to the user.
    public var proto3Optional = false
    public var packed: Bool

    public var isRepeated: Bool { label == .repeated }

    public static func jsonName(_ name: String) -> String {
        var out = "", up = false
        for c in name {
            if c == "_" { up = true; continue }
            out.append(up ? Character(c.uppercased()) : c)
            up = false
        }
        return out
    }

    /// Numeric scalars pack by default in proto3.
    public var packable: Bool {
        switch kind {
        case .string, .bytes, .message, .group: return false
        default: return true
        }
    }
}

public struct ProtoEnum: Sendable, Equatable {
    public var fullName: String
    public var values: [(name: String, number: Int)]
    public func name(_ n: Int) -> String? { values.first { $0.number == n }?.name }
    public func number(_ s: String) -> Int? { values.first { $0.name == s }?.number }
    public static func == (a: ProtoEnum, b: ProtoEnum) -> Bool {
        a.fullName == b.fullName && a.values.map(\.name) == b.values.map(\.name) && a.values.map(\.number) == b.values.map(\.number)
    }
}

public struct ProtoService: Sendable, Equatable {
    public var fullName: String
    public var methods: [ProtoMethod]
}

public struct ProtoMethod: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { path }
    public var service: String
    public var name: String
    public var input: String
    public var output: String
    public var clientStreaming: Bool
    public var serverStreaming: Bool
    /// "postix.test.Payments/Transfer" — the HTTP/2 path without the leading slash.
    public var path: String { "\(service)/\(name)" }
    public var kind: String {
        switch (clientStreaming, serverStreaming) {
        case (false, false): return "Unary"
        case (false, true): return "Server streaming"
        case (true, false): return "Client streaming"
        case (true, true): return "Bidirectional streaming"
        }
    }
}

// MARK: - Wire format

/// Protobuf binary encoding primitives.
enum ProtoWire {
    static func varint(_ v: UInt64, into out: inout Data) {
        var v = v
        while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }
    static func tag(_ field: Int, _ wire: Int, into out: inout Data) { varint(UInt64(field << 3 | wire), into: &out) }
    static func bytes(_ field: Int, _ b: Data, into out: inout Data) {
        tag(field, 2, into: &out); varint(UInt64(b.count), into: &out); out.append(b)
    }
    static func zigzag32(_ v: Int32) -> UInt64 { UInt64(UInt32(bitPattern: (v << 1) ^ (v >> 31))) }
    static func zigzag64(_ v: Int64) -> UInt64 { UInt64(bitPattern: (v << 1) ^ (v >> 63)) }
    static func unzigzag(_ v: UInt64) -> Int64 { Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1))) }

    /// Reads one buffer field by field.
    struct Reader {
        let b: [UInt8]
        var i = 0
        init(_ d: Data) { b = [UInt8](d) }
        var atEnd: Bool { i >= b.count }

        mutating func varint() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard i < b.count else { throw GrpcError.malformed("truncated varint") }
                let c = b[i]; i += 1
                if shift >= 64 { throw GrpcError.malformed("varint too long") }
                v |= UInt64(c & 0x7F) << shift
                if c & 0x80 == 0 { return v }
                shift += 7
            }
        }
        mutating func fixed32() throws -> UInt32 {
            guard i + 4 <= b.count else { throw GrpcError.malformed("truncated fixed32") }
            defer { i += 4 }
            return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
        mutating func fixed64() throws -> UInt64 {
            let lo = UInt64(try fixed32()), hi = UInt64(try fixed32())
            return lo | hi << 32
        }
        mutating func lengthDelimited() throws -> Data {
            let n = Int(try varint())
            guard n >= 0, i + n <= b.count else { throw GrpcError.malformed("truncated length-delimited field") }
            defer { i += n }
            return Data(b[i..<i + n])
        }
        /// (field number, wire type)
        mutating func tag() throws -> (Int, Int) {
            let t = try varint()
            return (Int(t >> 3), Int(t & 7))
        }
        mutating func skip(_ wire: Int, field: Int) throws {
            switch wire {
            case 0: _ = try varint()
            case 1: _ = try fixed64()
            case 2: _ = try lengthDelimited()
            case 5: _ = try fixed32()
            case 3:   // group: skip to the matching end-group
                while true {
                    let (f, w) = try tag()
                    if w == 4 { if f == field { return }; throw GrpcError.malformed("unbalanced group") }
                    try skip(w, field: f)
                }
            default: throw GrpcError.malformed("unknown wire type \(wire)")
            }
        }
    }
}

public enum GrpcError: LocalizedError, Equatable {
    case malformed(String)
    case schema(String)
    case json(String)
    case connection(String)
    public var errorDescription: String? {
        switch self {
        case .malformed(let s): return "Malformed protobuf: \(s)"
        case .schema(let s), .json(let s), .connection(let s): return s
        }
    }
}

// MARK: - Descriptors (FileDescriptorProto from reflection or a protoc descriptor set)

public enum ProtoDescriptors {
    /// A FileDescriptorSet (`protoc --descriptor_set_out`, `.protoset`, `.pb`).
    public static func schema(descriptorSet: Data) throws -> ProtoSchema {
        var r = ProtoWire.Reader(descriptorSet)
        var files: [Data] = []
        while !r.atEnd {
            let (f, w) = try r.tag()
            if f == 1 && w == 2 { files.append(try r.lengthDelimited()) } else { try r.skip(w, field: f) }
        }
        return try schema(fileDescriptors: files)
    }

    /// Serialized FileDescriptorProto messages (what server reflection sends).
    public static func schema(fileDescriptors: [Data]) throws -> ProtoSchema {
        var s = ProtoSchema()
        for d in fileDescriptors { try file(d, into: &s) }
        return s
    }

    static func file(_ d: Data, into s: inout ProtoSchema) throws {
        var r = ProtoWire.Reader(d)
        var name = "", pkg = "", syntax = "proto2"
        var msgs: [Data] = [], enums: [Data] = [], services: [Data] = []
        while !r.atEnd {
            let (f, w) = try r.tag()
            switch (f, w) {
            case (1, 2): name = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (2, 2): pkg = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (4, 2): msgs.append(try r.lengthDelimited())
            case (5, 2): enums.append(try r.lengthDelimited())
            case (6, 2): services.append(try r.lengthDelimited())
            case (12, 2): syntax = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            default: try r.skip(w, field: f)
            }
        }
        if s.files.contains(name) { return }
        s.files.append(name)
        let scope = pkg
        for m in msgs { try message(m, scope: scope, proto3: syntax == "proto3", into: &s) }
        for e in enums { try enumeration(e, scope: scope, into: &s) }
        for sv in services { try service(sv, scope: scope, into: &s) }
    }

    static func join(_ scope: String, _ name: String) -> String { scope.isEmpty ? name : scope + "." + name }
    static func strip(_ t: String) -> String { t.hasPrefix(".") ? String(t.dropFirst()) : t }

    static func message(_ d: Data, scope: String, proto3: Bool, into s: inout ProtoSchema) throws {
        var r = ProtoWire.Reader(d)
        var name = "", fields: [Data] = [], nested: [Data] = [], enums: [Data] = [], oneofs: [String] = [], mapEntry = false
        while !r.atEnd {
            let (f, w) = try r.tag()
            switch (f, w) {
            case (1, 2): name = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (2, 2): fields.append(try r.lengthDelimited())
            case (3, 2): nested.append(try r.lengthDelimited())
            case (4, 2): enums.append(try r.lengthDelimited())
            case (7, 2):
                var o = ProtoWire.Reader(try r.lengthDelimited())
                while !o.atEnd {
                    let (of, ow) = try o.tag()
                    if of == 7 && ow == 0 { mapEntry = try o.varint() != 0 } else { try o.skip(ow, field: of) }
                }
            case (8, 2):
                var o = ProtoWire.Reader(try r.lengthDelimited())
                var n = ""
                while !o.atEnd {
                    let (of, ow) = try o.tag()
                    if of == 1 && ow == 2 { n = String(decoding: try o.lengthDelimited(), as: UTF8.self) } else { try o.skip(ow, field: of) }
                }
                oneofs.append(n)
            default: try r.skip(w, field: f)
            }
        }
        let full = join(scope, name)
        var m = ProtoMessage(fullName: full, fields: [], oneofs: oneofs, isMapEntry: mapEntry)
        for fd in fields { m.fields.append(try field(fd, proto3: proto3)) }
        s.messages[full] = m
        for n in nested { try message(n, scope: full, proto3: proto3, into: &s) }
        for e in enums { try enumeration(e, scope: full, into: &s) }
    }

    static func field(_ d: Data, proto3: Bool) throws -> ProtoField {
        var r = ProtoWire.Reader(d)
        var name = "", json: String?, number = 0, label = 1, type = 9, typeName: String?, oneof: Int?, p3opt = false, packed: Bool?
        while !r.atEnd {
            let (f, w) = try r.tag()
            switch (f, w) {
            case (1, 2): name = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (3, 0): number = Int(try r.varint())
            case (4, 0): label = Int(try r.varint())
            case (5, 0): type = Int(try r.varint())
            case (6, 2): typeName = strip(String(decoding: try r.lengthDelimited(), as: UTF8.self))
            case (8, 2):
                var o = ProtoWire.Reader(try r.lengthDelimited())
                while !o.atEnd {
                    let (of, ow) = try o.tag()
                    if of == 2 && ow == 0 { packed = try o.varint() != 0 } else { try o.skip(ow, field: of) }
                }
            case (9, 0): oneof = Int(try r.varint())
            case (10, 2): json = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (17, 0): p3opt = try r.varint() != 0
            default: try r.skip(w, field: f)
            }
        }
        let kinds: [Int: ProtoField.Kind] = [1: .double, 2: .float, 3: .int64, 4: .uint64, 5: .int32, 6: .fixed64, 7: .fixed32, 8: .bool,
                                            9: .string, 10: .group, 11: .message, 12: .bytes, 13: .uint32, 14: .enumeration,
                                            15: .sfixed32, 16: .sfixed64, 17: .sint32, 18: .sint64]
        guard let kind = kinds[type] else { throw GrpcError.schema("Unknown field type \(type) for \(name)") }
        let lab: ProtoField.Label = label == 3 ? .repeated : label == 2 ? .required : .optional
        var f = ProtoField(name: name, jsonName: json ?? ProtoField.jsonName(name), number: number, label: lab, kind: kind,
                           typeName: typeName, oneof: oneof, proto3Optional: p3opt, packed: false)
        f.packed = lab == .repeated && f.packable && (packed ?? proto3)
        return f
    }

    static func enumeration(_ d: Data, scope: String, into s: inout ProtoSchema) throws {
        var r = ProtoWire.Reader(d)
        var name = "", values: [(String, Int)] = []
        while !r.atEnd {
            let (f, w) = try r.tag()
            switch (f, w) {
            case (1, 2): name = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (2, 2):
                var v = ProtoWire.Reader(try r.lengthDelimited())
                var vn = "", num = 0
                while !v.atEnd {
                    let (vf, vw) = try v.tag()
                    switch (vf, vw) {
                    case (1, 2): vn = String(decoding: try v.lengthDelimited(), as: UTF8.self)
                    case (2, 0): num = Int(Int32(truncatingIfNeeded: Int64(bitPattern: try v.varint())))
                    default: try v.skip(vw, field: vf)
                    }
                }
                values.append((vn, num))
            default: try r.skip(w, field: f)
            }
        }
        let full = join(scope, name)
        s.enums[full] = ProtoEnum(fullName: full, values: values.map { (name: $0.0, number: $0.1) })
    }

    static func service(_ d: Data, scope: String, into s: inout ProtoSchema) throws {
        var r = ProtoWire.Reader(d)
        var name = "", methods: [Data] = []
        while !r.atEnd {
            let (f, w) = try r.tag()
            switch (f, w) {
            case (1, 2): name = String(decoding: try r.lengthDelimited(), as: UTF8.self)
            case (2, 2): methods.append(try r.lengthDelimited())
            default: try r.skip(w, field: f)
            }
        }
        let full = join(scope, name)
        var svc = ProtoService(fullName: full, methods: [])
        for md in methods {
            var m = ProtoWire.Reader(md)
            var mn = "", input = "", output = "", cs = false, ss = false
            while !m.atEnd {
                let (f, w) = try m.tag()
                switch (f, w) {
                case (1, 2): mn = String(decoding: try m.lengthDelimited(), as: UTF8.self)
                case (2, 2): input = strip(String(decoding: try m.lengthDelimited(), as: UTF8.self))
                case (3, 2): output = strip(String(decoding: try m.lengthDelimited(), as: UTF8.self))
                case (5, 0): cs = try m.varint() != 0
                case (6, 0): ss = try m.varint() != 0
                default: try m.skip(w, field: f)
                }
            }
            svc.methods.append(ProtoMethod(service: full, name: mn, input: input, output: output, clientStreaming: cs, serverStreaming: ss))
        }
        s.services.append(svc)
    }
}
