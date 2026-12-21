import Foundation

/// gRPC over our HTTP/2 connection: length-prefixed protobuf messages, metadata, deadlines, status in trailers.
public enum Grpc {
    public static let statusNames = ["OK", "CANCELLED", "UNKNOWN", "INVALID_ARGUMENT", "DEADLINE_EXCEEDED", "NOT_FOUND",
                                     "ALREADY_EXISTS", "PERMISSION_DENIED", "RESOURCE_EXHAUSTED", "FAILED_PRECONDITION",
                                     "ABORTED", "OUT_OF_RANGE", "UNIMPLEMENTED", "INTERNAL", "UNAVAILABLE", "DATA_LOSS",
                                     "UNAUTHENTICATED"]
    public static func statusName(_ c: Int) -> String { c >= 0 && c < statusNames.count ? statusNames[c] : "CODE \(c)" }

    /// "localhost:50051", "grpcs://api.example.com", "https://host:8443" → where to connect.
    public static func target(_ text: String, insecure: Bool = false) throws -> H2Connection.Target {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw GrpcError.connection("Enter the server address, like localhost:50051") }
        var tls = false
        for (prefix, t) in [("grpcs://", true), ("https://", true), ("grpc://", false), ("http://", false)] where s.lowercased().hasPrefix(prefix) {
            tls = t
            s = String(s.dropFirst(prefix.count))
        }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        var host = s, port = tls ? 443 : 80
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {   // [::1]:50051
            host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if rest.hasPrefix(":"), let p = Int(rest.dropFirst()) { port = p }
        } else if let colon = s.lastIndex(of: ":") {
            host = String(s[..<colon])
            guard let p = Int(s[s.index(after: colon)...]), p > 0, p < 65536 else { throw GrpcError.connection("Bad port in \"\(text)\"") }
            port = p
        }
        guard !host.isEmpty else { throw GrpcError.connection("Enter the server address, like localhost:50051") }
        return H2Connection.Target(host: host, port: port, tls: tls, insecure: insecure)
    }

    /// "Message" frames: 1 byte compressed flag, 4 bytes big-endian length, the protobuf bytes.
    public static func frame(_ message: Data) -> Data {
        var d = Data([0])
        d += H2Connection.u32(UInt32(message.count))
        return d + message
    }

    static func timeoutHeader(_ seconds: TimeInterval) -> String {
        let ms = Int((seconds * 1000).rounded(.up))
        return ms < 100_000_000 ? "\(ms)m" : "\(Int(seconds.rounded(.up)))S"
    }

    public static func percentDecode(_ s: String) -> String { s.removingPercentEncoding ?? s }
}

/// One RPC. Updates arrive on the main actor through `onUpdate`.
public final class GrpcCall: @unchecked Sendable {
    public enum Update: Sendable {
        case connected
        case headers([(String, String)])
        case message(Data)
        case finished(GrpcStatus)
    }

    public struct GrpcStatus: Sendable, Equatable {
        public var code: Int
        public var message: String
        public var trailers: [Header]
        public var name: String { Grpc.statusName(code) }
        public var ok: Bool { code == 0 }
    }

    let connection: H2Connection
    let path: String
    let metadata: [(String, String)]
    let timeout: TimeInterval?
    private var stream: UInt32?
    private var buffer = Data()
    private var finished = false
    private let lock = NSLock()
    public var onUpdate: (@Sendable (Update) -> Void)?

    /// `path` is "package.Service/Method".
    public init(connection: H2Connection, path: String, metadata: [(String, String)], timeout: TimeInterval?) {
        self.connection = connection
        self.path = path.hasPrefix("/") ? path : "/" + path
        self.metadata = metadata
        self.timeout = timeout
    }

