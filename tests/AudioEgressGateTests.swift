import Foundation

@main
struct AudioEgressGateTests {
    static func main() {
        let gate = AudioEgressGate()
        let raw: [Float] = [0.1, 0.2, -0.3, 0.4]
        let modified: [Float] = [0.05, 0.15, -0.2, 0.3]
        precondition(gate.isBlocked)
        gate.uiStateChanged("tx")
        precondition(gate.isBlocked)
        let first = gate.begin(profile: .dimma)
        precondition(!gate.accept(raw: raw, transformed: raw, sampleRate: 48_000,
                                  session: first, profile: .dimma))
        precondition(gate.isBlocked)
        precondition(gate.dequeue(session: first) == nil)
        let second = gate.begin(profile: .dimma)
        precondition(gate.accept(raw: raw, transformed: modified, sampleRate: 48_000,
                                 session: second, profile: .dimma))
        precondition(gate.dequeue(session: second)?.samples == modified)
        precondition(gate.accept(raw: raw, transformed: modified, sampleRate: 48_000,
                                 session: second, profile: .dimma))
        gate.block()
        precondition(gate.isBlocked)
        precondition(gate.dequeue(session: second) == nil)
        let third = gate.begin(profile: .dimma)
        precondition(!gate.accept(raw: raw, transformed: modified, sampleRate: 48_000,
                                  session: second, profile: .dimma))
        precondition(gate.isBlocked)
        let fourth = gate.begin(profile: .dimma)
        precondition(!gate.accept(raw: raw, transformed: [Float.nan, 0, 0, 0],
                                  sampleRate: 48_000, session: fourth, profile: .dimma))
        precondition(gate.isBlocked)
        let fifth = gate.begin(profile: .dimma)
        precondition(!gate.accept(raw: raw, transformed: modified, sampleRate: 0,
                                  session: fifth, profile: .dimma))
        precondition(gate.isBlocked)
        print("PASS: default blocked, UI no-op, raw rejected, processed accepted, stop clears, stale session and invalid frames blocked")
    }
}
