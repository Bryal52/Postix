import Foundation
import PostixCore

extension Tests {
    /// JSON paths: reading a value by path, and finding the path of what was clicked.
    static func jsonPathTests() {
        let json = Data(#"{"data":{"token":"abc","items":[{"id":1},{"id":2,"ok":true}],"none":null},"a b":"spaced","n":3.5}"#.utf8)
        expect(JSONPath.value("data.token", in: json) == "abc", "string value")
        expect(JSONPath.value("data.items[1].id", in: json) == "2", "array index")
        expect(JSONPath.value("data.items[1].ok", in: json) == "true", "bool")
        expect(JSONPath.value("data.none", in: json) == "null", "null")
        expect(JSONPath.value("n", in: json) == "3.5", "number")
        expect(JSONPath.value(#"["a b"]"#, in: json) == "spaced", "quoted key")
        expect(JSONPath.value("data.items[0]", in: json) == #"{"id":1}"#, "object as compact JSON")
        expect(JSONPath.value("data.missing", in: json) == nil, "missing key")
        expect(JSONPath.value("data.items[5].id", in: json) == nil, "index out of range")
        expect(JSONPath.value("x", in: Data("not json".utf8)) == nil, "not JSON")
        expect(JSONPath.value("[1].id", in: Data(#"[{"id":"a"},{"id":"b"}]"#.utf8)) == "b", "root array")

        // Where a click lands in the pretty text
        let pretty = JSONFormat.pretty(String(decoding: json, as: UTF8.self))
        let ns = pretty as NSString
        func at(_ needle: String, plus: Int = 1) -> (path: String, value: String)? {
            let r = ns.range(of: needle)
            return r.location == NSNotFound ? nil : JSONPath.path(at: r.location + plus, in: pretty)
        }
        expect(at(#""abc""#)?.path == "data.token" && at(#""abc""#)?.value == "abc", "click on a string value: \(String(describing: at(#""abc""#)))")
        expect(at(#""token""#)?.path == "data.token", "click on the key gives its value")
        expect(at(#""id": 2"#, plus: 6)?.path == "data.items[1].id", "click on a number in an array: \(String(describing: at(#""id": 2"#, plus: 6)))")
        expect(at(#""spaced""#)?.path == #"["a b"]"#, "quoted key path")
        expect(at("{", plus: 0) == nil, "click on a bracket")
        expect(JSONPath.path(at: 3, in: "plain text") == nil, "not JSON text")
    }
}

extension Tests {
    /// Flows: a login → pay chain with an extracted token, stops on problems, storage.
    static func flowTests() {
        let server = MockTransport { req in
            let path = req.url?.path ?? ""
            var json: [String: Any] = ["auth": req.value(forHTTPHeaderField: "Authorization") ?? "", "path": path]
            if path == "/login" { json = ["data": ["token": "T-1", "user": ["id": 7]]] }
            let body = try JSONSerialization.data(withJSONObject: json)
            let status = path == "/boom" ? 500 : 200
            return HTTPResponse(status: status, headers: [Header("Content-Type", "application/json"), Header("X-Trace", "tr-9")],
                                body: body, durationMs: 3)
        }
        func step(_ name: String, _ curl: String, extracts: [Extract] = [], post: String = "") -> FlowStep {
            FlowStep(name: name, spec: try! RequestSpec(curl: curl), scripts: Scripts(post: post), extracts: extracts)
        }
        let login = step("Login", "curl -X POST {{base}}/login", extracts: [
            Extract(variable: "token", source: .body("data.token")),
            Extract(variable: "trace", source: .header("x-trace")),
            Extract(variable: "code", source: .status),
        ], post: "pm.variables.set('fromScript', 'S');")
        let pay = step("Pay", "curl -X POST {{base}}/pay -H 'Authorization: Bearer {{token}}' -H 'X-S: {{fromScript}}'")
        var off = step("Off", "curl {{base}}/off"); off.enabled = false
        let me = step("Me", "curl {{base}}/me?u={{code}}")
        let flow = Flow(name: "Payment", steps: [login, off, pay, me])
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("base", "https://f.test")])

        // Next step, one at a time
        let runner = FlowRunner(transport: server)
        let r1 = wait { await runner.next(flow, environment: env, globals: [:]) }
        expect(r1?.stepId == login.id && r1?.problem == nil, "step 1: \(r1?.problem ?? "nil")")
        expect(r1?.extracted == ["token": "T-1", "trace": "tr-9", "code": "200"], "extracted: \(r1?.extracted ?? [:])")
        expect(runner.values["token"] == "T-1" && runner.values["fromScript"] == "S", "flow values: \(runner.values)")
        let r2 = wait { await runner.next(flow, environment: env, globals: [:]) }
        expect(r2?.stepId == pay.id, "disabled step skipped")
        expect(r2?.execution.sent?.headers.contains(Header("Authorization", "Bearer T-1")) == true, "token used in step 2")
        expect(r2?.execution.sent?.headers.contains(Header("X-S", "S")) == true, "script variable carried")
        let r3 = wait { await runner.next(flow, environment: env, globals: [:]) }
        expect(r3?.execution.sent?.url == "https://f.test/me?u=200", "status extract used: \(r3?.execution.sent?.url ?? "")")
        let r4 = wait { await runner.next(flow, environment: env, globals: [:]) }
        expect(r4 == nil && runner.isFinished, "nothing after the last step")

        // Reset, then Run all
        runner.reset()
        expect(runner.values.isEmpty && runner.nextIndex == 0, "reset")
        let all = wait { await runner.runAll(flow, environment: env, globals: [:]) }
        expect(all.count == 3 && all.allSatisfy { $0.problem == nil }, "run all: \(all.map { $0.problem ?? "ok" })")

        // Problems stop Run all
        var broken = flow
        broken.steps.insert(step("Boom", "curl {{base}}/boom"), at: 1)
        runner.reset()
        let stopped = wait { await runner.runAll(broken, environment: env, globals: [:]) }
        expect(stopped.count == 2 && stopped.last?.problem?.contains("500") == true, "500 stops: \(stopped.map { $0.problem ?? "ok" })")
        let cont = wait { await runner.next(broken, environment: env, globals: [:]) }
        expect(cont?.stepId == pay.id, "Next step continues after a stop on purpose")

        var missing = flow
        missing.steps[0].extracts = [Extract(variable: "nope", source: .body("data.absent"))]
        runner.reset()
        let m = wait { await runner.runAll(missing, environment: env, globals: [:]) }
        expect(m.count == 1 && m[0].problem == "nope: not found in the response", "missing extract stops: \(m.map { $0.problem ?? "ok" })")

        let failing = Flow(name: "T", steps: [step("Test", "curl {{base}}/x", post: "pm.test('fails', () => pm.expect(1).to.equal(2));"), me])
        runner.reset()
        let t = wait { await runner.runAll(failing, environment: env, globals: [:]) }
        expect(t.count == 1 && t[0].problem?.contains("test") == true, "failed test stops: \(t.map { $0.problem ?? "ok" })")

        // Environment changes by scripts are kept
        let setter = Flow(name: "E", steps: [step("Set", "curl {{base}}/x", post: "pm.environment.set('seen', 'yes');")])
        runner.reset()
        _ = wait { await runner.runAll(setter, environment: env, globals: [:]) }
        expect(runner.environment?.dictionary["seen"] == "yes", "environment change kept")

        // A step from a collection request: a copy with its source
        let saved = SavedRequest(name: "Pay", spec: try! RequestSpec(curl: "curl https://x.test/pay"), scripts: Scripts(pre: "1;"))
        let coll = RequestCollection(name: "Bank", items: [.folder(Folder(name: "Payments", items: [.request(saved)]))])
        let copy = Flow.step(from: saved, in: coll)
        expect(copy.id != saved.id && copy.spec == saved.spec && copy.scripts == saved.scripts, "copy of the request")
        expect(copy.source?.requestId == saved.id && copy.source?.path == "Bank / Payments / Pay", "source: \(copy.source?.path ?? "")")

        // Storage
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("postix-flows-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var ws = Workspace()
        ws.flows = [flow]
        try? WorkspaceStore(directory: dir).save(ws)
        let loaded = WorkspaceStore(directory: dir).load().0
        expect(loaded.flows == [flow], "flows saved and loaded")
    }
}
