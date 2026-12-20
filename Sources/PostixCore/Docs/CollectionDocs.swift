import Foundation

/// One self-contained HTML page documenting a collection: for whoever builds the app on top of the API.
/// Offline (no CDN, no web fonts), light and dark, printable. Secrets never reach it:
/// Secret variables, auth passwords, tokens and keys, cookie values and fields that look like secrets are hidden.
public enum CollectionDocs {
    public struct Options: Sendable {
        /// Shown in the header; with `fillValues`, its values replace {{variables}}.
        public var environment: RequestEnvironment?
        /// Replace {{variables}} with values from the environment, collection variables and globals.
        /// Secret and secret-looking variables are never filled.
        public var fillValues = false
        public var globals: [EnvVariable] = []
        public var generated = Date()
        public var languages: [SnippetLanguage] = [.curl, .javaHttpClient, .jsFetch, .pythonRequests]
        public init(environment: RequestEnvironment? = nil, fillValues: Bool = false, globals: [EnvVariable] = []) {
            self.environment = environment; self.fillValues = fillValues; self.globals = globals
        }
    }

    public static func fileName(_ c: RequestCollection) -> String {
        let safe = c.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        return "\(safe.isEmpty ? "Collection" : safe) – API docs.html"
    }

    public static func html(_ c: RequestCollection, options o: Options = Options()) -> String {
        var b = Builder(collection: c, options: o)
        return b.page()
    }

    // MARK: Secrets

    static let secretWords = ["token", "secret", "password", "passwd", "pwd", "apikey", "api_key", "api-key", "private",
                              "credential", "session", "cookie", "auth", "signature", "cvv", "cvc", "pin", "pan",
                              "cardnumber", "card_number", "card-number", "otp"]

    /// A name (variable, header, field) whose value must never be shown.
    public static func looksSecret(_ name: String) -> Bool {
        let n = name.lowercased()
        if n == "pin" || n == "pan" || n == "otp" { return true }
        return secretWords.filter { $0.count > 3 }.contains { n.contains($0) }
    }

    static let hidden = "<hidden>"
    private static let varRef = try! NSRegularExpression(pattern: #"^\s*\{\{\s*[^{}]+\s*\}\}\s*$"#)
    private static let anyVar = try! NSRegularExpression(pattern: #"\{\{\s*([^{}]+?)\s*\}\}"#)

    /// `{{name}}` and nothing else: safe to show, it's only a reference.
    static func isReference(_ v: String) -> Bool {
        varRef.firstMatch(in: v, range: NSRange(v.startIndex..., in: v)) != nil
    }

    /// The value for a secret-looking name: its {{reference}} if that's all it is, otherwise hidden.
    static func guarded(_ value: String) -> String {
        if value.isEmpty { return "" }
        return isReference(value) ? value.trimmingCharacters(in: .whitespaces) : hidden
    }

    static func variables(in s: String) -> [String] {
        anyVar.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
    }

    private static let jsonPair = try! NSRegularExpression(
        pattern: #"("((?:[^"\\]|\\.)*)")(\s*:\s*)("(?:[^"\\]|\\.)*"|-?\d[\d.eE+\-]*)"#)

    /// JSON text with the values of secret-looking keys hidden; key order and layout kept.
    public static func maskJSON(_ s: String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in jsonPair.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 2))
            let value = ns.substring(with: m.range(at: 4))
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 3))
            if looksSecret(key) {
                let inner = value.hasPrefix("\"") ? String(value.dropFirst().dropLast()) : value
                out += isReference(inner) || inner.isEmpty ? value : "\"\(hidden)\""
            } else {
                out += value
            }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// A header whose value is a credential.
    static func isSecretHeader(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "api-key", "apikey"].contains(n) || looksSecret(n)
    }
}

// MARK: - Page builder

private struct Builder {
    let collection: RequestCollection
    let options: CollectionDocs.Options
    /// What {{name}} may become (secrets left out).
    let values: [String: String]
    /// Every variable name that must stay a {{reference}}.
    let protected: Set<String>
    var requestCount = 0

    init(collection: RequestCollection, options: CollectionDocs.Options) {
        self.collection = collection
        self.options = options
        var protected = Set<String>()
        var values: [String: String] = [:]
        func take(_ key: String, _ value: String, secret: Bool) {
            if secret || CollectionDocs.looksSecret(key) { protected.insert(key); values[key] = nil; return }
            values[key] = value
        }
        // Postman's precedence: environment over collection over globals.
        for g in options.globals where g.enabled && !g.key.isEmpty { take(g.key, g.value, secret: g.type == .secret) }
        for v in collection.variables where v.enabled && !v.key.isEmpty { take(v.key, v.value, secret: false) }
        for e in options.environment?.values ?? [] where e.enabled && !e.key.isEmpty { take(e.key, e.value, secret: e.type == .secret) }
        // Variables used inside credentials are never filled, whatever their type.
        func walk(_ items: [CollectionItem]) {
            for item in items {
                switch item {
                case .folder(let f): walk(f.items)
                case .request(let r):
                    let a = r.spec.auth
                    for s in [a.token, a.username, a.password, a.apiValue, a.oauthClientId, a.oauthClientSecret, a.awsAccessKey, a.awsSecretKey] {
                        CollectionDocs.variables(in: s).forEach { protected.insert($0) }
                    }
                }
            }
        }
        walk(collection.items)
        for p in protected { values[p] = nil }
        self.values = options.fillValues ? values : [:]
        self.protected = protected
    }

