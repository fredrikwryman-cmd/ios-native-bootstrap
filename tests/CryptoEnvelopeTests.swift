import Foundation
import CryptoKit

@main
struct CryptoEnvelopeTests {
    static func main() throws {
        let alice = IdentityManager(ephemeral: true)
        let bob = IdentityManager(ephemeral: true)
        let mallory = IdentityManager(ephemeral: true)
        alice.updateDisplayName("Alice-Test")

        let bobDHB64 = bob.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let bobSigB64 = bob.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let aliceSigB64 = alice.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()

        // ETAPP 10: queues replace every global user ID. deriveRecipientID survives only as a local key
        // for the contact list and never leaves the device.
        let boundID = IdentityManager.deriveRecipientID(
            dhPubData: bob.dhPrivateKey.publicKey.rawRepresentation,
            sigPubData: bob.sigPrivateKey.publicKey.rawRepresentation
        )
        let fakeSigID = IdentityManager.deriveRecipientID(
            dhPubData: bob.dhPrivateKey.publicKey.rawRepresentation,
            sigPubData: mallory.sigPrivateKey.publicKey.rawRepresentation
        )
        precondition(boundID.count == 16, "local contact key bound to both keys")
        precondition(boundID != fakeSigID, "swapping sigPub changes the local contact key")

        // Queues: the id is the hash of the token, so nothing has to be stored to authorize a fetch.
        guard let bobInbox = RelayQueue.create(), let aliceInbox = RelayQueue.create() else { preconditionFailure("queue could not be created") }
        precondition(bobInbox.isConsistent && aliceInbox.isConsistent, "queueId is the hash of its own token")
        precondition(bobInbox.queueId.count == 64 && bobInbox.queueId.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "64 lowercase hex characters")
        precondition(bobInbox.queueId != aliceInbox.queueId, "every queue is a fresh one")
        precondition(RelayQueue(queueId: bobInbox.queueId, fetchToken: aliceInbox.fetchToken).isConsistent == false, "a mismatched pair is detected")

        let env1 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        let env2 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(env1.ephemeralPub != env2.ephemeralPub, "unique ephemeral key per envelope")
        precondition(env1.ciphertext != env2.ciphertext, "unique ciphertext per envelope")
        precondition(env1.v == 2, "envelope format v2")

        // ETAPP 10: nothing on the wire names either party. Encoding the envelope must produce exactly
        // these six fields, so a regression that re-adds an identifier fails here.
        let onWire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(env1)) as? [String: Any] ?? [:]
        precondition(Set(onWire.keys) == ["v", "envelopeID", "kind", "ephemeralPub", "ciphertext", "createdAt"],
                     "envelope carries no sender or recipient identifier, got \(Set(onWire.keys).sorted())")

        let opened1 = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(opened1.text == "Hemligt möte kl 19", "bob decrypted text")
        precondition(opened1.senderSigPub == aliceSigB64, "sender identity recovered from inside the ciphertext")

