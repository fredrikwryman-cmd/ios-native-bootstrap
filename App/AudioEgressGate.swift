import Foundation
import CryptoKit

/// Local trust boundary. HMAC authenticates exact PCM, session, profile and monotonic sequence.
/// This is not a sandbox against malicious code executing inside the app process.
final class AudioEgressGate {
    enum Profile: String, CaseIterable { case vind, radio, skugga, dimma, ren }
    struct Session: Equatable { fileprivate let id: UUID }
    struct Frame {
        var samples: [Float]
        let sampleRate: Double
        fileprivate let sessionID: UUID
        fileprivate let sequence: UInt64
    }
    struct SignedFrame {
        let samples: [Float]
        let sampleRate: Double
        let sessionID: UUID
        let sequence: UInt64
        let profile: Profile
        let mac: Data
    }
    /// Only the modifier receives this per-session capability. Never exposed to JS.
    final class Signer {
        private let key: SymmetricKey
        private let session: Session
        private let profile: Profile
        private var sequence: UInt64 = 0
        fileprivate init(key: SymmetricKey, session: Session, profile: Profile) {
            self.key = key; self.session = session; self.profile = profile
        }
        func sign(_ samples: [Float], sampleRate: Double) -> SignedFrame {
            sequence &+= 1
            let bytes = AudioEgressGate.payload(samples: samples, rate: sampleRate,
                                               sessionID: session.id, sequence: sequence,
                                               profile: profile)
            let mac = Data(HMAC<SHA256>.authenticationCode(for: bytes, using: key))
            return SignedFrame(samples: samples, sampleRate: sampleRate,
                               sessionID: session.id, sequence: sequence,
                               profile: profile, mac: mac)
        }
    }
    private let lock = NSLock()
    private var active: Session?
    private var profile: Profile?
    private var key: SymmetricKey?
    private var lastSequence: UInt64 = 0
    private var queue: [Frame] = []

    var isBlocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return active == nil
    }
    func begin(profile: Profile) -> (Session, Signer) {
        lock.lock(); defer { lock.unlock() }
        clearLocked()
        let session = Session(id: UUID())
        let secret = SymmetricKey(size: .bits256)
        active = session; self.profile = profile; key = secret
        return (session, Signer(key: secret, session: session, profile: profile))
    }
    func block() {
        lock.lock(); defer { lock.unlock() }
        clearLocked()
    }
    private func clearLocked() {
        for i in queue.indices {
            for idx in queue[i].samples.indices { queue[i].samples[idx] = 0 }
        }
        queue.removeAll(keepingCapacity: false)
        active = nil; profile = nil; key = nil; lastSequence = 0
    }
    private static func payload(samples: [Float], rate: Double, sessionID: UUID,
                                sequence: UInt64, profile: Profile) -> Data {
        var data = Data("rabbit-audio-v1|\(sessionID.uuidString)|\(profile.rawValue)|\(sequence)|\(rate)|\(samples.count)|".utf8)
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }
    @discardableResult
    func accept(_ signed: SignedFrame, session: Session) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active == session, signed.sessionID == session.id,
              let expectedProfile = profile, signed.profile == expectedProfile,
              let key = key, signed.sequence == lastSequence + 1,
              signed.sampleRate.isFinite,
              (8_000...192_000).contains(signed.sampleRate),
              !signed.samples.isEmpty, signed.samples.count <= 192_000,
              signed.samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              HMAC<SHA256>.isValidAuthenticationCode(
                signed.mac,
                authenticating: Self.payload(samples: signed.samples,
                                            rate: signed.sampleRate,
                                            sessionID: signed.sessionID,
                                            sequence: signed.sequence,
                                            profile: signed.profile),
                using: key) else {
            clearLocked()
            return false
        }
        lastSequence = signed.sequence
        queue.append(Frame(samples: signed.samples, sampleRate: signed.sampleRate,
                           sessionID: session.id, sequence: signed.sequence))
        return true
    }
    func dequeue(session: Session) -> Frame? {
        lock.lock(); defer { lock.unlock() }
        guard active == session, !queue.isEmpty else { return nil }
        let frame = queue.removeFirst()
        guard frame.sessionID == session.id, frame.sequence > 0 else {
            clearLocked(); return nil
        }
        return frame
    }
    func uiStateChanged(_ state: String) {
        // UI states are not authorization.
    }
}
