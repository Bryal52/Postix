import Foundation

/// A saved gRPC request: where, which method, how to know the types, what to send.
/// Lives in `RequestSpec.grpc`; such requests show "GRPC" as their method.
public struct GrpcSpec: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable, CaseIterable {
        /// Ask the server (grpc.reflection).
        case reflection
        /// A .proto file on disk (+ import folders).
        case protoFile
        /// A descriptor set from `protoc --descriptor_set_out` (.pb / .protoset).
        case descriptorSet
    }

    /// "localhost:50051", "grpcs://api.bank.test" …
    public var url = ""
    /// "package.Service/Method"
    public var method = ""
    public var source = Source.reflection
    public var protoPath = ""
    public var importPaths: [String] = []
    public var metadata: [KV] = []
    /// The message(s) to send, JSON. For client streaming, several messages separated by a line with "---".
    public var message = "{}"
    /// Accept a self-signed server certificate.
    public var insecure = false
    /// Deadline in seconds; 0 = none.
    public var timeout: Double = 30

    public init() {}

    enum K: String, CodingKey { case url, method, source, protoPath, importPaths, metadata, message, insecure, timeout }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil ?? ""
        method = (try? c.decodeIfPresent(String.self, forKey: .method)) ?? nil ?? ""
        source = Source(rawValue: ((try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil) ?? "") ?? .reflection
        protoPath = (try? c.decodeIfPresent(String.self, forKey: .protoPath)) ?? nil ?? ""
        importPaths = (try? c.decodeIfPresent([String].self, forKey: .importPaths)) ?? nil ?? []
        metadata = (try? c.decodeIfPresent([KV].self, forKey: .metadata)) ?? nil ?? []
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? nil ?? "{}"
        insecure = (try? c.decodeIfPresent(Bool.self, forKey: .insecure)) ?? nil ?? false
        timeout = (try? c.decodeIfPresent(Double.self, forKey: .timeout)) ?? nil ?? 30
    }

    /// The messages in `message`: one, or several split by "---" lines (client / bidirectional streaming).
    public static func messages(_ text: String) -> [String] {
        var out: [String] = [], cur: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces) == "---" { out.append(cur.joined(separator: "\n")); cur = [] } else { cur.append(line) }
        }
        out.append(cur.joined(separator: "\n"))
        return out.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Loads the types from a file source (reflection needs a connection: see `GrpcReflection`).
    public func loadSchema() throws -> ProtoSchema {
        switch source {
        case .reflection: throw GrpcError.schema("Reflection loads from the server")
        case .protoFile:
            guard !protoPath.isEmpty else { throw GrpcError.schema("Choose a .proto file") }
            let url = URL(fileURLWithPath: (protoPath as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw GrpcError.schema("Can't find \(protoPath)") }
            return try ProtoParser.load(file: url, importPaths: importPaths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
        case .descriptorSet:
            guard !protoPath.isEmpty else { throw GrpcError.schema("Choose a descriptor set (.pb / .protoset)") }
            let url = URL(fileURLWithPath: (protoPath as NSString).expandingTildeInPath)
            guard let d = try? Data(contentsOf: url) else { throw GrpcError.schema("Can't read \(protoPath)") }
            return try ProtoDescriptors.schema(descriptorSet: d)
        }
    }
}

/// One finished or running gRPC call, as the response pane shows it.
public struct GrpcExchange: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var date = Date()
        public var outgoing: Bool
        public var json: String
        public var bytes: Int
        public init(outgoing: Bool, json: String, bytes: Int) { self.outgoing = outgoing; self.json = json; self.bytes = bytes }
    }
    public var method = ""
    public var started = Date()
    public var items: [Item] = []
    public var headers: [Header] = []
    public var trailers: [Header] = []
    public var statusCode: Int?
    public var statusMessage = ""
    public var durationMs: Double?
    /// Failed before the call (address, schema, JSON, offline…).
    public var error: String?
    public init() {}
    public var statusName: String? { statusCode.map(Grpc.statusName) }
}
