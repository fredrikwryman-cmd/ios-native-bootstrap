import Foundation

@main
struct AudioEgressGateTests {
    static func main() {
        let gate = AudioEgressGate()
        let raw: [Float] = [0.1, 0.2, -0.3, 0.4]
        let processed: [Float] = [0.05, 0.15, -0.2, 0.3]
        precondition(gate.isBlocked)
        gate.uiStateChanged("tx")
        gate.uiStateChanged("preview")
        precondition(gate.isBlocked, "UI must never authorize audio")

        let (first, signer) = gate.begin(profile: .dimma)
        let valid = signer.sign(processed, sampleRate: 48_000)
        let tampered = AudioEgressGate.SignedFrame(
            samples: raw, sampleRate: valid.sampleRate,
            sessionID: valid.sessionID, sequence: valid.sequence,
            profile: valid.profile, mac: valid.mac)
        precondition(!gate.accept(tampered, session: first), "tampered PCM rejected")
        precondition(gate.isBlocked, "bad MAC blocks session")
        precondition(gate.dequeue(session: first) == nil)

        let (second, signer2) = gate.begin(profile: .dimma)
        let valid2 = signer2.sign(processed, sampleRate: 48_000)
        let unsigned = AudioEgressGate.SignedFrame(
            samples: processed, sampleRate: 48_000,
            sessionID: valid2.sessionID, sequence: valid2.sequence,
            profile: .dimma, mac: Data())
        precondition(!gate.accept(unsigned, session: second), "unsigned rejected")
        precondition(gate.isBlocked)

        let (third, signer3) = gate.begin(profile: .dimma)
        let good = signer3.sign(processed, sampleRate: 48_000)
        precondition(gate.accept(good, session: third), "signed PCM accepted")
        precondition(gate.dequeue(session: third)?.samples == processed)
        precondition(!gate.accept(good, session: third), "replay rejected")
        precondition(gate.isBlocked)

        let (fourth, signer4) = gate.begin(profile: .dimma)
        let good4 = signer4.sign(processed, sampleRate: 48_000)
        precondition(gate.accept(good4, session: fourth))
        gate.block()
        precondition(gate.isBlocked && gate.dequeue(session: fourth) == nil,
                     "cancel purges queued PCM")
        precondition(!gate.accept(signer4.sign(processed, sampleRate: 48_000),
                                  session: fourth), "stale session rejected")
        precondition(gate.isBlocked)

        let (fifth, signer5) = gate.begin(profile: .dimma)
        precondition(!gate.accept(signer5.sign([Float.nan], sampleRate: 48_000),
                                  session: fifth), "invalid PCM rejected")
        precondition(gate.isBlocked)
        for selected in AudioEgressGate.Profile.allCases {
            let (session, signer) = gate.begin(profile: selected)
            let signed = signer.sign(processed, sampleRate: 48_000)
            precondition(gate.accept(signed, session: session), "profile rejected: \(selected)")
            precondition(gate.dequeue(session: session)?.samples == processed)
            gate.block()
        }
        let (mismatchSession, _) = gate.begin(profile: .vind)
        let foreign = AudioEgressGate(
        )
        let (_, foreignSigner) = foreign.begin(profile: .radio)
        let foreignFrame = foreignSigner.sign(processed, sampleRate: 48_000)
        precondition(!gate.accept(foreignFrame, session: mismatchSession), "mismatched profile accepted")
        precondition(gate.isBlocked)
        print("PASS: default blocked, UI no-op, HMAC tampering, unsigned, replay, session reset, buffer purge")
    }
}
