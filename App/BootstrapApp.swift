import SwiftUI
import WebKit
import Foundation
import UIKit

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

// All preview artwork is bundled from Rabbit/Notes; never fetch the reader URL for a preview.
struct NotePreview {
    let language: String
    let imageNumber: String
    let host: String

    init(url: URL) {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        language = c?.percentEncodedPath.hasPrefix("/en/") == true ? "en" : "sv"
        imageNumber = c?.queryItems?.first(where: { $0.name == "b" })?.value ?? "0"
        host = c?.host ?? "rabbitnotes.se"
    }

    var title: String {
        language == "en" ? "You have received an encrypted message" : "Du har fått ett krypterat meddelande"
    }
}

enum NotePreviewArtwork {
    private static let swedish = load("RabbitNotesPreviewSV")
    private static let english = load("RabbitNotesPreviewEN")

    private static func load(_ name: String) -> [String: UIImage] {
        guard let asset = NSDataAsset(name: name),
              let entries = try? JSONDecoder().decode([String: String].self, from: asset.data) else { return [:] }
        return entries.compactMapValues { encoded in
            guard let data = Data(base64Encoded: encoded) else { return nil }
            return UIImage(data: data)
        }
    }

    static func image(for preview: NotePreview) -> UIImage? {
        let images = preview.language == "en" ? english : swedish
        return images[preview.imageNumber]
    }
}

struct NotePreviewCard: View {
    let preview: NotePreview
    let attempted: Bool
    var revoked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let artwork = NotePreviewArtwork.image(for: preview) {
                Image(uiImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            } else {
                Text("Förhandsbild saknas")
                    .font(.caption)
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .background(Color(red: 0.95, green: 0.94, blue: 0.91))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(preview.title)
                    .font(.headline)
                    .foregroundStyle(Color.black)
                    .fixedSize(horizontal: false, vertical: true)
                Text(preview.host)
                    .font(.subheadline)
                    .foregroundStyle(Color(white: 0.38))
                if attempted || revoked {
                    Label(revoked ? "Återkallelse bekräftad (villkorad)" : "Öppningsförsök gjort", systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(Color(white: 0.38))
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.90, green: 0.89, blue: 0.85))
        }
        .frame(maxWidth: 320)
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .accessibilityElement(children: .combine)
    }
}

struct ChatMessage: Identifiable {
    let id = UUID()
    enum Body {
        case text(String)
        case note(URL)
        case attemptedNote(NotePreview)
        case revokedNote(NotePreview)
    }
    var body: Body
    let outgoing: Bool
}

enum PrototypeSheet: Identifiable {
    case read(UUID, URL)
    var id: String {
        switch self { case .read(let id, _): return id.uuidString }
    }
}

