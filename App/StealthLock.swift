import Foundation
import Combine
import CoreGraphics
import CryptoKit

// MARK: - Secure storage

/// The small amount of state the lock has to survive a force-quit and a reboot. The Keychain is the
/// only store on iOS that does, and it gets the same protection as the identity keys: readable after
/// the first unlock, bound to this device, never synchronised to iCloud.
protocol SecureKeyValueStore: AnyObject {
    func read(_ account: String) -> Data?
    func write(_ data: Data, account: String)
    func remove(_ account: String)
}

final class KeychainStealthStore: SecureKeyValueStore {
    private let service = "se.rabbitnotes.ios.stealth.v1"

    func read(_ account: String) -> Data? {
        var res: AnyObject?
        guard SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account,
                                   kSecReturnData as String: true,
                                   kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &res) == errSecSuccess,
              let data = res as? Data else { return nil }
        return data
    }

    func write(_ data: Data, account: String) {
        remove(account)
        SecItemAdd([kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecValueData as String: data,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                    kSecAttrSynchronizable as String: false] as CFDictionary, nil)
    }

    func remove(_ account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }
}

/// The test binaries run as plain command-line tools and have no Keychain of their own.
final class InMemoryStealthStore: SecureKeyValueStore {
    private var items: [String: Data] = [:]
    init() {}
    func read(_ account: String) -> Data? { items[account] }
    func write(_ data: Data, account: String) { items[account] = data }
    func remove(_ account: String) { items.removeValue(forKey: account) }
    /// Only for tests: proves that a burn really empties the store rather than overwriting one key.
    var storedAccounts: [String] { items.keys.sorted() }
}

// MARK: - The hold

/// The arithmetic behind the hold, kept free of SwiftUI and of timers so the thresholds can be tested
/// rather than eyeballed.
/// ETAPP 16: TILLFÄLLIG UTVECKLINGSLUCKA. Öppnar låset utan gest, så att ingen kan låsa ut sig själv
/// medan appen byggs ut. Detta är en verklig säkerhetslucka: den som får tag i telefonen kan öppna
/// skalet med ett tryck. Den ska stå på false före lansering, och raden nedan är det enda som behöver
/// ändras för att stänga den.
enum DevUnlock {
    #if DEBUG
    static let enabled = true
    #else
    static let enabled = false
    #endif
    /// Knappens text, på ett ställe så att den är lätt att hitta när luckan ska bort.
    static let title = "Dev: Lås upp"
}

enum BurnCountdown {
    /// A press shorter than this is a tap, and a tap seals the app.
    static let shortPress: TimeInterval = 0.3
    /// A press this long destroys everything.
    static let total: TimeInterval = 5.0

    enum PressOutcome: Equatable {
        case stealthLock
        /// Let go after the tap window but before the end: nothing happens, by design.
        case cancelled
        case totalBurn
    }

    static func outcome(forPressOf elapsed: TimeInterval) -> PressOutcome {
        if elapsed < shortPress { return .stealthLock }
        if elapsed >= total { return .totalBurn }
        return .cancelled
    }

    /// ETAPP 16: the visual beat. Slightly shorter than a second so each new digit lands just before
    /// the second it stands for runs out, which is what makes the count feel driven rather than
    /// delayed. It governs the ring and the digits only: the burn itself still happens at `total`, and
    /// the digit is clamped so it cannot show 0 one instant early.
    static let beat: TimeInterval = 0.99

    /// 5 at the start, then 4, 3, 2, 1, and 0 only once the full five seconds have actually passed.
    static func secondsLeft(elapsed: TimeInterval) -> Int {
        guard elapsed > 0 else { return Int(total) }
        if elapsed >= total { return 0 }
        // Never 0 before the burn: the beat is shorter than a second, so counting on the beat alone
        // would put a 0 on screen while the finger could still save everything.
        return max(1, Int(total) - Int((elapsed / beat).rounded(.down)))
    }

