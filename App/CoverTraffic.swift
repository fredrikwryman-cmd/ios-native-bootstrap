import Foundation
import Combine
import CryptoKit

/// ETAPP 15: constant noise on the wire.
///
/// Padding already made every envelope one of two sizes, so an observer cannot tell a one-word message
/// from a long one. What padding does not hide is *when* the app speaks. A conversation still shows up
/// as a burst of packets at the moment somebody types. Cover traffic closes that gap by keeping the
/// same connection busy whether or not anyone is talking: a dummy envelope of exactly the smallest
/// padded size, at an interval that is deliberately irregular, over the same Tor circuit and the same
/// relay format as a real message.
enum CoverTraffic {
    /// What a dummy envelope says inside the ciphertext, and the only thing it may say. A closed token
    /// rather than free text, for the same reason a system notice is: nothing a peer sends can put words
    /// of its own choosing anywhere.
    static let marker = "cover_dummy"

    /// Every dummy envelope is exactly this long on the wire. It is the smallest bucket a real message
    /// lands in, which is the entire point: idle and sending have to look the same, so a dummy that was
    /// any other size would be worse than sending nothing at all.
    static let wireBytes = 4096

    /// ETAPP 18: a queue id drawn the same way a real one is: 32 random bytes as lowercase hex. The
    /// relay cannot tell this apart from the queue of a pairing, because as far as the relay is
    /// concerned a queue id is 64 hex characters and nothing else.
    static func randomQueueId() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// ETAPP 18: somewhere to send noise when there is nobody to send it to.
///
/// Until now the noise stopped dead without a pairing, which handed a passive observer the one thing
/// cover traffic exists to hide: a phone that goes quiet is a phone with no conversations, and a phone
/// that starts making noise the day it goes quiet no longer is one. An app with nothing to say now says
/// the same nothing as an app with somebody to say it to.
///
/// The destination is a throwaway. A keypair generated in memory at launch, never written to the
/// keychain, never shared, never fetched from, and gone when the process is. That matters twice over:
/// the dummy carries no relation at all to the real identity, and nothing about the device's actual
/// pairings is told to the relay by sending it. It stays the same for as long as the app runs, because
/// a fresh queue per packet would be its own fingerprint — a real conversation reuses one queue, so the
/// noise has to as well.
final class CoverDecoy {
    static let shared = CoverDecoy()

    /// The queue the noise is addressed to. Nobody listens on it.
    let queueId: String
    /// The recipient the dummy is sealed to. Thrown away with the process.
    let dhPubBase64: String
    let sigPubBase64: String

    init(queueId: String = CoverTraffic.randomQueueId()) {
        self.queueId = queueId
        self.dhPubBase64 = Curve25519.KeyAgreement.PrivateKey()
            .publicKey.rawRepresentation.base64EncodedString()
        self.sigPubBase64 = Curve25519.Signing.PrivateKey()
            .publicKey.rawRepresentation.base64EncodedString()
    }
}

/// Everything that has to hold before a dummy packet may go out. A plain value so the rules can be
/// checked without a Tor circuit, a window or a clock.
struct CoverTrafficConditions: Equatable {
    /// The user's own switch in the security centre. Off by default.
    var enabled = false
    /// Foreground only. Noise from a backgrounded app would be a beacon saying the phone is still
    /// carrying this app, which is the opposite of what cover traffic is for.
    var foreground = false
    /// Stealth Lock closed means silence: the lock tears the circuit down anyway, and a locked phone
    /// that keeps talking to a relay is itself a signal.
    var unlocked = false
    /// The transport is fail-closed, so without a circuit there is nothing to send over.
    var circuitUp = false
    /// ETAPP 18: whether the noise is going to a pairing or to a decoy queue. It says nothing about
    /// whether noise goes out at all — it always does once the four conditions above hold — and exists
    /// only so the security centre can tell the user where it went. Making it a condition was the bug:
    /// an app that falls silent exactly when it has no contacts has announced that it has none.
    var pairedDestination = false

    var shouldSend: Bool { enabled && foreground && unlocked && circuitUp }

