import SwiftUI
import WebKit
import Foundation

@main
struct BootstrapApp: App {
    var body: some Scene { WindowGroup { PrototypeChat() } }
}

// BEGIN NOTE LINK POLICY
// Only explicit HTTPS note links; allow the public Rabbit/Notes image selector b=1...5.
enum NoteLinkPolicy {
    static let hosts: Set<String> = ["rabbitnotes.se", "rabbitnotes.onrender.com"]
    static let readerPaths: Set<String> = ["/n", "/n.html", "/sv/n", "/en/n"]
    static let creatorPaths: Set<String> = ["/", "/index.html", "/app", "/app.html", "/create", "/create.html", "/sv", "/en", "/sv/", "/en/", "/sv/app", "/en/app", "/sv/create", "/en/create"]

    static func components(_ raw: String) -> URLComponents? {
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }),
              let c = URLComponents(string: raw),
              c.scheme?.lowercased() == "https",
              let host = c.host?.lowercased(), hosts.contains(host),
              c.user == nil, c.password == nil, c.port == nil else { return nil }
        if let query = c.percentEncodedQuery {
            guard readerPaths.contains(c.percentEncodedPath),
                  ["b=1", "b=2", "b=3", "b=4", "b=5"].contains(query) else { return nil }
        }
        return c
    }

    static func readerURL(_ raw: String) -> URL? {
        guard let c = components(raw), readerPaths.contains(c.percentEncodedPath),
              let fragment = c.percentEncodedFragment, !fragment.isEmpty,
              let url = URL(string: raw), url.absoluteString == raw else { return nil }
        return url
    }

    static func allowsNavigation(_ url: URL, initial: URL, reading: Bool) -> Bool {
        guard let c = components(url.absoluteString),
              let start = components(initial.absoluteString),
              c.host?.lowercased() == start.host?.lowercased() else { return false }
        if reading {
            return c.percentEncodedPath == start.percentEncodedPath
                && c.percentEncodedQuery == start.percentEncodedQuery
                && c.percentEncodedFragment == start.percentEncodedFragment
                && !(c.percentEncodedFragment ?? "").isEmpty
        }
        return creatorPaths.contains(c.percentEncodedPath)
            && c.percentEncodedFragment == nil
    }
}
// END NOTE LINK POLICY

struct ChatMessage: Identifiable {
    let id = UUID()
    enum Body {
        case text(String)
        case note(URL)
        case attemptedNote
    }
    var body: Body
    let outgoing: Bool
}

enum PrototypeSheet: Identifiable {
    case create
    case addLink
    case read(UUID, URL)
    var id: String {
        switch self {
        case .create: return "create"
        case .addLink: return "add"
        case .read(let id, _): return id.uuidString
        }
    }
}

struct PrototypeChat: View {
    @State private var messages = (1...80).map {
        ChatMessage(body: .text("Lokalt testmeddelande \($0)"), outgoing: $0.isMultiple(of: 3))
    }
    @State private var draft = ""
    @State private var sheet: PrototypeSheet?
    @State private var pendingNote: UUID?
    @State private var showConfirmation = false
    @FocusState private var composerFocused: Bool

