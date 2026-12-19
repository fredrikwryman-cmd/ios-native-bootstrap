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
    let sig: String

    var inboxQueue: RelayQueue { RelayQueue(queueId: inboxQueueId, fetchToken: inboxFetchToken) }
}

final class IdentityManager: ObservableObject {
    static var selfTestPeer: IdentityManager?
    static let shared = IdentityManager()
    private let service = "se.rabbitnotes.ios.identity.v1"
    private let dhAccount = "curve25519.dh.private"
    private let sigAccount = "ed25519.sig.private"
    private let nameKey = "rabbit.identity.displayName"

    @Published private(set) var displayName: String
    @Published private(set) var dhPrivateKey: Curve25519.KeyAgreement.PrivateKey
    @Published private(set) var sigPrivateKey: Curve25519.Signing.PrivateKey

    init(ephemeral: Bool = false) {
        if ephemeral {
            self.dhPrivateKey = Curve25519.KeyAgreement.PrivateKey()
            self.sigPrivateKey = Curve25519.Signing.PrivateKey()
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
        let payload = Self.bundlePayload(name: displayName, dhPub: dhB64, sigPub: sigB64, queue: inboxQueue)
        let signature = try sigPrivateKey.signature(for: payload)
        return PublicContactBundle(v: 2, name: displayName, dhPub: dhB64, sigPub: sigB64, inboxQueueId: inboxQueue.queueId, inboxFetchToken: inboxQueue.fetchToken, sig: signature.base64EncodedString())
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

    private static func bundlePayload(name: String, dhPub: String, sigPub: String, queue: RelayQueue) -> Data {
        Data("rabbit-id-v2|\(name)|\(dhPub)|\(sigPub)|\(queue.queueId)|\(queue.fetchToken)".utf8)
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
        let payload = bundlePayload(name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub, queue: bundle.inboxQueue)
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
        if !ephemeral {
            Self.deleteKeychain(service: service, account: dhAccount)
            Self.deleteKeychain(service: service, account: sigAccount)
            Self.saveKeychain(newDH.rawRepresentation, service: service, account: dhAccount)
            Self.saveKeychain(newSig.rawRepresentation, service: service, account: sigAccount)
            UserDefaults.standard.set(newAlias, forKey: nameKey)
        }
        dhPrivateKey = newDH; sigPrivateKey = newSig; displayName = newAlias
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