        let voiceSamples: [Float] = [0.25, -0.5, 0.75, -0.125]
        let voiceEnv = try CryptoEnvelopeEngine.sealVoice(samples: voiceSamples, sampleRate: 48_000, profile: "dimma", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        let openedVoice = try CryptoEnvelopeEngine.open(voiceEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(openedVoice.kind == "voice" && openedVoice.voiceProfile == "dimma", "voice metadata preserved")
        precondition(openedVoice.audioSamples?.count == 4, "voice sample count preserved")

        // The introduction that completes a QR pairing.
        let introEnv = try CryptoEnvelopeEngine.sealIntroduction(replyQueue: aliceInbox, toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(introEnv.kind == "text", "an introduction looks like any other envelope to the relay")
        let openedIntro = try CryptoEnvelopeEngine.open(introEnv, fromQueue: bobInbox.queueId, recipient: bob)
        precondition(openedIntro.kind == "intro", "introduction recognised after decryption")
        precondition(openedIntro.replyQueue == aliceInbox, "reply queue handed over intact")
        precondition(openedIntro.text == "Alice-Test", "sender name carried in the introduction")

        var failedWrongRecipient = false
        do { _ = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, recipient: mallory) } catch { failedWrongRecipient = true }
        precondition(failedWrongRecipient, "wrong recipient rejected")

        // ETAPP 10: the signature covers the queue, so an envelope cannot be replayed into another one.
        var failedReplay = false
        do { _ = try CryptoEnvelopeEngine.open(env1, fromQueue: aliceInbox.queueId, recipient: bob) } catch { failedReplay = true }
        precondition(failedReplay, "envelope replayed into another queue rejected")

        var failedWrongSender = false
        do { _ = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: bobSigB64, recipient: bob) } catch { failedWrongSender = true }
        precondition(failedWrongSender, "envelope from an unexpected sender rejected")

        // Tampering with the ciphertext breaks the AEAD tag before any signature is even read.
        var raw = Data(base64Encoded: env1.ciphertext)!
        raw[raw.count - 1] ^= 0x01
        let forged = EncryptedEnvelope(v: env1.v, envelopeID: env1.envelopeID, kind: env1.kind,
                                       ephemeralPub: env1.ephemeralPub, ciphertext: raw.base64EncodedString(), createdAt: env1.createdAt)
        var failedForgery = false
        do { _ = try CryptoEnvelopeEngine.open(forged, fromQueue: bobInbox.queueId, recipient: bob) } catch { failedForgery = true }
        precondition(failedForgery, "tampered ciphertext rejected")

        // ETAPP 09: fast paketvaddering. Allt som lamnar telefonen ska ha en av exakt tva storlekar.
        func wireBytes(_ env: EncryptedEnvelope) -> Int { Data(base64Encoded: env.ciphertext)?.count ?? -1 }
        precondition(wireBytes(env1) == 4096, "kort text hamnar i 4096-hinken")
        precondition(wireBytes(env2) == 4096, "samma text ger samma storlek")
        precondition(wireBytes(voiceEnv) == 4096, "kort rostklipp ryms i den minsta hinken")
        precondition(wireBytes(introEnv) == 4096, "en introduktion ser likadan ut som ett kort meddelande")

        let langText = String(repeating: "x", count: 9_000)
        let langEnv = try CryptoEnvelopeEngine.sealText(langText, toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(wireBytes(langEnv) == 65_536, "text over 4096-hinken hamnar i 65536-hinken")
        let openedLang = try CryptoEnvelopeEngine.open(langEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(openedLang.text == langText, "lang text overlever vadderingen oforandrad")

        let langVoice = try CryptoEnvelopeEngine.sealVoice(samples: [Float](repeating: 0.1, count: 8_000), sampleRate: 48_000, profile: "dimma", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(wireBytes(langVoice) == 65_536, "ett riktigt rostklipp hamnar i 65536-hinken")
        let openedLangVoice = try CryptoEnvelopeEngine.open(langVoice, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob)
        precondition(openedLangVoice.audioSamples?.count == 8_000, "alla sampel overlever vadderingen")

        // Nyttolast over den storsta hinken avvisas i stallet for att skickas i klartext-storlek.
        var failedTooLarge = false
        do { _ = try CryptoEnvelopeEngine.sealText(String(repeating: "y", count: 70_000), toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice) }
        catch { failedTooLarge = true }
        precondition(failedTooLarge, "nyttolast over taket avvisas")

        // Ramen sjalv: fel versionsbyte och fel langd slipper inte igenom.
        let ram = try PaddedEnvelopeFrame.pad(Data("hej".utf8))
        precondition(ram.count == 4096 - 28, "ramen ar 28 B mindre an hinken, nonce och tagg tillkommer")
        let ramPayload = try PaddedEnvelopeFrame.unpad(ram)
        precondition(ramPayload == Data("hej".utf8), "nyttolasten lases tillbaka och paddingen kastas")
        var brutenVersion = ram; brutenVersion[brutenVersion.startIndex] = 0x01
        var failedVersion = false
        do { _ = try PaddedEnvelopeFrame.unpad(brutenVersion) } catch { failedVersion = true }
        precondition(failedVersion, "fel versionsbyte avvisas")
        var failedLength = false
        do { _ = try PaddedEnvelopeFrame.unpad(ram.dropLast()) } catch { failedLength = true }
        precondition(failedLength, "ram med fel langd avvisas")

        // Den inre ramen: langdprefix, header och meddelande.
        let packed = try SignedPayloadFrame.pack(header: Data("HDR".utf8), message: Data("MSG".utf8))
        let unpacked = try SignedPayloadFrame.unpack(packed)
        precondition(unpacked.header == Data("HDR".utf8) && unpacked.message == Data("MSG".utf8), "inre ramen packas och lases tillbaka")
        var failedInner = false
        do { _ = try SignedPayloadFrame.unpack(Data([0x00])) } catch { failedInner = true }
        precondition(failedInner, "for kort inre ram avvisas")

        let fetchData = try RelayClient.shared.buildFetchBody(queue: bobInbox)
        let fetchReq = try JSONDecoder().decode(RelayClient.FetchRequest.self, from: fetchData)
        precondition(fetchReq.queueId == bobInbox.queueId, "fetch addresses the queue")
        precondition(fetchReq.fetchToken == bobInbox.fetchToken, "fetch proves ownership with the token")
        precondition(RelayQueue.queueId(forToken: fetchReq.fetchToken) == fetchReq.queueId, "server can rederive the id from the token alone")

        print("PASS: pairwise queues, E2EE text, voice and introductions, sender identity inside the ciphertext, queue-bound signatures, padded frames")
    }
}
