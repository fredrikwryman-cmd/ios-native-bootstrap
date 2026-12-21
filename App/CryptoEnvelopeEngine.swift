import Foundation
import CryptoKit
import AVFoundation
import Security

// ETAPP 10: pairwise one-way queues. There are no global user IDs any more. A queue is addressed by
// queueId = hex(SHA-256("rabbit-queue-v1" || fetchToken)) where fetchToken is 32 random bytes held
// only by the queue's reader. Deriving the id from the token means the relay stores no authentication
// material, there is nothing to register, and nobody can claim a queue ahead of its owner.
struct RelayQueue: Codable, Equatable {
    let queueId: String
    let fetchToken: String          // base64, 32 bytes

    static let domain = "rabbit-queue-v1"

    static func create() -> RelayQueue? {
        var raw = Data(count: 32)
        let status = raw.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buf.count, base)
        }
        guard status == errSecSuccess else { return nil }
        let token = raw.base64EncodedString()
        raw.resetBytes(in: 0..<raw.count)
        guard let id = queueId(forToken: token) else { return nil }
        return RelayQueue(queueId: id, fetchToken: token)
    }

    static func queueId(forToken token: String) -> String? {
        guard let raw = Data(base64Encoded: token), raw.count == 32 else { return nil }
        var combined = Data(domain.utf8)
        combined.append(raw)
        return SHA256.hash(data: combined).map { String(format: "%02x", $0) }.joined()
    }

    var isConsistent: Bool { Self.queueId(forToken: fetchToken) == queueId }
}

// ETAPP 10: nothing on the wire identifies either party. The sender's keys and signature moved inside
// the sealed payload, so the relay cannot tell who is talking to whom even if it keeps every envelope.
struct EncryptedEnvelope: Codable, Equatable {
    let v: Int
    let envelopeID: String
    let kind: String
    let ephemeralPub: String
    let ciphertext: String
    let createdAt: TimeInterval
}

struct DecryptedPayload: Equatable {
    let envelopeID: String
    let kind: String
    let senderDHPub: String
    let senderSigPub: String
    let text: String?
    let audioSamples: [Float]?
    let sampleRate: Double?
    let voiceProfile: String?
    let replyQueue: RelayQueue?      // set on an introduction envelope
    let ratchetPub: String?          // ETAPP 11: set on an introduction envelope
    let kemCiphertext: String?       // ETAPP 15: set on an introduction that carries the PQ half
    let createdAt: TimeInterval
}

// ETAPP 09: fixed packet padding. Before anything is sealed the payload is wrapped in a frame that is
// padded to one of exactly two sizes, so the relay and anyone watching the network see only two possible
// envelope sizes and can no longer tell a one-word message from a full one.
//
//   [1 byte version = 0x02][2 bytes big-endian uint16 payloadLength][payload][random padding]
//
// The two sizes are measured on the wire, where ChaChaPoly has already added its 12-byte nonce and
// 16-byte tag, so the padded frame itself is 28 bytes smaller than the bucket it ends up in.
enum PaddedEnvelopeFrame {
    static let version: UInt8 = 0x02
    static let headerBytes = 3
    static let sealOverheadBytes = 28                 // ChaChaPoly: 12-byte nonce + 16-byte tag
    static let wireSizes = [4096, 65536]              // text bucket, voice/media bucket

    // What the padded frame must measure for the sealed result to land exactly on a bucket.
    static let frameSizes = wireSizes.map { $0 - sealOverheadBytes }          // 4068, 65508
    static let maxPayloadBytes = (frameSizes.last ?? 0) - headerBytes         // 65505

    enum FrameError: Error { case payloadTooLarge, malformedFrame }

    // Pads into the smallest bucket the payload fits in. The caller owns the returned buffer and must
    // zeroize it as soon as it has been sealed.
    static func pad(_ payload: Data) throws -> Data {
        guard let frameSize = frameSizes.first(where: { payload.count + headerBytes <= $0 }) else {
            throw FrameError.payloadTooLarge
        }
        let length = UInt16(payload.count)
        var frame = Data(capacity: frameSize)
        frame.append(version)
        frame.append(UInt8(truncatingIfNeeded: length >> 8))
        frame.append(UInt8(truncatingIfNeeded: length))
        frame.append(payload)
        let paddingBytes = frameSize - frame.count
        if paddingBytes > 0 {
            var padding = Data(count: paddingBytes)
            let status = padding.withUnsafeMutableBytes { buf -> Int32 in
                guard let base = buf.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, buf.count, base)
            }
            guard status == errSecSuccess else {
                padding.resetBytes(in: 0..<padding.count)
                throw FrameError.malformedFrame
            }
            frame.append(padding)
            padding.resetBytes(in: 0..<padding.count)
        }
        guard frame.count == frameSize else { throw FrameError.malformedFrame }
        return frame
    }

    // Validates the version, reads the declared length and throws the padding away.
    static func unpad(_ frame: Data) throws -> Data {
        guard frameSizes.contains(frame.count) else { throw FrameError.malformedFrame }
        let bytes = [UInt8](frame)
        guard bytes[0] == version else { throw FrameError.malformedFrame }
        let length = Int(bytes[1]) << 8 | Int(bytes[2])
        guard headerBytes + length <= frame.count else { throw FrameError.malformedFrame }
        return Data(bytes[headerBytes..<(headerBytes + length)])
    }
}

// The payload inside the padded frame: a length-prefixed header carrying the sender's identity and
// signature, followed by the message itself.
//
//   [2 bytes big-endian uint16 headerLength][header JSON][message JSON]
//
// The signature covers the envelope's own fields, the queue it is addressed to and a digest of the
// message bytes, so an envelope cannot be replayed into another queue or have its message swapped.
enum SignedPayloadFrame {
    static let prefixBytes = 2
    enum FrameError: Error { case malformed, headerTooLarge }

    static func pack(header: Data, message: Data) throws -> Data {
        guard header.count <= Int(UInt16.max) else { throw FrameError.headerTooLarge }
        var out = Data(capacity: prefixBytes + header.count + message.count)
        out.append(UInt8(truncatingIfNeeded: UInt16(header.count) >> 8))
        out.append(UInt8(truncatingIfNeeded: UInt16(header.count)))
        out.append(header)
        out.append(message)
        return out
    }

    static func unpack(_ payload: Data) throws -> (header: Data, message: Data) {
        let bytes = [UInt8](payload)
        guard bytes.count > prefixBytes else { throw FrameError.malformed }
        let headerLength = Int(bytes[0]) << 8 | Int(bytes[1])
        let messageStart = prefixBytes + headerLength
        guard headerLength > 0, messageStart <= bytes.count else { throw FrameError.malformed }
        return (Data(bytes[prefixBytes..<messageStart]), Data(bytes[messageStart...]))
    }
}

// ===================== ETAPP 11: forward secrecy per kuvert =====================
//
// A Double Ratchet per contact. Two ratchets run over one pairing: a symmetric chain that advances once
// per message, and a Diffie-Hellman ratchet that advances once per change of direction.
//
// The chain gives forward secrecy. The key that opens a message is derived, used and destroyed, and the
// state left behind on the device cannot reproduce it, so seizing a phone reveals nothing about what it
// already sent or received. The DH ratchet gives post-compromise security: once the peer contributes a
// key the attacker never saw, the conversation is out of reach again.
//
// Root advancement is strictly alternating, and both devices replay the same sequence from the same
// starting value, so neither side ever has to guess how far the other has come:
//
//   at pairing   initiator: send step 1
//                responder: recv step 1, rotate own key, send step 2
//   afterwards   whoever receives a new peer key does: recv step n, rotate own key, send step n+1
//
// Everything below is pure: a step takes a state and returns a new one. Nothing is written to the
// Keychain until the envelope has actually been sealed or opened, which is what keeps a corrupt or
// hostile packet from destroying a working conversation.

