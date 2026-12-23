import Foundation
import PostixCore

/// `postix-check --selftest`: the core's tests (swift test needs Xcode, so they live in this small program).
enum Tests {
    static var failures = 0

    static func expect(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok { failures += 1; print("FAIL [\(line)] \(what)") }
    }
    static func check(_ ok: @autoclosure () -> Bool, _ what: String, line: Int = #line) { expect(ok(), what, line: line) }

    static func parse(_ s: String) -> CurlRequest? {
        do { return try CurlParser.parse(s) } catch { print("FAIL parse: \(s) → \(error)"); failures += 1; return nil }
    }

    final class Box<T>: @unchecked Sendable { var value: T?; }

    /// Runs async engine calls from the synchronous self-test.
    static func wait<T>(_ f: @escaping @Sendable () async -> T) -> T {
        let box = Box<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached { box.value = await f(); sem.signal() }
        sem.wait()
        return box.value!
    }

    static func parserTests() {
        // Plain GET
        if let r = parse("curl https://example.com/api?x=1") {
            check(r.method == "GET", "default GET")
            check(r.url.absoluteString == "https://example.com/api?x=1", "url")
            check(r.body == nil, "no body")
            check(!r.followRedirects && !r.insecure, "flags off")
        }
        // -d → POST + form type, several -d joined with &
        if let r = parse("curl -d a=1 -d 'b=2' example.com/p") {
            check(r.method == "POST", "-d makes POST")
            check(r.url.absoluteString == "http://example.com/p", "scheme added")
            check(r.body == Data("a=1&b=2".utf8), "-d joined")
            check(r.header("Content-Type") == "application/x-www-form-urlencoded", "form type")
        }
        // --json
        if let r = parse(#"curl --json '{"a":1}' https://x.io"#) {
            check(r.method == "POST" && r.header("Content-Type") == "application/json"
                  && r.header("Accept") == "application/json", "--json")
        }
        // -u → Basic, -XPUT attached, -H with spaces
        if let r = parse(#"curl -XPUT -u bob:secret -H "X-Token:  abc " https://x.io/a"#) {
            check(r.method == "PUT", "-XPUT")
            check(r.header("Authorization") == "Basic " + Data("bob:secret".utf8).base64EncodedString(), "basic auth")
            check(r.header("X-Token") == "abc", "header trimmed")
        }
        // -G moves data to the query
        if let r = parse("curl -G -d q=hi --data-urlencode 'name=a b&c' https://x.io/s?z=1") {
            check(r.method == "GET" && r.body == nil, "-G is GET")
            check(r.url.absoluteString == "https://x.io/s?z=1&q=hi&name=a%20b%26c", "-G query: \(r.url.absoluteString)")
        }
        // Combined short flags
        if let r = parse("curl -sSLk https://x.io") {
            check(r.followRedirects && r.insecure, "-sSLk")
            check(r.warnings.isEmpty, "no warnings for -sSLk: \(r.warnings)")
        }
        // -I, -X wins over data
        if let r = parse("curl -I https://x.io") { check(r.method == "HEAD", "-I is HEAD") }
        if let r = parse("curl -X delete -d x https://x.io") { check(r.method == "DELETE", "-X wins") }
        // Chrome "Copy as cURL" (bash): line continuations, $'...', accept-encoding dropped, cookies
        let chrome = """
        curl 'https://api.site.com/v1/items?page=2' \\
          -H 'accept: application/json' \\
          -H 'accept-encoding: gzip, deflate, br, zstd' \\
          -b 'sid=abc; theme=dark' \\
          -H 'user-agent: Mozilla/5.0' \\
          --data-raw $'{"text":"it\\'s \\u0047\\u0072\\u00fc\\u00df\\u0065\\\\n"}' \\
          --compressed
        """
        if let r = parse(chrome) {
            check(r.url.absoluteString == "https://api.site.com/v1/items?page=2", "chrome url")
            check(r.method == "POST", "chrome POST")
            check(r.header("accept-encoding") == nil, "accept-encoding dropped")
            check(r.header("Cookie") == "sid=abc; theme=dark", "cookie from -b")
            check(r.header("User-Agent") == "Mozilla/5.0", "ua")
            check(r.body.map { String(decoding: $0, as: UTF8.self) } == #"{"text":"it's Grüße\n"}"#,
                  "ansi-c body: \(r.body.map { String(decoding: $0, as: UTF8.self) } ?? "nil")")
            check(r.warnings.isEmpty, "chrome no warnings: \(r.warnings)")
        }
        // Double quotes with escapes, \xHH bytes
        if let r = parse(#"curl "https://x.io/a b" -d "say \"hi\" \$x" -H $'X-A: \xc3\xbc'"#) {
            check(r.url.absoluteString == "https://x.io/a%20b", "space encoded: \(r.url.absoluteString)")
            check(r.body == Data(#"say "hi" $x"#.utf8), "dq escapes")
            check(r.header("X-A") == "ü", "\\x utf8")
        }
        // Errors
        check((try? CurlParser.parse("")) == nil, "empty fails")
        check((try? CurlParser.parse("wget https://x.io")) == nil, "not curl fails")
        check((try? CurlParser.parse("curl -H 'a: b'")) == nil, "no url fails")
        check((try? CurlParser.parse("curl 'https://x.io")) == nil, "unterminated quote fails")
        check((try? CurlParser.parse("curl https://x.io -H")) == nil, "missing value fails")
        // Unsupported flags warn, unknown value-taking flag does not steal the URL
        if let r = parse("curl -x http://proxy:8080 https://x.io") {
            check(r.url.host == "x.io", "url not proxy")
            check(!r.warnings.isEmpty, "proxy warns")
        }
        // -F multipart
        if let r = parse("curl -F name=Bob -F age=3 https://x.io/up") {
            check(r.method == "POST", "-F POST")
            check(r.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true, "multipart type")
            let b = r.body.map { String(decoding: $0, as: UTF8.self) } ?? ""
            check(b.contains("name=\"name\"\r\n\r\nBob\r\n"), "multipart field")
        }
        // --max-time, --oauth2-bearer, -A
        if let r = parse("curl -m 5 --oauth2-bearer TOK -A agent/1 https://x.io") {
            check(r.timeout == 5, "max-time")
            check(r.header("Authorization") == "Bearer TOK", "bearer")
            check(r.urlRequest().timeoutInterval == 5, "timeout in request")
            check(r.urlRequest().value(forHTTPHeaderField: "User-Agent") == "agent/1", "ua in request")
        }

    }

    static func scriptTests() {
        let store = VariableStore()
        store.set(.environment, "base", "https://api.test")
        store.set(.globals, "g", "global")
        store.set(.collection, "base", "https://collection.test")

        // {{variables}}: locals win, then environment, collection, globals; dynamic ones are filled
        expect(store.replaceIn("{{base}}/x/{{g}}/{{ missing }}") == "https://api.test/x/global/{{ missing }}", "replaceIn order")
        expect(store.replaceIn("{{base}}", locals: ["base": "L"]) == "L", "locals win")
        expect(store.replaceIn("{{$guid}}").count == 36, "$guid")
        let v1a = store.replaceIn("{{$uuidv1}}"), v1b = store.replaceIn("{{$timeUUID}}")
        let v1shape = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-1[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
        expect([v1a, v1b].allSatisfy { v1shape.firstMatch(in: $0, range: NSRange(location: 0, length: $0.utf16.count)) != nil }, "$uuidv1 shape")
        expect(v1a != v1b && v1a.suffix(12) == v1b.suffix(12), "$uuidv1 unique, same node")
        expect(abs((UUIDv1.date(of: v1a) ?? .distantPast).timeIntervalSinceNow) < 5, "$uuidv1 holds now")
        let known = UUIDv1.date(of: "02fc30e0-e891-11f1-a286-11ba0c482b61")?.timeIntervalSince1970 ?? 0
        expect(abs(known - 1_795_584_494.318) < 0.001, "UUIDv1.date decodes a real id")
        expect(UUIDv1.date(of: UUID().uuidString) == nil, "v4 is not v1")
        expect(Int(store.replaceIn("{{$timestamp}}")) != nil, "$timestamp")
        store.set(.environment, "nested", "{{g}}!")
        expect(store.replaceIn("{{nested}}") == "global!", "nested variables")

        // Template keeps {{}} until resolve
        if let t = try? CurlParser.parseTemplate("curl '{{base}}/users' -H 'Authorization: Bearer {{token}}' -d '{\"n\":\"{{g}}\"}'") {
            expect(t.url == "{{base}}/users" && t.usesVariables, "template keeps variables")
            store.set(.environment, "token", "T1")
            let r = try? t.resolve { store.replaceIn($0) }
            expect(r?.url.absoluteString == "https://api.test/users", "resolved url")
            expect(r?.header("Authorization") == "Bearer T1", "resolved header")
            expect(r?.body == Data(#"{"n":"global"}"#.utf8), "resolved body")
        } else { expect(false, "template parse") }

        // Pre-request: change request, set variables, local variables, console
        let pre = """
        pm.environment.set("token", "abc" + pm.info.iteration);
        pm.variables.set("local", "LV");
        pm.request.headers.upsert({ key: "X-Id", value: "{{local}}" });
        pm.request.headers.remove("X-Remove");
        pm.request.url.query.add({ key: "page", value: "2" });
        pm.request.method = "put";
        pm.request.body.raw = JSON.stringify({ sig: CryptoJS.HmacSHA256("msg", "key").toString(), b64: btoa("hi") });
        console.log("pre", pm.info.eventName, { a: 1 });
        """
        let post = """
        pm.test("status 200", () => pm.response.to.have.status(200));
        pm.test("json value", function () { pm.expect(pm.response.json().items).to.have.lengthOf(2).and.include(3); });
        pm.test("deep", () => pm.expect(pm.response.json()).to.have.property("user").that.deep.equals({ name: "Bob" }));
        pm.test("nested + oneOf", () => { pm.expect(pm.response.json()).to.have.nested.property("user.name", "Bob"); pm.expect(pm.response.code).to.be.oneOf([200, 201]); });
        pm.test("negation + types", () => { pm.expect("abc").to.be.a("string").and.not.empty; pm.expect([]).to.be.an("array").that.is.empty; pm.expect(null).to.not.exist; });
        pm.test("headers + time", () => { pm.response.to.have.header("Content-Type"); pm.response.to.be.ok; pm.response.to.be.json; pm.expect(pm.response.responseTime).to.be.below(1000); });
        pm.test("fails", () => pm.expect(pm.response.code).to.equal(404));
        pm.test("local seen in post", () => pm.expect(pm.variables.get("local")).to.eql("LV"));
        pm.test("async", async () => { const r = await Promise.resolve(5); pm.expect(r).to.equal(5); });
        tests["legacy"] = responseCode.code === 200;
        postman.setGlobalVariable("fromPost", pm.response.json().user.name);
        setTimeout(() => pm.environment.set("timer", "ran"), 10);
        """
        let engine = ScriptEngine(pre: pre, post: post, store: store, iterationCount: 10, insecure: false)
        expect(engine.compileErrors.isEmpty, "compiles: \(engine.compileErrors)")
        let tpl = (try? CurlParser.parseTemplate("curl https://x.io/a?z=1 -H 'X-Remove: 1' -d 'old'"))!
        let o1 = wait { await engine.run(.pre, request: ScriptRequest(tpl), locals: [:], iteration: 3) }
        expect(o1.error == nil, "pre no error: \(o1.error ?? "")")
        expect(store.get(.environment, "token") == "abc3", "pm.environment.set + iteration")
        let v1Engine = ScriptEngine(pre: #"pm.environment.set("sessionId", require("uuid").v1());"#, post: "", store: store, iterationCount: nil, insecure: false)
        _ = wait { await v1Engine.run(.pre, request: ScriptRequest(tpl), locals: [:], iteration: 0) }
        expect(UUIDv1.date(of: store.get(.environment, "sessionId") ?? "") != nil, "require('uuid').v1() in scripts")
        expect(o1.locals["local"] == "LV", "pm.variables local")
        expect(o1.logs == [#"pre prerequest {"a":1}"#], "console.log: \(o1.logs)")
        if let r = o1.request {
            expect(r.method == "PUT", "method changed")
            expect(r.url == "https://x.io/a?z=1&page=2", "query added: \(r.url)")
            expect(r.headers.contains(Header("X-Id", "{{local}}")) && !r.headers.contains { $0.name == "X-Remove" }, "headers changed: \(r.headers)")
            let hmac = "2d93cbc1be167bcb1637a4a23cbff01a7878f0c50ee833954ea5221bb1b8c628"
            expect(r.body == #"{"sig":"\#(hmac)","b64":"aGk="}"#, "body + CryptoJS + btoa: \(r.body ?? "nil")")
            var t2 = tpl
            t2.apply(r, original: ScriptRequest(tpl))
            let resolved = try? t2.resolve { store.replaceIn($0, locals: o1.locals) }
            expect(resolved?.header("X-Id") == "LV", "local variable resolved in header")
        } else { expect(false, "pre returned request") }

        let realBody = Data(#"{"items":[1,3],"user":{"name":"Bob"}}"#.utf8)
        let resp = ScriptResponse(code: 200, headers: [Header("Content-Type", "application/json")], body: realBody, responseTime: 12)
        let sent = try! CurlParser.parse("curl https://x.io/a")
        let o2 = wait { await engine.run(.post, request: ScriptRequest(sent), response: resp, locals: o1.locals, iteration: 3) }
        expect(o2.error == nil, "post no error: \(o2.error ?? "")")
        let byName = Dictionary(o2.tests.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for name in ["status 200", "json value", "deep", "nested + oneOf", "negation + types", "headers + time", "local seen in post", "async", "legacy"] {
            expect(byName[name]?.passed == true, "test '\(name)' passes: \(byName[name]?.error ?? "missing")")
        }
        expect(byName["fails"]?.passed == false && byName["fails"]?.error == "AssertionError: expected 200 to equal 404", "failing test message: \(byName["fails"]?.error ?? "")")
        expect(store.get(.globals, "fromPost") == "Bob", "postman.setGlobalVariable")
        expect(store.get(.environment, "timer") == "ran", "setTimeout ran")

        // Errors: syntax error at compile, runtime error, skipRequest, assertion outside pm.test
        expect(!ScriptEngine(pre: "let x = ;", post: "", store: store, iterationCount: nil, insecure: false).compileErrors.isEmpty, "syntax error found")
        let bad = ScriptEngine(pre: "if (pm.info.iteration === 1) pm.execution.skipRequest(); else nope();", post: "pm.expect(1).to.equal(2);",
                               store: store, iterationCount: nil, insecure: false)
        let skip = wait { await bad.run(.pre, request: ScriptRequest(tpl), locals: [:], iteration: 1) }
        expect(skip.skip && skip.error == nil, "skipRequest")
        let err = wait { await bad.run(.pre, request: ScriptRequest(tpl), locals: [:], iteration: 0) }
        expect(err.error?.contains("ReferenceError") == true, "runtime error: \(err.error ?? "nil")")
        let assertOut = wait { await bad.run(.post, request: ScriptRequest(sent), response: resp, locals: [:], iteration: 0) }
        expect(assertOut.error == "AssertionError: expected 1 to equal 2", "assertion outside test: \(assertOut.error ?? "nil")")
        expect(ScriptEngine(pre: "", post: "x = require('lodash')", store: store, iterationCount: nil, insecure: false).compileErrors.isEmpty, "require compiles")
    }

    static func requestSpecTests() {
        // JSON body without Content-Type → raw JSON, curl's form default dropped
        let json = #"curl 'https://x.io/pay?lang=ru&v=2' -H 'Authorization: Bearer {{token}}' --data-raw '{"a":1,"b":{"c":"d"}}'"#
        if let s = try? RequestSpec(curl: json) {
            expect(s.method == "POST" && s.body.mode == .raw && s.body.language == .json, "json body → raw JSON: \(s.body.mode)")
            expect(!s.headers.contains { $0.key.lowercased() == "content-type" }, "form default content-type dropped")
            expect(s.params.map(\.key) == ["lang", "v"], "params from url")
            let t = try? s.template()
            expect((try? t?.resolve())??.header("Content-Type") == "application/json", "raw JSON sets content-type")
            // round trip through curl export
            let back = try? RequestSpec(curl: s.curlString())
            expect(back?.body.raw == s.body.raw && back?.url == s.url && back?.method == "POST", "export → import round trip")
        } else { expect(false, "json import") }
        // Content-Length from a copied curl: shown switched off, never sent; auto headers listed like Postman's hidden ones
        let cl = "curl -i \\\n\t-X POST \\\n\t-H \"content-type: application/json\" \\\n\t-H \"content-length: 9\" \\\n\t-d \"{\\\"a\\\":1}\" \\\n\t\"https://x.io/card\""
        if let s = try? RequestSpec(curl: RequestSpec.normalizePastedCurl(cl)) {
            expect(s.headers.map(\.key) == ["content-type", "content-length"] && s.headers[1].enabled == false, "content-length kept off: \(s.headers.map { "\($0.key)=\($0.enabled)" })")
            let sent = (try? s.template())?.headers.map { $0.name.lowercased() } ?? []
            expect(!sent.contains("content-length"), "content-length row not sent")
            let auto = s.autoHeaders().map(\.name)
            expect(auto == ["Host", "Content-Length", "User-Agent", "Accept", "Accept-Encoding", "Connection"], "auto headers: \(auto)")
            expect(s.autoHeaders().first?.value == "x.io" && s.autoHeaders()[1].value == "7", "auto Host and Content-Length values")
        } else { expect(false, "content-length curl import") }
        var bearer = RequestSpec(); bearer.url = "https://u:p@api.io:8443/a?b=1"; bearer.auth.type = .bearer; bearer.auth.token = "{{t}}"
        expect(bearer.autoHeaders().prefix(2).map { "\($0.name): \($0.value)" } == ["Host: api.io:8443", "Authorization: Bearer {{t}}"], "auto headers include auth: \(bearer.autoHeaders().map(\.name))")
        // A pasted curl gets its JSON body beautified; plain --data stays as is
        let pasted = try? RequestSpec(pastedCurl: #"curl https://x.io/p -H 'content-type: application/json' -d '{"a":1,"b":{"c":"{{v}}"}}'"#)
        expect(pasted?.body.raw == "{\n  \"a\": 1,\n  \"b\": {\n    \"c\": \"{{v}}\"\n  }\n}", "pasted curl JSON beautified: \(pasted?.body.raw ?? "nil")")
        expect((try? RequestSpec(pastedCurl: "curl https://x.io/l -d 'user=bob'"))?.body.urlencoded.first?.value == "bob", "pasted form body untouched")
        // form-urlencoded
        if let s = try? RequestSpec(curl: "curl https://x.io/login -d 'user=bob&pass=a%20b'") {
            expect(s.body.mode == .urlencoded && s.body.urlencoded.map(\.value) == ["bob", "a b"], "urlencoded rows")
            let body = (try? s.template()).flatMap { $0.body }.map { String(decoding: $0, as: UTF8.self) }
            expect(body == "user=bob&pass=a%20b", "urlencoded built: \(body ?? "nil")")
        } else { expect(false, "urlencoded import") }
        // -u → Basic auth with variables filled before base64
        if var s = try? RequestSpec(curl: "curl -u '{{u}}:secret' https://x.io") {
            expect(s.auth.type == .basic && s.auth.username == "{{u}}" && s.auth.password == "secret", "basic auth import")
            let store = VariableStore(); store.set(.environment, "u", "bob")
            let r = try? s.template().resolve { store.replaceIn($0) }
            expect(r?.header("Authorization") == "Basic " + Data("bob:secret".utf8).base64EncodedString(), "basic resolved before base64")
            s.auth.type = .apiKey; s.auth.apiKey = "k"; s.auth.apiValue = "v"; s.auth.apiInHeader = false
            expect((try? s.template())?.url == "https://x.io?k=v", "api key in query")
        } else { expect(false, "basic import") }
        // -F → form-data
        if let s = try? RequestSpec(curl: "curl -F name=Bob -F age=3 https://x.io/up") {
            expect(s.body.mode == .formData && s.body.form.map(\.key) == ["name", "age"], "form-data rows")
        } else { expect(false, "form import") }
        // params editing rewrites the URL; disabled rows are left out
        var p = RequestSpec(); p.url = "https://x.io/a?x=1#h"
        var rows = p.params; rows.append(KV("y", "{{v}}")); rows[0].enabled = false
        p.params = rows
        expect(p.url == "https://x.io/a?y={{v}}#h", "params → url: \(p.url)")
        // pasted curl that lost its line breaks
        let flat = RequestSpec.normalizePastedCurl("curl 'https://x.io' \\ -H 'A: 1' \\ --data-raw '{}'")
        expect((try? RequestSpec(curl: flat))?.headers.first?.key == "A", "flattened paste: \(flat)")
    }

    static func doctorTests() {
        func valid(_ t: String) -> Bool {
            // Postman variables are replaced before sending; stand in a number for the check.
            let plain = t.replacingOccurrences(of: #"\{\{[^{}]+\}\}"#, with: "0", options: .regularExpression)
            return (try? JSONSerialization.jsonObject(with: Data(plain.utf8), options: [.fragmentsAllowed])) != nil
        }
        func obj(_ t: String) -> NSDictionary? {
            let plain = t.replacingOccurrences(of: #"\{\{[^{}]+\}\}"#, with: "0", options: .regularExpression)
            return (try? JSONSerialization.jsonObject(with: Data(plain.utf8))) as? NSDictionary
        }
        expect(JSONDoctor.check(#"{"a": 1, "b": [true, null, "x"], "c": {"d": -1.5e3}}"#) == nil, "valid JSON passes")
        expect(JSONDoctor.check("{\n  \"amount\": {{amount}},\n  \"ext\": \"{{extId}}\"\n}") == nil, "variables allowed")
        expect(JSONDoctor.check("") == nil, "empty body is fine")

        // (broken text, expected problem, line, what the fixed JSON must equal)
        let cases: [(String, String, Int, String)] = [
            ("{\n  \"a\": 1,\n  \"b\": {\n    \"c\": 2\n}", "Unclosed {", 1, #"{"a":1,"b":{"c":2}}"#),
            ("{\"a\": 1}}", "Extra closing bracket }", 1, #"{"a":1}"#),
            ("{\"a\": [1, 2}", "Unclosed [", 1, #"{"a":[1,2]}"#),
            ("[1, 2}", "Expected ] but found }", 1, "[1,2]"),
            ("{\n  \"a\": 1\n  \"b\": 2\n}", "Missing comma", 3, #"{"a":1,"b":2}"#),
            ("{\"a\": 1,\n}", "Extra comma before }", 1, #"{"a":1}"#),
            ("{'a': 'it\\'s'}", "JSON strings need double quotes", 1, #"{"a":"it's"}"#),
            ("{a: 1}", "Key a must be in double quotes", 1, #"{"a":1}"#),
            ("{\n  // note\n  \"a\": 1\n}", "Comments are not allowed in JSON", 2, #"{"a":1}"#),
            ("{\"a\" 1}", "No colon after key \"a\"", 1, #"{"a":1}"#),
            ("{\"a\": 01}", "Invalid number 01", 1, #"{"a":"01"}"#),
            ("{\"a\": yes}", "Value yes must be in quotes", 1, #"{"a":"yes"}"#),
            ("{\"a\": \"x}", "Unclosed quote", 1, #"{"a":"x}"}"#),
        ]
        for (broken, problem, line, expected) in cases {
            let issue = JSONDoctor.check(broken)
            expect(issue?.message == problem && issue?.line == line,
                   "check \(broken.debugDescription): \(issue.map { "\($0.line): \($0.message)" } ?? "nil") ≠ \(line): \(problem)")
            guard let fixed = JSONDoctor.fix(broken) else { expect(false, "fix returned nil for \(broken.debugDescription)"); continue }
            expect(valid(fixed.text) && JSONDoctor.check(fixed.text) == nil, "fixed is valid: \(fixed.text.debugDescription)")
            expect(!fixed.changes.isEmpty, "fix lists its changes for \(broken.debugDescription)")
            if let want = try? JSONSerialization.jsonObject(with: Data(expected.utf8), options: [.fragmentsAllowed]) as AnyObject,
               let got = try? JSONSerialization.jsonObject(with: Data(fixed.text.utf8), options: [.fragmentsAllowed]) as AnyObject {
                expect(want.isEqual(got), "fixed data for \(broken.debugDescription): \(fixed.text.debugDescription)")
            } else { expect(false, "fixed parses for \(broken.debugDescription)") }
        }
        // Several problems at once, variables kept as they are, smart quotes
        let messy = "{\n  cardId: '9860',\n  “ccy”: \"UZS\",\n  \"amount\": {{amount}}\n  \"ext\": \"{{extId}}\",\n  \"params\": {\"phone\": \"900\",}\n"
        expect(JSONDoctor.check(messy) != nil, "messy body has a problem")
        if let f = JSONDoctor.fix(messy) {
            expect(JSONDoctor.check(f.text) == nil, "messy fixed: \(f.text)")
            expect(f.text.contains("{{amount}}") && f.text.contains("\"{{extId}}\""), "variables untouched")
            expect(obj(f.text)?["params"] as? NSDictionary == ["phone": "900"], "nested data kept")
            expect(f.changes.count >= 5, "all repairs listed: \(f.changes)")
        } else { expect(false, "messy fix") }
        // Valid JSON goes through Fix unchanged in meaning
        let good = #"{"a":[1,{"b":"c"}],"d":null}"#
        expect(JSONDoctor.fix(good)?.changes.isEmpty == true, "nothing to fix in valid JSON")
    }

    static func foldingTests() {
        let json = """
        {
          "a": "text with { and [ inside",
          "list": [
            1,
            2
          ],
          "inline": {"x": 1},
          "obj": {
            "deep": {
              "k": "v"
            }
          }
        }
        """
        let regions = FoldModel.regions(json)
        expect(regions.map(\.line) == [0, 2, 7, 8], "fold lines: \(regions.map(\.line))")
        expect(regions.first { $0.line == 2 }?.endLine == 5, "array ends on line 5")
        expect(!regions.contains { $0.line == 6 }, "single-line object is not foldable")
        let js = "pm.test(\"x {\", () => {\n  // { in a comment\n  pm.expect(1).to.equal(1);\n});"
        expect(FoldModel.regions(js).map(\.line) == [0], "js: strings and comments ignored: \(FoldModel.regions(js).map(\.line))")

    }

    static func variableHintTests() {
        // "Set as Variable": the name comes from what stands before the selected value
        expect(VariableHint.suggestName(before: "{\n  \"cardId\": \"") == "cardId", "suggest: JSON string value")
        expect(VariableHint.suggestName(before: "{\"amount\": ") == "amount", "suggest: JSON number value")
        expect(VariableHint.suggestName(before: "https://x.io/pay?id=1&amount=") == "amount", "suggest: query parameter")
        expect(VariableHint.suggestName(before: "X-Request-Id: ") == "X-Request-Id", "suggest: header line")
        expect(VariableHint.suggestName(before: "https://x.io/") == "", "suggest: nothing to go by")
        expect(VariableHint.validName("  token ") == "token" && VariableHint.validName("{{x}}") == nil && VariableHint.validName(" ") == nil
               && VariableHint.validName("$guid") == nil, "variable names: trimmed; braces, empty and $ refused")
        let url = "https://{{base}}/u/{{ id }}?t={{$guid}}"
        expect(VariableHint.token(at: 9, in: url)?.name == "base" && VariableHint.token(at: 8, in: url)?.name == "base", "token under the cursor, braces included")
        expect(VariableHint.token(at: 16, in: url) == nil, "no token between variables")
        expect(VariableHint.token(at: 20, in: url)?.name == "id", "spaces inside braces trimmed")
        expect(VariableHint.token(at: (url as NSString).length, in: url) == nil, "offset past the end")
        let layers = [VariableHint.Layer("Flow", [EnvVariable("id", "7")]),
                      VariableHint.Layer("Environment · Dev", [EnvVariable("base", "dev.io"), EnvVariable("token", "s3", type: .secret),
                                                               EnvVariable("off", "x", enabled: false), EnvVariable("hook", "pm.x()", type: .preScript)]),
                      VariableHint.Layer("Globals", [EnvVariable("base", "global.io"), EnvVariable("off", "g")])]
        let base = VariableHint.info("base", layers: layers)
        expect(base.value == "dev.io" && base.scope == "Environment · Dev", "environment wins over globals: \(base)")
        expect(VariableHint.info("id", layers: layers).scope == "Flow", "flow values first")
        expect(VariableHint.info("token", layers: layers).secret, "secret flagged")
        expect(VariableHint.info("off", layers: layers).value == "g", "disabled row skipped")
        expect(VariableHint.info("hook", layers: layers).value == nil, "script rows are not variables")
        let g = VariableHint.info("$guid", layers: layers)
        expect(g.dynamic && g.scope == "Dynamic" && g.value?.count == 36, "dynamic variable sample")
        expect(VariableHint.info("$nope", layers: []).scope == "", "unknown dynamic")
    }

    static func paramRowTests() {
        let old = [KV("a", "1"), KV("b", "2"), KV("off", "x", enabled: false), KV("c", "3")]
        func ids(_ new: [KV]) -> [Int?] { RequestSpec.keepingRows(old, new).map { r in old.firstIndex { $0.id == r.id } } }
        expect(ids([KV("a", "1"), KV("b", "22"), KV("c", "3")]) == [0, 1, 3], "param rows: an edited one keeps its row")
        expect(ids([KV("a", "1"), KV("n", "9"), KV("b", "2"), KV("c", "3")]) == [0, nil, 1, 3], "param rows: an added one is new, others stay")
        expect(ids([KV("a", "1"), KV("c", "3")]) == [0, 3], "param rows: the others stay after a removal")
        expect(ids([]) == [] && RequestSpec.keepingRows([], [KV("a", "1")]).count == 1, "param rows: from and to nothing")
        let twins = [KV("a", "1"), KV("a", "1")]
        expect(Set(RequestSpec.keepingRows(twins, [KV("a", "1"), KV("a", "1"), KV("a", "1")]).map(\.id)).count == 3, "param rows: ids never repeat")
    }

    static func securityTests() {
        func T(_ url: String, method: String, headers: [Header], body: Data?) -> CurlTemplate {
            var t = try! CurlParser.parseTemplate("curl https://x.io")
            t.url = url; t.method = method; t.headers = headers; t.body = body
            return t
        }
        // Only http(s) is sent: file:// would read local files (and a script could forward them)
        for bad in ["file:///etc/hosts", "file://localhost/etc/hosts", "ftp://x.io/a", "FILE://localhost/etc/passwd"] {
            let e = (try? T(bad, method: "GET", headers: [], body: nil).resolve()) == nil
            expect(e, "\(bad) refused")
        }
        expect((try? T("HTTPS://x.io", method: "GET", headers: [], body: nil).resolve()) != nil, "HTTPS in capitals allowed")
        do {
            let fileReq = URLRequest(url: URL(string: "file://localhost/etc/hosts")!)
            let r: String = wait { do { _ = try await URLSessionTransport().send(fileReq, options: .init()); return "sent" } catch { return error.localizedDescription } }
            expect(r.contains("Only http"), "transport refuses file:// itself: \(r)")
        }
        // Method and headers can't smuggle extra lines; header names are trimmed
        expect((try? T("https://x.io", method: "GET X", headers: [], body: nil).resolve()) == nil, "method with space refused")
        expect((try? T("https://x.io", method: "GET", headers: [Header("X-A", "1\r\nX-Evil: 2")], body: nil).resolve()) == nil, "header value line break refused")
        expect((try? T("https://x.io", method: "GET", headers: [Header("X-A", "{{v}}")], body: nil).resolve { $0.replacingOccurrences(of: "{{v}}", with: "a\nb") }) == nil, "line break from a variable refused")
        expect((try? T("https://x.io", method: "GET", headers: [Header("Content-Type ", "a")], body: nil).resolve())?.header("Content-Type") == "a", "header name trimmed")
        // Copied curl can't run anything or read files in the user's shell
        do {
            var spec = RequestSpec()
            spec.url = "-o/tmp/pwn"
            spec.method = "GET;touch /tmp/pwn"
            spec.body.mode = .formData
            spec.body.form = [KV("a", "@/etc/passwd"), KV("f", "/tmp/up.bin", isFile: true)]
            let c = spec.curlString()
            expect(c.hasPrefix("curl --url '-o/tmp/pwn'"), "URL starting with - goes after --url: \(c)")
            expect(c.contains("-X 'GET;touch /tmp/pwn'"), "odd method quoted: \(c)")
            expect(c.contains("--form-string 'a=@/etc/passwd'") && c.contains("-F 'f=@/tmp/up.bin'"), "text field as --form-string, file as -F: \(c)")
            let back = try? RequestSpec(curl: c.replacingOccurrences(of: "-X 'GET;touch /tmp/pwn' \\\n  ", with: ""))
            expect(back?.body.form.first?.isFile == false && back?.body.form.first?.value == "@/etc/passwd", "--form-string read back as text: \(back?.body.form ?? [])")
        }
        // A script that never ends is stopped; waiting for pm.sendRequest doesn't count
        do {
            let keep = ScriptEngine.timeLimit
            ScriptEngine.timeLimit = .seconds(1)
            defer { ScriptEngine.timeLimit = keep }
            let store = VariableStore()
            let req = ScriptRequest(url: "https://x.io", method: "GET", headers: [], body: nil)
            let loop = ScriptEngine(pre: "while (true) {}", post: "", store: store)
            let t = Date()
            let o = wait { await loop.run(.pre, request: req, locals: [:], iteration: 0) }
            expect(o.error?.contains("ran longer than 1 s") == true && Date().timeIntervalSince(t) < 5, "endless loop stopped: \(o.error ?? "nil")")
            let again = wait { await loop.run(.pre, request: req, locals: [:], iteration: 1) }
            expect(again.error?.contains("ran longer") == true, "engine still answers after a stop")
            let slow = MockTransport { _ in Thread.sleep(forTimeInterval: 1.6); return HTTPResponse(status: 200, headers: [], body: Data("ok".utf8), durationMs: 1600) }
            let waits = ScriptEngine(pre: #"pm.sendRequest("https://x.io/slow", (e, r) => pm.environment.set("slow", r.text()));"#, post: "", store: store, transport: slow)
            let w = wait { await waits.run(.pre, request: req, locals: [:], iteration: 0) }
            expect(w.error == nil && store.get(.environment, "slow") == "ok", "slow pm.sendRequest not counted as script time: \(w.error ?? "")")
        }
        // Byte-level formatter: non-ASCII text, escapes, empty containers, {{variables}} as before
        let src = #"{"имя":"Умид 👋","q":"a\"b","e":{},"l":[ ],"v":{{n}},"s":"{x}"}"#
        let want = "{\n  \"имя\": \"Умид 👋\",\n  \"q\": \"a\\\"b\",\n  \"e\": {},\n  \"l\": [],\n  \"v\": {{n}},\n  \"s\": \"{x}\"\n}"
        expect(JSONFormat.pretty(src) == want, "pretty keeps unicode and escapes: \(JSONFormat.pretty(src))")
        expect(JSONFormat.pretty("{\"a\":[1,") == "{\"a\":[1,", "broken JSON returned as is")
        // Logs never get query values or URL passwords
        expect(Redact.url("https://u:p@x.io/a?token=abc&page=2") == "https://u:***@x.io/a?token=***&page=***", "redact url: \(Redact.url("https://u:p@x.io/a?token=abc&page=2"))")
        expect(Redact.url("{{base}}/a?key={{k}}") == "{{base}}/a?key=***", "redact template url: \(Redact.url("{{base}}/a?key={{k}}"))")
        expect(Redact.url("https://x.io/a") == "https://x.io/a", "plain url unchanged")
        // Redirects to another site drop credentials, same site keeps them
        var r = URLRequest(url: URL(string: "https://evil.io/x")!)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization"); r.setValue("s=1", forHTTPHeaderField: "Cookie"); r.setValue("1", forHTTPHeaderField: "X-Keep")
        let cross = Redact.redirect(r, from: URL(string: "https://api.io/login"))
        expect(cross.value(forHTTPHeaderField: "Authorization") == nil && cross.value(forHTTPHeaderField: "Cookie") == nil && cross.value(forHTTPHeaderField: "X-Keep") == "1", "cross-site redirect drops credentials")
        var same = r; same.url = URL(string: "https://api.io:443/next")
        expect(Redact.redirect(same, from: URL(string: "https://api.io/login")).value(forHTTPHeaderField: "Authorization") == "Bearer t", "same-site redirect keeps Authorization")
        var down = r; down.url = URL(string: "http://api.io/next")
        expect(Redact.redirect(down, from: URL(string: "https://api.io/login")).value(forHTTPHeaderField: "Authorization") == nil, "https → http redirect drops Authorization")
        // A pasted curl never reads local files: the path stays visible
        let s = try? RequestSpec(pastedCurl: "curl https://x.io/up --data-binary @/etc/hosts")
        expect(s?.body.mode == .binary && s?.body.binaryPath == "/etc/hosts", "pasted @file stays a path: \(String(describing: s?.body.mode))")
        let f = try? RequestSpec(pastedCurl: "curl https://x.io/up -F 'doc=@/nonexistent/file.pdf'")
        expect(f?.body.form.first?.isFile == true && f?.body.form.first?.value == "/nonexistent/file.pdf", "pasted -F @file is not read")
        expect((try? RequestSpec(pastedCurl: "curl https://x.io --json @/nonexistent.json"))?.body.binaryPath == "/nonexistent.json", "pasted --json @file is not read")
        // Private files
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-sec-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("a/b.json")
        try? SecureFile.write(Data("{}".utf8), to: file)
        func perm(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        expect(perm(file) == 0o600 && perm(file.deletingLastPathComponent()) == 0o700, "private file 0600 in a 0700 folder: \(String(perm(file), radix: 8))")
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        SecureFile.tighten(dir)
        expect(perm(file) == 0o600 && perm(dir) == 0o700, "tighten fixes old files")
        try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        // Import notes
        let c = RequestCollection(name: "C", scripts: Scripts(pre: "pm.sendRequest('x')"), items: [.request(SavedRequest(name: "r", spec: (try? RequestSpec(pastedCurl: "curl https://x.io -F 'f=@/tmp/a'")) ?? RequestSpec()))])
        expect(ImportNotes.of(c) == "Has 1 script that run on Send and can read your variables and 1 request that upload local files. Review them if the file is not yours.", "import notes: \(ImportNotes.of(c) ?? "nil")")
        expect(ImportNotes.of(RequestCollection(name: "Plain")) == nil, "no notes for a plain collection")
    }

    static func run() -> Int32 {
        parserTests()
        scriptTests()
        requestSpecTests()
        doctorTests()
        foldingTests()
        runnerTests()
        environmentTests()
        postmanCollectionTests()
        workspaceTests()
        historyTests()
        collectionRunnerTests()
        logTests()
        jsonPathTests()
        variableHintTests()
        paramRowTests()
        securityTests()
        keychainTests()
        bugReportTests()
        searchDiffTests()
        networkModeTests()
        grpcTests()
        saveCacheTests()
        securityReview12Tests()
        featureFlagTests()
        encryptionTests()
        featureTests()
        visualizerTests()
        flowTests()
        exampleTests()
        authMoreTests()
        docsTests()
        curlLinkTests()
        print(failures == 0 ? "selftest: OK" : "selftest: \(failures) failure(s)")
        return failures == 0 ? 0 : 1
    }
}
