import AppKit
import PostixCore
import SwiftUI

/// `Postix --ui-check <dir>`: drives the real window off screen — types into fields, does what each button does,
/// checks the result, and saves a picture of every screen. Uses a fake server and never touches the user's files.
@MainActor
enum UICheck {
    static var failures = 0
    static var passed = 0

    static func expect(_ ok: Bool, _ what: String, line: Int = #line) {
        if ok { passed += 1 } else { failures += 1; print("FAIL [\(line)] \(what)") }
    }

    /// Lets the main run loop work (SwiftUI updates, async sends) until `done` or the timeout.
    static func spin(_ seconds: Double = 0.25, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if done() { return }
        }
    }

    // MARK: Fake server

    static let server = MockTransport { req in
        let path = req.url?.path ?? ""
        if req.url?.host == "down.test" { throw TransportError.failed("Could not connect to the server") }
        if path == "/slow" { Thread.sleep(forTimeInterval: 1.5) }
        if path == "/big" {   // ~5 MB of JSON
            let row = #"{"id":1,"name":"A fairly long item name for the stress check","tags":["a","b","c"],"price":12.5,"ok":true}"#
            let big = "[" + Array(repeating: row, count: 50_000).joined(separator: ",") + "]"
            return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")], body: Data(big.utf8), durationMs: 900)
        }
        var json: [String: Any] = ["method": req.httpMethod ?? "", "url": req.url?.absoluteString ?? "",
                                   "auth": req.value(forHTTPHeaderField: "Authorization") ?? ""]
        if path == "/token" { json = ["access_token": "T-777"] }
        let body = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        return HTTPResponse(status: path == "/missing" ? 404 : 200,
                            headers: [Header("Content-Type", "application/json"), Header("Set-Cookie", "sid=s1; Path=/; HttpOnly")],
                            body: body, durationMs: 42)
    }

    // MARK: Window

    @MainActor
    final class Win {
        let host: NSHostingView<AnyView>
        let window: NSWindow
        init<V: View>(_ view: V, model: AppModel, size: NSSize = NSSize(width: 1280, height: 820), dark: Bool = false, settle: TimeInterval = 0.5) {
            host = NSHostingView(rootView: AnyView(view.environmentObject(model).frame(width: size.width, height: size.height)))
            host.frame = NSRect(origin: .zero, size: size)
            // The same chrome as the real window: hidden, transparent title bar with traffic lights over the content.
            window = OffscreenWindow(contentRect: host.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
            // Never on the user's screen: macOS pulls a titled window back onto a display when it's shown,
            // so OffscreenWindow refuses that, and the window is fully transparent anyway.
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.alphaValue = 0
            window.collectionBehavior = [.transient, .ignoresCycle]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.contentView = host
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            if settle > 0 { spin(settle) }
        }

        func all<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            return walk(host)
        }

        func field(placeholder: String) -> NSTextField? { all(NSTextField.self).first { $0.placeholderString == placeholder && $0.isEditable } }
        func field(value: String) -> NSTextField? { all(NSTextField.self).first { $0.stringValue == value && $0.isEditable } }

        /// Types into a text field the way a person does: focus it, replace the text, press nothing else.
        @discardableResult
        func type(_ text: String, into f: NSTextField?, replace: Bool = true) -> Bool {
            guard let f else { return false }
            window.makeFirstResponder(f)
            spin(0.1)
            guard let editor = f.currentEditor() as? NSTextView else { return false }
            if replace { editor.selectAll(nil) }
            editor.insertText(text, replacementRange: editor.selectedRange())
            spin(0.3)
            return true
        }

        /// Types into a code editor (body, scripts).
        @discardableResult
        func type(_ text: String, intoEditorContaining marker: String?) -> Bool {
            let views = all(NSTextView.self).filter { $0.isEditable && !$0.isFieldEditor }
            guard let tv = marker.map({ m in views.first { $0.string.contains(m) } }) ?? views.first else { return false }
            window.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            tv.insertText(text, replacementRange: tv.selectedRange())
            spin(0.3)
            return true
        }

        /// A real mouse click, as the window would get it (y from the top).
        func click(at p: NSPoint) {
            if !window.isVisible {
                _ = NSApplication.shared
                NSApp.setActivationPolicy(.accessory)
                window.setFrameOrigin(NSPoint(x: -20000, y: -20000))   // a real window, off screen and transparent (see init)
                window.orderFrontRegardless()
                window.makeKey()
                spin(0.4)
            }
            let loc = NSPoint(x: p.x, y: host.bounds.height - p.y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(e)
                }
                spin(0.05)
            }
            spin(0.3)
        }

        func snapshot(_ path: String) {
            host.layoutSubtreeIfNeeded()
            spin(0.3)
            // The whole frame view, so the traffic lights are in the picture too.
            let frame = window.contentView?.superview ?? host
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: Sample workspace

    static func sample() -> (Workspace, coll: RequestCollection, pay: SavedRequest, folder: Folder, env: RequestEnvironment) {
        var pay = SavedRequest(name: "Payment", spec: (try? RequestSpec(curl: "curl '{{base}}/pay' -H 'Authorization: Bearer {{token}}' --data-raw '{\"sum\":500}'")) ?? RequestSpec())
        pay.scripts.post = "pm.test('200', () => pm.response.to.have.status(200)); pm.environment.set('last', 'paid');"
        let token = SavedRequest(name: "Token", spec: (try? RequestSpec(curl: "curl -X POST '{{base}}/token'")) ?? RequestSpec(),
                                 scripts: Scripts(post: "pm.environment.set('token', pm.response.json().access_token);"))
        let folder = Folder(name: "Payments", items: [.request(token), .request(pay)])
        let coll = RequestCollection(name: "Bank", variables: [KV("v", "1")], items: [.folder(folder)])
        let env = RequestEnvironment(name: "Dev", values: [EnvVariable("base", "https://api.test"), EnvVariable("token", "old", type: .secret)])
        var ws = Workspace()
        ws.collections = [coll, RequestCollection(name: "Other")]
        ws.environments = [env]
        ws.activeEnvironmentId = env.id
        return (ws, coll, pay, folder, env)
    }

    // MARK: The checks

    static func run(_ dir: String) -> Int32 {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ name: String) -> String { (dir as NSString).appendingPathComponent(name + ".png") }
        let (ws, coll, pay, folder, env) = sample()
        let logDir = URL(fileURLWithPath: dir).appendingPathComponent("logs")
        try? FileManager.default.removeItem(at: logDir)
        Log.enableFile(LogFile(directory: logDir))
        // The checks below predate Offline mode and reach fake hosts (id.test, api.test) through fakes: run them Online.
        // networkModeChecks switches to Offline itself.
        NetworkMode.isOnline = true
        // POSTIX_UI_CHECK=stress runs only the timings, for profiling.
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "docs" {
            docsChecks(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "flags" {
            featureFlagChecks(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "grpc" {
            grpcChecks(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "authdata" {
            authChecks(shot: shot)
            runnerDataChecks(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "search" {
            searchCompareChecks(shot: shot)
            examplesChecks(shot: shot)
            networkModeChecks(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "tables" {
            tables(shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }
        if ProcessInfo.processInfo.environment["POSTIX_UI_CHECK"] == "stress" {
            stress(ws: ws, shot: shot)
            print("ui-check: \(passed) passed, \(failures) failed")
            return failures == 0 ? 0 : 1
        }

        // 1. Request tab: typing in the URL, pasting a curl, typing the body, Send, Save
        do {
            let empty = RequestTab()
            let app = AppModel(preview: ws, tabs: [empty], transport: server)
            let w = Win(ContentView(), model: app)
            w.snapshot(shot("01-empty"))
            // Select a word and press { twice → {{word}}, the word stays selected (Postman's wrap)
            do {
                let f = w.field(placeholder: "Enter URL or paste curl")
                w.type("https://api.test/token", into: f)
                if let ed = f?.currentEditor() as? NSTextView {
                    ed.setSelectedRange(NSRange(location: 17, length: 5))
                    BracketWrap.wrap(ed, "{"); BracketWrap.wrap(ed, "{")
                    spin(0.2)
                    expect(app.tab(empty.id)?.spec.url == "https://api.test/{{token}}", "{ { wraps the selection: \(app.tab(empty.id)?.spec.url ?? "nil")")
                    expect((ed.string as NSString).substring(with: ed.selectedRange()) == "token", "word stays selected after wrap")
                    ed.setSelectedRange(NSRange(location: ed.string.count, length: 0))
                    expect(!BracketWrap.wrap(ed, "{"), "{ without a selection types normally")
                    ed.undoManager?.undo(); spin(0.2)
                } else { expect(false, "URL field editor for wrap") }
            }
            expect(w.type("https://api.test/users?page=2", into: w.field(placeholder: "Enter URL or paste curl")), "URL field found")
            expect(app.tab(empty.id)?.spec.url == "https://api.test/users?page=2", "typing in URL: \(app.tab(empty.id)?.spec.url ?? "nil")")
            expect(app.tab(empty.id)?.spec.params.map(\.key) == ["page"], "params follow the URL")
            app.updateTab(empty.id) { $0.editor = .params }
            spin()
            expect(w.field(value: "page") != nil, "params table shows the parameter")

            // Paste a whole curl into the URL field
            let curl = "curl 'https://api.test/pay' -H 'X-Device: ios' --data-raw '{\"a\":1}'"
            w.type(curl, into: w.field(placeholder: "Enter URL or paste curl"))
            let t = app.tab(empty.id)
            expect(t?.spec.method == "POST" && t?.spec.url == "https://api.test/pay", "curl paste fills method and URL: \(t?.spec.method ?? "") \(t?.spec.url ?? "")")
            expect(t?.spec.headers.contains { $0.key == "X-Device" } == true && t?.spec.body.mode == .raw, "curl paste fills headers and body")
            expect(t?.editor == .body, "body section opened after paste")
            expect(t?.spec.body.raw == "{\n  \"a\": 1\n}", "pasted curl body beautified: \(t?.spec.body.raw ?? "")")

            // A real paste (⌘V path) of a multi-line, tab-indented curl with long tokens
            do {
                let long = ["content-type: application/json", "Api-Version: 2.0", "Feature-Version: 1.0", "Extra-Version: 1",
                            "accept: application/json", "App-OS: ios", "App-OS-Version: 27.0.1", "Build-Version: 100",
                            "App-Version: 1.0.0", "Bundle-Identifier: com.example.App", "Uuid: 00000000-0000-4000-8000-000000000001",
                            "Accept-Language: ru", "authorization: Bearer " + String(repeating: "a", count: 420),
                            "Device-Name: Apple iPhone", "AppiCrypt: " + String(repeating: "b", count: 2900), "content-length: 165"]
                let text = "curl -i \\\n\t-X POST \\\n" + long.map { "\t-H \"\($0)\" \\\n" }.joined()
                    + "\t-d \"{\\\"amount\\\":1}\" \\\n\t\"https://api.test/transfer\"\n"
                let pb = NSPasteboard(name: NSPasteboard.Name("postix-ui-check"))
                pb.clearContents(); pb.setString(text, forType: .string)
                let f = w.field(placeholder: "Enter URL or paste curl")
                w.window.makeFirstResponder(f); spin(0.1)
                if let ed = f?.currentEditor() as? NSTextView { ed.selectAll(nil); _ = ed.readSelection(from: pb); spin(0.3) }
                let p = app.tab(empty.id)?.spec
                expect(p?.url == "https://api.test/transfer", "pasted multi-line curl URL: \(p?.url.prefix(80) ?? "nil")")
                expect(p?.headers.count == 16 && p?.headers.filter(\.enabled).count == 15, "pasted multi-line curl keeps 16 headers, content-length off: \(p?.headers.map(\.key) ?? [])")
                app.updateTab(empty.id) { $0.editor = .headers }
                w.snapshot(shot("01b-pasted-headers"))
                UserDefaults.standard.set(true, forKey: "showAutoHeaders"); spin()
                expect(app.tab(empty.id)?.spec.autoHeaders().map(\.name) == ["Host", "Content-Length", "User-Agent", "Accept-Encoding", "Connection"], "auto headers listed: \(app.tab(empty.id)?.spec.autoHeaders().map(\.name) ?? [])")
                w.snapshot(shot("01c-auto-headers"))
                UserDefaults.standard.removeObject(forKey: "showAutoHeaders"); spin()
                w.type(curl, into: w.field(placeholder: "Enter URL or paste curl"))
            }
            spin()
            expect(w.type(",\"b\":2", intoEditorContaining: "\"a\": 1"), "body editor found")
            expect(app.tab(empty.id)?.spec.body.raw.contains("\"b\":2") == true, "typing in body: \(app.tab(empty.id)?.spec.body.raw ?? "")")
            w.snapshot(shot("02-typed"))

            // Send
            app.send(empty.id)
            expect(app.runningTabs.contains(empty.id), "Send shows running")
            spin(3) { app.executions[empty.id] != nil }
            expect(app.executions[empty.id]?.response?.status == 200, "Send got 200: \(app.executions[empty.id]?.error ?? "")")
            expect(app.runningTabs.isEmpty && app.history.count == 1, "history has it")
            w.snapshot(shot("03-sent"))

            // ⌘S on an unsaved request asks where; then save into a folder
            expect(app.tab(empty.id)?.isUnsaved == true, "a free request shows * in its tab")
            app.save(empty.id)
            expect(app.saveAsTab == empty.id, "Save on a free request asks where")
            app.save(empty.id, as: "New Payment", collection: coll.id, folder: folder.id)
            app.saveAsTab = nil
            let saved = app.tab(empty.id)
            expect(saved?.source?.collectionId == coll.id && saved?.isDirty == false, "saved into the collection")
            expect(app.workspace.collections[0].path(to: saved!.source!.requestId)?.folders.map(\.name) == ["Payments"], "saved into the folder")
            expect(saved?.customName == "New Payment", "tab takes the name")
            expect(saved?.isUnsaved == false, "saved: no * in the tab")
            // Edit → dirty → ⌘S → clean, collection updated
            w.type("https://api.test/pay2", into: w.field(placeholder: "Enter URL or paste curl"))
            expect(app.tab(empty.id)?.isDirty == true && app.tab(empty.id)?.isUnsaved == true, "edit makes it dirty: * in the tab")
            app.save(empty.id)
            expect(app.tab(empty.id)?.isDirty == false && app.tab(empty.id)?.isUnsaved == false, "⌘S clears dirty and the *")
            if case .request(let r)? = app.workspace.collections[0].item(saved!.source!.requestId) {
                expect(r.spec.url == "https://api.test/pay2", "collection has the edit")
            } else { expect(false, "saved request exists") }
            w.snapshot(shot("04-saved"))
        }

        // 1c. Hover over a {{variable}}: found under the mouse in a field (resting and while editing), value read fresh
        do {
            let t = RequestTab()
            let app = AppModel(preview: ws, tabs: [t], transport: server)
            let w = Win(ContentView(), model: app)
            spin()
            let f = w.field(placeholder: "Enter URL or paste curl")
            w.type("{{base}}/users/{{nope}}", into: f)
            func names(_ f: NSTextField?) -> [String] {
                guard let f else { return [] }
                var seen: [String] = []
                for x in stride(from: 0.0, to: f.bounds.width, by: 2) {
                    let p = f.convert(NSPoint(x: x, y: f.bounds.midY), to: nil)
                    if let h = VariableHover.hit(in: w.window, at: p), seen.last != h.name { seen.append(h.name) }
                }
                return seen
            }
            expect(names(f) == ["base", "nope"], "hover finds variables while editing: \(names(f))")
            w.window.makeFirstResponder(nil); spin()
            expect(names(f) == ["base", "nope"], "hover finds variables in a resting field: \(names(f))")
            expect(VariableHover.provider?("base").value == "https://api.test" && VariableHover.provider?("base").scope == "Environment · Dev", "hover value from the environment")
            expect(VariableHover.provider?("token").secret == true && VariableHover.provider?("nope").value == nil, "secret and missing")
            app.updateEnvironment(env.id) { $0.values[0].value = "https://fresh.test" }
            expect(VariableHover.provider?("base").value == "https://fresh.test", "hover reads the value fresh")
            if let f, let h = VariableHover.hit(in: w.window, at: f.convert(NSPoint(x: 20, y: f.bounds.midY), to: nil)) {
                VariableHover.show(h, in: w.window)
                expect(VariableHover.shownCard != nil, "hover card shown")
                if let card = VariableHover.shownCard, let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
                    card.cacheDisplay(in: card.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot("01d-hover-card")))
                }
                VariableHover.hide()
                expect(VariableHover.shownCard == nil, "hover card hidden")
            } else { expect(false, "hover hit at the first variable") }
        }

        // 1d. Undefined {{variable}}: the card offers "Add variable…"; a selected value can be "Set as Variable…"
        do {
            SetAsVariableMenu.install()
            let keepAsk = AddVariable.ask
            defer { AddVariable.ask = keepAsk }
            for dark in [false, true] {
                let t = RequestTab()
                let app = AppModel(preview: ws, tabs: [t], transport: server)
                let w = Win(ContentView(), model: app, dark: dark)
                spin()
                let f = w.field(placeholder: "Enter URL or paste curl")
                w.type("{{base}}/pay?id={{nope}}&amount=100000", into: f)
                w.window.makeFirstResponder(nil); spin()
                var hitNope: VariableHover.Hit?
                if let f {
                    for x in stride(from: 0.0, to: f.bounds.width, by: 2) {
                        if let h = VariableHover.hit(in: w.window, at: f.convert(NSPoint(x: x, y: f.bounds.midY), to: nil)), h.name == "nope" { hitNope = h; break }
                    }
                }
                if let h = hitNope {
                    VariableHover.show(h, in: w.window)
                    expect(VariableHover.cardTakesClicks, "undefined variable: the card has Add variable… (\(dark ? "dark" : "light"))")
                    if let card = VariableHover.shownCard, let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
                        card.cacheDisplay(in: card.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot("01e-hover-add-\(dark ? "dark" : "light")")))
                    }
                    VariableHover.hide()
                } else { expect(false, "undefined variable found under the mouse") }
                if dark { continue }
                // a defined variable's card takes no clicks
                if let f, let h = VariableHover.hit(in: w.window, at: f.convert(NSPoint(x: 20, y: f.bounds.midY), to: nil)) {
                    VariableHover.show(h, in: w.window)
                    expect(!VariableHover.cardTakesClicks, "defined variable: the card is display only")
                    VariableHover.hide()
                }
                var asked: (String, String, [String])?
                AddVariable.ask = { title, name, value, targets in
                    asked = (name, value, targets.map(\.1))
                    return .init(name: name.isEmpty ? "nope" : name, value: value.isEmpty ? "42" : value, target: targets[0].0)
                }
                app.addUndefinedVariable("nope")
                expect(asked?.0 == "nope" && asked?.2.first == "Environment · Dev" && asked?.2.last == "Globals", "add variable: name given, targets listed: \(asked.map { "\($0.2)" } ?? "-")")
                expect(VariableHover.provider?("nope").value == "42" && VariableHover.provider?("nope").scope == "Environment · Dev", "add variable: saved in the environment")
                // Set as Variable…: select 100000 in the URL, right-click, save, the URL uses {{amount}}
                if let f {
                    w.window.makeFirstResponder(f); spin(0.3)
                    if let ed = f.currentEditor() as? NSTextView, (ed.string as NSString).range(of: "100000").location != NSNotFound {
                        let r = (ed.string as NSString).range(of: "100000")
                        ed.setSelectedRange(r)
                        let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: ed.convert(NSPoint(x: 10, y: 5), to: nil), modifierFlags: [], timestamp: 0,
                                                    windowNumber: w.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                        let menu = ev.flatMap { ed.menu(for: $0) }
                        expect(menu?.items.first?.title == "Set as Variable…", "right-click on a selection offers Set as Variable…")
                        ed.setSelectedRange(r)   // the synthetic right-click above moved the caret
                        app.setAsVariable(in: ed)
                        spin(0.2)
                        expect(asked?.0 == "amount" && asked?.1 == "100000", "set as variable: name from the query, value from the selection: \(asked.map { "\($0.0)=\($0.1)" } ?? "-")")
                        expect(ed.string.hasSuffix("amount={{amount}}") && VariableHover.provider?("amount").value == "100000", "set as variable: selection replaced by {{amount}}: \(ed.string)")
                        w.window.makeFirstResponder(nil); spin(0.2)
                        expect(app.tab(app.selectedId)?.spec.url.hasSuffix("amount={{amount}}") == true, "set as variable: the request's URL changed too")
                    } else { expect(false, "URL field editing: \((f.currentEditor() as? NSTextView)?.string ?? "no editor")") }
                }
            }
        }

        // 1e. OAuth 2.0, code snippets, XML, OpenAPI import
        do {
            final class Seen: @unchecked Sendable { var tokenBodies: [String] = [] }
            let seen = Seen()
            let idp = MockTransport { req in
                if req.url?.path == "/token" {
                    let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
                    seen.tokenBodies.append(body)
                    return HTTPResponse(status: 200, headers: [], body: Data(#"{"access_token":"ACCESS-123456","expires_in":3600,"refresh_token":"R"}"#.utf8), durationMs: 2)
                }
                return HTTPResponse(status: 200, headers: [Header("Content-Type", "application/xml")],
                                    body: Data(#"<?xml version="1.0"?><r><a>1</a><b x="2"/></r>"#.utf8), durationMs: 5)
            }
            var t = RequestTab()
            t.spec.url = "{{base}}/me"
            t.spec.auth.type = .oauth2; t.spec.auth.oauthGrant = .clientCredentials
            t.spec.auth.oauthTokenURL = "https://id.test/token"; t.spec.auth.oauthClientId = "postix"; t.spec.auth.oauthScope = "read"
            t.editor = .auth
            for dark in [false, true] {
                let app = AppModel(preview: ws, tabs: [t], transport: idp)
                let w = Win(ContentView(), model: app, dark: dark)
                spin()
                if !dark {
                    expect(app.oauthToken(t.spec.auth) == nil, "OAuth: no token at first")
                    var got: OAuthToken?
                    let task = Task { @MainActor in got = try? await app.getNewAccessToken(t.spec.auth) }
                    spin(1.0) { got != nil }
                    _ = task
                    expect(got?.accessToken == "ACCESS-123456" && app.oauthToken(t.spec.auth)?.accessToken == "ACCESS-123456"
                           && seen.tokenBodies.last?.contains("grant_type=client_credentials") == true, "OAuth: Get New Access Token (client credentials)")
                    spin(0.3)
                }
                w.snapshot(shot("33-oauth2-\(dark ? "dark" : "light")"))
                if !dark {
                    // Send uses the token; the XML answer is shown pretty
                    let sendBefore = fieldFrame(w.window.contentView!, value: "{{base}}/me")
                    app.send(app.selectedId)
                    spin(1.0) { app.executions[app.selectedId]?.response != nil }
                    spin(0.3)
                    // Found by hand: with a response the OAuth form was taller than its pane and pushed
                    // the whole request header up over the tab strip. The form scrolls now; nothing moves.
                    let sendAfter = fieldFrame(w.window.contentView!, value: "{{base}}/me")
                    expect(sendBefore != nil && sendBefore == sendAfter, "OAuth form scrolls instead of pushing the URL bar up: \(String(describing: sendBefore)) → \(String(describing: sendAfter))")
                    w.snapshot(shot("33b-oauth2-with-response"))
                    let ex = app.executions[app.selectedId]
                    expect(ex?.sent?.headers.contains(Header("Authorization", "Bearer ACCESS-123456")) == true, "OAuth: Send adds the token")
                    if let ex, let r = ex.response {
                        let e = BodyCache.get(ex.id, r.body)
                        expect(e.pretty == "<?xml version=\"1.0\"?>\n<r>\n  <a>1</a>\n  <b x=\"2\"/>\n</r>", "XML response shown pretty: \(e.pretty)")
                    }
                    app.clearOAuthToken(t.spec.auth)
                    expect(app.oauthToken(t.spec.auth) == nil, "OAuth: Clear forgets the token")
                }
            }
            // Authorization code: a real loopback listener; the "browser" follows the redirect itself
            for attempt in 1...5 {
                let keepOpen = OAuthBrowser.open
                defer { OAuthBrowser.open = keepOpen }
                let port = freeLocalPort()
                var a = t.spec.auth
                a.oauthGrant = .authorizationCode; a.oauthAuthURL = "https://id.test/authorize"; a.oauthCallbackURL = "http://127.0.0.1:\(port)/cb"
                var opened: URL?
                OAuthBrowser.open = { url in
                    opened = url
                    let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let state = q.first { $0.name == "state" }?.value ?? ""
                    let cb = URL(string: "http://127.0.0.1:\(port)/cb?code=CODE-9&state=\(state)")!
                    URLSession.shared.dataTask(with: cb).resume()
                }
                let app = AppModel(preview: ws, tabs: [t], transport: idp)
                var got: OAuthToken?; var failure: String?
                let task = Task { @MainActor in
                    do { got = try await app.getNewAccessToken(a) } catch { failure = error.localizedDescription }
                }
                spin(5) { got != nil || failure != nil }
                _ = task
                if got == nil, attempt < 5, failure?.contains("can't listen") == true { continue }   // taken in between: another port
                let body = seen.tokenBodies.last ?? ""
                expect(opened?.absoluteString.contains("code_challenge=") == true && got?.accessToken == "ACCESS-123456"
                       && body.contains("grant_type=authorization_code") && body.contains("code=CODE-9") && body.contains("code_verifier="),
                       "OAuth: authorization code with PKCE through the loopback redirect: \(failure ?? body)")
                break
            }
            // Generate Code…
            var c = RequestTab()
            c.spec.method = "POST"; c.spec.url = "{{base}}/pay"; c.spec.auth.type = .bearer; c.spec.auth.token = "{{token}}"
            c.spec.body.mode = .raw; c.spec.body.raw = "{\"amount\": 100}"
            for dark in [false, true] {
                let app = AppModel(preview: ws, tabs: [c], transport: idp)
                CodeSnippetSheet.languageForCheck = .javaOkHttp
                let sheet = CodeSnippetSheet(tab: c)
                let w = Win(sheet, model: app, size: NSSize(width: 780, height: 500), dark: dark)
                spin(0.4)
                w.snapshot(shot("34-code-\(dark ? "dark" : "light")"))
                if !dark {
                    let code = CodeSnippetSheet(tab: c).environmentObject(app)
                    _ = code
                    let generated = CodeGen.code(CodeRequest(c.spec, fill: { app.variableStore(for: c).replaceIn($0) }), .javaOkHttp)
                    expect(generated.contains("https://api.test/pay") && generated.contains(".method(\"POST\", body)"), "Generate Code: OkHttp with variables filled")
                }
            }
            CodeSnippetSheet.languageForCheck = nil
            // Import an OpenAPI file
            let app = AppModel(preview: ws, tabs: [RequestTab()], transport: idp)
            let before = app.workspace.collections.count
            let spec = "openapi: 3.0.0\ninfo:\n  title: Tiny API\nservers:\n  - url: https://tiny.test\npaths:\n  /ping:\n    get:\n      summary: Ping\n"
            let result = ImportExport.importText(Data(spec.utf8), into: app)
            expect(app.workspace.collections.count == before + 1 && app.workspace.collections.last?.name == "Tiny API"
                   && app.workspace.collections.last?.allRequests.first?.spec.url == "{{baseUrl}}/ping", "import: OpenAPI YAML becomes a collection: \(result)")
        }

        // 2. A request from a collection: variables, env/collection scripts, results back into the tables
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let w = Win(ContentView(), model: app)
            app.open(request: pay.id, in: coll.id)
            let id = app.selectedId
            expect(app.tabs.count == 1 && app.tab(id)?.source?.requestId == pay.id, "opening a request reuses the empty tab")
            app.open(request: pay.id, in: coll.id)
            expect(app.tabs.count == 1, "opening it again selects the same tab")
            // Environment pre-script gets a token before the request
            app.updateEnvironment(env.id) {
                $0.values.append(EnvVariable("auth", "pm.sendRequest('{{base}}/token', (e, r) => pm.environment.set('token', r.json().access_token));", type: .preScript))
            }
            app.send(id)
            spin(3) { app.executions[id] != nil }
            let ex = app.executions[id]
            expect(ex?.sent?.url == "https://api.test/pay", "{{base}} filled: \(ex?.sent?.url ?? ex?.error ?? "nil")")
            expect(ex?.sent?.headers.contains(Header("Authorization", "Bearer T-777")) == true, "env pre-script token used")
            expect(ex?.passed == 1, "post-script test passed")
            let dev = app.workspace.environments.first { $0.id == env.id }
            expect(dev?.values.first { $0.key == "last" }?.value == "paid", "pm.environment.set lands in the table")
            expect(dev?.values.first { $0.key == "token" }?.type == .secret, "secret stays secret")
            w.snapshot(shot("05-collection-request"))

            // Response sections
            for (i, t) in ResponseTab.allCases.enumerated() {
                let rw = Win(ResponseView(execution: ex, running: false, initialTab: t).padding(14).background(Palette.page),
                             model: app, size: NSSize(width: 1000, height: 380))
                rw.snapshot(shot("06-response-\(i)-\(t.rawValue.replacingOccurrences(of: " ", with: ""))"))
            }

            // Network error and 404
            app.updateTab(id) { $0.spec.url = "https://down.test/x" }
            app.send(id)
            spin(3) { app.executions[id]?.error != nil }
            expect(app.executions[id]?.error?.contains("connect") == true, "network error shown")
            w.snapshot(shot("07-network-error"))
            app.updateTab(id) { $0.spec.url = "https://api.test/missing" }
            app.send(id)
            spin(3) { app.executions[id]?.response?.status == 404 }
            expect(app.executions[id]?.failed == 1, "404 fails the status test")

            // Cancel a slow request; its late answer is ignored
            app.updateTab(id) { $0.spec.url = "https://api.test/slow" }
            app.send(id)
            spin(0.2)
            app.cancel(id)
            expect(app.executions[id]?.error == "Request cancelled" && app.runningTabs.isEmpty, "Cancel stops it")
            spin(2)
            expect(app.executions[id]?.error == "Request cancelled", "late answer ignored")

            // Broken JSON in the body shows the problem and Fix repairs it
            app.updateTab(id) { $0.spec.body.raw = "{\n  \"a\": 1\n  \"b\": 2,\n}"; $0.editor = .body }
            spin()
            w.snapshot(shot("08-body-error"))
            expect(JSONDoctor.check(app.tab(id)!.spec.body.raw) != nil, "broken JSON detected")
        }

        // 3. Sidebar buttons: new, rename, duplicate, move, delete; tabs follow
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let w = Win(ContentView(), model: app)
            let newId = app.newCollection()
            expect(app.renaming == newId && app.workspace.collections.count == 3, "New collection starts renaming")
            spin()
            expect(w.type("My APIs", into: w.field(value: "New Collection")), "rename field in the sidebar")
            w.window.makeFirstResponder(nil)
            spin()
            expect(app.workspace.collections.last?.name == "My APIs", "typing renames: \(app.workspace.collections.last?.name ?? "")")
            app.renaming = nil
            app.newFolder(in: newId, folder: nil)
            let fid = app.workspace.collections.last!.items.first!.id
            app.newRequest(in: newId, folder: fid)
            let rid = app.tab(app.selectedId)!.source!.requestId
            expect(app.workspace.collections.last?.path(to: rid)?.folders.first?.id == fid, "new request inside the folder, opened in a tab")
            app.rename(rid, to: "Ping")
            expect(app.tab(app.selectedId)?.customName == "Ping" && app.tab(app.selectedId)?.isDirty == false, "tab follows rename")
            app.duplicateItem(rid)
            expect(app.workspace.collections.last?.allRequests.map(\.name) == ["Ping", "Ping Copy"], "duplicate")
            app.moveItem(rid, toCollection: coll.id, folder: nil, at: 0)
            expect(app.workspace.collections[0].items.first?.id == rid && app.tab(app.selectedId)?.source?.collectionId == coll.id,
                   "move to another collection, tab follows")
            app.deleteItem(rid)
            expect(app.tab(app.selectedId)?.source == nil && app.tab(app.selectedId)?.customName == "Ping", "deleted request: tab keeps content, unsaved")
            app.open(.collection(newId))
            spin()
            w.snapshot(shot("09-collection-settings"))
            app.deleteItem(newId)
            expect(!app.tabs.contains { $0.kind == .collection(newId) }, "deleted collection closes its tab")
            // Search filters the tree
            app.sidebar = .collections
            spin()
            w.type("token", into: w.field(placeholder: "Search"))
            w.snapshot(shot("10-search"))
            w.type("", into: w.field(placeholder: "Search"))
            app.open(.folder(folder.id))
            spin()
            w.snapshot(shot("11-folder-scripts"))
        }

        // 4. Environments: table typing, types, script editor, globals, activate, delete
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            app.sidebar = .environments
            app.open(.environment(env.id))
            let w = Win(ContentView(), model: app)
            expect(w.type("https://stage.test", into: w.field(value: "https://api.test")), "env value field")
            expect(app.workspace.environments[0].values[0].value == "https://stage.test", "typing a value")
            expect(w.type("host", into: w.field(value: "base")), "env key field")
            expect(app.workspace.environments[0].values[0].key == "host", "typing a key")
            app.updateEnvironment(env.id) { $0.values.append(EnvVariable("Log", "console.log('pre');", type: .preScript)) }
            spin()
            w.snapshot(shot("12-environment"))
            let newEnv = app.newEnvironment()
            expect(app.tab(app.selectedId)?.kind == .environment(newEnv), "New environment opens it")
            app.updateEnvironment(newEnv) { $0.values = [EnvVariable("a", "1")] }
            app.workspace.activeEnvironmentId = newEnv
            app.duplicateEnvironment(newEnv)
            expect(app.workspace.environments.count == 3, "duplicate environment")
            app.deleteEnvironment(newEnv)
            expect(app.workspace.activeEnvironmentId == nil && !app.tabs.contains { $0.kind == .environment(newEnv) }, "delete clears active and tab")
            app.open(.globals)
            spin()
            w.snapshot(shot("13-globals-empty"))
            app.workspace.globals = [EnvVariable("g", "1")]
            spin()
            w.snapshot(shot("14-globals"))
        }

        // 5. Import: collection, environment, globals, curl, garbage, twice
        do {
            let app = AppModel(preview: Workspace(), tabs: [], transport: server)
            let (_, c, _, _, e) = sample()
            let collJSON = try! c.postmanJSON(), envJSON = try! e.postmanJSON()
            expect((try? ImportExport.importText(collJSON, into: app).get()) != nil && app.workspace.collections.count == 1, "import collection")
            _ = ImportExport.importText(collJSON, into: app)
            expect(app.workspace.collections.count == 2 && app.workspace.collections[0].id != app.workspace.collections[1].id, "same collection twice → two")
            expect((try? ImportExport.importText(envJSON, into: app).get()) != nil && app.workspace.environments.count == 1, "import environment")
            let globals = #"{"name":"Globals","values":[{"key":"g1","value":"x","enabled":true}],"_postman_variable_scope": "globals"}"#
            _ = ImportExport.importText(Data(globals.utf8), into: app)
            expect(app.workspace.globals.map(\.key) == ["g1"], "import globals")
            _ = ImportExport.importText(Data("curl https://api.test/x -H 'A: 1'".utf8), into: app)
            expect(app.tab(app.selectedId)?.spec.url == "https://api.test/x", "import curl opens a tab")
            if case .failure = ImportExport.importText(Data("hello".utf8), into: app) {} else { expect(false, "garbage refused") }
            let sheet = Win(ImportSheet(), model: app, size: NSSize(width: 560, height: 520))
            sheet.snapshot(shot("15-import-sheet"))
            let save = Win(SaveAsSheet(tabId: app.selectedId), model: app, size: NSSize(width: 460, height: 420))
            save.snapshot(shot("16-save-as-sheet"))
        }

        // 6. Collection Runner
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            app.open(.runner(coll.id))
            let w = Win(ContentView(), model: app)
            let state = app.runnerState(for: app.selectedId)
            state.iterations = 2
            let plan = RunPlan(collection: coll, iterations: 2, environment: env)
            state.start(plan, transport: server) { app.apply($0) }
            spin(5) { !state.running }
            expect(state.results.count == 4 && state.summary?.total == 4, "runner: 2 × 2 requests: \(state.results.count)")
            expect(state.summary?.passed == 2 && state.summary?.failed == 0, "runner tests: \(String(describing: state.summary))")
            expect(app.workspace.environments[0].values.first { $0.key == "token" }?.value == "T-777", "runner env changes applied")
            state.selected = state.results.last?.id
            spin()
            w.snapshot(shot("17-runner"))
        }

        // 7. Tabs: add, duplicate, groups, close
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let first = app.selectedId
            app.addTab()
            app.addTab()
            expect(app.tabs.count == 3, "add tabs")
            let g = app.newGroup(with: first)
            app.move(app.tabs[2].id, into: g)
            expect(app.tabs.filter { $0.groupId == g }.count == 2, "group of two")
            app.toggleCollapsed(g)
            expect(app.isHidden(app.tabs[0]) && !app.tabs.contains { $0.id == app.selectedId && app.isHidden($0) }, "collapsed group: selection moves out")
            app.toggleCollapsed(g)
            app.duplicate(first)
            expect(app.tabs.count == 4, "duplicate tab")
            app.ungroup(g)
            expect(app.groups.isEmpty, "ungroup")
            app.requestClose(app.tabs[0].id)   // empty tab: closes without asking
            expect(app.tabs.count == 3, "close an empty tab")
            app.closeOthers(app.tabs[0].id)
            expect(app.tabs.count == 1, "close others")
            app.closeTab(app.tabs[0].id)
            expect(app.tabs.count == 1, "closing the last tab leaves an empty one")
        }

        // 8. Dark mode of the main screens
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            app.open(request: pay.id, in: coll.id)
            var ex = Execution()
            ex.sent = .init(method: "POST", url: "https://api.test/pay", headers: [], body: nil)
            ex.response = HTTPResponse(status: 201, headers: [Header("Content-Type", "application/json")], body: Data(#"{"ok":true,"id":42}"#.utf8), durationMs: 950)
            app.executions[app.selectedId] = ex
            Win(ContentView(), model: app, dark: true).snapshot(shot("18-dark-request"))
            app.open(.environment(env.id))
            app.sidebar = .environments
            Win(ContentView(), model: app, dark: true).snapshot(shot("19-dark-environment"))
        }

        // 8b. Response time: the longer, the redder (smooth, so 300 and 400 ms differ), both themes
        do {
            for dark in [false, true] {
                let ms: [Double] = [50, 100, 200, 300, 400, 600, 900, 1200, 2000, 2500, 8000]
                let warmth = ms.map { m -> CGFloat in let c = Brand.durationRGB(m, dark: dark); return c.0 - c.1 }
                expect(zip(warmth, warmth.dropFirst()).allSatisfy { $0.0 <= $0.1 + 0.001 }, "duration colour gets redder with time (\(dark ? "dark" : "light"))")
                let a = Brand.durationRGB(300, dark: dark), b = Brand.durationRGB(400, dark: dark)
                expect(abs(a.0 - b.0) + abs(a.1 - b.1) > 0.05, "300 ms and 400 ms have visibly different colours")
            }
            expect(Brand.durationText(312) == "312 ms" && Brand.durationText(12_400) == "12.4 s", "duration text")
            let app = AppModel(preview: ws, tabs: [], transport: server)
            app.open(request: pay.id, in: coll.id)
            for (i, ms) in [120.0, 350, 420, 800, 1600, 4000].enumerated() {
                var ex = Execution()
                ex.date = Date(timeIntervalSince1970: 1_800_000_000)
                ex.sent = .init(method: "POST", url: "https://api.test/pay", headers: [], body: nil)
                ex.response = HTTPResponse(status: 200, headers: [], body: Data("{}".utf8), durationMs: ms)
                app.executions[app.selectedId] = ex
                Win(ContentView(), model: app, dark: i % 2 == 1).snapshot(shot("18b-time-\(Int(ms))"))
            }
        }

        // 8d. Lock: nothing of the workspace is drawn while locked; password files import after the password
        do {
            for dark in [false, true] {
                let app = AppModel(preview: ws, tabs: [], transport: server)
                app.open(request: pay.id, in: coll.id)
                app.lock()
                let w = Win(ContentView(), model: app, dark: dark)
                w.snapshot(shot("31-locked-\(dark ? "dark" : "light")"))
                expect(app.locked && w.all(NSTextField.self).allSatisfy { !$0.stringValue.contains("pay") && !$0.stringValue.contains("Bank") },
                       "locked: no request, collection or URL in the window (\(dark ? "dark" : "light"))")
                app.unlock()
                spin(0.3)
                expect(!app.locked && w.all(NSTextField.self).contains { $0.stringValue.contains("{{base}}/pay") }, "unlocked: the request is back")
            }
            let keepAsk = ImportExport.askPassword
            defer { ImportExport.askPassword = keepAsk }
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let json = (try? RequestCollection(name: "Locked Coll", items: [.request(pay)]).postmanJSON()) ?? Data()
            let locked = (try? PasswordFile.lock(json, password: "long enough 1", iterations: 20_000)) ?? ""
            expect(ImportExport.lockedFileName("Bank.postman_collection.json") == "Bank.postman_collection.postix", "locked export file name")
            ImportExport.askPassword = { _, _, _ in "wrong password!" }
            if case .failure(let e) = ImportExport.importText(Data(locked.utf8), into: app) {
                expect(e.localizedDescription.contains("Wrong password"), "locked import: wrong password message")
            } else { expect(false, "locked import: wrong password refused") }
            ImportExport.askPassword = { _, _, _ in nil }
            if case .success = ImportExport.importText(Data(locked.utf8), into: app) { expect(false, "locked import: cancelled") }
            ImportExport.askPassword = { _, _, _ in "long enough 1" }
            let before = app.workspace.collections.count
            let r = ImportExport.importText(Data(locked.utf8), into: app)
            expect((try? r.get()) != nil && app.workspace.collections.count == before + 1 && app.workspace.collections.last?.name == "Locked Coll",
                   "locked import: opens with the password")
        }

        // 8f. Line numbers: the empty line after a final newline gets its number too
        do {
            var body = "{\n  \"amount\": 100000\n}\n"
            let binding = Binding(get: { body }, set: { body = $0 })
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let w = Win(CodeEditor(text: binding, editable: true, language: .json, lineNumbers: true), model: app, size: NSSize(width: 500, height: 300))
            func numbers() -> [Int] {
                guard let g = w.all(FoldGutter.self).first else { return [] }
                g.display()
                return g.drawnNumbers
            }
            expect(numbers() == [1, 2, 3, 4], "line numbers: the empty last line is numbered: \(numbers())")
            if let tv = w.all(NSTextView.self).first {
                w.window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                tv.insertNewline(nil)
                spin(0.2)
                expect(numbers() == [1, 2, 3, 4, 5], "line numbers: Return adds the next number at once: \(numbers())")
            } else { expect(false, "line numbers: editor found") }
            var empty = ""
            let w2 = Win(CodeEditor(text: Binding(get: { empty }, set: { empty = $0 }), editable: true, language: .json, lineNumbers: true), model: app, size: NSSize(width: 500, height: 200))
            if let g = w2.all(FoldGutter.self).first { g.display(); expect(g.drawnNumbers == [1], "line numbers: an empty editor shows 1: \(g.drawnNumbers)") }
        }

        // 8e. Settings → Features: everything off by default; the switches change the menus and the lock
        do {
            let d = UserDefaults.standard
            let keys = [Features.encryptFilesKey, Features.passwordExportKey, Features.appLockKey, AppLock.key]
            let saved = keys.map { d.object(forKey: $0) }
            defer { for (k, v) in zip(keys, saved) { d.set(v, forKey: k) } }
            for k in keys { d.removeObject(forKey: k) }
            expect(!Features.encryptFiles && !Features.passwordExport && !Features.appLock, "features: all off by default")
            for dark in [false, true] {
                let app = AppModel(preview: ws, tabs: [], transport: server)
                let w = Win(FeaturesView().background(Palette.page), model: app, size: NSSize(width: 540, height: 640), dark: dark)
                w.snapshot(shot("32-features-\(dark ? "dark" : "light")"))
                let sw = w.all(NSSwitch.self)
                expect(sw.count >= 3 && sw.prefix(3).allSatisfy { $0.state == .off }, "features: the three security switches, all off (\(dark ? "dark" : "light"))")
            }
            d.set(true, forKey: AppLock.key)
            expect(!AppLock.enabled, "features: the lock stays off while its feature is off")
            d.set(true, forKey: Features.appLockKey)
            expect(AppLock.enabled, "features: the lock works once its feature is on")
            let app = AppModel(preview: ws, tabs: [], transport: server)
            app.setEncryptFiles(true)
            expect(Features.encryptFiles, "features: encryption switch stored")
        }

        // 8c. "Report a bug": the corner button pulses with a hint until it's seen; a click opens the report
        do {
            let defaults = UserDefaults.standard
            let saved = defaults.object(forKey: BugButton.hintKey)
            defer { if let saved { defaults.set(saved, forKey: BugButton.hintKey) } else { defaults.removeObject(forKey: BugButton.hintKey) } }
            defaults.removeObject(forKey: BugButton.hintKey)
            for dark in [false, true] {
                let app = AppModel(preview: ws, tabs: [], transport: server)
                app.open(request: pay.id, in: coll.id)
                Win(ContentView(), model: app, dark: dark).snapshot(shot("30-bug-hint-\(dark ? "dark" : "light")"))
            }
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let w = Win(ContentView(), model: app)
            // The 1280×820 view sits centred in the host, which also covers the title bar
            let hb = w.host.bounds
            let inset = NSPoint(x: (hb.width - 1280) / 2, y: (hb.height - 820) / 2)
            w.click(at: NSPoint(x: inset.x + 1280 - 14 - 15, y: inset.y + 820 - 12 - 15))
            spin(0.5) { app.bugReportOpen }
            expect(app.bugReportOpen, "clicking the bug button opens the report")
            expect(defaults.bool(forKey: BugButton.hintKey), "the first-launch hint is gone after the first click")
            app.bugReportOpen = false
            w.window.orderOut(nil)
            Win(ContentView(), model: app).snapshot(shot("30-bug-quiet"))
            for dark in [false, true] {
                Win(BugReportSheet().background(Palette.page), model: app, size: NSSize(width: 480, height: 600), dark: dark)
                    .snapshot(shot("30-bug-sheet-\(dark ? "dark" : "light")"))
            }
        }

        // 9. Real mouse clicks in the top bar (where the title bar used to be): the eye opens the environment
        do {
            let app = AppModel(preview: ws, tabs: [], transport: server)
            let w = Win(ContentView(), model: app)
            let before = app.tabs.count
            // The click itself works: the Envs icon in the rail (well below the top bar).
            w.click(at: NSPoint(x: 34, y: 113))
            expect(app.sidebar == .environments, "a click on the rail's Envs icon switches the sidebar")
            // The eye sits at the right end of the tab strip row: it opens the quick look.
            w.click(at: NSPoint(x: w.host.bounds.width - 24, y: titleBarHeight + 24))
            expect(app.quickLookShown, "eye button opens the quick look (tabs \(before) → \(app.tabs.count))")
            w.snapshot((dir as NSString).appendingPathComponent("20-quick-look.png"))
            app.quickLookShown = false
            let ql = Win(QuickLook().background(Palette.page), model: app, size: NSSize(width: 420, height: 300))
            ql.snapshot((dir as NSString).appendingPathComponent("21-quick-look-content.png"))
        }

        // 10. Flows: steps from a collection, real clicks on Next step, a value picked in the response, carried to step 2
        do {
            var ws2 = ws
            ws2.collections[0].update(ws2.collections[0].allRequests.first { $0.name == "Token" }!.id) { item in
                if case .request(var r) = item { r.scripts = Scripts(); item = .request(r) }   // no script: the value comes from a click
            }
            let app = AppModel(preview: ws2, tabs: [], transport: server)
            let token = ws2.collections[0].allRequests.first { $0.name == "Token" }!
            let fid = app.newFlow(name: "Pay with token")
            app.renaming = nil
            app.addStep(fromRequest: token.id, to: fid)
            app.addStep(fromRequest: pay.id, to: fid)
            let session = app.flowSession(fid)
            let w = Win(ContentView(), model: app)
            expect(app.tab(app.selectedId)?.kind == .flow(fid) && app.workspace.flows.first?.steps.count == 2, "flow with two steps opened")
            expect(app.workspace.flows[0].steps[0].source?.path == "Bank / Payments / Token", "step remembers its source")
            w.snapshot(shot("22-flow-empty"))

            // Real click on "Next step" (header, right end)
            w.click(at: NSPoint(x: w.host.bounds.width - 16 - 55, y: titleBarHeight + 43 + 29))
            spin(3) { session.results.count == 1 && !session.running }
            if session.results.isEmpty { expect(false, "Next step button click"); session.next(); spin(3) { session.results.count == 1 } }
            let first = session.results[token.id] ?? session.results.values.first
            expect(first?.execution.response?.status == 200, "step 1 sent")
            spin(0.5)

            // Click the token value in the response: the response editor's selection lands on it
            let views = w.all(NSTextView.self).filter { !$0.isEditable && $0.string.contains("T-777") }
            if let tv = views.first {
                let r = (tv.string as NSString).range(of: "T-777")
                w.window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: r.location + 1, length: 0))
                spin(0.4)
                expect(w.type("token", into: w.field(value: "access_token")), "pick bar with the suggested name")
                if let f = w.field(value: "token"), let ed = f.currentEditor() as? NSTextView { ed.insertNewline(nil) }
                spin(0.4)
            } else { expect(false, "response with the token shown") }
            let steps = app.workspace.flows[0].steps
            expect(steps[0].extracts.first?.variable == "token" && steps[0].extracts.first?.source == .body("access_token"),
                   "extract saved: \(steps[0].extracts)")
            expect(session.values["token"] == "T-777", "value usable at once")
            w.snapshot(shot("23-flow-picked"))

            session.next()
            spin(3) { session.results.count == 2 && !session.running }
            let second = session.results[steps[1].id]
            expect(second?.execution.sent?.headers.contains(Header("Authorization", "Bearer T-777")) == true,
                   "step 2 got the picked token: \(second?.execution.sent?.headers.map(\.value) ?? [])")
            expect(session.nextStepId == nil, "flow finished")
            w.snapshot(shot("24-flow-done"))
            expect(cutRows(w).isEmpty, "flow: response sections not cut off: \(cutRows(w))")

            // Reset + Run all, then a failing step stops it
            session.reset()
            session.runAll()
            spin(4) { !session.running && session.results.count == 2 }
            expect(session.results.count == 2 && session.results.values.allSatisfy { $0.problem == nil }, "run all")
            app.updateFlow(fid) { f in f.steps.insert(FlowStep(name: "Missing", spec: (try? RequestSpec(curl: "curl https://api.test/missing")) ?? RequestSpec()), at: 1) }
            session.reset()
            session.runAll()
            spin(4) { !session.running }
            expect(session.results.count == 2 && session.results.values.contains { $0.problem?.contains("404") == true }, "404 stops run all")
            Win(ContentView(), model: app, dark: true).snapshot(shot("25-flow-dark"))
            app.deleteFlow(fid)
            expect(app.workspace.flows.isEmpty && !app.tabs.contains { $0.kind == .flow(fid) }, "delete flow closes its tab")
        }

        visualizerChecks(shot: shot)
        searchCompareChecks(shot: shot)
        examplesChecks(shot: shot)
        authChecks(shot: shot)
        runnerDataChecks(shot: shot)
        grpcChecks(shot: shot)
        featureFlagChecks(shot: shot)
        networkModeChecks(shot: shot)
        docsChecks(shot: shot)
        networkChecks(shot: shot)

        // 12. Stress: lots of tabs and data. Nothing slides out of place, nothing takes long to draw.
        tables(shot: shot)
        stress(ws: ws, shot: shot)

        // 11. The log got the important events
        Log.file?.flush()
        let logText = (try? String(contentsOf: logDir.appendingPathComponent("postix.log"), encoding: .utf8)) ?? ""
        expect(logText.contains("[INFO] [http] POST https://api.test/pay → 200"), "log: sent request with status")
        expect(logText.contains("[ERROR] [http] POST https://down.test/x failed"), "log: network error")
        expect(logText.contains("[INFO] [http] Cancelled"), "log: cancel")
        expect(logText.contains("[ERROR] [import] Import failed"), "log: failed import")
        expect(logText.contains("[INFO] [runner] Run finished: 4 requests"), "log: runner summary")
        expect(logText.contains("[INFO] [collections] Saved"), "log: save")
        expect(!logText.contains("T-777") && !logText.contains("\"sum\""), "log: no tokens or bodies")
        expect(!logText.contains("console.log") && !logText.contains("[console] ") || logText.components(separatedBy: "[console] ").dropFirst().allSatisfy { $0.contains("console line") }, "log: console text not written")
        expect(!logText.contains("users?page=2"), "log: query values hidden")
        let perm = ((try? FileManager.default.attributesOfItem(atPath: logDir.appendingPathComponent("postix.log").path))?[.posixPermissions] as? NSNumber)?.intValue
        expect(perm == 0o600, "log file is private: \(String(perm ?? -1, radix: 8))")

        // Popovers, hover cards and menus that macOS put on a real screen: there, but never visible.
        expect(NSApp.windows.allSatisfy { !$0.isVisible || $0.alphaValue == 0 }, "no window of the check can be seen")
        if !QuietWindows.caught.isEmpty { print("  hidden on a real screen: \(QuietWindows.caught.sorted().joined(separator: ", "))") }
        print("ui-check: \(passed) passed, \(failures) failed")
        return failures == 0 ? 0 : 1
    }

    // MARK: Stress

    static func timed(_ what: String, limit: Double, _ f: () -> Void) {
        let t = Date(); f()
        let ms = Date().timeIntervalSince(t) * 1000
        print(String(format: "  %@: %.0f ms", what, ms))
        expect(ms < limit, "\(what) under \(Int(limit)) ms: \(Int(ms)) ms")
    }

    static func stress(ws base: Workspace, shot: (String) -> String) {
        var ws = base
        // 30 collections; the first has 400 requests in 20 folders, with long names
        func req(_ i: Int) -> SavedRequest {
            SavedRequest(name: "Request \(i) with a really long descriptive name for the sidebar", spec: (try? RequestSpec(curl: "curl -X POST 'https://api.test/v1/items/\(i)?expand=all' -H 'A: \(i)' --data-raw '{\"n\":\(i)}'")) ?? RequestSpec())
        }
        let folders = (0..<20).map { f in CollectionItem.folder(Folder(name: "Folder \(f)", items: (0..<20).map { .request(req(f * 20 + $0)) })) }
        ws.collections = [RequestCollection(name: "Huge Collection", items: folders)] + (1..<30).map { RequestCollection(name: "Collection \($0)", items: [.request(req($0))]) }
        var env = RequestEnvironment(name: "Big Env", values: (0..<500).map { EnvVariable("var_\($0)", String(repeating: "v\($0)-", count: 20)) })
        env.values[3].type = .secret
        ws.environments.append(env)
        ws.activeEnvironmentId = env.id
        ws.globals = (0..<200).map { EnvVariable("g_\($0)", "\($0)") }
        let history = (0..<2000).map { i -> HistoryItem in
            var ex = Execution(); ex.date = Date().addingTimeInterval(Double(-i * 600))
            ex.response = HTTPResponse(status: i % 7 == 0 ? 500 : 200, headers: [], body: Data("{\"i\":\(i)}".utf8), durationMs: 20)
            return HistoryItem(name: "GET item \(i)", spec: req(i).spec, scripts: Scripts(), execution: ex)
        }
        // 120 tabs with long names, some unsaved, three groups
        var tabs: [RequestTab] = (0..<120).map { i in
            var t = RequestTab(); t.spec = req(i).spec; t.customName = "Tab number \(i) with a long long name"
            if i % 5 == 0 { t.spec.url += "&dirty" }
            return t
        }
        let groups = [TabGroup(name: "Payments"), TabGroup(name: "Auth"), TabGroup(name: "Very long group name here")]
        for i in 0..<10 { tabs[i].groupId = groups[0].id }
        for i in 40..<45 { tabs[i].groupId = groups[1].id }
        for i in 100..<104 { tabs[i].groupId = groups[2].id }

        let app = AppModel(preview: ws, tabs: tabs, selected: tabs[60].id, history: history, transport: server)
        app.groups = groups
        var w: Win!
        timed("open a window with 120 tabs", limit: 3000) { w = Win(ContentView(), model: app, settle: 0) }
        spin(0.5)

        func checkStrip(_ what: String) {
            spin(0.5)
            let frames = TabStrip.lastFrames, width = TabStrip.lastWidth
            guard let plus = frames[TabStrip.plusId] else { expect(false, "\(what): + button laid out"); return }
            expect(plus.minX >= 0 && plus.maxX <= width + 0.5, "\(what): + inside the strip (x \(Int(plus.minX))–\(Int(plus.maxX)) of \(Int(width)))")
            if let sel = frames[app.selectedId] {
                expect(sel.minX >= -0.5 && sel.maxX <= plus.minX + 0.5, "\(what): selected tab fully visible (\(Int(sel.minX))–\(Int(sel.maxX)))")
            } else { expect(false, "\(what): selected tab laid out (\(frames.count) frames, selected index \(app.tabs.firstIndex { $0.id == app.selectedId } ?? -1))") }
        }
        w.snapshot(shot("30-stress-120-tabs"))
        checkStrip("120 tabs")

        // Frames of all on-screen tabs arrive (drag-to-reorder needs them)
        spin(1.0)
        print("  frames after 1 s: \(TabStrip.lastFrames.count)")
        // Hovering any tab must not move anything (frames before == after)
        let before = TabStrip.lastFrames
        var moved: [String] = []
        for id in [tabs[59].id, tabs[60].id, tabs[61].id, tabs[100].id] {
            TabStrip.forcedHover = id
            app.objectWillChange.send()
            spin(0.3)
            let after = TabStrip.lastFrames
            for (k, v) in before where after[k].map({ abs($0.minX - v.minX) > 0.5 || abs($0.width - v.width) > 0.5 }) ?? false {
                moved.append(k == TabStrip.plusId ? "+" : (app.tab(k)?.name ?? "label"))
            }
        }
        TabStrip.forcedHover = nil
        app.objectWillChange.send()
        expect(moved.isEmpty, "hover moves nothing in the strip: \(Set(moved).prefix(5))")

        // Selecting the first and last tabs keeps them visible
        timed("switch to the first tab", limit: 800) { app.select(tabs[0].id); w.host.layoutSubtreeIfNeeded() }
        checkStrip("first tab selected")
        timed("switch to the last tab", limit: 800) { app.select(tabs[119].id); w.host.layoutSubtreeIfNeeded() }
        checkStrip("last tab selected")
        w.snapshot(shot("31-stress-last-tab"))
        timed("add a tab (⌘T) at 120 tabs", limit: 800) { app.addTab(); w.host.layoutSubtreeIfNeeded() }
        checkStrip("new tab")

        // Narrow window
        let narrow = Win(ContentView(), model: app, size: NSSize(width: 980, height: 620))
        narrow.snapshot(shot("32-stress-narrow"))
        checkStrip("narrow window")

        // Few tabs: + sits right after the last tab
        let few = AppModel(preview: ws, tabs: Array(tabs.prefix(3)), selected: tabs[1].id, transport: server)
        let wf = Win(ContentView(), model: few)
        spin(0.3)
        if let plus = TabStrip.lastFrames[TabStrip.plusId], let last = TabStrip.lastFrames[tabs[2].id] {
            // The + sign itself sits about 10 pt after the tab's edge (it was 20 and looked detached).
            let gap = plus.midX - 6.5 - last.maxX
            expect(gap >= 5 && gap <= 12, "few tabs: + right after the last tab (sign \(Int(gap)) pt from the tab)")
        } else { expect(false, "few tabs laid out") }
        wf.snapshot(shot("33-stress-few-tabs"))

        // Big data screens
        app.select(tabs[60].id)
        app.updateTab(tabs[60].id) { $0.spec.url = "https://api.test/big?" + (0..<400).map { "param\($0)=value\($0)" }.joined(separator: "&") }
        timed("a 5000-character URL with 400 params", limit: 1500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        app.updateTab(tabs[60].id) { $0.editor = .params }
        timed("params table with 400 rows", limit: 1500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        w.snapshot(shot("34-stress-params"))
        app.updateTab(tabs[60].id) { $0.spec.url = "https://api.test/big" }
        app.send(tabs[60].id)
        spin(5) { app.executions[tabs[60].id] != nil }
        timed("draw a 5 MB JSON response", limit: 2500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        timed("redraw after a keystroke with that response open", limit: 300) {
            app.updateTab(tabs[60].id) { $0.spec.url += "x" }; w.host.layoutSubtreeIfNeeded()
        }
        w.snapshot(shot("35-stress-big-response"))

        app.sidebar = .collections
        timed("sidebar with 30 collections / 400 requests", limit: 1500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        w.snapshot(shot("36-stress-sidebar"))
        app.sidebar = .history
        timed("history with 2000 items", limit: 1500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        w.snapshot(shot("37-stress-history"))
        app.open(.environment(env.id))
        timed("environment with 500 variables", limit: 1500) { w.host.layoutSubtreeIfNeeded(); spin(0.1) }
        w.snapshot(shot("38-stress-environment"))
        app.sidebar = .environments
        _ = w.field(placeholder: "x")
    }
}

/// The window frame of the first text field showing `value` (SwiftUI's TextField is an NSTextField underneath).
@MainActor func fieldFrame(_ v: NSView, value: String) -> NSRect? {
    if let f = v as? NSTextField, f.stringValue == value { return f.convert(f.bounds, to: nil) }
    for c in v.subviews { if let r = fieldFrame(c, value: value) { return r } }
    return nil
}

/// A port the system says is free right now; a guessed number may be taken.
func freeLocalPort() -> Int {
    let s = socket(AF_INET, SOCK_STREAM, 0); defer { close(s) }
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(s, $0, len); _ = getsockname(s, $0, &len) } }
    return Int(UInt16(bigEndian: a.sin_port))
}

/// Rows of buttons (low scroll views) whose content is wider than their place: something is cut off at the edge.
@MainActor func cutRows(_ w: UICheck.Win) -> [String] {
    w.all(NSScrollView.self).compactMap { s in
        guard s.frame.height < 40, s.frame.height > 0, let d = s.documentView, d.frame.width > s.contentView.bounds.width + 1 else { return nil }
        return "\(Int(d.frame.width)) in \(Int(s.contentView.bounds.width))"
    }
}

/// A ui-check window that stays where it's put (off screen) instead of being moved onto a display.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
