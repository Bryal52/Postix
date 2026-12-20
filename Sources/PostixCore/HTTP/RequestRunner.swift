import Foundation

/// Everything that happened when one request was run: what was sent, what came back, scripts' results.
public struct Execution: Codable, Equatable, Identifiable, Sendable {
    public struct Sent: Codable, Equatable, Sendable {
        public var method: String
        public var url: String
        public var headers: [Header]
        public var body: Data?
        public init(method: String, url: String, headers: [Header], body: Data?) {
            self.method = method; self.url = url; self.headers = headers; self.body = body
        }
    }

    public var id = UUID()
    public var date = Date()
    public var sent: Sent?
    public var response: HTTPResponse?
    /// Network error, a script error that stopped the request, or a bad URL.
    public var error: String?
    /// An error thrown by a Post-response script (the response is still there).
    public var scriptError: String?
    public var skipped = false
    public var tests: [TestResult] = []
    public var logs: [String] = []
    /// Local variables (pm.variables) at the end of the run.
    public var locals: [String: String] = [:]
    /// Shown instead of an empty body when History no longer keeps it.
    public var note: String?
    /// The page made by pm.visualizer.set in a Post-response script (Visualize tab).
    public var visualization: Visualization?

    public init() {}

    public var passed: Int { tests.filter { $0.passed && $0.skipped != true }.count }
    public var failed: Int { tests.filter { !$0.passed }.count + (scriptError == nil ? 0 : 1) }
}

/// Runs one request the way Postman does:
/// Pre-request scripts (collection → folders → request) → {{variables}} → send → Post-response scripts in the same order.
public final class RequestRunner: @unchecked Sendable {
    public let store: VariableStore
    public let transport: HTTPTransport
    /// Where OAuth 2.0 tokens are kept (the app's encrypted store; a fresh one in tests).
    public var oauthTokens: OAuthTokenStore = .shared
    /// Cookies kept between requests (the app's jar); nil = none sent or kept (tests, one-off runs).
    public var cookieJar: CookieJar?

    public init(store: VariableStore = VariableStore(), transport: HTTPTransport = URLSessionTransport()) {
        self.store = store
        self.transport = transport
    }

    public struct Input: Sendable {
        public var spec: RequestSpec
        /// Outermost first; usually `collection.scriptChain(for:)`, or just the request's own scripts.
        public var scripts: [Scripts]
        public var iteration: Int
        public var iterationCount: Int?
        public var context: ScriptEngine.Context
        /// Local variables to start with (a flow's extracted values): above environment, collection and globals.
        public var locals: [String: String]

        public init(spec: RequestSpec, scripts: [Scripts] = [], iteration: Int = 0, iterationCount: Int? = nil,
                    context: ScriptEngine.Context = .init(), locals: [String: String] = [:]) {
            self.spec = spec; self.scripts = scripts; self.iteration = iteration
            self.iterationCount = iterationCount; self.context = context; self.locals = locals
        }
    }

    /// Script syntax errors, so a UI can refuse to run before sending anything.
    public func compileErrors(_ scripts: [Scripts]) -> [String] {
        scripts.filter { !$0.isEmpty }.flatMap {
            ScriptEngine(pre: $0.pre, post: $0.post, store: store, transport: transport).compileErrors
        }
    }