/// Rides inside the outer ciphertext next to the sender's signed identity header, so the relay never
/// sees it. `pub` is the public half of the ratchet key driving the sender's current chain, `n` the
/// message number in that chain, `pn` the length of the sender's previous chain.
struct RatchetHeader: Codable, Equatable {
    let pub: String
    let n: Int
    let pn: Int
}

/// Everything needed to carry one conversation forward, and nothing that can reconstruct its past.
/// The four secret fields are the ones ETAPP 11 asks for; the rest is either bookkeeping or non-secret
/// binding material that ties the ratchet to this one pairing and this one direction.
struct RatchetState: Codable, Equatable {
    var myCurrentDHPrivate: Data          // raw 32; the key whose public half the peer is using now
    var myNextDHPrivate: Data             // raw 32; pre-generated, becomes current at the next rotation
    var peerCurrentDHPublic: Data         // raw 32; empty until the responder has seen the introduction
    var rootChainKey: Data                // raw 32
    var sendChainKey: Data?               // raw 32
    var recvChainKey: Data?               // raw 32
    var sendCount: Int
    var recvCount: Int
    var previousSendCount: Int
    let sendQueueId: String               // not secret: the queue this side writes to
    let recvQueueId: String               // not secret: the queue this side reads from
    let localSigPub: String               // not secret: this side's Ed25519 identity
    let peerSigPub: String                // not secret: the peer's Ed25519 identity

    mutating func zeroize() {
        myCurrentDHPrivate.resetBytes(in: 0..<myCurrentDHPrivate.count)
        myNextDHPrivate.resetBytes(in: 0..<myNextDHPrivate.count)
        rootChainKey.resetBytes(in: 0..<rootChainKey.count)
        if sendChainKey != nil { sendChainKey!.resetBytes(in: 0..<sendChainKey!.count) }
        if recvChainKey != nil { recvChainKey!.resetBytes(in: 0..<recvChainKey!.count) }
    }
}

protocol RatchetStorage: AnyObject {
    func loadState(_ key: String) -> RatchetState?
    func saveState(_ state: RatchetState, for key: String)
    func deleteState(_ key: String)
    /// Removes every state this store holds, not just the ones a known contact points at. A burn has
    /// to reach an orphaned state left behind by a contact that was deleted earlier.
    func wipeAll()
}

/// Device-only, after first unlock, never synchronised to iCloud: the same protection the identity keys
/// and the contact list already use.
final class KeychainRatchetStorage: RatchetStorage {
    static let shared = KeychainRatchetStorage()
    private let service = "se.rabbitnotes.ios.ratchet.v1"

    func loadState(_ key: String) -> RatchetState? {
        var res: AnyObject?
        guard SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: key, kSecReturnData as String: true,
                                   kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &res) == errSecSuccess,
              let data = res as? Data else { return nil }
        return try? JSONDecoder().decode(RatchetState.self, from: data)
    }

    func saveState(_ state: RatchetState, for key: String) {
        guard var data = try? JSONEncoder().encode(state) else { return }
        defer { data.resetBytes(in: 0..<data.count) }
        deleteState(key)
        SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                    kSecAttrAccount as String: key, kSecValueData as String: data,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                    kSecAttrSynchronizable as String: false] as CFDictionary, nil)
    }

    func deleteState(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: key] as CFDictionary)
    }

    func wipeAll() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service] as CFDictionary)
    }
}

/// Used by the test binaries, which run as plain command-line tools and have no Keychain of their own.
final class InMemoryRatchetStorage: RatchetStorage {
    private var states: [String: RatchetState] = [:]
    init() {}
    func loadState(_ key: String) -> RatchetState? { states[key] }
    func saveState(_ state: RatchetState, for key: String) { states[key] = state }
    func deleteState(_ key: String) { states.removeValue(forKey: key) }
    func wipeAll() { states.removeAll() }
    /// Only for tests: proves a recorded envelope cannot be opened again after the state moved on.
    func snapshot(_ key: String) -> RatchetState? { states[key] }
    func restore(_ state: RatchetState, for key: String) { states[key] = state }
}

/// One contact's ratchet, read and written as a unit. `commit` is called only after a seal or an open
/// has fully succeeded.
final class RatchetSession {
    let stateKey: String
    private let storage: RatchetStorage

    init(stateKey: String, storage: RatchetStorage = KeychainRatchetStorage.shared) {
        self.stateKey = stateKey
        self.storage = storage
    }

    func loadState() throws -> RatchetState {
        guard let state = storage.loadState(stateKey) else { throw DoubleRatchet.RatchetError.notInitialized }
        return state
    }

    func commit(_ state: RatchetState) { storage.saveState(state, for: stateKey) }
    func destroy() { storage.deleteState(stateKey) }
    var exists: Bool { storage.loadState(stateKey) != nil }
}

enum DoubleRatchet {
    /// A gap larger than this is treated as a broken conversation rather than something to catch up on.
    static let maxSkip = 256

    enum RatchetError: Error { case invalidKey, notInitialized, tooManySkipped, outOfOrder }

    // MARK: derivation

    /// Splits a 64-byte derivation into two 32-byte halves. The scratch buffer is copied out before it
    /// is wiped, deliberately via an array rather than a Data slice: a Data slice shares the buffer it
    /// was cut from, and wiping the original would silently hand back two all-zero keys that both sides
    /// would still agree on.
    private static func split64(_ key: SymmetricKey) -> (Data, Data) {
        var all = [UInt8](repeating: 0, count: 64)
        key.withUnsafeBytes { raw in for i in 0..<min(all.count, raw.count) { all[i] = raw[i] } }
        defer { for i in 0..<all.count { all[i] = 0 } }
        let first = Data(all[0..<32]), second = Data(all[32..<64])
        precondition(first.count == 32 && second.count == 32, "HKDF must yield 64 bytes")
        return (first, second)
    }

    /// The direction label. Both devices compute the same bytes for the same direction, because a
    /// direction is named by the queue it travels over plus the identity of whoever writes to it. The
    /// two directions of a pair therefore never derive the same key, not even in the local self-test
    /// where both ends share one queue.
    private static func label(queueId: String, senderSigPub: String) -> Data {
        Data("rabbit-ratchet-v1|dir|\(queueId)|\(senderSigPub)".utf8)
    }
    static func sendLabel(_ s: RatchetState) -> Data { label(queueId: s.sendQueueId, senderSigPub: s.localSigPub) }
    static func recvLabel(_ s: RatchetState) -> Data { label(queueId: s.recvQueueId, senderSigPub: s.peerSigPub) }

