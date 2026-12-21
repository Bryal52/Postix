import Foundation
import Network

/// A minimal HTTP/2 client connection (RFC 9113) for gRPC: plaintext with prior knowledge (h2c) or TLS with ALPN "h2".
/// One connection, many streams; flow control both ways; no server push, no priorities.
public final class H2Connection: @unchecked Sendable {
    public enum Event: Sendable {
        case headers([(String, String)], endStream: Bool)
        case data(Data, endStream: Bool)
        case reset(UInt32)
        case failed(String)
    }

    public struct Target: Sendable, Equatable {
        public var host: String
        public var port: Int
        public var tls: Bool
        /// Accept any server certificate (self-signed dev servers).
        public var insecure = false
        public init(host: String, port: Int, tls: Bool, insecure: Bool = false) {
            self.host = host; self.port = port; self.tls = tls; self.insecure = insecure
        }
        public var authority: String { "\(host):\(port)" }
    }

    let target: Target
    let identity: SecIdentity?
    private let queue = DispatchQueue(label: "postix.h2")
    private var conn: NWConnection?
    private var buffer = Data()
    private var nextStream: UInt32 = 1
    private var streams: [UInt32: (Event) -> Void] = [:]
    private let decoder = HPACK.Decoder()
    private var headerBlock: (stream: UInt32, data: Data, endStream: Bool)?
    private var peerMaxFrame = 16_384
    private var peerInitialWindow = 65_535
    private var connectionSendWindow = 65_535
    private var streamSendWindows: [UInt32: Int] = [:]
    private var waitingForWindow: [() -> Void] = []
    private var ready: CheckedContinuation<Void, Error>?
    private var closed: String?
    private var gotSettings = false
    private var isReady = false

    static let ourWindow = 16 * 1024 * 1024
    static let maxHeaderBlock = 1 << 20

    public init(target: Target, identity: SecIdentity? = nil) {
        self.target = target
        self.identity = identity
    }

