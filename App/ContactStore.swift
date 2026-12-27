import Foundation
import CryptoKit
import Security

// ETAPP 10: every contact owns two separate one-way queues. inbox is the queue this device listens on
// for that one contact; outbox is the queue the contact listens on. Both are useless to anyone else and
// are never reused for a second contact, so the relay cannot link them to each other or to us.
//
// The four queue fields are optional on purpose: contacts saved before Etapp 10 decode without them and
// stay in the list as unpaired, keeping their name and keys until they are paired again over QR.
struct TrustedContact: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    let dhPubBase64: String
    let sigPubBase64: String
    let safetyNumber: String
    var verified: Bool
    let addedAt: Date
    var inboxQueueId: String?
    var inboxFetchToken: String?
    var outboxQueueId: String?
    var outboxFetchToken: String?
    var isSelfTest: Bool?
    /// Seconds before a message from this contact burns itself. nil means the profile's own default,
    /// which is what every contact added before Etapp 13 decodes to.
    var burnAfterReadingSeconds: Int?
    /// ETAPP 15: the post-quantum ciphertext this side produced when the pairing was set up, kept so a
    /// retried introduction carries the same one. The secret it encapsulates is already folded into the
    /// root; resending a *different* ciphertext would give the other side a different root. nil means
    /// the pairing is classical, which is what every contact from before Etapp 15 decodes to.
    var kemCiphertextBase64: String?
    /// ETAPP 15: whether the pairing's root actually carries a post-quantum secret. Shown to the user,
    /// so "hybrid" is never claimed for a pairing that only got the classical half.
    var isPostQuantum: Bool { kemCiphertextBase64 != nil }

    var inboxQueue: RelayQueue? {
        guard let id = inboxQueueId, let token = inboxFetchToken else { return nil }
        return RelayQueue(queueId: id, fetchToken: token)
    }
    var outboxQueue: RelayQueue? {
        guard let id = outboxQueueId, let token = outboxFetchToken else { return nil }
        return RelayQueue(queueId: id, fetchToken: token)
    }
    // A contact can be written to as soon as the outgoing queue is known; the incoming one is needed
    // before anything can be received. Both exist for every contact paired from Etapp 10 onwards.
    var isPaired: Bool { inboxQueueId != nil && outboxQueueId != nil }
}

final class ContactStore: ObservableObject {
    static let shared = ContactStore()
    private let service = "se.rabbitnotes.ios.contacts.v1"
    private let account = "trusted.contacts.json"
    // Kept in its own keychain item so the contact list keeps decoding exactly as it did before.
    private let inviteAccount = "pending.invite.queue.json"

    @Published private(set) var contacts: [TrustedContact] = []
    @Published var selectedContactID: String?
    // ETAPP 10: the queue handed out in the invite that is currently being shown. The scanner answers
    // on it with an introduction, which is how this device learns which queue to reply on.
    @Published private(set) var pendingInviteQueue: RelayQueue?

    private let ratchetStorage: RatchetStorage

    init(ephemeral: Bool = false, ratchetStorage: RatchetStorage? = nil) {
        self.ratchetStorage = ratchetStorage ?? (ephemeral ? InMemoryRatchetStorage() : KeychainRatchetStorage.shared)
        if !ephemeral {
            load()
            // Keep the existing local test pairing while updating its visible demo identity.
            let oldTestContacts = contacts.indices.filter {
                contacts[$0].isSelfTest == true && contacts[$0].name.hasPrefix("Testkontakt")
            }
            for index in oldTestContacts { contacts[index].name = "Mudvayne" }
            if !oldTestContacts.isEmpty { save() }
            loadPendingInvite()
            selectedContactID = contacts.first?.id
        }
    }

    /// Contacts that predate Etapp 10 and cannot send or receive until they are paired again.
    var unpairedContacts: [TrustedContact] { contacts.filter { !$0.isPaired } }

    // ETAPP 11: one ratchet per direction pair. The self-test contact is a loopback and therefore runs
    // two states on this one device, one per role, so the self-test exercises a real rotation in both
    // directions instead of talking to itself over a single chain.
    static func ratchetStateKey(contactID: String, asPeer: Bool = false) -> String {
        asPeer ? "\(contactID)#peer" : contactID
    }

