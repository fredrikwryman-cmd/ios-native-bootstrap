import Foundation

@main
struct IdentityManagerTests {
    static func main() throws {
        let alice = IdentityManager(ephemeral: true)
        let bob = IdentityManager(ephemeral: true)
        alice.updateDisplayName("Alice-Test")
        bob.updateDisplayName("Bob-Test")

        // ETAPP 10: the invite now carries the queue the sharer will listen on for this one pairing.
        guard let aliceQueue = RelayQueue.create() else { preconditionFailure("queue could not be created") }
        precondition(aliceQueue.isConsistent, "queueId is the hash of its own fetchToken")
        precondition(aliceQueue.queueId.count == 64, "queueId is 64 hex characters")
        precondition(RelayQueue.create()?.queueId != aliceQueue.queueId, "every queue is a fresh one")

        let aliceCode = alice.inviteCode(inboxQueue: aliceQueue)
        let decoded = IdentityManager.verifyAndDecode(aliceCode)
        precondition(decoded?.name == "Alice-Test", "bundle decoded and verified")
        precondition(decoded?.inboxQueueId == aliceQueue.queueId, "bundle carries the inbox queue")
        precondition(decoded?.inboxFetchToken == aliceQueue.fetchToken, "bundle carries the fetch token")

        let tampered = aliceCode.dropLast(4) + "AAAA"
        precondition(IdentityManager.verifyAndDecode(String(tampered)) == nil, "tampered bundle rejected")

        // The queue is inside the signed payload, so swapping it invalidates the bundle.
        guard let other = RelayQueue.create(),
              let swapped = IdentityManager.base64URLDecode(alice.inviteCode(inboxQueue: aliceQueue)),
              var bundle = try? JSONDecoder().decode(PublicContactBundle.self, from: swapped) else { preconditionFailure("bundle could not be re-read") }
        bundle = PublicContactBundle(v: bundle.v, name: bundle.name, dhPub: bundle.dhPub, sigPub: bundle.sigPub,
                                     inboxQueueId: other.queueId, inboxFetchToken: other.fetchToken,
                                     kemPub: bundle.kemPub, sig: bundle.sig)
        let reEncoded = IdentityManager.base64URLEncode(try JSONEncoder().encode(bundle))
        precondition(IdentityManager.verifyAndDecode(reEncoded) == nil, "bundle with a swapped queue rejected")

        let s1 = alice.safetyNumber(with: bob.dhPrivateKey.publicKey.rawRepresentation)
        let s2 = bob.safetyNumber(with: alice.dhPrivateKey.publicKey.rawRepresentation)
        precondition(s1 == s2 && s1.count == 35, "symmetric 30-digit safety number")

        let oldFP = alice.ownFingerprint
        alice.burnIdentity(ephemeral: true)
        precondition(alice.ownFingerprint != oldFP, "burn rotates identity keys")

        print("PASS: identity bundle signing with bound queue, tamper and queue-swap rejection, symmetric safety number, burn rotation")
    }
}
