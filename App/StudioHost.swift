import SwiftUI
import WebKit
import CryptoKit
import UIKit
import Security

// ETAPP 09: timing-jitter for all Rabbit Relay traffic. Every send and every inbox poll waits a
// cryptographically random 400-2200 ms, so the moment a request leaves the phone carries no usable
// correlation with the moment the user acted or with the fixed 4 s poll cadence in the web layer.
enum RelayJitter {
    static let minMilliseconds: UInt64 = 400
    static let maxMilliseconds: UInt64 = 2200

    // Rejection sampling over SecRandomCopyBytes, so the delay is uniform across the whole span.
    static func milliseconds() -> UInt64 {
        let span = UInt32(maxMilliseconds - minMilliseconds + 1)
        let bound = UInt32.max - (UInt32.max % span)
        for _ in 0..<8 {
            var raw = [UInt8](repeating: 0, count: 4)
            let status = raw.withUnsafeMutableBytes { buf -> Int32 in
                guard let base = buf.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, buf.count, base)
            }
            guard status == errSecSuccess else { break }
            let draw = raw.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if draw < bound { return minMilliseconds + UInt64(draw % span) }
        }
        // The system entropy source failed or every draw fell in the rejected tail: still wait, never send undelayed.
        return (minMilliseconds + maxMilliseconds) / 2
    }

    static func wait() async {
        try? await Task.sleep(nanoseconds: milliseconds() * 1_000_000)
    }
}

// The Studio remains visually unchanged. Only note operations cross this bridge.
@MainActor
final class StudioBridge: ObservableObject {
    // ETAPP 12: the status of the only route out. The chat shows it so a blocked send is explained
    // rather than just failing.
    @Published private(set) var torStatus: String = TorConnectionState.disconnected.statusText
    weak var webView: WKWebView?
    @Published var reader: StudioReaderRoute?
    @Published var activeTicket: ActiveNoteTicket?
    @Published var showIdentitySheet = false
    private struct NoteEntry {
        var url: URL?
        var revoke: String?
        var expiresAt: Date?
        var createdAt = Date()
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
    @Published private(set) var voicePhase: VoiceMemoCapturePhase?
    @Published private(set) var voiceElapsedSeconds: Double = 0
    @Published private(set) var voiceLiveSamples: [CGFloat] = []
    @Published private(set) var voiceSelectedFilter = "Dimma"
    @Published private(set) var voiceClipID: String?
    @Published private(set) var voiceClipDuration: Double = 0
    @Published private(set) var voiceIsPlaying = false
    @Published private(set) var voicePlaybackProgress: Double = 0
    private var voicePeak: Float = 0
    private var voiceRecordingStartedAt: Date?
    private var voiceSampler: Timer?
    private var voicePlaybackTimer: Timer?
    private var voicePlaybackStartedAt: Date?
    private var voicePlaybackStartProgress: Double = 0
    @Published var captureBlocked = UIScreen.main.isCaptured
    init() {
        audio.onLevel = { [weak self] rms in
            self?.send(["event": "audioLevel", "rms": Double(rms)])
            self?.receiveVoiceLevel(rms)
        }
    }

    private func receiveVoiceLevel(_ rms: Float) {
        guard voicePhase == .recording else { return }
        voicePeak = max(voicePeak, rms)
    }

    private func beginVoicePresentation(profile: AudioEgressGate.Profile) {
        voiceSelectedFilter = Self.voiceFilterTitle(profile)
        voicePhase = .recording
        voiceElapsedSeconds = 0
        voiceLiveSamples.removeAll(keepingCapacity: true)
        voicePeak = 0
        let started = Date()
        voiceRecordingStartedAt = started
        voiceSampler?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.voicePhase == .recording else { return }
                let normalized = max(0.08, min(1.0, sqrt(max(0, self.voicePeak)) * 1.6))
                self.voiceLiveSamples.append(CGFloat(normalized))
                self.voicePeak = 0
                self.voiceElapsedSeconds = Date().timeIntervalSince(started)
            }
        }
        voiceSampler = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishVoicePresentation(clipID: String, clip: AudioPipeline.Clip) {
        voiceSampler?.invalidate()
        voiceSampler = nil
        voiceElapsedSeconds = Double(clip.samples.count) / max(clip.rate, 1)
        voiceClipDuration = voiceElapsedSeconds
        voiceClipID = clipID
        voiceSelectedFilter = Self.voiceFilterTitle(clip.profile)
        voicePhase = .review
        voiceIsPlaying = false
        voicePlaybackProgress = 0
    }

    private static func voiceFilterTitle(_ profile: AudioEgressGate.Profile) -> String {
        switch profile {
        case .vind: return "Vind"
        case .radio: return "Radio"
        case .skugga: return "Skugga"
        case .dimma: return "Dimma"
        case .ren: return "Ren"
        }
    }

    private func clearVoicePresentation() {
        voiceSampler?.invalidate()
        voiceSampler = nil
        voicePlaybackTimer?.invalidate()
        voicePlaybackTimer = nil
        voiceRecordingStartedAt = nil
        voicePlaybackStartedAt = nil
        voicePhase = nil
        voiceElapsedSeconds = 0
        voiceLiveSamples.removeAll(keepingCapacity: false)
        voiceClipID = nil
        voiceClipDuration = 0
        voiceIsPlaying = false
        voicePlaybackProgress = 0
        voicePeak = 0
    }

    func selectVoiceFilter(_ title: String) {
        let raw: String
        switch title {
        case "Vind": raw = "vind"
        case "Radio": raw = "radio"
        case "Skugga": raw = "skugga"
        case "Dimma": raw = "dimma"
        case "Ren": raw = "ren"
        default: return
        }
        voiceSelectedFilter = title
        webView?.evaluateJavaScript("window.rabbitNativeSelectVoiceFilter && window.rabbitNativeSelectVoiceFilter('\\(raw)');", completionHandler: nil)
    }

    func stopVoiceRecording() {
        webView?.evaluateJavaScript("window.rabbitNativeStopRecording && window.rabbitNativeStopRecording();", completionHandler: nil)
    }

    func toggleVoicePlayback() {
        webView?.evaluateJavaScript("window.rabbitNativeVoiceCardAction && window.rabbitNativeVoiceCardAction('playback');", completionHandler: nil)
    }

