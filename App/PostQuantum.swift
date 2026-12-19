import Foundation
import CryptoKit

/// ETAPP 15: the post-quantum half of a pairing.
///
/// ML-KEM-768 is a key encapsulation mechanism, not a Diffie-Hellman. It has no contributory key
/// agreement, so it cannot carry a ratchet and cannot replace X25519 in the per-envelope step. What it
/// can do is what PQXDH does: contribute one shared secret when the pair is first bound together, mixed
/// into the root the whole conversation hangs from. The classical ratchet keeps providing the forward
/// secrecy it already provided.
///
/// That is the shape of the defence against harvest-now-decrypt-later. An adversary recording the
/// traffic today and breaking X25519 in twenty years still cannot derive the root, because the root was
/// never a function of the X25519 traffic alone. Breaking either algorithm alone leaves the other one
/// standing, which is the whole reason the exchange is hybrid rather than a straight swap.
enum PostQuantumKEM {
    /// FIPS 203 sizes for the 768 parameter set. The encapsulation key is what travels in the QR code,
    /// the ciphertext is what travels in the introduction, and the secret never leaves the device.
    static let publicKeyBytes = 1184
    static let ciphertextBytes = 1088
    static let secretBytes = 32
    /// CryptoKit's own seed form for a persisted ML-KEM key: a 64-byte seed the key is regrown from.
    static let seedBytes = 64

    /// True only where CryptoKit actually has ML-KEM. Apple added it in iOS 26, and this app's
    /// deployment target is iOS 18, so a large part of the installed base cannot do the exchange at all
    /// and pairs classically. That is a real limitation, not a configuration choice.
    static var isAvailable: Bool {
        if #available(iOS 26.0, macOS 26.0, *) { return true }
        return false
    }

    enum KEMError: Error {
        /// The device has no ML-KEM. Only ever raised when something asked for the PQ half explicitly.
        case unavailable
        /// A key or ciphertext of the wrong length, or one CryptoKit refused.
        case malformed
        /// The peer encapsulated to a key we cannot decapsulate with. The pairing is abandoned rather
        /// than quietly completed without the PQ half: a silent fallback here is a downgrade, and a
        /// downgrade is exactly what an attacker who can rewrite the introduction would be after.
        case decapsulationFailed
    }

    /// A fresh decapsulation key. The seed is what goes in the Keychain; the public key is what goes in
    /// the contact bundle. nil where the OS has no ML-KEM.
    static func generate() -> (seed: Data, publicKey: Data)? {
        guard #available(iOS 26.0, macOS 26.0, *) else { return nil }
        guard let key = try? MLKEM768.PrivateKey() else { return nil }
        return (Data(key.seedRepresentation), key.publicKey.rawRepresentation)
    }

    /// Regrows the public key from a stored seed, so the bundle can be rebuilt after a relaunch without
    /// storing the public half as well.
    static func publicKey(fromSeed seed: Data) -> Data? {
        guard #available(iOS 26.0, macOS 26.0, *), seed.count == seedBytes else { return nil }
        guard let key = try? MLKEM768.PrivateKey(seedRepresentation: seed, publicKey: nil) else { return nil }
        return key.publicKey.rawRepresentation
    }

    /// The scanning side. Produces the ciphertext to publish in the introduction and the secret to mix
    /// into the pairing root.
    static func encapsulate(toPublicKey raw: Data) throws -> (ciphertext: Data, secret: Data) {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw KEMError.unavailable }
        guard raw.count == publicKeyBytes else { throw KEMError.malformed }
        guard let peer = try? MLKEM768.PublicKey(rawRepresentation: raw) else { throw KEMError.malformed }
        guard let result = try? peer.encapsulate() else { throw KEMError.malformed }
        let secret = bytes(result.sharedSecret)
        guard secret.count == secretBytes, result.encapsulated.count == ciphertextBytes else { throw KEMError.malformed }
        return (Data(result.encapsulated), secret)
    }

    /// The sharing side. Recovers the same secret from its own seed.
    static func decapsulate(_ ciphertext: Data, seed: Data) throws -> Data {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw KEMError.unavailable }
        guard ciphertext.count == ciphertextBytes, seed.count == seedBytes else { throw KEMError.malformed }
        guard let key = try? MLKEM768.PrivateKey(seedRepresentation: seed, publicKey: nil) else { throw KEMError.malformed }
        guard let shared = try? key.decapsulate(ciphertext) else { throw KEMError.decapsulationFailed }
        let secret = bytes(shared)
        guard secret.count == secretBytes else { throw KEMError.decapsulationFailed }
        return secret
    }

    /// Reads a shared secret out as bytes. Written against ContiguousBytes rather than against the
    /// concrete type, because the protocol's own withUnsafeBytes hands the closure an
    /// UnsafeRawBufferPointer with no ambiguity, whichever of CryptoKit's secret types comes back.
    private static func bytes<T: ContiguousBytes>(_ value: T) -> Data {
        value.withUnsafeBytes { Data($0) }
    }

    /// Whether a base64 string is a well-formed encapsulation key. Used before a bundle is trusted, so a
    /// field of the wrong length is treated as absent rather than carried into the exchange.
    static func publicKeyData(fromBase64 b64: String?) -> Data? {
        guard let b64, let data = Data(base64Encoded: b64), data.count == publicKeyBytes else { return nil }
        return data
    }

    static func ciphertextData(fromBase64 b64: String?) -> Data? {
        guard let b64, let data = Data(base64Encoded: b64), data.count == ciphertextBytes else { return nil }
        return data
    }
}
