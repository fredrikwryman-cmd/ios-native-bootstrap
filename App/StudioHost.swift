import SwiftUI
import WebKit

// Transitional design integration. The web tab is a LOCAL demo only.
// Real Rabbit/Notes encryption, note transport and reader remain in PrototypeChat.
struct StudioRoot: View {
    enum Tab: Hashable { case design, native }
    @State private var selectedTab: Tab = .design

    var body: some View {
        TabView(selection: $selectedTab) {
            StudioWebView()
                .background(Color(uiColor: .systemBackground))
                .tabItem { Label("Design (demo)", systemImage: "rectangle.on.rectangle") }
                .tag(Tab.design)
            PrototypeChat()
                .tabItem { Label("Native", systemImage: "lock.shield") }
                .tag(Tab.native)
        }
    }
}

private struct StudioWebView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        // The chat div manages its own scrolling.
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        if let pageURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Studio") {
            webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<html lang='sv'><body>Designresurs saknas i app-paketet.</body></html>", baseURL: nil)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) { }

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // No remote navigation in a locally bundled design prototype.
            if action.navigationType == .other, action.request.url?.isFileURL == true {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}
