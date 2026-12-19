import SwiftUI
import WebKit
import CryptoKit
import UIKit

// The Studio remains visually unchanged. Only note operations cross this bridge.
@MainActor
final class StudioBridge: ObservableObject {
    weak var webView: WKWebView?
    @Published var reader: StudioReaderRoute?
    @Published var showIdentitySheet = false
    private struct NoteEntry {
        var url: URL?
        var revoke: String?
        var generation: UInt64 = 0
        var inFlight = false
        var terminal = false
    }
    private var notes: [String: NoteEntry] = [:]
    private var pendingCreate = false
    private var activeReaderID: String?
    private let audio = AudioPipeline()
    private var clips: [String: AudioPipeline.Clip] = [:]
    private var audioGeneration: UInt64 = 0
    private var audioStarting = false
    private var audioReady = false
    private var audioCancelled = false
    @Published var captureBlocked = UIScreen.main.isCaptured
    init() {
        audio.onLevel = { [weak self] rms in
            self?.send(["event": "audioLevel", "rms": Double(rms)])
        }
    }
    private func receipt() -> String {
        let digest = SHA256.hash(data: Data(UUID().uuidString.utf8))
        return digest.prefix(2).map { String(format: "%02X", $0) }.joined()
    }
    func purgeAllAudio() {
        audioGeneration &+= 1
        audioStarting = false; audioReady = false; audioCancelled = true
        audio.cancel()
        for id in Array(clips.keys) {
            if var clip = clips.removeValue(forKey: id) { clip.zeroize() }
        }
        send(["event": "audioPurged"])
    }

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
                // The input is scoped to this task; no plaintext/password is retained in bridge state.
                do {
                    let result = try await NativeNotesAPI.create(text: text, password: protected ? password : nil, ttl: ttl)
                    let id = UUID().uuidString
                    notes[id] = NoteEntry(url: result.readURL, revoke: result.revokeFragment)
                    send(["event": "created", "id": id, "expiresAt": result.expiresAt.timeIntervalSince1970])
                } catch NotesAPIError.rejected(let status) {
                    send(["event": "createError", "message": "Servern avvisade anteckningen (HTTP \(status))."])
                } catch {
                    send(["event": "createUncertain", "message": "Skapandet kunde inte bekräftas. Ett nytt försök kan skapa ytterligare en anteckning."])
                }
            }
        case "open":
            guard let id = payload["id"] as? String, reader == nil,
                  var note = notes[id], let url = note.url,
                  !note.inFlight, !note.terminal else { return }
            note.generation &+= 1
            note.inFlight = true
            notes[id] = note
            activeReaderID = id
            reader = StudioReaderRoute(id: id, url: url, generation: note.generation)
        case "revoke":
            guard let id = payload["id"] as? String, reader?.id != id,
                  var note = notes[id], let fragment = note.revoke,
                  !note.inFlight, !note.terminal else { return }
            note.generation &+= 1
            note.inFlight = true
            notes[id] = note
            let generation = note.generation
            Task {
                do {
                    try await NativeNotesAPI.revoke(fragment)
                    guard var current = notes[id], current.generation == generation,
                          current.inFlight, !current.terminal else { return }
                    current.inFlight = false
                    current.terminal = true
                    current.url = nil
                    current.revoke = nil
                    notes[id] = current
                    send(["event": "status", "id": id, "status": "revoked", "generation": generation])
                } catch {
                    guard var current = notes[id], current.generation == generation,
                          current.inFlight, !current.terminal else { return }
                    current.inFlight = false
                    notes[id] = current
                    send(["event": "revokeError", "id": id, "generation": generation,
                          "message": "Återkallelsen kunde inte bekräftas. Försök igen manuellt."])
                }
            }
        default: break
        }
    }

    func pushIdentityState() {
        let payload: [String: Any] = [
            "event": "identityState",
            "myName": IdentityManager.shared.displayName,
            "myFingerprint": IdentityManager.shared.ownFingerprint,
            "activeContactName": ContactStore.shared.activeContact?.name ?? "",
            "activeContactVerified": ContactStore.shared.activeContact?.verified ?? false
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.rabbitNativeIdentityEvent(\(json))", completionHandler: nil)
    }

    func handleIdentity(_ message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let action = payload["action"] as? String else { return }
        switch action {
        case "openIdentity": showIdentitySheet = true
        case "getIdentity": pushIdentityState()
        default: break
        }
    }

    func handleAudio(_ message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let action = payload["action"] as? String else { return }
        switch action {
        case "startRecording":
            guard !captureBlocked, !audioStarting, !audioReady else { return }
            guard let raw = payload["profile"] as? String,
                  let selected = AudioEgressGate.Profile(rawValue: raw) else { return }
            audioGeneration &+= 1
            let attempt = audioGeneration
            audioCancelled = false
            audioStarting = true
            Task {
                do {
                    try await audio.start(profile: selected)
                    guard audioGeneration == attempt, !audioCancelled else {
                        audio.cancel(); return
                    }
                    audioReady = true
                    audioStarting = false
                    send(["event": "audioReady"])
                } catch {
                    guard audioGeneration == attempt else { return }
                    audio.cancel()
                    audioStarting = false
                    audioReady = false
                    send(["event": "audioError", "message": "Mikrofonen kunde inte startas. Kontrollera mikrofonbehörigheten."])
                }
            }
        case "cancelRecording":
            audioGeneration &+= 1
            audioCancelled = true
            audioStarting = false
            audioReady = false
            audio.cancel()
            send(["event": "audioCancelled", "receipt": receipt()])
        case "stopAndCommitRecording":
            guard audioReady, !audioCancelled, !audioStarting else {
                audioGeneration &+= 1
                audio.cancel()
                audioReady = false
                send(["event": "audioError", "message": "Inspelningen är inte klar. Försök igen."])
                return
            }
            do {
                let clip = try audio.commit()
                let id = UUID().uuidString
                clips[id] = clip
                audioReady = false
                send(["event": "audioCommitted", "clipId": id,
                      "duration": Double(clip.samples.count) / clip.rate])
            } catch {
                audioReady = false
                send(["event": "audioError", "message": "Inget verifierat röstljud kunde sparas."])
            }
        case "discardClip":
            guard let id = payload["clipId"] as? String,
                  var clip = clips.removeValue(forKey: id) else { return }
            audio.stopPlayback()
            clip.zeroize()
            send(["event": "audioDiscarded", "clipId": id, "receipt": receipt()])
        case "playVoiceClip":
            guard !captureBlocked, let id = payload["clipId"] as? String, let clip = clips[id] else { return }
            do {
                try audio.play(clip)
                send(["event": "audioPlaying", "clipId": id])
            } catch {
                audio.stopPlayback()
                send(["event": "audioError", "message": "Uppspelningen kunde inte startas."])
            }
        case "stopVoiceClip":
            audio.stopPlayback()
            send(["event": "audioStopped"])
        default: break
        }
    }

    func outcome(_ id: String, generation: UInt64, _ outcome: ReaderCardOutcome) {
        guard var note = notes[id], note.generation == generation,
              note.inFlight, !note.terminal, activeReaderID == id else { return }
        switch outcome {
        case .opened:
            note.terminal = true
            note.inFlight = false
            note.url = nil
            note.revoke = nil
            notes[id] = note
            send(["event": "status", "id": id, "status": "opened", "generation": generation])
        case .unavailable:
            note.terminal = true
            note.inFlight = false
            notes[id] = note
            send(["event": "status", "id": id, "status": "unavailable", "generation": generation])
        case .uncertain:
            // Reader stays open until dismissal. Never permit a parallel revoke.
            send(["event": "status", "id": id, "status": "uncertain", "generation": generation])
        }
    }

    func readerDismissed() {
        guard let id = activeReaderID else { return }
        activeReaderID = nil
        guard var note = notes[id], note.inFlight else { return }
        note.inFlight = false
        notes[id] = note
        // Dismissal without opening leaves the sealed card untouched.
    }

    private func send(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.\((payload["event"] as? String ?? "").hasPrefix("audio") ? "rabbitNativeAudioEvent" : "rabbitNativeEvent")(\(json))", completionHandler: nil)
    }
}

