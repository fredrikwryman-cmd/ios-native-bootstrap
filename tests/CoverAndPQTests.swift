import Foundation
import CryptoKit

/// ETAPP 15: cover traffic and the hybrid key exchange.
///
/// The ticker is replaced with a clock that does not go off by itself, so the rules can be checked
/// without waiting out a 35-second interval. ML-KEM only exists from macOS 26, and the runner is macOS
/// 26, so the real path is exercised there while the classical fallback is checked everywhere.
final class FakeCoverTicker: CoverTrafficTicker {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var delays: [TimeInterval] = []
    private var pending: (() -> Void)?
    var isTicking: Bool { pending != nil }

    func start(after delay: TimeInterval, fire: @escaping () -> Void) {
        starts += 1
        delays.append(delay)
        pending = fire
    }

    func stop() {
        if pending != nil { stops += 1 }
        pending = nil
    }

    /// Lets the wait that is currently armed run out.
    func elapse() {
        guard let fire = pending else { return }
        pending = nil
        fire()
    }
}

@main
struct CoverAndPQTests {
    static func expectThrow(_ what: String, _ body: () throws -> Void) {
        do { try body(); preconditionFailure("FAIL: \(what) borde ha avvisats") } catch {}
    }

    static func main() throws {
        // =============== Cover Traffic: villkoren ===============

        // Varje villkor maste halla. Att slappa ett av dem ar inte en mindre strikt variant av brus utan
        // ett annat beteende: brus fran en last eller bakgrundad app ar i sig en signal.
        var all = CoverTrafficConditions(enabled: true, foreground: true, unlocked: true, circuitUp: true,
                                         pairedDestination: true)
        precondition(all.shouldSend, "FAIL: med allt pa plats ska brus ga ut")
        precondition(all.statusText == "Aktiv: till en parad kontakt", "FAIL: statusraden ska saga vart bruset gar")
        for drop in 0..<4 {
            var one = all
            switch drop {
            case 0: one.enabled = false
            case 1: one.foreground = false
            case 2: one.unlocked = false
            default: one.circuitUp = false
            }
            precondition(!one.shouldSend, "FAIL: villkor \(drop) ensamt ska racka for att tysta brusflodet")
            precondition(!one.statusText.hasPrefix("Aktiv"), "FAIL: statusraden ska saga varfor det ar tyst")
        }
        precondition(CoverTrafficConditions().shouldSend == false, "FAIL: avstangt som standard")
        precondition(CoverTrafficConditions().statusText == "Av", "FAIL: avstangt ska sta som av, inte som pausat")

        // ETAPP 18: en parad kontakt ar INTE langre ett villkor. Det var buggen: en app som tystnar
        // precis nar den saknar kontakter har darmed berattat att den saknar dem, vilket ar exakt det
        // brusflodet finns for att dolja.
        var lonely = all
        lonely.pairedDestination = false
        precondition(lonely.shouldSend, "FAIL: brus ska ga ut aven utan parad kontakt")
        precondition(lonely.statusText == "Aktiv: till en egen decoy-kö",
                     "FAIL: statusraden ska saga att bruset gar till en decoy-ko, fick \(lonely.statusText)")
        precondition(all.shouldSend == lonely.shouldSend,
                     "FAIL: med och utan parning ska bete sig likadant pa traden")

        // Lasets paus namns fore bakgrundens: anvandaren ska fa veta det de kan gora nagot at forst.
        all.unlocked = false
        all.foreground = false
        precondition(all.statusText == "Pausad: appen är låst", "FAIL: laset namns forst, fick \(all.statusText)")


        // =============== ETAPP 18: decoy-destinationen ===============

        // Ko-id:t dras pa samma satt som ett riktigt: 32 slumpade byte som gemen hex. For relayet ar ett
        // ko-id 64 hex-tecken och ingenting mer, sa den har inget att skilja dem at pa.
        let decoyQueue = CoverTraffic.randomQueueId()
        precondition(decoyQueue.count == 64, "FAIL: ett ko-id ar 64 tecken, fick \(decoyQueue.count)")
        precondition(decoyQueue.allSatisfy { $0.isHexDigit && !$0.isUppercase },
                     "FAIL: ko-id:t ska vara gemen hex")
        var drawnQueues = Set<String>()
        for _ in 0..<64 { drawnQueues.insert(CoverTraffic.randomQueueId()) }
        precondition(drawnQueues.count == 64, "FAIL: tva dragningar ska aldrig ge samma ko")

        // Mottagaren ar ett kastnyckelpar: riktiga Curve25519-nycklar, men inga som hor ihop med
        // enhetens identitet och inga som nagonsin lamnar minnet.
        let decoy = CoverDecoy()
        precondition(decoy.queueId.count == 64 && decoy.queueId.allSatisfy { $0.isHexDigit && !$0.isUppercase },
                     "FAIL: decoy-kon ska se ut som vilken ko som helst")
        precondition(Data(base64Encoded: decoy.dhPubBase64)?.count == 32,
                     "FAIL: decoy-mottagarens DH-nyckel ska vara 32 byte")
        precondition(Data(base64Encoded: decoy.sigPubBase64)?.count == 32,
                     "FAIL: decoy-mottagarens signaturnyckel ska vara 32 byte")
        precondition(CoverDecoy().queueId != CoverDecoy().queueId,
                     "FAIL: tva decoy-destinationer ska inte dela ko")
        precondition(CoverDecoy().dhPubBase64 != CoverDecoy().dhPubBase64,
                     "FAIL: varje decoy ska ha sitt eget kastnyckelpar")
        precondition(decoy.queueId == decoy.queueId && decoy.dhPubBase64 == decoy.dhPubBase64,
                     "FAIL: en och samma decoy ska ligga still sa lange appen kor")

        // ETAPP 18b: decoy-kon ar ingens inkorg. Enheten hamtar bara fran koer som hor till en kand
        // kontakt, sa ett paket till den har kon lases aldrig ens - det ar det yttersta skalet till att
        // en decoy-attrapp inte kan dyka upp som ett meddelande eller en notis. Provet visar att
        // adressrummet ar sa stort att en kollision inte ar nagot att rakna med: 32 byte.
        let inboxes = Set((0..<256).map { _ in CoverTraffic.randomQueueId() })
        precondition(inboxes.count == 256, "FAIL: tva koer ska aldrig sammanfalla")
        precondition(!inboxes.contains(decoy.queueId), "FAIL: decoy-kon far inte vara nagon annans inkorg")
        // En riktig inkorg skapas av RelayQueue.create(). Decoy-kon ar ritad ur samma rum men ar
        // aldrig en av dem, och framfor allt lamnas den aldrig till nagon.
        for _ in 0..<32 {
            guard let real = RelayQueue.create() else { preconditionFailure("FAIL: en ko ska ga att skapa") }
            precondition(real.queueId.count == 64, "FAIL: en riktig ko ar ocksa 64 tecken")
            precondition(real.queueId != decoy.queueId, "FAIL: decoy-kon far inte vara nagons inkorg")
        }

        // Och det viktiga: en attrapp till decoy-kon ar ett kuvert som vager exakt lika mycket pa traden
        // som en attrapp till en parad kontakt. Vore den en enda byte annorlunda vore den varre an
        // ingen attrapp alls, for da skulle just de paketen ga att plocka ut.
        let decoySender = IdentityManager(ephemeral: true)
        let toDecoy = try CryptoEnvelopeEngine.sealCover(toQueue: decoy.queueId,
                                                         recipientDHPubBase64: decoy.dhPubBase64,
                                                         recipientSigPubBase64: decoy.sigPubBase64,
                                                         sender: decoySender)
        precondition(toDecoy.kind == "text", "FAIL: en attrapp till decoy-kon ska se ut som ett textkuvert")
        let decoyBytes = Data(base64Encoded: toDecoy.ciphertext)?.count ?? -1
        precondition(decoyBytes == CoverTraffic.wireBytes,
                     "FAIL: en attrapp till decoy-kon ska ligga i samma hink som varje annan attrapp, var \(decoyBytes)")

        // =============== Cover Traffic: intervallet ===============

        // Intervallet ar jamnt plus jitter och far aldrig lamna 15-35 s, aven om dragningen skulle ge ett
        // varde utanfor sitt eget intervall.
        precondition(CoverTrafficSchedule.minimum == 15 && CoverTrafficSchedule.maximum == 35,
                     "FAIL: intervallet ska vara 15-35 sekunder")
        precondition(CoverTrafficSchedule.nextDelay { _ in -1 } == 15, "FAIL: lagsta dragning ger 15 s")
        precondition(CoverTrafficSchedule.nextDelay { _ in 1 } == 35, "FAIL: hogsta dragning ger 35 s")
        precondition(CoverTrafficSchedule.nextDelay { _ in 0 } == 25, "FAIL: mitten ar 25 s")
        precondition(CoverTrafficSchedule.nextDelay { _ in -9 } == 15, "FAIL: en vild dragning klipps till 15 s")
        precondition(CoverTrafficSchedule.nextDelay { _ in 9 } == 35, "FAIL: en vild dragning klipps till 35 s")
        for _ in 0..<200 {
            let d = CoverTrafficSchedule.nextDelay()
            precondition(d >= 15 && d <= 35, "FAIL: slumpat intervall utanfor 15-35 s: \(d)")
        }

        // =============== Cover Traffic: schemalaggaren ===============

        let ticker = FakeCoverTicker()
        var sent = 0
        var draws: [Double] = [-1, 1, 0, -0.5]
        let controller = CoverTrafficController(ticker: ticker, draw: { _ in draws.isEmpty ? 0 : draws.removeFirst() })
        controller.send = { sent += 1 }

        controller.setForeground(true)
        controller.setUnlocked(true)
        controller.setCircuitUp(true)
        controller.setPairedDestination(true)
        precondition(!controller.isRunning && !ticker.isTicking, "FAIL: utan anvandarens reglage gar inget ut")
        precondition(sent == 0, "FAIL: ingenting far ga ut innan reglaget slas pa")

        controller.setEnabled(true)
        precondition(controller.isRunning && ticker.isTicking, "FAIL: med allt pa plats ska vantan starta")
        precondition(ticker.delays == [15], "FAIL: forsta vantan ska komma ur dragningen, fick \(ticker.delays)")

        ticker.elapse()
        precondition(sent == 1 && controller.sentCount == 1, "FAIL: en attrapp ska ha gatt ut")
        precondition(ticker.delays == [15, 35], "FAIL: nasta vantan dras pa nytt, fick \(ticker.delays)")

        ticker.elapse()
        precondition(sent == 2, "FAIL: brusflodet ska fortsatta av sig sjalvt")
        precondition(ticker.delays == [15, 35, 25], "FAIL: varje vantan dras for sig")

        // Bakgrundslage tystar direkt, inte efter den pagaende vantan.
        let stopsBefore = ticker.stops
        controller.setForeground(false)
        precondition(!controller.isRunning && !ticker.isTicking, "FAIL: bakgrundslage ska stoppa klockan direkt")
        precondition(ticker.stops == stopsBefore + 1, "FAIL: den pagaende vantan ska avbrytas")
        ticker.elapse()
        precondition(sent == 2, "FAIL: ingen attrapp efter att appen lamnat forgrunden")

        controller.setForeground(true)
        precondition(controller.isRunning, "FAIL: ater i forgrunden ska brusflodet komma tillbaka")

        // Last app: samma sak, och en timer som redan var i luften far inte fa sista ordet.
        controller.setUnlocked(false)
        precondition(!controller.isRunning, "FAIL: last app ska tysta brusflodet")
        controller.fire()
        precondition(sent == 2, "FAIL: en timer i luften far inte skicka efter att laset stangts")

        // Tappad krets: transporten ar fail-closed, sa det finns inget att skicka over.
        controller.setUnlocked(true)
        precondition(controller.isRunning, "FAIL: upplast ska brusflodet komma tillbaka")
        controller.setCircuitUp(false)
        precondition(!controller.isRunning, "FAIL: utan Tor-krets ska brusflodet tystna")
        controller.setCircuitUp(true)

        // ETAPP 18: att tappa parningen far inte langre tysta brusflodet. Attrapperna gar till en egen
        // decoy-ko i stallet, och utifran ser det likadant ut.
        precondition(controller.isRunning, "FAIL: brusflodet ska ga innan parningen tas bort")
        let sentBeforeUnpairing = sent
        controller.setPairedDestination(false)
        precondition(controller.isRunning, "FAIL: utan parad kontakt ska brusflodet fortsatta")
        ticker.elapse()
        precondition(sent == sentBeforeUnpairing + 1, "FAIL: en attrapp ska ga ut aven utan parad kontakt")
        precondition(controller.conditions.statusText == "Aktiv: till en egen decoy-kö",
                     "FAIL: statusraden ska saga vart attrapperna gar")
        controller.setPairedDestination(true)

        // Samma varde tva ganger ska inte starta om vantan: annars skulle varje ovidkommande handelse
        // flytta nasta attrapp framat och gora intervallet till allt annat an slumpmassigt.
        let startsBefore = ticker.starts
        controller.setForeground(true)
        controller.setEnabled(true)
        precondition(ticker.starts == startsBefore, "FAIL: ett oforandrat villkor ska inte starta om vantan")

        // En brannning tar bade raknaren och klockan.
        controller.reset()
        precondition(!controller.isRunning && controller.sentCount == 0, "FAIL: reset ska nollstalla allt")

        // =============== Cover Traffic: sjalva attrappen ===============

        let alice = IdentityManager(ephemeral: true)
        let bob = IdentityManager(ephemeral: true)
        let bobDHB64 = bob.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let bobSigB64 = bob.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        let aliceSigB64 = alice.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
        guard let bobInbox = RelayQueue.create(), let aliceInbox = RelayQueue.create() else {
            preconditionFailure("FAIL: koerna kunde inte skapas")
        }

        // Samma matt som kuverttesterna anvant sedan Etapp 09: hela den forseglade ladan som gar ut pa
        // traden, nonce och tagg inraknade. Det ar den siffran en observator ser.
        func wireBytes(_ env: EncryptedEnvelope) -> Int { Data(base64Encoded: env.ciphertext)?.count ?? -1 }

        let cover = try CryptoEnvelopeEngine.sealCover(toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64,
                                                       recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(wireBytes(cover) == CoverTraffic.wireBytes,
                     "FAIL: en attrapp ska vara exakt \(CoverTraffic.wireBytes) byte, var \(wireBytes(cover))")
        precondition(wireBytes(cover) == 4096, "FAIL: 4096 byte ar kravet")
        precondition(cover.kind == "text", "FAIL: relayet far inte kunna skilja en attrapp fran ett meddelande")

        // Tva attrapper i rad ska se likadana ut pa traden och anda ha olika kuvert-id, sa att de inte
        // gar att para ihop pa innehall.
        let cover2 = try CryptoEnvelopeEngine.sealCover(toQueue: bobInbox.queueId, recipientDHPubBase64: bobDHB64,
                                                        recipientSigPubBase64: bobSigB64, sender: alice)
        precondition(wireBytes(cover2) == 4096, "FAIL: varje attrapp ar lika stor")
        precondition(cover.envelopeID != cover2.envelopeID, "FAIL: tva attrapper ska ha olika kuvert-id")

        // Mottagaren oppnar den tyst, utan ratchet, och far ingenting att visa.
        let openedCover = try CryptoEnvelopeEngine.open(cover, fromQueue: bobInbox.queueId,
                                                        expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: nil)
        precondition(openedCover.kind == "cover", "FAIL: en attrapp ska kannas igen som en attrapp")
        precondition(openedCover.text == nil && openedCover.audioSamples == nil && openedCover.replyQueue == nil,
                     "FAIL: en attrapp bar ingenting att rita")

        // Och den rorde inget ratchet-tillstand: attrappen ar inte ratchetad, sa samma session star kvar
        // dar den stod och ett riktigt meddelande kan fortfarande oppnas efterat.
        let storage = InMemoryRatchetStorage()
        let aSend = RatchetSession(stateKey: "cover.a", storage: storage)
        let bRecv = RatchetSession(stateKey: "cover.b", storage: storage)
        let started = try DoubleRatchet.initiate(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation, localSigPub: aliceSigB64,
            peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: bobSigB64,
            sendQueueId: bobInbox.queueId, recvQueueId: aliceInbox.queueId)
        aSend.commit(started.state)
        guard let announcedStart = Data(base64Encoded: started.announce) else {
            preconditionFailure("FAIL: den annonserade nyckeln ska ga att avkoda")
        }
        bRecv.commit(try DoubleRatchet.respond(
            identityDHPrivate: bob.dhPrivateKey.rawRepresentation, localSigPub: bobSigB64,
            peerIdentityDHPublic: alice.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: aliceSigB64,
            peerRatchetPublic: announcedStart,
            sendQueueId: aliceInbox.queueId, recvQueueId: bobInbox.queueId))
        let beforeCover = storage.snapshot("cover.b")
        _ = try CryptoEnvelopeEngine.open(cover2, fromQueue: bobInbox.queueId,
                                          expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bRecv)
        precondition(storage.snapshot("cover.b") == beforeCover,
                     "FAIL: en attrapp far inte forbruka ratchet-tillstand")
        let realAfterCover = try CryptoEnvelopeEngine.sealText("Riktigt meddelande", toQueue: bobInbox.queueId,
                                                               recipientDHPubBase64: bobDHB64, recipientSigPubBase64: bobSigB64,
                                                               sender: alice, ratchet: aSend)
        let openedReal = try CryptoEnvelopeEngine.open(realAfterCover, fromQueue: bobInbox.queueId,
                                                       expectedSenderSigPubBase64: aliceSigB64, recipient: bob, ratchet: bRecv)
        precondition(openedReal.text == "Riktigt meddelande",
                     "FAIL: ett riktigt meddelande ska ga att oppna aven efter att attrapper passerat")

        // Markoren ar stangd: inget annat an just den token far resa som en attrapp. Det ar samma skal som
        // for systemnotiserna, att motparten aldrig ska kunna satta egna ord nagonstans.
        precondition(CoverTraffic.marker == "cover_dummy", "FAIL: markoren ar cover_dummy")

        // =============== Hybridnyckelutbytet ===============

        // Samma parning, bada halvorna: X25519 ensamt och X25519 tillsammans med ML-KEM ska aldrig ge
        // samma rot, aven for exakt samma nycklar och koer. Domanstrangen skiljer dem at, sa en avskalad
        // PQ-halva kan aldrig misstas for en parning som aldrig hade nagon.
        let pq = Data(repeating: 0x5A, count: PostQuantumKEM.secretBytes)
        let classical = try DoubleRatchet.pairingRoot(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation,
            peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation,
            queueA: bobInbox.queueId, queueB: aliceInbox.queueId)
        let hybrid = try DoubleRatchet.pairingRoot(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation,
            peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation,
            queueA: bobInbox.queueId, queueB: aliceInbox.queueId, pqSecret: pq)
        precondition(classical.count == 32 && hybrid.count == 32, "FAIL: roten ar 32 byte")
        precondition(classical != hybrid, "FAIL: hybridroten far aldrig sammanfalla med den klassiska")

        // Bada halvorna bidrar verkligen: en annan PQ-hemlighet ger en annan rot, och samma PQ-hemlighet
        // med en annan identitetsnyckel likasa. Det ar det som gor att den ena kan brytas utan att den
        // andra faller med.
        var other = pq; other[0] ^= 0x01
        let hybridOther = try DoubleRatchet.pairingRoot(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation,
            peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation,
            queueA: bobInbox.queueId, queueB: aliceInbox.queueId, pqSecret: other)
        precondition(hybrid != hybridOther, "FAIL: en bit i PQ-hemligheten ska andra hela roten")
        let third = IdentityManager(ephemeral: true)
        let hybridThird = try DoubleRatchet.pairingRoot(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation,
            peerIdentityDHPublic: third.dhPrivateKey.publicKey.rawRepresentation,
            queueA: bobInbox.queueId, queueB: aliceInbox.queueId, pqSecret: pq)
        precondition(hybrid != hybridThird, "FAIL: X25519-halvan ska fortfarande bidra")

        // Roten ar oberoende av vem som spelar vilken roll, med PQ-halvan precis som utan.
        let hybridSwapped = try DoubleRatchet.pairingRoot(
            identityDHPrivate: bob.dhPrivateKey.rawRepresentation,
            peerIdentityDHPublic: alice.dhPrivateKey.publicKey.rawRepresentation,
            queueA: aliceInbox.queueId, queueB: bobInbox.queueId, pqSecret: pq)
        precondition(hybrid == hybridSwapped, "FAIL: bada sidor maste harleda samma hybridrot")

        // En PQ-hemlighet av fel langd avvisas i stallet for att vaddras eller klippas.
        expectThrow("PQ-hemlighet av fel langd") {
            _ = try DoubleRatchet.pairingRoot(
                identityDHPrivate: alice.dhPrivateKey.rawRepresentation,
                peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation,
                queueA: bobInbox.queueId, queueB: aliceInbox.queueId, pqSecret: Data(repeating: 1, count: 31))
        }

        // =============== Fallback ===============

        // Utan nyckel i kontaktkoden blir parningen klassisk, och introduktionen bar da ingen ciphertext.
        // Det ar sa den andra sidan far veta samma sak, utan en forhandling nagon kan peta i.
        let plain = try DoubleRatchet.initiate(
            identityDHPrivate: alice.dhPrivateKey.rawRepresentation, localSigPub: aliceSigB64,
            peerIdentityDHPublic: bob.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: bobSigB64,
            peerKemPublic: nil,
            sendQueueId: bobInbox.queueId, recvQueueId: aliceInbox.queueId)
        precondition(plain.kemCiphertext == nil, "FAIL: utan nyckel ska ingen ciphertext publiceras")
        precondition(plain.state.rootChainKey.count == 32, "FAIL: den klassiska parningen ska anda bli av")

        // Ett falt av fel langd ar inte ett falt som saknas: det avvisas, sa att "saknas" fortsatter
        // betyda saknas.
        precondition(PostQuantumKEM.publicKeyData(fromBase64: nil) == nil, "FAIL: nil ar ingen nyckel")
        precondition(PostQuantumKEM.publicKeyData(fromBase64: "inte base64 alls") == nil, "FAIL: skrap ar ingen nyckel")
        precondition(PostQuantumKEM.publicKeyData(fromBase64: Data(repeating: 0, count: 100).base64EncodedString()) == nil,
                     "FAIL: fel langd ar ingen nyckel")
        precondition(PostQuantumKEM.publicKeyData(fromBase64: Data(repeating: 0, count: PostQuantumKEM.publicKeyBytes).base64EncodedString()) != nil,
                     "FAIL: ratt langd ska accepteras")
        precondition(PostQuantumKEM.ciphertextData(fromBase64: Data(repeating: 0, count: 1087).base64EncodedString()) == nil,
                     "FAIL: en ciphertext av fel langd avvisas")
        precondition(PostQuantumKEM.ciphertextData(fromBase64: Data(repeating: 0, count: PostQuantumKEM.ciphertextBytes).base64EncodedString()) != nil,
                     "FAIL: ratt langd ska accepteras")

        // Pa en enhet utan ML-KEM ska det sagas rakt ut i stallet for att tyst lata som om det fanns.
        if !PostQuantumKEM.isAvailable {
            precondition(PostQuantumKEM.generate() == nil, "FAIL: ingen nyckel utan ML-KEM")
            precondition(IdentityManager(ephemeral: true).kemPublicBase64 == nil, "FAIL: ingen nyckel i kontaktkoden")
            expectThrow("inkapsling utan ML-KEM") {
                _ = try PostQuantumKEM.encapsulate(toPublicKey: Data(repeating: 0, count: PostQuantumKEM.publicKeyBytes))
            }
        }

        // =============== ML-KEM pa riktigt, dar det finns ===============

        if PostQuantumKEM.isAvailable {
            guard let mine = PostQuantumKEM.generate() else { preconditionFailure("FAIL: nyckeln kunde inte skapas") }
            precondition(mine.seed.count == PostQuantumKEM.seedBytes, "FAIL: frot ar 64 byte")
            precondition(mine.publicKey.count == PostQuantumKEM.publicKeyBytes, "FAIL: nyckeln ar 1184 byte")
            precondition(PostQuantumKEM.publicKey(fromSeed: mine.seed) == mine.publicKey,
                         "FAIL: nyckeln ska ga att odla fram ur frot igen")

            let shot = try PostQuantumKEM.encapsulate(toPublicKey: mine.publicKey)
            precondition(shot.ciphertext.count == PostQuantumKEM.ciphertextBytes, "FAIL: ciphertext ar 1088 byte")
            precondition(shot.secret.count == PostQuantumKEM.secretBytes, "FAIL: hemligheten ar 32 byte")
            let recovered = try PostQuantumKEM.decapsulate(shot.ciphertext, seed: mine.seed)
            precondition(recovered == shot.secret, "FAIL: bada sidor ska fa samma hemlighet")

            // Nyckeln gar att anvanda mer an en gang: den ligger i kontaktkoden och flera personer kan
            // skanna samma kod.
            let second = try PostQuantumKEM.encapsulate(toPublicKey: mine.publicKey)
            precondition(second.secret != shot.secret, "FAIL: varje inkapsling ger en egen hemlighet")
            // precondition tar en icke-kastande autoclosure, sa anropet gors forst.
            let secondRecovered = try PostQuantumKEM.decapsulate(second.ciphertext, seed: mine.seed)
            precondition(secondRecovered == second.secret, "FAIL: nyckeln ska ga att anvanda igen")

            // En annan nyckels frot ger inte samma hemlighet. ML-KEM kastar inte alltid vid fel nyckel,
            // det ar poangen med implicit avvisning, sa det som kontrolleras ar att hemligheten skiljer.
            guard let stranger = PostQuantumKEM.generate() else { preconditionFailure("FAIL: nyckeln kunde inte skapas") }
            let wrong = try? PostQuantumKEM.decapsulate(shot.ciphertext, seed: stranger.seed)
            precondition(wrong != shot.secret, "FAIL: fel nyckel far inte ge samma hemlighet")

            // En manipulerad ciphertext likasa.
            var tampered = shot.ciphertext; tampered[7] ^= 0xFF
            let fromTampered = try? PostQuantumKEM.decapsulate(tampered, seed: mine.seed)
            precondition(fromTampered != shot.secret, "FAIL: en andrad ciphertext far inte ge samma hemlighet")

            // En ciphertext av fel langd avvisas rakt av.
            expectThrow("ciphertext av fel langd") {
                _ = try PostQuantumKEM.decapsulate(Data(repeating: 0, count: 10), seed: mine.seed)
            }
            expectThrow("nyckel av fel langd") {
                _ = try PostQuantumKEM.encapsulate(toPublicKey: Data(repeating: 0, count: 10))
            }

            // Hela parningen, bada sidor: skannaren kapslar in mot delarens nyckel, delaren kapslar upp
            // med sitt frot, och bada star med samma rot utan att nagot av det passerade i klartext.
            let sharer = IdentityManager(ephemeral: true)
            let scanner = IdentityManager(ephemeral: true)
            guard let sharerKem = sharer.kemPublicBase64,
                  let sharerKemData = PostQuantumKEM.publicKeyData(fromBase64: sharerKem) else {
                preconditionFailure("FAIL: delaren ska ha en nyckel att dela ut")
            }
            guard let sharerInbox = RelayQueue.create(), let scannerInbox = RelayQueue.create() else {
                preconditionFailure("FAIL: koerna kunde inte skapas")
            }
            let sharerSig = sharer.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
            let scannerSig = scanner.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()

            let hybridStart = try DoubleRatchet.initiate(
                identityDHPrivate: scanner.dhPrivateKey.rawRepresentation, localSigPub: scannerSig,
                peerIdentityDHPublic: sharer.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: sharerSig,
                peerKemPublic: sharerKemData,
                sendQueueId: sharerInbox.queueId, recvQueueId: scannerInbox.queueId)
            guard let published = hybridStart.kemCiphertext,
                  let publishedData = PostQuantumKEM.ciphertextData(fromBase64: published),
                  let hybridAnnounced = Data(base64Encoded: hybridStart.announce) else {
                preconditionFailure("FAIL: skannaren ska publicera en ciphertext")
            }

            let answered = try DoubleRatchet.respond(
                identityDHPrivate: sharer.dhPrivateKey.rawRepresentation, localSigPub: sharerSig,
                peerIdentityDHPublic: scanner.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: scannerSig,
                peerRatchetPublic: hybridAnnounced,
                kemCiphertext: publishedData, kemSeed: sharer.kemSeed,
                sendQueueId: scannerInbox.queueId, recvQueueId: sharerInbox.queueId)

            // Att de star pa samma rot visas av att trafiken faktiskt gar igenom i bada riktningar.
            let pairStorage = InMemoryRatchetStorage()
            let scannerSend = RatchetSession(stateKey: "pq.scanner", storage: pairStorage)
            let sharerRecv = RatchetSession(stateKey: "pq.sharer", storage: pairStorage)
            scannerSend.commit(hybridStart.state)
            sharerRecv.commit(answered)
            let scannerDH = scanner.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
            let sharerDH = sharer.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
            let hello = try CryptoEnvelopeEngine.sealText("Hybridparat", toQueue: sharerInbox.queueId,
                                                          recipientDHPubBase64: sharerDH, recipientSigPubBase64: sharerSig,
                                                          sender: scanner, ratchet: scannerSend)
            let heard = try CryptoEnvelopeEngine.open(hello, fromQueue: sharerInbox.queueId,
                                                      expectedSenderSigPubBase64: scannerSig, recipient: sharer, ratchet: sharerRecv)
            precondition(heard.text == "Hybridparat", "FAIL: hybridparningen ska bara riktig trafik")
            let back = try CryptoEnvelopeEngine.sealText("Och tillbaka", toQueue: scannerInbox.queueId,
                                                         recipientDHPubBase64: scannerDH, recipientSigPubBase64: scannerSig,
                                                         sender: sharer, ratchet: sharerRecv)
            let heardBack = try CryptoEnvelopeEngine.open(back, fromQueue: scannerInbox.queueId,
                                                          expectedSenderSigPubBase64: sharerSig, recipient: scanner, ratchet: scannerSend)
            precondition(heardBack.text == "Och tillbaka", "FAIL: svarsriktningen ska ocksa fungera")

            // Nedgradering: om ciphertexten skalas bort pa vagen harleder delaren den klassiska roten och
            // ingenting gar att oppna. Det ar avsikten, inte ett fel: en tyst fallback vore en
            // nedgradering utford at angriparen.
            let downgraded = try DoubleRatchet.respond(
                identityDHPrivate: sharer.dhPrivateKey.rawRepresentation, localSigPub: sharerSig,
                peerIdentityDHPublic: scanner.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: scannerSig,
                peerRatchetPublic: hybridAnnounced,
                kemCiphertext: nil, kemSeed: sharer.kemSeed,
                sendQueueId: scannerInbox.queueId, recvQueueId: sharerInbox.queueId)
            precondition(downgraded.rootChainKey != answered.rootChainKey,
                         "FAIL: en avskalad PQ-halva maste ge en annan rot")
            let downStorage = InMemoryRatchetStorage()
            let downRecv = RatchetSession(stateKey: "pq.down", storage: downStorage)
            downRecv.commit(downgraded)
            let scannerSend2 = RatchetSession(stateKey: "pq.scanner2", storage: downStorage)
            scannerSend2.commit(hybridStart.state)
            let doomed = try CryptoEnvelopeEngine.sealText("Nas aldrig fram", toQueue: sharerInbox.queueId,
                                                           recipientDHPubBase64: sharerDH, recipientSigPubBase64: sharerSig,
                                                           sender: scanner, ratchet: scannerSend2)
            expectThrow("meddelande till en nedgraderad parning") {
                _ = try CryptoEnvelopeEngine.open(doomed, fromQueue: sharerInbox.queueId,
                                                  expectedSenderSigPubBase64: scannerSig, recipient: sharer, ratchet: downRecv)
            }

            // En ciphertext utan frot att kapsla upp med ar ett fel, inte en klassisk parning.
            expectThrow("ciphertext utan frot") {
                _ = try DoubleRatchet.respond(
                    identityDHPrivate: sharer.dhPrivateKey.rawRepresentation, localSigPub: sharerSig,
                    peerIdentityDHPublic: scanner.dhPrivateKey.publicKey.rawRepresentation, peerSigPub: scannerSig,
                    peerRatchetPublic: hybridAnnounced,
                    kemCiphertext: publishedData, kemSeed: nil,
                    sendQueueId: scannerInbox.queueId, recvQueueId: sharerInbox.queueId)
            }

            // =============== Kontaktkoden ===============

            // Nyckeln ligger inne i det signerade omradet, sa den gar inte att byta eller skala bort.
            let bundle = try sharer.publicBundle(inboxQueue: sharerInbox)
            precondition(bundle.kemPub == sharerKem, "FAIL: kontaktkoden ska bara delarens nyckel")
            let code = sharer.inviteCode(inboxQueue: sharerInbox)
            guard let decoded = IdentityManager.verifyAndDecode(code) else {
                preconditionFailure("FAIL: koden ska verifiera")
            }
            precondition(decoded.kemPub == sharerKem, "FAIL: nyckeln ska overleva kodningen")

            guard let strangerKey = PostQuantumKEM.generate() else { preconditionFailure("FAIL: nyckeln kunde inte skapas") }
            let swapped = PublicContactBundle(v: bundle.v, name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub,
                                              inboxQueueId: bundle.inboxQueueId, inboxFetchToken: bundle.inboxFetchToken,
                                              kemPub: strangerKey.publicKey.base64EncodedString(), sig: bundle.sig)
            let swappedCode = IdentityManager.base64URLEncode(try JSONEncoder().encode(swapped))
            precondition(IdentityManager.verifyAndDecode(swappedCode) == nil,
                         "FAIL: en utbytt PQ-nyckel ska falla pa signaturen")

            let removed = PublicContactBundle(v: bundle.v, name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub,
                                              inboxQueueId: bundle.inboxQueueId, inboxFetchToken: bundle.inboxFetchToken,
                                              kemPub: nil, sig: bundle.sig)
            let removedCode = IdentityManager.base64URLEncode(try JSONEncoder().encode(removed))
            precondition(IdentityManager.verifyAndDecode(removedCode) == nil,
                         "FAIL: en bortskalad PQ-nyckel ska falla pa signaturen")

            let malformed = PublicContactBundle(v: bundle.v, name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub,
                                                inboxQueueId: bundle.inboxQueueId, inboxFetchToken: bundle.inboxFetchToken,
                                                kemPub: Data(repeating: 0, count: 50).base64EncodedString(), sig: bundle.sig)
            let malformedCode = IdentityManager.base64URLEncode(try JSONEncoder().encode(malformed))
            precondition(IdentityManager.verifyAndDecode(malformedCode) == nil,
                         "FAIL: en nyckel av fel langd ska avvisas")

            // En kod utan PQ-nyckel alls, som en app fran fore Etapp 15 skulle gora, ska fortfarande
            // verifiera: det ar hela poangen med att faltet bara signeras nar det finns.
            let legacySharer = IdentityManager(ephemeral: true)
            let legacyName = legacySharer.displayName
            let legacyDH = legacySharer.dhPrivateKey.publicKey.rawRepresentation.base64EncodedString()
            let legacySig = legacySharer.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString()
            let legacyText = "rabbit-id-v2|\(legacyName)|\(legacyDH)|\(legacySig)|\(sharerInbox.queueId)|\(sharerInbox.fetchToken)"
            let legacySignature = try legacySharer.sigPrivateKey.signature(for: Data(legacyText.utf8))
            let legacy = PublicContactBundle(v: 2, name: legacyName, dhPub: legacyDH, sigPub: legacySig,
                                             inboxQueueId: sharerInbox.queueId, inboxFetchToken: sharerInbox.fetchToken,
                                             kemPub: nil, sig: legacySignature.base64EncodedString())
            let legacyCode = IdentityManager.base64URLEncode(try JSONEncoder().encode(legacy))
            guard let legacyDecoded = IdentityManager.verifyAndDecode(legacyCode) else {
                preconditionFailure("FAIL: en kod fran fore Etapp 15 ska fortfarande verifiera")
            }
            precondition(legacyDecoded.kemPub == nil, "FAIL: den gamla koden har ingen PQ-nyckel")

            // En brannning roterar PQ-nyckeln med resten, sa att en gammal inbjudan inte langre pekar pa
            // en nyckel enheten svarar med.
            let burning = IdentityManager(ephemeral: true)
            let beforeBurn = burning.kemPublicBase64
            burning.burnIdentity(ephemeral: true)
            precondition(beforeBurn != nil && burning.kemPublicBase64 != nil,
                         "FAIL: nyckeln ska finnas bade fore och efter")
            precondition(beforeBurn != burning.kemPublicBase64, "FAIL: brannningen ska rotera PQ-nyckeln")
        }

        // Vilken gren som faktiskt kordes, utskrivet: annars gar det inte att se i loggen om den riktiga
        // ML-KEM-vagen provades eller om bara fallbacken gjorde det.
        print(PostQuantumKEM.isAvailable
              ? "ML-KEM: tillgangligt, hela hybridparningen kord mot CryptoKit"
              : "ML-KEM: saknas pa den har varden, bara den klassiska fallbacken kord")
        print("PASS: cover traffic conditions, jittered 15-35 s schedule, pause on lock, background and lost circuit, "
            + "4096-byte dummies that consume no ratchet state, hybrid pairing root over X25519 + ML-KEM-768, "
            + "downgrade and tamper rejection, and the classical fallback")
    }
}