    func fill(_ s: String) -> String {
        guard !values.isEmpty, s.contains("{{") else { return s }
        var out = s
        for name in CollectionDocs.variables(in: s) {
            guard let v = values[name] else { continue }
            out = out.replacingOccurrences(of: "{{\(name)}}", with: v)
            out = out.replacingOccurrences(of: "{{ \(name) }}", with: v)
        }
        return out
    }

    func e(_ s: String) -> String { Markdown.escape(s) }

    /// Text with {{variables}} marked up (escaped).
    func withVars(_ s: String) -> String {
        let filled = fill(s)
        let ns = filled as NSString
        var out = "", last = 0
        for m in Self.varPattern.matches(in: filled, range: NSRange(location: 0, length: ns.length)) {
            out += e(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            out += "<span class=\"var\">\(e(ns.substring(with: m.range)))</span>"
            last = m.range.location + m.range.length
        }
        return out + e(ns.substring(from: last))
    }

    // MARK: Safe copy of a request

    /// The request as documentation may show it: credentials replaced, secret-looking values hidden.
    func safe(_ spec: RequestSpec) -> RequestSpec {
        var s = spec
        let g = CollectionDocs.guarded
        s.headers = s.headers.map { h in var h = h; if CollectionDocs.isSecretHeader(h.key) { h.value = g(h.value) }; return h }
        let params = s.params
        if params.contains(where: { CollectionDocs.looksSecret($0.key) }) {
            s.params = params.map { p in var p = p; if CollectionDocs.looksSecret(p.key) { p.value = g(p.value) }; return p }
        }
        s.body.urlencoded = s.body.urlencoded.map { p in var p = p; if CollectionDocs.looksSecret(p.key) { p.value = g(p.value) }; return p }
        s.body.form = s.body.form.map { p in var p = p; if CollectionDocs.looksSecret(p.key) && !p.isFile { p.value = g(p.value) }; return p }
        if s.body.mode == .raw { s.body.raw = CollectionDocs.maskJSON(s.body.raw) }
        if s.body.mode == .graphql { s.body.graphqlVariables = CollectionDocs.maskJSON(s.body.graphqlVariables) }
        var a = s.auth
        func cred(_ v: String, _ placeholder: String) -> String { CollectionDocs.isReference(v) ? v.trimmingCharacters(in: .whitespaces) : (v.isEmpty ? "" : placeholder) }
        a.token = cred(a.token, "<token>")
        a.username = cred(a.username, "<username>")
        a.password = cred(a.password, "<password>")
        a.apiValue = cred(a.apiValue, "<api-key>")
        a.oauthClientId = cred(a.oauthClientId, "<client-id>")
        a.oauthClientSecret = cred(a.oauthClientSecret, "<client-secret>")
        a.awsAccessKey = cred(a.awsAccessKey, "<access-key>")
        a.awsSecretKey = cred(a.awsSecretKey, "<secret-key>")
        switch a.type {
        case .none, .bearer, .basic, .apiKey, .oauth2, .digest, .awsV4: s.auth = a
        case .jwt:
            // The signed token is made from a secret: show where it goes, never the token.
            s.auth = RequestAuth()
            if a.jwtInHeader, !s.headers.contains(where: { $0.key.caseInsensitiveCompare("Authorization") == .orderedSame }) {
                let prefix = a.jwtHeaderPrefix.trimmingCharacters(in: .whitespaces)
                s.headers.append(KV("Authorization", prefix.isEmpty ? "<JWT>" : "\(prefix) <JWT>"))
            }
        default: s.auth = RequestAuth()   // NTLM and anything newer: no credentials in the docs
        }
        return s
    }

    // MARK: Page

    mutating func page() -> String {
        let tree = navTree(collection.items)
        let main = sections(collection.items, depth: 0)
        let date = Self.dateFormatter.string(from: options.generated)
        var meta = ["Generated \(e(date))", "\(requestCount) request\(requestCount == 1 ? "" : "s")"]
        if let env = options.environment {
            meta.append("Environment: <b>\(e(env.name))</b>" + (options.fillValues ? " · values filled in" : ""))
        }
        let title = collection.name.isEmpty ? "Collection" : collection.name
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="generator" content="Postix">
        <title>\(e(title)) — API documentation</title>
        <style>\(Self.css)</style>
        </head>
        <body>
        <aside id="nav">
          <div class="brand"><span class="logo"></span><span>\(e(title))</span></div>
          <div class="search"><input id="q" type="search" placeholder="Search requests…" autocomplete="off" spellcheck="false"></div>
          <nav id="tree">\(tree)</nav>
          <p id="nothing" hidden>Nothing found</p>
          <div class="foot">Made with Postix</div>
        </aside>
        <main id="main">
          <header class="doc-head">
            <h1>\(e(title))</h1>
            <div class="meta">\(meta.joined(separator: " <span class=\"dot\">·</span> "))</div>
            \(collection.description.isEmpty ? "" : "<div class=\"md\">\(Markdown.html(collection.description))</div>")
            \(variablesSection())
            <p class="note">Credentials are not included: tokens, passwords, keys, cookies and fields that look like secrets are shown as <code>&lt;hidden&gt;</code> or as their <span class="var">{{variable}}</span>.</p>
          </header>
          \(main)
        </main>
        <script>\(Self.js)</script>
        </body>
        </html>
        """
    }

    func variablesSection() -> String {
        var rows: [(String, String, String)] = []
        let envKeys = Set((options.environment?.values ?? []).filter { $0.enabled }.map(\.key))
        for v in collection.variables where v.enabled && !v.key.isEmpty {
            let over = envKeys.contains(v.key) ? " · overridden by \(options.environment?.name ?? "")" : ""
            rows.append((v.key, value(v.key, v.value, secret: false), "Collection" + over))
        }
        if let env = options.environment {
            for v in env.values where v.enabled && !v.key.isEmpty {
                rows.append((v.key, value(v.key, v.value, secret: v.type == .secret), env.name))
            }
        }
        guard !rows.isEmpty else { return "" }
        let body = rows.map { "<tr><td><code>\(e($0.0))</code></td><td>\($0.1)</td><td class=\"dim\">\(e($0.2))</td></tr>" }.joined()
        return """
        <details class="vars"\(options.fillValues ? " open" : "")><summary>Variables (\(rows.count))</summary>
        <table><thead><tr><th>Name</th><th>Value</th><th>From</th></tr></thead><tbody>\(body)</tbody></table></details>
        """
    }

    func value(_ key: String, _ v: String, secret: Bool) -> String {
        if secret || protected.contains(key) || CollectionDocs.looksSecret(key) { return "<span class=\"secret\">secret</span>" }
        return options.fillValues ? "<code>\(e(v))</code>" : "<span class=\"dim\">filled in by your environment</span>"
    }

    func navTree(_ items: [CollectionItem]) -> String {
        var h = "<ul>"
        for item in items {
            switch item {
            case .folder(let f):
                h += "<li class=\"nf\"><a class=\"fold\" href=\"#f-\(f.id.uuidString)\">\(e(f.name))</a>\(navTree(f.items))</li>"
            case .request(let r) where r.spec.grpc != nil:
                let g = r.spec.grpc!
                h += "<li class=\"nr\" data-s=\"\(e((r.name + " grpc " + g.url + " " + g.method).lowercased()))\"><a href=\"#r-\(r.id.uuidString)\">"
                    + "<span class=\"m m-grpc\">gRPC</span><span class=\"n\">\(e(r.name))</span></a></li>"
            case .request(let r):
                let m = r.spec.method.uppercased()
                h += "<li class=\"nr\" data-s=\"\(e((r.name + " " + m + " " + safeURL(r.spec.url)).lowercased()))\"><a href=\"#r-\(r.id.uuidString)\">"
                    + "<span class=\"m m-\(Self.methodClass(m))\">\(e(Self.short(m)))</span><span class=\"n\">\(e(r.name))</span></a></li>"
            }
        }
        return h + "</ul>"
    }

    mutating func sections(_ items: [CollectionItem], depth: Int) -> String {
        var h = ""
        for item in items {
            switch item {
            case .folder(let f):
                let level = min(depth + 2, 3)
                h += "<section class=\"folder\" id=\"f-\(f.id.uuidString)\"><h\(level) class=\"fh\">\(Self.folderIcon)\(e(f.name))</h\(level)>"
                if !f.description.isEmpty { h += "<div class=\"md\">\(Markdown.html(f.description))</div>" }
                h += sections(f.items, depth: depth + 1) + "</section>"
            case .request(let r):
                requestCount += 1
                h += request(r)
            }
        }
        return h
    }

    func request(_ r: SavedRequest) -> String {
        if let g = r.spec.grpc { return grpc(r, g) }
        let s = safe(r.spec)
        let m = s.method.uppercased()
        let url = fill(s.url)
        var h = "<article class=\"req\" id=\"r-\(r.id.uuidString)\" data-s=\"\(e((r.name + " " + m + " " + s.url).lowercased()))\">"
        h += "<h3><span class=\"m m-\(Self.methodClass(m))\">\(e(m))</span>\(e(r.name))</h3>"
        h += "<div class=\"url\"><code>\(withVars(s.url))</code>\(copyButton(url))</div>"
        if !r.description.isEmpty { h += "<div class=\"md\">\(Markdown.html(r.description))</div>" }

        h += auth(s.auth)
        // Path variables: Postman's /:id segments
        let pathVars = Self.pathVariables(s.url)
        if !pathVars.isEmpty {
            h += "<h4>Path variables</h4>" + table(["Name"], pathVars.map { [":" + $0] })
        }
        let params = s.params.filter { !$0.key.isEmpty }
        if !params.isEmpty { h += "<h4>Query parameters</h4>" + table(["Name", "Value"], params.map { [$0.key, $0.value] }, vars: true) }
        let headers = s.headers.filter { $0.enabled && !$0.key.isEmpty }
        if !headers.isEmpty { h += "<h4>Headers</h4>" + table(["Name", "Value"], headers.map { [$0.key, $0.value] }, vars: true) }
        h += body(s.body)
        h += snippets(s, id: r.id)
        if !r.examples.isEmpty {
            h += "<h4>Examples <span class=\"count\">\(r.examples.count)</span></h4>"
            for ex in r.examples { h += example(ex) }
        }
        return h + "</article>"
    }

    /// A gRPC call: address, method, metadata and the message; no HTTP code samples.
    func grpc(_ r: SavedRequest, _ g: GrpcSpec) -> String {
        let method = g.method.trimmingCharacters(in: .whitespaces)
        var h = "<article class=\"req\" id=\"r-\(r.id.uuidString)\" data-s=\"\(e((r.name + " grpc " + g.url + " " + method).lowercased()))\">"
        h += "<h3><span class=\"m m-grpc\">gRPC</span>\(e(r.name))</h3>"
        let target = method.isEmpty ? g.url : "\(g.url)  ·  /\(method)"
        h += "<div class=\"url\"><code>\(withVars(g.url))\(method.isEmpty ? "" : " <span class=\"dim\">·</span> /" + e(method))</code>\(copyButton(fill(target)))</div>"
        if !r.description.isEmpty { h += "<div class=\"md\">\(Markdown.html(r.description))</div>" }
        var info: [[String]] = []
        if !method.isEmpty {
            let parts = method.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 { info.append(["Service", parts[0]]); info.append(["Method", parts[1]]) } else { info.append(["Method", method]) }
        }
        let src: String
        switch g.source {
        case .reflection: src = "Server reflection"
        case .protoFile: src = ".proto file" + (g.protoPath.isEmpty ? "" : " (\((g.protoPath as NSString).lastPathComponent))")
        case .descriptorSet: src = "Descriptor set" + (g.protoPath.isEmpty ? "" : " (\((g.protoPath as NSString).lastPathComponent))")
        }
        info.append(["Types from", src])
        let tls = g.url.lowercased().hasPrefix("grpcs://") || g.url.lowercased().hasPrefix("https://")
        info.append(["Transport", tls ? "TLS" : "Plaintext (h2c) unless the address says grpcs://"])
        if g.timeout > 0 { info.append(["Deadline", String(format: "%g s", g.timeout)]) }
        h += "<h4>Call <span class=\"pill\">gRPC</span></h4>" + table(["", ""], info, head: false)
        let md = g.metadata.filter { $0.enabled && !$0.key.isEmpty }
            .map { [$0.key, CollectionDocs.isSecretHeader($0.key) ? CollectionDocs.guarded($0.value) : $0.value] }
        if !md.isEmpty { h += "<h4>Metadata</h4>" + table(["Name", "Value"], md, vars: true) }
        let msg = g.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !msg.isEmpty {
            // Client streaming: several messages separated by a line with ---
            let messages = msg.components(separatedBy: "\n---\n").map { JSONFormat.pretty(fill(CollectionDocs.maskJSON($0))) }
            h += "<h4>Message\(messages.count > 1 ? "s <span class=\"count\">\(messages.count)</span>" : "")</h4>"
            h += messages.map(code).joined()
        }
        if !r.examples.isEmpty {
            h += "<h4>Examples <span class=\"count\">\(r.examples.count)</span></h4>"
            for ex in r.examples { h += example(ex) }
        }
        return h + "</article>"
    }

    func auth(_ a: RequestAuth) -> String {
        let rows: [[String]]
        switch a.type {
        case .none: return ""
        case .bearer: rows = [["Header", "Authorization: Bearer " + (a.token.isEmpty ? "<token>" : a.token)]]
        case .basic: rows = [["Username", a.username.isEmpty ? "<username>" : a.username], ["Password", a.password.isEmpty ? "<password>" : a.password]]
        case .apiKey: rows = [["Key", a.apiKey], ["Value", a.apiValue.isEmpty ? "<api-key>" : a.apiValue], ["Sent in", a.apiInHeader ? "Header" : "Query"]]
        case .oauth2:
            var r = [["Grant", a.oauthGrant.title]]
            if !a.oauthAuthURL.isEmpty, a.oauthGrant == .authorizationCode { r.append(["Auth URL", a.oauthAuthURL]) }
            if !a.oauthTokenURL.isEmpty { r.append(["Token URL", a.oauthTokenURL]) }
            if !a.oauthScope.isEmpty { r.append(["Scope", a.oauthScope]) }
            r.append(["Header", "Authorization: \(a.oauthHeaderPrefix) <access token>"])
            rows = r
        case .digest: rows = [["Username", a.username.isEmpty ? "<username>" : a.username], ["Password", "<password>"]]
        case .awsV4: rows = [["Region", a.awsRegion], ["Service", a.awsService], ["Keys", "<access-key> / <secret-key>"]]
        default: rows = [["Credentials", "Not included"]]   // newer kinds (JWT, NTLM…): their secrets stay out
        }
        return "<h4>Authorization <span class=\"pill\">\(e(a.type.title))</span></h4>" + table(["", ""], rows, vars: true, head: false)
    }

    func body(_ b: RequestBody) -> String {
        switch b.mode {
        case .none: return ""
        case .raw:
            let t = fill(b.raw)
            guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
            return "<h4>Body <span class=\"pill\">\(e(b.language.title))</span></h4>" + code(Self.pretty(t, language: b.language))
        case .graphql:
            var h = "<h4>Body <span class=\"pill\">GraphQL</span></h4>" + code(fill(b.graphqlQuery))
            let v = fill(b.graphqlVariables).trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { h += "<div class=\"sub\">Variables</div>" + code(JSONFormat.pretty(v)) }
            return h
        case .urlencoded:
            let rows = b.urlencoded.filter { $0.enabled && !$0.key.isEmpty }
            return rows.isEmpty ? "" : "<h4>Body <span class=\"pill\">x-www-form-urlencoded</span></h4>" + table(["Name", "Value"], rows.map { [$0.key, $0.value] }, vars: true)
        case .formData:
            let rows = b.form.filter { $0.enabled && !$0.key.isEmpty }
            return rows.isEmpty ? "" : "<h4>Body <span class=\"pill\">form-data</span></h4>"
                + table(["Name", "Value"], rows.map { [$0.key, $0.isFile ? "file" : $0.value] }, vars: true)
        case .binary:
            return "<h4>Body <span class=\"pill\">binary</span></h4><p class=\"dim\">A file</p>"
        }
    }

    func snippets(_ s: RequestSpec, id: UUID) -> String {
        let req = CodeRequest(s, fill: { fill($0) })
        let langs = options.languages
        var tabs = "", panes = ""
        for (n, l) in langs.enumerated() {
            let code = CodeGen.code(req, l)
            tabs += "<button class=\"tab\(n == 0 ? " on" : "")\" data-i=\"\(n)\">\(e(Self.tabTitle(l)))</button>"
            panes += "<div class=\"pane\"\(n == 0 ? "" : " hidden")>\(self.code(code))</div>"
        }
        return "<h4>Example request</h4><div class=\"tabs\"><div class=\"bar\">\(tabs)</div>\(panes)</div>"
    }

    func example(_ ex: ResponseExample) -> String {
        let cls = ex.status >= 500 ? "s5" : ex.status >= 400 ? "s4" : ex.status >= 300 ? "s3" : "s2"
        var h = "<details class=\"ex\"><summary><span class=\"st \(cls)\">\(ex.status)</span><span class=\"n\">\(e(ex.name))</span></summary><div class=\"exb\">"
        // What it was asked with
        let reqHeaders = ex.request.headers.map { [$0.name, CollectionDocs.isSecretHeader($0.name) ? CollectionDocs.guarded($0.value) : $0.value] }
        h += "<div class=\"sub\">Request</div><div class=\"url\"><code><b class=\"m m-\(Self.methodClass(ex.request.method.uppercased()))\">\(e(ex.request.method.uppercased()))</b> \(withVars(safeURL(ex.request.url)))</code></div>"
        if !reqHeaders.isEmpty { h += table(["Name", "Value"], reqHeaders, vars: true) }
        if let b = ex.request.body, !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            h += code(Self.pretty(fill(CollectionDocs.maskJSON(b)), language: nil))
        }
        // What came back
        h += "<div class=\"sub\">Response</div>"
        let resHeaders = ex.headers.map { [$0.name, CollectionDocs.isSecretHeader($0.name) ? CollectionDocs.hidden : $0.value] }
        if !resHeaders.isEmpty { h += table(["Name", "Value"], resHeaders) }
        if ex.binary {
            h += "<p class=\"dim\">Binary body, \(ex.bodyData.count) bytes</p>"
        } else if !ex.body.isEmpty {
            let limit = 200_000
            var text = ex.body
            var cut = ex.truncated
            if text.utf8.count > limit { text = String(decoding: Array(text.utf8.prefix(limit)), as: UTF8.self); cut = true }
            h += code(Self.pretty(CollectionDocs.maskJSON(text), language: nil))
            if cut { h += "<p class=\"dim\">The body is longer; only the start is shown.</p>" }
        }
        return h + "</div></details>"
    }

    func safeURL(_ url: String) -> String {
        var s = RequestSpec()
        s.url = url
        let p = s.params
        guard p.contains(where: { CollectionDocs.looksSecret($0.key) }) else { return url }
        s.params = p.map { var x = $0; if CollectionDocs.looksSecret(x.key) { x.value = CollectionDocs.guarded(x.value) }; return x }
        return s.url
    }

    // MARK: Pieces

    func table(_ head: [String], _ rows: [[String]], vars: Bool = false, head showHead: Bool = true) -> String {
        var h = "<table>"
        if showHead { h += "<thead><tr>" + head.map { "<th>\(e($0))</th>" }.joined() + "</tr></thead>" }
        h += "<tbody>"
        for r in rows {
            h += "<tr>"
            for (n, c) in r.enumerated() {
                let content = n == 0 ? "<code>\(e(c))</code>" : (vars ? withVars(c) : e(c))
                h += "<td>\(content)</td>"
            }
            h += "</tr>"
        }
        return h + "</tbody></table>"
    }

    func code(_ text: String) -> String {
        "<div class=\"code\"><pre><code>\(e(text))</code></pre>\(copyButton(nil))</div>"
    }

    /// `text` nil: copies the code block it sits in.
    func copyButton(_ text: String?) -> String {
        let data = text.map { " data-copy=\"\(e($0))\"" } ?? ""
        return "<button class=\"copy\" title=\"Copy\"\(data)><span>Copy</span></button>"
    }

    static func pretty(_ s: String, language: RawLanguage?) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if language == .json || (language == nil && (t.hasPrefix("{") || t.hasPrefix("["))) { return JSONFormat.pretty(s) }
        if language == .xml || (language == nil && t.hasPrefix("<")) { return XMLFormat.pretty(s) ?? s }
        return s
    }

    static func pathVariables(_ url: String) -> [String] {
        var path = url
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        if let r = path.range(of: "://") { path = String(path[r.upperBound...]) }
        return path.split(separator: "/").dropFirst().compactMap { seg in
            seg.hasPrefix(":") && seg.count > 1 ? String(seg.dropFirst()) : nil
        }
    }

    static func methodClass(_ m: String) -> String {
        ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(m) ? m.lowercased() : "other"
    }

    static func short(_ m: String) -> String {
        switch m { case "DELETE": return "DEL"; case "OPTIONS": return "OPT"; case "PATCH": return "PATCH"; default: return String(m.prefix(5)) }
    }

    static func tabTitle(_ l: SnippetLanguage) -> String {
        switch l {
        case .curl: return "cURL"
        case .javaHttpClient: return "Java"
        case .javaOkHttp: return "OkHttp"
        case .javaRestAssured: return "RestAssured"
        case .jsFetch: return "JavaScript"
        case .nodeAxios: return "Node.js"
        case .pythonRequests: return "Python"
        case .go: return "Go"
        case .csharp: return "C#"
        case .swift: return "Swift"
        case .http: return "HTTP"
        }
    }

    static let varPattern = try! NSRegularExpression(pattern: #"\{\{\s*[^{}]+?\s*\}\}"#)

    static let folderIcon = "<svg class=\"fi\" viewBox=\"0 0 16 16\" aria-hidden=\"true\"><path d=\"M1.5 4.5a1 1 0 0 1 1-1h3.6l1.4 1.5h6a1 1 0 0 1 1 1v6.5a1 1 0 0 1-1 1h-11a1 1 0 0 1-1-1z\"/></svg>"

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy, HH:mm"
        return f
    }()

    // MARK: Style and behaviour

    static let css = """
    :root{--page:#FAFAFB;--surface:#FFFFFF;--alt:#F6F6F8;--side:#F4F4F6;--border:#E2E2E7;--strong:#CFCFD6;--text:#1B1C20;--text2:#62636C;--text3:#9A9BA3;
    --accent:#3E5BD8;--sel:#E3E7FB;--get:#1F8A5B;--post:#B86E00;--put:#2D63C8;--patch:#7A4FD0;--delete:#C4372C;--s2:#1F8A5B;--s3:#2D63C8;--s4:#B86E00;--s5:#C4372C;--grpc:#14807A;
    --mono:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color-scheme:light dark}
    @media (prefers-color-scheme:dark){:root{--page:#1B1C1F;--surface:#212226;--alt:#26272C;--side:#16171A;--border:#2F3036;--strong:#3D3E46;--text:#E8E9EC;--text2:#9B9DA6;--text3:#6A6C75;
    --accent:#7B91F5;--sel:#262B44;--get:#4CC38A;--post:#F0B04B;--put:#6EA0F5;--patch:#A98BFA;--delete:#F07167;--s2:#4CC38A;--s3:#6EA0F5;--s4:#F0B04B;--s5:#F07167;--grpc:#4FC4BC}}
    *{box-sizing:border-box}html{scroll-behavior:smooth;scroll-padding-top:16px}
    body{margin:0;background:var(--page);color:var(--text);font:14px/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;-webkit-font-smoothing:antialiased}
    a{color:var(--accent);text-decoration:none}a:hover{text-decoration:underline}
    code,pre{font-family:var(--mono);font-size:12.5px}
    #nav{position:fixed;inset:0 auto 0 0;width:290px;background:var(--side);border-right:1px solid var(--border);display:flex;flex-direction:column}
    .brand{display:flex;align-items:center;gap:10px;padding:18px 18px 12px;font-weight:650;font-size:15px}
    .logo{width:22px;height:22px;border-radius:6px;background:linear-gradient(135deg,#3E5BD8,#7B91F5);flex:none}
    .search{padding:0 14px 10px}#q{width:100%;padding:8px 11px;border:1px solid var(--border);border-radius:8px;background:var(--surface);color:var(--text);font:inherit;outline:none}
    #q:focus{border-color:var(--accent);box-shadow:0 0 0 3px color-mix(in srgb,var(--accent) 18%,transparent)}
    #tree{overflow:auto;flex:1;padding:0 8px 16px}#tree ul{list-style:none;margin:0;padding:0}#tree ul ul{padding-left:12px;border-left:1px solid var(--border);margin-left:9px}
    #tree a{display:flex;align-items:center;gap:8px;padding:4px 8px;border-radius:6px;color:var(--text);white-space:nowrap;overflow:hidden}
    #tree a:hover{background:color-mix(in srgb,var(--text) 6%,transparent);text-decoration:none}#tree a.on{background:var(--sel);color:var(--accent)}
    #tree .fold{font-weight:600;color:var(--text2);margin-top:6px}#tree .n{overflow:hidden;text-overflow:ellipsis}
    #nothing{color:var(--text3);padding:6px 18px}.foot{padding:10px 18px;border-top:1px solid var(--border);color:var(--text3);font-size:12px}
    .m{font:700 10.5px var(--mono);letter-spacing:.02em;min-width:40px;color:var(--text2)}.m-get{color:var(--get)}.m-post{color:var(--post)}.m-put{color:var(--put)}.m-patch{color:var(--patch)}.m-delete{color:var(--delete)}.m-grpc{color:var(--grpc)}
    main{margin-left:290px;padding:36px 48px 80px;max-width:1080px}
    .doc-head h1{font-size:30px;margin:0 0 6px;letter-spacing:-.01em}.meta{color:var(--text2);font-size:13px}.meta .dot{color:var(--text3);margin:0 4px}
    .note{color:var(--text3);font-size:12.5px;margin-top:18px}
    .md{margin-top:14px}.md p{margin:.6em 0}.md h1,.md h2,.md h3{margin:1.1em 0 .4em}.md code{background:var(--alt);padding:1px 5px;border-radius:4px}
    .md pre{background:var(--surface);border:1px solid var(--border);border-radius:8px;padding:12px;overflow:auto}.md pre code{background:none;padding:0}
    .md blockquote{margin:.6em 0;padding:2px 14px;border-left:3px solid var(--strong);color:var(--text2)}
    details.vars{margin-top:18px;background:var(--surface);border:1px solid var(--border);border-radius:10px;padding:10px 14px}details.vars summary{cursor:pointer;font-weight:600}
    .folder{margin-top:40px}.fh{display:flex;align-items:center;gap:9px;font-size:21px;margin:0 0 4px;padding-bottom:8px;border-bottom:1px solid var(--border)}
    .folder .folder .fh{font-size:17px;border:none}.fi{width:18px;height:18px;fill:none;stroke:var(--text2);stroke-width:1.3}
    .req{margin-top:22px;background:var(--surface);border:1px solid var(--border);border-radius:12px;padding:20px 22px;box-shadow:0 1px 2px rgba(0,0,0,.03)}
    .req h3{display:flex;align-items:center;gap:10px;margin:0 0 10px;font-size:17px}
    .url{position:relative;display:flex;align-items:center;gap:8px;background:var(--alt);border:1px solid var(--border);border-radius:8px;padding:8px 10px;overflow:auto}
    .url code{flex:1;white-space:pre-wrap;word-break:break-all}.var{color:var(--accent);font-weight:600}
    h4{margin:20px 0 8px;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--text2);display:flex;align-items:center;gap:8px}
    .pill{text-transform:none;letter-spacing:0;font-weight:600;font-size:11px;padding:1px 8px;border-radius:999px;background:var(--alt);border:1px solid var(--border);color:var(--text2)}
    .count{font-size:11px;color:var(--text3)}.sub{font-size:12px;font-weight:600;color:var(--text2);margin:12px 0 6px}
    table{border-collapse:collapse;width:100%;font-size:13px;margin:4px 0}th{text-align:left;font-weight:600;color:var(--text2);background:var(--alt)}
    th,td{border:1px solid var(--border);padding:6px 10px;vertical-align:top}td code{font-size:12.5px}td{word-break:break-word}.dim{color:var(--text3)}
    .secret{font-size:11px;font-weight:600;color:var(--s4);border:1px solid color-mix(in srgb,var(--s4) 40%,transparent);padding:0 6px;border-radius:999px}
    .code{position:relative}.code pre{margin:0;background:var(--alt);border:1px solid var(--border);border-radius:8px;padding:12px 14px;overflow:auto;max-height:460px;line-height:1.5}
    .copy{position:absolute;top:7px;right:7px;font:600 11px -apple-system,sans-serif;color:var(--text2);background:var(--surface);border:1px solid var(--border);border-radius:6px;padding:3px 9px;cursor:pointer;opacity:.0;transition:opacity .15s}
    .url .copy{position:static;opacity:1}.code:hover .copy,.copy:focus{opacity:1}.copy.done{color:var(--s2);border-color:var(--s2)}
    .tabs .bar{display:flex;gap:2px;border-bottom:1px solid var(--border);margin-bottom:8px}
    .tab{font:inherit;font-size:12.5px;background:none;border:none;border-bottom:2px solid transparent;padding:6px 10px;color:var(--text2);cursor:pointer;margin-bottom:-1px}
    .tab.on{color:var(--text);border-bottom-color:var(--accent);font-weight:600}
    details.ex{border:1px solid var(--border);border-radius:9px;margin:8px 0;background:var(--surface)}details.ex summary{cursor:pointer;display:flex;align-items:center;gap:10px;padding:8px 12px;font-weight:550}
    .exb{padding:0 12px 12px}.st{font:700 11.5px var(--mono);padding:1px 7px;border-radius:5px;color:#fff}.s2{background:var(--s2)}.s3{background:var(--s3)}.s4{background:var(--s4)}.s5{background:var(--s5)}
    @media (prefers-color-scheme:dark){.st{color:#141518}}
    .hide{display:none!important}
    @media (max-width:860px){#nav{position:static;width:auto;height:auto;max-height:50vh}main{margin:0;padding:22px}}
    @media print{#nav,.copy,.tabs .bar{display:none!important}main{margin:0;padding:0;max-width:none}body{background:#fff;color:#000;font-size:11pt}
    .req{break-inside:avoid-page;box-shadow:none;border-color:#ccc}.pane[hidden]{display:none}.code pre{max-height:none;white-space:pre-wrap;word-break:break-all}
    .folder{break-before:page}.folder:first-of-type{break-before:auto}@page{size:A4;margin:16mm 14mm}}
    """

    static let js = """
    (function(){
    var q=document.getElementById('q'),none=document.getElementById('nothing');
    var arts=[].slice.call(document.querySelectorAll('article.req')),items=[].slice.call(document.querySelectorAll('#tree li.nr'));
    function filter(){var t=q.value.trim().toLowerCase(),shown=0;
     items.forEach(function(li){var ok=!t||li.getAttribute('data-s').indexOf(t)>=0;li.classList.toggle('hide',!ok);if(ok)shown++;});
     [].slice.call(document.querySelectorAll('#tree li.nf')).reverse().forEach(function(f){f.classList.toggle('hide',!!t&&!f.querySelector('li.nr:not(.hide)'));});
     arts.forEach(function(a){a.classList.toggle('hide',!!t&&a.getAttribute('data-s').indexOf(t)<0);});
     [].slice.call(document.querySelectorAll('section.folder')).reverse().forEach(function(s){s.classList.toggle('hide',!!t&&!s.querySelector('article.req:not(.hide)'));});
     none.hidden=shown>0||!t;}
    q.addEventListener('input',filter);
    document.addEventListener('keydown',function(e){if((e.metaKey||e.ctrlKey)&&e.key==='k'){e.preventDefault();q.focus();q.select();}});
    function copy(text,btn){function ok(){btn.classList.add('done');btn.firstChild.textContent='Copied';setTimeout(function(){btn.classList.remove('done');btn.firstChild.textContent='Copy';},1300);}
     if(navigator.clipboard&&window.isSecureContext){navigator.clipboard.writeText(text).then(ok,fallback);}else fallback();
     function fallback(){var a=document.createElement('textarea');a.value=text;a.style.position='fixed';a.style.opacity='0';document.body.appendChild(a);a.select();try{document.execCommand('copy');ok();}catch(e){}document.body.removeChild(a);}}
    document.addEventListener('click',function(e){var b=e.target.closest('.copy');if(b){var t=b.hasAttribute('data-copy')?b.getAttribute('data-copy'):b.parentNode.querySelector('code').textContent;copy(t,b);return;}
     var tab=e.target.closest('.tab');if(tab){var box=tab.closest('.tabs'),i=+tab.getAttribute('data-i');
      [].forEach.call(box.querySelectorAll('.tab'),function(x,n){x.classList.toggle('on',n===i);});[].forEach.call(box.querySelectorAll('.pane'),function(p,n){p.hidden=n!==i;});
      try{localStorage.setItem('postix-docs-lang',i);}catch(_){}}});
    try{var saved=localStorage.getItem('postix-docs-lang');if(saved!==null)[].forEach.call(document.querySelectorAll('.tabs'),function(box){var b=box.querySelectorAll('.tab')[+saved];if(b)b.click();});}catch(_){}
    var links={};[].forEach.call(document.querySelectorAll('#tree a'),function(a){links[a.getAttribute('href').slice(1)]=a;});
    if('IntersectionObserver' in window){var cur=null;var io=new IntersectionObserver(function(es){es.forEach(function(en){if(en.isIntersecting){var a=links[en.target.id];if(a){if(cur)cur.classList.remove('on');a.classList.add('on');cur=a;}}});},{rootMargin:'0px 0px -70% 0px'});
     arts.forEach(function(a){io.observe(a);});}
    window.addEventListener('beforeprint',function(){[].forEach.call(document.querySelectorAll('details'),function(d){d.open=true;});});
    })();
    """
}