    func discardVoiceClip() {
        webView?.evaluateJavaScript("window.rabbitNativeVoiceCardAction && window.rabbitNativeVoiceCardAction('discard');", completionHandler: nil)
    }

    func sendVoiceClip() {
        webView?.evaluateJavaScript("window.rabbitNativeVoiceCardAction && window.rabbitNativeVoiceCardAction('send');", completionHandler: nil)
    }

    func scrubVoiceClip(to fraction: Double) {
        voicePlaybackProgress = max(0, min(1, fraction))
        voicePlaybackTimer?.invalidate()
        voicePlaybackTimer = nil
        voicePlaybackStartedAt = nil
        voiceIsPlaying = false
        webView?.evaluateJavaScript("window.rabbitNativeVoiceCardAction && window.rabbitNativeVoiceCardAction('scrub', \(voicePlaybackProgress));", completionHandler: nil)
    }

    private func startVoicePlaybackProgress(from fraction: Double = 0) {
        voicePlaybackTimer?.invalidate()
        voicePlaybackStartProgress = max(0, min(1, fraction))
        voicePlaybackProgress = voicePlaybackStartProgress
        voicePlaybackStartedAt = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let started = self.voicePlaybackStartedAt,
                      self.voiceClipDuration > 0 else { return }
                let next = self.voicePlaybackStartProgress + Date().timeIntervalSince(started) / self.voiceClipDuration
                if next >= 1 {
                    self.voicePlaybackProgress = 1
                    self.voiceIsPlaying = false
                    self.voicePlaybackStartedAt = nil
                    self.voicePlaybackTimer?.invalidate()
                    self.voicePlaybackTimer = nil
                    self.send(["event": "audioProgress", "progress": 1])
                    self.send(["event": "audioStopped"])
                } else {
                    self.voicePlaybackProgress = next
                    self.send(["event": "audioProgress", "progress": next])
                }
            }
        }
        voicePlaybackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func receipt() -> String {
        let digest = SHA256.hash(data: Data(UUID().uuidString.utf8))
        return digest.prefix(2).map { String(format: "%02X", $0) }.joined()
    }
    func purgeAllAudio() {
        audioGeneration &+= 1
        audioStarting = false; audioReady = false; audioCancelled = true
        audio.cancel()
        clearVoicePresentation()
        for id in Array(clips.keys) {
            if var clip = clips.removeValue(forKey: id) { clip.zeroize() }
        }
        send(["event": "audioPurged"])
    }

    func handle(_ message: WKScriptMessage) {
        if let body = message.body as? [String: Any],
           (body["action"] as? String == "closeChat" || body["type"] as? String == "closeChat") {
            DispatchQueue.main.async { self.onCloseChat?() }
            return
        }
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
                    notes[id] = NoteEntry(url: result.readURL, revoke: result.revokeFragment,
                                          expiresAt: result.expiresAt)
                    send(["event": "created", "id": id, "expiresAt": result.expiresAt.timeIntervalSince1970])
                } catch NotesAPIError.rejected(let status) {
                    send(["event": "createError", "message": "Servern avvisade anteckningen (HTTP \(status))."])
                } catch {
                    send(["event": "createUncertain", "message": "Skapandet kunde inte bekräftas. Ett nytt försök kan skapa ytterligare en anteckning."])
                }
            }
        case "open":
            guard let id = payload["id"] as? String, reader == nil, activeTicket == nil,
                  var note = notes[id], let url = note.url,
                  !note.inFlight, !note.terminal else { return }
            note.generation &+= 1
            note.inFlight = true
            notes[id] = note
            activeReaderID = id
            let metadata = NoteTicketMetadata(
                id: id,
                title: "Hemlig anteckning",
                sentAtText: note.createdAt.formatted(date: .omitted, time: .shortened),
                validForText: note.expiresAt.map { Self.ticketValidity($0.timeIntervalSinceNow) } ?? "—",
                statusText: note.terminal ? "FÖRBRUKAD" : "FÖRSEGLAD",
                isOwnOutgoing: true,
                isBurned: note.terminal
            )
            activeTicket = ActiveNoteTicket(id: id, url: url, generation: note.generation,
                                            metadata: metadata, requiresPassword: (try? NativeNotesAPI.requiresPassword(url)) == true)
        case "revoke":
            guard let id = payload["id"] as? String, reader?.id != id, activeTicket?.id != id,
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
        // ETAPP 15: this runs on every contact change, which is also exactly when the noise gains or
        // loses somewhere to go.
        refreshCoverDestination()
        let payload: [String: Any] = [
            "event": "identityState",
            "myName": IdentityManager.shared.displayName,
            "myFingerprint": IdentityManager.shared.ownFingerprint,
            "activeContactID": ContactStore.shared.activeContact?.id ?? "",
            "activeContactName": ContactStore.shared.activeContact?.name ?? "",
            "activeContactVerified": ContactStore.shared.activeContact?.verified ?? false,
            // ETAPP 14: the contact's own self-destruct time, or the profile's default when it has none.
            "activeContactBurnSeconds": Self.burnSeconds(for: ContactStore.shared.activeContact)
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.rabbitNativeIdentityEvent(\(json))", completionHandler: nil)
    }

    /// The contact card may override the profile's default. 0 means no timer at all.
    static func burnSeconds(for contact: TrustedContact?) -> Int {
        guard let contact else { return 0 }
        return BurnPolicy.seconds(contactOverride: contact.burnAfterReadingSeconds,
                                  fallback: ProfileStore.shared.profile.defaultBurn)
    }

    var onCloseChat: (() -> Void)?
    /// Opened from the contact's name in the chat header. Identifiable so it can drive a sheet.
    @Published var contactCard: ContactCardRoute?
    @Published var showVoiceStudio = false
    private var relayFetching = false

    private(set) var chatActive = false
    /// Det upplösta temat, satt av vyn som känner till både valet och systemets läge.
    private(set) var resolvedDark = false

    func setResolvedDark(_ dark: Bool) {
        resolvedDark = dark
        pushTheme(dark: dark)
    }

    func setNativeVoiceCaptureVisible(_ visible: Bool) {
        let value = visible ? "true" : "false"
        webView?.evaluateJavaScript("document.body.classList.toggle('native-voice-capture', \(value));", completionHandler: nil)
    }

    /// ETAPP 16: webbvyn kan inte be om "följ iOS" själv, så den får det redan upplösta värdet. Skickas
    /// både när chatten visas och när temat eller systemets läge ändras, så att sidan aldrig står kvar i
    /// ett tema användaren lämnat.
    func pushTheme(dark: Bool) {
        let token = AppTheme.webToken(dark: dark)
        webView?.evaluateJavaScript("window.rabbitNativeSetTheme && window.rabbitNativeSetTheme('\(token)');",
                                    completionHandler: nil)
    }

    func setChatActive(_ active: Bool) {
        chatActive = active
        webView?.evaluateJavaScript("window.rabbitNativeChatActive = \(active ? "true" : "false");", completionHandler: nil)
    }

    /// ETAPP 17: motparten ska fa veta att du skriver, utan att varje tangenttryck kostar ett steg i
    /// ratchetkedjan. En signal i taget inom fonstret nedan, och ingen alls utanfor en chatt.
    private var lastTypingSignal: Date?
    static let typingSignalWindow: TimeInterval = 4

    func reportTyping() {
        guard chatActive else { return }
        if let last = lastTypingSignal, Date().timeIntervalSince(last) < Self.typingSignalWindow { return }
        lastTypingSignal = Date()
        guard let peer = ContactStore.shared.activeContact else { return }
        let startFingerprint = IdentityManager.shared.ownFingerprint
        Task {
            let session = ContactStore.shared.ratchetSession(for: peer.id)
            guard let outbox = peer.outboxQueueId, session.exists,
                  IdentityManager.shared.ownFingerprint == startFingerprint else { return }
            do {
                let env = try CryptoEnvelopeEngine.sealSystem(.typing, toQueue: outbox,
                                                              recipientDHPubBase64: peer.dhPubBase64,
                                                              recipientSigPubBase64: peer.sigPubBase64,
                                                              ratchet: session)
                await RelayJitter.wait()
                guard IdentityManager.shared.ownFingerprint == startFingerprint else { return }
                try await RelayClient.shared.send(env, toQueue: outbox)
            } catch {
                // En skrivsignal som inte gar fram ar ingenting att saga till anvandaren om. Den sager
                // bara att nagon hall pa att skriva, och det vet de redan.
            }
        }
    }

    /// ETAPP 14: a screenshot taken inside a chat. The user is told in their own flow, and the other
    /// side is told over the same ratcheted channel as everything else. Outside a chat there is
    /// nothing of the conversation on screen, so nothing is sent.
    func reportScreenshot() {
        guard chatActive else { return }
        pushRelay(["event": "systemNotice", "notice": SystemNotice.screenshot.rawValue, "own": true])
        // The self-test contact is a loopback, and the notice is let through to it on purpose: it is the
        // only way to see the envelope travel the real E2EE path with a single phone. The chat then
        // shows both lines, your own and the one that came back.
        guard let peer = ContactStore.shared.activeContact else { return }
        let startFingerprint = IdentityManager.shared.ownFingerprint
        Task {
            let session = ContactStore.shared.ratchetSession(for: peer.id)
            guard let outbox = peer.outboxQueueId, session.exists,
                  IdentityManager.shared.ownFingerprint == startFingerprint else { return }
            do {
                let env = try CryptoEnvelopeEngine.sealSystem(.screenshot, toQueue: outbox,
                                                              recipientDHPubBase64: peer.dhPubBase64,
                                                              recipientSigPubBase64: peer.sigPubBase64,
                                                              ratchet: session)
                await RelayJitter.wait()
                guard IdentityManager.shared.ownFingerprint == startFingerprint else { return }
                try await RelayClient.shared.send(env, toQueue: outbox)
            } catch {
                // A notice that cannot be delivered is not worth an error in the user's face; the local
                // line in their own flow already told them what happened.
                pushRelay(["event": "systemNotice", "notice": SystemNotice.screenshot.rawValue,
                           "own": true, "undelivered": true])
            }
        }
    }

    /// Stealth Lock: the cover is already up, but the text would otherwise still be in the web view's
    /// DOM behind it. Called the moment the lock closes.
    func wipeChatDOM() {
        webView?.evaluateJavaScript("window.rabbitNativeWipeDOM && window.rabbitNativeWipeDOM();", completionHandler: nil)
    }

    /// After the right gesture: rebuild the active chat and fetch the mailbox again.
    func reloadChatAfterUnlock() {
        webView?.evaluateJavaScript("window.rabbitNativeReloadChat && window.rabbitNativeReloadChat();", completionHandler: nil)
    }

    func handleRelay(_ message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let action = payload["action"] as? String else { return }
        let clientMsgID = payload["clientMsgID"] as? String ?? ""
        let startFingerprint = IdentityManager.shared.ownFingerprint
        switch action {
        case "sendText":
            guard let text = payload["text"] as? String, !text.isEmpty,
                  let peer = ContactStore.shared.activeContact else {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Ingen aktiv mottagare vald."])
                return
            }
            Task {
                do {
                    guard IdentityManager.shared.ownFingerprint == startFingerprint else {
                        pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Identiteten har ändrats. Sändningen avbröts."])
                        return
                    }
                    // ETAPP 11: a contact paired before Etapp 11 has queues but no ratchet, and has to be
                    // paired again. Same message as a contact with no queues: for the user it is the same thing.
                    let session = ContactStore.shared.ratchetSession(for: peer.id)
                    guard let outbox = peer.outboxQueueId, session.exists else {
                        pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Kontakten måste läggas till igen med QR-kod innan den kan användas."])
                        return
                    }
                    // The key that encrypts this message is derived, used and destroyed here.
                    let env = try CryptoEnvelopeEngine.sealText(text, toQueue: outbox, recipientDHPubBase64: peer.dhPubBase64, recipientSigPubBase64: peer.sigPubBase64, ratchet: session)
                    await RelayJitter.wait()
                    guard IdentityManager.shared.ownFingerprint == startFingerprint else {
                        pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Identiteten har ändrats. Sändningen avbröts."])
                        return
                    }
                    try await RelayClient.shared.send(env, toQueue: outbox)
                    pushRelay(["event": "relaySent", "clientMsgID": clientMsgID, "envelopeID": env.envelopeID])
                } catch let err as RelayError {
                    pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": err.localizedDescription])
                } catch {
                    pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Kunde inte kryptera eller skicka meddelandet."])
                }
            }
        case "sendVoice":
            guard let peer = ContactStore.shared.activeContact else {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Ingen aktiv mottagare vald."])
                return
            }
            guard let clipID = payload["clipId"] as? String,
                  var clip = clips.removeValue(forKey: clipID) else {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Röstklippet saknas eller har rensats."])
                return
            }
            if voiceClipID == clipID { clearVoicePresentation() }
            defer { clip.zeroize() }
            guard IdentityManager.shared.ownFingerprint == startFingerprint else {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Identiteten har ändrats. Sändningen avbröts."])
                return
            }
            let session = ContactStore.shared.ratchetSession(for: peer.id)
            guard let outbox = peer.outboxQueueId, session.exists else {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Kontakten måste läggas till igen med QR-kod innan den kan användas."])
                return
            }
            let sealedEnv: EncryptedEnvelope
            do {
                sealedEnv = try CryptoEnvelopeEngine.sealVoice(samples: clip.samples, sampleRate: clip.rate, profile: clip.profile.rawValue, toQueue: outbox, recipientDHPubBase64: peer.dhPubBase64, recipientSigPubBase64: peer.sigPubBase64, ratchet: session)
            } catch PaddedEnvelopeFrame.FrameError.payloadTooLarge {
                // ETAPP 09: klippet ryms inte i den stora hinken, vilket inte är ett krypteringsfel.
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Röstklippet är för långt (max 64 KB)."])
                return
            } catch {
                pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Röstmeddelandet kunde inte krypteras."])
                return
            }
            Task {
                do {
                    await RelayJitter.wait()
                    guard IdentityManager.shared.ownFingerprint == startFingerprint else {
                        pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Identiteten har ändrats. Sändningen avbröts."])
                        return
                    }
                    try await RelayClient.shared.send(sealedEnv, toQueue: outbox)
                    pushRelay(["event": "relaySent", "clientMsgID": clientMsgID, "envelopeID": sealedEnv.envelopeID])
                } catch let err as RelayError {
                    pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": err.localizedDescription])
                } catch {
                    pushRelay(["event": "relayError", "clientMsgID": clientMsgID, "message": "Röstmeddelandet kunde inte skickas."])
                }
            }
        case "fetchInbox":
            fetchRelayInbox()
        default: break
        }
    }

    // ETAPP 12: install the Tor route and keep it up while the app is in front. Idempotent, because
    // it runs both on appear and on every return to the foreground.
    func startTorTransport() {
        let tor = TorTransportManager.shared
        RelayClient.shared.transport = tor
        tor.onStateChange = { [weak self] state in Task { @MainActor in self?.applyTorState(state) } }
        torStatus = tor.state.statusText
        tor.start()
    }

    /// The app left the foreground: the circuit goes down and the temporary Tor state goes with it.
    func suspendTorTransport() { TorTransportManager.shared.enterBackground() }

    private func applyTorState(_ state: TorConnectionState) {
        torStatus = state.statusText
        // ETAPP 15: the noise stops the moment the circuit does. The transport is fail-closed, so there
        // would be nothing to send over, and a dummy that failed to send on a schedule is itself a
        // pattern.
        CoverTrafficController.shared.setCircuitUp(state.isConnected)
        pushRelay(["event": "relayTransport", "connected": state.isConnected, "message": state.statusText])
    }

    /// ETAPP 15: one dummy packet. It goes to the active pairing's outgoing queue, over the same circuit
    /// and in the same format as a real message, and the other side drops it without drawing anything.
    /// Nothing is sent when the identity has rotated under us mid-flight, for the same reason a real
    /// message is not: the envelope would be signed by a key the peer no longer expects.
    func sendCoverPacket() {
        // ETAPP 18: utan parning gar attrappen till en egen decoy-ko i stallet for ingenstans. Kuvertet
        // ar detsamma, hinken ar densamma och kon ser likadan ut for relayet; skillnaden ar att ingen
        // lyssnar pa den och att mottagarnyckeln ar ett kastnyckelpar som bara finns i minnet.
        let queue: String
        let dhPub: String
        let sigPub: String
        if let peer = ContactStore.shared.activeContact, let outbox = peer.outboxQueueId {
            queue = outbox
            dhPub = peer.dhPubBase64
            sigPub = peer.sigPubBase64
        } else {
            let decoy = CoverDecoy.shared
            queue = decoy.queueId
            dhPub = decoy.dhPubBase64
            sigPub = decoy.sigPubBase64
        }
        let startFingerprint = IdentityManager.shared.ownFingerprint
        Task {
            guard IdentityManager.shared.ownFingerprint == startFingerprint else { return }
            do {
                let env = try CryptoEnvelopeEngine.sealCover(toQueue: queue,
                                                             recipientDHPubBase64: dhPub,
                                                             recipientSigPubBase64: sigPub)
                try await RelayClient.shared.send(env, toQueue: queue)
            } catch {
                // A dummy that did not get through is not worth telling the user about: there is nothing
                // of theirs in it and nothing for them to do.
            }
        }
    }

    /// ETAPP 18: bara var bruset tar vagen. Det avgor inte langre OM det gar ut.
    func refreshCoverDestination() {
        CoverTrafficController.shared.setPairedDestination(ContactStore.shared.activeContact?.outboxQueueId != nil)
    }

    // ETAPP 10: one batch request drains every queue this device listens on, in random order, so the
    // relay sees neither how many contacts there are nor which queue belongs to which conversation.
    private func fetchRelayInbox() {
        guard !relayFetching else { return }
        let queues = ContactStore.shared.inboxQueues().shuffled()
        guard !queues.isEmpty else { return }
        relayFetching = true
        Task {
            defer { relayFetching = false }
            do {
                // The web layer polls on a fixed 4 s interval; the jitter breaks that regularity on the wire.
                await RelayJitter.wait()
                let byQueue = try await RelayClient.shared.fetchBatch(queues: queues)
                var delivered = 0
                for (queueId, envelopes) in byQueue {
                    for env in envelopes where deliver(env, fromQueue: queueId) { delivered += 1 }
                }
                pushRelay(["event": "relaySynced", "count": delivered])
            } catch let err as RelayError {
                // A blocked circuit is not a sync failure, and saying so is the difference between the
                // user waiting and the user thinking the relay is broken.
                pushRelay(["event": "relayError", "clientMsgID": "", "message": err.localizedDescription])
            } catch { pushRelay(["event": "relayError", "clientMsgID": "", "message": "Kunde inte synka postboxen."]) }
        }
    }

    /// Opens one envelope against the queue it arrived in and hands it to the chat. Returns false when
    /// the envelope does not belong to any known pairing or fails to verify, in which case it is dropped.
    private func deliver(_ env: EncryptedEnvelope, fromQueue queueId: String) -> Bool {
        // An introduction arrives on the queue handed out in an invite, from someone not yet saved.
        if ContactStore.shared.pendingInviteQueue?.queueId == queueId,
           let own = ContactStore.shared.pendingInviteQueue,
           let intro = try? CryptoEnvelopeEngine.open(env, fromQueue: queueId), intro.kind == "intro",
           let reply = intro.replyQueue, let announced = intro.ratchetPub {
            if let contact = ContactStore.shared.attachIntroduction(senderDHPubBase64: intro.senderDHPub, senderSigPubBase64: intro.senderSigPub, name: intro.text, peerRatchetPubBase64: announced, kemCiphertextBase64: intro.kemCiphertext, replyQueue: reply, ownInbox: own) {
                pushIdentityState()
                pushRelay(["event": "relayPaired", "senderID": contact.id, "senderName": contact.name])
                return true
            }
            return false
        }
        guard let contact = ContactStore.shared.contacts.first(where: { $0.inboxQueueId == queueId }) else { return false }
        // The local self-test contact is a loopback: the envelope was sealed to the demo peer's key, so
        // it has to be opened with the demo peer's identity.
        let recipient = (contact.isSelfTest == true ? IdentityManager.selfTestPeer : nil) ?? IdentityManager.shared
        // ETAPP 11: the loopback reads the peer half of the pair, so the self-test runs a genuine
        // rotation instead of opening its own chain.
        let inbound = ContactStore.shared.ratchetSession(for: contact.id, asPeer: contact.isSelfTest == true)
        guard let opened = try? CryptoEnvelopeEngine.open(env, fromQueue: queueId, expectedSenderSigPubBase64: contact.sigPubBase64, recipient: recipient, ratchet: inbound) else { return false }
        // ETAPP 15: noise. Consumed and forgotten: nothing is drawn, nothing is stored, and the ratchet
        // was never touched because a dummy is not ratcheted. Returning true marks the envelope handled,
        // so it is not retried or reported as something the app failed to understand.
        if opened.kind == "cover" { return true }
        if opened.kind == "text", let txt = opened.text {
            pushRelay(["event": "relayMessage", "kind": "text", "envelopeID": opened.envelopeID, "senderID": contact.id, "senderName": contact.name, "text": txt, "createdAt": opened.createdAt])
            return true
        }
        // ETAPP 14: a notice from the other side. The token decides which sentence the user reads; the
        // peer never supplies the wording.
        if opened.kind == "system", let raw = opened.text, let notice = SystemNotice(rawValue: raw) {
            pushRelay(["event": "systemNotice", "notice": notice.rawValue, "own": false,
                       "envelopeID": opened.envelopeID, "senderID": contact.id, "senderName": contact.name])
            return true
        }
        if opened.kind == "voice", let samples = opened.audioSamples, let rate = opened.sampleRate,
           let prof = AudioEgressGate.Profile(rawValue: opened.voiceProfile ?? "dimma") {
            let clipID = UUID().uuidString
            clips[clipID] = AudioPipeline.Clip(samples: samples, rate: rate, profile: prof)
            pushRelay(["event": "relayMessage", "kind": "voice", "envelopeID": opened.envelopeID, "senderID": contact.id, "senderName": contact.name, "clipId": clipID, "duration": Double(samples.count) / max(1.0, rate), "profile": prof.rawValue, "createdAt": opened.createdAt])
            return true
        }
        return false
    }

    private func pushRelay(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.rabbitNativeRelayEvent(\(json))", completionHandler: nil)
    }

    func handleIdentity(_ message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let action = payload["action"] as? String else { return }
        switch action {
        case "openIdentity": showIdentitySheet = true
        case "getIdentity": pushIdentityState()
        case "openContactCard":
            contactCard = ContactStore.shared.selectedContactID.map(ContactCardRoute.init)
        case "openVoiceStudio": showVoiceStudio = true
        case "typing": reportTyping()
        // ETAPP 17: chatten ritas av sidan, men kanslan i handen hor hemma i systemet. Sidan ber om en
        // puls; vilken motor som kors bestams har, sa att webbvyn aldrig kan hitta pa en egen styrka.
        case "haptic": Self.pulse(payload["kind"] as? String)
        // The BURN button in the chat header only reports the press. The countdown, the ring and the
        // haptics are the same native ones the four tabs use, so there is one timer and one rule.
        case "burnDown": BurnController.shared.beginHold()
        case "burnUp": BurnController.shared.endHold()
        default: break
        }
    }

    /// Den slutna listan over pulser sidan far be om. En oknd begaran gor ingenting, i stallet for att
    /// falla tillbaka pa nagot starkare an sidan tankt sig.
    static func pulse(_ kind: String?) {
        switch kind {
        case "soft": UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "select": UISelectionFeedbackGenerator().selectionChanged()
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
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
            beginVoicePresentation(profile: selected)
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
                    clearVoicePresentation()
                    send(["event": "audioError", "message": "Mikrofonen kunde inte startas. Kontrollera mikrofonbehörigheten."])
                }
            }
        case "cancelRecording":
            audioGeneration &+= 1
            audioCancelled = true
            audioStarting = false
            audioReady = false
            audio.cancel()
            clearVoicePresentation()
            send(["event": "audioCancelled", "receipt": receipt()])
        case "stopAndCommitRecording":
            guard audioReady, !audioCancelled, !audioStarting else {
                audioGeneration &+= 1
                audio.cancel()
                audioReady = false
                clearVoicePresentation()
                send(["event": "audioError", "message": "Inspelningen är inte klar. Försök igen."])
                return
            }
            do {
                let clip = try audio.commit()
                let id = UUID().uuidString
                clips[id] = clip
                audioReady = false
                finishVoicePresentation(clipID: id, clip: clip)
                send(["event": "audioCommitted", "clipId": id, "profile": clip.profile.rawValue,
                      "duration": Double(clip.samples.count) / clip.rate])
            } catch {
                audioReady = false
                clearVoicePresentation()
                send(["event": "audioError", "message": "Inget verifierat röstljud kunde sparas."])
            }
        case "discardClip":
            guard let id = payload["clipId"] as? String,
                  var clip = clips.removeValue(forKey: id) else { return }
            audio.stopPlayback()
            clip.zeroize()
            if voiceClipID == id { clearVoicePresentation() }
            send(["event": "audioDiscarded", "clipId": id, "receipt": receipt()])
        case "playVoiceClip":
            guard !captureBlocked, let id = payload["clipId"] as? String, let clip = clips[id] else { return }
            do {
                let requested = max(0, min(1, payload["progress"] as? Double ?? 0))
                let start = requested >= 1 ? 0 : requested
                try audio.play(clip, from: start)
                if voiceClipID == id {
                    voiceIsPlaying = true
                    startVoicePlaybackProgress(from: start)
                }
                send(["event": "audioPlaying", "clipId": id])
            } catch {
                audio.stopPlayback()
                send(["event": "audioError", "message": "Uppspelningen kunde inte startas."])
            }
        case "stopVoiceClip":
            audio.stopPlayback()
            if voiceClipID != nil {
                voiceIsPlaying = false
                voicePlaybackTimer?.invalidate()
                voicePlaybackTimer = nil
                voicePlaybackStartedAt = nil
            }
            send(["event": "audioStopped"])
        case "scrubVoiceClip":
            guard let id = payload["clipId"] as? String, clips[id] != nil,
                  voiceClipID == id else { return }
            audio.stopPlayback()
            let progress = max(0, min(1, payload["progress"] as? Double ?? 0))
            voicePlaybackTimer?.invalidate()
            voicePlaybackTimer = nil
            voicePlaybackStartedAt = nil
            voicePlaybackProgress = progress
            voiceIsPlaying = false
        case "purgeVoiceClip":
            // ETAPP 14: a burned voice message must go from RAM too, not only from the DOM.
            guard let id = payload["clipId"] as? String else { return }
            if var clip = clips.removeValue(forKey: id) { clip.zeroize() }
            if voiceClipID == id { clearVoicePresentation() }
            audio.stopPlayback()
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

    private static func ticketValidity(_ remaining: TimeInterval) -> String {
        guard remaining > 0 else { return "UTGÅNGEN" }
        let minutes = Int(remaining / 60)
        if minutes < 60 { return "\(max(1, minutes)) MIN" }
        let hours = minutes / 60
        return "\(hours) TIM"
    }

    func decryptAndOpenTicket(id: String, generation: UInt64, password: String) async -> String? {
        guard activeTicket?.id == id, activeTicket?.generation == generation,
              let note = notes[id], note.generation == generation, note.inFlight,
              let url = note.url else { return nil }
        let result = await NativeNotesAPI.open(url, password: password)
        guard activeTicket?.id == id, activeTicket?.generation == generation else { return nil }
        switch result {
        case .opened(let text):
            outcome(id, generation: generation, .opened)
            return text
        case .wrongPasswordOrUnavailable:
            return nil
        case .unavailable:
            outcome(id, generation: generation, .unavailable)
            return nil
        case .rateLimited, .unconfirmed:
            outcome(id, generation: generation, .uncertain)
            return nil
        }
    }

    func closeTicket() {
        guard let ticket = activeTicket else { return }
        if var note = notes[ticket.id], note.generation == ticket.generation, note.inFlight {
            note.inFlight = false
            notes[ticket.id] = note
        }
        activeTicket = nil
        activeReaderID = nil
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

/// The app-switcher veil. Fully opaque, no blur and no live content behind it: a blurred screenshot
/// is still a screenshot of the conversation. Only the lock mark, which says nothing about what is
/// underneath.
struct PrivacyVeil: View {
    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.05, blue: 0.04).ignoresSafeArea()
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 38))
                .foregroundStyle(.white.opacity(0.16))
        }
        .accessibilityHidden(true)
    }
}

