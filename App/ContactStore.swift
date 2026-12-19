import Foundation
import CryptoKit
import Security

struct TrustedContact: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    let dhPubBase64: String
    let sigPubBase64: String
    let safetyNumber: String
    var verified: Bool
    let addedAt: Date
}

final class ContactStore: ObservableObject {
    static let shared = ContactStore()
    private let service = "se.rabbitnotes.ios.contacts.v1"
    private let account = "trusted.contacts.json"

    @Published private(set) var contacts: [TrustedContact] = []
    @Published var selectedContactID: String?

    init(ephemeral: Bool = false) {
        if !ephemeral { load(); selectedContactID = contacts.first?.id }
    }

    var activeContact: TrustedContact? {
        contacts.first(where: { $0.id == selectedContactID }) ?? contacts.first
    }

    @discardableResult
    func importContact(from rawInput: String, identity: IdentityManager = .shared) -> Result<TrustedContact, Error> {
        guard let bundle = IdentityManager.verifyAndDecode(rawInput),
              let peerDH = Data(base64Encoded: bundle.dhPub),
              let peerSig = Data(base64Encoded: bundle.sigPub) else {
            return .failure(NSError(domain: "ContactStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ogiltig eller manipulerad kontaktkod."]))
        }
        guard peerDH != identity.dhPrivateKey.publicKey.rawRepresentation else {
            return .failure(NSError(domain: "ContactStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Du kan inte lägga till din egen identitet."]))
        }
        let idHash = IdentityManager.deriveRecipientID(dhPubData: peerDH, sigPubData: peerSig)
        let contact = TrustedContact(id: idHash, name: bundle.name, dhPubBase64: bundle.dhPub, sigPubBase64: bundle.sigPub, safetyNumber: identity.safetyNumber(with: peerDH), verified: false, addedAt: Date())
        if let idx = contacts.firstIndex(where: { $0.id == idHash }) { contacts[idx].name = bundle.name }
        else { contacts.insert(contact, at: 0) }
        selectedContactID = idHash
        save()
        return .success(contact)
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