    public func start() async throws {
        var h: [(String, String)] = [
            (":method", "POST"), (":scheme", connection.target.tls ? "https" : "http"), (":path", path),
            (":authority", connection.target.authority), ("content-type", "application/grpc"), ("te", "trailers"),
            ("user-agent", "postix-grpc/1.0"), ("grpc-accept-encoding", "identity"),
        ]
        if let timeout, timeout > 0 { h.append(("grpc-timeout", Grpc.timeoutHeader(timeout))) }
        for (k, v) in metadata {
            let key = k.trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty, !key.hasPrefix(":"), !["content-type", "te", "grpc-timeout"].contains(key) else { continue }
            h.append((key, v))
        }
        stream = try await connection.open(headers: h) { [weak self] e in self?.event(e) }
        onUpdate?(.connected)
    }

    /// Sends one protobuf message; `last` half-closes our side (unary and server streaming send one and close).
    public func send(_ message: Data, last: Bool) async throws {
        guard let stream else { throw GrpcError.connection("The call is not started") }
        try await connection.send(stream: stream, data: Grpc.frame(message), endStream: last)
    }

    /// Ends our side of a client-streaming or bidirectional call.
    public func closeSend() async throws {
        guard let stream else { return }
        try await connection.send(stream: stream, data: Data(), endStream: true)
    }

    public func cancel() {
        if let stream { connection.reset(stream: stream) }
        finish(GrpcStatus(code: 1, message: "Cancelled", trailers: []))
    }

    private func finish(_ s: GrpcStatus) {
        lock.lock()
        let first = !finished
        finished = true
        lock.unlock()
        if first { onUpdate?(.finished(s)) }
    }

    private var sawHeaders = false
    private var received = 0
    /// Limits against a server that floods: one message, and everything in one call.
    public static let maxMessage = 64 << 20
    public static let maxTotal = 256 << 20

    private func event(_ e: H2Connection.Event) {
        switch e {
        case let .headers(h, end):
            if !sawHeaders {
                sawHeaders = true
                let status = h.first { $0.0 == ":status" }?.1 ?? ""
                if status != "200" {
                    finish(GrpcStatus(code: Self.httpToGrpc(Int(status) ?? 0), message: "HTTP status \(status) — is this a gRPC endpoint?", trailers: Self.headers(h)))
                    return
                }
                let ct = h.first { $0.0 == "content-type" }?.1 ?? ""
                if !ct.hasPrefix("application/grpc") {
                    finish(GrpcStatus(code: 2, message: "The server answered \(ct.isEmpty ? "without a content type" : ct), not gRPC", trailers: Self.headers(h)))
                    return
                }
                onUpdate?(.headers(h.filter { !$0.0.hasPrefix(":") }))
                if end { trailers(h) }   // trailers-only response (errors)
            } else {
                trailers(h)
            }
        case let .data(d, end):
            received += d.count
            if received > Self.maxTotal {
                if let stream { connection.reset(stream: stream) }; finish(GrpcStatus(code: 8, message: "The server sent more than \(Self.maxTotal >> 20) MB in this call, stopped", trailers: []))
                return
            }
            buffer += d
            while buffer.count >= 5 {
                let b = [UInt8](buffer.prefix(5))
                let n = Int(UInt32(b[1]) << 24 | UInt32(b[2]) << 16 | UInt32(b[3]) << 8 | UInt32(b[4]))
                if n > Self.maxMessage {   // don't wait for (or keep) a message announced as gigabytes
                    if let stream { connection.reset(stream: stream) }; finish(GrpcStatus(code: 8, message: "The server announced a \(n >> 20) MB message; Postix reads up to \(Self.maxMessage >> 20) MB", trailers: []))
                    return
                }
                guard buffer.count >= 5 + n else { break }
                let start = buffer.startIndex + 5
                let msg = Data(buffer[start..<start + n])
                buffer = Data(buffer[(start + n)...])
                if b[0] != 0 {
                    finish(GrpcStatus(code: 13, message: "The server sent a compressed message, which Postix can't read yet", trailers: []))
                    return
                }
                onUpdate?(.message(msg))
            }
            if end { finish(GrpcStatus(code: 13, message: "The server ended the stream without a status", trailers: [])) }
        case .reset(let code):
            finish(GrpcStatus(code: code == 0x8 ? 1 : 13, message: "The stream was reset (HTTP/2 error \(code))", trailers: []))
        case .failed(let why):
            finish(GrpcStatus(code: 14, message: why, trailers: []))
        }
    }