    private static func agree(privateRaw: Data, publicRaw: Data) throws -> Data {
        guard privateRaw.count == 32, publicRaw.count == 32,
              let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateRaw),
              let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicRaw),
              let secret = try? priv.sharedSecretFromKeyAgreement(with: pub) else { throw RatchetError.invalidKey }
        return secret.withUnsafeBytes { Data($0) }
    }

    /// One turn of the DH ratchet: a fresh shared secret folded into the root, yielding the next root
    /// and the chain key for one direction.
    private static func rootStep(root: Data, dh: Data, direction: Data) -> (root: Data, chain: Data) {
        var info = Data("rabbit-ratchet-v1|root|".utf8); info.append(direction)
        return split64(HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: dh),
                                              salt: root, info: info, outputByteCount: 64))
    }

    /// One turn of the symmetric ratchet: the message key for `counter` plus the chain key that replaces
    /// the one used here. The old chain key is dropped by the caller, so this step is irreversible.
    private static func chainStep(chain: Data, direction: Data, counter: Int) -> (message: Data, chain: Data) {
        var info = Data("rabbit-ratchet-v1|chain|".utf8)
        info.append(direction); info.append(Data("|\(counter)".utf8))
        return split64(HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: chain),
                                              salt: Data("rabbit-ratchet-v1|chain".utf8),
                                              info: info, outputByteCount: 64))
    }

    static func publicKeyBase64(ofPrivate raw: Data) throws -> String {
        guard raw.count == 32, let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) else {
            throw RatchetError.invalidKey
        }
        return priv.publicKey.rawRepresentation.base64EncodedString()
    }

    // MARK: pairing

    /// The pairing's starting root. Identical on both devices: the identity-key agreement, bound to the
    /// pair's two queues in a fixed order so the result does not depend on who plays which role.
    ///
    /// ETAPP 15: when both sides could do ML-KEM, the encapsulated secret is concatenated onto the
    /// X25519 secret and the pair becomes the HKDF's input together. Breaking one of the two leaves the
    /// input unknown, which is the property the whole hybrid exists for. The two modes are separated in
    /// the HKDF's own domain string, so a classical root and a hybrid root can never collide and a
    /// stripped PQ half can never be mistaken for a pairing that never had one: the sides would simply
    /// derive different roots and nothing would decrypt.
    static func pairingRoot(identityDHPrivate: Data, peerIdentityDHPublic: Data, queueA: String, queueB: String, pqSecret: Data? = nil) throws -> Data {
        var secret = try agree(privateRaw: identityDHPrivate, publicRaw: peerIdentityDHPublic)
        defer { secret.resetBytes(in: 0..<secret.count) }
        var material = secret
        defer { material.resetBytes(in: 0..<material.count) }
        var domain = "rabbit-ratchet-v1"
        if let pqSecret {
            guard pqSecret.count == PostQuantumKEM.secretBytes else { throw RatchetError.invalidKey }
            material.append(pqSecret)
            domain = "rabbit-ratchet-v2|pq"
        }
        let ordered = queueA < queueB ? "\(queueA)|\(queueB)" : "\(queueB)|\(queueA)"
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                                      salt: Data("\(domain)|pairing".utf8),
                                      info: Data("\(domain)|pairing|\(ordered)".utf8),
                                      outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    /// The side that scans the QR code. It already knows the sharer's identity key from the bundle and
    /// uses it as the sharer's first ratchet key, generates its own, and takes send step 1 straight
    /// away so both devices stand at a known point before the first message.
    /// Returns the state, the ratchet public key to publish in the introduction, and the post-quantum
    /// ciphertext to publish alongside it when there was an encapsulation key to use.
    ///
    /// ETAPP 15: the PQ half is attempted whenever the bundle carried a key and this device has ML-KEM.
    /// If either is missing the pairing is classical, and the introduction then carries no ciphertext,
    /// which is how the other side learns the same thing without a negotiation anyone could tamper with.
    /// A key that is present but unusable is an error rather than a quiet fallback.
    static func initiate(identityDHPrivate: Data, localSigPub: String,
                         peerIdentityDHPublic: Data, peerSigPub: String,
                         peerKemPublic: Data? = nil,
                         sendQueueId: String, recvQueueId: String) throws -> (state: RatchetState, announce: String, kemCiphertext: String?) {
        let mine = Curve25519.KeyAgreement.PrivateKey()
        let next = Curve25519.KeyAgreement.PrivateKey()
        var pqSecret: Data? = nil
        var kemCiphertext: String? = nil
        if let peerKemPublic, PostQuantumKEM.isAvailable {
            let encapsulated = try PostQuantumKEM.encapsulate(toPublicKey: peerKemPublic)
            pqSecret = encapsulated.secret
            kemCiphertext = encapsulated.ciphertext.base64EncodedString()
        }
        defer { if pqSecret != nil { pqSecret!.resetBytes(in: 0..<pqSecret!.count) } }
        var state = RatchetState(
            myCurrentDHPrivate: mine.rawRepresentation, myNextDHPrivate: next.rawRepresentation,
            peerCurrentDHPublic: peerIdentityDHPublic,
            rootChainKey: try pairingRoot(identityDHPrivate: identityDHPrivate, peerIdentityDHPublic: peerIdentityDHPublic,
                                          queueA: sendQueueId, queueB: recvQueueId, pqSecret: pqSecret),
            sendChainKey: nil, recvChainKey: nil, sendCount: 0, recvCount: 0, previousSendCount: 0,
            sendQueueId: sendQueueId, recvQueueId: recvQueueId, localSigPub: localSigPub, peerSigPub: peerSigPub)
        var dh = try agree(privateRaw: state.myCurrentDHPrivate, publicRaw: state.peerCurrentDHPublic)
        defer { dh.resetBytes(in: 0..<dh.count) }
        let step = rootStep(root: state.rootChainKey, dh: dh, direction: sendLabel(state))
        state.rootChainKey.resetBytes(in: 0..<state.rootChainKey.count)
        state.rootChainKey = step.root
        state.sendChainKey = step.chain
        return (state, mine.publicKey.rawRepresentation.base64EncodedString(), kemCiphertext)
    }

    /// The side that shared the QR code, once the introduction has told it which key the other side
    /// chose. It replays recv step 1 against its own identity key, then rotates that key out and takes
    /// send step 2, which is what lets it answer immediately.
    ///
    /// ETAPP 15: a ciphertext in the introduction means the scanner used this device's encapsulation
    /// key, so the same secret is recovered here with the seed that key grew from. Decapsulation that
    /// fails throws: a pairing that was meant to be hybrid is abandoned rather than completed as a
    /// classical one, because completing it would be a downgrade carried out on an attacker's behalf.
    static func respond(identityDHPrivate: Data, localSigPub: String,
                        peerIdentityDHPublic: Data, peerSigPub: String,
                        peerRatchetPublic: Data,
                        kemCiphertext: Data? = nil, kemSeed: Data? = nil,
                        sendQueueId: String, recvQueueId: String) throws -> RatchetState {
        let next = Curve25519.KeyAgreement.PrivateKey()
        var pqSecret: Data? = nil
        if let kemCiphertext {
            guard let kemSeed else { throw PostQuantumKEM.KEMError.decapsulationFailed }
            pqSecret = try PostQuantumKEM.decapsulate(kemCiphertext, seed: kemSeed)
        }
        defer { if pqSecret != nil { pqSecret!.resetBytes(in: 0..<pqSecret!.count) } }
        var state = RatchetState(
            myCurrentDHPrivate: identityDHPrivate, myNextDHPrivate: next.rawRepresentation,
            peerCurrentDHPublic: peerRatchetPublic,
            rootChainKey: try pairingRoot(identityDHPrivate: identityDHPrivate, peerIdentityDHPublic: peerIdentityDHPublic,
                                          queueA: sendQueueId, queueB: recvQueueId, pqSecret: pqSecret),
            sendChainKey: nil, recvChainKey: nil, sendCount: 0, recvCount: 0, previousSendCount: 0,
            sendQueueId: sendQueueId, recvQueueId: recvQueueId, localSigPub: localSigPub, peerSigPub: peerSigPub)

        var dhIn = try agree(privateRaw: state.myCurrentDHPrivate, publicRaw: state.peerCurrentDHPublic)
        defer { dhIn.resetBytes(in: 0..<dhIn.count) }
        let incoming = rootStep(root: state.rootChainKey, dh: dhIn, direction: recvLabel(state))
        state.rootChainKey.resetBytes(in: 0..<state.rootChainKey.count)
        state.rootChainKey = incoming.root
        state.recvChainKey = incoming.chain
        state.recvCount = 0
        try rotateAndOpenSendChain(&state)
        return state
    }

    // MARK: steps

    /// Retires the current private key, promotes the pre-generated one, generates the next, and derives
    /// the sending chain from a DH the peer has just contributed to. The retired key is zeroized and
    /// then replaced in the stored record, so the state that remains cannot reproduce the chain it
    /// protected. (Swift copies a Data buffer that is still referenced elsewhere rather than clearing
    /// it, which is exactly why the long-lived identity key survives the responder's first rotation.)
    private static func rotateAndOpenSendChain(_ state: inout RatchetState) throws {
        let promoted = state.myNextDHPrivate
        let fresh = Curve25519.KeyAgreement.PrivateKey()
        state.myCurrentDHPrivate.resetBytes(in: 0..<state.myCurrentDHPrivate.count)
        state.myCurrentDHPrivate = promoted
        state.myNextDHPrivate = fresh.rawRepresentation

        var dh = try agree(privateRaw: state.myCurrentDHPrivate, publicRaw: state.peerCurrentDHPublic)
        defer { dh.resetBytes(in: 0..<dh.count) }
        let step = rootStep(root: state.rootChainKey, dh: dh, direction: sendLabel(state))
        state.rootChainKey.resetBytes(in: 0..<state.rootChainKey.count)
        state.rootChainKey = step.root
        if state.sendChainKey != nil { state.sendChainKey!.resetBytes(in: 0..<state.sendChainKey!.count) }
        state.sendChainKey = step.chain
        state.previousSendCount = state.sendCount
        state.sendCount = 0
    }

    /// Walks the receiving chain forward without keeping anything. A message that was never fetched is
    /// lost for good rather than parked as a stored key, which is the stricter reading of forward
    /// secrecy and the one ETAPP 11 asks for.
    private static func skipReceive(_ state: inout RatchetState, upTo counter: Int) throws {
        guard counter >= state.recvCount else { throw RatchetError.outOfOrder }
        guard counter - state.recvCount <= maxSkip else { throw RatchetError.tooManySkipped }
        while state.recvCount < counter {
            guard let ck = state.recvChainKey else { throw RatchetError.notInitialized }
            let step = chainStep(chain: ck, direction: recvLabel(state), counter: state.recvCount)
            var burned = step.message
            burned.resetBytes(in: 0..<burned.count)
            state.recvChainKey!.resetBytes(in: 0..<state.recvChainKey!.count)
            state.recvChainKey = step.chain
            state.recvCount += 1
        }
    }

    /// Derives the key for the next outgoing message. The returned state is not stored by this call:
    /// the caller commits it only after the envelope has been sealed.
    static func send(from state: RatchetState) throws -> (messageKey: Data, header: RatchetHeader, next: RatchetState) {
        var next = state
        guard let ck = next.sendChainKey else { throw RatchetError.notInitialized }
        let step = chainStep(chain: ck, direction: sendLabel(next), counter: next.sendCount)
        next.sendChainKey!.resetBytes(in: 0..<next.sendChainKey!.count)
        next.sendChainKey = step.chain
        let header = RatchetHeader(pub: try publicKeyBase64(ofPrivate: next.myCurrentDHPrivate),
                                   n: next.sendCount, pn: next.previousSendCount)
        next.sendCount += 1
        return (step.message, header, next)
    }

    /// Derives the key for one incoming message. A header naming a key we have not seen turns the DH
    /// ratchet: the old receiving chain is closed, a new one opens, and our own key is rotated so the
    /// next thing we send is already beyond anyone holding the old one. Nothing is stored here either.
    static func receive(into state: RatchetState, header: RatchetHeader) throws -> (messageKey: Data, next: RatchetState) {
        guard let peerPub = Data(base64Encoded: header.pub), peerPub.count == 32,
              header.n >= 0, header.pn >= 0 else { throw RatchetError.invalidKey }
        var next = state
        if peerPub != next.peerCurrentDHPublic {
            if next.recvChainKey != nil { try skipReceive(&next, upTo: header.pn) }
            next.peerCurrentDHPublic = peerPub
            var dh = try agree(privateRaw: next.myCurrentDHPrivate, publicRaw: peerPub)
            defer { dh.resetBytes(in: 0..<dh.count) }
            let step = rootStep(root: next.rootChainKey, dh: dh, direction: recvLabel(next))
            next.rootChainKey.resetBytes(in: 0..<next.rootChainKey.count)
            next.rootChainKey = step.root
            if next.recvChainKey != nil { next.recvChainKey!.resetBytes(in: 0..<next.recvChainKey!.count) }
            next.recvChainKey = step.chain
            next.recvCount = 0
            try rotateAndOpenSendChain(&next)
        }
        try skipReceive(&next, upTo: header.n)
        guard let ck = next.recvChainKey else { throw RatchetError.notInitialized }
        let step = chainStep(chain: ck, direction: recvLabel(next), counter: next.recvCount)
        next.recvChainKey!.resetBytes(in: 0..<next.recvChainKey!.count)
        next.recvChainKey = step.chain
        next.recvCount += 1
        return (step.message, next)
    }
}

