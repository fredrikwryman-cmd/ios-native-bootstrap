import Foundation

@main
struct IdentityManagerTests {
    static func main() throws {
        let alice = IdentityManager(ephemeral: true)
        let bob = IdentityManager(ephemeral: true)
        alice.updateDisplayName("Alice-Test")
        bob.updateDisplayName("Bob-Test")

        let aliceCode = alice.inviteCode()
        let decoded = IdentityManager.verifyAndDecode(aliceCode)
        precondition(decoded?.name == "Alice-Test", "bundle decoded and verified")

        let tampered = aliceCode.dropLast(4) + "AAAA"
        precondition(IdentityManager.verifyAndDecode(String(tampered)) == nil, "tampered bundle rejected")

        let s1 = alice.safetyNumber(with: bob.dhPrivateKey.publicKey.rawRepresentation)
        let s2 = bob.safetyNumber(with: alice.dhPrivateKey.publicKey.rawRepresentation)
        precondition(s1 == s2 && s1.count == 35, "symmetric 30-digit safety number")

        let oldFP = alice.ownFingerprint
        alice.burnIdentity(ephemeral: true)
        precondition(alice.ownFingerprint != oldFP, "burn rotates identity keys")

        print("PASS: identity bundle signing, tamper rejection, symmetric safety number, burn rotation")
    }
}
