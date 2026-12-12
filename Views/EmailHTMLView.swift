import SwiftUI
import WebKit

/// Shows an email's HTML safely:
/// - email scripts never run,
/// - remote images are blocked unless allowed (they can track opens),
/// - links open in the browser,
/// - the view grows to fit the content (no inner scrolling).
struct EmailHTMLView: View {
    let html: String
    let allowRemote: Bool
    /// true = `html` is a complete document (our own rich emails); shown as-is.
    var raw = false
    /// Received emails are shown on white "paper" (light); previews can be light or dark.
    var scheme: ColorScheme = .light
    @State private var height: CGFloat = 80

    var body: some View {
        HTMLWebView(html: html, allowRemote: allowRemote, raw: raw, dark: scheme == .dark, height: $height)
            .frame(height: height)
    }

    nonisolated static func hasRemoteImages(_ html: String) -> Bool {
        html.range(of: #"(?i)(src|background)\s*=\s*["']?\s*https?:"#, options: .regularExpression) != nil
            || html.range(of: #"(?i)url\(\s*["']?https?:"#, options: .regularExpression) != nil
    }

    static func document(_ body: String, allowRemote: Bool) -> String {
        let remote = allowRemote ? " https: http:" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:\(remote); style-src 'unsafe-inline'\(remote); font-src data:\(remote); media-src data:\(remote)">
        <style>
          html, body { margin: 0; padding: 0; background: #ffffff; color: #1a1a1a; }
          body { font-family: -apple-system, system-ui, sans-serif; font-size: 16px; line-height: 1.45;
                 padding: 14px 16px; overflow-wrap: anywhere; -webkit-text-size-adjust: 100%; }
          img { max-width: 100% !important; height: auto !important; }
          table { max-width: 100% !important; }
          pre { white-space: pre-wrap; }
          blockquote { margin: 0 0 0 4px; padding-left: 10px; border-left: 3px solid #e2e2e2; color: #555; }
          a { color: #0a66d8; }
        </style></head><body>\(body)</body></html>
        """
    }
}

private let heightScript = """
(function () {
  function post() {
    var h = Math.ceil(Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0));
    window.webkit.messageHandlers.height.postMessage(h);
  }
  if (window.ResizeObserver && document.body) { new ResizeObserver(post).observe(document.body); }
  Array.prototype.forEach.call(document.images, function (img) { img.addEventListener('load', post); });
  window.addEventListener('load', post);
  post();
})();
"""

final class HTMLWebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var height: Binding<CGFloat>
    var openURL: OpenURLAction?
    private var loadedHTML: String?
    private var loadedOptions: (Bool, Bool)?
    /// One shared store → no new web process per email.
    static let dataStore = WKWebsiteDataStore.nonPersistent()

    init(height: Binding<CGFloat>) { self.height = height }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false // email scripts never run
        config.websiteDataStore = Self.dataStore
        let controller = config.userContentController
        controller.addUserScript(WKUserScript(source: heightScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        controller.add(self, contentWorld: .defaultClient, name: "height")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        return web
    }

    func load(_ html: String, allowRemote: Bool, raw: Bool, in web: WKWebView) {
        // Same String storage compares instantly; no hashing of multi-MB HTML on every update.
        if let loadedOptions, loadedOptions == (allowRemote, raw), loadedHTML == html { return }
        loadedHTML = html
        loadedOptions = (allowRemote, raw)
        web.loadHTMLString(raw ? html : EmailHTMLView.document(html, allowRemote: allowRemote), baseURL: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let value = message.body as? NSNumber else { return }
        let h = max(40, CGFloat(truncating: value))
        if abs(h - height.wrappedValue) > 1 {
            DispatchQueue.main.async { self.height.wrappedValue = h }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            if ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") {
                openURL?(url)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

#if os(iOS)
struct HTMLWebView: UIViewRepresentable {
    let html: String
    let allowRemote: Bool
    let raw: Bool
    let dark: Bool
    @Binding var height: CGFloat
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> HTMLWebCoordinator { HTMLWebCoordinator(height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let web = context.coordinator.makeWebView()
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.isOpaque = false
        web.backgroundColor = .clear
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        web.overrideUserInterfaceStyle = dark ? .dark : .light
        context.coordinator.height = $height
        context.coordinator.openURL = openURL
        context.coordinator.load(html, allowRemote: allowRemote, raw: raw, in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: HTMLWebCoordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }
}
#elseif os(macOS)
struct HTMLWebView: NSViewRepresentable {
    let html: String
    let allowRemote: Bool
    let raw: Bool
    let dark: Bool
    @Binding var height: CGFloat
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> HTMLWebCoordinator { HTMLWebCoordinator(height: $height) }

    func makeNSView(context: Context) -> WKWebView {
        let web = context.coordinator.makeWebView()
        web.setValue(false, forKey: "drawsBackground")
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        web.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        context.coordinator.height = $height
        context.coordinator.openURL = openURL
        context.coordinator.load(html, allowRemote: allowRemote, raw: raw, in: web)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: HTMLWebCoordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }
}
#endif