/// ETAPP 14: what a system notice may say, and nothing else. A notice is a token out of this closed
/// list, never free text, so a peer cannot use one to put words of their own choosing into the other
/// side's chat flow. The wording the user reads is chosen locally from the token.
enum SystemNotice: String, CaseIterable, Equatable {
    case screenshot
    /// ETAPP 17: motparten skriver. Går samma ratchetade väg som allt annat, så att den som lyssnar på
    /// ledningen inte kan skilja "skriver" från ett meddelande annat än på storleken — och storleken är
    /// redan utjämnad av de vadderade ramarna sedan Etapp 09.
    /// Notisen ritas inte som en rad i flödet: den är ett tillstånd som ska synas och sedan vara
    /// borta, inte en händelse att läsa. Sidan avgör det, eftersom det är sidan som ritar chatten.
    case typing
}

/// In-memory AAC-LC for already voice-protected samples. The encrypted inner message carries
/// packet lengths and encoder metadata; the relay still sees exactly the existing padded buckets.
private struct CompactVoice: Codable {
    static let rate = 24_000.0
    static let maxBytes = 44_000
    static let maxFrames = 24_000 * 120
    let bytes: Data
    let packetSizes: [Int]
    let cookie: Data?
    let frames: Int
    let leadingFrames: Int