    private func trailers(_ h: [(String, String)]) {
        let code = Int(h.first { $0.0 == "grpc-status" }?.1 ?? "") ?? 2
        let msg = Grpc.percentDecode(h.first { $0.0 == "grpc-message" }?.1 ?? "")
        finish(GrpcStatus(code: code, message: msg, trailers: Self.headers(h.filter { !$0.0.hasPrefix(":") })))
    }

    static func headers(_ h: [(String, String)]) -> [Header] { h.map { Header($0.0, $0.1) } }

    /// gRPC's mapping of HTTP statuses when a proxy answers instead of the server.
    static func httpToGrpc(_ s: Int) -> Int {
        switch s { case 400: return 13; case 401: return 16; case 403: return 7; case 404: return 12; case 429, 502, 503, 504: return 14; default: return 2 }
    }
}

// MARK: - Server reflection

public enum GrpcReflection {
    /// Asks the server what it offers (grpc.reflection v1, then v1alpha) and builds a schema from the files it sends.
    public static func schema(connection: H2Connection, metadata: [(String, String)] = [], timeout: TimeInterval = 15) async throws -> ProtoSchema {
        var lastError = ""
        for version in ["v1", "v1alpha"] {
            do {
                return try await run(connection: connection, path: "grpc.reflection.\(version).ServerReflection/ServerReflectionInfo",
                                     metadata: metadata, timeout: timeout)
            } catch ReflectionFailure.unimplemented(let m) {
                lastError = m
                continue
            }
        }
        throw GrpcError.schema("The server has no reflection service (\(lastError)). Load its .proto file instead.")
    }

    enum ReflectionFailure: Error { case unimplemented(String) }

    /// Exchanges reflection messages one at a time on a single bidirectional stream.
    static func run(connection: H2Connection, path: String, metadata: [(String, String)], timeout: TimeInterval) async throws -> ProtoSchema {
        let box = Box()
        let call = GrpcCall(connection: connection, path: path, metadata: metadata, timeout: timeout)
        call.onUpdate = { u in box.push(u) }
        try await call.start()

        func ask(_ request: Data) async throws -> Data {
            try await call.send(request, last: false)
            while true {
                switch try await box.next(timeout: timeout) {
                case .message(let m): return m
                case .finished(let s):
                    if s.code == 12 { throw ReflectionFailure.unimplemented(s.message.isEmpty ? "UNIMPLEMENTED" : s.message) }
                    throw GrpcError.schema("Reflection failed: \(s.name)\(s.message.isEmpty ? "" : " — " + s.message)")
                default: continue
                }
            }
        }
        // list_services = 7
        var listReq = Data()
        ProtoWire.bytes(7, Data(), into: &listReq)
        let services = try listServices(try await ask(listReq))
        var files: [String: Data] = [:]
        for svc in services where !svc.hasPrefix("grpc.reflection.") {
            var req = Data()
            ProtoWire.bytes(4, Data(svc.utf8), into: &req)   // file_containing_symbol
            for f in try fileDescriptors(try await ask(req)) {
                var r = ProtoWire.Reader(f), name = ""
                while !r.atEnd {
                    let (n, w) = try r.tag()
                    if n == 1 && w == 2 { name = String(decoding: try r.lengthDelimited(), as: UTF8.self); break }
                    try r.skip(w, field: n)
                }
                files[name] = files[name] ?? f
            }
        }
        try? await call.closeSend()
        call.cancel()
        // Dependencies first, so every file's imports are there when it is read.
        return try ProtoDescriptors.schema(fileDescriptors: order(files))
    }

