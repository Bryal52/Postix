import AppKit
import PostixCore
import SwiftUI
import WebKit

/// The Visualize tab: the page made by pm.visualizer.set, shown in a web view.
/// Scripts run (charts, tables); the page can't navigate away; links open in the default browser.
struct VisualizerPane: View {
    let visualization: Visualization

    var body: some View {
        if let e = visualization.error {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("The Visualizer template has an error").font(.system(size: 12, weight: .semibold))
                        Text(e).font(.system(size: 12)).textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Brand.red.opacity(0.09)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.red.opacity(0.25)))
                Spacer(minLength: 0)
            }
        } else {
            VisualizerWebView(html: visualization.html)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
        }
    }
}

struct VisualizerWebView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()      // no cookies or storage kept between pages
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.setAccessibilityIdentifier("visualizer")
        context.coordinator.load(html, in: web)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        if context.coordinator.shown != html { context.coordinator.load(html, in: web) }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    /// Where links leave to (the default browser); the window check swaps it to record instead.
    nonisolated(unsafe) static var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var shown: String?

        func load(_ html: String, in web: WKWebView) {
            shown = html
            web.loadHTMLString(html, baseURL: URL(string: "about:blank"))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            // Our own page, and anything inside it (iframes): allowed
            if url?.absoluteString == "about:blank" || url?.scheme == "about" || action.targetFrame?.isMainFrame == false {
                decisionHandler(.allow); return
            }
            // A clicked link or a script moving the page: open it in the browser, keep the page
            if let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { VisualizerWebView.openExternal(url) }
            decisionHandler(.cancel)
        }

        /// window.open / target=_blank: the default browser instead of a new window.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { VisualizerWebView.openExternal(url) }
            return nil
        }
    }
}
