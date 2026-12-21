import AppKit
import PostixCore
import SwiftUI
import WebKit

extension UICheck {
    /// pm.visualizer: Send → the run carries the page → the Visualize tab shows it in a web view (light and dark);
    /// links leave to the browser; a bad template explains itself; no Visualize when the script didn't set one.
    static func visualizerChecks(shot: (String) -> String) {
        let api = MockTransport { _ in
            HTTPResponse(status: 200, headers: [Header("Content-Type", "application/json")],
                         body: Data(#"{"users":[{"id":1,"name":"Ann","city":"Tashkent"},{"id":2,"name":"Bob","city":"Samarkand"},{"id":3,"name":"<Eve>","city":"Bukhara"}]}"#.utf8),
                         durationMs: 42)
        }
        var tab = RequestTab()
        tab.spec = (try? RequestSpec(curl: "curl https://api.test/users")) ?? RequestSpec()
        tab.scripts.post = """
        const template = `
          <h3>Users ({{users.length}})</h3>
          <table id="users"><tr><th>ID</th><th>Name</th><th>City</th></tr>
          {{#each users}}<tr><td>{{id}}</td><td>{{name}}</td><td>{{city}}</td></tr>{{/each}}
          </table>
          <p><a id="docs" href="https://example.com/docs">Docs</a></p>
          <p id="fromScript"></p>
          <script>pm.getData(function (err, data) { document.getElementById('fromScript').textContent = 'getData: ' + data.users.length; });</script>`;
        pm.visualizer.set(template, pm.response.json());
        """
        let app = AppModel(preview: Workspace(), tabs: [tab], transport: api)
        app.send(tab.id)
        spin(5) { app.executions[tab.id]?.response != nil && !app.runningTabs.contains(tab.id) }
        guard let ex = app.executions[tab.id] else { expect(false, "visualizer: request ran"); return }
        expect(ex.visualization?.error == nil && ex.visualization?.html.contains("<td>&lt;Eve&gt;</td>") == true,
               "visualizer: Send keeps the page: \(ex.visualization?.error ?? ex.scriptError ?? "none")")

        // Offline: the page can't reach the network; Online: https only (CDN libraries).
        let wasOnline = NetworkMode.isOnline
        NetworkMode.isOnline = false
        let off = VisualizerWebView.guarded("<html><head></head><body></body></html>")
        NetworkMode.isOnline = true
        let on = VisualizerWebView.guarded("<html><head></head><body></body></html>")
        NetworkMode.isOnline = wasOnline
        expect(off.hasPrefix("<html><head><meta http-equiv=\"Content-Security-Policy\"") && off.contains("connect-src 'none'") && !off.contains("https:"),
               "visualizer: Offline page may not load or send anything")
        expect(on.contains("connect-src https:") && on.contains("form-action 'none'"), "visualizer: Online page may load https resources only")

        var opened: [URL] = []
        let realOpen = VisualizerWebView.openExternal
        VisualizerWebView.openExternal = { opened.append($0) }
        defer { VisualizerWebView.openExternal = realOpen }

        for dark in [false, true] {
            let w = Win(ResponseView(execution: ex, running: false, initialTab: .visualize).padding(14).background(Palette.page),
                        model: app, size: NSSize(width: 1000, height: 420), dark: dark)
            guard let web = w.all(WKWebView.self).first else { expect(false, "visualizer: web view shown (dark \(dark))"); continue }
            spin(5) { !web.isLoading && web.url != nil }
            func js(_ code: String) -> Any? {
                var result: Any?, done = false
                web.evaluateJavaScript(code) { r, _ in result = r; done = true }
                spin(3) { done }
                return result
            }
            spin(3) { (js("document.getElementById('fromScript').textContent") as? String)?.isEmpty == false }
            expect(js("document.querySelectorAll('#users td').length") as? Int == 9, "visualizer: table has 9 cells (dark \(dark))")
            expect(js("document.querySelectorAll('#users tr')[3].children[1].textContent") as? String == "<Eve>",
                   "visualizer: escaped name shows as text (dark \(dark))")
            expect(js("document.getElementById('fromScript').textContent") as? String == "getData: 3", "visualizer: pm.getData gives the data (dark \(dark))")
            expect(js("document.characterSet") as? String == "UTF-8", "visualizer: page is UTF-8")
            let bg = js("getComputedStyle(document.body).backgroundColor") as? String
            expect(bg == (dark ? "rgb(33, 34, 38)" : "rgb(255, 255, 255)"), "visualizer: page follows the theme (dark \(dark)): \(bg ?? "nil")")
            w.snapshot(shot("40-visualizer-\(dark ? "dark" : "light")"))
            // The web page draws out of process: save its own picture next to the window's
            var image: NSImage?
            web.takeSnapshot(with: nil) { img, _ in image = img ?? NSImage() }
            spin(3) { image != nil }
            if let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot("40-visualizer-page-\(dark ? "dark" : "light")")))
            }
            expect(image.map { $0.size.width > 100 } == true, "visualizer: page drew (dark \(dark))")

            if !dark {
                // A clicked link goes to the browser; a script moving the page or opening a window on its own doesn't
                // (it could carry the response out in the URL). The page stays either way.
                _ = js("document.getElementById('docs').click()")
                spin(1) { !opened.isEmpty }
                _ = js("window.location.href = 'https://example.com/elsewhere?data=secret'")
                spin(0.6)
                _ = js("window.open('https://example.com/popup?data=secret')")
                spin(0.6)
                expect(opened.map(\.absoluteString) == ["https://example.com/docs"],
                       "visualizer: only a clicked link opens the browser: \(opened)")
                expect(js("document.querySelectorAll('#users td').length") as? Int == 9 && web.url?.absoluteString == "about:blank",
                       "visualizer: page didn't navigate away")
            }
        }

        // A bad template: the error, no web view
        var broken = ex
        broken.visualization = Visualizer.render(template: "{{#each users}}<td>{{name}}</td>", dataJSON: "{}")
        let bw = Win(ResponseView(execution: broken, running: false, initialTab: .visualize).padding(14).background(Palette.page),
                     model: app, size: NSSize(width: 1000, height: 260))
        expect(broken.visualization?.error != nil && bw.all(WKWebView.self).isEmpty, "visualizer: template error shown instead of a page")
        bw.snapshot(shot("41-visualizer-template-error"))

        // No pm.visualizer.set → no Visualize tab; a stale .visualize selection falls back to Body
        var plain = ex
        plain.visualization = nil
        let pw = Win(ResponseView(execution: plain, running: false, initialTab: .visualize).padding(14).background(Palette.page),
                     model: app, size: NSSize(width: 1000, height: 260))
        expect(pw.all(WKWebView.self).isEmpty, "visualizer: no web view without pm.visualizer.set")
        pw.snapshot(shot("42-visualizer-none"))
    }
}
