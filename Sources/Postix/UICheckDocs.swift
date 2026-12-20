import AppKit
import PostixCore
import SwiftUI
import WebKit

extension UICheck {
    /// Collection documentation: the Docs tab of a saved request (Write / Preview), the description in collection
    /// settings, and the exported page itself in a web view — tree, search, examples, no secrets; light and dark.
    static func docsChecks(shot: (String) -> String) {
        // Windows left by earlier sections are done with. Emptied, they stop redrawing: one of them keeps a big
        // line-numbered editor busy, which otherwise slows every run-loop turn here to a crawl.
        for w in NSApplication.shared.windows { w.orderOut(nil); w.contentView = nil }
        var login = (try? RequestSpec(curl: #"curl -X POST 'https://pay.test/v1/login?client=ios' -H 'Content-Type: application/json' -H 'X-Api-Key: DOCSLIVEKEY' -d '{"username":"ann","password":"DOCSPASS"}'"#)) ?? RequestSpec()
        login.url = "{{baseUrl}}/v1/login?client=ios"
        login.auth.type = .bearer; login.auth.token = "DOCSBEARER"
        var r1 = SavedRequest(name: "Log in", spec: login)
        r1.description = "Signs the user in.\n\n| Field | Type | Notes |\n|---|---|---|\n| `username` | string | email or phone |\n| `password` | string | at least 8 characters |\n\nReturns a **session token** for the other calls."
        var ex = ResponseExample(name: "200 OK", request: .init(method: "POST", url: "{{baseUrl}}/v1/login?client=ios", headers: [Header("Content-Type", "application/json")],
                                                              body: #"{"username":"ann","password":"DOCSPASS"}"#),
                                 status: 200, headers: [Header("Content-Type", "application/json"), Header("Set-Cookie", "sid=DOCSCOOKIE")],
                                 body: Data(#"{"user":{"id":7,"name":"Ann"},"token":"DOCSRESPTOKEN","expiresIn":3600}"#.utf8))
        ex.durationMs = 84
        r1.examples = [ex, ResponseExample(name: "401 Wrong password", request: .init(method: "POST", url: "{{baseUrl}}/v1/login"), status: 401,
                                           headers: [Header("Content-Type", "application/json")], body: Data(#"{"error":"invalid_credentials"}"#.utf8))]
        var orders = RequestSpec(); orders.url = "{{baseUrl}}/v1/orders/:orderId?expand=items"
        var r2 = SavedRequest(name: "Order details", spec: orders)
        r2.description = "One order with its items."
        var create = RequestSpec(); create.method = "POST"; create.url = "{{baseUrl}}/v1/orders"
        create.body.mode = .raw; create.body.language = .json; create.body.raw = #"{"items":[{"sku":"A-1","qty":2}],"currency":"UZS"}"#
        let r3 = SavedRequest(name: "Create order", spec: create)
        var del = RequestSpec(); del.method = "DELETE"; del.url = "{{baseUrl}}/v1/orders/:orderId"
        let r4 = SavedRequest(name: "Cancel order", spec: del)
        var authFolder = Folder(name: "Auth", items: [.request(r1)])
        authFolder.description = "Sign in first: every other call needs the token."
        let ordersFolder = Folder(name: "Orders", items: [.request(r2), .request(r3), .request(r4)])
        var coll = RequestCollection(name: "Shop API", variables: [KV("baseUrl", "https://api.shop.test")], items: [.folder(authFolder), .folder(ordersFolder)])
        coll.description = "The API behind the **Shop** mobile app.\n\n- JSON everywhere\n- Times are UTC\n\n> Ask the backend team for a test account."
        var ws = Workspace()
        ws.collections = [coll]
        ws.environments = [RequestEnvironment(name: "Dev", values: [EnvVariable("baseUrl", "https://dev.shop.test"), EnvVariable("apiSecret", "DOCSENVSECRET", type: .secret)])]
        let app = AppModel(preview: ws, tabs: [])

        // Docs tab of a saved request
        app.open(request: r1.id, in: coll.id)
        if let i = app.tabs.firstIndex(where: { $0.id == app.selectedId }) { app.tabs[i].editor = .docs }
        for dark in [false, true] {
            let w = Win(ContentView(), model: app, dark: dark)
            spin(0.6)
            w.snapshot(shot("51-docs-tab-\(dark ? "dark" : "light")"))
            w.window.orderOut(nil)
        }
        app.setRequestDescription(r1.id, r1.description + "\n\nEdited.")
        expect(app.requestDescription(r1.id)?.hasSuffix("Edited.") == true, "docs: editing the Docs tab changes the saved request")
        app.setItemDescription(authFolder.id, "Folder text")
        app.setItemDescription(coll.id, coll.description)
        expect(app.itemDescription(authFolder.id) == "Folder text" && app.itemDescription(coll.id) == coll.description, "docs: folder and collection descriptions")
        var unsaved = RequestTab(); unsaved.editor = .docs
        app.tabs.append(unsaved); app.selectedId = unsaved.id
        let wu = Win(ContentView(), model: app)
        spin(0.4)
        expect(wu.all(NSTextView.self).allSatisfy { !$0.string.contains("Signs the user in") }, "docs: an unsaved request asks to be saved first")
        wu.window.orderOut(nil)
        app.setItemDescription(authFolder.id, authFolder.description)

        // Export: environment and file chosen without any panel
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("postix-docs-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: out) }
        let realChoose = DocsExport.chooseFile
        DocsExport.chooseFile = { _ in out }
        defer { DocsExport.chooseFile = realChoose }
        // The sheet on its own: asking DocsExport.shared would open it in every ContentView window of this process.
        let ws2 = Win(DocsExportSheet(collectionId: coll.id), model: app, size: NSSize(width: 460, height: 300))
        spin(0.4)
        ws2.snapshot(shot("52-docs-export-sheet"))
        ws2.window.orderOut(nil)
        guard let html = app.documentationHTML(coll.id, environment: ws.environments[0].id, fill: true) else { expect(false, "docs: page built"); return }
        try? Data(html.utf8).write(to: out)
        let leaked = ["DOCSLIVEKEY", "DOCSPASS", "DOCSBEARER", "DOCSCOOKIE", "DOCSRESPTOKEN", "DOCSENVSECRET"].filter { html.contains($0) }
        expect(leaked.isEmpty, "docs: exported page has no secrets: \(leaked)")
        expect(html.contains("https://dev.shop.test/v1/orders"), "docs: values filled from the chosen environment")

        // The page in a browser engine
        for dark in [false, true] {
            let w = Win(VisualizerWebView(html: html), model: app, size: NSSize(width: 1200, height: 860), dark: dark)
            guard let web = w.all(WKWebView.self).first else { expect(false, "docs: web view"); continue }
            spin(5) { !web.isLoading && web.url != nil }
            func js(_ code: String) -> Any? {
                var result: Any?, done = false
                web.evaluateJavaScript(code) { r, _ in result = r; done = true }
                spin(3) { done }
                return result
            }
            spin(2) { (js("document.querySelectorAll('#tree li.nr').length") as? Int ?? 0) > 0 }
            expect(js("document.querySelectorAll('#tree li.nr').length") as? Int == 4, "docs page: 4 requests in the tree (dark \(dark))")
            expect(js("document.querySelectorAll('article.req').length") as? Int == 4, "docs page: 4 request sections")
            expect(js("document.querySelectorAll('details.ex').length") as? Int == 2, "docs page: 2 examples")
            expect(js("matchMedia('(prefers-color-scheme: dark)').matches") as? Bool == dark, "docs page: follows the theme (dark \(dark))")
            expect((js("document.body.innerText") as? String).map { t in !["DOCSPASS", "DOCSBEARER", "DOCSRESPTOKEN"].contains { t.contains($0) } } == true,
                   "docs page: no secret in the text")
            if !dark {
                _ = js("var q=document.getElementById('q');q.value='order';q.dispatchEvent(new Event('input'))")
                expect(js("document.querySelectorAll('#tree li.nr:not(.hide)').length") as? Int == 3, "docs page: search filters the tree")
                expect(js("document.querySelectorAll('article.req:not(.hide)').length") as? Int == 3, "docs page: search filters the sections")
                expect(js("document.querySelector('section.folder.hide') !== null") as? Bool == true, "docs page: a folder with no match hides")
                _ = js("q.value='nothing-like-this';q.dispatchEvent(new Event('input'))")
                expect(js("document.getElementById('nothing').hidden") as? Bool == false, "docs page: 'Nothing found' shown")
                _ = js("q.value='';q.dispatchEvent(new Event('input'))")
                _ = js("document.querySelector('.tabs .tab[data-i=\"1\"]').click()")
                expect(js("document.querySelectorAll('.tabs')[0].querySelectorAll('.pane')[1].hidden") as? Bool == false
                       && js("document.querySelectorAll('.tabs')[0].querySelectorAll('.pane')[0].hidden") as? Bool == true, "docs page: language tabs switch")
                _ = js("document.querySelector('.tabs .tab[data-i=\"0\"]').click()")
                _ = js("document.querySelectorAll('details.ex')[0].open=true")
            } else {
                _ = js("document.querySelectorAll('details.ex')[0].open=true")
            }
            var image: NSImage?
            web.takeSnapshot(with: nil) { img, _ in image = img ?? NSImage() }
            spin(3) { image != nil }
            if let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot("53-docs-page-\(dark ? "dark" : "light")")))
            }
            // Scrolled to the login request, with its example open
            _ = js("document.getElementById('r-\(r1.id.uuidString)').scrollIntoView()")
            spin(0.4)
            image = nil
            web.takeSnapshot(with: nil) { img, _ in image = img ?? NSImage() }
            spin(3) { image != nil }
            if let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot("54-docs-request-\(dark ? "dark" : "light")")))
            }
            expect(image.map { $0.size.width > 100 } == true, "docs page: drew (dark \(dark))")
            web.stopLoading()
            w.window.orderOut(nil)
        }
    }
}