    private static func formats() throws -> (AVAudioFormat, AVAudioFormat) {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let aac = AVAudioFormat(settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1
              ]) else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        return (pcm, aac)
    }

    static func encode(_ samples: [Float], rate sourceRate: Double) throws -> CompactVoice {
        let (pcm, aac) = try formats()
        guard let converter = AVAudioConverter(from: pcm, to: aac),
              converter.maximumOutputPacketSize > 0 else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        converter.bitRate = 24_000
        let frames = Int((Double(samples.count) * rate / sourceRate).rounded())
        guard frames > 0, frames <= maxFrames else { throw PaddedEnvelopeFrame.FrameError.payloadTooLarge }
        let maxPacket = converter.maximumOutputPacketSize
        let compressed = AVAudioCompressedBuffer(format: aac, packetCapacity: 32, maximumPacketSize: maxPacket)
        var cursor = 0
        var output = Data()
        var sizes: [Int] = []
        var finished = false
        // At most about 2,813 AAC packets for the existing 120 second recording bound.
        for _ in 0..<512 {
            compressed.packetCount = 0; compressed.byteLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: compressed, error: &conversionError) { requested, state in
                guard cursor < frames else { state.pointee = .endOfStream; return nil }
                let count = min(max(1, Int(requested)), frames - cursor)
                guard let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(count)),
                      let channel = input.floatChannelData?[0] else { state.pointee = .noDataNow; return nil }
                input.frameLength = AVAudioFrameCount(count)
                // Box-filter resampling preserves duration and removes high-frequency input before
                // the speech encoder. This happens only AFTER the authenticated audio gate.
                for i in 0..<count {
                    let start = min(samples.count - 1, Int(Double(cursor + i) * sourceRate / rate))
                    let end = min(samples.count, max(start + 1, Int(Double(cursor + i + 1) * sourceRate / rate)))
                    var sum: Float = 0
                    for j in start..<end { sum += samples[j] }
                    channel[i] = max(-1, min(1, sum / Float(end - start)))
                }
                cursor += count
                state.pointee = .haveData
                return input
            }
            guard conversionError == nil, status != .error else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
            if compressed.packetCount > 0 {
                guard let descriptions = compressed.packetDescriptions else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
                for i in 0..<Int(compressed.packetCount) {
                    let packet = descriptions[i]
                    let offset = Int(packet.mStartOffset), size = Int(packet.mDataByteSize)
                    guard offset >= 0, size > 0, offset + size <= Int(compressed.byteLength) else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
                    guard output.count + size <= maxBytes else { throw PaddedEnvelopeFrame.FrameError.payloadTooLarge }
                    output.append(compressed.data.assumingMemoryBound(to: UInt8.self).advanced(by: offset), count: size)
                    sizes.append(size)
                }
                memset(compressed.data, 0, Int(compressed.byteLength))
            }
            if status == .endOfStream { finished = true; break }
            if status == .inputRanDry { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        }
        guard finished, cursor == frames, !output.isEmpty else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        return CompactVoice(bytes: output, packetSizes: sizes, cookie: converter.magicCookie,
                            frames: frames, leadingFrames: Int(converter.primeInfo.leadingFrames))
    }

    func decode() throws -> [Float] {
        let (pcm, aac) = try Self.formats()
        guard frames > 0, frames <= Self.maxFrames, (0...8192).contains(leadingFrames),
              !bytes.isEmpty, bytes.count <= Self.maxBytes, !packetSizes.isEmpty, packetSizes.count <= 3000,
              packetSizes.allSatisfy({ (1...8192).contains($0) }),
              packetSizes.reduce(0, +) == bytes.count, (cookie?.count ?? 0) <= 1024,
              let converter = AVAudioConverter(from: aac, to: pcm),
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 4096),
              let maxPacket = packetSizes.max() else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        if let cookie { converter.magicCookie = cookie }
        var packetIndex = 0, byteIndex = 0
        var samples: [Float] = []
        var finished = false
        for _ in 0..<1024 {
            output.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, state in
                guard packetIndex < packetSizes.count else { state.pointee = .endOfStream; return nil }
                let count = min(32, max(1, Int(requested)), packetSizes.count - packetIndex)
                let input = AVAudioCompressedBuffer(format: aac, packetCapacity: AVAudioPacketCount(count), maximumPacketSize: maxPacket)
                guard let desc = input.packetDescriptions else { state.pointee = .noDataNow; return nil }
                var offset = 0
                bytes.withUnsafeBytes { raw in
                    for i in 0..<count {
                        let size = packetSizes[packetIndex + i]
                        input.data.advanced(by: offset).copyMemory(from: raw.baseAddress!.advanced(by: byteIndex + offset), byteCount: size)
                        desc[i] = AudioStreamPacketDescription(mStartOffset: Int64(offset), mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
                        offset += size
                    }
                }
                input.packetCount = AVAudioPacketCount(count); input.byteLength = UInt32(offset)
                packetIndex += count; byteIndex += offset
                state.pointee = .haveData
                return input
            }
            guard conversionError == nil, status != .error, let channel = output.floatChannelData?[0] else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
            for i in 0..<Int(output.frameLength) {
                guard channel[i].isFinite else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
                samples.append(max(-1, min(1, channel[i])))
            }
            guard samples.count <= frames + leadingFrames + 8192 else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
            if status == .endOfStream { finished = true; break }
            if status == .inputRanDry { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        }
        guard finished, packetIndex == packetSizes.count, samples.count >= frames else { throw CryptoEnvelopeEngine.EnvelopeError.invalidPayload }
        // Some platform converters remove priming themselves. Only trim as much as actually exists.
        let skip = min(leadingFrames, samples.count - frames)
        let result = Array(samples[skip..<(skip + frames)])
        for i in samples.indices { samples[i] = 0 }
        return result
    }
}

final class CryptoEnvelopeEngine {
    enum EnvelopeError: Error { case invalidRecipientKey, invalidSignature, recipientMismatch, corruptedCiphertext, invalidPayload }
    private struct InnerMessage: Codable {
        let kind: String
        let text: String?
        let pcm16Base64: String?
        let sampleRate: Double?
        let voiceProfile: String?
        let replyQueueId: String?
        let replyFetchToken: String?
        let ratchetPub: String?
        // ETAPP 15: only an introduction carries this, and only when both sides can do ML-KEM.
        let kemCiphertext: String?
        var compactVoice: CompactVoice? = nil // optional: legacy PCM messages still decode
    }
    // ETAPP 11: `ratchet` is absent only on an introduction. Every other envelope carries one, and the
    // signature covers it, so the format cannot be downgraded to the unratcheted Etapp 10 shape.
    private struct SignedHeader: Codable {
        let senderDHPub: String; let senderSigPub: String; let signature: String
        let ratchet: RatchetHeader?
    }

