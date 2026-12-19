import Foundation
import CryptoKit

struct EncryptedEnvelope: Codable, Equatable {
    let v: Int
    let envelopeID: String
    let kind: String          // "text" eller "voice"
    let recipientID: String   // 16-teckens SHA256-prefix av mottagarens DH-nyckel
    let senderDHPub: String   // Avsändarens långsiktiga DH-publiknyckel (base64)
    let senderSigPub: String  // Avsändarens Ed25519-publiknyckel (base64)
    let ephemeralPub: String  // Engångs-DH-publiknyckel för Forward Secrecy (base64)
    let ciphertext: String    // ChaCha20-Poly1305 combined (nonce + ciphertext + tag, base64)
    let signature: String     // Ed25519-signatur över hela kuvertets metadata + ciphertext (base64)
    let createdAt: TimeInterval
}

struct DecryptedPayload: Equatable {
    let envelopeID: String
    let kind: String
    let text: String?
    let audioSamples: [Float]?
    let sampleRate: Double?
    let voiceProfile: String?
    let createdAt: TimeInterval
}

final class CryptoEnvelopeEngine {
    enum EnvelopeError: Error {
        case invalidRecipientKey
        case invalidSignature
        case recipientMismatch
        case corruptedCiphertext
        case invalidPayload
    }

    private struct InnerMessage: Codable {
        let kind: String
        let text: String?
        let pcm16Base64: String?
        let sampleRate: Double?
        let voiceProfile: String?
    }

