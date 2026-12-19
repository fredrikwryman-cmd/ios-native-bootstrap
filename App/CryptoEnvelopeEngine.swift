import Foundation
import CryptoKit

struct EncryptedEnvelope: Codable, Equatable {
    let v: Int
    let envelopeID: String
    let kind: String
    let recipientID: String
    let senderDHPub: String
    let senderSigPub: String
    let ephemeralPub: String
    let ciphertext: String
    let signature: String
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
    let createdAt: TimeInterval
}

final class CryptoEnvelopeEngine {
    enum EnvelopeError: Error { case invalidRecipientKey, invalidSignature, recipientMismatch, corruptedCiphertext, invalidPayload }
    private struct InnerMessage: Codable { let kind: String; let text: String?; let pcm16Base64: String?; let sampleRate: Double?; let voiceProfile: String? }

    static func recipientID(forDHPubData dhData: Data, sigPubData sigData: Data) -> String {
        IdentityManager.deriveRecipientID(dhPubData: dhData, sigPubData: sigData)
    }

    static func sealText(_ text: String, to recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "text", text: text, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil)
        return try seal(inner: inner, kind: "text", to: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender)
    }

    static func sealVoice(samples: [Float], sampleRate: Double, profile: String, to recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        guard !samples.isEmpty, (8_000...192_000).contains(sampleRate) else { throw EnvelopeError.invalidPayload }
        var pcm16 = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var intVal = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &intVal) { pcm16.append(contentsOf: $0) }
        }
        let inner = InnerMessage(kind: "voice", text: nil, pcm16Base64: pcm16.base64EncodedString(), sampleRate: sampleRate, voiceProfile: profile)
        return try seal(inner: inner, kind: "voice", to: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender)
    }
    private static func seal(inner: InnerMessage, kind: String, to recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager) throws -> EncryptedEnvelope {
        guard let recipientPubData = Data(base64Encoded: recipientDHPubBase64), let recipientSigData = Data(base64Encoded: recipientSigPubBase64),
              recipientPubData.count == 32, recipientSigData.count == 32,
              let recipientPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPubData),
              (try? Curve25519.Signing.PublicKey(rawRepresentation: recipientSigData)) != nil else { throw EnvelopeError.invalidRecipientKey }

        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeral.sharedSecretFromKeyAgreement(with: recipientPub)
        let envelopeID = UUID().uuidString.lowercased()
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("rabbit-e2ee-salt-v1|\(envelopeID)".utf8),
            sharedInfo: Data("rabbit-e2ee-chacha20poly1305|\(kind)".utf8), outputByteCount: 32
        )
        let cipherB64 = try ChaChaPoly.seal(JSONEncoder().encode(inner), using: symmetricKey).combined.base64EncodedString()
        let recID = recipientID(forDHPubData: recipientPubData, sigPubData: recipientSigData)
        let senderDHB64 = sender.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let senderSigB64 = sender.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let ephPubB64 = ephemeral.publicKey.rawRepresentation.base64EncodedString()
        let ts = Date().timeIntervalSince1970
        let authBytes = signaturePayload(v: 1, envelopeID: envelopeID, kind: kind, recipientID: recID, senderDHPub: senderDHB64, senderSigPub: senderSigB64, ephemeralPub: ephPubB64, ciphertext: cipherB64, createdAt: ts)
        let sig = try sender.sigPrivateKey.signature(for: authBytes).base64EncodedString()
        return EncryptedEnvelope(v: 1, envelopeID: envelopeID, kind: kind, recipientID: recID, senderDHPub: senderDHB64, senderSigPub: senderSigB64, ephemeralPub: ephPubB64, ciphertext: cipherB64, signature: sig, createdAt: ts)
    }

    static func open(_ envelope: EncryptedEnvelope, expectedSenderSigPubBase64: String? = nil, recipient: IdentityManager = .shared) throws -> DecryptedPayload {
        guard envelope.v == 1 else { throw EnvelopeError.invalidPayload }
        guard envelope.recipientID == recipient.recipientID else { throw EnvelopeError.recipientMismatch }
        if let expected = expectedSenderSigPubBase64, expected != envelope.senderSigPub { throw EnvelopeError.invalidSignature }
        guard let senderSigData = Data(base64Encoded: envelope.senderSigPub), let sigData = Data(base64Encoded: envelope.signature),
              let senderSigKey = try? Curve25519.Signing.PublicKey(rawRepresentation: senderSigData) else { throw EnvelopeError.invalidSignature }
        let authBytes = signaturePayload(v: envelope.v, envelopeID: envelope.envelopeID, kind: envelope.kind, recipientID: envelope.recipientID, senderDHPub: envelope.senderDHPub, senderSigPub: envelope.senderSigPub, ephemeralPub: envelope.ephemeralPub, ciphertext: envelope.ciphertext, createdAt: envelope.createdAt)
        guard senderSigKey.isValidSignature(sigData, for: authBytes) else { throw EnvelopeError.invalidSignature }
        guard let ephData = Data(base64Encoded: envelope.ephemeralPub), let ephPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephData),
              let combinedData = Data(base64Encoded: envelope.ciphertext), let sealedBox = try? ChaChaPoly.SealedBox(combined: combinedData) else { throw EnvelopeError.corruptedCiphertext }
        let sharedSecret = try recipient.dhPrivateKey.sharedSecretFromKeyAgreement(with: ephPub)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("rabbit-e2ee-salt-v1|\(envelope.envelopeID)".utf8),
            sharedInfo: Data("rabbit-e2ee-chacha20poly1305|\(envelope.kind)".utf8), outputByteCount: 32
        )
        let inner = try JSONDecoder().decode(InnerMessage.self, from: ChaChaPoly.open(sealedBox, using: symmetricKey))
        if inner.kind == "text" {
            guard let txt = inner.text else { throw EnvelopeError.invalidPayload }
            return DecryptedPayload(envelopeID: envelope.envelopeID, kind: "text", senderDHPub: envelope.senderDHPub, senderSigPub: envelope.senderSigPub, text: txt, audioSamples: nil, sampleRate: nil, voiceProfile: nil, createdAt: envelope.createdAt)
        } else if inner.kind == "voice" {
            guard let b64 = inner.pcm16Base64, let pcmData = Data(base64Encoded: b64), pcmData.count % 2 == 0, let rate = inner.sampleRate else { throw EnvelopeError.invalidPayload }
            var floats: [Float] = []; floats.reserveCapacity(pcmData.count / 2)
            pcmData.withUnsafeBytes { rawBuf in let ptr = rawBuf.bindMemory(to: Int16.self); for i in 0..<ptr.count { floats.append(Float(Int16(littleEndian: ptr[i])) / 32767.0) } }
            return DecryptedPayload(envelopeID: envelope.envelopeID, kind: "voice", senderDHPub: envelope.senderDHPub, senderSigPub: envelope.senderSigPub, text: nil, audioSamples: floats, sampleRate: rate, voiceProfile: inner.voiceProfile ?? "dimma", createdAt: envelope.createdAt)
        } else { throw EnvelopeError.invalidPayload }
    }

    private static func signaturePayload(v: Int, envelopeID: String, kind: String, recipientID: String, senderDHPub: String, senderSigPub: String, ephemeralPub: String, ciphertext: String, createdAt: TimeInterval) -> Data {
        Data("rabbit-env-v\(v)|\(envelopeID)|\(kind)|\(recipientID)|\(senderDHPub)|\(senderSigPub)|\(ephemeralPub)|\(ciphertext)|\(String(format: "%.6f", createdAt))".utf8)
    }
}

