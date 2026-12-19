import Foundation
import CryptoKit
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
    }
    private struct SignedHeader: Codable { let senderDHPub: String; let senderSigPub: String; let signature: String }

    static func sealText(_ text: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        let inner = InnerMessage(kind: "text", text: text, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: nil, replyFetchToken: nil)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender)
    }

    // ETAPP 10: the introduction a scanner sends back so the sharer learns which queue to answer on.
    // It travels as an ordinary text envelope, so the relay cannot tell an introduction from a message.
    static func sealIntroduction(replyQueue: RelayQueue, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        // text carries the sender's display name, so the other side can show a name instead of a placeholder.
        let inner = InnerMessage(kind: "intro", text: sender.displayName, pcm16Base64: nil, sampleRate: nil, voiceProfile: nil, replyQueueId: replyQueue.queueId, replyFetchToken: replyQueue.fetchToken)
        return try seal(inner: inner, kind: "text", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender)
    }

    static func sealVoice(samples: [Float], sampleRate: Double, profile: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager = .shared) throws -> EncryptedEnvelope {
        guard !samples.isEmpty, (8_000...192_000).contains(sampleRate) else { throw EnvelopeError.invalidPayload }
        var pcm16 = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var intVal = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &intVal) { pcm16.append(contentsOf: $0) }
        }
        let inner = InnerMessage(kind: "voice", text: nil, pcm16Base64: pcm16.base64EncodedString(), sampleRate: sampleRate, voiceProfile: profile, replyQueueId: nil, replyFetchToken: nil)
        pcm16.resetBytes(in: 0..<pcm16.count)
        return try seal(inner: inner, kind: "voice", toQueue: queueId, recipientDHPubBase64: recipientDHPubBase64, recipientSigPubBase64: recipientSigPubBase64, sender: sender)
    }

    private static func seal(inner: InnerMessage, kind: String, toQueue queueId: String, recipientDHPubBase64: String, recipientSigPubBase64: String, sender: IdentityManager) throws -> EncryptedEnvelope {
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
        let authBytes = signaturePayload(v: 2, envelopeID: envelopeID, kind: kind, queueId: queueId, ephemeralPub: ephPubB64, createdAt: ts, messageDigest: SHA256.hash(data: message))
        let header = try JSONEncoder().encode(SignedHeader(
            senderDHPub: sender.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            senderSigPub: sender.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            signature: try sender.sigPrivateKey.signature(for: authBytes).base64EncodedString()
        ))

        // ETAPP 09: pad to a fixed bucket, seal it, then wipe the plaintext frame from RAM at once.
        var payload = try SignedPayloadFrame.pack(header: header, message: message)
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
        return EncryptedEnvelope(v: 2, envelopeID: envelopeID, kind: kind, ephemeralPub: ephPubB64, ciphertext: cipherB64, createdAt: ts)
    }

    // The queue the envelope arrived in is part of what was signed, so it has to be passed back in.
    static func open(_ envelope: EncryptedEnvelope, fromQueue queueId: String, expectedSenderSigPubBase64: String? = nil, recipient: IdentityManager = .shared) throws -> DecryptedPayload {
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
        var frame = try ChaChaPoly.open(sealedBox, using: symmetricKey)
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
        let authBytes = signaturePayload(v: envelope.v, envelopeID: envelope.envelopeID, kind: envelope.kind, queueId: queueId, ephemeralPub: envelope.ephemeralPub, createdAt: envelope.createdAt, messageDigest: SHA256.hash(data: message))
        guard senderSigKey.isValidSignature(sigData, for: authBytes) else { throw EnvelopeError.invalidSignature }

        let inner = try JSONDecoder().decode(InnerMessage.self, from: message)
        switch inner.kind {
        case "text":
            guard let txt = inner.text else { throw EnvelopeError.invalidPayload }
            return DecryptedPayload(envelopeID: envelope.envelopeID, kind: "text", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: txt, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: nil, createdAt: envelope.createdAt)
        case "intro":
            guard let qid = inner.replyQueueId, let tok = inner.replyFetchToken else { throw EnvelopeError.invalidPayload }
            let queue = RelayQueue(queueId: qid, fetchToken: tok)
            guard queue.isConsistent else { throw EnvelopeError.invalidPayload }
            return DecryptedPayload(envelopeID: envelope.envelopeID, kind: "intro", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: inner.text, audioSamples: nil, sampleRate: nil, voiceProfile: nil, replyQueue: queue, createdAt: envelope.createdAt)
        case "voice":
            guard let b64 = inner.pcm16Base64, let pcmData = Data(base64Encoded: b64), pcmData.count % 2 == 0, let rate = inner.sampleRate else { throw EnvelopeError.invalidPayload }
            var floats: [Float] = []; floats.reserveCapacity(pcmData.count / 2)
            pcmData.withUnsafeBytes { rawBuf in let ptr = rawBuf.bindMemory(to: Int16.self); for i in 0..<ptr.count { floats.append(Float(Int16(littleEndian: ptr[i])) / 32767.0) } }
            return DecryptedPayload(envelopeID: envelope.envelopeID, kind: "voice", senderDHPub: signed.senderDHPub, senderSigPub: signed.senderSigPub, text: nil, audioSamples: floats, sampleRate: rate, voiceProfile: inner.voiceProfile ?? "dimma", replyQueue: nil, createdAt: envelope.createdAt)
        default: throw EnvelopeError.invalidPayload
        }
    }

    private static func signaturePayload(v: Int, envelopeID: String, kind: String, queueId: String, ephemeralPub: String, createdAt: TimeInterval, messageDigest: SHA256Digest) -> Data {
        let digest = messageDigest.map { String(format: "%02x", $0) }.joined()
        return Data("rabbit-env-v\(v)|\(envelopeID)|\(kind)|\(queueId)|\(ephemeralPub)|\(String(format: "%.6f", createdAt))|\(digest)".utf8)
    }
}

enum RelayError: Error, LocalizedError {
    case payloadTooLarge, mailboxFull, relayFull, unauthorized, rejected(Int), networkFailure
    var errorDescription: String? {
        switch self {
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
    private let baseURL: URL
    private let session: URLSession
    private struct SendRequest: Encodable { let queueId: String; let envelope: EncryptedEnvelope }
    private struct SendResponse: Decodable { let ok: Bool; let envelopeID: String }
    struct FetchRequest: Codable, Equatable { let queueId: String; let fetchToken: String }
    private struct BatchRequest: Encodable { let queues: [FetchRequest] }
    private struct FetchResponse: Decodable { let ok: Bool; let envelopes: [EncryptedEnvelope] }
    private struct BatchQueue: Decodable { let queueId: String; let envelopes: [EncryptedEnvelope] }
    private struct BatchResponse: Decodable { let ok: Bool; let queues: [BatchQueue] }

    init(baseURL: URL = URL(string: "https://rabbitnotes.se")!) {
        self.baseURL = baseURL
        let cfg = URLSessionConfiguration.ephemeral; cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 12; cfg.timeoutIntervalForResource = 15; cfg.urlCache = nil; cfg.httpCookieStorage = nil
        self.session = URLSession(configuration: cfg)
    }

    private func post(_ path: String, _ body: Data) async throws -> (Data, Int) {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = body
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) } catch { throw RelayError.networkFailure }
        guard let http = response as? HTTPURLResponse else { throw RelayError.networkFailure }
        return (data, http.statusCode)
    }

    func send(_ envelope: EncryptedEnvelope, toQueue queueId: String) async throws {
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