    func ratchetSession(for contactID: String, asPeer: Bool = false) -> RatchetSession {
        RatchetSession(stateKey: Self.ratchetStateKey(contactID: contactID, asPeer: asPeer), storage: ratchetStorage)
    }

    /// The ratchet public key to publish in an introduction: the public half of the key that currently
    /// drives our sending chain. Reading it from the stored state means a retried introduction announces
    /// the same key instead of silently starting a second ratchet.
    func ratchetAnnounceKey(for contactID: String) -> String? {
        guard let state = try? ratchetSession(for: contactID).loadState() else { return nil }
        return try? DoubleRatchet.publicKeyBase64(ofPrivate: state.myCurrentDHPrivate)
    }

    /// ETAPP 15: the ciphertext to publish alongside that key, for the same reason: a retried
    /// introduction has to carry the one the root was actually derived from.
    func ratchetKemCiphertext(for contactID: String) -> String? {
        contacts.first(where: { $0.id == contactID })?.kemCiphertextBase64
    }

    private func destroyRatchets(for contactID: String) {
        ratchetSession(for: contactID).destroy()
        ratchetSession(for: contactID, asPeer: true).destroy()
    }

    /// Every queue this device should be listening on, newest pairing first.
    func inboxQueues() -> [RelayQueue] {
        var queues = contacts.compactMap { $0.inboxQueue }
        if let pending = pendingInviteQueue { queues.append(pending) }
        return queues
    }

    /// The queue to hand out in an invite. Created once and kept until the pairing completes, so the
    /// code on screen stays valid while it is being scanned.
    @discardableResult
    func inviteQueue() -> RelayQueue? {
        if let existing = pendingInviteQueue { return existing }
        guard let fresh = RelayQueue.create() else { return nil }
        pendingInviteQueue = fresh
        savePendingInvite()
        return fresh
    }