    public func run(_ input: Input) async -> Execution {
        var ex = Execution()
        if input.spec.isGrpc {   // gRPC calls run from their own tab, not through the HTTP runner
            ex.skipped = true
            ex.error = "gRPC requests are invoked from their tab"
            return ex
        }
        // An auth type switched off in Settings → Features: say so rather than send without auth.
        if let why = Feature.authRefusal(input.spec.auth.type) { ex.error = why; return ex }
        // Switched-off features do no work here: no scripts, no cookie jar.
        let cookieJar = Feature.cookieJar.isOn ? self.cookieJar : nil
        var template: CurlTemplate
        do { template = try input.spec.template() } catch {
            ex.error = error.localizedDescription
            return ex
        }
        let engines = (Feature.scripts.isOn ? input.scripts : []).filter { !$0.isEmpty }.map {
            ScriptEngine(pre: $0.pre, post: $0.post, store: store, iterationCount: input.iterationCount,
                         insecure: template.insecure, transport: transport, cookieJar: cookieJar)
        }
        let compile = engines.flatMap(\.compileErrors)
        if !compile.isEmpty { ex.error = compile.joined(separator: "\n"); return ex }

        // Pre-request scripts, each seeing what the previous one changed.
        var locals: [String: String] = input.locals
        let original = ScriptRequest(template)
        for engine in engines where engine.hasPre {
            let out = await engine.run(.pre, request: ScriptRequest(template), locals: locals,
                                       iteration: input.iteration, context: input.context)
            ex.logs += out.logs
            ex.tests += out.tests
            locals = out.locals
            if let err = out.error { ex.error = "Pre-request script error: \(err)"; ex.locals = locals; return ex }
            if let r = out.request { template.apply(r, original: original) }
            if out.skip { ex.skipped = true; ex.locals = locals; return ex }
        }

        var request: CurlRequest
        // Data-file values sit under locals, above environment, collection and globals.
        let data = Feature.runnerData.isOn ? input.context.iterationData?.values ?? [:] : [:]
        let fill: (String) -> String = { self.store.replaceIn($0, locals: data.merging(locals) { $1 }) }
        do { request = try template.resolve(fill) } catch {
            ex.error = error.localizedDescription
            ex.locals = locals
            return ex
        }
        // Auth that needs the final values: an OAuth 2.0 token, an AWS signature (Digest answers the server's 401 below).
        let auth = input.spec.auth
        func hasAuthorization() -> Bool { request.header("Authorization") != nil }
        switch auth.type {
        case .oauth2 where !hasAuthorization():
            let a = OAuth2.resolved(auth, fill)
            do {
                let t = try await OAuth2.token(for: a, transport: transport, store: oauthTokens, insecure: request.insecure)
                let prefix = a.oauthHeaderPrefix.trimmingCharacters(in: .whitespaces)
                request.headers.append(Header("Authorization", prefix.isEmpty ? t.accessToken : "\(prefix) \(t.accessToken)"))
            } catch {
                ex.error = error.localizedDescription
                ex.locals = locals
                return ex
            }
        case .awsV4:
            AWSSigV4.sign(&request, accessKey: fill(auth.awsAccessKey), secretKey: fill(auth.awsSecretKey),
                          region: fill(auth.awsRegion).trimmingCharacters(in: .whitespaces),
                          service: fill(auth.awsService).trimmingCharacters(in: .whitespaces), sessionToken: fill(auth.awsSessionToken))
        case .jwt:
            do {
                let token = try JWT.token(for: auth, fill: fill)
                if auth.jwtInHeader {
                    if !hasAuthorization() {
                        let prefix = fill(auth.jwtHeaderPrefix).trimmingCharacters(in: .whitespaces)
                        request.headers.append(Header("Authorization", prefix.isEmpty ? token : "\(prefix) \(token)"))
                    }
                } else {
                    let key = fill(auth.jwtQueryKey).trimmingCharacters(in: .whitespaces)
                    if var c = URLComponents(url: request.url, resolvingAgainstBaseURL: false), !key.isEmpty {
                        c.percentEncodedQueryItems = (c.percentEncodedQueryItems ?? []) + [URLQueryItem(name: key, value: token)]
                        if let u = c.url { request.url = u }
                    }
                }
            } catch {
                ex.error = error.localizedDescription
                ex.locals = locals
                return ex
            }
        default: break
        }
        if let jar = cookieJar, request.header("Cookie") == nil, let c = jar.header(for: request.url) {
            request.headers.append(Header("Cookie", c))
        }
        ex.sent = .init(method: request.method, url: request.url.absoluteString, headers: request.headers, body: request.body)
        ex.date = Date()

        var options = TransportOptions(insecure: request.insecure, followRedirects: request.followRedirects)
        // NTLM: the transport answers the server's challenges with this login, all three legs on one connection.
        if auth.type == .ntlm {
            options.ntlm = NTLM.Credentials(user: fill(auth.username), password: fill(auth.password),
                                            domain: fill(auth.ntlmDomain).trimmingCharacters(in: .whitespaces), workstation: fill(auth.ntlmWorkstation))
        }
        do {
            ex.response = try await transport.send(request.urlRequest(), options: options)
            // Digest: the first answer is a 401 with the challenge; answer it once.
            if auth.type == .digest, ex.response?.status == 401, !hasAuthorization(),
               let c = ex.response?.header("WWW-Authenticate").flatMap(DigestAuth.challenge) {
                request.headers.append(Header("Authorization", DigestAuth.authorization(c, method: request.method, uri: DigestAuth.uri(request.url),
                                                                                         username: fill(auth.username), password: fill(auth.password))))
                ex.sent = .init(method: request.method, url: request.url.absoluteString, headers: request.headers, body: request.body)
                ex.response = try await transport.send(request.urlRequest(), options: options)
            }
        } catch {
            ex.error = error.localizedDescription
        }
        if let jar = cookieJar, let r = ex.response { jar.store(r.headers, from: request.url) }

        // Post-response scripts run even after a network error (pm.response is then absent), as in Postman.
        let scriptResponse = ex.response.map { ScriptResponse(code: $0.status, headers: $0.headers, body: $0.body, responseTime: $0.durationMs) }
        for engine in engines where engine.hasPost {
            let out = await engine.run(.post, request: ScriptRequest(request), response: scriptResponse,
                                       locals: locals, iteration: input.iteration, context: input.context)
            ex.logs += out.logs
            ex.tests += out.tests
            if !Feature.visualizer.isOn { ex.visualization = nil }
            else if let v = out.visualization { ex.visualization = v } else if out.visualizationCleared { ex.visualization = nil }
            locals = out.locals.isEmpty ? locals : out.locals
            if let err = out.error, ex.scriptError == nil { ex.scriptError = err }
        }
        ex.locals = locals
        return ex
    }

    /// Runs a request from a collection: collection and environment variables are loaded, scripts chained
    /// environment → collection → folders → request (pre and post alike).
    public func run(_ requestId: UUID, in collection: RequestCollection, iteration: Int = 0,
                    environment: RequestEnvironment? = nil) async -> Execution? {
        guard let path = collection.path(to: requestId) else { return nil }
        store.replaceAll(.collection, collection.variableValues)
        if let env = environment { store.replaceAll(.environment, env.dictionary) }
        let location = [collection.name] + path.folders.map(\.name) + [path.request.name]
        return await run(Input(spec: path.request.spec, scripts: (environment?.scriptChain ?? []) + collection.scriptChain(for: requestId), iteration: iteration,
                               context: .init(requestName: path.request.name, environmentName: environment?.name, location: location)))
    }
}
