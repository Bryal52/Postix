import Foundation
import PostixCore

extension Tests {
    /// Environments: variable types (value, secret, pre/post scripts), Postman import/export, running with scripts.
    static func environmentTests() {
        // 1. Import a file exported from Postman
        let postman = """
        {
          "id": "5f0c7d1e-1111-4a2b-9c3d-123456789abc",
          "name": "New Environment",
          "values": [
            {"key": "base", "value": "https://api.test", "type": "default", "enabled": true},
            {"key": "token", "value": "s3cr3t", "type": "secret", "enabled": true},
            {"key": "old", "value": "1", "type": "text", "enabled": true},
            {"key": "off", "value": "x", "type": "default", "enabled": false},
            {"key": "bare", "value": "y"}
          ],
          "_postman_variable_scope": "environment",
          "_postman_exported_at": "2026-11-20T10:00:00.000Z",
          "_postman_exported_using": "Postman/11.20.0"
        }
        """
        guard let env = try? RequestEnvironment(postman: Data(postman.utf8)) else {
            expect(false, "Postman environment imported"); return
        }
        expect(env.name == "New Environment", "name")
        expect(env.id.uuidString.lowercased() == "5f0c7d1e-1111-4a2b-9c3d-123456789abc", "Postman id kept")
        expect(env.values.map(\.key) == ["base", "token", "old", "off", "bare"], "rows in order")
        expect(env.values.map(\.type) == [.default, .secret, .default, .default, .default], "types: \(env.values.map(\.type))")
        expect(env.values[3].enabled == false && env.values[4].enabled, "enabled flags (missing = on)")
        expect(env.dictionary == ["base": "https://api.test", "token": "s3cr3t", "old": "1", "bare": "y"], "dictionary skips disabled")

        // 2. Script rows: not variables, run as scripts in table order
        var withScripts = env
        withScripts.values += [
            EnvVariable("auth", "pm.variables.set('trail', 'E1');", type: .preScript),
            EnvVariable("off script", "throw 1", type: .preScript, enabled: false),
            EnvVariable("check", "pm.test('env post', () => pm.response.to.have.status(200));", type: .postScript),
            EnvVariable("auth2", "pm.variables.set('trail', pm.variables.get('trail') + 'E2');", type: .preScript),
        ]
        expect(withScripts.dictionary["auth"] == nil && withScripts.dictionary.count == 4, "scripts are not variables")
        let chain = withScripts.scriptChain
        expect(chain.count == 3, "three enabled script rows: \(chain.count)")
        expect(chain.first?.pre.contains("E1") == true && chain[1].post.contains("env post") && chain[2].pre.contains("E2"), "script order")

        // 3. Export for Postman and back
        guard let data = try? withScripts.postmanJSON(),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["values"] as? [[String: Any]] else { expect(false, "export"); return }
        expect(obj["_postman_variable_scope"] as? String == "environment", "Postman scope")
        expect(obj["name"] as? String == "New Environment", "export name")
        expect(rows.count == 9, "all rows exported")
        expect(rows[1]["type"] as? String == "secret", "secret stays secret")
        expect(rows[5]["type"] as? String == "default" && rows[5]["_postix_type"] as? String == "pre-script",
               "script row is a plain variable for Postman: \(rows[5])")
        expect(rows[3]["enabled"] as? Bool == false, "disabled exported")
        expect(withScripts.postmanFileName == "New Environment.postman_environment.json", "file name")
        let back = try? RequestEnvironment(postman: data)
        expect(back?.values.map(\.type) == withScripts.values.map(\.type), "types survive a round trip")
        expect(back?.values.map(\.value) == withScripts.values.map(\.value), "values survive a round trip")
        expect(back?.id == withScripts.id, "id survives a round trip")

        // 4. Broken files
        expect((try? RequestEnvironment(postman: Data("nope".utf8))) == nil, "not JSON")
        expect((try? RequestEnvironment(postman: Data(#"{"name":"x"}"#.utf8))) == nil, "no values")
        let globals = try? RequestEnvironment(postman: Data(#"{"name":"G","values":[{"key":"a","value":"1"}],"_postman_variable_scope":"globals"}"#.utf8))
        expect(globals?.dictionary == ["a": "1"], "globals file accepted too")
        let numbers = try? RequestEnvironment(postman: Data(#"{"name":"N","values":[{"key":"n","value":5},{"key":"b","value":true}]}"#.utf8))
        expect(numbers?.dictionary == ["n": "5", "b": "true"], "non-string values: \(numbers?.dictionary ?? [:])")

        // 5. Postix's own saved format: older files (rows without a type) still load
        let old = #"{"id":"5F0C7D1E-1111-4A2B-9C3D-123456789ABC","name":"Dev","values":[{"id":"6F0C7D1E-1111-4A2B-9C3D-123456789ABC","key":"k","value":"v","enabled":true,"isFile":false}]}"#
        let decoded = try? JSONDecoder().decode(RequestEnvironment.self, from: Data(old.utf8))
        expect(decoded?.values.first?.type == .default && decoded?.dictionary == ["k": "v"], "old Postix file")
        let again = try? JSONDecoder().decode(RequestEnvironment.self, from: JSONEncoder().encode(withScripts))
        expect(again == withScripts, "Codable round trip")

        // 6. Running: environment scripts go first (env → collection → request), variables filled
        let echo = MockTransport { req in
            let body = try JSONSerialization.data(withJSONObject: ["url": req.url?.absoluteString ?? ""])
            return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: body, durationMs: 1)
        }
        var req = SavedRequest(name: "R", spec: try! RequestSpec(curl: "curl '{{base}}/p?t={{trail}}'"))
        req.scripts = Scripts(pre: "pm.variables.set('trail', pm.variables.get('trail') + 'R');")
        let coll = RequestCollection(name: "C", scripts: Scripts(pre: "pm.variables.set('trail', pm.variables.get('trail') + 'C');"),
                                     items: [.request(req)])
        let store = VariableStore()
        let runner = RequestRunner(store: store, transport: echo)
        let ex = wait { [req, withScripts] in await runner.run(req.id, in: coll, environment: withScripts) }
        expect(ex?.sent?.url == "https://api.test/p?t=E1E2CR", "env scripts first: \(ex?.sent?.url ?? ex?.error ?? "nil")")
        expect(ex?.tests.map(\.name) == ["env post"] && ex?.passed == 1, "env post-script test")

        // 7. After a run, pm.environment.set/unset go back into the table; scripts untouched
        store.set(.environment, "token", "new")
        store.set(.environment, "added", "1")
        store.unset(.environment, "old")
        var synced = withScripts
        synced.update(from: store.all(.environment))
        expect(synced.values.first { $0.key == "token" }?.value == "new", "changed value")
        expect(synced.values.first { $0.key == "token" }?.type == .secret, "type kept")
        expect(synced.values.last?.key == "added" && synced.values.last?.type == .default, "new variable appended")
        expect(!synced.values.contains { $0.key == "old" }, "unset removed")
        expect(synced.values.contains { $0.key == "off" && !$0.enabled }, "disabled row kept")
        expect(synced.scriptChain.count == 3, "scripts kept")
    }
}
