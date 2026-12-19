import Foundation
import CryptoKit
import Security

// ETAPP 10: the bundle now also hands over the queue the sharer will listen on for this pairing.
// fetchToken is a secret, so an invite code is shown to one person and is not a public address.
struct PublicContactBundle: Codable, Equatable {
    let v: Int
    let name: String
    let dhPub: String
    let sigPub: String
    let inboxQueueId: String
    let inboxFetchToken: String
    /// ETAPP 15: the ML-KEM-768 encapsulation key, when this device has one. Optional on purpose: a
    /// bundle made before Etapp 15, or by a device whose OS has no ML-KEM, simply has no field here and
    /// still decodes and verifies. The signature covers it when it is present, so it cannot be added,
    /// removed or swapped on the way.
    let kemPub: String?
    let sig: String

    var inboxQueue: RelayQueue { RelayQueue(queueId: inboxQueueId, fetchToken: inboxFetchToken) }
}

final class IdentityManager: ObservableObject {
    static var selfTestPeer: IdentityManager?
    static let shared = IdentityManager()
    private let service = "se.rabbitnotes.ios.identity.v1"
    private let dhAccount = "curve25519.dh.private"
    private let sigAccount = "ed25519.sig.private"
    private let kemAccount = "mlkem768.seed"
    private let nameKey = "rabbit.identity.displayName"

    @Published private(set) var displayName: String
    @Published private(set) var dhPrivateKey: Curve25519.KeyAgreement.PrivateKey
    @Published private(set) var sigPrivateKey: Curve25519.Signing.PrivateKey
    /// ETAPP 15: the seed the ML-KEM decapsulation key is grown from, never the key itself. nil on a
    /// device whose OS has no ML-KEM, which is every device below iOS 26.
    @Published private(set) var kemSeed: Data?