struct ContactCardRoute: Identifiable {
    let id: String
}

struct StudioReaderRoute: Identifiable {
    let id: String
    let url: URL
    let generation: UInt64
}

struct ActiveNoteTicket: Identifiable {
    let id: String
    let url: URL
    let generation: UInt64
    let metadata: NoteTicketMetadata
    let requiresPassword: Bool
}

struct StudioRoot: View {
    enum Tab: Hashable { case chats, notes, identity, settings }
    @State private var selectedTab: Tab = .chats
    @StateObject private var bridge = StudioBridge()
    @StateObject private var dropInbox = DropInboxModel()
    @ObservedObject private var store = ContactStore.shared
    @ObservedObject private var lock = StealthLock.shared
    @ObservedObject private var profiles = ProfileStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var blocked = UIScreen.main.isCaptured
    @State private var installedSecurityHandlers = false
    /// Up whenever the app is not in the foreground, so nothing readable reaches the app switcher.
    @State private var veiled = false

    var body: some View {
        ZStack {
            if lock.onboardingCompleted {
                tabs
            } else {
                OnboardingView()
            }
            if blocked { Color.black.ignoresSafeArea(); Text("Skärminspelning blockerad").foregroundColor(.white).font(.headline) }
            // The cover goes above everything the app draws, including the capture block, and is the
            // only thing on screen while the lock is closed.
            if lock.isLocked { StealthLockScreen().transition(.opacity) }
            // ETAPP 14: the app switcher photographs the window the moment the phase leaves .active, so
            // the veil is opaque and sits above everything, the lock's own cover included.
            if veiled { PrivacyVeil() }
            BurnCountdownOverlay()
        }
        .onAppear { installSecurityHandlers() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in blocked = UIScreen.main.isCaptured; bridge.captureBlocked = blocked; if blocked { bridge.closeTicket(); bridge.purgeAllAudio() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in bridge.closeTicket(); bridge.purgeAllAudio(); bridge.reportScreenshot() }
        .onChange(of: scenePhase) { _, phase in
            // The veil goes up first, before anything slower runs, because the snapshot is taken as the
            // phase changes rather than after it.
            veiled = phase != .active
            // ETAPP 15: foreground only. Noise from a backgrounded app would be a beacon saying the
            // phone is still carrying it, which is the opposite of the point.
            CoverTrafficController.shared.setForeground(phase == .active)
            if phase != .active { bridge.closeTicket(); bridge.purgeAllAudio(); bridge.suspendTorTransport() } else if !lock.isLocked { bridge.startTorTransport() }
        }
        .task { if !lock.isLocked && lock.onboardingCompleted { bridge.startTorTransport() } }
        .sheet(isPresented: $bridge.showIdentitySheet, onDismiss: { bridge.pushIdentityState() }) { IdentitySheetView(identity: .shared, store: store) }
        .sheet(item: $bridge.reader, onDismiss: { bridge.readerDismissed() }) { route in NativeNoteReader(url: route.url) { outcome in bridge.outcome(route.id, generation: route.generation, outcome) } }
        .sheet(item: $bridge.contactCard) { route in NavigationStack { ContactCardView(contactID: route.id, presentedAsSheet: true) } }
        .sheet(isPresented: $bridge.showVoiceStudio) { NavigationStack { VoiceStudioView(bridge: bridge, presentedAsSheet: true) } }
        // ETAPP 16: temat läggs på hela trädet, låsskärmen och överläggen inräknade. nil betyder "följ
        // iOS", vilket är precis vad preferredColorScheme gör utan ett värde.
        .preferredColorScheme(colorScheme)
    }

    /// Valet översatt till SwiftUI. Ligger här och inte i AppTheme, så att profilen kan testas i ett
    /// kommandoradsbygge utan SwiftUI.
    private var colorScheme: ColorScheme? {
        guard let dark = profiles.profile.appTheme.prefersDark else { return nil }
        return dark ? .dark : .light
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            ChatsTabView(bridge: bridge, store: store).tabItem { Label("Chattar", systemImage: "bubble.left.and.bubble.right") }.tag(Tab.chats)
            NotesTabView(inbox: dropInbox).tabItem { Label("Anteckningar", systemImage: "lock.doc") }.tag(Tab.notes)
            IdentitySheetView(identity: .shared, store: store, embedded: true).tabItem { Label("Identitet", systemImage: "person.badge.key") }.tag(Tab.identity)
            SettingsView(bridge: bridge).tabItem { Label("Inställningar", systemImage: "gearshape") }.tag(Tab.settings)
        }
    }

