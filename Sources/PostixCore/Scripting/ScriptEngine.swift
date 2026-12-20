import CryptoKit
import Foundation
import JavaScriptCore

/// The request as scripts see it (`pm.request`): before {{variables}} in Pre-request, as sent in Post-response.
public struct ScriptRequest: Codable, Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [Header]
    public var body: String?

    public init(url: String, method: String, headers: [Header], body: String?) {
        self.url = url; self.method = method; self.headers = headers; self.body = body
    }

    public init(_ t: CurlTemplate) {
        self.init(url: t.url, method: t.method, headers: t.headers, body: t.body.flatMap { String(data: $0, encoding: .utf8) })
    }

    public init(_ r: CurlRequest) {
        self.init(url: r.url.absoluteString, method: r.method, headers: r.headers, body: r.body.flatMap { String(data: $0, encoding: .utf8) })
    }
}

public struct ScriptResponse: Codable, Equatable, Sendable {
    public var code: Int
    public var status: String
    public var headers: [Header]
    public var body: String?
    public var responseTime: Double
    public var responseSize: Int

    public init(code: Int, headers: [Header], body: Data, responseTime: Double) {
        self.code = code
        self.status = HTTPURLResponse.localizedString(forStatusCode: code).capitalized
        self.headers = headers
        self.body = String(decoding: body, as: UTF8.self)
        self.responseTime = (responseTime * 10).rounded() / 10
        self.responseSize = body.count
    }
}

public struct TestResult: Codable, Equatable, Sendable {
    public var name: String
    public var passed: Bool
    public var error: String?
    public var skipped: Bool?
    public init(name: String, passed: Bool, error: String? = nil, skipped: Bool? = nil) {
        self.name = name; self.passed = passed; self.error = error; self.skipped = skipped
    }
}

public struct ScriptOutcome: Sendable {
    public var request: ScriptRequest?
    public var locals: [String: String] = [:]
    public var skip = false
    public var error: String?
    public var tests: [TestResult] = []
    public var logs: [String] = []
    /// Set by pm.visualizer.set in this script.
    public var visualization: Visualization?
    /// pm.visualizer.clear() was the last visualizer call.
    public var visualizationCleared = false
}

/// Runs the Pre-request and Post-response scripts of one run, one at a time on its own queue
/// (JavaScriptCore is single-threaded). Variables live in the shared `VariableStore`.
public final class ScriptEngine: @unchecked Sendable {
    public enum Kind: String, Sendable { case pre = "prerequest", post = "test" }

    public let hasPre: Bool
    public let hasPost: Bool
    /// Syntax errors found when the scripts were compiled; the run should not start with them.
    public private(set) var compileErrors: [String] = []

    private let store: VariableStore
    private let iterationCount: Int?
    private let queue = DispatchQueue(label: "postix.scripts", qos: .userInitiated)

    /// How long a script may compute (waiting for pm.sendRequest doesn't count); `while(true){}` is then stopped.
    nonisolated(unsafe) public static var timeLimit: Duration = .seconds(30)
    private let watch = Watch()

    /// Time of the current run, read by JavaScriptCore's watchdog on the script thread.
    final class Watch {
        var start = ContinuousClock.now
        var waited: Duration = .zero
        var limit: Duration = .seconds(30)
        var fired = false
        func reset(_ limit: Duration) { start = .now; waited = .zero; fired = false; self.limit = limit }
    }

