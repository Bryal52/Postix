import AppKit
import PostixCore
import SwiftUI

/// Draws the real window (sidebar, tabs, editors, response) with sample data in an off-screen window.
@MainActor
enum Preview {
    static func render(to path: String) {
        let json = #"{"cardId":"9860000000000000","provider":"DEMO","ccy":"USD","ext":"{{extId}}","service_id":2,"service_params":{"phone_number":"900000000","summa":"500"}}"#
        var pay = SavedRequest(name: "Card Payment", spec: (try? RequestSpec(curl: "curl '{{base}}/payments/pay?lang=en' -H 'content-type: application/json' -H 'Authorization: Bearer {{token}}' --data-raw '\(json)'")) ?? RequestSpec())
        pay.spec.body.raw = JSONFormat.pretty(pay.spec.body.raw)
        pay.scripts.post = "pm.test(\"Status code is 200\", () => pm.response.to.have.status(200));"
        let token = SavedRequest(name: "Get Token", spec: (try? RequestSpec(curl: "curl -X POST '{{base}}/oauth/token'")) ?? RequestSpec())
        let users = SavedRequest(name: "List Users", spec: (try? RequestSpec(curl: "curl '{{base}}/users?page=1'")) ?? RequestSpec())
        let del = SavedRequest(name: "Delete User", spec: (try? RequestSpec(curl: "curl -X DELETE '{{base}}/users/1'")) ?? RequestSpec())
        let folder = Folder(name: "Payments", items: [.request(pay), .request(token)])
        let bank = RequestCollection(name: "Bank API", variables: [KV("version", "2.0")], items: [.folder(folder), .request(users), .request(del)])
        let other = RequestCollection(name: "Public APIs", items: [])
        let env = RequestEnvironment(name: "Dev", values: [
            EnvVariable("base", "https://api.example.com"),
            EnvVariable("token", "eyJhbGciOiJIUzI1NiJ9.demo", type: .secret),
            EnvVariable("extId", "{{$guid}}"),
            EnvVariable("Refresh token", "pm.sendRequest(\"{{base}}/oauth/token\", (e, r) => pm.environment.set(\"token\", r.json().access_token));", type: .preScript),
            EnvVariable("Check status", "pm.test(\"2xx\", () => pm.response.to.be.success);", type: .postScript),
            EnvVariable("old", "1", enabled: false),
        ])
        var ws = Workspace()
        ws.collections = [bank, other]
        ws.environments = [env, RequestEnvironment(name: "Prod")]
        ws.activeEnvironmentId = env.id

        var reqTab = RequestTab()
        reqTab.customName = pay.name
        reqTab.spec = pay.spec
        reqTab.scripts = pay.scripts
        reqTab.source = .init(collectionId: bank.id, requestId: pay.id)
        reqTab.editor = .body
        reqTab.markSaved()
        reqTab.spec.headers.append(KV("X-Device", "ios"))   // unsaved change → dot
        var envTab = RequestTab(); envTab.kind = .environment(env.id)
        var free = RequestTab(); free.spec = (try? RequestSpec(curl: "curl https://api.example.com/health")) ?? RequestSpec()

        var ex = Execution()
        ex.sent = .init(method: "POST", url: "https://api.example.com/payments/pay?lang=en", headers: [], body: nil)
        let answer = #"{"status":"ok","transactionId":"7f3c9a20-51b4-4c1e-9a52-1f2e3d4c5b6a","amount":500,"currency":"UZS","card":{"masked":"9860 **** **** 0000","holder":"TEST USER"},"createdAt":"2026-11-20T10:15:00Z","fee":0,"receipt":null}"#
        ex.response = HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json"), Header("Set-Cookie", "sid=abc123; Path=/; HttpOnly"),
                                                          Header("X-Request-Id", "a1b2c3")], body: Data(answer.utf8), durationMs: 184)
        ex.tests = [TestResult(name: "Status code is 200", passed: true), TestResult(name: "Has transactionId", passed: true),
                    TestResult(name: "Fee is above zero", passed: false, error: "AssertionError: expected 0 to be above 0")]
        ex.logs = ["token refreshed"]

        var hist: [HistoryItem] = []
        for (i, r) in [pay, users, token, del].enumerated() {
            var e = Execution()
            e.date = Date().addingTimeInterval(Double(-i) * 900)
            e.sent = .init(method: r.spec.method, url: r.spec.url.replacingOccurrences(of: "{{base}}", with: "https://api.example.com"), headers: [], body: nil)
            e.response = HTTPResponse(status: [200, 200, 401, 204][i], headers: [], body: Data(), durationMs: 120)
            hist.append(HistoryItem(name: r.name, spec: r.spec, scripts: Scripts(), execution: e))
        }

        let shots: [(String, RequestTab.ID, SidebarSection)] = [
            ("window", reqTab.id, .collections), ("env", envTab.id, .environments), ("history", free.id, .history),
        ]
        for (name, selected, section) in shots {
            for dark in [false, true] {
                let model = AppModel(preview: ws, tabs: [reqTab, envTab, free], selected: selected, history: hist,
                                     executions: [reqTab.id: ex])
                model.sidebar = section
                let out = path.replacingOccurrences(of: ".png", with: "-\(name)\(dark ? "-dark" : "").png")
                snapshot(ContentView().environmentObject(model), size: NSSize(width: 1280, height: 820), dark: dark, to: out)
            }
        }
    }

    static func snapshot<V: View>(_ view: V, size: NSSize, dark: Bool, to path: String) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        win.contentView = host
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
    }
}
