import Foundation

/// A one-way, in-memory PCM release gate. Never accepts raw capture as output.
final class AudioEgressGate {
    enum Profile: Equatable { case dimma }
    struct Session: Equatable { fileprivate let id: UUID }
    struct Frame {
        let samples: [Float]
        let sampleRate: Double
        fileprivate let sessionID: UUID
        fileprivate let sequence: UInt64
    }
    private var active: Session?
    private var profile: Profile?
    private var sequence: UInt64 = 0
    private var queue: [Frame] = []
    private let lock = NSLock()

    var isBlocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return active == nil
    }
    @discardableResult
    func begin(profile: Profile) -> Session {
        lock.lock(); defer { lock.unlock() }
        clearLocked()
        let session = Session(id: UUID())
        self.active = session
        self.profile = profile
        return session
    }
    func block() {
        lock.lock(); defer { lock.unlock() }
        clearLocked()
    }
    private func clearLocked() {
        queue.removeAll(keepingCapacity: false)
        active = nil
        profile = nil
        sequence = 0
    }
    /// The caller must supply output from the native Dimma processing path.
    /// No public method can enqueue arbitrary raw PCM without validation.
    @discardableResult
    func accept(raw: [Float], transformed: [Float], sampleRate: Double,
                session: Session, profile: Profile) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active == session, self.profile == profile,
              sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
              !raw.isEmpty, raw.count == transformed.count,
              raw.count <= 192_000,
              raw.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              transformed.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              zip(raw, transformed).contains(where: { abs($0 - $1) > 0.00001 }) else {
            clearLocked()
            return false
        }
        sequence &+= 1
        queue.append(Frame(samples: transformed, sampleRate: sampleRate,
                           sessionID: session.id, sequence: sequence))
        return true
    }
    func dequeue(session: Session) -> Frame? {
        lock.lock(); defer { lock.unlock() }
        guard active == session, !queue.isEmpty else { return nil }
        let frame = queue.removeFirst()
        guard frame.sessionID == session.id, frame.sequence > 0 else {
            clearLocked()
            return nil
        }
        return frame
    }
    func uiStateChanged(_ state: String) {
        // Intentionally no-op. UI states never authorize audio.
    }
}
