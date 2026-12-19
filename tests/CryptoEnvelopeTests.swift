import Foundation
import CryptoKit

@main
struct CryptoEnvelopeTests {
    static func main() throws {
        let alice = IdentityManager(ephemeral: true)
        let bob = IdentityManager(ephemeral: true)
        let mallory = IdentityManager(ephemeral: true)

        let bobDHB64 = bob.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let bobSigB64 = bob.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let aliceSigB64 = alice.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()

        let boundID = IdentityManager.deriveRecipientID(
            dhPubData: bob.dhPrivateKey.publicKey.rawRepresentation,
            sigPubData: bob.sigPrivateKey.publicKey.rawRepresentation
        )
        let fakeSigID = IdentityManager.deriveRecipientID(
            dhPubData: bob.dhPrivateKey.publicKey.rawRepresentation,
            sigPubData: mallory.sigPrivateKey.publicKey.rawRepresentation
        )
        precondition(boundID == bob.recipientID && boundID.count == 16, "recipientID bound to both keys")
        precondition(boundID != fakeSigID, "swapping sigPub changes recipientID")

        let env1 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", to: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        let env2 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", to: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(env1.ephemeralPub != env2.ephemeralPub, "unique ephemeral key per envelope")
        precondition(env1.ciphertext != env2.ciphertext, "unique ciphertext per envelope")

        let opened1 = try CryptoEnvelopeEngine.open(env1, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(opened1.text == "Hemligt möte kl 19", "bob decrypted text")

        let voiceSamples: [Float] = [0.25, -0.5, 0.75, -0.125]
        let voiceEnv = try CryptoEnvelopeEngine.sealVoice(samples: voiceSamples, sampleRate: 48_000, profile: "dimma", to: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        let openedVoice = try CryptoEnvelopeEngine.open(voiceEnv, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(openedVoice.kind == "voice" && openedVoice.voiceProfile == "dimma", "voice metadata preserved")
        precondition(openedVoice.audioSamples?.count == 4, "voice sample count preserved")

        var failedWrongRecipient = false
        do { _ = try CryptoEnvelopeEngine.open(env1, recipient: mallory) } catch { failedWrongRecipient = true }
        precondition(failedWrongRecipient, "wrong recipient rejected")

        let forged = EncryptedEnvelope(
            v: env1.v, envelopeID: env1.envelopeID, kind: env1.kind, recipientID: env1.recipientID,
            senderDHPub: env1.senderDHPub, senderSigPub: env1.senderSigPub,
            ephemeralPub: env1.ephemeralPub, ciphertext: env1.ciphertext,
            signature: Data(repeating: 0, count: 64).base64EncodedString(), createdAt: env1.createdAt
        )
        var failedForgery = false
        do { _ = try CryptoEnvelopeEngine.open(forged, recipient: bob) } catch { failedForgery = true }
        precondition(failedForgery, "forged signature rejected")

        let fetchData = try RelayClient.shared.buildFetchBody(identity: bob, now: 1_700_000_000)
        let fetchReq = try JSONDecoder().decode(RelayClient.FetchRequest.self, from: fetchData)
        precondition(fetchReq.recipientID == bob.recipientID, "fetch recipientID matches")
        let signedMsg = Data("rabbit-fetch-v1|\(fetchReq.recipientID)|\(fetchReq.dhPub)|\(fetchReq.timestamp)".utf8)
        let sigBytes = Data(base64Encoded: fetchReq.signature)!
        precondition(bob.sigPrivateKey.publicKey.isValidSignature(sigBytes, for: signedMsg), "fetch Ed25519 signature valid")

        print("PASS: bound recipientID, E2EE text & voice sealing, forward secrecy, forgery rejection, relay fetch signing")
    }
}