    func clearPendingInvite() {
        pendingInviteQueue = nil
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: inviteAccount] as CFDictionary)
    }

    /// The sharer's side of a QR pairing: an introduction arrived on the queue we handed out, telling us
    /// who scanned it and which queue to answer on.
    @discardableResult
    func attachIntroduction(senderDHPubBase64: String, senderSigPubBase64: String, name: String?, peerRatchetPubBase64: String, kemCiphertextBase64: String? = nil, replyQueue: RelayQueue, ownInbox: RelayQueue, identity: IdentityManager = .shared) -> TrustedContact? {
        guard let peerDH = Data(base64Encoded: senderDHPubBase64), peerDH.count == 32,
              let peerSig = Data(base64Encoded: senderSigPubBase64), peerSig.count == 32,
              let peerRatchet = Data(base64Encoded: peerRatchetPubBase64), peerRatchet.count == 32,
              replyQueue.isConsistent, ownInbox.isConsistent,
              peerDH != identity.dhPrivateKey.publicKey.rawRepresentation else { return nil }
        // ETAPP 11: replay the first ratchet step the scanner already took, then rotate our own key and
        // open a sending chain, so this side can answer without waiting for another round trip.
        // ETAPP 15: a ciphertext in the introduction means the scanner used this device's encapsulation
        // key, so the same post-quantum secret is recovered here and folded into the pairing root. If it
        // cannot be recovered the pairing fails rather than falling back to a classical root: a silent
        // fallback is a downgrade, and a downgrade is what an attacker rewriting introductions wants.
        let kemCiphertext = PostQuantumKEM.ciphertextData(fromBase64: kemCiphertextBase64)
        guard kemCiphertextBase64 == nil || kemCiphertext != nil else { return nil }
        guard let state = try? DoubleRatchet.respond(
                identityDHPrivate: identity.dhPrivateKey.rawRepresentation,
                localSigPub: identity.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                peerIdentityDHPublic: peerDH, peerSigPub: senderSigPubBase64,
                peerRatchetPublic: peerRatchet,
                kemCiphertext: kemCiphertext, kemSeed: identity.kemSeed,
                sendQueueId: replyQueue.queueId, recvQueueId: ownInbox.queueId) else { return nil }
        let localID = IdentityManager.deriveRecipientID(dhPubData: peerDH, sigPubData: peerSig)
        let shown = (name?.isEmpty == false) ? name! : "Okänd kontakt"
        if let idx = contacts.firstIndex(where: { $0.id == localID }) {
            contacts[idx].name = shown
            contacts[idx].inboxQueueId = ownInbox.queueId
            contacts[idx].inboxFetchToken = ownInbox.fetchToken
            contacts[idx].outboxQueueId = replyQueue.queueId
            contacts[idx].outboxFetchToken = replyQueue.fetchToken
            contacts[idx].kemCiphertextBase64 = kemCiphertextBase64
        } else {
            contacts.insert(TrustedContact(id: localID, name: shown, dhPubBase64: senderDHPubBase64, sigPubBase64: senderSigPubBase64,
                                           safetyNumber: identity.safetyNumber(with: peerDH), verified: false, addedAt: Date(),
                                           inboxQueueId: ownInbox.queueId, inboxFetchToken: ownInbox.fetchToken,
                                           outboxQueueId: replyQueue.queueId, outboxFetchToken: replyQueue.fetchToken,
                                           isSelfTest: false, kemCiphertextBase64: kemCiphertextBase64), at: 0)
        }
        destroyRatchets(for: localID)
        ratchetSession(for: localID).commit(state)
        if pendingInviteQueue?.queueId == ownInbox.queueId { clearPendingInvite() }
        selectedContactID = localID
        save()
        return contacts.first(where: { $0.id == localID })
    }

    var activeContact: TrustedContact? {
        contacts.first(where: { $0.id == selectedContactID }) ?? contacts.first
    }

    /// The scanner's side of a QR pairing. The code carries the sharer's queue, which becomes our
    /// outgoing queue; we mint a fresh incoming queue of our own for the same contact.
    /// `loopback` makes both directions the same queue, which is what the local self-test contact uses.
    @discardableResult
    func importContact(from rawInput: String, identity: IdentityManager = .shared, loopback: Bool = false, selfTestPeer: IdentityManager? = nil) -> Result<TrustedContact, Error> {
        guard let bundle = IdentityManager.verifyAndDecode(rawInput),
              let peerDH = Data(base64Encoded: bundle.dhPub),
              let peerSig = Data(base64Encoded: bundle.sigPub) else {
            return .failure(NSError(domain: "ContactStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ogiltig eller manipulerad kontaktkod."]))
        }
        guard peerDH != identity.dhPrivateKey.publicKey.rawRepresentation else {
            return .failure(NSError(domain: "ContactStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Du kan inte lägga till din egen identitet."]))
        }
        let outbox = bundle.inboxQueue
        guard let inbox = loopback ? outbox : RelayQueue.create() else {
            return .failure(NSError(domain: "ContactStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Kunde inte skapa en kö för kontakten."]))
        }
        let idHash = IdentityManager.deriveRecipientID(dhPubData: peerDH, sigPubData: peerSig)

        // ETAPP 11: this side scanned the code, so it takes the first ratchet step and publishes the key
        // it chose in the introduction. Both halves are derived before anything is written, so a failure
        // here leaves an existing pairing and its ratchet exactly as they were.
        // ETAPP 15: the bundle's encapsulation key, when it had one and this device can use it. The
        // ciphertext that comes back is published in the introduction, which is the only thing that tells
        // the other side to derive the hybrid root.
        let peerKem = PostQuantumKEM.publicKeyData(fromBase64: bundle.kemPub)
        guard let initiated = try? DoubleRatchet.initiate(
                identityDHPrivate: identity.dhPrivateKey.rawRepresentation,
                localSigPub: identity.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                peerIdentityDHPublic: peerDH, peerSigPub: bundle.sigPub,
                peerKemPublic: peerKem,
                sendQueueId: outbox.queueId, recvQueueId: inbox.queueId) else {
            return .failure(NSError(domain: "ContactStore", code: 5, userInfo: [NSLocalizedDescriptionKey: "Nyckelkedjan för kontakten kunde inte skapas."]))
        }

        // The self-test contact talks to a demo identity on this same device, so both halves of the
        // pairing are built here: the peer half answers as if it had received the introduction. That
        // gives the loopback two separate states and therefore a real rotation in both directions.
        var peerState: RatchetState? = nil
        if loopback {
            guard let peer = selfTestPeer,
                  let announced = Data(base64Encoded: initiated.announce), announced.count == 32,
                  let responded = try? DoubleRatchet.respond(
                    identityDHPrivate: peer.dhPrivateKey.rawRepresentation,
                    localSigPub: peer.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                    peerIdentityDHPublic: identity.dhPrivateKey.publicKey.rawRepresentation,
                    peerSigPub: identity.sigPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
                    peerRatchetPublic: announced,
                    kemCiphertext: PostQuantumKEM.ciphertextData(fromBase64: initiated.kemCiphertext),
                    kemSeed: peer.kemSeed,
                    sendQueueId: inbox.queueId, recvQueueId: outbox.queueId) else {
                return .failure(NSError(domain: "ContactStore", code: 6, userInfo: [NSLocalizedDescriptionKey: "Självtest-kontaktens nyckelkedja kunde inte skapas."]))
            }
            peerState = responded
        }

        destroyRatchets(for: idHash)
        ratchetSession(for: idHash).commit(initiated.state)
        if let peerState { ratchetSession(for: idHash, asPeer: true).commit(peerState) }

        if let idx = contacts.firstIndex(where: { $0.id == idHash }) {
            contacts[idx].name = bundle.name
            contacts[idx].inboxQueueId = inbox.queueId
            contacts[idx].inboxFetchToken = inbox.fetchToken
            contacts[idx].outboxQueueId = outbox.queueId
            contacts[idx].outboxFetchToken = outbox.fetchToken
            contacts[idx].isSelfTest = loopback
            contacts[idx].kemCiphertextBase64 = initiated.kemCiphertext
        } else {
            contacts.insert(TrustedContact(id: idHash, name: bundle.name, dhPubBase64: bundle.dhPub, sigPubBase64: bundle.sigPub,
                                           safetyNumber: identity.safetyNumber(with: peerDH), verified: false, addedAt: Date(),
                                           inboxQueueId: inbox.queueId, inboxFetchToken: inbox.fetchToken,
                                           outboxQueueId: outbox.queueId, outboxFetchToken: outbox.fetchToken,
                                           isSelfTest: loopback, kemCiphertextBase64: initiated.kemCiphertext), at: 0)
        }
        selectedContactID = idHash
        save()
        guard let stored = contacts.first(where: { $0.id == idHash }) else {
            return .failure(NSError(domain: "ContactStore", code: 4, userInfo: [NSLocalizedDescriptionKey: "Kontakten kunde inte sparas."]))
        }
        return .success(stored)
    }

    func setVerified(id: String, verified: Bool) {
        guard let idx = contacts.firstIndex(where: { $0.id == id }) else { return }
        contacts[idx].verified = verified; save()
    }

    /// nil puts the contact back on the profile's default rather than on a fixed number, so changing
    /// the default later still reaches them.
    func setBurnAfterReading(id: String, seconds: Int?) {
        guard let idx = contacts.firstIndex(where: { $0.id == id }) else { return }
        contacts[idx].burnAfterReadingSeconds = seconds; save()
    }

    func contact(id: String) -> TrustedContact? { contacts.first(where: { $0.id == id }) }

    func removeContact(id: String) {
        contacts.removeAll(where: { $0.id == id })
        destroyRatchets(for: id)
        if selectedContactID == id { selectedContactID = contacts.first?.id }
        save()
    }

    func wipeAll() {
        for contact in contacts { destroyRatchets(for: contact.id) }
        contacts.removeAll(); selectedContactID = nil
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        clearPendingInvite()
    }

    private func savePendingInvite() {
        guard let queue = pendingInviteQueue, let data = try? JSONEncoder().encode(queue) else { return }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: inviteAccount] as CFDictionary)
        SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: inviteAccount, kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable as String: false] as CFDictionary, nil)
    }

    private func loadPendingInvite() {
        var res: AnyObject?
        if SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: inviteAccount, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &res) == errSecSuccess,
           let data = res as? Data, let decoded = try? JSONDecoder().decode(RelayQueue.self, from: data), decoded.isConsistent {
            pendingInviteQueue = decoded
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(contacts) else { return }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable as String: false] as CFDictionary, nil)
    }

    private func load() {
        var res: AnyObject?
        if SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &res) == errSecSuccess,
           let data = res as? Data, let decoded = try? JSONDecoder().decode([TrustedContact].self, from: data) {
            contacts = decoded
        }
    }
}