    init(ephemeral: Bool = false) {
        if ephemeral {
            self.dhPrivateKey = Curve25519.KeyAgreement.PrivateKey()
            self.sigPrivateKey = Curve25519.Signing.PrivateKey()
            self.kemSeed = PostQuantumKEM.generate()?.seed
            self.displayName = Self.randomAlias()
            return
        }
        let saved = UserDefaults.standard.string(forKey: nameKey)
        let alias = (saved?.isEmpty == false) ? saved! : Self.randomAlias()
        UserDefaults.standard.set(alias, forKey: nameKey)
        self.displayName = alias

        if let dhData = Self.loadKeychain(service: service, account: dhAccount),
           let sigData = Self.loadKeychain(service: service, account: sigAccount),
           let dh = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: dhData),
           let sig = try? Curve25519.Signing.PrivateKey(rawRepresentation: sigData) {
            self.dhPrivateKey = dh
            self.sigPrivateKey = sig
        } else {
            let dh = Curve25519.KeyAgreement.PrivateKey()
            let sig = Curve25519.Signing.PrivateKey()
            Self.saveKeychain(dh.rawRepresentation, service: service, account: dhAccount)
            Self.saveKeychain(sig.rawRepresentation, service: service, account: sigAccount)
            self.dhPrivateKey = dh
            self.sigPrivateKey = sig
        }
        // ETAPP 15: an identity created before Etapp 15 has no seed stored. One is minted on the next
        // launch rather than forcing the user through a new pairing, so an upgraded app starts handing
        // out hybrid-capable bundles without touching the pairings it already has. Those keep the
        // classical root they were built on; the PQ half only ever enters at pairing time.
        if let stored = Self.loadKeychain(service: service, account: kemAccount),
           stored.count == PostQuantumKEM.seedBytes {
            self.kemSeed = stored
        } else if let fresh = PostQuantumKEM.generate() {
            Self.saveKeychain(fresh.seed, service: service, account: kemAccount)
            self.kemSeed = fresh.seed
        } else {
            self.kemSeed = nil
        }
    }

    /// The encapsulation key to publish, regrown from the seed. nil where there is no seed.
    var kemPublicBase64: String? {
        guard let kemSeed, let pub = PostQuantumKEM.publicKey(fromSeed: kemSeed) else { return nil }
        return pub.base64EncodedString()
    }

    func updateDisplayName(_ newName: String) {
        let trimmed = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        guard !trimmed.isEmpty else { return }
        displayName = trimmed
        UserDefaults.standard.set(trimmed, forKey: nameKey)
    }

    var ownFingerprint: String {
        let digest = SHA256.hash(data: dhPrivateKey.publicKey.rawRepresentation)
        return Self.formatDigits(Data(digest), groups: 4)
    }

    var recipientID: String {
        Self.deriveRecipientID(dhPubData: dhPrivateKey.publicKey.rawRepresentation, sigPubData: sigPrivateKey.publicKey.rawRepresentation)
    }

    static func deriveRecipientID(dhPubData: Data, sigPubData: Data) -> String {
        var combined = Data(capacity: dhPubData.count + sigPubData.count)
        combined.append(dhPubData)
        combined.append(sigPubData)
        return SHA256.hash(data: combined).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func publicBundle(inboxQueue: RelayQueue) throws -> PublicContactBundle {
        let dhB64 = dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let sigB64 = sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let kemB64 = kemPublicBase64
        let payload = Self.bundlePayload(name: displayName, dhPub: dhB64, sigPub: sigB64, queue: inboxQueue, kemPub: kemB64)
        let signature = try sigPrivateKey.signature(for: payload)
        return PublicContactBundle(v: 2, name: displayName, dhPub: dhB64, sigPub: sigB64, inboxQueueId: inboxQueue.queueId, inboxFetchToken: inboxQueue.fetchToken, kemPub: kemB64, sig: signature.base64EncodedString())
    }

    func inviteCode(inboxQueue: RelayQueue) -> String {
        guard let bundle = try? publicBundle(inboxQueue: inboxQueue),
              let json = try? JSONEncoder().encode(bundle) else { return "" }
        return Self.base64URLEncode(json)
    }

    func inviteURL(inboxQueue: RelayQueue) -> URL? {
        let code = inviteCode(inboxQueue: inboxQueue)
        return code.isEmpty ? nil : URL(string: "rabbit://contact?d=\(code)")
    }

    /// ETAPP 15: the KEM key is appended only when there is one, so a bundle without it signs exactly
    /// the bytes Etapp 10 signed and old codes keep verifying. With one, the field is inside the
    /// signature, which is what stops anyone stripping it to force a classical pairing.
    private static func bundlePayload(name: String, dhPub: String, sigPub: String, queue: RelayQueue, kemPub: String?) -> Data {
        var text = "rabbit-id-v2|\(name)|\(dhPub)|\(sigPub)|\(queue.queueId)|\(queue.fetchToken)"
        if let kemPub { text += "|kem|\(kemPub)" }
        return Data(text.utf8)
    }

    static func verifyAndDecode(_ rawInput: String) -> PublicContactBundle? {
        var token = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: token),
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let d = comps.queryItems?.first(where: { $0.name == "d" })?.value {
            token = d
        }
        guard let data = base64URLDecode(token),
              let bundle = try? JSONDecoder().decode(PublicContactBundle.self, from: data),
              bundle.v == 2, !bundle.name.isEmpty, bundle.inboxQueue.isConsistent,
              let sigPubData = Data(base64Encoded: bundle.sigPub),
              let dhPubData = Data(base64Encoded: bundle.dhPub),
              let sigData = Data(base64Encoded: bundle.sig),
              dhPubData.count == 32, sigPubData.count == 32,
              let sigPub = try? Curve25519.Signing.PublicKey(rawRepresentation: sigPubData) else { return nil }
        // A KEM field of the wrong length is a malformed bundle, not a bundle without one: refusing it
        // outright is what keeps "absent" meaning absent.
        if bundle.kemPub != nil, PostQuantumKEM.publicKeyData(fromBase64: bundle.kemPub) == nil { return nil }
        let payload = bundlePayload(name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub, queue: bundle.inboxQueue, kemPub: bundle.kemPub)
        return sigPub.isValidSignature(sigData, for: payload) ? bundle : nil
    }

    func safetyNumber(with peerDHPub: Data) -> String {
        let mine = dhPrivateKey.publicKey.rawRepresentation
        let ordered = mine.lexicographicallyPrecedes(peerDHPub) ? (mine + peerDHPub) : (peerDHPub + mine)
        let digest = SHA256.hash(data: ordered)
        return Self.formatDigits(Data(digest), groups: 6)
    }

    func burnIdentity(ephemeral: Bool = false) {
        let newDH = Curve25519.KeyAgreement.PrivateKey()
        let newSig = Curve25519.Signing.PrivateKey()
        let newAlias = Self.randomAlias()
        // ETAPP 15: the decapsulation key is identity too. Leaving it behind would let anyone holding an
        // old invite code encapsulate to a key this device still answers with, which is precisely the
        // link a burn is meant to cut.
        let newKem = PostQuantumKEM.generate()
        if !ephemeral {
            Self.deleteKeychain(service: service, account: dhAccount)
            Self.deleteKeychain(service: service, account: sigAccount)
            Self.deleteKeychain(service: service, account: kemAccount)
            Self.saveKeychain(newDH.rawRepresentation, service: service, account: dhAccount)
            Self.saveKeychain(newSig.rawRepresentation, service: service, account: sigAccount)
            if let newKem { Self.saveKeychain(newKem.seed, service: service, account: kemAccount) }
            UserDefaults.standard.set(newAlias, forKey: nameKey)
        }
        // Zeroized in place: a copy would share the buffer only until it was written to, so wiping a
        // copy would wipe the copy and leave the original sitting in memory.
        if kemSeed != nil { kemSeed!.resetBytes(in: 0..<kemSeed!.count) }
        dhPrivateKey = newDH; sigPrivateKey = newSig; displayName = newAlias; kemSeed = newKem?.seed
    }

    private static func formatDigits(_ data: Data, groups: Int) -> String {
        let digits = data.map { String(format: "%03d", Int($0)) }.joined()
        let chars = Array(digits.prefix(groups * 5))
        return stride(from: 0, to: chars.count, by: 5).map { String(chars[$0..<min($0 + 5, chars.count)]) }.joined(separator: " ")
    }

    private static func randomAlias() -> String {
        let prefixes = ["Nord", "Vind", "Kestrel", "Skugga", "Orkan", "Fjord", "Granit", "Lodjur"]
        return "\(prefixes.randomElement() ?? "Nord")-\(Int.random(in: 10...99))"
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ str: String) -> Data? {
        var b64 = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: b64)
    }

    private static func saveKeychain(_ data: Data, service: String, account: String) {
        deleteKeychain(service: service, account: account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable as String: false]
        SecItemAdd(q as CFDictionary, nil)
    }

    private static func loadKeychain(service: String, account: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var res: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &res) == errSecSuccess ? (res as? Data) : nil
    }

    private static func deleteKeychain(service: String, account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
    }
}