    static func sealText(_ text: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared, ratchet: RatchetSession?) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "text", text: text, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: nil, replyFetchToken: nil, ratchetPub: nil, kemCiphertext: nil)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: ratchet)
    }

    // ETAPP 14: a system notice travels as an ordinary text envelope, exactly like an introduction, so
    // the relay cannot tell a notice from a message, and it is ratcheted like everything else.
    static func sealSystem(_ notice: SystemNotice, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared, ratchet: RatchetSession?) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "system", text: notice.rawValue, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: nil, replyFetchToken: nil, ratchetPub: nil, kemCiphertext: nil)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: ratchet)
    }

    // ETAPP 10: the introduction a scanner sends back so the sharer learns which queue to answer on.
    // It travels as an ordinary text envelope, so the relay cannot tell an introduction from a message.
    // ETAPP 11: the introduction also publishes the ratchet key the scanner chose, which is what lets the
    // sharer replay the same first ratchet step. It is the one envelope that is not itself ratcheted:
    // nothing of the conversation is in it yet, and there is no shared chain to encrypt it under.
    /// ETAPP 15: the introduction is also where the post-quantum ciphertext travels, when the scanner
    /// had an encapsulation key to work with. Its presence is what tells the sharer which root to derive,
    /// so the two sides never have to negotiate the mode in the clear.
    static func sealIntroduction(replyQueue: RelayQueue, ratchetPublicBase64: String, kemCiphertextBase64: String? = nil, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        // text carries the sender's display name, so the other side can show a name instead of a placeholder.
        let inner = InnerMessage(kind: "intro", text: sender.displayName, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: replyQueue.queueId, replyFetchToken: replyQueue.fetchToken, ratchetPub: ratchetPublicBase64, kemCiphertext: kemCiphertextBase64)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: nil)
    }

    /// ETAPP 15: a dummy envelope. It looks like every other envelope the relay ever sees: outer kind
    /// "text", the same signed header, the same smallest padding bucket. It is deliberately not
    /// ratcheted, because noise must not move the conversation's key material: a dummy that consumed a
    /// ratchet step would let an observer who can count packets infer how much of the chain was spent on
    /// nothing, and would make the state a function of how long the app sat idle.
    static func sealCover(toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "cover", text: CoverTraffic.marker, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: nil, replyFetchToken: nil, ratchetPub: nil, kemCiphertext: nil)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: nil)
    }

    static func sealVoice(samples: [Float], sampleRate: Double, profile: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared, ratchet: RatchetSession?) throws -> EncryptedEnvelope {
        guard !samples.isEmpty, (8_000...192_000).contains(sampleRate),
              samples.count <= 48_000 * 120, samples.allSatisfy({ $0.isFinite }) else { throw EnvelopeError.invalidPayload }
        // Keep the legacy PCM wire format for tiny clips. Longer clips use Apple's speech-suitable
        // AAC-LC encoder before entering exactly the same signed, ratcheted, padded E2EE path.
        if samples.count > 20_000 {
            let compressed = try CompactVoice.encode(samples, rate: sampleRate)
            let inner = InnerMessage(kind: "voice", text: nil, pcm16Base64: nil, sampleRate: CompactVoice.rate, voiceProfile: profile, replyQueueId: nil, replyFetchToken: nil, ratchetPub: nil, kemCiphertext: nil, compactVoice: compressed)
            return try seal(inner: inner, kind: "voice", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: ratchet)
        }
        var pcm16 = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var intVal = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &intVal) { pcm16.append(contentsOf: $0) }
        }
        let inner = InnerMessage(kind: "voice", text: nil, pcm16Base64: pcm16.base64EncodedString(), sampleRate: sampleRate, voiceProfile: profile, replyQueueId: nil, replyFetchToken: nil, ratchetPub: nil, kemCiphertext: nil)
        pcm16.resetBytes(in: 0..<pcm16.count)
        return try seal(inner: inner, kind: "voice", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender, ratchet: ratchet)
    }

    private static func seal(inner: InnerMessage, kind: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager, ratchet: RatchetSession?) throws -> EncryptedEnvelope {
        guard let recipientPubData = Data(base64Encoded: recipientDHPubBase64), let recipientSigData = Data(base64Encoded: recipientSigPubBase64),
              recipientPubData.count == 32, recipientSigData.count == 32,
              let recipientPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPubData),
              (try? Curve25519.Signing.PublicKey(rawRepresentation: recipientSigData)) != nil else { throw EnvelopeError.invalidRecipientKey }
        guard queueId.count == 64, queueId.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw EnvelopeError.invalidPayload }

        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeral.sharedSecretFromKeyAgreement(with: recipientPub)
        let envelopeID = UUID().uuidString.lowercased()
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("rabbit-e2ee-salt-v1|\(envelopeID)".utf8),
            sharedInfo: Data("rabbit-e2ee-chacha20poly1305|\(kind)".utf8), outputByteCount: 32
        )
        let ephPubB64 = ephemeral.publicKey.rawRepresentation.base64EncodedString()
        let ts = Date().timeIntervalSince1970

        var message = try JSONEncoder().encode(inner)
        defer { message.resetBytes(in: 0..<message.count) }

        // ETAPP 11: the ratchet layer lives inside the outer ciphertext. The message is sealed a second
        // time under a key that exists for this one envelope only. The key is wiped from RAM here, and
        // the chain key it came from is replaced in the state that is stored further down, so the
        // device keeps nothing that could derive it again.
        var ratchetHeader: RatchetHeader? = nil
        var advancedState: RatchetState? = nil
        var body = message
        if let session = ratchet {
            let (derivedKey, derivedHeader, next) = try DoubleRatchet.send(from: try session.loadState())
            var messageKey = derivedKey
            defer { messageKey.resetBytes(in: 0..<messageKey.count) }
            body = try ChaChaPoly.seal(message, using: SymmetricKey(data: messageKey)).combined
            ratchetHeader = derivedHeader
            advancedState = next
        }
        defer { body.resetBytes(in: 0..<body.count) }

        let authBytes = signaturePayload(v: 2, envelopeID: envelopeID, kind: kind, queueId: queueId, ephemeralPub: ephPubB64, createdAt: ts, messageDigest: SHA256.hash(data: body), ratchet: ratchetHeader)
        let header = try JSONEncoder().encode(SignedHeader(
            senderDHPub: sender.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            senderSigPub: sender.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: try sender.sigPrivateKey.signature(for: authBytes).base64EncodedString(),
            ratchet: ratchetHeader
        ))

        // ETAPP 09: pad to a fixed bucket, seal it, then wipe the plaintext frame from RAM at once.
        var payload = try SignedPayloadFrame.pack(header: header, message: body)
        defer { payload.resetBytes(in: 0..<payload.count) }
        var frame = try PaddedEnvelopeFrame.pad(payload)
        let cipherB64: String
        do {
            cipherB64 = try ChaChaPoly.seal(frame, using: symmetricKey).combined.base64EncodedString()
            frame.resetBytes(in: 0..<frame.count)
        } catch {
            frame.resetBytes(in: 0..<frame.count)
            throw error
        }
        // The ratchet only moves once the envelope actually exists. A failure anywhere above leaves the
        // stored state exactly as it was, so a send that threw can simply be retried.
        if let next = advancedState, let session = ratchet { session.commit(next) }
        return EncryptedEnvelope(v: 2, envelopeID: envelopeID, kind: kind, ephemeralPub: ephPubB64, ciphertext: cipherB64, createdAt: ts)
    }

    // The queue the envelope arrived in is part of what was signed, so it has to be passed back in.
    static func open(_ envelope: EncryptedEnvelope, fromQueue queueId: String, expectedSenderSigPubBase64: String? = nil, recipient: IdentityManager = .shared, ratchet: RatchetSession? = nil) throws -> DecryptedPayload {
        guard envelope.v == 2 else { throw EnvelopeError.invalidPayload }
        guard let ephData = Data(base64Encoded: envelope.ephemeralPub), let ephPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephData),
              let combinedData = Data(base64Encoded: envelope.ciphertext), let sealedBox = try? ChaChaPoly.SealedBox(combined: combinedData) else { throw EnvelopeError.corruptedCiphertext }
        let sharedSecret = try recipient.dhPrivateKey.sharedSecretFromKeyAgreement(with: ephPub)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("rabbit-e2ee-salt-v1|\(envelope.envelopeID)".utf8),
            sharedInfo: Data("rabbit-e2ee-chacha20poly1305|\(envelope.kind)".utf8), outputByteCount: 32
        )
        // ETAPP 09: the opened plaintext is a padded v2 frame. Validate the version, read the declared
        // length, throw the padding away, and wipe both buffers as soon as the payload is decoded.
        // A failed tag means the envelope was not sealed for us or was altered on the way. Mapping it to
        // our own error keeps every rejection in this function one kind of thing.
        var frame: Data
        do { frame = try ChaChaPoly.open(sealedBox, using: symmetricKey) } catch { throw EnvelopeError.corruptedCiphertext }
        defer { frame.resetBytes(in: 0..<frame.count) }
        var payload: Data
        do { payload = try PaddedEnvelopeFrame.unpad(frame) } catch { throw EnvelopeError.corruptedCiphertext }
        defer { payload.resetBytes(in: 0..<payload.count) }

        // ETAPP 10: the sender proves who it is from inside the ciphertext, after decryption.
        var header: Data, message: Data
        do { (header, message) = try SignedPayloadFrame.unpack(payload) } catch { throw EnvelopeError.corruptedCiphertext }
        defer { message.resetBytes(in: 0..<message.count) }
        guard let signed = try? JSONDecoder().decode(SignedHeader.self, from: header),
              let senderSigData = Data(base64Encoded: signed.senderSigPub), let sigData = Data(base64Encoded: signed.signature),
              Data(base64Encoded: signed.senderDHPub)?.count == 32,
              let senderSigKey = try? Curve25519.Signing.PublicKey(rawRepresentation: senderSigData) else { throw EnvelopeError.invalidSignature }
        if let expected = expectedSenderSigPubBase64, expected != signed.senderSigPub { throw EnvelopeError.invalidSignature }
        let authBytes = signaturePayload(v: envelope.v, envelopeID: envelope.envelopeID, kind: envelope.kind, queueId: queueId, ephemeralPub: envelope.ephemeralPub, createdAt: envelope.createdAt, messageDigest: SHA256.hash(data: message), ratchet: signed.ratchet)
        guard senderSigKey.isValidSignature(sigData, for: authBytes) else { throw EnvelopeError.invalidSignature }

        // ETAPP 11: peel the ratchet layer. The state is advanced on a copy and committed at the very
        // end, so a packet that fails to decrypt, fails its signature or carries a nonsense counter
        // leaves the stored conversation untouched. Anyone can write to a queue they know the id of,
        // so this is the difference between a dropped packet and a dead conversation.
        var plain = message
        var advancedState: RatchetState? = nil
        if let ratchetHeader = signed.ratchet {
            guard let session = ratchet else { throw EnvelopeError.invalidPayload }
            let (derivedKey, next) = try DoubleRatchet.receive(into: try session.loadState(), header: ratchetHeader)
            var messageKey = derivedKey
            defer { messageKey.resetBytes(in: 0..<messageKey.count) }
            guard let box = try? ChaChaPoly.SealedBox(combined: message),
                  let opened = try? ChaChaPoly.open(box, using: SymmetricKey(data: messageKey)) else {
                throw EnvelopeError.corruptedCiphertext
            }
            plain = opened
            advancedState = next
        }
        defer { plain.resetBytes(in: 0..<plain.count) }

        let inner = try JSONDecoder().decode(InnerMessage.self, from: plain)
        // Only an introduction may arrive without a ratchet header. Everything else has to be ratcheted,
        // so a stripped header cannot downgrade a conversation back to the Etapp 10 format.
        // ETAPP 15: a dummy is the other unratcheted envelope, on purpose, and says nothing but its own
        // fixed token.
        guard signed.ratchet != nil || inner.kind == "intro" || inner.kind == "cover" else { throw EnvelopeError.invalidPayload }
        let result: DecryptedPayload
        switch inner.kind {
        case "text":
            guard let txt = inner.text else { throw EnvelopeError.invalidPayload }
            result = DecryptedPayload(envelopeID: envelope.envelopeID, kind: "text", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: txt, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: nil, ratchetPub: nil, kemCiphertext: nil, createdAt: envelope.createdAt)
        case "intro":
            guard let qid = inner.replyQueueId, let tok = inner.replyFetchToken,
                  let announced = inner.ratchetPub, Data(base64Encoded: announced)?.count == 32 else { throw EnvelopeError.invalidPayload }
            // ETAPP 15: present or absent, never half there. A ciphertext of the wrong length is refused
            // rather than passed on as absent, because treating it as absent is a downgrade and the field
            // is inside the signature: whoever sent it meant to send exactly this.
            if let kem = inner.kemCiphertext { guard PostQuantumKEM.ciphertextData(fromBase64: kem) != nil else { throw EnvelopeError.invalidPayload } }
            let queue = RelayQueue(queueId: qid, fetchToken: tok)
            guard queue.isConsistent else { throw EnvelopeError.invalidPayload }
            result = DecryptedPayload(envelopeID: envelope.envelopeID, kind: "intro", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: inner.text, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: queue, ratchetPub: announced, kemCiphertext: inner.kemCiphertext, createdAt: envelope.createdAt)
        case "system":
            // Anything that is not in the list is refused outright rather than shown as unknown.
            guard let raw = inner.text, SystemNotice(rawValue: raw) != nil else { throw EnvelopeError.invalidPayload }
            result = DecryptedPayload(envelopeID: envelope.envelopeID, kind: "system", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: raw, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: nil, ratchetPub: nil, kemCiphertext: nil, createdAt: envelope.createdAt)
        case "cover":
            // Noise, and nothing else may hide in it: a dummy whose payload is not exactly the token is
            // treated as a malformed envelope rather than silently swallowed.
            guard inner.text == CoverTraffic.marker, inner.pcm16Base64 == nil, inner.compactVoice == nil, inner.replyQueueId == nil,
                  inner.ratchetPub == nil, inner.kemCiphertext == nil else { throw EnvelopeError.invalidPayload }
            result = DecryptedPayload(envelopeID: envelope.envelopeID, kind: "cover", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: nil, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: nil, ratchetPub: nil, kemCiphertext: nil, createdAt: envelope.createdAt)
        case "voice":
            guard let rate = inner.sampleRate, (8_000...192_000).contains(rate) else { throw EnvelopeError.invalidPayload }
            let floats: [Float]
            if let compact = inner.compactVoice {
                guard inner.pcm16Base64 == nil, rate == CompactVoice.rate else { throw EnvelopeError.invalidPayload }
                floats = try compact.decode()
            } else {
                guard let b64 = inner.pcm16Base64, let pcmData = Data(base64Encoded: b64),
                      !pcmData.isEmpty, pcmData.count % 2 == 0 else { throw EnvelopeError.invalidPayload }
                var legacy: [Float] = []; legacy.reserveCapacity(pcmData.count / 2)
                pcmData.withUnsafeBytes { rawBuf in
                    let ptr = rawBuf.bindMemory(to: Int16.self)
                    for i in 0..<ptr.count { legacy.append(Float(Int16(littleEndian: ptr[i])) / 32767.0) }
                }
                floats = legacy
            }
            result = DecryptedPayload(envelopeID: envelope.envelopeID, kind: "voice", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: nil, audioSamples: floats, sampleRate: rate, voiceProfile: inner.voiceProfile ?? "dimma", replyQueue: nil, ratchetPub: nil, kemCiphertext: nil, createdAt: envelope.createdAt)
        default: throw EnvelopeError.invalidPayload
        }
        if let next = advancedState, let session = ratchet { session.commit(next) }
        return result
    }

    // ETAPP 11: the ratchet header is signed along with everything else, so the announced key cannot be
    // swapped and a message cannot be replayed under a different counter.
    private static func signaturePayload(v: Int, envelopeID: String, kind: String, queueId: String, ephemeralPub: String, createdAt: TimeInterval, messageDigest: SHA256Digest, ratchet: RatchetHeader?) -> Data {
        let digest = messageDigest.map { String(format: "%02x", $0) }.joined()
        let r = ratchet.map { "\($0.pub)|\($0.n)|\($0.pn)" } ?? "-"
        return Data("rabbit-env-v\(v)|\(envelopeID)|\(kind)|\(queueId)|\(ephemeralPub)|\(String(format: "%.6f", createdAt))|\(digest)|\(r)".utf8)
    }
}