    static func order(_ files: [String: Data]) throws -> [Data] {
        var deps: [String: [String]] = [:]
        for (name, d) in files {
            var r = ProtoWire.Reader(d), list: [String] = []
            while !r.atEnd {
                let (n, w) = try r.tag()
                if n == 3 && w == 2 { list.append(String(decoding: try r.lengthDelimited(), as: UTF8.self)) } else { try r.skip(w, field: n) }
            }
            deps[name] = list
        }
        var out: [Data] = [], done: Set<String> = []
        func visit(_ n: String) {
            guard !done.contains(n), let d = files[n] else { return }
            done.insert(n)
            for x in deps[n] ?? [] { visit(x) }
            out.append(d)
        }
        for n in files.keys.sorted() { visit(n) }
        return out
    }

    static func listServices(_ response: Data) throws -> [String] {
        var r = ProtoWire.Reader(response), out: [String] = []
        while !r.atEnd {
            let (n, w) = try r.tag()
            if n == 6 && w == 2 {
                var l = ProtoWire.Reader(try r.lengthDelimited())
                while !l.atEnd {
                    let (ln, lw) = try l.tag()
                    if ln == 1 && lw == 2 {
                        var s = ProtoWire.Reader(try l.lengthDelimited())
                        while !s.atEnd {
                            let (sn, sw) = try s.tag()
                            if sn == 1 && sw == 2 { out.append(String(decoding: try s.lengthDelimited(), as: UTF8.self)) } else { try s.skip(sw, field: sn) }
                        }
                    } else { try l.skip(lw, field: ln) }
                }
            } else if n == 7 && w == 2 {
                throw GrpcError.schema("Reflection error: \(errorText(try r.lengthDelimited()))")
            } else { try r.skip(w, field: n) }
        }
        return out
    }

    static func fileDescriptors(_ response: Data) throws -> [Data] {
        var r = ProtoWire.Reader(response), out: [Data] = []
        while !r.atEnd {
            let (n, w) = try r.tag()
            if n == 4 && w == 2 {
                var f = ProtoWire.Reader(try r.lengthDelimited())
                while !f.atEnd {
                    let (fn, fw) = try f.tag()
                    if fn == 1 && fw == 2 { out.append(try f.lengthDelimited()) } else { try f.skip(fw, field: fn) }
                }
            } else if n == 7 && w == 2 {
                throw GrpcError.schema("Reflection error: \(errorText(try r.lengthDelimited()))")
            } else { try r.skip(w, field: n) }
        }
        return out
    }

    static func errorText(_ d: Data) -> String {
        var r = ProtoWire.Reader(d), code = 0, msg = ""
        while !r.atEnd {
            guard let (n, w) = try? r.tag() else { break }
            if n == 1 && w == 0 { code = Int((try? r.varint()) ?? 0) }
            else if n == 2 && w == 2 { msg = String(decoding: (try? r.lengthDelimited()) ?? Data(), as: UTF8.self) }
            else { try? r.skip(w, field: n) }
        }
        return "\(Grpc.statusName(code)) \(msg)"
    }

    /// Updates from a call, awaited one by one.
    public final class Box: @unchecked Sendable {
        public init() {}
        private let lock = NSLock()
        private var items: [GrpcCall.Update] = []
        private var waiter: CheckedContinuation<GrpcCall.Update, Error>?

        public func push(_ u: GrpcCall.Update) {
            lock.lock()
            if let w = waiter { waiter = nil; lock.unlock(); w.resume(returning: u); return }
            items.append(u)
            lock.unlock()
        }

        public func next(timeout: TimeInterval) async throws -> GrpcCall.Update {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<GrpcCall.Update, Error>) in
                lock.lock()
                if !items.isEmpty { let u = items.removeFirst(); lock.unlock(); k.resume(returning: u); return }
                waiter = k
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let w = self.waiter
                    self.waiter = nil
                    self.lock.unlock()
                    w?.resume(throwing: GrpcError.connection("No answer in \(Int(timeout)) s"))
                }
            }
        }
    }
}
