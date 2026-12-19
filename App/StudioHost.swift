import SwiftUI
import WebKit

// The Studio remains visually unchanged. Only note operations cross this bridge.
@MainActor
final class StudioBridge: ObservableObject {
    weak var webView: WKWebView?
    @Published var reader: StudioReaderRoute?
    private var notes: [String: (url: URL, revoke: String)] = [:]
    private var pendingCreate = false
    private var pendingRevoke = Set<String>()

    func handle(_ message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let action = payload["action"] as? String else { return }
        switch action {
        case "create":
            guard !pendingCreate, let text = payload["text"] as? String,
                  let ttlRaw = payload["ttl"] as? String,
                  let ttl = NotesTTL(rawValue: ttlRaw),
                  let protected = payload["protected"] as? Bool,
                  let password = payload["password"] as? String else { return }
            pendingCreate = true
            Task {
                defer { pendingCreate = false }
                do {
                    let result = try await NativeNotesAPI.create(text: text, password: protected ? password : nil, ttl: ttl)
                    let id = UUID().uuidString
                    notes[id] = (result.readURL, result.revokeFragment)
                    send(["event": "created", "id": id, "expiresAt": result.expiresAt.timeIntervalSince1970])
                } catch NotesAPIError.rejected(let status) {
                    send(["event": "createError", "message": "Servern avvisade anteckningen (HTTP \\(status))."])
                } catch {
                    send(["event": "createUncertain", "message": "Skapandet kunde inte bekräftas. Ett nytt försök kan skapa ytterligare en anteckning."])
                }
            }
        case "open":
            guard let id = payload["id"] as? String,
                  let note = notes[id], reader == nil else { return }
            reader = StudioReaderRoute(id: id, url: note.url)
        case "revoke":
            guard let id = payload["id"] as? String, let note = notes[id],
                  !pendingRevoke.contains(id) else { return }
            pendingRevoke.insert(id)
            Task {
                defer { pendingRevoke.remove(id) }
                do {
                    try await NativeNotesAPI.revoke(note.revoke)
                    notes.removeValue(forKey: id)
                    send(["event": "status", "id": id, "status": "revoked"])
                } catch {
                    send(["event": "revokeError", "id": id, "message": "Återkallelsen kunde inte bekräftas. Försök igen manuellt."])
                }
            }
        default: break
        }
    }

    func outcome(_ id: String, _ outcome: ReaderCardOutcome) {
        switch outcome {
        case .opened:
            notes.removeValue(forKey: id)
            send(["event": "status", "id": id, "status": "opened"])
        case .unavailable:
            notes.removeValue(forKey: id)
            send(["event": "status", "id": id, "status": "unavailable"])
        case .uncertain:
            send(["event": "status", "id": id, "status": "uncertain"])
        }
    }

    private func send(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.rabbitNativeEvent(\\(json))", completionHandler: nil)
    }
}

struct StudioReaderRoute: Identifiable {
    let id: String
    let url: URL
}

struct StudioRoot: View {
    enum Tab: Hashable { case design, native }
    @State private var selectedTab: Tab = .design
    @StateObject private var bridge = StudioBridge()

    var body: some View {
        TabView(selection: $selectedTab) {
            StudioWebView(bridge: bridge)
                .background(Color(uiColor: .systemBackground))
                .tabItem { Label("Design", systemImage: "rectangle.on.rectangle") }
                .tag(Tab.design)
            PrototypeChat()
                .tabItem { Label("Native", systemImage: "lock.shield") }
                .tag(Tab.native)
        }
        .sheet(item: $bridge.reader) { route in
            NativeNoteReader(url: route.url) { outcome in
                bridge.outcome(route.id, outcome)
            }
        }
    }
}

private struct StudioWebView: UIViewRepresentable {
    @ObservedObject var bridge: StudioBridge
    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "rabbitNotes")
        let webView = WKWebView(frame: .zero, configuration: config)
        bridge.webView = webView
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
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

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let bridge: StudioBridge
        init(bridge: StudioBridge) { self.bridge = bridge }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "rabbitNotes" else { return }
            Task { @MainActor in bridge.handle(message) }
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .other, action.request.url?.isFileURL == true {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}