    /// JSContextGroupSetExecutionTimeLimit is exported by JavaScriptCore but not in its public headers.
    typealias ShouldTerminate = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Bool
    typealias SetTimeLimit = @convention(c) (OpaquePointer?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    static let setTimeLimit: SetTimeLimit? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit")
        .map { unsafeBitCast($0, to: SetTimeLimit.self) }
    private var ctx: JSContext!
    private var logs: [String] = []
    private var exception: String?
    private let transport: HTTPTransport
    private let insecure: Bool

    /// - transport: used by pm.sendRequest.
    /// For pm.cookies and pm.cookies.jar(); nil = only the response's own Set-Cookie headers.
    private let cookieJar: CookieJar?

    public init(pre: String, post: String, store: VariableStore, iterationCount: Int? = nil, insecure: Bool = false,
                transport: HTTPTransport = URLSessionTransport(), cookieJar: CookieJar? = nil) {
        self.cookieJar = cookieJar
        self.store = store
        self.iterationCount = iterationCount
        self.hasPre = !pre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.hasPost = !post.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.transport = transport
        self.insecure = insecure
        queue.sync { setUp(pre: pre, post: post) }
    }

    /// Names shown to scripts as pm.info.requestName, pm.environment.name and pm.execution.location.
    public struct Context: Sendable {
        public var requestName: String?
        public var environmentName: String?
        public var location: [String]
        /// The Runner's current data-file row (pm.iterationData, {{column}}); nil outside a data run.
        public var iterationData: RunDataRow?
        public init(requestName: String? = nil, environmentName: String? = nil, location: [String] = [], iterationData: RunDataRow? = nil) {
            self.requestName = requestName; self.environmentName = environmentName; self.location = location
            self.iterationData = iterationData
        }
    }

    public func run(_ kind: Kind, request: ScriptRequest, response: ScriptResponse? = nil,
                    locals: [String: String], iteration: Int, context: Context = Context()) async -> ScriptOutcome {
        await withCheckedContinuation { c in
            queue.async { c.resume(returning: self.execute(kind, request, response, locals, iteration, context)) }
        }
    }

    // MARK: - Execution (on `queue`)

    private struct Input: Encodable {
        var iteration: Int
        var iterationCount: Int?
        var requestId: String
        var request: ScriptRequest
        var response: ScriptResponse?
        var locals: [String: String]
        var requestName: String?
        var environmentName: String?
        var location: [String]
        /// JSON object text of the data row.
        var iterationData: String?
    }

    private struct Output: Decodable {
        var request: ScriptRequest
        var locals: [String: String]
        var skip: Bool
        var error: String?
        var tests: [TestResult]
        var visualizer: Visualization?
        var visualizerCleared: Bool?
    }

    private func execute(_ kind: Kind, _ request: ScriptRequest, _ response: ScriptResponse?,
                         _ locals: [String: String], _ iteration: Int, _ context: Context) -> ScriptOutcome {
        logs = []
        exception = nil
        let input = Input(iteration: iteration, iterationCount: iterationCount, requestId: UUID().uuidString.lowercased(),
                          request: request, response: response, locals: locals,
                          requestName: context.requestName, environmentName: context.environmentName, location: context.location,
                          iterationData: context.iterationData?.json)
        guard let json = try? JSONEncoder().encode(input) else { return ScriptOutcome(error: "internal: input") }
        watch.reset(Self.timeLimit)
        ctx.objectForKeyedSubscript("__begin").call(withArguments: [kind.rawValue, String(decoding: json, as: UTF8.self)])
        var guardCount = 0
        while exception == nil, guardCount < 10_000,
              ctx.objectForKeyedSubscript("__runTimer").call(withArguments: []).toBool() {
            guardCount += 1
        }
        let raw = ctx.objectForKeyedSubscript("__end").call(withArguments: [])?.toString() ?? ""
        var outcome = ScriptOutcome(logs: logs)
        if let out = try? JSONDecoder().decode(Output.self, from: Data(raw.utf8)) {
            outcome.request = out.request
            outcome.locals = out.locals
            outcome.skip = out.skip
            outcome.tests = out.tests
            outcome.error = out.error
            outcome.visualization = out.visualizer
            outcome.visualizationCleared = out.visualizerCleared ?? false
        }
        if watch.fired {
            outcome.error = "The \(kind == .pre ? "Pre-request" : "Post-response") script ran longer than \(Self.timeLimit.components.seconds) s and was stopped (an endless loop?)"
        } else if outcome.error == nil, let e = exception { outcome.error = e }
        return outcome
    }

    // MARK: - Setup

    private func setUp(pre: String, post: String) {
        ctx = JSContext()
        ctx.name = "Postix scripts"
        // Asked about once a second while a script runs; says stop when its own time (not network waits) is over the limit.
        Self.setTimeLimit?(JSContextGetGroup(ctx.jsGlobalContextRef), 1, scriptWatchdog, Unmanaged.passUnretained(watch).toOpaque())
        ctx.exceptionHandler = { [weak self] _, value in
            self?.exception = value?.toString() ?? "JavaScript error"
        }
        let native = JSValue(newObjectIn: ctx)!
        func def(_ name: String, _ block: Any) { native.setObject(block, forKeyedSubscript: name as NSString) }

        let store = self.store
        def("log", { [weak self] (level: String, text: String) in
            guard let self else { return }
            if self.logs.count < 500 { self.logs.append(level == "log" ? text : "[\(level)] \(text)") }
        } as @convention(block) (String, String) -> Void)
        def("varGet", { (scope: String, key: String) -> Any in
            guard let s = VarScope(rawValue: scope), let v = store.get(s, key) else { return NSNull() }
            return v
        } as @convention(block) (String, String) -> Any)
        def("varSet", { (scope: String, key: String, value: String) in
            if let s = VarScope(rawValue: scope) { store.set(s, key, value) }
        } as @convention(block) (String, String, String) -> Void)
        def("varUnset", { (scope: String, key: String) in
            if let s = VarScope(rawValue: scope) { store.unset(s, key) }
        } as @convention(block) (String, String) -> Void)
        def("varClear", { (scope: String) in
            if let s = VarScope(rawValue: scope) { store.clear(s) }
        } as @convention(block) (String) -> Void)
        def("varAll", { (scope: String) -> String in
            let all = VarScope(rawValue: scope).map { store.all($0) } ?? [:]
            return String(decoding: (try? JSONEncoder().encode(all)) ?? Data("{}".utf8), as: UTF8.self)
        } as @convention(block) (String) -> String)
        def("lookup", { (key: String) -> Any in store.lookup(key) ?? NSNull() } as @convention(block) (String) -> Any)
        def("replaceIn", { (text: String, localsJSON: String) -> String in
            store.replaceIn(text, locals: Self.decodeLocals(localsJSON))
        } as @convention(block) (String, String) -> String)
        def("sendRequest", { [weak self] (specJSON: String, localsJSON: String) -> String in
            self?.sendRequest(specJSON, locals: Self.decodeLocals(localsJSON)) ?? #"{"error":"engine gone"}"#
        } as @convention(block) (String, String) -> String)
        let jar = cookieJar
        func cookieURL(_ s: String) -> URL? {
            guard let u = URL(string: s.contains("://") ? s : "https://" + s), u.host != nil else { return nil }
            return u
        }
        def("cookieAll", { (url: String) -> String in
            guard let jar else { return "null" }
            guard let u = cookieURL(url) else { return "[]" }
            let list = jar.cookies(for: u).map { c -> [String: Any] in
                var o: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
                                        "secure": c.secure, "httpOnly": c.httpOnly, "hostOnly": c.hostOnly]
                if let e = c.expires { o["expires"] = ISO8601DateFormatter().string(from: e) }
                return o
            }
            return String(decoding: (try? JSONSerialization.data(withJSONObject: list)) ?? Data("[]".utf8), as: UTF8.self)
        } as @convention(block) (String) -> String)
        def("cookieSet", { (url: String, name: String, value: String, optsJSON: String) -> String in
            guard let jar else { return "Cookie jar is not available here" }
            guard let u = cookieURL(url) else { return "Invalid URL: \(url)" }
            let o = (try? JSONSerialization.jsonObject(with: Data(optsJSON.utf8))) as? [String: Any] ?? [:]
            var expires: Date?
            if let e = o["expires"] as? String { expires = ISO8601DateFormatter().date(from: e) }
            else if let e = o["expires"] as? Double { expires = Date(timeIntervalSince1970: e > 1e11 ? e / 1000 : e) }
            jar.set(u, name: name, value: value, path: o["path"] as? String ?? "/", expires: expires,
                    secure: o["secure"] as? Bool ?? false, httpOnly: o["httpOnly"] as? Bool ?? false)
            return ""
        } as @convention(block) (String, String, String, String) -> String)
        def("cookieUnset", { (url: String, name: String) -> String in
            guard let jar else { return "Cookie jar is not available here" }
            guard let u = cookieURL(url) else { return "Invalid URL: \(url)" }
            jar.unset(u, name: name); return ""
        } as @convention(block) (String, String) -> String)
        def("cookieClear", { (url: String) -> String in
            guard let jar else { return "Cookie jar is not available here" }
            guard let u = cookieURL(url) else { return "Invalid URL: \(url)" }
            jar.clear(u); return ""
        } as @convention(block) (String) -> String)
        def("uuid", { UUID().uuidString.lowercased() } as @convention(block) () -> String)
        def("uuidv1", { UUIDv1.make() } as @convention(block) () -> String)
        def("randomHex", { (n: Int) -> String in
            Self.hex(Data((0..<max(0, min(n, 1024))).map { _ in UInt8.random(in: 0...255) }))
        } as @convention(block) (Int) -> String)
        def("utf8ToHex", { (s: String) in Self.hex(Data(s.utf8)) } as @convention(block) (String) -> String)
        def("hexToUtf8", { (h: String) in String(decoding: Self.unhex(h), as: UTF8.self) } as @convention(block) (String) -> String)
        def("latin1ToHex", { (s: String) in Self.hex(s.data(using: .isoLatin1, allowLossyConversion: true) ?? Data()) } as @convention(block) (String) -> String)
        def("hexToLatin1", { (h: String) in String(data: Self.unhex(h), encoding: .isoLatin1) ?? "" } as @convention(block) (String) -> String)
        def("hexToBase64", { (h: String) in Self.unhex(h).base64EncodedString() } as @convention(block) (String) -> String)
        def("base64ToHex", { (b: String) -> String in
            var s = b.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while s.count % 4 != 0 { s += "=" }
            return Self.hex(Data(base64Encoded: s) ?? Data())
        } as @convention(block) (String) -> String)
        def("digest", { (alg: String, h: String) in Self.digest(alg, Self.unhex(h)) } as @convention(block) (String, String) -> String)
        def("hmac", { (alg: String, m: String, k: String) in Self.hmac(alg, Self.unhex(m), key: Self.unhex(k)) } as @convention(block) (String, String, String) -> String)

        ctx.setObject(native, forKeyedSubscript: "__native" as NSString)
        ctx.evaluateScript(visualizerRendererJS)
        ctx.evaluateScript(postmanPrelude)
        if let e = exception { compileErrors.append("Internal script error: \(e)"); exception = nil }

        let compile = ctx.objectForKeyedSubscript("__compile")!
        if hasPre, let err = compile.call(withArguments: [Kind.pre.rawValue, Self.normalize(pre)])?.toString(), !err.isEmpty {
            compileErrors.append("Pre-request: \(err)")
        }
        if hasPost, let err = compile.call(withArguments: [Kind.post.rawValue, Self.normalize(post)])?.toString(), !err.isEmpty {
            compileErrors.append("Post-response: \(err)")
        }
        exception = nil
    }