    /// Connects, sends the preface and our SETTINGS, and returns once the server's SETTINGS arrived.
    public func start(timeout: TimeInterval = 10) async throws {
        let params: NWParameters
        if target.tls {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "h2")
            if target.insecure {
                sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, queue)
            }
            if let identity, let id = sec_identity_create(identity) {
                sec_protocol_options_set_local_identity(tls.securityProtocolOptions, id)
            }
            params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        }
        let c = NWConnection(host: NWEndpoint.Host(target.host), port: NWEndpoint.Port(integerLiteral: UInt16(clamping: target.port)), using: params)
        conn = c
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            queue.async {
                self.ready = k
                c.stateUpdateHandler = { [weak self] st in self?.state(st) }
                c.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self, !self.isReady else { return }
                    self.fail("No answer from \(self.target.authority) in \(Int(timeout)) s")
                }
            }
        }
    }

    private func state(_ st: NWConnection.State) {
        switch st {
        case .ready:
            var out = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
            // SETTINGS: no push, big initial window, frame size default
            var s = Data()
            Self.setting(0x2, 0, into: &s)
            Self.setting(0x4, UInt32(Self.ourWindow), into: &s)
            out += Self.frame(type: 0x4, flags: 0, stream: 0, payload: s)
            out += Self.frame(type: 0x8, flags: 0, stream: 0, payload: Self.u32(UInt32(Self.ourWindow - 65_535)))
            send(out)
            receive()
        case .failed(let e):
            fail(Self.describe(e, target: target))
        case .waiting(let e):
            fail(Self.describe(e, target: target))
        case .cancelled:
            fail("Connection closed")
        default: break
        }
    }

    static func describe(_ e: NWError, target: Target) -> String {
        switch e {
        case .posix(let code) where code == .ECONNREFUSED: return "Could not connect to \(target.authority): nothing answered there. Is the server running?"
        case .dns: return "Could not find host \"\(target.host)\""
        case .tls(let s): return "TLS failed with \(target.authority) (\(s)). If the server is plaintext, turn TLS off; for a self-signed certificate, allow insecure."
        default: return "\(target.authority): \(e.localizedDescription)"
        }
    }

    private func fail(_ why: String) {
        guard closed == nil else { return }
        closed = why
        if let k = ready { ready = nil; k.resume(throwing: GrpcError.connection(why)) }
        for (_, h) in streams { h(.failed(why)) }
        streams = [:]
        waitingForWindow.forEach { $0() }
        waitingForWindow = []
        conn?.cancel()
    }

    public func close() { queue.async { self.fail("Connection closed") } }

    private func send(_ d: Data) { conn?.send(content: d, completion: .contentProcessed { [weak self] e in if let e { self?.fail(e.localizedDescription) } }) }

    private func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data { self.buffer += data; self.parse() }
            if let err { self.fail(Self.describe(err, target: self.target)); return }
            if done { self.fail(self.gotSettings ? "The server closed the connection" : "\(self.target.authority) closed the connection — is it a gRPC (HTTP/2) server\(self.target.tls ? "" : ", or does it want TLS") ?"); return }
            if self.closed == nil { self.receive() }
        }
    }

    // MARK: Frames

    static func u32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
    static func setting(_ id: UInt16, _ v: UInt32, into d: inout Data) { d += Data([UInt8(id >> 8), UInt8(id & 0xFF)]); d += u32(v) }
    static func frame(type: UInt8, flags: UInt8, stream: UInt32, payload: Data) -> Data {
        let n = payload.count
        var f = Data([UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF), type, flags])
        f += u32(stream & 0x7FFF_FFFF)
        return f + payload
    }

    private func parse() {
        while buffer.count >= 9 {
            let b = [UInt8](buffer.prefix(9))
            let len = Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2])
            guard buffer.count >= 9 + len else { return }
            let type = b[3], flags = b[4]
            let stream = (UInt32(b[5]) << 24 | UInt32(b[6]) << 16 | UInt32(b[7]) << 8 | UInt32(b[8])) & 0x7FFF_FFFF
            let start = buffer.startIndex + 9
            let payload = Data(buffer[start..<start + len])
            buffer = Data(buffer[(start + len)...])
            handle(type: type, flags: flags, stream: stream, payload: payload)
            if closed != nil { return }
        }
    }

    private func unpad(_ p: Data, flags: UInt8, priority: Bool = false) -> Data {
        var d = p
        var pad = 0
        if flags & 0x8 != 0, let first = d.first { pad = Int(first); d = d.dropFirst() }
        if priority { d = d.dropFirst(5) }
        return pad > 0 && pad <= d.count ? Data(d.dropLast(pad)) : Data(d)
    }

    private func handle(type: UInt8, flags: UInt8, stream: UInt32, payload: Data) {
        switch type {
        case 0x0:   // DATA
            let body = unpad(payload, flags: flags)
            // Give the window back at once: we buffer everything, the user reads it on screen.
            if !payload.isEmpty {
                send(Self.frame(type: 0x8, flags: 0, stream: 0, payload: Self.u32(UInt32(payload.count))))
                if flags & 0x1 == 0 { send(Self.frame(type: 0x8, flags: 0, stream: stream, payload: Self.u32(UInt32(payload.count)))) }
            }
            let end = flags & 0x1 != 0
            streams[stream]?(.data(body, endStream: end))
            if end { streams[stream] = nil }
        case 0x1, 0x9:   // HEADERS, CONTINUATION
            if type == 0x1 {
                headerBlock = (stream, unpad(payload, flags: flags, priority: flags & 0x20 != 0), flags & 0x1 != 0)
            } else {
                headerBlock?.data += payload
            }
            // A server can't grow a header block forever (CONTINUATION flood).
            if (headerBlock?.data.count ?? 0) > Self.maxHeaderBlock { fail("The server sent more than 1 MB of headers"); return }
            if flags & 0x4 != 0, let hb = headerBlock {
                headerBlock = nil
                do {
                    let h = try decoder.decode(hb.data)
                    streams[hb.stream]?(.headers(h, endStream: hb.endStream))
                    if hb.endStream { streams[hb.stream] = nil }
                } catch {
                    fail("Could not read the server's headers (HPACK): \(error)")
                }
            }
        case 0x3:   // RST_STREAM
            let code = payload.count >= 4 ? payload.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) } : 0
            streams[stream]?(.reset(code))
            streams[stream] = nil
        case 0x4:   // SETTINGS
            if flags & 0x1 != 0 { return }
            let p = [UInt8](payload)
            var i = 0
            while i + 6 <= p.count {
                let id = UInt16(p[i]) << 8 | UInt16(p[i + 1])
                let v = Int(UInt32(p[i + 2]) << 24 | UInt32(p[i + 3]) << 16 | UInt32(p[i + 4]) << 8 | UInt32(p[i + 5]))
                if id == 0x4 {
                    let delta = v - peerInitialWindow
                    peerInitialWindow = v
                    for k in streamSendWindows.keys { streamSendWindows[k]! += delta }
                }
                if id == 0x5 { peerMaxFrame = v }
                i += 6
            }
            send(Self.frame(type: 0x4, flags: 0x1, stream: 0, payload: Data()))
            gotSettings = true
            if !isReady { isReady = true; ready?.resume(); ready = nil }
            wakeWriters()
        case 0x6:   // PING
            if flags & 0x1 == 0 { send(Self.frame(type: 0x6, flags: 0x1, stream: 0, payload: payload)) }
        case 0x7:   // GOAWAY
            let code = payload.count >= 8 ? UInt32(payload[payload.startIndex + 4]) << 24 | UInt32(payload[payload.startIndex + 5]) << 16 | UInt32(payload[payload.startIndex + 6]) << 8 | UInt32(payload[payload.startIndex + 7]) : 0
            let debug = payload.count > 8 ? String(decoding: payload.dropFirst(8), as: UTF8.self) : ""
            fail("The server closed the connection (GOAWAY \(code)\(debug.isEmpty ? "" : ": " + debug))")
        case 0x8:   // WINDOW_UPDATE
            guard payload.count >= 4 else { return }
            let inc = Int(payload.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) } & 0x7FFF_FFFF)
            if stream == 0 { connectionSendWindow += inc } else { streamSendWindows[stream, default: peerInitialWindow] += inc }
            wakeWriters()
        default: break   // PRIORITY, PUSH_PROMISE (disabled), unknown: ignored
        }
    }

    private func wakeWriters() {
        let w = waitingForWindow
        waitingForWindow = []
        w.forEach { $0() }
    }

    // MARK: Streams

    /// Opens a stream with a request header block. Events arrive on the connection's queue.
    public func open(headers: [(String, String)], endStream: Bool = false, events: @escaping @Sendable (Event) -> Void) async throws -> UInt32 {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt32, Error>) in
            queue.async {
                if let c = self.closed { k.resume(throwing: GrpcError.connection(c)); return }
                let id = self.nextStream
                self.nextStream += 2
                self.streams[id] = events
                self.streamSendWindows[id] = self.peerInitialWindow
                let block = HPACK.encode(headers)
                // One HEADERS frame, CONTINUATION for the rest
                var chunks: [Data] = []
                var rest = block
                repeat { chunks.append(Data(rest.prefix(self.peerMaxFrame))); rest = Data(rest.dropFirst(self.peerMaxFrame)) } while !rest.isEmpty
                for (i, c) in chunks.enumerated() {
                    let last = i == chunks.count - 1
                    let flags: UInt8 = (last ? 0x4 : 0) | (i == 0 && endStream ? 0x1 : 0)
                    self.send(Self.frame(type: i == 0 ? 0x1 : 0x9, flags: flags, stream: id, payload: c))
                }
                k.resume(returning: id)
            }
        }
    }

    /// Sends body bytes, waiting for flow-control window when the server asks to slow down.
    public func send(stream: UInt32, data: Data, endStream: Bool) async throws {
        var rest = data
        repeat {
            let chunk: Data = try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
                func attempt() {
                    if let c = self.closed { k.resume(throwing: GrpcError.connection(c)); return }
                    let window = min(self.connectionSendWindow, self.streamSendWindows[stream] ?? 0, self.peerMaxFrame)
                    if rest.isEmpty || window > 0 {
                        let n = min(window, rest.count)
                        let c = Data(rest.prefix(n))
                        self.connectionSendWindow -= n
                        self.streamSendWindows[stream, default: 0] -= n
                        let last = n == rest.count
                        self.send(Self.frame(type: 0x0, flags: last && endStream ? 0x1 : 0, stream: stream, payload: c))
                        k.resume(returning: c)
                    } else {
                        self.waitingForWindow.append(attempt)
                    }
                }
                self.queue.async(execute: attempt)
            }
            rest = Data(rest.dropFirst(chunk.count))
        } while !rest.isEmpty
    }

    public func reset(stream: UInt32) {
        queue.async {
            self.send(Self.frame(type: 0x3, flags: 0, stream: stream, payload: Self.u32(0x8)))   // CANCEL
            self.streams[stream] = nil
        }
    }
}