struct PrototypeChat: View {
    @State private var messages = (1...80).map {
        ChatMessage(body: .text("Lokalt testmeddelande \($0)"), outgoing: $0.isMultiple(of: 3))
    }
    @State private var draft = ""
    @State private var noteMode = false
    @State private var ttl: NotesTTL = .day
    @State private var protectedNote = false
    @State private var password = ""
    @State private var readyNote: CreatedNote?
    @State private var creating = false
    @State private var revoking = false
    @State private var noteError: String?
    @State private var uncertainCreate = false
    @State private var revokeKeys: [UUID: String] = [:]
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
                Text("PROTOTYP 02A · \(version) · Lokal chatt · syntetiska anteckningar")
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
                    Button {
                        guard !noteMode else { return }
                        noteMode = true
                        noteError = nil
                        composerFocused = true
                    } label: {
                        Label("Anteckningsläge", systemImage: "plus.circle")
                    }
                    .disabled(noteMode || creating || revoking)
                    .accessibilityIdentifier("notes-menu")
                }
            }
        }
        .sheet(item: $sheet) { route in
            switch route {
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
        VStack(alignment: .leading, spacing: 8) {
            if noteMode {
                HStack {
                    Label("Rabbit/Notes · Engångsanteckning", systemImage: "lock")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if readyNote == nil {
                        Button("Avbryt och rensa", role: .cancel) { resetComposer() }
                            .font(.caption)
                            .disabled(creating || revoking)
                    }
                }
                if let ready = readyNote {
                    HStack {
                        VStack(alignment: .leading) {
                            Label("Krypterad engångslänk", systemImage: "checkmark.shield")
                            Text("Redo att skickas · giltig till \(ready.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { sendReadyNote() } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                        }
                        .disabled(revoking || ready.expiresAt <= Date())
                        .accessibilityLabel("Skicka anteckning lokalt")
                    }
                    Button("Återkalla utkast", role: .destructive) { revokeDraft(ready) }
                        .disabled(revoking)
                } else {
                    HStack {
                        Picker("Giltighet", selection: $ttl) {
                            ForEach(NotesTTL.allCases) { option in Text(option.title).tag(option) }
                        }.pickerStyle(.menu)
                        Toggle("Lösenord", isOn: $protectedNote)
                    }.disabled(creating)
                    if protectedNote {
                        SecureField("Lösenord (minst 12 tecken)", text: $password)
                            .textContentType(.none).autocorrectionDisabled()
                            .textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                            .disabled(creating)
                    }
                    inputField
                        .disabled(creating)
                    HStack {
                        Text("\(draft.unicodeScalars.count) / 10 000")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if creating { ProgressView() }
                        if uncertainCreate {
                            Button("Bekräfta nytt försök") { uncertainCreate = false; noteError = nil }
                                .disabled(creating)
                        } else {
                            Button("Kryptera", systemImage: "lock") { encryptDraft() }
                                .disabled(creating || revoking || draft.isEmpty || draft.unicodeScalars.count > 10000 ||
                                          (protectedNote && (try? RabbitV1.password(password)) == nil))
                        }
                    }
                }
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    inputField
                    Button { sendText() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                    }
                    .disabled(!canSend || revoking)
                    .accessibilityLabel("Skicka lokalt")
                    .accessibilityIdentifier("send-button")
                }
            }
            if let noteError {
                Text(noteError).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.bar)
        .onChange(of: protectedNote) { _, enabled in if !enabled { password = "" } }
    }

    private var inputField: some View {
        TextField(noteMode ? "Skriv engångsanteckning" : "Skriv ett testmeddelande", text: $draft, axis: .vertical)
            .lineLimit(1...4).focused($composerFocused).textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("message-input")
    }

    private func sendText() {
        guard !noteMode, canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if let url = NoteLinkPolicy.readerURL(text) {
            messages.append(ChatMessage(body: .note(url), outgoing: true))
        } else {
            messages.append(ChatMessage(body: .text(text), outgoing: true))
        }
    }

    private func resetComposer() {
        draft = ""; password = ""; protectedNote = false; ttl = .day
        readyNote = nil; noteMode = false; noteError = nil; uncertainCreate = false
    }

    private func encryptDraft() {
        guard noteMode, !creating, !uncertainCreate, readyNote == nil,
              (try? RabbitV1.note(draft)) != nil,
              !protectedNote || (try? RabbitV1.password(password)) != nil else { return }
        let text = draft, pw: String? = protectedNote ? password : nil, chosenTTL = ttl
        creating = true; noteError = nil
        composerFocused = false
        Task {
            defer { creating = false }
            do {
                let ready = try await Task.detached(priority: .userInitiated) {
                    try await NativeNotesAPI.create(text: text, password: pw, ttl: chosenTTL)
                }.value
                draft = ""; password = ""; readyNote = ready
            } catch NotesAPIError.rejected(let status) {
                noteError = "Servern avvisade begäran (HTTP \(status)). Ingen länk skapad i appen."
            } catch {
                uncertainCreate = true
                noteError = "Skapandet kunde inte bekräftas. En anteckning kan redan finnas. Inget skickades. Ett nytt försök kan skapa en ny anteckning."
            }
        }
    }

    private func sendReadyNote() {
        guard let ready = readyNote, !revoking, ready.expiresAt > Date() else { return }
        let message = ChatMessage(body: .note(ready.readURL), outgoing: true)
        revokeKeys[message.id] = ready.revokeFragment
        messages.append(message)
        resetComposer()
    }

    private func revokeDraft(_ ready: CreatedNote) {
        guard !revoking else { return }
        revoking = true; noteError = nil
        Task {
            defer { revoking = false }
            do {
                try await NativeNotesAPI.revoke(ready.revokeFragment)
                resetComposer()
                noteError = "Återkallelse villkorat bekräftad."
            } catch { noteError = "Återkallelse kunde inte bekräftas. Nyckeln finns kvar i utkastet." }
        }
    }

    private func revokeMessage(_ id: UUID) {
        guard !revoking, !creating, let fragment = revokeKeys[id] else { return }
        revoking = true; noteError = nil
        Task {
            defer { revoking = false }
            do {
                try await NativeNotesAPI.revoke(fragment)
                if let i = messages.firstIndex(where: { $0.id == id }), let preview = notePreview(messages[i]) {
                    messages[i].body = .revokedNote(preview)
                }
                revokeKeys.removeValue(forKey: id)
                noteError = "Återkallelse villkorat bekräftad."
            } catch { noteError = "Återkallelse kunde inte bekräftas. Du kan försöka igen manuellt." }
        }
    }

    @ViewBuilder private func messageRow(_ message: ChatMessage) -> some View {
        HStack {
            if message.outgoing { Spacer(minLength: 45) }
            switch message.body {
            case .text(let text):
                Text(text)
                    .padding(12)
                    .background(message.outgoing ? Color.accentColor.opacity(0.13) : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            case .note, .attemptedNote, .revokedNote:
                VStack(alignment: .trailing, spacing: 4) {
                Button {
                    guard case .note = message.body else { return }
                    composerFocused = false
                    pendingNote = message.id
                    showConfirmation = true
                } label: {
                    if let preview = notePreview(message) {
                        NotePreviewCard(preview: preview, attempted: isAttempted(message), revoked: isRevoked(message))
                    }
                }
                .buttonStyle(.plain)
                .disabled(isAttempted(message) || isRevoked(message) || revoking || creating)
                .accessibilityIdentifier("note-card")
                if revokeKeys[message.id] != nil {
                    Button("Återkalla anteckning", role: .destructive) { revokeMessage(message.id) }
                        .font(.caption).disabled(revoking || creating)
                }
                }
            }
            if !message.outgoing { Spacer(minLength: 45) }
        }
    }

    private func notePreview(_ message: ChatMessage) -> NotePreview? {
        switch message.body {
        case .note(let url): return NotePreview(url: url)
        case .attemptedNote(let preview), .revokedNote(let preview): return preview
        case .text: return nil
        }
    }

    private func isAttempted(_ message: ChatMessage) -> Bool {
        if case .attemptedNote = message.body { return true }
        return false
    }

    private func isRevoked(_ message: ChatMessage) -> Bool {
        if case .revokedNote = message.body { return true }
        return false
    }

    private func openPendingNote() {
        defer { pendingNote = nil }
        guard !revoking, !creating, let id = pendingNote,
              let i = messages.firstIndex(where: { $0.id == id }),
              case .note(let url) = messages[i].body else { return }
        // Mark attempted, not consumed: the server outcome is unknown.
        messages[i].body = .attemptedNote(NotePreview(url: url))
        sheet = .read(id, url)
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