    /// Why it is quiet, or where it is going, for the security centre. Order matters: the user is told
    /// the thing they can act on first.
    var statusText: String {
        if !enabled { return "Av" }
        if !unlocked { return "Pausad: appen är låst" }
        if !foreground { return "Pausad: appen är i bakgrunden" }
        if !circuitUp { return "Pausad: ingen Tor-krets" }
        return pairedDestination ? "Aktiv: till en parad kontakt" : "Aktiv: till en egen decoy-kö"
    }
}

/// The irregular interval. A fixed cadence would be its own fingerprint, so each wait is drawn fresh.
enum CoverTrafficSchedule {
    static let minimum: TimeInterval = 15
    static let maximum: TimeInterval = 35
    /// The midpoint, with the jitter reaching equally far either way.
    static var base: TimeInterval { (minimum + maximum) / 2 }
    static var jitter: TimeInterval { (maximum - minimum) / 2 }

    static func nextDelay(_ draw: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> TimeInterval {
        let offset = draw(-1.0...1.0)
        let delay = base + offset * jitter
        return Swift.min(maximum, Swift.max(minimum, delay))
    }
}

/// What actually waits. Separated from the controller so the rules can be tested with a clock that does
/// not tick on its own.
protocol CoverTrafficTicker: AnyObject {
    var isTicking: Bool { get }
    func start(after delay: TimeInterval, fire: @escaping () -> Void)
    func stop()
}

/// Production: a single-shot timer rescheduled with a fresh delay after each send, so no two intervals
/// are the same length.
final class TimerCoverTicker: CoverTrafficTicker {
    private var timer: Timer?
    var isTicking: Bool { timer != nil }

    func start(after delay: TimeInterval, fire: @escaping () -> Void) {
        stop()
        let t = Timer(timeInterval: delay, repeats: false) { _ in fire() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Holds the conditions, starts and stops the noise as they change, and counts what went out. Not
/// main-actor isolated for the same reason BurnController is not: every entry point is already on the
/// main thread, and a main-actor static `shared` cannot be a default property value without warnings.
final class CoverTrafficController: ObservableObject {
    static let shared = CoverTrafficController()

    @Published private(set) var conditions = CoverTrafficConditions()
    @Published private(set) var isRunning = false
    @Published private(set) var sentCount = 0

    /// What puts an envelope on the wire. Injected, so the controller knows nothing about relays.
    var send: (() -> Void)?

    private let ticker: CoverTrafficTicker
    private let draw: (ClosedRange<Double>) -> Double

    init(ticker: CoverTrafficTicker = TimerCoverTicker(),
         draw: @escaping (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) {
        self.ticker = ticker
        self.draw = draw
    }

    func setEnabled(_ on: Bool) { update { $0.enabled = on } }
    func setForeground(_ on: Bool) { update { $0.foreground = on } }
    func setUnlocked(_ on: Bool) { update { $0.unlocked = on } }
    func setCircuitUp(_ on: Bool) { update { $0.circuitUp = on } }
    func setPairedDestination(_ on: Bool) { update { $0.pairedDestination = on } }

    private func update(_ change: (inout CoverTrafficConditions) -> Void) {
        var next = conditions
        change(&next)
        guard next != conditions else { return }
        conditions = next
        reconcile()
    }

    /// Starts the noise when every condition holds and stops it the instant one stops holding. Called on
    /// every change, so a lock, a backgrounding or a lost circuit takes effect immediately rather than
    /// at the end of the current wait.
    private func reconcile() {
        if conditions.shouldSend {
            guard !ticker.isTicking else { return }
            isRunning = true
            arm()
        } else {
            ticker.stop()
            isRunning = false
        }
    }

    private func arm() {
        ticker.start(after: CoverTrafficSchedule.nextDelay(draw)) { [weak self] in self?.fire() }
    }

    /// One dummy packet, then a fresh wait. The conditions are checked again here, because a timer that
    /// was already in flight when the app was locked must not get one last word in.
    func fire() {
        guard conditions.shouldSend else {
            ticker.stop()
            isRunning = false
            return
        }
        sentCount &+= 1
        send?()
        arm()
    }

    /// For a burn: the counter is part of what the user did, so it goes too.
    func reset() {
        ticker.stop()
        isRunning = false
        sentCount = 0
    }
}