    /// The ring refills and empties linearly within each beat, and stands full at the end.
    static func ringProgress(elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        if elapsed >= total { return 1 }
        let within = elapsed.truncatingRemainder(dividingBy: beat)
        return within / beat
    }

    /// How many beats have gone by, which is also how many haptic pulses should have fired. Capped at
    /// the five digits, so the final pulse at 0 is counted once and not again.
    static func pulses(elapsed: TimeInterval) -> Int {
        guard elapsed > 0 else { return 0 }
        if elapsed >= total { return Int(total) }
        return min(Int(total), Int((elapsed / beat).rounded(.down)))
    }

    /// ETAPP 16: how long the shockwave takes to travel out and fade. The destruction itself does not
    /// wait for it; this is only how long the overlay stays up to show what already happened.
    static let shockwaveDuration: TimeInterval = 0.9
    /// How far the shockwave ring expands before it is gone.
    static let shockwaveScale: Double = 1.9

    /// Whether the overlay has reached the moment of the burn: full glow, the word, the shockwave.
    static func hasDetonated(elapsed: TimeInterval) -> Bool { elapsed >= total }

    /// The ring is hidden for a tap, so a quick press does not flash a countdown at the user.
    static func showsRing(elapsed: TimeInterval) -> Bool { elapsed >= shortPress }
}

// MARK: - The gesture itself

/// A drawn unlock gesture, reduced to the cells it crosses on a 3 x 3 grid. The raw coordinates are
/// never kept and never compared: two drawings of the same shape give the same cell path, while the
/// path is what carries the secret. Repeats of the cell you are already in are collapsed, so how fast
/// or how slowly the shape is drawn changes nothing.
struct UnlockGesture: Equatable {
    /// ETAPP 17: 3 x 3. Nine points is the most a thumb reaches without shifting grip, and a pattern
    /// drawn in one hand is a pattern that gets drawn at all. The stretched hashing below is unchanged,
    /// which matters more here than before: nine points and a short path is a smaller space than sixteen
    /// were, so the 60 000 rounds are doing more of the work.
    static let grid = 3
    static let cellCount = grid * grid
    static let minimumCells = 4

    let cells: [Int]

    init?(cells: [Int]) {
        guard cells.count >= Self.minimumCells,
              cells.allSatisfy({ (0..<Self.cellCount).contains($0) }) else { return nil }
        self.cells = cells
    }

    /// `points` are expected in the unit square. Anything outside it is clamped rather than rejected,
    /// because a finger that slides off the edge of the pad is a normal part of drawing a shape.
    init?(points: [CGPoint]) {
        var path: [Int] = []
        for point in points {
            let x = min(max(point.x, 0), 0.999_999)
            let y = min(max(point.y, 0), 0.999_999)
            let column = Int(x * CGFloat(Self.grid))
            let row = Int(y * CGFloat(Self.grid))
            let cell = row * Self.grid + column
            if path.last != cell { path.append(cell) }
        }
        self.init(cells: path)
    }
}

/// Turns a gesture into something that can be stored without storing the gesture. A 3 x 3 grid and a
/// short path is a small search space, so the digest is stretched: 60 000 rounds of SHA-256 over a
/// random 32-byte salt costs a fraction of a second on the device and makes a brute force over the
/// stored value expensive. Comparison is constant-time.
enum GestureSecret {
    static let rounds = 60_000

    static func newSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    static func digest(_ gesture: UnlockGesture, salt: Data) -> Data {
        var seed = Data("rabbit-stealth-gesture-v1".utf8)
        seed.append(salt)
        for cell in gesture.cells {
            seed.append(UInt8(truncatingIfNeeded: cell))
        }
        var current = Data(SHA256.hash(data: seed))
        for _ in 1..<rounds {
            var round = Data(salt)
            round.append(current)
            current = Data(SHA256.hash(data: round))
        }
        return current
    }

