import AppKit
import PostixCore
import SwiftUI

extension UICheck {
    /// Settings → Features: every function listed by group (on by default); switching one off hides its entry points.
    static func featureFlagChecks(shot: (String) -> String) {
        let d = UserDefaults.standard
        let keys = Feature.allCases.map(\.key)
        let saved = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        for k in keys { d.removeObject(forKey: k) }
        expect(Feature.allCases.allSatisfy(\.isOn), "flags ui: every function on by default")

        var ws = Workspace()
        let req = SavedRequest(name: "Pay", spec: (try? RequestSpec(curl: "curl https://api.test/pay")) ?? RequestSpec())
        let coll = RequestCollection(name: "Bank", items: [.request(req)])
        ws.collections = [coll]

        for dark in [false, true] {
            let app = AppModel(preview: ws, tabs: [])
            let w = Win(FeaturesView().background(Palette.page), model: app, size: NSSize(width: 540, height: 640), dark: dark)
            let sw = w.all(NSSwitch.self)
            expect(sw.count == 3 + Feature.allCases.count, "flags ui: Features lists 3 security + \(Feature.allCases.count) switches (\(sw.count))")
            expect(sw.dropFirst(3).allSatisfy { $0.state == .on }, "flags ui: the function switches are on")
            w.snapshot(shot("58-feature-flags-\(dark ? "dark" : "light")"))
            if let scroll = w.all(NSScrollView.self).first, let doc = scroll.documentView {
                doc.scroll(NSPoint(x: 0, y: doc.bounds.height))
                spin(0.3)
                w.snapshot(shot("58-feature-flags-bottom-\(dark ? "dark" : "light")"))
            }
        }

        // ⌘K: the panel opens while on, never while off
        do {
            let app = AppModel(preview: ws, tabs: [])
            app.searchOpen = true
            let on = Win(ContentView(), model: app)
            expect(on.field(placeholder: "Search requests, folders, environments, history, responses…") != nil, "flags ui: search panel shows while on")
            Feature.search.set(false)
            let off = Win(ContentView(), model: app)
            expect(off.field(placeholder: "Search requests, folders, environments, history, responses…") == nil, "flags ui: search off → no panel")
            Feature.search.set(true)
        }

        // Auth picker: switched-off types disappear (unless the request uses one: then a note says why)
        do {
            let app = AppModel(preview: ws, tabs: [])
            var auth = RequestAuth()
            auth.type = .bearer
            func titles() -> [String] {
                let w = Win(AuthSection(auth: Binding(get: { auth }, set: { auth = $0 })).padding(12), model: app, size: NSSize(width: 700, height: 300))
                return w.all(NSPopUpButton.self).first?.itemTitles ?? []
            }
            expect(titles().contains("JWT Bearer") && titles().contains("NTLM Authentication"), "flags ui: auth picker has JWT and NTLM while on")
            Feature.authJWT.set(false)
            Feature.authNTLM.set(false)
            let t = titles()
            expect(!t.contains("JWT Bearer") && !t.contains("NTLM Authentication") && t.contains("Bearer Token"), "flags ui: auth types off → hidden from the picker: \(t)")
            auth.type = .jwt
            expect(titles().contains("JWT Bearer"), "flags ui: a request already using a switched-off type still shows it")
            Feature.authJWT.set(true)
            Feature.authNTLM.set(true)
        }

        // gRPC off: no new gRPC tabs; an open one shows the "turned off" panel
        do {
            let app = AppModel(preview: ws, tabs: [])
            app.newGrpcTab()
            let grpcTab = app.selectedId
            expect(app.tab(grpcTab)?.spec.isGrpc == true, "flags ui: gRPC tab while on")
            Feature.grpc.set(false)
            let n = app.tabs.count
            app.newGrpcTab()
            expect(app.tabs.count == n, "flags ui: gRPC off → New gRPC Request does nothing")
            for dark in [false, true] {
                Win(ContentView(), model: app, dark: dark).snapshot(shot("58-feature-off-grpc-\(dark ? "dark" : "light")"))
            }
            Feature.grpc.set(true)
            expect(app.tab(grpcTab)?.spec.grpc != nil, "flags ui: the gRPC request is kept while off")
        }

        // Mock server off: can't start, and a running one stops
        do {
            let app = AppModel(preview: ws, tabs: [])
            app.startMockServer(coll.id)
            let s = MockServers.shared.session(coll.id)
            spin(1) { s.running }
            expect(s.running, "flags ui: mock server starts while on")
            Feature.mockServer.set(false)
            spin(0.5) { !s.running }
            expect(!s.running, "flags ui: mock server off → the running server stops")
            let n = app.tabs.count
            app.startMockServer(coll.id)
            expect(app.tabs.count == n && !s.running, "flags ui: mock server off → Start does nothing")
            Feature.mockServer.set(true)
        }
    }
}
