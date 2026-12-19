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

    init(ephemeral: Bool = false) {
        if !ephemeral { load(); loadPendingInvite(); selectedContactID = contacts.first?.id }
    }

    /// Contacts that predate Etapp 10 and cannot send or receive until they are paired again.
    var unpairedContacts: [TrustedContact] { contacts.filter { !$0.isPaired } }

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
    func attachIntroduction(senderDHPubBase64: String, senderSigPubBase64: String, name: String?, replyQueue: RelayQueue, ownInbox: RelayQueue, identity: IdentityManager = .shared) -> TrustedContact? {
        guard let peerDH = Data(base64Encoded: senderDHPubBase64), peerDH.count == 32,
              let peerSig = Data(base64Encoded: senderSigPubBase64), peerSig.count == 32,
              replyQueue.isConsistent, ownInbox.isConsistent,
              peerDH != identity.dhPrivateKey.publicKey.rawRepresentation else { return nil }
        let localID = IdentityManager.deriveRecipientID(dhPubData: peerDH, sigPubData: peerSig)
        let shown = (name?.isEmpty == false) ? name! : "Okänd kontakt"
        if let idx = contacts.firstIndex(where: { $0.id == localID }) {
            contacts[idx].name = shown
            contacts[idx].inboxQueueId = ownInbox.queueId
            contacts[idx].inboxFetchToken = ownInbox.fetchToken
            contacts[idx].outboxQueueId = replyQueue.queueId
            contacts[idx].outboxFetchToken = replyQueue.fetchToken
        } else {
            contacts.insert(TrustedContact(id: localID, name: shown, dhPubBase64: senderDHPubBase64, sigPubBase64: senderSigPubBase64,
                                           safetyNumber: identity.safetyNumber(with: peerDH), verified: false, addedAt: Date(),
                                           inboxQueueId: ownInbox.queueId, inboxFetchToken: ownInbox.fetchToken,
                                           outboxQueueId: replyQueue.queueId, outboxFetchToken: replyQueue.fetchToken,
                                           isSelfTest: false), at: 0)
        }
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
    func importContact(from rawInput: String, identity: IdentityManager = .shared, loopback: Bool = false) -> Result<TrustedContact, Error> {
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
        if let idx = contacts.firstIndex(where: { $0.id == idHash }) {
            contacts[idx].name = bundle.name
            contacts[idx].inboxQueueId = inbox.queueId
            contacts[idx].inboxFetchToken = inbox.fetchToken
            contacts[idx].outboxQueueId = outbox.queueId
            contacts[idx].outboxFetchToken = outbox.fetchToken
            contacts[idx].isSelfTest = loopback
        } else {
            contacts.insert(TrustedContact(id: idHash, name: bundle.name, dhPubBase64: bundle.dhPub, sigPubBase64: bundle.sigPub,
                                           safetyNumber: identity.safetyNumber(with: peerDH), verified: false, addedAt: Date(),
                                           inboxQueueId: inbox.queueId, inboxFetchToken: inbox.fetchToken,
                                           outboxQueueId: outbox.queueId, outboxFetchToken: outbox.fetchToken,
                                           isSelfTest: loopback), at: 0)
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

    func removeContact(id: String) {
        contacts.removeAll(where: { $0.id == id })
        if selectedContactID == id { selectedContactID = contacts.first?.id }
        save()
    }

    func wipeAll() {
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