    /// Smart quotes typed or pasted from documents break JavaScript; Postman snippets never use them.
    static func normalize(_ src: String) -> String {
        src.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
    }

    // MARK: - pm.sendRequest (synchronous for the script, so callbacks run before the script ends)

    private struct SendSpec: Decodable { var url: String; var method: String; var headers: [Header]; var body: String? }

    private func sendRequest(_ specJSON: String, locals: [String: String]) -> String {
        func fail(_ m: String) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: ["error": m])) ?? Data(), as: UTF8.self)
        }
        guard let spec = try? JSONDecoder().decode(SendSpec.self, from: Data(specJSON.utf8)) else { return fail("pm.sendRequest: invalid request") }
        let template = CurlTemplate(url: spec.url, method: spec.method, headers: spec.headers, body: spec.body.map { Data($0.utf8) })
        let req: CurlRequest
        do { req = try template.resolve { self.store.replaceIn($0, locals: locals) } } catch { return fail(error.localizedDescription) }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        let transport = self.transport
        let options = TransportOptions(insecure: insecure, followRedirects: true)
        Task.detached {
            do { box.value = .success(try await transport.send(req.urlRequest(), options: options)) }
            catch { box.value = .failure(error) }
            sem.signal()
        }
        let waitStart = ContinuousClock.now
        sem.wait()
        watch.waited += ContinuousClock.now - waitStart
        switch box.value {
        case .success(let r)?:
            let resp = ScriptResponse(code: r.status, headers: r.headers, body: r.body, responseTime: r.durationMs)
            return String(decoding: (try? JSONEncoder().encode(resp)) ?? Data(), as: UTF8.self)
        case .failure(let e)?: return fail(e.localizedDescription)
        case nil: return fail("pm.sendRequest: no response")
        }
    }

    private final class ResultBox: @unchecked Sendable { var value: Result<HTTPResponse, Error>? }

    // MARK: - Helpers

    static func decodeLocals(_ json: String) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func unhex(_ h: String) -> Data {
        var d = Data(capacity: h.count / 2)
        var it = h.utf8.makeIterator()
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        while let a = it.next(), let b = it.next() {
            if let x = nib(a), let y = nib(b) { d.append(x << 4 | y) }
        }
        return d
    }

    static func digest(_ alg: String, _ d: Data) -> String {
        switch alg {
        case "MD5": return hex(Data(Insecure.MD5.hash(data: d)))
        case "SHA1": return hex(Data(Insecure.SHA1.hash(data: d)))
        case "SHA384": return hex(Data(SHA384.hash(data: d)))
        case "SHA512": return hex(Data(SHA512.hash(data: d)))
        default: return hex(Data(SHA256.hash(data: d)))
        }
    }

    static func hmac(_ alg: String, _ d: Data, key: Data) -> String {
        let k = SymmetricKey(data: key)
        switch alg {
        case "MD5": return hex(Data(HMAC<Insecure.MD5>.authenticationCode(for: d, using: k)))
        case "SHA1": return hex(Data(HMAC<Insecure.SHA1>.authenticationCode(for: d, using: k)))
        case "SHA384": return hex(Data(HMAC<SHA384>.authenticationCode(for: d, using: k)))
        case "SHA512": return hex(Data(HMAC<SHA512>.authenticationCode(for: d, using: k)))
        default: return hex(Data(HMAC<SHA256>.authenticationCode(for: d, using: k)))
        }
    }
}

/// JavaScriptCore's watchdog asks this once the time slice is over. It doesn't ask again after a "no",
/// so a "no" re-arms it for the next second.
private func scriptWatchdog(_ ctx: OpaquePointer?, _ info: UnsafeMutableRawPointer?) -> Bool {
    guard let info, let ctx else { return true }
    let w = Unmanaged<ScriptEngine.Watch>.fromOpaque(info).takeUnretainedValue()
    if (ContinuousClock.now - w.start) - w.waited > w.limit { w.fired = true; return true }
    ScriptEngine.setTimeLimit?(JSContextGetGroup(ctx), 1, scriptWatchdog, info)
    return false
}
