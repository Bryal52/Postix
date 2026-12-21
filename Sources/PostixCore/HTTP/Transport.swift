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
    /// NTLM login for this request. NTLM is a connection-level challenge (it goes to the session delegate, not the
    /// task's), so requests with a login get their own session, keyed by it.
    public var ntlm: NTLM.Credentials?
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
    /// Client certificates and proxy (Settings → Certificates & Proxy); nil = system defaults, no certificates.
    public let configuredNetwork: NetworkConfig?
    /// nil while Certificates & Proxy is switched off in Settings → Features: system defaults then.
    public var network: NetworkConfig? { Feature.certificatesProxy.isOn ? configuredNetwork : nil }
    private var networkGeneration = -1

    /// A body being received: collected here so it can be stopped at the size limit.
    private final class Pending {
        var data = Data()
        var response: URLResponse?
        var tooBig = false
        /// Set by the delegate when it had to refuse a login (proxy 407): the reason shown instead of "cancelled".
        var refused: String?
        let limit: Int
        let done: (Result<(Data, URLResponse?), Error>) -> Void
        init(limit: Int, done: @escaping (Result<(Data, URLResponse?), Error>) -> Void) { self.limit = limit; self.done = done }
    }
    private struct TaskKey: Hashable { let session: ObjectIdentifier; let task: Int }
    private var pending: [TaskKey: Pending] = [:]
    private func key(_ session: URLSession, _ task: URLSessionTask) -> TaskKey {
        TaskKey(session: ObjectIdentifier(session), task: task.taskIdentifier)
    }

    public init(network: NetworkConfig? = .shared) { self.configuredNetwork = network; super.init() }

    deinit { sessions.values.forEach { $0.finishTasksAndInvalidate() } }

    private func session(for options: TransportOptions) -> URLSession {
        let gen = Feature.certificatesProxy.isOn ? (configuredNetwork?.generation ?? 0) + 1 : 0
        let net = network?.settings
        return lock.withLock {
            if gen != networkGeneration {   // settings changed: new sessions pick up the new proxy and certificates
                sessions.values.forEach { $0.finishTasksAndInvalidate() }
                sessions = [:]
                networkGeneration = gen
            }
            if let s = sessions[options] { return s }
            let config = URLSessionConfiguration.ephemeral
            if let proxy = net?.proxy.dictionary { config.connectionProxyDictionary = proxy }
            config.httpMaximumConnectionsPerHost = 64
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            // No stored credentials: logins (proxy, mTLS) are answered only by this delegate, never by a system dialog.
            config.urlCredentialStorage = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            // Offline: fail at once with a clear reason instead of waiting for a connection to come back.
            // Loopback and LAN servers keep working with no internet at all.
            config.waitsForConnectivity = false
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
        // Offline (the default): nothing leaves this Mac and its local network. Checked before any connection.
        if let url = request.url, let why = NetworkMode.blockReason(for: url) { NetworkMode.blocked(); throw TransportError.failed(why) }
        var request = request
        if let url = request.url, url.scheme?.lowercased() == "http", let network, network.viaCustomProxy(url) {
            let user = network.settings.proxy.username
            if !user.isEmpty {   // plain HTTP through a proxy: the login rides on the request (CONNECT tunnels use the challenge)
                request.setValue("Basic " + Data("\(user):\(network.proxyPassword)".utf8).base64EncodedString(), forHTTPHeaderField: "Proxy-Authorization")
            }
        }
        let start = ContinuousClock.now
        do {
            let (data, response) = try await receive(request, options: options)
            let d = ContinuousClock.now - start
            let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
            let http = response as? HTTPURLResponse
            if http?.statusCode == 407, let url = request.url, network?.viaCustomProxy(url) == true {
                let user = network?.settings.proxy.username ?? ""
                throw TransportError.failed(user.isEmpty
                    ? "The proxy asks for a login (407). Add a username and password in Settings → Certificates & Proxy."
                    : "The proxy did not accept the login for \"\(user)\" (407). Check it in Settings → Certificates & Proxy.")
            }
            let headers = (http?.allHeaderFields ?? [:]).map { Header("\($0.key)", "\($0.value)") }
                .sorted { $0.name.lowercased() < $1.name.lowercased() }
            return HTTPResponse(status: http?.statusCode ?? 0, headers: headers, body: data, durationMs: ms)
        } catch let e as TransportError {
            throw e
        } catch {
            if (error as? URLError)?.code == .cancelled { throw TransportError.cancelled }
            if let url = request.url, let host = url.host, url.scheme?.lowercased() == "https",
               case .failure(let certError)? = network?.identity(host: host, port: url.port ?? 443) {
                throw TransportError.failed(certError.localizedDescription)   // the set-up certificate could not be used
            }
            if let url = request.url, url.scheme?.lowercased() == "https", certificateWasAsked(url),
               network?.certificate(host: url.host ?? "", port: url.port ?? 443) == nil,
               [.networkConnectionLost, .secureConnectionFailed, .clientCertificateRequired, .clientCertificateRejected].contains((error as? URLError)?.code) {
                let target = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "")
                throw TransportError.failed("\(target) asks for a client certificate. Add one for this host in Settings → Certificates & Proxy.")
            }
            if let url = request.url, network?.viaCustomProxy(url) == true, let proxyMessage = proxyExplain(error) {
                throw TransportError.failed(proxyMessage)
            }
            throw TransportError.failed(Self.explain(error, url: request.url, timeout: request.timeoutInterval))
        }
    }

    /// What went wrong, in words that say what to do: offline, no such host, nothing listening, timeout.
    public static func explain(_ error: Error, url: URL?, timeout: TimeInterval) -> String {
        let host = url?.host ?? "the server"
        let target = url?.port.map { "\(host):\($0)" } ?? host
        switch (error as? URLError)?.code {
        case .notConnectedToInternet?, .dataNotAllowed?, .internationalRoamingOff?:
            return "No internet connection. Requests to localhost and your local network still work."
        case .cannotFindHost?, .dnsLookupFailed?:
            return "Could not find host \"\(host)\". Check the address, or your internet connection."
        case .cannotConnectToHost?:
            return "Could not connect to \(target): nothing answered there. Is the server running?"
        case .networkConnectionLost?:
            return "The connection to \(target) was lost."
        case .timedOut?:
            return String(format: "No response in %.4g s (timeout)", timeout)
        case .clientCertificateRequired?:
            return "\(target) asks for a client certificate. Add one for this host in Settings → Certificates & Proxy."
        case .clientCertificateRejected?:
            return "\(target) rejected the client certificate. Check that it's the right one in Settings → Certificates & Proxy."
        default:
            return error.localizedDescription
        }
    }

    private var certificateAsked: Set<String> = []
    private func noteCertificateAsked(host: String, port: Int) { _ = lock.withLock { certificateAsked.insert("\(host.lowercased()):\(port)") } }
    private func certificateWasAsked(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return lock.withLock { certificateAsked.contains("\(host):\(url.port ?? 443)") }
    }

    /// A failure that comes from the custom proxy itself: it isn't running, or refused the tunnel.
    private func proxyExplain(_ error: Error) -> String? {
        guard let p = network?.settings.proxy else { return nil }
        let target = "\(p.host.trimmingCharacters(in: .whitespaces)):\(p.port)"
        let ns = error as NSError
        if ns.domain == kCFErrorDomainCFNetwork as String {
            switch ns.code {
            case 306, 310: return "Could not reach the proxy \(target), or it refused the connection. Change it in Settings → Certificates & Proxy."
            case 307: return "The proxy \(target) did not accept the login (407). Check it in Settings → Certificates & Proxy."
            default: break
            }
        }
        switch (error as? URLError)?.code {
        case .cannotConnectToHost?, .cannotFindHost?, .dnsLookupFailed?:
            return "Could not reach the proxy \(target). Is it running? Change it in Settings → Certificates & Proxy."
        case .userAuthenticationRequired?, .userCancelledAuthentication?:
            return p.username.isEmpty
                ? "The proxy \(target) asks for a login (407). Add a username and password in Settings → Certificates & Proxy."
                : "The proxy \(target) did not accept the login for \"\(p.username)\" (407). Check it in Settings → Certificates & Proxy."
        default:
            return nil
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
        if let reason = p.refused {
            p.done(.failure(TransportError.failed(reason)))
        } else if p.tooBig {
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
        // Offline: a local server must not be able to send us out to the internet with a redirect.
        if options(of: session).followRedirects, let url = request.url, let why = NetworkMode.blockReason(for: url) {
            lock.withLock { pending[key(session, task)]?.refused = why }
            NetworkMode.blocked()
            completionHandler(nil)
            task.cancel()
            return
        }
        // Followed redirects to another site lose Authorization and Cookie, as in curl (no token leaks to a third party).
        completionHandler(options(of: session).followRedirects ? Redact.redirect(request, from: task.originalRequest?.url) : nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if options(of: session).insecure, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else if space.authenticationMethod == NSURLAuthenticationMethodNTLM, let c = options(of: session).ntlm {
            // URLSession runs the three NTLM legs on one connection; answered once, then the server's 401 shows as it is.
            if challenge.previousFailureCount == 0 {
                completionHandler(.useCredential, URLCredential(user: c.qualifiedUser, password: c.password, persistence: .none))
            } else {
                completionHandler(.rejectProtectionSpace, nil)
            }
        } else if space.authenticationMethod == NSURLAuthenticationMethodClientCertificate {
            if case .success(let identity)? = network?.identity(host: space.host, port: space.port) {
                // mTLS: answer with the certificate set up for this host
                completionHandler(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
            } else {
                // None set up (or it can't be opened): go on without one. Never the system's identity picker.
                noteCertificateAsked(host: space.host, port: space.port)
                completionHandler(.rejectProtectionSpace, nil)
            }
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// The custom proxy's 407: log in once with the saved username and password; a second ask means they're wrong.
    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.isProxy() {
            // Answered here and only here: once with the saved login, otherwise refused with a reason.
            // Falling through to default handling would let macOS show its own proxy password dialog.
            let proxy = network?.settings.proxy
            let user = proxy?.mode == .custom ? (proxy?.username ?? "") : ""
            if !user.isEmpty, challenge.previousFailureCount == 0, let network {
                completionHandler(.useCredential, URLCredential(user: user, password: network.proxyPassword, persistence: .none))
                return
            }
            let where_ = "\(space.host):\(space.port)"
            let reason: String
            if proxy?.mode != .custom {
                reason = "The system proxy \(where_) asks for a login (407). Choose Custom proxy in Settings → Certificates & Proxy and enter it there."
            } else if user.isEmpty {
                reason = "The proxy \(where_) asks for a login (407). Add a username and password in Settings → Certificates & Proxy."
            } else {
                reason = "The proxy \(where_) did not accept the login for \"\(user)\" (407). Check it in Settings → Certificates & Proxy."
            }
            lock.withLock { pending[key(session, task)]?.refused = reason }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        if space.authenticationMethod == NSURLAuthenticationMethodClientCertificate
            || space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            urlSession(session, didReceive: challenge, completionHandler: completionHandler)
            return
        }
        if space.authenticationMethod == NSURLAuthenticationMethodNTLM {
            // Normally answered by the session-level handler (NTLM is per connection); same rules here.
            urlSession(session, didReceive: challenge, completionHandler: completionHandler)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

/// Answers from a closure instead of the network (tests, demos, offline work).
public struct MockTransport: HTTPTransport {
    public let handler: @Sendable (URLRequest) throws -> HTTPResponse
    public init(_ handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) { self.handler = handler }
    public func send(_ request: URLRequest, options: TransportOptions) async throws -> HTTPResponse { try handler(request) }
}