    /// Constant time over the whole length: a mismatch in the first byte costs the same as the last.
    static func matches(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

/// What the two enrolled gestures are, and nothing else. Salts are per gesture.
struct GestureEnrollment: Codable, Equatable {
    var unlockSalt: Data
    var unlockDigest: Data
    var duressSalt: Data?
    var duressDigest: Data?
    /// ETAPP 17: which grid the gesture was drawn on. Optional, because an enrolment stored before
    /// Etapp 17 has no such field; a missing value means the old 4 x 4 pad.
    var gridSize: Int?
    var hasDuress: Bool { duressSalt != nil && duressDigest != nil }
    /// A gesture drawn on a different grid can never be redrawn on this one: the digest was taken over
    /// cell numbers that no longer mean the same squares. Such an enrolment is stale, not wrong.
    var matchesCurrentGrid: Bool { (gridSize ?? 4) == UnlockGesture.grid }
}

// MARK: - The lock

/// Owns whether the app is sealed, what opens it, and what a burn destroys.
///
/// Locking is deliberately the cheapest thing in here: the published flag flips first and
/// synchronously, so the cover is up on the very next frame, and only then does the lock write to the
/// Keychain and tell the rest of the app to empty its buffers. Persisting first would put a Keychain
/// round trip between the press and the cover.
enum PatternFlashTimeline {
    static let delay: TimeInterval = 1.5
    static let fadeDuration: TimeInterval = 1.0
    static let totalDuration: TimeInterval = delay + fadeDuration

    static func opacity(elapsed: TimeInterval) -> Double {
        guard elapsed >= delay, elapsed < totalDuration else { return 0.0 }
        if elapsed == delay { return 1.0 }
        let progress = min(max((elapsed - delay) / fadeDuration, 0.0), 1.0)
        let remaining = 1.0 - progress
        return remaining * remaining * remaining
    }

    static func isActive(elapsed: TimeInterval) -> Bool {
        elapsed >= 0.0 && elapsed < totalDuration
    }
}

final class StealthLock: ObservableObject {
    enum Account {
        static let locked = "locked"
        static let enrollment = "enrollment"
        static let onboarded = "onboarded"
    }

    enum UnlockOutcome: Equatable {
        /// The real gesture. The app opens.
        case opened
        /// The duress gesture. The app opens exactly as above, and everything is already gone.
        case duress
        case rejected
    }

    static let shared = StealthLock(store: KeychainStealthStore())

    private let store: SecureKeyValueStore
    private let uptimeProvider: () -> TimeInterval
    private var burnHandlers: [() -> Void] = []
    private var lockHandlers: [() -> Void] = []
    private var unlockHandlers: [() -> Void] = []

    @Published private(set) var isLocked: Bool
    @Published private(set) var onboardingCompleted: Bool
    @Published private(set) var isEnrolled: Bool
    /// Counts rejected attempts in this run only. Never persisted: a count on disk is itself a signal.
    @Published private(set) var failedAttempts = 0
    /// ETAPP 17: set when a gesture is on file that was drawn on the old 4 x 4 pad. It cannot be redrawn
    /// on a 3 x 3 pad, so leaving the app sealed behind it would be a lock with no key. The app opens and
    /// asks for a new gesture instead, and says so rather than quietly dropping the old one.
    @Published private(set) var needsGestureReenrollment = false
    @Published private(set) var lockSessionID: UUID?
    @Published private(set) var lockSessionStartedAt: TimeInterval?

    init(store: SecureKeyValueStore, uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.store = store
        self.uptimeProvider = uptimeProvider
        self.onboardingCompleted = store.read(Account.onboarded) == Data([1])
        let stored: GestureEnrollment? = store.read(Account.enrollment).flatMap {
            try? JSONDecoder().decode(GestureEnrollment.self, from: $0)
        }
        let stale = stored != nil && !(stored!.matchesCurrentGrid)
        self.needsGestureReenrollment = stale
        self.isEnrolled = stored != nil && !stale
        // A stale gesture cannot open anything, so the app must not start sealed behind it.
        self.isLocked = stale ? false : (store.read(Account.locked) == Data([1]))
        if stale { store.remove(Account.locked) }
        if self.isLocked {
            self.lockSessionID = UUID()
            self.lockSessionStartedAt = uptimeProvider()
        }
    }

    /// Called once the user has drawn a gesture on the new pad.
    private func clearReenrollmentNotice() { needsGestureReenrollment = false }

    /// Runs on every burn, in the order registered. The app puts the contact list, the identity keys,
    /// the ratchet states, the profile and the Tor circuit in here at launch; the tests put a counter.
    func onBurn(_ handler: @escaping () -> Void) { burnHandlers.append(handler) }

    /// Runs every time the lock closes, after the cover is already up: emptying the audio and message
    /// buffers in RAM and taking the Tor session down belong here, not in front of the cover.
    func onLock(_ handler: @escaping () -> Void) { lockHandlers.append(handler) }

    /// Runs when the lock opens, whichever gesture opened it. What the lock tore down has to be built
    /// back up here: the Tor circuit and the chat the DOM wipe emptied.
    func onUnlock(_ handler: @escaping () -> Void) { unlockHandlers.append(handler) }

    func currentUptime() -> TimeInterval {
        uptimeProvider()
    }

    func patternFlashOpacity(at uptime: TimeInterval) -> Double {
        guard isLocked, lockSessionID != nil, let startedAt = lockSessionStartedAt else { return 0.0 }
        return PatternFlashTimeline.opacity(elapsed: uptime - startedAt)
    }

    func isPatternFlashActive(at uptime: TimeInterval) -> Bool {
        guard isLocked, lockSessionID != nil, let startedAt = lockSessionStartedAt else { return false }
        return PatternFlashTimeline.isActive(elapsed: uptime - startedAt)
    }

    // MARK: Locking

    /// ETAPP 16: opens the lock without a gesture. Does nothing at all when the switch is off, so the
    /// shipped build has no such path even if a button somewhere still calls it.
    @discardableResult
    func devUnlock() -> Bool {
        guard DevUnlock.enabled, isLocked else { return false }
        unlock()
        return true
    }

    func lock() {
        guard !isLocked else { return }
        isLocked = true
        failedAttempts = 0
        lockSessionID = UUID()
        lockSessionStartedAt = uptimeProvider()
        store.write(Data([1]), account: Account.locked)
        lockHandlers.forEach { $0() }
    }

    private func unlock() {
        let wasLocked = isLocked
        isLocked = false
        failedAttempts = 0
        lockSessionID = nil
        lockSessionStartedAt = nil
        store.remove(Account.locked)
        // Only when something was actually sealed. Opening an app that was never locked must not
        // trigger a reload of a chat nobody closed.
        if wasLocked { unlockHandlers.forEach { $0() } }
    }

    // MARK: Enrolment

    /// Both gestures are replaced together, so a half-written pair can never be left behind.
    @discardableResult
    func enroll(unlock gesture: UnlockGesture, duress: UnlockGesture?) -> Bool {
        if let duress, duress.cells == gesture.cells { return false }
        let unlockSalt = GestureSecret.newSalt()
        var enrollment = GestureEnrollment(unlockSalt: unlockSalt,
                                           unlockDigest: GestureSecret.digest(gesture, salt: unlockSalt),
                                           duressSalt: nil, duressDigest: nil,
                                           gridSize: UnlockGesture.grid)
        if let duress {
            let duressSalt = GestureSecret.newSalt()
            enrollment.duressSalt = duressSalt
            enrollment.duressDigest = GestureSecret.digest(duress, salt: duressSalt)
        }
        guard persist(enrollment) else { return false }
        clearReenrollmentNotice()
        return true
    }

    func completeOnboarding() {
        store.write(Data([1]), account: Account.onboarded)
        onboardingCompleted = true
    }

    private var enrollment: GestureEnrollment? {
        guard let data = store.read(Account.enrollment),
              let decoded = try? JSONDecoder().decode(GestureEnrollment.self, from: data) else { return nil }
        // ETAPP 17: an enrolment from the old grid is treated as absent. Comparing against it could only
        // ever reject, and a lock that can only reject is a lock nobody can open.
        guard decoded.matchesCurrentGrid else { return nil }
        return decoded
    }

    // MARK: Opening

    /// The duress gesture opens the app and burns it. Nothing in the return path or in the time taken
    /// distinguishes the two outcomes for anyone watching the screen: both open.
    func attempt(_ gesture: UnlockGesture) -> UnlockOutcome {
        guard let enrollment else {
            // Nothing enrolled means nothing to protect yet. Refusing here would brick the app.
            unlock()
            return .opened
        }
        if let salt = enrollment.duressSalt, let digest = enrollment.duressDigest,
           GestureSecret.matches(GestureSecret.digest(gesture, salt: salt), digest) {
            burn()
            unlock()
            return .duress
        }
        if GestureSecret.matches(GestureSecret.digest(gesture, salt: enrollment.unlockSalt), enrollment.unlockDigest) {
            unlock()
            return .opened
        }
        failedAttempts += 1
        return .rejected
    }

    // MARK: Changing a gesture

    /// Read-only check, used before a gesture may be replaced. Never touches the lock state, so it
    /// cannot be used to open the app from inside the settings sheet.
    func verifiesUnlockGesture(_ gesture: UnlockGesture) -> Bool {
        guard let enrollment else { return false }
        return GestureSecret.matches(GestureSecret.digest(gesture, salt: enrollment.unlockSalt), enrollment.unlockDigest)
    }

    private func matchesDuress(_ gesture: UnlockGesture, _ enrollment: GestureEnrollment) -> Bool {
        guard let salt = enrollment.duressSalt, let digest = enrollment.duressDigest else { return false }
        return GestureSecret.matches(GestureSecret.digest(gesture, salt: salt), digest)
    }

    /// Replaces one gesture and keeps the other. The two are compared through their digests, because
    /// the gestures themselves are not stored and cannot be compared directly.
    @discardableResult
    func replaceUnlockGesture(_ gesture: UnlockGesture) -> Bool {
        guard var enrollment else { return false }
        guard !matchesDuress(gesture, enrollment) else { return false }
        let salt = GestureSecret.newSalt()
        enrollment.unlockSalt = salt
        enrollment.unlockDigest = GestureSecret.digest(gesture, salt: salt)
        return persist(enrollment)
    }

    @discardableResult
    func replaceDuressGesture(_ gesture: UnlockGesture) -> Bool {
        guard var enrollment else { return false }
        guard !GestureSecret.matches(GestureSecret.digest(gesture, salt: enrollment.unlockSalt), enrollment.unlockDigest) else { return false }
        let salt = GestureSecret.newSalt()
        enrollment.duressSalt = salt
        enrollment.duressDigest = GestureSecret.digest(gesture, salt: salt)
        return persist(enrollment)
    }

    private func persist(_ enrollment: GestureEnrollment) -> Bool {
        guard let data = try? JSONEncoder().encode(enrollment) else { return false }
        store.write(data, account: Account.enrollment)
        isEnrolled = true
        return true
    }

    // MARK: Burning

    /// Everything this object owns goes first, so a crash halfway through still leaves no gesture and
    /// no onboarding flag behind. Then the registered handlers run.
    func burn() {
        // A burn always opens the app: it has just destroyed the gesture, and a sealed app with no
        // gesture could never be opened again. That means a burn from behind the lock, which is what
        // the duress gesture is, also has to run the unlock handlers. Otherwise the Tor circuit the
        // lock took down would stay down and the chat would never be rebuilt, and the duress gesture
        // has to leave the app looking exactly like a normal unlock.
        let wasLocked = isLocked
        store.remove(Account.enrollment)
        store.remove(Account.onboarded)
        store.remove(Account.locked)
        isEnrolled = false
        onboardingCompleted = false
        isLocked = false
        failedAttempts = 0
        lockSessionID = nil
        lockSessionStartedAt = nil
        // Det finns inget gammalt mönster kvar att varna om när allt är borta.
        needsGestureReenrollment = false
        burnHandlers.forEach { $0() }
        if wasLocked { unlockHandlers.forEach { $0() } }
    }
}