enum RelayError: Error, LocalizedError {
    case payloadTooLarge, mailboxFull, relayFull, unauthorized, rejected(Int), networkFailure
    var errorDescription: String? {
        switch self {
        case .payloadTooLarge: return "Meddelandet överskrider gränsen på 1,5 MB."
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
    static let maxPayloadBytes = 1_572_864
    private let baseURL: URL
    private let session: URLSession
    private struct SendRequest: Encodable { let envelope: EncryptedEnvelope }
    private struct SendResponse: Decodable { let ok: Bool; let envelopeID: String }
    struct FetchRequest: Codable, Equatable { let recipientID: String; let dhPub: String; let sigPub: String; let timestamp: Int; let signature: String }
    private struct FetchResponse: Decodable { let ok: Bool; let envelopes: [EncryptedEnvelope] }

    init(baseURL: URL = URL(string: "https://rabbitnotes.se")!) {
        self.baseURL = baseURL
        let cfg = URLSessionConfiguration.ephemeral; cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 12; cfg.timeoutIntervalForResource = 15; cfg.urlCache = nil; cfg.httpCookieStorage = nil
        self.session = URLSession(configuration: cfg)
    }

    func send(_ envelope: EncryptedEnvelope) async throws {
        let body = try JSONEncoder().encode(SendRequest(envelope: envelope))
                if body.count - Self.maxPayloadBytes > 0 { throw RelayError.payloadTooLarge }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/relay/send"))
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = body
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) } catch { throw RelayError.networkFailure }
        guard let http = response as? HTTPURLResponse else { throw RelayError.networkFailure }
        switch http.statusCode {
        case 200:
            guard (try? JSONDecoder().decode(SendResponse.self, from: data))?.ok == true else { throw RelayError.rejected(200) }
        case 413: throw RelayError.payloadTooLarge
        case 429: throw RelayError.mailboxFull
        case 503: throw RelayError.relayFull
        default: throw RelayError.rejected(http.statusCode)
        }
    }

    func buildFetchBody(identity: IdentityManager = .shared, now: Int = Int(Date().timeIntervalSince1970)) throws -> Data {
        let recID = identity.recipientID
        let dhB64 = identity.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let sigB64 = identity.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let sig = try identity.sigPrivateKey.signature(for: Data("rabbit-fetch-v1|\(recID)|\(dhB64)|\(now)".utf8)).base64EncodedString()
        return try JSONEncoder().encode(FetchRequest(recipientID: recID, dhPub: dhB64, sigPub: sigB64, timestamp: now, signature: sig))
    }

    func fetch(identity: IdentityManager = .shared) async throws -> [EncryptedEnvelope] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/relay/fetch"))
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try buildFetchBody(identity: identity)
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) } catch { throw RelayError.networkFailure }
        guard let http = response as? HTTPURLResponse else { throw RelayError.networkFailure }
        switch http.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(FetchResponse.self, from: data), decoded.ok else { throw RelayError.rejected(200) }
            return decoded.envelopes
        case 401: throw RelayError.unauthorized
        default: throw RelayError.rejected(http.statusCode)
        }
    }
}