// ETAPP 12: where relay traffic is allowed to go, and whether it may go at all right now. Declared
// next to the client that uses it and deliberately free of any Tor dependency, so this file still
// compiles on its own in the command-line test binaries.
protocol RelayTransport: AnyObject {
    /// The relay origin. Over Tor this is the onion address.
    var baseURL: URL { get }
    /// A session that is guaranteed to leave the device through the transport, or nil when there is no
    /// such route right now. Returning nil is what makes the client fail closed.
    func currentSession() -> URLSession?
    /// Why traffic is being refused. Shown to the user as-is.
    var blockedReason: String { get }
}

enum RelayError: Error, LocalizedError {
    case payloadTooLarge, mailboxFull, relayFull, unauthorized, rejected(Int), networkFailure
    case transportUnavailable(String)
    var errorDescription: String? {
        switch self {
        case .transportUnavailable(let reason): return reason
        case .payloadTooLarge: return "Meddelandet överskrider maxgränsen (64 KB)."
        case .mailboxFull: return "Mottagarens postbox är full (max 20 väntande meddelanden)."
        case .relayFull: return "Reläservern är tillfälligt full. Försök igen om en stund."
        case .unauthorized: return "Autentiseringen mot reläet nekades."
        case .rejected(let code): return "Reläet avvisade anropet (HTTP \(code))."
        case .networkFailure: return "Kunde inte nå reläservern."
        }
    }
}

