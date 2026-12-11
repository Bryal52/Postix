import Foundation
import PostixCore

extension Tests {
    /// Postman Collection v2.1: import, auth inheritance, scripts, export round trip.
    static func postmanCollectionTests() {
        let json = """
        {
          "info": {"_postman_id": "11111111-2222-3333-4444-555555555555", "name": "Bank API",
                   "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},
          "auth": {"type": "bearer", "bearer": [{"key": "token", "value": "{{token}}", "type": "string"}]},
          "event": [{"listen": "prerequest", "script": {"type": "text/javascript", "exec": ["pm.variables.set('c', 1);", "// end"]}}],
          "variable": [{"key": "base", "value": "https://api.test"}, {"key": "off", "value": "1", "disabled": true}],
          "item": [
            {"name": "Payments",
             "event": [{"listen": "test", "script": {"exec": "pm.test('f', () => {});"}}],
             "item": [
               {"name": "Pay",
                "event": [{"listen": "test", "script": {"exec": ["pm.test('200', () => pm.response.to.have.status(200));"]}}],
                "request": {"method": "POST",
                            "header": [{"key": "Content-Type", "value": "application/json"}, {"key": "X-Off", "value": "1", "disabled": true}],
                            "body": {"mode": "raw", "raw": "{\\"sum\\": 500}", "options": {"raw": {"language": "json"}}},
                            "url": {"raw": "{{base}}/pay?lang=ru", "host": ["{{base}}"], "path": ["pay"], "query": [{"key": "lang", "value": "ru"}]}}},
               {"name": "Basic",
                "request": {"method": "GET", "auth": {"type": "basic", "basic": [{"key": "username", "value": "u"}, {"key": "password", "value": "p"}]},
                            "url": "{{base}}/me"}},
               {"name": "Open", "request": {"method": "GET", "auth": {"type": "noauth"}, "url": "{{base}}/open"}}
             ]},
            {"name": "Form", "request": {"method": "POST", "url": "https://x.test/f",
              "body": {"mode": "urlencoded", "urlencoded": [{"key": "a", "value": "1"}, {"key": "b", "value": "2", "disabled": true}]}}},
            {"name": "Upload", "request": {"method": "POST", "url": "https://x.test/u",
              "body": {"mode": "formdata", "formdata": [{"key": "f", "type": "file", "src": "/tmp/a.png"}, {"key": "t", "value": "x", "type": "text"}]}}},
            {"name": "Key", "request": {"method": "GET", "url": "https://x.test/k",
              "auth": {"type": "apikey", "apikey": [{"key": "key", "value": "X-Api"}, {"key": "value", "value": "123"}, {"key": "in", "value": "query"}]}}},
            {"name": "GQL", "request": {"method": "POST", "url": "https://x.test/graphql",
              "body": {"mode": "graphql", "graphql": {"query": "{ me { id } }", "variables": "{}"}}}},
            "garbage"
          ]
        }
        """
        let c: RequestCollection
        do { c = try RequestCollection(postman: Data(json.utf8)) } catch { expect(false, "collection import: \(error)"); return }
        expect(c.name == "Bank API", "name")
        expect(c.id.uuidString.lowercased() == "11111111-2222-3333-4444-555555555555", "Postman id kept")
        expect(c.variables.map(\.key) == ["base", "off"] && c.variables[1].enabled == false, "collection variables")
        expect(c.scripts.pre == "pm.variables.set('c', 1);\n// end", "collection pre-script: \(c.scripts.pre)")
        expect(c.items.map(\.name) == ["Payments", "Form", "Upload", "Key", "GQL"], "top items, garbage skipped: \(c.items.map(\.name))")
        guard case .folder(let folder)? = c.items.first else { expect(false, "folder"); return }
        expect(folder.scripts.post == "pm.test('f', () => {});", "folder script as a single string")
        let reqs = c.allRequests
        guard reqs.count == 7 else { expect(false, "7 requests: \(reqs.count)"); return }
        let pay = reqs[0]
        expect(pay.spec.method == "POST" && pay.spec.url == "{{base}}/pay?lang=ru", "url raw: \(pay.spec.url)")
        expect(pay.spec.headers.map(\.key) == ["Content-Type", "X-Off"] && !pay.spec.headers[1].enabled, "headers")
        expect(pay.spec.body.mode == .raw && pay.spec.body.language == .json && pay.spec.body.raw == #"{"sum": 500}"#, "raw body")
        expect(pay.spec.auth.type == .bearer && pay.spec.auth.token == "{{token}}", "auth inherited from collection")
        expect(pay.scripts.post.contains("status(200)"), "request test script")
        expect(reqs[1].spec.auth.type == .basic && reqs[1].spec.auth.username == "u" && reqs[1].spec.auth.password == "p", "basic")
        expect(reqs[2].spec.auth.type == .none, "noauth stays none")
        expect(reqs[3].spec.body.mode == .urlencoded && reqs[3].spec.body.urlencoded.count == 2 && !reqs[3].spec.body.urlencoded[1].enabled, "urlencoded")
        expect(reqs[4].spec.body.mode == .formData && reqs[4].spec.body.form[0].isFile && reqs[4].spec.body.form[0].value == "/tmp/a.png", "form-data file")
        expect(reqs[5].spec.auth.type == .apiKey && reqs[5].spec.auth.apiKey == "X-Api" && reqs[5].spec.auth.apiValue == "123" && !reqs[5].spec.auth.apiInHeader, "apikey in query")
        expect(reqs[6].spec.body.mode == .graphql && reqs[6].spec.body.graphqlQuery == "{ me { id } }", "graphql")

        // Export and back: the same tree and requests
        guard let out = try? c.postmanJSON(), let back = try? RequestCollection(postman: out) else { expect(false, "export round trip"); return }
        let obj = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any]
        expect(((obj?["info"] as? [String: Any])?["schema"] as? String)?.contains("v2.1.0") == true, "schema v2.1")
        expect(back.name == c.name && back.items.map(\.name) == c.items.map(\.name), "tree survives")
        expect(back.allRequests.map { idless($0.spec) } == c.allRequests.map { idless($0.spec) }, "requests survive")
        expect(back.allRequests.map(\.scripts) == c.allRequests.map(\.scripts), "scripts survive")
        expect(back.scripts == c.scripts && back.variables.map(\.key) == c.variables.map(\.key), "collection level survives")
        expect(c.postmanFileName == "Bank API.postman_collection.json", "file name")

        // Not a collection
        expect((try? RequestCollection(postman: Data("{".utf8))) == nil, "broken JSON")
        expect((try? RequestCollection(postman: Data(#"{"name":"env","values":[]}"#.utf8))) == nil, "an environment is not a collection")
    }

    /// Row ids are new on every import; compare everything else.
    static func idless(_ s: RequestSpec) -> RequestSpec {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        func z(_ rows: [KV]) -> [KV] { rows.map { var r = $0; r.id = zero; return r } }
        var s = s
        s.headers = z(s.headers); s.body.form = z(s.body.form); s.body.urlencoded = z(s.body.urlencoded)
        return s
    }
}

extension Tests {
    /// Collection Runner: order, iterations, environment carried between requests, summary, cancel.
    static func collectionRunnerTests() {
        let echo = MockTransport { req in
            let body = try JSONSerialization.data(withJSONObject: ["auth": req.value(forHTTPHeaderField: "Authorization") ?? "",
                                                                    "path": req.url?.path ?? ""])
            return HTTPResponse(status: req.url?.path == "/bad" ? 500 : 200, headers: [], body: body, durationMs: 2)
        }
        let login = SavedRequest(name: "Login", spec: try! RequestSpec(curl: "curl {{base}}/login"),
                                 scripts: Scripts(post: "pm.environment.set('token', 'T' + pm.info.iteration);"))
        let me = SavedRequest(name: "Me", spec: try! RequestSpec(curl: "curl {{base}}/me -H 'Authorization: {{token}}'"),
                              scripts: Scripts(post: "pm.test('token', () => pm.expect(pm.response.json().auth).to.eql('T' + pm.info.iteration));"))
        let bad = SavedRequest(name: "Bad", spec: try! RequestSpec(curl: "curl {{base}}/bad"),
                               scripts: Scripts(post: "pm.test('200', () => pm.response.to.have.status(200));"))
        let folder = Folder(name: "Auth", items: [.request(login), .request(me)])
        let coll = RequestCollection(name: "C", items: [.folder(folder), .request(bad)])
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("base", "https://r.test")])

        // Whole collection, 2 iterations
        let runner = CollectionRunner(transport: echo)
        let seen = Box<[String]>(); seen.value = []
        let lock = NSLock()
        let summary = wait {
            await runner.run(RunPlan(collection: coll, iterations: 2, environment: env)) { r in
                lock.withLock { seen.value!.append("\(r.iteration):\(r.name)") }
            }
        }
        expect(seen.value! == ["0:Login", "0:Me", "0:Bad", "1:Login", "1:Me", "1:Bad"], "order: \(seen.value!)")
        expect(summary.total == 6 && summary.passed == 2 && summary.failed == 2, "summary: \(summary)")
        expect(summary.environment?.dictionary["token"] == "T1", "environment changes kept: \(summary.environment?.dictionary ?? [:])")

        // Only a folder
        let folderRun = wait { await CollectionRunner(transport: echo).run(RunPlan(collection: coll, folderId: folder.id, environment: env)) { _ in } }
        expect(folderRun.total == 2 && folderRun.failed == 0, "folder only: \(folderRun)")

        // Cancel after the first result
        let count = Box<Int>(); count.value = 0
        let task = Box<Task<RunSummary, Never>>()
        let stopped = wait { () -> RunSummary in
            let t = Task {
                await CollectionRunner(transport: echo).run(RunPlan(collection: coll, iterations: 5, delayMs: 20, environment: env)) { _ in
                    lock.withLock { count.value! += 1 }
                    task.value?.cancel()
                }
            }
            task.value = t
            return await t.value
        }
        expect(stopped.cancelled && stopped.total < 15, "cancelled early: \(stopped.total)")
    }
}