    private var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) · Build \(build)"
    }
    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("PROTOTYP 02A · \(version) · Endast lokala testdata")
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding(8)
                    .accessibilityIdentifier("prototype-banner")
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(messages) { message in
                                messageRow(message)
                                    .id(message.id)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    .accessibilityIdentifier("message-list")
                    .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                        Button {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title2)
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Senaste meddelandet")
                        .padding(10)
                    }
                }
                Divider()
                composer
            }
            .navigationTitle("Testchatt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Skapa testanteckning", systemImage: "square.and.pencil") {
                            composerFocused = false
                            sheet = .create
                        }
                        Button("Lägg till anteckningslänk", systemImage: "link") {
                            composerFocused = false
                            sheet = .addLink
                        }
                    } label: {
                        Label("Anteckningar", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("notes-menu")
                }
            }
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .create:
                if let url = URL(string: "https://rabbitnotes.se/") {
                    NoteBrowser(url: url, reading: false)
                }
            case .addLink:
                LinkEntry { url in
                    messages.append(ChatMessage(body: .note(url), outgoing: true))
                    sheet = nil
                }
            case .read(_, let url):
                NoteBrowser(url: url, reading: true)
            }
        }
        .confirmationDialog("Öppna engångsanteckning?", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("Öppna en gång", role: .destructive) { openPendingNote() }
            Button("Avbryt", role: .cancel) { pendingNote = nil }
        } message: {
            Text("Anteckningen kan förbrukas när den öppnas. Ingen automatisk förhandsvisning görs.")
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Skriv ett testmeddelande", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($composerFocused)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("message-input")
            Button {
                guard canSend else { return }
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                draft = ""
                if let url = NoteLinkPolicy.readerURL(text) {
                    messages.append(ChatMessage(body: .note(url), outgoing: true))
                } else {
                    messages.append(ChatMessage(body: .text(text), outgoing: true))
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
            }
            .disabled(!canSend)
            .accessibilityLabel("Skicka lokalt")
            .accessibilityIdentifier("send-button")
        }
        .padding(12)
        .background(.bar)
    }

    @ViewBuilder private func messageRow(_ message: ChatMessage) -> some View {
        HStack {
            if message.outgoing { Spacer(minLength: 45) }
            switch message.body {
            case .text(let text):
                Text(text)
                    .padding(12)
                    .background(message.outgoing ? Color.accentColor.opacity(0.13) : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            case .note, .attemptedNote:
                Button {
                    guard case .note = message.body else { return }
                    composerFocused = false
                    pendingNote = message.id
                    showConfirmation = true
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Rabbit/Notes", systemImage: "doc.text")
                            .font(.headline)
                        Text(isAttempted(message) ? "Öppningsförsök gjort" : "Engångsanteckning · Tryck för att öppna")
                            .font(.caption)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .disabled(isAttempted(message))
                .accessibilityIdentifier("note-card")
            }
            if !message.outgoing { Spacer(minLength: 45) }
        }
    }

    private func isAttempted(_ message: ChatMessage) -> Bool {
        if case .attemptedNote = message.body { return true }
        return false
    }

    private func openPendingNote() {
        defer { pendingNote = nil }
        guard let id = pendingNote,
              let i = messages.firstIndex(where: { $0.id == id }),
              case .note(let url) = messages[i].body else { return }
        // Mark attempted, not consumed: the server outcome is unknown.
        messages[i].body = .attemptedNote
        sheet = .read(id, url)
    }
}

struct LinkEntry: View {
    @Environment(\.dismiss) private var dismiss
    @State private var raw = ""
    let onAdd: (URL) -> Void
    private var url: URL? { NoteLinkPolicy.readerURL(raw.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Engångslänk") {
                    SecureField("Klistra in hela länken", text: $raw)
                        .textContentType(.none)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { values in
                        if let first = values.first { raw = first }
                    }
                    Button("Lägg till lokalt") {
                        guard let url else { return }
                        raw = ""
                        onAdd(url)
                    }
                    .disabled(url == nil)
                }
                Section {
                    Text("Endast syntetiska testanteckningar. Länken måste vara HTTPS på Rabbit/Notes och innehålla fragmentet. Ingen förhandsvisning eller nätverksåtkomst sker när kortet skapas.")
                        .font(.footnote)
                    if !raw.isEmpty && url == nil {
                        Text("Länken stöds inte i prototypen.").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Lägg till anteckning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { dismiss() }
                }
            }
        }
    }
}

enum BrowserPhase { case loading, loaded, failed, blocked }

struct NoteBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @State private var phase: BrowserPhase = .loading
    let url: URL
    let reading: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(reading ? "Testanteckning · ingen automatisk omladdning" : "Endast syntetiska testdata. Kopiera länken på webbplatsen och lägg till den i chatten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                if phase == .loading { ProgressView().padding(6) }
                if phase == .failed || phase == .blocked {
                    Text(phase == .blocked ? "Navigation blockerad." : "Sidan kunde inte laddas. Ingen automatisk återöppning.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(8)
                }
                IsolatedNoteWebView(url: url, reading: reading) { phase = $0 }
            }
            .navigationTitle(reading ? "Engångsanteckning" : "Rabbit/Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { dismiss() }
                }
            }
        }
    }
}

struct IsolatedNoteWebView: UIViewRepresentable {
    let url: URL
    let reading: Bool
    let onPhase: (BrowserPhase) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(initial: url, reading: reading, onPhase: onPhase)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        return view
    }

    // Intentionally never reload because SwiftUI updates its body.
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let initial: URL
        let reading: Bool
        let onPhase: (BrowserPhase) -> Void
        private var mainNavigationAccepted = false

        init(initial: URL, reading: Bool, onPhase: @escaping (BrowserPhase) -> Void) {
            self.initial = initial
            self.reading = reading
            self.onPhase = onPhase
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame == true,
                  let url = action.request.url,
                  NoteLinkPolicy.allowsNavigation(url, initial: initial, reading: reading),
                  !(reading && mainNavigationAccepted) else {
                decisionHandler(.cancel)
                onPhase(.blocked)
                return
            }
            mainNavigationAccepted = true
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame,
                  let url = response.response.url,
                  let c = NoteLinkPolicy.components(url.absoluteString),
                  let start = NoteLinkPolicy.components(initial.absoluteString),
                  c.host?.lowercased() == start.host?.lowercased(),
                  (reading ? (c.percentEncodedPath == start.percentEncodedPath && c.percentEncodedQuery == start.percentEncodedQuery && (c.percentEncodedFragment == nil || c.percentEncodedFragment == start.percentEncodedFragment)) : NoteLinkPolicy.creatorPaths.contains(c.percentEncodedPath)),
                  response.canShowMIMEType else {
                decisionHandler(.cancel)
                onPhase(.blocked)
                return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onPhase(.loaded)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onPhase(.failed)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onPhase(.failed)
        }
    }
}
