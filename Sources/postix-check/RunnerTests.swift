import Foundation
import PostixCore

extension Tests {
    /// The runner end to end with a fake server: scripts, variables, collections, errors.
    static func runnerTests() {
        // A fake server that echoes what it got.
        let echo = MockTransport { req in
            var json: [String: Any] = ["method": req.httpMethod ?? "", "url": req.url?.absoluteString ?? ""]
            json["headers"] = req.allHTTPHeaderFields ?? [:]
            json["body"] = req.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            if req.url?.path == "/token" { json = ["access_token": "T-42"] }
            if req.url?.path == "/missing" { return HTTPResponse(status: 404, headers: [], body: Data(), durationMs: 3) }
            if req.url?.host == "down.test" { throw TransportError.failed("Server unavailable") }
            let body = try JSONSerialization.data(withJSONObject: json)
            return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: body, durationMs: 12)
        }

        // 1. Plain request from a curl, with {{variables}} filled
        let store = VariableStore()
        store.set(.environment, "base", "https://api.test")
        let runner = RequestRunner(store: store, transport: echo)
        var spec = try! RequestSpec(curl: "curl '{{base}}/pay?x=1' -H 'Authorization: Bearer {{token}}' --data-raw '{\"ext\":\"{{ext}}\"}'")
        store.set(.environment, "token", "abc")
        var ex = wait { [spec] in await runner.run(.init(spec: spec)) }
        expect(ex.error == nil && ex.response?.status == 200, "plain run: \(ex.error ?? "")")
        expect(ex.sent?.url == "https://api.test/pay?x=1", "url resolved: \(ex.sent?.url ?? "nil")")
        expect(ex.sent?.headers.contains(Header("Authorization", "Bearer abc")) == true, "header resolved")

        // 2. Pre-request gets a token with pm.sendRequest, sets a local; post-response tests the answer
        let scripts = Scripts(pre: """
            pm.sendRequest("{{base}}/token", (err, res) => pm.environment.set("token", res.json().access_token));
            pm.variables.set("ext", "E" + pm.info.iteration);
            """, post: """
            pm.test("200", () => pm.response.to.have.status(200));
            pm.test("token sent", () => pm.expect(pm.response.json().headers.Authorization).to.eql("Bearer T-42"));
            pm.test("local in body", () => pm.expect(JSON.parse(pm.response.json().body).ext).to.eql("E7"));
            pm.test("fails", () => pm.expect(1).to.equal(2));
            """)
        ex = wait { [spec] in await runner.run(.init(spec: spec, scripts: [scripts], iteration: 7)) }
        expect(ex.passed == 3 && ex.failed == 1, "tests 3 passed, 1 failed: \(ex.tests.map { "\($0.name)=\($0.passed)" })")
        expect(store.get(.environment, "token") == "T-42", "pm.sendRequest through the transport")
        expect(ex.locals["ext"] == "E7", "locals kept")

        // 3. Collection: variables, script order collection → folder → request, pm.info names
        let order = Scripts(pre: "pm.variables.set('trail', (pm.variables.get('trail') || '') + 'C');",
                            post: "pm.test('order ' + pm.variables.get('trail'), () => {});")
        var req = SavedRequest(name: "Payment", spec: try! RequestSpec(curl: "curl {{base}}/pay"))
        req.scripts = Scripts(pre: "pm.variables.set('trail', pm.variables.get('trail') + 'R'); pm.variables.set('name', pm.info.requestName);")
        let folder = Folder(name: "Payments", scripts: Scripts(pre: "pm.variables.set('trail', pm.variables.get('trail') + 'F');"),
                            items: [.request(req)])
        let collection = RequestCollection(name: "Bank", variables: [KV("base", "https://coll.test")], scripts: order,
                                           items: [.folder(folder), .request(SavedRequest(name: "Other", spec: RequestSpec()))])
        expect(collection.allRequests.map(\.name) == ["Payment", "Other"], "requests in order")
        expect(collection.scriptChain(for: req.id).count == 3, "three script levels")
        let collStore = VariableStore()
        let collRunner = RequestRunner(store: collStore, transport: echo)
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("token", "dev")])
        let cx = wait { [req] in await collRunner.run(req.id, in: collection, environment: env) }
        expect(cx?.tests.first?.name == "order CFR", "script order: \(cx?.tests.first?.name ?? "nil")")
        expect(cx?.locals["name"] == "Payment", "pm.info.requestName")
        expect(cx?.sent?.url == "https://coll.test/pay", "collection variable used: \(cx?.sent?.url ?? "nil")")
        expect(collStore.get(.environment, "token") == "dev", "environment loaded")

        // 4. Failures: network error, 404, skipRequest, script error stops the request, bad URL, compile error
        spec = RequestSpec(); spec.url = "https://down.test/x"
        ex = wait { [spec] in await runner.run(.init(spec: spec, scripts: [Scripts(post: "pm.test('has response', () => pm.expect(pm.response).to.exist);")])) }
        expect(ex.error == "Server unavailable" && ex.response == nil, "network error reported: \(ex.error ?? "nil")")
        expect(ex.failed == 1, "post script still ran without a response")
        spec.url = "https://api.test/missing"
        ex = wait { [spec] in await runner.run(.init(spec: spec, scripts: [Scripts(post: "pm.test('404', () => pm.response.to.be.notFound);")])) }
        expect(ex.response?.status == 404 && ex.passed == 1, "404 handled")
        ex = wait { [spec] in await runner.run(.init(spec: spec, scripts: [Scripts(pre: "pm.execution.skipRequest();")])) }
        expect(ex.skipped && ex.sent == nil, "skipRequest sends nothing")
        ex = wait { [spec] in await runner.run(.init(spec: spec, scripts: [Scripts(pre: "nope();")])) }
        expect(ex.error?.contains("ReferenceError") == true && ex.sent == nil, "pre-script error stops the request")
        spec.url = ""
        ex = wait { [spec] in await runner.run(.init(spec: spec)) }
        expect(ex.error != nil && ex.sent == nil, "empty URL reported")
        expect(!runner.compileErrors([Scripts(pre: "let x = ;")]).isEmpty, "compile errors found before running")

        // 5. Text helpers
        expect(JSONFormat.pretty(#"{"b":1,"a":{"c":[1,2]}}"#) == "{\n  \"b\": 1,\n  \"a\": {\n    \"c\": [\n      1,\n      2\n    ]\n  }\n}", "pretty keeps key order")
        let toks = Syntax.tokens(#"{"a": {{v}}}"#, .json)
        expect(toks.contains { $0.1 == .key } && toks.contains { $0.1 == .variable }, "tokens: key and variable")
        expect(Syntax.detect("  [1]") == .json && Syntax.detect("<a/>") == .markup, "language detection")
    }
}
