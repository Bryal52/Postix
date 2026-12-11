import Foundation

/// What came back from the server.
public struct HTTPResponse: Codable, Equatable, Sendable {
    public var status: Int
    public var headers: [Header]
    public var body: Data
    /// Milliseconds from sending to the last byte.
    public var durationMs: Double

    public init(status: Int, headers: [Header], body: Data, durationMs: Double) {
        self.status = status; self.headers = headers; self.body = body; self.durationMs = durationMs
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public struct TransportOptions: Hashable, Sendable {
    /// Accept any TLS certificate (curl -k).
    public var insecure = false
    public var followRedirects = false
    /// Bodies bigger than this are stopped (an endless or huge answer would eat all memory). 0 = no limit.
    public var maxBodyBytes = TransportOptions.defaultMaxBody
    public static let defaultMaxBody = 256 << 20
    public init(insecure: Bool = false, followRedirects: Bool = false, maxBodyBytes: Int = TransportOptions.defaultMaxBody) {
        self.insecure = insecure; self.followRedirects = followRedirects; self.maxBodyBytes = maxBodyBytes
    }
}

public enum TransportError: Error, LocalizedError, Equatable {
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Request cancelled"
        case .failed(let m): return m
        }
    }
}

/// Sends one HTTP request. Swap it for a fake in tests, or for another stack (proxy, recording, …).
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, options: TransportOptions) async throws -> HTTPResponse
}

/// The real network, through URLSession. One ephemeral session per option set: no shared cookies or cache.
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [TransportOptions: URLSession] = [:]
    private var optionsBySession: [ObjectIdentifier: TransportOptions] = [:]

    /// A body being received: collected here so it can be stopped at the size limit.
    private final class Pending {
        var data = Data()
        var response: URLResponse?
        var tooBig = false
        let limit: Int
        let done: (Result<(Data, URLResponse?), Error>) -> Void
        init(limit: Int, done: @escaping (Result<(Data, URLResponse?), Error>) -> Void) { self.limit = limit; self.done = done }
    }
    private struct TaskKey: Hashable { let session: ObjectIdentifier; let task: Int }
    private var pending: [TaskKey: Pending] = [:]
    private func key(_ session: URLSession, _ task: URLSessionTask) -> TaskKey {
        TaskKey(session: ObjectIdentifier(session), task: task.taskIdentifier)
    }

    public override init() { super.init() }

    deinit { sessions.values.forEach { $0.finishTasksAndInvalidate() } }

    private func session(for options: TransportOptions) -> URLSession {
        lock.withLock {
            if let s = sessions[options] { return s }
            let config = URLSessionConfiguration.ephemeral
            config.httpMaximumConnectionsPerHost = 64
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            sessions[options] = s
            optionsBySession[ObjectIdentifier(s)] = options
            return s
        }
    }

    private func options(of session: URLSession) -> TransportOptions {
        lock.withLock { optionsBySession[ObjectIdentifier(session)] ?? TransportOptions() }
    }

    public func send(_ request: URLRequest, options: TransportOptions) async throws -> HTTPResponse {
        // Only the web, whoever built the request (the editor, a script's pm.sendRequest, an import): file:// reads local files.
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw TransportError.failed("Only http:// and https:// URLs can be sent")
        }
        let start = ContinuousClock.now
        do {
            let (data, response) = try await receive(request, options: options)
            let d = ContinuousClock.now - start
            let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
            let http = response as? HTTPURLResponse
            let headers = (http?.allHeaderFields ?? [:]).map { Header("\($0.key)", "\($0.value)") }
                .sorted { $0.name.lowercased() < $1.name.lowercased() }
            return HTTPResponse(status: http?.statusCode ?? 0, headers: headers, body: data, durationMs: ms)
        } catch {
            if (error as? URLError)?.code == .cancelled { throw TransportError.cancelled }
            throw TransportError.failed(error.localizedDescription)
        }
    }

    private func receive(_ request: URLRequest, options: TransportOptions) async throws -> (Data, URLResponse?) {
        let session = session(for: options)
        let task = session.dataTask(with: request)
        let k = key(session, task)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, URLResponse?), Error>) in
                lock.withLock { pending[k] = Pending(limit: options.maxBodyBytes) { c.resume(with: $0) } }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let p = lock.withLock { pending[key(session, dataTask)] }
        p?.response = response
        if let p, p.limit > 0, response.expectedContentLength > Int64(p.limit) {   // too big already by its Content-Length
            p.tooBig = true
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let p = lock.withLock({ pending[key(session, dataTask)] }), !p.tooBig else { return }
        if p.limit > 0, p.data.count + data.count > p.limit { p.tooBig = true; dataTask.cancel(); return }
        p.data.append(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let p = lock.withLock({ pending.removeValue(forKey: key(session, task)) }) else { return }
        if p.tooBig {
            p.done(.failure(TransportError.failed("Response is bigger than \(p.limit >> 20) MB, stopped")))
        } else if let error {
            p.done(.failure(error))
        } else {
            p.done(.success((p.data, p.response)))
        }
    }

    // curl does not follow redirects unless -L is given.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Followed redirects to another site lose Authorization and Cookie, as in curl (no token leaks to a third party).
        completionHandler(options(of: session).followRedirects ? Redact.redirect(request, from: task.originalRequest?.url) : nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if options(of: session).insecure, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// Answers from a closure instead of the network (tests, demos, offline work).
public struct MockTransport: HTTPTransport {
    public let handler: @Sendable (URLRequest) throws -> HTTPResponse
    public init(_ handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) { self.handler = handler }
    public func send(_ request: URLRequest, options: TransportOptions) async throws -> HTTPResponse { try handler(request) }
}
