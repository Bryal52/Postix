import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// ⌘K search over everything, and Compare with… on a response.
    static func searchCompareChecks(shot: (String) -> String) {
        // MARK: ⌘K
        var spec = (try? RequestSpec(curl: #"curl -X POST https://pay.test/v1/card2card -H 'X-Idempotency-Key: k' -d '{"amount":100000}'"#)) ?? RequestSpec()
        let transfer = SavedRequest(name: "Transfer money", spec: spec)
        spec = (try? RequestSpec(curl: "curl https://pay.test/v1/balance")) ?? RequestSpec()
        let balance = SavedRequest(name: "Balance", spec: spec)
        let coll = RequestCollection(name: "Bank", items: [.folder(Folder(name: "Payments", items: [.request(transfer)])), .request(balance)])
        var ws = Workspace()
        ws.collections = [coll]
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("transferLimit", "1")])
        ws.environments = [env]
        var ex = Execution()
        ex.response = HTTPResponse(status: 200, headers: [], body: Data(#"{"status":"approved","transfer":"T-778"}"#.utf8), durationMs: 80)
        let h = HistoryItem(name: "Transfer money", spec: transfer.spec, scripts: Scripts(), execution: ex)
        let app = AppModel(preview: ws, tabs: [RequestTab()], history: [h])
        for dark in [false, true] {
            app.searchOpen = true
            let w = Win(ZStack { ContentView(); SearchPanel(initialQuery: "transfer") }, model: app, dark: dark)
            spin(1.2)
            w.snapshot(shot("45-search-\(dark ? "dark" : "light")"))
        }
        app.searchOpen = false
        let r = Search.run("transfer", workspace: app.workspace, history: app.history)
        expect(Set(r.hits.map(\.section)) == [.requests, .environments, .history, .responses], "search: request, env variable, history and response found: \(r.hits.map(\.section))")
        app.openSearchTarget(.request(collectionId: coll.id, requestId: transfer.id))
        expect(app.tabs.first { $0.id == app.selectedId }?.source?.requestId == transfer.id && app.sidebar == .collections, "search: Enter opens the request")
        app.openSearchTarget(.environment(env.id))
        expect(app.tabs.first { $0.id == app.selectedId }?.kind == .environment(env.id) && app.sidebar == .environments, "search: opens the environment")
        app.openSearchTarget(.history(h.id))
        expect(app.executions[app.selectedId]?.response?.status == 200, "search: opens history with its response")
        app.searchOpen = true
        app.lock(); defer { app.unlock() }
        expect(!app.searchOpen, "search: closed when the app locks")

        // MARK: Compare with…
        var n = 0
        let api = MockTransport { _ in
            n += 1
            let body = n == 1 ? #"{"id":7,"status":"pending","amount":100,"items":[1,2]}"# : #"{"id":7,"status":"approved","amount":100,"items":[1,2,3],"rrn":"R1"}"#
            return HTTPResponse(status: n == 1 ? 202 : 200, headers: [Header("Content-Type", "application/json"), Header("Date", "d\(n)"), Header("X-Ver", "\(n)")],
                                body: Data(body.utf8), durationMs: 10)
        }
        var tab = RequestTab()
        tab.spec = (try? RequestSpec(curl: "curl https://pay.test/v1/status")) ?? RequestSpec()
        let capp = AppModel(preview: Workspace(), tabs: [tab], transport: api)
        expect(capp.compareSources(for: tab.id).isEmpty, "compare: nothing before the first response")
        for _ in 0..<2 {
            capp.send(tab.id)
            spin(4) { !capp.runningTabs.contains(tab.id) && capp.executions[tab.id]?.response != nil }
            spin(0.2)
        }
        let src = capp.compareSources(for: tab.id)
        expect(src.first?.id == "prev" && src.first?.response.status == 202, "compare: previous response offered first")
        if let was = src.first?.response, let now = capp.executions[tab.id]?.response {
            let d = ResponseDiff.compare(old: was, new: now)
            expect(d.status?.old == 202 && (d.fields ?? []).map(\.path).sorted() == ["$.items[2]", "$.rrn", "$.status"] && d.headers.map(\.path) == ["X-Ver"],
                   "compare: status, fields and headers: \((d.fields ?? []).map(\.path))")
        }
        for dark in [false, true] {
            let w = Win(CompareSheet(tabId: tab.id), model: capp, size: NSSize(width: 860, height: 600), dark: dark)
            spin(0.8)
            w.snapshot(shot("46-compare-\(dark ? "dark" : "light")"))
        }
    }
}