    /// Registered once per launch. The lock and the burn own what happens; the root only says which
    /// parts of the app have something to empty.
    private func installSecurityHandlers() {
        guard !installedSecurityHandlers else { return }
        installedSecurityHandlers = true
        // ETAPP 15: the controller knows nothing about relays or windows; it is handed what to send and
        // told what is true.
        let cover = CoverTrafficController.shared
        cover.send = { bridge.sendCoverPacket() }
        cover.setEnabled(ProfileStore.shared.profile.usesCoverTraffic)
        cover.setUnlocked(!lock.isLocked)
        cover.setForeground(true)
        bridge.refreshCoverDestination()

        lock.onLock {
            // ETAPP 15: silence first. A locked phone that keeps talking to a relay is itself a signal,
            // and the circuit is about to go down under it anyway.
            CoverTrafficController.shared.setUnlocked(false)
            // The DOM goes first: it is the only place a message is still readable once the cover is up.
            bridge.wipeChatDOM()
            bridge.closeTicket()
            bridge.purgeAllAudio()
            bridge.suspendTorTransport()
            dropInbox.purge()
        }
        lock.onUnlock {
            CoverTrafficController.shared.setUnlocked(true)
            // The lock took Tor down with it, and the transport is fail-closed, so the circuit has to
            // come back before the chat can fetch anything.
            bridge.startTorTransport()
            bridge.reloadChatAfterUnlock()
        }
        lock.onBurn {
            // Everything a burn destroys includes the pairing the noise was going to, so the counter and
            // the schedule go with it.
            CoverTrafficController.shared.reset()
            CoverTrafficController.shared.setPairedDestination(false)
            bridge.wipeChatDOM()
            bridge.closeTicket()
            bridge.purgeAllAudio()
            dropInbox.purge()
            ContactStore.shared.wipeAll()
            KeychainRatchetStorage.shared.wipeAll()
            IdentityManager.shared.burnIdentity()
            ProfileStore.shared.wipe()
            TorTransportManager.shared.burnIdentity()
            bridge.pushIdentityState()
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
        config.userContentController.add(context.coordinator, name: "rabbitRelay")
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
            guard message.name == "rabbitNotes" || message.name == "rabbitAudio" || message.name == "rabbitIdentity" || message.name == "rabbitRelay" else { return }
            Task { @MainActor in
                if message.name == "rabbitAudio" { bridge.handleAudio(message) }
                else if message.name == "rabbitIdentity" { bridge.handleIdentity(message) }
                else if message.name == "rabbitRelay" { bridge.handleRelay(message) }
                else { bridge.handle(message) }
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            bridge.pushIdentityState()
            bridge.setNativeVoiceCaptureVisible(true)
            // Innan sidan vet något annat ritar den sitt standardtema. Det här är det första den får
            // veta om användarens val, så det måste ske direkt när dokumentet är klart.
            bridge.pushTheme(dark: bridge.resolvedDark)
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

struct ChatsTabView: View {
    @ObservedObject var bridge: StudioBridge
    @ObservedObject var store: ContactStore
    @State private var activeChatContact: TrustedContact?
    @State private var showChat = false
    var body: some View {
        NavigationStack {
            Group {
                if store.contacts.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text("Inga sparade kontakter ännu").font(.headline)
                        Text("Lägg till en kontakt via QR-kod eller inbjudningslänk för att starta en krypterad chatt.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 32)
                        Button { bridge.showIdentitySheet = true } label: { Label("Lägg till kontakt", systemImage: "plus") }.buttonStyle(.borderedProminent).tint(.green)
                        Button { let demoPeer = IdentityManager(ephemeral: true); IdentityManager.selfTestPeer = demoPeer; demoPeer.updateDisplayName("Testkontakt (E2EE)"); if let loop = RelayQueue.create(), case .success(let c) = store.importContact(from: demoPeer.inviteCode(inboxQueue: loop), loopback: true, selfTestPeer: demoPeer) { store.selectedContactID = c.id; bridge.pushIdentityState(); activeChatContact = c; showChat = true } } label: { Label("Skapa självtest-kontakt (E2EE)", systemImage: "person.crop.circle.badge.checkmark") }.buttonStyle(.bordered)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(store.contacts) { contact in
                            HStack(spacing: 12) {
                                Button { store.selectedContactID = contact.id; bridge.pushIdentityState(); activeChatContact = contact; showChat = true } label: {
                                    HStack(spacing: 12) {
                                        AvatarView(avatar: .builtIn(BuiltInAvatars.index(forID: contact.id)), initial: contact.name, side: 40)
                                        VStack(alignment: .leading, spacing: 3) { Text(contact.name).font(.headline).foregroundStyle(.primary); Text(contact.verified ? "Verifierad kontakt · E2EE" : "Overifierad · E2EE").font(.caption).foregroundStyle(contact.verified ? .green : .secondary) }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                NavigationLink { ContactCardView(contactID: contact.id) } label: {
                                    Image(systemName: "info.circle").font(.body).foregroundStyle(.green)
                                }
                                .frame(width: 44, height: 44)
                                .accessibilityLabel("Kontaktkort för \(contact.name)")
                            }.padding(.vertical, 4)
                        }.onDelete { offsets in let ids = offsets.map { store.contacts[$0].id }; if let cur = activeChatContact?.id, ids.contains(cur) { showChat = false; activeChatContact = nil }; ids.forEach { store.removeContact(id: $0) } }
                    }
                }
            }
            .navigationTitle("Chattar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { BurnButton() }
                ToolbarItem(placement: .topBarTrailing) { Button { bridge.showIdentitySheet = true } label: { Label("Lägg till kontakt", systemImage: "plus") } }
            }
            .navigationDestination(isPresented: $showChat) { if let contact = activeChatContact { StudioChatScreen(bridge: bridge, contact: contact, onClose: { showChat = false }) } }
        }
    }
}

struct StudioChatScreen: View {
    @ObservedObject var bridge: StudioBridge
    let contact: TrustedContact
    var onClose: (() -> Void)? = nil
    /// Det faktiska läget efter preferredColorScheme, inte valet: "Följ iOS" ska ge samma färg här som
    /// i webbvyn, och det är bara det upplösta värdet som vet vilken.
    @Environment(\.colorScheme) private var scheme
    @State private var ticketPassword = ""

    /// Samma färg som sidans chattyta, --chat i index.html. Står här för att den ligger bakom en
    /// genomskinlig webbvy: varje avvikelse syns som en kant.
    static func surface(dark: Bool) -> Color {
        dark ? Color(red: 0.024, green: 0.063, blue: 0.047) : Color(red: 0.933, green: 0.965, blue: 0.945)
    }

    var body: some View {
        // Del A punkt 1: the chat draws its own compact header, so SwiftUI's bar is hidden entirely.
        // ETAPP 16 punkt 3: webbvyn går ända ned till skärmkanten och bakgrunden bakom den är sidans
        // egen chattyta, inte systemets vita. Tidigare slutade vyn ovanför hemindikatorn och fönstrets
        // bakgrund lyste igenom som en vit klack under inmatningsfältet. Sidan håller själv undan för
        // hemindikatorn med env(safe-area-inset-bottom), så fältet ligger kvar där det ska.
        StudioWebView(bridge: bridge)
            .background(StudioChatScreen.surface(dark: scheme == .dark))
            .overlay(alignment: .top) {
                VStack(spacing: 12) {
                    if let ticket = bridge.activeTicket {
                        VStack(spacing: 7) {
                            if ticket.requiresPassword {
                                SecureField("Lösenord", text: $ticketPassword)
                                    .textContentType(.none)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                    .frame(maxWidth: 280)
                            }
                            FoldInHalfNoteTicketView(metadata: ticket.metadata,
                                                     devUnlockEnabled: DevUnlock.enabled) {
                                let text = await bridge.decryptAndOpenTicket(id: ticket.id,
                                                                             generation: ticket.generation,
                                                                             password: ticketPassword)
                                ticketPassword = ""
                                return text
                            }
                            Button("Stäng anteckning") { bridge.closeTicket() }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                    }
                    if let phase = bridge.voicePhase {
                        VoiceMemoCaptureCardView(
                            phase: phase,
                            elapsedSeconds: bridge.voiceElapsedSeconds,
                            liveSamples: bridge.voiceLiveSamples,
                            isPlayingBack: bridge.voiceIsPlaying,
                            playbackProgress: bridge.voicePlaybackProgress,
                            availableVoiceFilters: ["Vind", "Radio", "Skugga", "Dimma", "Ren"],
                            selectedVoiceFilter: bridge.voiceSelectedFilter,
                            onSelectVoiceFilter: bridge.selectVoiceFilter,
                            onStopRecording: bridge.stopVoiceRecording,
                            onTogglePlayback: bridge.toggleVoicePlayback,
                            onScrub: bridge.scrubVoiceClip,
                            onDiscard: bridge.discardVoiceClip,
                            onSend: bridge.sendVoiceClip
                        )
                        .frame(maxWidth: 340)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 112)
                .animation(.spring(response: 0.35, dampingFraction: 0.82), value: bridge.voicePhase)
                .animation(.spring(response: 0.35, dampingFraction: 0.82), value: bridge.activeTicket?.id)
                .onChange(of: bridge.activeTicket?.id) { _, _ in ticketPassword = "" }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .onAppear {
                bridge.onCloseChat = onClose
                bridge.setChatActive(true)
                ContactStore.shared.selectedContactID = contact.id
                bridge.pushIdentityState()
                bridge.setResolvedDark(scheme == .dark)
            }
            .onChange(of: scheme) { _, now in bridge.setResolvedDark(now == .dark) }
            .onDisappear {
                bridge.setChatActive(false)
                bridge.setNativeVoiceCaptureVisible(false)
                bridge.closeTicket()
                ticketPassword = ""
                bridge.purgeAllAudio()
            }
    }
}
