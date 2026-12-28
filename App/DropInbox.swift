import Foundation
import Combine
import CryptoKit

/// A note dropped straight from the desktop into the app, without either side having an account.
///
/// Both sides derive the queue and the key from the drop code alone (see `DropCode`), so the code is
/// the whole secret: 80 bits, read out loud or typed once. The payload is sealed with ChaChaPoly
/// under a key derived from the same code, which means the relay carries a blob it cannot open and
/// the app needs no ratchet state for a sender it has never met.
enum DropEnvelope {
    static let kind = "drop"
    static let maxTextBytes = 10_000

    /// Separate info string from the queue token, so the key and the token cannot be swapped for
    /// each other even though they come from the same code.
    static func key(forCode code: String) -> SymmetricKey? {
        guard let normalized = DropCode.normalize(code) else { return nil }
        return SymmetricKey(data: HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(normalized.utf8)),
            salt: Data("rabbit-drop-v1".utf8),
            info: Data("payload-key".utf8),
            outputByteCount: 32))
    }

    /// Returns the note's text, or nil for anything that does not open or does not look like a note.
    /// A drop that fails to open is dropped silently: it is either noise on the queue or someone
    /// guessing, and neither deserves an answer.
    static func open(_ envelope: EncryptedEnvelope, code: String) -> String? {
        guard envelope.kind == kind,
              let key = key(forCode: code),
              let raw = Data(base64Encoded: envelope.ciphertext),
              let box = try? ChaChaPoly.SealedBox(combined: raw),
              // The envelope id is bound in, so a blob cannot be replayed under another id.
              let opened = try? ChaChaPoly.open(box, using: key,
                                                authenticating: Data(envelope.envelopeID.utf8)),
              opened.count <= maxTextBytes,
              let text = String(data: opened, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    /// Only used by the tests and by a future desktop client in Swift. Kept next to `open` so the two
    /// can never drift apart.
    static func seal(_ text: String, code: String, envelopeID: String) -> EncryptedEnvelope? {
        guard let key = key(forCode: code) else { return nil }
        let plain = Data(text.utf8)
        guard !plain.isEmpty, plain.count <= maxTextBytes,
              let box = try? ChaChaPoly.seal(plain, using: key,
                                             authenticating: Data(envelopeID.utf8)) else { return nil }
        return EncryptedEnvelope(v: 2, envelopeID: envelopeID, kind: kind, ephemeralPub: "",
                                 ciphertext: box.combined.base64EncodedString(),
                                 createdAt: Date().timeIntervalSince1970)
    }
}

/// One received drop, held in memory only. Nothing about a drop is written to disk: closing the app
/// loses them, which is the point.
struct ReceivedDrop: Identifiable, Equatable {
    let id: String
    let text: String
    let receivedAt: Date
}

/// Fetches the drop queue over the same Tor transport as everything else and keeps what opened.
@MainActor
final class DropInboxModel: ObservableObject {
    @Published private(set) var drops: [ReceivedDrop] = []
    @Published private(set) var status: String?
    @Published private(set) var busy = false
    @Published private(set) var lastRefreshFailed = false

    private let client: RelayClient
    private let profiles: ProfileStore

    init(client: RelayClient = .shared, profiles: ProfileStore = .shared) {
        self.client = client
        self.profiles = profiles
    }

    func refresh() async {
        guard !busy else { return }
        guard let queue = profiles.dropQueue else {
            lastRefreshFailed = true
            status = "Drop-koden är ogiltig. Skapa en ny kod."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let envelopes = try await client.fetch(queue: queue)
            let code = profiles.profile.dropCode
            var added = 0
            for envelope in envelopes {
                guard !drops.contains(where: { $0.id == envelope.envelopeID }),
                      let text = DropEnvelope.open(envelope, code: code) else { continue }
                drops.insert(ReceivedDrop(id: envelope.envelopeID, text: text,
                                          receivedAt: Date(timeIntervalSince1970: envelope.createdAt)), at: 0)
                added += 1
            }
            lastRefreshFailed = false
            status = added == 0 ? "Inget nytt i inkorgen." : "Hämtade \(added) ny(a) anteckning(ar)."
        } catch {
            lastRefreshFailed = true
            status = (error as? LocalizedError)?.errorDescription ?? "Hämtningen misslyckades."
        }
    }

    func forget(_ drop: ReceivedDrop) {
        drops.removeAll { $0.id == drop.id }
    }

    /// Called from the lock and from the burn: received notes are RAM-only and go with them.
    func purge() {
        drops.removeAll()
        status = nil
        lastRefreshFailed = false
    }
}

