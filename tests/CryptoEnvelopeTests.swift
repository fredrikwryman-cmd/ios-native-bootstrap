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

        // Fails the test unless the call throws the exact envelope error expected. Several of the checks
        // below would also "pass" for the wrong reason if they only asserted that something threw.
        func expectError(_ expected: CryptoEnvelopeEngine.EnvelopeError, _ what: String, _ body: () throws -> Void) {
            do {
                try body()
                preconditionFailure("\(what): expected \(expected), nothing was thrown")
            } catch let err as CryptoEnvelopeEngine.EnvelopeError {
                precondition(String(describing: err) == String(describing: expected), "\(what): expected \(expected), got \(err)")
            } catch {
                preconditionFailure("\(what): expected \(expected), got \(error)")
            }
        }
        func expectThrow(_ what: String, _ body: () throws -> Void) {
            do { try body(); preconditionFailure("\(what): expected a failure, nothing was thrown") } catch {}
        }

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

        // ETAPP 11: pair two ratchets the way the app does. The side that scans the QR code initiates and
        // publishes the key it chose; the side that shared the code replays that step, rotates its own
        // key and opens a sending chain of its own.
        func pair(initiator: IdentityManager, responder: IdentityManager,
                  initiatorSends: RelayQueue, responderSends: RelayQueue,
                  storage: InMemoryRatchetStorage, prefix: String) throws -> (send: RatchetSession, recv: RatchetSession) {
            let initiated = try DoubleRatchet.initiate(
                identityDHPrivate: initiator.dhPrivateKey.rawRepresentation,
                localSigPub: initiator.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                peerIdentityDHPublic: responder.dhPrivateKey.publicKey.rawRepresentation,
                peerSigPub: responder.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                sendQueueId: initiatorSends.queueId, recvQueueId: responderSends.queueId)
            let responded = try DoubleRatchet.respond(
                identityDHPrivate: responder.dhPrivateKey.rawRepresentation,
                localSigPub: responder.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                peerIdentityDHPublic: initiator.dhPrivateKey.publicKey.rawRepresentation,
                peerSigPub: initiator.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                peerRatchetPublic: Data(base64Encoded: initiated.announce)!,
                sendQueueId: responderSends.queueId, recvQueueId: initiatorSends.queueId)
            let a = RatchetSession(stateKey: "\(prefix).initiator", storage: storage)
            let b = RatchetSession(stateKey: "\(prefix).responder", storage: storage)
            a.commit(initiated.state)
            b.commit(responded)
            return (a, b)
        }

        let storage = InMemoryRatchetStorage()
        let sessions = try pair(initiator: alice, responder: bob, initiatorSends: bobInbox, responderSends: aliceInbox,
                                storage: storage, prefix: "main")
        let aliceSession = sessions.send, bobSession = sessions.recv

        let alicePaired = try aliceSession.loadState(), bobPaired = try bobSession.loadState()
        precondition(alicePaired.rootChainKey != bobPaired.rootChainKey,
                     "right after pairing the responder stands one root step ahead, having already opened its own sending chain")
        precondition(alicePaired.sendChainKey != nil && alicePaired.recvChainKey == nil,
                     "the initiator can send at once and has nothing to receive with yet")
        precondition(bobPaired.sendChainKey != nil && bobPaired.recvChainKey != nil,
                     "the responder can both send and receive straight away")

        let env1 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        let env2 = try CryptoEnvelopeEngine.sealText("Hemligt möte kl 19", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        precondition(env1.ephemeralPub != env2.ephemeralPub, "unique ephemeral key per envelope")
        precondition(env1.ciphertext != env2.ciphertext, "unique ciphertext per envelope")
        precondition(env1.v == 2, "envelope format v2")

        // ETAPP 10: nothing on the wire names either party. Encoding the envelope must produce exactly
        // these six fields, so a regression that re-adds an identifier fails here. ETAPP 11 adds nothing
        // to the wire: the ratchet header travels inside the ciphertext.
        let onWire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(env1)) as? [String: Any] ?? [:]
        precondition(Set(onWire.keys) == ["v", "envelopeID", "kind", "ephemeralPub", "ciphertext", "createdAt"],
                     "envelope carries no sender or recipient identifier, got \(Set(onWire.keys).sorted())")

        let opened1 = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        precondition(opened1.text == "Hemligt möte kl 19", "bob decrypted text")
        precondition(opened1.senderSigPub == aliceSigB64, "sender identity recovered from inside the ciphertext")

        let voiceSamples: [Float] = [0.25, -0.5, 0.75, -0.125]
        let voiceEnv = try CryptoEnvelopeEngine.sealVoice(samples: voiceSamples, sampleRate: 48_000, profile: "dimma", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        let openedVoice = try CryptoEnvelopeEngine.open(voiceEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        precondition(openedVoice.kind == "voice" && openedVoice.voiceProfile == "dimma", "voice metadata preserved")
        precondition(openedVoice.audioSamples?.count == 4, "voice sample count preserved")

        // The introduction that completes a QR pairing. It is the one envelope without a ratchet header,
        // because there is no shared chain yet; it is what establishes one.
        let announce = try DoubleRatchet.publicKeyBase64(ofPrivate: try aliceSession.loadState().myCurrentDHPrivate)
        let introEnv = try CryptoEnvelopeEngine.sealIntroduction(replyQueue: aliceInbox, ratchetPublicBase64: announce, toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(introEnv.kind == "text", "an introduction looks like any other envelope to the relay")
        let openedIntro = try CryptoEnvelopeEngine.open(introEnv, fromQueue: bobInbox.queueId, recipient: bob)
        precondition(openedIntro.kind == "intro", "introduction recognised after decryption")
        precondition(openedIntro.replyQueue == aliceInbox, "reply queue handed over intact")
        precondition(openedIntro.text == "Alice-Test", "sender name carried in the introduction")
        precondition(openedIntro.ratchetPub == announce, "the introduction publishes the initiator's ratchet key")

        expectError(.corruptedCiphertext, "wrong recipient") {
            _ = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, recipient: mallory, ratchet: bobSession)
        }

        // ETAPP 10: the signature covers the queue, so an envelope cannot be replayed into another one.
        expectError(.invalidSignature, "envelope replayed into another queue") {
            _ = try CryptoEnvelopeEngine.open(env1, fromQueue: aliceInbox.queueId, recipient: bob, ratchet: bobSession)
        }

        expectError(.invalidSignature, "envelope from an unexpected sender") {
            _ = try CryptoEnvelopeEngine.open(env1, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: bobSigB64, recipient: bob, ratchet: bobSession)
        }

        // Tampering with the ciphertext breaks the AEAD tag before any signature is even read.
        var raw = Data(base64Encoded: env1.ciphertext)!
        raw[raw.count - 1] ^= 0x01
        let forged = EncryptedEnvelope(v: env1.v, envelopeID: env1.envelopeID, kind: env1.kind,
                                       ephemeralPub: env1.ephemeralPub, ciphertext: raw.base64EncodedString(), createdAt: env1.createdAt)
        expectError(.corruptedCiphertext, "tampered ciphertext") {
            _ = try CryptoEnvelopeEngine.open(forged, fromQueue: bobInbox.queueId, recipient: bob, ratchet: bobSession)
        }

        // ETAPP 11: a ratcheted envelope cannot be opened without the ratchet, so stripping the state
        // does not fall back to the Etapp 10 format.
        expectError(.invalidPayload, "ratcheted envelope opened without a ratchet") {
            _ = try CryptoEnvelopeEngine.open(voiceEnv, fromQueue: bobInbox.queueId, recipient: bob)
        }

        // ETAPP 09: fast paketvaddering. Allt som lamnar telefonen ska ha en av exakt tva storlekar.
        func wireBytes(_ env: EncryptedEnvelope) -> Int { Data(base64Encoded: env.ciphertext)?.count ?? -1 }
        precondition(wireBytes(env1) == 4096, "kort text hamnar i 4096-hinken")
        precondition(wireBytes(env2) == 4096, "samma text ger samma storlek")
        precondition(wireBytes(voiceEnv) == 4096, "kort rostklipp ryms i den minsta hinken")
        precondition(wireBytes(introEnv) == 4096, "en introduktion ser likadan ut som ett kort meddelande")

        let langText = String(repeating: "x", count: 9_000)
        let langEnv = try CryptoEnvelopeEngine.sealText(langText, toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        precondition(wireBytes(langEnv) == 65_536, "text over 4096-hinken hamnar i 65536-hinken")
        let openedLang = try CryptoEnvelopeEngine.open(langEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        precondition(openedLang.text == langText, "lang text overlever vadderingen oforandrad")

        let langVoice = try CryptoEnvelopeEngine.sealVoice(samples: [Float](repeating: 0.1, count: 8_000), sampleRate: 48_000, profile: "dimma", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        precondition(wireBytes(langVoice) == 65_536, "ett riktigt rostklipp hamnar i 65536-hinken")
        let openedLangVoice = try CryptoEnvelopeEngine.open(langVoice, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        precondition(openedLangVoice.audioSamples?.count == 8_000, "alla sampel overlever vadderingen")

        // A 0.5s and a 5s 48 kHz clip previously exceeded the padded wire limit as PCM.
        // Round-trip real AAC packets through the same ratchet and verify duration and sound.
        for duration in [0.5, 5.0] {
            let sound = (0..<Int(48_000 * duration)).map { i -> Float in
                let t = Double(i) / 48_000.0
                return Float(0.35 * sin(2 * Double.pi * 440 * t) + 0.12 * sin(2 * Double.pi * 960 * t))
            }
            let compressed = try CryptoEnvelopeEngine.sealVoice(samples: sound, sampleRate: 48_000, profile: "dimma", toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
            precondition([4096, 65536].contains(wireBytes(compressed)), "compressed voice keeps fixed padding")
            let decoded = try CryptoEnvelopeEngine.open(compressed, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
            precondition(decoded.sampleRate == 24_000 && decoded.audioSamples?.count == Int(24_000 * duration), "AAC preserves duration")
            precondition(decoded.audioSamples?.contains(where: { abs($0) > 0.05 }) == true, "AAC output is not silence")
            precondition(decoded.voiceProfile == "dimma", "voice profile remains authenticated")
        }

        // Nyttolast over den storsta hinken avvisas i stallet for att skickas i klartext-storlek, och
        // ratchetens tillstand ska inte rubbas av ett kuvert som aldrig blev till.
        // Nyttolast over den storsta hinken avvisas i stallet for att skickas i klartext-storlek, och
        // ratchetens tillstand ska inte rubbas av ett kuvert som aldrig blev till.
        let beforeTooLarge = try aliceSession.loadState()
        expectThrow("nyttolast over taket") {
            _ = try CryptoEnvelopeEngine.sealText(String(repeating: "y", count: 70_000), toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        }
        let afterTooLarge = try aliceSession.loadState()
        precondition(afterTooLarge == beforeTooLarge, "ett kuvert som inte kunde forseglas flyttar inte ratcheten")

        // =============== ETAPP 14: systemnotiser ===============

        // En skarmdumpsvarning ska se ut som ett vanligt textkuvert pa tradet, ratchetas som allt annat
        // och bara kunna bara en token ur den stangda listan.
        let sysEnv = try CryptoEnvelopeEngine.sealSystem(.screenshot, toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aliceSession)
        precondition(sysEnv.kind == "text", "en notis far inte ga att skilja fran ett meddelande pa tradet")
        precondition(wireBytes(sysEnv) == 4096, "en notis hamnar i samma hink som ett kort meddelande")
        let openedSys = try CryptoEnvelopeEngine.open(sysEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        precondition(openedSys.kind == "system", "mottagaren ska se den som en notis")
        precondition(openedSys.text == SystemNotice.screenshot.rawValue, "token ska komma fram oforandrad")
        precondition(SystemNotice(rawValue: openedSys.text ?? "") == .screenshot, "token ska ga att tolka")
        precondition(openedSys.audioSamples == nil && openedSys.replyQueue == nil, "en notis bar inget annat")

        // Samma kuvert en gang till ska inte ga att oppna: notisen ar ratchetad som allt annat.
        expectThrow("notis som spelas upp igen") {
            _ = try CryptoEnvelopeEngine.open(sysEnv, fromQueue: bobInbox.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bobSession)
        }

        // En notis med en token som inte finns i listan ska avvisas, inte visas som okand. Det ar det
        // som hindrar motparten fran att satta egna ord i anvandarens chattflode.
        precondition(SystemNotice(rawValue: "hacked") == nil, "bara kanda tokens far finnas")
        // ETAPP 17: listan ar fortfarande sluten, men skrivsignalen hor nu till den. Tva tokens, inga
        // fler, och fortfarande inget som gar att hitta pa utifran.
        precondition(SystemNotice.allCases.count == 2, "listan ar stangd: skarmdump och skriver")
        precondition(Set(SystemNotice.allCases.map(\.rawValue)) == ["screenshot", "typing"],
                     "listan ska innehalla exakt de tva kanda tokens")
        // Skrivsignalen gar samma ratchetade vag som skarmdumpsvarningen: samma sealSystem, samma
        // yttre kind, samma vadderade hink. Den forseglas inte har, eftersom ett kuvert till pa samma
        // ratchet skulle flytta kedjan och de senare proven i filen matter just var kedjan star.
        // Att vagen ar densamma kontrolleras i stallet statiskt i tests/studio-bridge.test.mjs.
        let typingNotice = SystemNotice.typing
        precondition(typingNotice.rawValue == "typing", "skrivsignalens token ska heta typing")

        // =============== ETAPP 11: forward secrecy och nyckelrotation ===============
        // Egen parning med rena raknare, sa att sekvensen nedan gar att folja exakt.
        let fsStorage = InMemoryRatchetStorage()
        guard let abQueue = RelayQueue.create(), let baQueue = RelayQueue.create() else { preconditionFailure("queue could not be created") }
        let fs = try pair(initiator: alice, responder: bob, initiatorSends: abQueue, responderSends: baQueue,
                          storage: fsStorage, prefix: "fs")
        let aSend = fs.send, bRecv = fs.recv
        let aliceDHB64 = alice.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()

        func aliceSays(_ text: String) throws -> EncryptedEnvelope {
            try CryptoEnvelopeEngine.sealText(text, toQueue: abQueue.queueId, recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64, sender: alice, ratchet: aSend)
        }
        func bobReads(_ env: EncryptedEnvelope) throws -> String? {
            try CryptoEnvelopeEngine.open(env, fromQueue: abQueue.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bRecv).text
        }
        func bobSays(_ text: String) throws -> EncryptedEnvelope {
            try CryptoEnvelopeEngine.sealText(text, toQueue: baQueue.queueId, recipientDHPubBase64: aliceDHB64,
                                              recipientSigPubBase64: aliceSigB64, sender: bob, ratchet: bRecv)
        }
        func aliceReads(_ env: EncryptedEnvelope) throws -> String? {
            try CryptoEnvelopeEngine.open(env, fromQueue: baQueue.queueId, expectedSenderSigPubBase64: bobSigB64, recipient: alice, ratchet: aSend).text
        }

        // Flera meddelanden i rad i samma riktning: den symmetriska kedjan gar ett steg per meddelande.
        let a1 = try aliceSays("ett"), a2 = try aliceSays("tva"), a3 = try aliceSays("tre")
        precondition(a1.ciphertext != a2.ciphertext && a2.ciphertext != a3.ciphertext, "varje meddelande far en egen nyckel")
        let read1 = try bobReads(a1), read2 = try bobReads(a2), read3 = try bobReads(a3)
        precondition(read1 == "ett", "forsta meddelandet i kedjan")
        precondition(read2 == "tva", "andra meddelandet i kedjan")
        precondition(read3 == "tre", "tredje meddelandet i kedjan")
        let afterThree = try aSend.loadState()
        let bobAfterThree = try bRecv.loadState()
        precondition(afterThree.sendCount == 3, "sandkedjan gick tre steg")
        precondition(bobAfterThree.recvCount == 3, "mottagarkedjan gick tre steg")
        precondition(afterThree.sendChainKey == bobAfterThree.recvChainKey,
                     "sandarens och mottagarens kedjenycklar foljs at steg for steg")

        // Riktningsbyte: Bobs svar bar en ny ratchetnyckel, vilket vrider DH-ratcheten hos Alice.
        let aliceKeyBeforeTurn = afterThree.myCurrentDHPrivate
        let b1 = try bobSays("svar ett")
        let readB1 = try aliceReads(b1)
        precondition(readB1 == "svar ett", "svaret i andra riktningen")
        let afterTurn = try aSend.loadState()
        precondition(aliceKeyBeforeTurn != afterTurn.myCurrentDHPrivate, "mottagning av en ny motpartsnyckel roterar den egna nyckeln")
        precondition(afterTurn.sendCount == 0, "en ny sandkedja borjar om")
        precondition(afterTurn.previousSendCount == 3, "den nya kedjan minns den forras langd")

        // Och tillbaka igen, flera varv, sa att bada sidor vrider ratcheten om vartannat.
        let a4 = try aliceSays("fyra")
        let read4 = try bobReads(a4)
        precondition(read4 == "fyra", "forsta meddelandet efter rotationen")
        let b2 = try bobSays("svar tva"), b3 = try bobSays("svar tre")
        let readB2 = try aliceReads(b2), readB3 = try aliceReads(b3)
        precondition(readB2 == "svar tva", "andra varvet, forsta svaret")
        precondition(readB3 == "svar tre", "andra varvet, andra svaret")
        let afterSecondTurn = try aSend.loadState()
        precondition(afterSecondTurn.myCurrentDHPrivate != afterTurn.myCurrentDHPrivate, "andra varvet roterar nyckeln igen")
        precondition(afterSecondTurn.myCurrentDHPrivate != aliceKeyBeforeTurn, "ingen nyckel kommer tillbaka")
        let a5 = try aliceSays("fem")
        let read5 = try bobReads(a5)
        precondition(read5 == "fem", "tredje varvet")

        // Bada sidor har samma bild av varandras nycklar nar varvet ar klart.
        let aliceNow = try aSend.loadState(), bobNow = try bRecv.loadState()
        let alicePubNow = try DoubleRatchet.publicKeyBase64(ofPrivate: aliceNow.myCurrentDHPrivate)
        let bobPubNow = try DoubleRatchet.publicKeyBase64(ofPrivate: bobNow.myCurrentDHPrivate)
        precondition(alicePubNow == bobNow.peerCurrentDHPublic.base64EncodedString(), "bob kanner alices nuvarande ratchetnyckel")
        // Bob roterade nar han last a5, sa han ligger ett steg fore. Alice far hans nya nyckel forst med
        // nasta meddelande, vilket ar ratchetens normala vilolage.
        precondition(bobPubNow != aliceNow.peerCurrentDHPublic.base64EncodedString(), "bob har redan roterat vidare")
        let b4 = try bobSays("svar fyra")
        let readB4 = try aliceReads(b4)
        precondition(readB4 == "svar fyra", "alice hinner ikapp")
        let aliceCaughtUp = try aSend.loadState()
        precondition(bobPubNow == aliceCaughtUp.peerCurrentDHPublic.base64EncodedString(), "alice har tagit emot bobs nya nyckel")

        // Bevis pa forward secrecy: ett inspelat kuvert gar inte att oppna igen nar kedjan har gatt vidare.
        let recorded = try aliceSays("inspelat")
        let bobBefore = fsStorage.snapshot("fs.responder")!
        let readRecorded = try bobReads(recorded)
        precondition(readRecorded == "inspelat", "kuvertet gick att oppna en gang")
        let bobAfter = fsStorage.snapshot("fs.responder")!
        precondition(bobBefore != bobAfter, "oppningen forbrukade tillstandet")
        precondition(bobBefore.recvChainKey != bobAfter.recvChainKey, "kedjenyckeln som oppnade kuvertet finns inte kvar")
        expectThrow("samma kuvert en andra gang") { _ = try bobReads(recorded) }

        // Och for att visa att det ar nyckelmaterialet och inte bara en raknare som ar borta: med det
        // forbrukade tillstandet aterstallt gar samma kuvert att oppna, med det framflyttade gar det inte.
        fsStorage.restore(bobBefore, for: "fs.responder")
        let readAgain = try bobReads(recorded)
        precondition(readAgain == "inspelat", "med det forbrukade tillstandet aterstallt gar kuvertet att oppna")
        fsStorage.restore(bobAfter, for: "fs.responder")
        expectThrow("inspelat kuvert mot det framflyttade tillstandet") { _ = try bobReads(recorded) }

        // Ett manipulerat kuvert far inte rora det sparade tillstandet.
        let liveMessage = try aliceSays("ska fortfarande ga att lasa")
        var tampered = Data(base64Encoded: liveMessage.ciphertext)!
        tampered[tampered.startIndex + 17] ^= 0xff
        let brokenEnv = EncryptedEnvelope(v: liveMessage.v, envelopeID: liveMessage.envelopeID, kind: liveMessage.kind,
                                          ephemeralPub: liveMessage.ephemeralPub, ciphertext: tampered.base64EncodedString(),
                                          createdAt: liveMessage.createdAt)
        let stateBeforeAttack = fsStorage.snapshot("fs.responder")!
        expectError(.corruptedCiphertext, "manipulerat kuvert") { _ = try bobReads(brokenEnv) }
        precondition(fsStorage.snapshot("fs.responder")! == stateBeforeAttack, "ett manipulerat kuvert lamnar tillstandet orort")

        // Samma sak for ett kuvert vars signerade falt har andrats: signaturen tacker ratchet-huvudet
        // och kuvertets ovriga falt, sa det avvisas innan ratcheten rors.
        let restamped = EncryptedEnvelope(v: liveMessage.v, envelopeID: liveMessage.envelopeID, kind: liveMessage.kind,
                                          ephemeralPub: liveMessage.ephemeralPub, ciphertext: liveMessage.ciphertext,
                                          createdAt: liveMessage.createdAt + 1)
        expectError(.invalidSignature, "andrad tidsstampel") { _ = try bobReads(restamped) }
        precondition(fsStorage.snapshot("fs.responder")! == stateBeforeAttack, "inte heller ett andrat huvud flyttar tillstandet")

        // Ett kuvert fran fel ko avvisas ocksa utan att rora tillstandet.
        expectError(.invalidSignature, "kuvert flyttat till fel ko") {
            _ = try CryptoEnvelopeEngine.open(liveMessage, fromQueue: baQueue.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bRecv)
        }
        precondition(fsStorage.snapshot("fs.responder")! == stateBeforeAttack, "fel ko flyttar inte tillstandet")

        // Och efter alla avvisade kuvert gar det riktiga fortfarande att lasa.
        let readLive = try bobReads(liveMessage)
        precondition(readLive == "ska fortfarande ga att lasa", "konversationen overlever angreppen")

        // Ett glapp storre an maxSkip behandlas som en trasig konversation i stallet for att malas igenom.
        var far = try aSend.loadState()
        far.sendCount += DoubleRatchet.maxSkip + 2
        aSend.commit(far)
        let unreachable = try aliceSays("for langt fram")
        expectThrow("glapp over maxSkip") { _ = try bobReads(unreachable) }

        // Sjalvtestets loopback: tva separata tillstand pa samma ko och samma enhet, ett per roll.
        let loopStorage = InMemoryRatchetStorage()
        guard let loop = RelayQueue.create() else { preconditionFailure("queue could not be created") }
        let demoPeer = IdentityManager(ephemeral: true)
        demoPeer.updateDisplayName("Testkontakt (E2EE)")
        let loopSessions = try pair(initiator: alice, responder: demoPeer, initiatorSends: loop, responderSends: loop,
                                    storage: loopStorage, prefix: "loop")
        let meSide = loopSessions.send, peerSide = loopSessions.recv
        let demoDHB64 = demoPeer.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let demoSigB64 = demoPeer.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let toPeer = try CryptoEnvelopeEngine.sealText("hej mig sjalv", toQueue: loop.queueId, recipientDHPubBase64: demoDHB64, recipientSigPubBase64: demoSigB64, sender: alice, ratchet: meSide)
        let atPeer = try CryptoEnvelopeEngine.open(toPeer, fromQueue: loop.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: demoPeer, ratchet: peerSide)
        precondition(atPeer.text == "hej mig sjalv", "loopbacken levererar till peer-halvan")
        let backToMe = try CryptoEnvelopeEngine.sealText("och tillbaka", toQueue: loop.queueId, recipientDHPubBase64: aliceDHB64,
                                                        recipientSigPubBase64: aliceSigB64, sender: demoPeer, ratchet: peerSide)
        let atMe = try CryptoEnvelopeEngine.open(backToMe, fromQueue: loop.queueId, expectedSenderSigPubBase64: demoSigB64, recipient: alice, ratchet: meSide)
        precondition(atMe.text == "och tillbaka", "loopbacken levererar tillbaka till min halva")
        // Riktningarna delar ko men aldrig kedja: mitt eget utgaende kuvert gar inte att oppna med min
        // egen halva, aven nar det yttre lagret stammer.
        let loopStateBefore = loopStorage.snapshot("loop.initiator")!
        expectThrow("egen riktning oppnad med egen halva") {
            _ = try CryptoEnvelopeEngine.open(toPeer, fromQueue: loop.queueId, expectedSenderSigPubBase64: aliceSigB64, recipient: demoPeer, ratchet: meSide)
        }
        precondition(loopStorage.snapshot("loop.initiator")! == loopStateBefore, "det misslyckade forsoket rorde inte min halva")

        // Ramen sjalv: fel versionsbyte och fel langd slipper inte igenom.
        let ram = try PaddedEnvelopeFrame.pad(Data("hej".utf8))
        precondition(ram.count == 4096 - 28, "ramen ar 28 B mindre an hinken, nonce och tagg tillkommer")
        let ramPayload = try PaddedEnvelopeFrame.unpad(ram)
        precondition(ramPayload == Data("hej".utf8), "nyttolasten lases tillbaka och paddingen kastas")
        var brutenVersion = ram; brutenVersion[brutenVersion.startIndex] = 0x01
        expectThrow("fel versionsbyte") { _ = try PaddedEnvelopeFrame.unpad(brutenVersion) }
        expectThrow("ram med fel langd") { _ = try PaddedEnvelopeFrame.unpad(ram.dropLast()) }

        // Den inre ramen: langdprefix, header och meddelande.
        let packed = try SignedPayloadFrame.pack(header: Data("HDR".utf8), message: Data("MSG".utf8))
        let unpacked = try SignedPayloadFrame.unpack(packed)
        precondition(unpacked.header == Data("HDR".utf8) && unpacked.message == Data("MSG".utf8), "inre ramen packas och lases tillbaka")
        expectThrow("for kort inre ram") { _ = try SignedPayloadFrame.unpack(Data([0x00])) }

        let fetchData = try RelayClient.shared.buildFetchBody(queue: bobInbox)
        let fetchReq = try JSONDecoder().decode(RelayClient.FetchRequest.self, from: fetchData)
        precondition(fetchReq.queueId == bobInbox.queueId, "fetch addresses the queue")
        precondition(fetchReq.fetchToken == bobInbox.fetchToken, "fetch proves ownership with the token")
        precondition(RelayQueue.queueId(forToken: fetchReq.fetchToken) == fetchReq.queueId, "server can rederive the id from the token alone")

        print("PASS: pairwise queues, E2EE text, voice, introductions and ratcheted system notices, sender identity inside the ciphertext, queue-bound signatures, padded frames, per-envelope ratchet with forward secrecy and tamper-safe state")
    }
}