struct StudioReaderRoute: Identifiable {
    let id: String
    let url: URL
    let generation: UInt64
}

struct StudioRoot: View {
    enum Tab: Hashable { case design, native }
    @State private var selectedTab: Tab = .design
    @StateObject private var bridge = StudioBridge()
    @State private var blocked = UIScreen.main.isCaptured

    var body: some View {
        ZStack {
        TabView(selection: $selectedTab) {
            StudioWebView(bridge: bridge)
                .background(Color(uiColor: .systemBackground))
                .tabItem { Label("Design", systemImage: "rectangle.on.rectangle") }
                .tag(Tab.design)
            PrototypeChat()
                .tabItem { Label("Native", systemImage: "lock.shield") }
                .tag(Tab.native)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            blocked = UIScreen.main.isCaptured
            bridge.captureBlocked = blocked
            if blocked { bridge.purgeAllAudio() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            bridge.purgeAllAudio()
        }
        if blocked {
            Color.black.ignoresSafeArea()
            Text("Skärminspelning blockerad")
                .foregroundColor(.white).font(.headline)
        }
        }
        .sheet(isPresented: $bridge.showIdentitySheet, onDismiss: { bridge.pushIdentityState() }) {
            IdentitySheetView(identity: .shared, store: .shared)
        }
        .sheet(item: $bridge.reader, onDismiss: { bridge.readerDismissed() }) { route in
            NativeNoteReader(url: route.url) { outcome in
                bridge.outcome(route.id, generation: route.generation, outcome)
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
        config.userContentController.add(context.coordinator, name: "rabbitAudio")
        config.userContentController.add(context.coordinator, name: "rabbitIdentity")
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
            guard message.name == "rabbitNotes" || message.name == "rabbitAudio" || message.name == "rabbitIdentity" else { return }
            Task { @MainActor in
                if message.name == "rabbitAudio" { bridge.handleAudio(message) }
                else if message.name == "rabbitIdentity" { bridge.handleIdentity(message) }
                else { bridge.handle(message) }
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            bridge.pushIdentityState()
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