    static func recipientID(for dhPublicKeyData: Data) -> String {
        SHA256.hash(data: dhPublicKeyData).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func sealText(
        _ text: String,
        to recipientDHPubBase64: String,
        sender: IdentityManager = .shared
    ) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "text", text: text, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil)
        return try seal(inner: inner, kind: "text", to: recipientDHPubBase64, sender: sender)
    }

    static func sealVoice(
        samples: [Float],
        sampleRate: Double,
        profile: String,
        to recipientDHPubBase64: String,
        sender: IdentityManager = .shared
    ) throws -> EncryptedEnvelope {
        guard !samples.isEmpty, (8_000...192_000).contains(sampleRate) else {
            throw EnvelopeError.invalidPayload
        }
        var pcm16 = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var intVal = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &intVal) { pcm16.append(contentsOf: $0) }
        }
        let inner = InnerMessage(
            kind: "voice",
            text: nil,
            pcm16Base64: pcm16.base64EncodedString(),
            sampleRate: sampleRate,
            voiceProfile: profile
        )
        return try seal(inner: inner, kind: "voice", to: recipientDHPubBase64, sender: sender)
    }

    private static func seal(
        inner: InnerMessage,
        kind: String,
        to recipientDHPubBase64: String,
        sender: IdentityManager
    ) throws -> EncryptedEnvelope {
        guard let recipientPubData = Data(base64Encoded: recipientDHPubBase64),
              recipientPubData.count == 32,
              let recipientPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPubData) else {
            throw EnvelopeError.invalidRecipientKey
        }

        // Engångsnyckelpar per kuvert -> Forward Secrecy
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeral.sharedSecretFromKeyAgreement(with: recipientPub)

        let envelopeID = UUID().uuidString.lowercased()
        let salt = Data("rabbit-e2ee-salt-v1|\(envelopeID)".utf8)
        let info = Data("rabbit-e2ee-chacha20poly1305|\(kind)".utf8)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )

        let plaintext = try JSONEncoder().encode(inner)
        let sealedBox = try ChaCha20Poly1305.seal(plaintext, using: symmetricKey)
        let cipherB64 = sealedBox.combined.base64EncodedString()

        let recID = recipientID(for: recipientPubData)
        let senderDHB64 = sender.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let senderSigB64 = sender.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let ephPubB64 = ephemeral.publicKey.rawRepresentation.base64EncodedString()
        let ts = Date().timeIntervalSince1970

        let authBytes = signaturePayload(
            v: 1, envelopeID: envelopeID, kind: kind, recipientID: recID,
            senderDHPub: senderDHB64, senderSigPub: senderSigB64,
            ephemeralPub: ephPubB64, ciphertext: cipherB64, createdAt: ts
        )
        let sig = try sender.sigPrivateKey.signature(for: authBytes).base64EncodedString()

        return EncryptedEnvelope(
            v: 1, envelopeID: envelopeID, kind: kind, recipientID: recID,
            senderDHPub: senderDHB64, senderSigPub: senderSigB64,
            ephemeralPub: ephPubB64, ciphertext: cipherB64,
            signature: sig, createdAt: ts
        )
    }

    static func open(
        _ envelope: EncryptedEnvelope,
        expectedSenderSigPubBase64: String? = nil,
        recipient: IdentityManager = .shared
    ) throws -> DecryptedPayload {
        guard envelope.v == 1 else { throw EnvelopeError.invalidPayload }

        let myRecID = recipientID(for: recipient.dhPrivateKey.publicKey.rawRepresentation)
        guard envelope.recipientID == myRecID else { throw EnvelopeError.recipientMismatch }

        if let expected = expectedSenderSigPubBase64, expected != envelope.senderSigPub {
            throw EnvelopeError.invalidSignature
        }

        guard let senderSigData = Data(base64Encoded: envelope.senderSigPub),
              let sigData = Data(base64Encoded: envelope.signature),
              let senderSigKey = try? Curve25519.Signing.PublicKey(rawRepresentation: senderSigData) else {
            throw EnvelopeError.invalidSignature
        }

        let authBytes = signaturePayload(
            v: envelope.v, envelopeID: envelope.envelopeID, kind: envelope.kind,
            recipientID: envelope.recipientID, senderDHPub: envelope.senderDHPub,
            senderSigPub: envelope.senderSigPub, ephemeralPub: envelope.ephemeralPub,
            ciphertext: envelope.ciphertext, createdAt: envelope.createdAt
        )
        guard senderSigKey.isValidSignature(sigData, for: authBytes) else {
            throw EnvelopeError.invalidSignature
        }

        guard let ephData = Data(base64Encoded: envelope.ephemeralPub),
              let ephPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephData),
              let combinedData = Data(base64Encoded: envelope.ciphertext),
              let sealedBox = try? ChaCha20Poly1305.SealedBox(combined: combinedData) else {
            throw EnvelopeError.corruptedCiphertext
        }

        let sharedSecret = try recipient.dhPrivateKey.sharedSecretFromKeyAgreement(with: ephPub)
        let salt = Data("rabbit-e2ee-salt-v1|\(envelope.envelopeID)".utf8)
        let info = Data("rabbit-e2ee-chacha20poly1305|\(envelope.kind)".utf8)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )

        let plaintext = try ChaCha20Poly1305.open(sealedBox, using: symmetricKey)
        let inner = try JSONDecoder().decode(InnerMessage.self, from: plaintext)

        if inner.kind == "text" {
            guard let txt = inner.text else { throw EnvelopeError.invalidPayload }
            return DecryptedPayload(
                envelopeID: envelope.envelopeID, kind: "text", text: txt,
                audioSamples: nil, sampleRate: nil, voiceProfile: nil,
                createdAt: envelope.createdAt
            )
        } else if inner.kind == "voice" {
            guard let b64 = inner.pcm16Base64,
                  let pcmData = Data(base64Encoded: b64),
                  pcmData.count % 2 == 0,
                  let rate = inner.sampleRate else {
                throw EnvelopeError.invalidPayload
            }
            var floats: [Float] = []
            floats.reserveCapacity(pcmData.count / 2)
            pcmData.withUnsafeBytes { rawBuf in
                let ptr = rawBuf.bindMemory(to: Int16.self)
                for i in 0..<ptr.count {
                    floats.append(Float(Int16(littleEndian: ptr[i])) / 32767.0)
                }
            }
            return DecryptedPayload(
                envelopeID: envelope.envelopeID, kind: "voice", text: nil,
                audioSamples: floats, sampleRate: rate,
                voiceProfile: inner.voiceProfile ?? "dimma",
                createdAt: envelope.createdAt
            )
        } else {
            throw EnvelopeError.invalidPayload
        }
    }

    private static func signaturePayload(
        v: Int, envelopeID: String, kind: String, recipientID: String,
        senderDHPub: String, senderSigPub: String, ephemeralPub: String,
        ciphertext: String, createdAt: TimeInterval
    ) -> Data {
        let raw = "rabbit-env-v\(v)|\(envelopeID)|\(kind)|\(recipientID)|\(senderDHPub)|\(senderSigPub)|\(ephemeralPub)|\(ciphertext)|\(String(format: "%.6f", createdAt))"
        return Data(raw.utf8)
    }
}
