import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// Save as Example → it shows under its request → opens read-only → the collection's mock server answers with it,
    /// and Compare with… offers it.
    static func examplesChecks(shot: (String) -> String) {
        let api = MockTransport { _ in
            HTTPResponse(status: 201, headers: [Header("Content-Type", "application/json"), Header("X-Mock-Test", "yes")],
                         body: Data(#"{"id":42,"status":"created","amount":1500}"#.utf8), durationMs: 33)
        }
        var spec = (try? RequestSpec(curl: #"curl -X POST 'https://pay.test/v1/orders?currency=UZS' -H 'Content-Type: application/json' -d '{"amount":1500}'"#)) ?? RequestSpec()
        spec.url = "{{baseUrl}}/v1/orders?currency=UZS"
        let req = SavedRequest(name: "Create order", spec: spec)
        let coll = RequestCollection(name: "Shop", variables: [KV("baseUrl", "https://pay.test")], items: [.request(req)])
        var ws = Workspace()
        ws.collections = [coll]
        let app = AppModel(preview: ws, tabs: [], transport: api)
        app.open(request: req.id, in: coll.id)
        let tabId = app.selectedId
        expect(app.exampleBlocker(tabId) == "No response yet", "examples: nothing to save before Send")
        app.send(tabId)
        spin(4) { app.executions[tabId]?.response != nil && !app.runningTabs.contains(tabId) }
        expect(app.exampleBlocker(tabId) == nil, "examples: a saved request's response can be saved")
        guard let eid = app.saveExample(tabId: tabId, name: "") else { expect(false, "examples: saved"); return }
        let ex = app.examples(for: req.id)
        expect(ex.count == 1 && ex[0].name == "201 Created" && ex[0].status == 201, "examples: saved under the request with a default name: \(ex.map(\.name))")
        var free = RequestTab(); free.spec = spec
        app.tabs.append(free)
        app.executions[free.id] = app.executions[tabId]
        expect(app.exampleBlocker(free.id) == "Save the request first", "examples: an unsaved tab is told to save first")

        // Compare with… offers the example
        expect(app.compareSources(for: tabId).contains { $0.id == "e-\(eid)" && $0.response.status == 201 }, "examples: Compare offers the example")

        // Read-only example tab
        app.openExample(eid)
        expect(app.tab(app.selectedId)?.kind == .example(eid), "examples: opens in its own tab")
        for dark in [false, true] {
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.6)
            w.snapshot(shot("49-example-\(dark ? "dark" : "light")"))
        }
        expect(app.renameExample(eid, to: "Order created"), "examples: rename")
        expect(app.examples(for: req.id).first?.name == "Order created", "examples: renamed")

        // Mock server: the collection answers with its examples on 127.0.0.1
        do {
            let s = MockSession(collectionId: UUID()), first = s.port
            let other = MockServer(collection: coll)
            if (try? other.start(port: first)) != nil {
                s.start(coll)
                expect(s.running && s.port != first, "mock: a suggested port taken meanwhile is replaced (\(first) → \(s.port), \(s.error ?? "ok"))")
                s.stop()
                let typed = MockSession(collectionId: UUID())
                typed.port = first
                typed.start(coll)
                expect(!typed.running && typed.port == first && typed.error != nil, "mock: a port the user typed is not swapped: \(typed.error ?? "none")")
                typed.stop()
                other.stop()
            }
        }
        app.startMockServer(coll.id)
        let session = MockServers.shared.session(coll.id)
        spin(2) { session.running }
        expect(session.running && session.url.hasPrefix("http://127.0.0.1:"), "mock: running on 127.0.0.1 (\(session.error ?? "ok"))")
        if session.running {
            func call(_ method: String, _ path: String, headers: [String: String] = [:]) -> (Int, String, [AnyHashable: Any]) {
                var r = URLRequest(url: URL(string: session.url + path)!)
                r.httpMethod = method
                for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
                var out: (Int, String, [AnyHashable: Any]) = (0, "", [:]), done = false
                URLSession.shared.dataTask(with: r) { d, resp, _ in
                    let h = resp as? HTTPURLResponse
                    out = (h?.statusCode ?? 0, String(decoding: d ?? Data(), as: UTF8.self), h?.allHeaderFields ?? [:])
                    done = true
                }.resume()
                spin(4) { done }
                return out
            }
            let hit = call("POST", "/v1/orders?currency=UZS")
            expect(hit.0 == 201 && hit.1 == #"{"id":42,"status":"created","amount":1500}"# && (hit.2["X-Mock-Test"] as? String) == "yes",
                   "mock: answers with the saved example: \(hit.0) \(hit.1)")
            let named = call("POST", "/v1/orders", headers: ["x-mock-response-name": "Order created"])
            expect(named.0 == 201, "mock: x-mock-response-name picks the example")
            let miss = call("GET", "/nothing")
            expect(miss.0 == 404 && miss.1.contains("/v1/orders"), "mock: no match → 404 listing the routes: \(miss.1.prefix(120))")
            spin(0.5) { session.hits.count >= 3 }
            expect(session.hits.count >= 3, "mock: hits logged (\(session.hits.count))")
            for dark in [false, true] {
                let w = Win(ContentView(), model: app, dark: dark)
                spin(0.6)
                w.snapshot(shot("50-mock-\(dark ? "dark" : "light")"))
            }
        }
        session.stop()
        expect(!session.running, "mock: stops")
        app.deleteExample(eid)
        expect(app.examples(for: req.id).isEmpty && !app.tabs.contains { $0.kind == .example(eid) }, "examples: delete removes it and closes its tab")
    }
}