final class RelayClient {
    static let shared = RelayClient()
    static let maxPayloadBytes = 90_112   // ETAPP 09: samma tak som serverns RELAY_MAX_BYTES
    static let fetchBatchMax = 32         // ETAPP 10: serverns RELAY_FETCH_BATCH_MAX
    // ETAPP 12: there is no direct route any more. Nil means nothing has been installed and nothing
    // may leave; a transport that is not on a finished circuit blocks just the same.
    var transport: RelayTransport?
    private struct SendRequest: Encodable { let queueId: String; let envelope: EncryptedEnvelope }
    private struct SendResponse: Decodable { let ok: Bool; let envelopeID: String }
    struct FetchRequest: Codable, Equatable { let queueId: String; let fetchToken: String }
    private struct BatchRequest: Encodable { let queues: [FetchRequest] }
    private struct FetchResponse: Decodable { let ok: Bool; let envelopes: [EncryptedEnvelope] }
    private struct BatchQueue: Decodable { let queueId: String; let envelopes: [EncryptedEnvelope] }
    private struct BatchResponse: Decodable { let ok: Bool; let queues: [BatchQueue] }

    init(transport: RelayTransport? = nil) {
        self.transport = transport
    }

    /// The gate. Called before anything is built or sent, so a blocked call never touches the network.
    @discardableResult
    func route() throws -> (base: URL, session: URLSession) {
        guard let transport else { throw RelayError.transportUnavailable("Väntar på Tor-krets...") }
        guard let session = transport.currentSession() else { throw RelayError.transportUnavailable(transport.blockedReason) }
        return (transport.baseURL, session)
    }

    private func post(_ path: String, _ body: Data) async throws -> (Data, Int) {
        let (base, session) = try route()
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = body
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) } catch { throw RelayError.networkFailure }
        guard let http = response as? HTTPURLResponse else { throw RelayError.networkFailure }
        return (data, http.statusCode)
    }

    func send(_ envelope: EncryptedEnvelope, toQueue queueId: String) async throws {
        try route()
        let body = try JSONEncoder().encode(SendRequest(queueId: queueId, envelope: envelope))
        if body.count - Self.maxPayloadBytes > 0 { throw RelayError.payloadTooLarge }
        let (data, status) = try await post("api/relay/send", body)
        switch status {
        case 200:
            guard (try? JSONDecoder().decode(SendResponse.self, from: data))?.ok == true else { throw RelayError.rejected(200) }
        case 413: throw RelayError.payloadTooLarge
        case 429: throw RelayError.mailboxFull
        case 503: throw RelayError.relayFull
        default: throw RelayError.rejected(status)
        }
    }

    func buildFetchBody(queue: RelayQueue) throws -> Data {
        try JSONEncoder().encode(FetchRequest(queueId: queue.queueId, fetchToken: queue.fetchToken))
    }

    func fetch(queue: RelayQueue) async throws -> [EncryptedEnvelope] {
        try route()
        let (data, status) = try await post("api/relay/fetch", try buildFetchBody(queue: queue))
        switch status {
        case 200:
            guard let decoded = try? JSONDecoder().decode(FetchResponse.self, from: data), decoded.ok else { throw RelayError.rejected(200) }
            return decoded.envelopes
        case 401: throw RelayError.unauthorized
        default: throw RelayError.rejected(status)
        }
    }

    // ETAPP 10: one request drains up to 32 queues, so the number of requests a phone makes no longer
    // reveals how many contacts it has. Answers are keyed by queue so the caller knows what came from where.
    func fetchBatch(queues: [RelayQueue]) async throws -> [String: [EncryptedEnvelope]] {
        guard !queues.isEmpty else { return [:] }
        try route()
        let slice = Array(queues.prefix(Self.fetchBatchMax))
        let body = try JSONEncoder().encode(BatchRequest(queues: slice.map { FetchRequest(queueId: $0.queueId, fetchToken: $0.fetchToken) }))
        let (data, status) = try await post("api/relay/fetch-batch", body)
        switch status {
        case 200:
            guard let decoded = try? JSONDecoder().decode(BatchResponse.self, from: data), decoded.ok else { throw RelayError.rejected(200) }
            return Dictionary(decoded.queues.map { ($0.queueId, $0.envelopes) }, uniquingKeysWith: { a, _ in a })
        case 401: throw RelayError.unauthorized
        default: throw RelayError.rejected(status)
        }
    }
}
