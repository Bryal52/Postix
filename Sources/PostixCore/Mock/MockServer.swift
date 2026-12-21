import Foundation
import Network

/// One request the mock server answered.
public struct MockHit: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var method: String
    public var path: String
    public var status: Int
    /// The example used; nil when nothing matched (404).
    public var example: String?
    public var durationMs: Double
}

public enum MockServerError: LocalizedError, Equatable {
    case portInUse(Int)
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .portInUse(let p): return "Port \(p) is already in use. Pick another one."
        case .failed(let m): return "The mock server could not start: \(m)"
        }
    }
}

/// A small HTTP/1.1 server on 127.0.0.1 that answers with saved examples. Keep-alive is supported.
/// Only this computer can reach it.
public final class MockServer: @unchecked Sendable {
    public private(set) var port: Int = 0
    public var url: String { "http://127.0.0.1:\(port)" }
    /// Called on the server's queue for every answered request.
    public var onHit: (@Sendable (MockHit) -> Void)?

    private let queue = DispatchQueue(label: "postix.mock")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var matcher: MockMatcher
    private let lock = NSLock()

    /// The Host header names this machine: 127.0.0.1, localhost or [::1], with any port. No header (HTTP/1.0) passes.
    public static func localHost(_ host: String?) -> Bool {
        guard var h = host?.trimmingCharacters(in: .whitespaces).lowercased(), !h.isEmpty else { return host == nil }
        if h.hasPrefix("[") { h = String(h[h.index(after: h.startIndex)..<(h.firstIndex(of: "]") ?? h.endIndex)]) }
        else if let colon = h.lastIndex(of: ":") { h = String(h[..<colon]) }
        return h == "127.0.0.1" || h == "localhost" || h == "::1"
    }

    static let maxHead = 64 * 1024
    static let maxBody = 16 * 1024 * 1024

    public init(collection: RequestCollection) {
        matcher = MockMatcher(collection: collection)
    }

    /// New examples are served right away.
    public func update(collection: RequestCollection) {
        let m = MockMatcher(collection: collection)
        lock.lock(); matcher = m; lock.unlock()
    }

    private var currentMatcher: MockMatcher { lock.lock(); defer { lock.unlock() }; return matcher }

    /// The first port from `from` that nothing listens on (127.0.0.1).
    public static func freePort(from: Int = 4010) -> Int {
        for p in from..<(from + 500) where isFree(p) { return p }
        return 0
    }

    public static func isFree(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // Old connections in TIME_WAIT don't make a port busy (the listener reuses the address too).
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    /// Starts listening; returns when the port is bound or throws.
    public func start(port: Int) throws {
        guard (1...65535).contains(port) else { throw MockServerError.failed("port must be 1–65535") }
        guard Self.isFree(port) else { throw MockServerError.portInUse(port) }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!)
        params.allowLocalEndpointReuse = true
        let l: NWListener
        do { l = try NWListener(using: params) } catch { throw MockServerError.failed(error.localizedDescription) }
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let e): failure = e; ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { l.cancel(); throw MockServerError.failed("timed out") }
        if let failure { l.cancel(); throw MockServerError.failed(failure.localizedDescription) }
        l.stateUpdateHandler = nil
        listener = l
        self.port = port
        Log.info("mock", "Mock server listening on 127.0.0.1:\(port)")
    }

    public var isRunning: Bool { listener != nil }

    public func stop() {
        guard let l = listener else { return }
        listener = nil
        // Wait until the port is really released, so it can be reused at once.
        let gone = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .cancelled = $0 { gone.signal() } }
        l.cancel()
        _ = gone.wait(timeout: .now() + 2)
        queue.sync {
            for c in connections.values { c.cancel() }
            connections.removeAll()
        }
        Log.info("mock", "Mock server on port \(port) stopped")
    }

    deinit { listener?.cancel() }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        let key = ObjectIdentifier(c)
        connections[key] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[key] = nil
            default: break
            }
        }
        c.start(queue: queue)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { c.cancel(); return }
            self.process(c, buf, eof: done)
        }
    }

    /// Answers every complete request in the buffer, then waits for more.
    private func process(_ c: NWConnection, _ buffer: Data, eof: Bool) {
        var buf = buffer
        while true {
            guard let headEnd = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if buf.count > Self.maxHead { send(c, Self.plain(431, "Request header too large"), close: true); return }
                break
            }
            let head = String(decoding: buf[buf.startIndex..<headEnd.lowerBound], as: UTF8.self)
            var lines = head.components(separatedBy: "\r\n")
            let start = lines.removeFirst().split(separator: " ")
            guard start.count >= 3 else { send(c, Self.plain(400, "Bad request line"), close: true); return }
            let method = String(start[0]), target = String(start[1]), version = String(start[2])
            var headers: [Header] = []
            for l in lines {
                guard let i = l.firstIndex(of: ":") else { continue }
                headers.append(Header(String(l[..<i]).trimmingCharacters(in: .whitespaces),
                                      String(l[l.index(after: i)...]).trimmingCharacters(in: .whitespaces)))
            }
            func value(_ n: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.value }
            // DNS rebinding: a web page can point its own name at 127.0.0.1 and read the examples. Only local names pass.
            guard Self.localHost(value("Host")) else {
                send(c, Self.plain(421, "This mock server answers only requests to 127.0.0.1, localhost or [::1]"), close: true); return
            }
            if value("Transfer-Encoding")?.lowercased().contains("chunked") == true {
                send(c, Self.plain(411, "Chunked request bodies are not supported; send Content-Length"), close: true); return
            }
            let length = Int(value("Content-Length") ?? "0") ?? -1
            guard length >= 0, length <= Self.maxBody else { send(c, Self.plain(413, "Request body too large"), close: true); return }
            let bodyStart = headEnd.upperBound
            guard buf.distance(from: bodyStart, to: buf.endIndex) >= length else { break }   // wait for the rest of the body
            buf = Data(buf[buf.index(bodyStart, offsetBy: length)...])

            let began = Date()
            let reply = currentMatcher.match(method: method, target: target, headers: headers)
            let keep = version == "HTTP/1.1" ? value("Connection")?.lowercased() != "close" : value("Connection")?.lowercased() == "keep-alive"
            send(c, Self.encode(reply, keepAlive: keep), close: !keep)
            let path = String(target.split(separator: "?", maxSplits: 1).first ?? "/")
            onHit?(MockHit(method: method.uppercased(), path: path, status: reply.status, example: reply.exampleName,
                           durationMs: Date().timeIntervalSince(began) * 1000))
            if !keep { return }
        }
        if eof { c.cancel(); return }
        read(c, buffer: buf)
    }

    private func send(_ c: NWConnection, _ data: Data, close: Bool) {
        c.send(content: data, completion: .contentProcessed { _ in if close { c.cancel() } })
    }

    static func encode(_ r: MockMatcher.Reply, keepAlive: Bool) -> Data {
        var head = "HTTP/1.1 \(r.status) \(HTTPURLResponse.localizedString(forStatusCode: r.status).capitalized)\r\n"
        for h in r.headers where !h.name.contains("\r") && !h.name.contains("\n") && !h.value.contains("\r") && !h.value.contains("\n") {
            head += "\(h.name): \(h.value)\r\n"
        }
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return Data(head.utf8) + r.body
    }

    static func plain(_ status: Int, _ text: String) -> Data {
        let body = Data(text.utf8)
        return encode(.init(status: status, headers: [Header("Content-Type", "text/plain; charset=utf-8"), Header("Content-Length", "\(body.count)")],
                            body: body, exampleName: nil), keepAlive: false)
    }
}
