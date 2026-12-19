import Foundation
import CoreGraphics

@main
struct StealthLockTests {
    /// Draws a straight run across the top row of the grid: cells 0, 1, 2, 3.
    static func topRow() -> UnlockGesture {
        UnlockGesture(points: (0..<40).map { CGPoint(x: Double($0) / 40.0, y: 0.1) })!
    }

    /// Down the left column: cells 0, 4, 8, 12.
    static func leftColumn() -> UnlockGesture {
        UnlockGesture(points: (0..<40).map { CGPoint(x: 0.1, y: Double($0) / 40.0) })!
    }

    static func main() throws {
        // ---------- the gesture itself ----------

        precondition(topRow().cells == [0, 1, 2, 3], "FAIL: the top row must map to 0-3, got \(topRow().cells)")
        precondition(leftColumn().cells == [0, 4, 8, 12], "FAIL: the left column must map to 0,4,8,12")

        // A finger that lingers in one cell must not multiply it: speed cannot change the secret.
        let lingering = UnlockGesture(points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.12, y: 0.11),
                                               CGPoint(x: 0.4, y: 0.1), CGPoint(x: 0.42, y: 0.12),
                                               CGPoint(x: 0.6, y: 0.1), CGPoint(x: 0.9, y: 0.1)])
        precondition(lingering?.cells == [0, 1, 2, 3], "FAIL: repeats within one cell must collapse")

        precondition(UnlockGesture(points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.4, y: 0.1)]) == nil,
                     "FAIL: a two-cell path is below the minimum and must be refused")
        precondition(UnlockGesture(cells: [0, 1, 2]) == nil, "FAIL: three cells is below the minimum")
        precondition(UnlockGesture(cells: [0, 1, 2, 16]) == nil, "FAIL: a cell outside the grid must be refused")

        // A finger that slides off the edge is clamped back onto the pad, not thrown away.
        let offEdge = UnlockGesture(points: [CGPoint(x: -0.4, y: 0.1), CGPoint(x: 0.3, y: 0.1),
                                             CGPoint(x: 0.6, y: 0.1), CGPoint(x: 1.9, y: 0.1)])
        precondition(offEdge?.cells == [0, 1, 2, 3], "FAIL: points outside the unit square must clamp")

        // ---------- the stored secret ----------

        let saltA = GestureSecret.newSalt()
        let saltB = GestureSecret.newSalt()
        precondition(saltA.count == 32 && saltA != saltB, "FAIL: salts must be 32 random bytes")
        let digestA = GestureSecret.digest(topRow(), salt: saltA)
        precondition(digestA.count == 32, "FAIL: the digest must be 32 bytes")
        precondition(GestureSecret.digest(topRow(), salt: saltA) == digestA, "FAIL: the digest must be stable")
        precondition(GestureSecret.digest(topRow(), salt: saltB) != digestA, "FAIL: a new salt must give a new digest")
        precondition(GestureSecret.digest(leftColumn(), salt: saltA) != digestA, "FAIL: another path must give another digest")
        precondition(GestureSecret.matches(digestA, digestA), "FAIL: a digest must match itself")
        precondition(!GestureSecret.matches(digestA, GestureSecret.digest(leftColumn(), salt: saltA)),
                     "FAIL: two different digests must not match")
        precondition(!GestureSecret.matches(digestA, digestA.dropLast()), "FAIL: lengths must have to agree")
        precondition(!GestureSecret.matches(Data(), Data()), "FAIL: empty must never count as a match")

        // ---------- enrolment, locking and opening ----------

        let store = InMemoryStealthStore()
        let lock = StealthLock(store: store)
        precondition(!lock.isLocked && !lock.isEnrolled && !lock.onboardingCompleted,
                     "FAIL: a fresh install is unlocked, unenrolled and not onboarded")

        precondition(lock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enrolment must succeed")
        precondition(lock.isEnrolled, "FAIL: the lock must report itself enrolled")
        precondition(!lock.enroll(unlock: topRow(), duress: topRow()),
                     "FAIL: the duress gesture must not be allowed to equal the unlock gesture")
        lock.completeOnboarding()
        precondition(lock.onboardingCompleted, "FAIL: onboarding must be recorded")

        // The raw gesture must be nowhere in the store, under any key.
        let enrolled = store.read(StealthLock.Account.enrollment)!
        precondition(!String(data: enrolled, encoding: .utf8)!.contains("\"cells\""),
                     "FAIL: the stored enrolment must not carry the path")

        lock.lock()
        precondition(lock.isLocked, "FAIL: lock() must close the lock")
        precondition(store.read(StealthLock.Account.locked) == Data([1]),
                     "FAIL: the closed lock must be written to the store, or it will not survive a force-quit")

        // Force-quit and relaunch: a new object on the same store comes up locked.
        let afterRelaunch = StealthLock(store: store)
        precondition(afterRelaunch.isLocked, "FAIL: the lock must survive a relaunch")
        precondition(afterRelaunch.isEnrolled, "FAIL: the enrolment must survive a relaunch")
        precondition(afterRelaunch.onboardingCompleted, "FAIL: onboarding must survive a relaunch")

        // A wrong gesture is refused and leaves the lock closed.
        let wrong = UnlockGesture(cells: [3, 2, 1, 0])!
        precondition(afterRelaunch.attempt(wrong) == .rejected, "FAIL: a wrong gesture must be rejected")
        precondition(afterRelaunch.isLocked, "FAIL: a rejected gesture must leave the lock closed")
        precondition(afterRelaunch.failedAttempts == 1, "FAIL: the attempt must be counted")
        precondition(afterRelaunch.attempt(wrong) == .rejected && afterRelaunch.failedAttempts == 2,
                     "FAIL: attempts must keep counting")
        precondition(afterRelaunch.isEnrolled, "FAIL: a wrong gesture must never destroy the enrolment")

        // The right gesture opens it, and the closed-lock marker goes with it.
        precondition(afterRelaunch.attempt(topRow()) == .opened, "FAIL: the real gesture must open the lock")
        precondition(!afterRelaunch.isLocked, "FAIL: the lock must be open")
        precondition(store.read(StealthLock.Account.locked) == nil, "FAIL: the marker must be removed")
        precondition(afterRelaunch.failedAttempts == 0, "FAIL: a successful attempt must clear the counter")

        // ---------- what the lock empties ----------

        var lockCalls = 0
        afterRelaunch.onLock { lockCalls += 1 }
        afterRelaunch.lock()
        precondition(lockCalls == 1, "FAIL: the lock handlers must run")
        afterRelaunch.lock()
        precondition(lockCalls == 1, "FAIL: locking an already closed lock must not run them again")
        _ = afterRelaunch.attempt(topRow())

        // ---------- changing a gesture ----------

        precondition(afterRelaunch.verifiesUnlockGesture(topRow()), "FAIL: the current gesture must verify")
        precondition(!afterRelaunch.verifiesUnlockGesture(wrong), "FAIL: a wrong gesture must not verify")
        precondition(!afterRelaunch.isLocked, "FAIL: verifying must never change the lock state")

        let newUnlock = UnlockGesture(cells: [12, 13, 14, 15])!
        precondition(!afterRelaunch.replaceUnlockGesture(leftColumn()),
                     "FAIL: the new unlock gesture must not be allowed to equal the duress gesture")
        precondition(afterRelaunch.replaceUnlockGesture(newUnlock), "FAIL: replacing the unlock gesture must succeed")
        precondition(afterRelaunch.verifiesUnlockGesture(newUnlock), "FAIL: the new gesture must verify")
        precondition(!afterRelaunch.verifiesUnlockGesture(topRow()), "FAIL: the old gesture must stop working")
        precondition(!afterRelaunch.replaceDuressGesture(newUnlock),
                     "FAIL: the duress gesture must not be allowed to equal the unlock gesture")
        let newDuress = UnlockGesture(cells: [15, 11, 7, 3])!
        precondition(afterRelaunch.replaceDuressGesture(newDuress), "FAIL: replacing the duress gesture must succeed")
        precondition(afterRelaunch.verifiesUnlockGesture(newUnlock), "FAIL: replacing one gesture must keep the other")

        // ---------- the duress gesture ----------

        let duressStore = InMemoryStealthStore()
        let duressLock = StealthLock(store: duressStore)
        var burnCalls = 0
        duressLock.onBurn { burnCalls += 1 }
        precondition(duressLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enrolment")
        duressLock.completeOnboarding()
        duressLock.lock()
        precondition(duressLock.attempt(leftColumn()) == .duress, "FAIL: the duress gesture must be recognised")
        precondition(!duressLock.isLocked, "FAIL: the duress gesture must open the app, exactly like the real one")
        precondition(burnCalls == 1, "FAIL: the duress gesture must burn")
        precondition(!duressLock.isEnrolled && !duressLock.onboardingCompleted,
                     "FAIL: a burn must leave no enrolment and no onboarding behind")
        precondition(duressStore.storedAccounts.isEmpty,
                     "FAIL: a burn must empty the store, not overwrite one key: \(duressStore.storedAccounts)")

        // ---------- a plain total burn ----------

        let burnStore = InMemoryStealthStore()
        let burnLock = StealthLock(store: burnStore)
        var order: [String] = []
        burnLock.onBurn { order.append("contacts") }
        burnLock.onBurn { order.append("keys") }
        burnLock.enroll(unlock: topRow(), duress: nil)
        burnLock.completeOnboarding()
        burnLock.lock()
        burnLock.burn()
        precondition(order == ["contacts", "keys"], "FAIL: burn handlers must run in the order registered")
        precondition(burnStore.storedAccounts.isEmpty, "FAIL: the store must be empty after a burn")
        precondition(!burnLock.isLocked, "FAIL: a burn leaves the app open on an empty install, not sealed")
        precondition(StealthLock(store: burnStore).onboardingCompleted == false,
                     "FAIL: the app must come back in onboarding after a burn")

        // Nothing enrolled means nothing to keep anyone out of: the lock must not brick the app.
        let emptyLock = StealthLock(store: InMemoryStealthStore())
        emptyLock.lock()
        precondition(emptyLock.attempt(topRow()) == .opened, "FAIL: an unenrolled lock must open on any gesture")

        // ---------- what opening the lock has to put back ----------

        // ETAPP 14: the lock takes the chat's DOM and the Tor circuit down with it, so opening it has
        // to build both back up. The handlers must fire on the way out, and only when something was
        // actually sealed.
        let cycleStore = InMemoryStealthStore()
        let cycleLock = StealthLock(store: cycleStore)
        var trail: [String] = []
        cycleLock.onLock { trail.append("wipeDOM") }
        cycleLock.onLock { trail.append("purgeAudio") }
        cycleLock.onUnlock { trail.append("reload") }
        cycleLock.enroll(unlock: topRow(), duress: leftColumn())
        cycleLock.completeOnboarding()

        // Opening an app that was never sealed must not reload a chat nobody closed.
        precondition(cycleLock.attempt(topRow()) == .opened, "FAIL: the real gesture opens")
        precondition(trail.isEmpty, "FAIL: nothing may fire when the app was not locked, got \(trail)")

        cycleLock.lock()
        precondition(trail == ["wipeDOM", "purgeAudio"],
                     "FAIL: the DOM must be wiped first, before anything slower: \(trail)")

        // A rejected gesture must not reload anything.
        precondition(cycleLock.attempt(UnlockGesture(cells: [1, 2, 3, 0])!) == .rejected, "FAIL: wrong gesture")
        precondition(trail == ["wipeDOM", "purgeAudio"], "FAIL: a rejected gesture must reload nothing")

        precondition(cycleLock.attempt(topRow()) == .opened, "FAIL: the real gesture opens")
        precondition(trail == ["wipeDOM", "purgeAudio", "reload"], "FAIL: opening must reload the chat")

        // The duress gesture also opens, so it has to rebuild too, on top of having burned everything.
        cycleLock.enroll(unlock: topRow(), duress: leftColumn())
        trail.removeAll()
        cycleLock.lock()
        precondition(cycleLock.attempt(leftColumn()) == .duress, "FAIL: duress")
        precondition(trail == ["wipeDOM", "purgeAudio", "reload"],
                     "FAIL: the duress gesture must leave the app looking like a normal unlock: \(trail)")

        // A burn from the button, with the app open, has nothing to put back: the chat was never
        // wiped and the circuit was never taken down, so no unlock handler may fire.
        let buttonStore = InMemoryStealthStore()
        let buttonLock = StealthLock(store: buttonStore)
        var buttonTrail: [String] = []
        buttonLock.onLock { buttonTrail.append("lock") }
        buttonLock.onUnlock { buttonTrail.append("unlock") }
        buttonLock.onBurn { buttonTrail.append("burn") }
        buttonLock.enroll(unlock: topRow(), duress: nil)
        buttonLock.completeOnboarding()
        buttonLock.burn()
        precondition(buttonTrail == ["burn"],
                     "FAIL: a burn on an open app must only burn, got \(buttonTrail)")

        // ---------- burn-after-reading ----------

        precondition(BurnPolicy.seconds(contactOverride: nil, fallback: .fiveMinutes) == 300,
                     "FAIL: with no override the profile's default applies")
        precondition(BurnPolicy.seconds(contactOverride: 30, fallback: .oneHour) == 30,
                     "FAIL: the contact card's own time must win over the default")
        precondition(BurnPolicy.seconds(contactOverride: 0, fallback: .oneHour) == 0,
                     "FAIL: a contact may switch the timer off entirely")
        precondition(BurnPolicy.seconds(contactOverride: -5, fallback: .oneMinute) == 0,
                     "FAIL: a negative override must not become a countdown")
        precondition(BurnAfterReading(rawValue: 30) == .thirtySeconds, "FAIL: 30 s must be one of the choices")

        precondition(BurnPolicy.clock(30) == "0:30", "FAIL: 30 s reads as 0:30")
        precondition(BurnPolicy.clock(0) == "0:00", "FAIL: zero reads as 0:00")
        precondition(BurnPolicy.clock(60) == "1:00", "FAIL: a minute reads as 1:00")
        precondition(BurnPolicy.clock(299) == "4:59", "FAIL: just under five minutes reads as 4:59")
        precondition(BurnPolicy.clock(3599) == "59:59", "FAIL: just under an hour stays in minutes")
        precondition(BurnPolicy.clock(3600) == "1:00:00", "FAIL: an hour reads as 1:00:00")
        precondition(BurnPolicy.clock(86_399) == "23:59:59", "FAIL: a day less a second reads as 23:59:59")

        // ---------- the five-second hold ----------

        precondition(BurnCountdown.outcome(forPressOf: 0.0) == .stealthLock, "FAIL: a tap seals the app")
        precondition(BurnCountdown.outcome(forPressOf: 0.29) == .stealthLock, "FAIL: just under 0,3 s is still a tap")
        precondition(BurnCountdown.outcome(forPressOf: 0.3) == .cancelled, "FAIL: 0,3 s is past the tap window")
        precondition(BurnCountdown.outcome(forPressOf: 4.99) == .cancelled,
                     "FAIL: letting go before the end must cancel without deleting anything")
        precondition(BurnCountdown.outcome(forPressOf: 5.0) == .totalBurn, "FAIL: five seconds burns")
        precondition(BurnCountdown.outcome(forPressOf: 9.0) == .totalBurn, "FAIL: longer than five seconds still burns")

        precondition(BurnCountdown.secondsLeft(elapsed: 0) == 5, "FAIL: the countdown starts at 5")
        precondition(BurnCountdown.secondsLeft(elapsed: 0.9) == 5, "FAIL: still 5 before the first whole second")
        precondition(BurnCountdown.secondsLeft(elapsed: 1.0) == 4, "FAIL: 4 after one second")
        precondition(BurnCountdown.secondsLeft(elapsed: 4.0) == 1, "FAIL: 1 after four seconds")
        precondition(BurnCountdown.secondsLeft(elapsed: 4.99) == 1, "FAIL: still 1 just before the end")
        precondition(BurnCountdown.secondsLeft(elapsed: 5.0) == 0, "FAIL: 0 at the burn")
        precondition(BurnCountdown.secondsLeft(elapsed: 7.0) == 0, "FAIL: never below 0")

        // One full revolution per second.
        precondition(BurnCountdown.ringProgress(elapsed: 0) == 0, "FAIL: the ring starts empty")
        // ETAPP 16: en varv per TAKT, inte per sekund. Takten ar 0,99 s, sa halva varvet ligger pa
        // halva takten och inte pa halva sekunden.
        let halfBeat = BurnCountdown.beat / 2
        precondition(abs(BurnCountdown.ringProgress(elapsed: halfBeat) - 0.5) < 0.01,
                     "FAIL: half a turn at half a beat")
        precondition(abs(BurnCountdown.ringProgress(elapsed: BurnCountdown.beat * 2 + halfBeat) - 0.5) < 0.01,
                     "FAIL: the ring resets every beat")
        // Ringen ligger alltid inom varvet, hela nedrakningen igenom.
        var ringAt = 0.0
        while ringAt < BurnCountdown.total {
            let turn = BurnCountdown.ringProgress(elapsed: ringAt)
            precondition(turn >= 0 && turn <= 1, "FAIL: ringen gick utanfor sitt varv vid \(ringAt) s")
            ringAt += 1.0 / 60.0
        }
        precondition(BurnCountdown.ringProgress(elapsed: 5.0) == 1, "FAIL: the ring is full at the burn")

        precondition(BurnCountdown.pulses(elapsed: 0) == 0, "FAIL: no pulse before the first second")
        precondition(BurnCountdown.pulses(elapsed: 1.2) == 1, "FAIL: one pulse after one second")
        precondition(BurnCountdown.pulses(elapsed: 4.9) == 4, "FAIL: four pulses after four seconds")
        precondition(BurnCountdown.pulses(elapsed: 12.0) == 5, "FAIL: never more pulses than seconds in the hold")

        precondition(!BurnCountdown.showsRing(elapsed: 0.1), "FAIL: a tap must not flash the ring")
        precondition(BurnCountdown.showsRing(elapsed: 0.4), "FAIL: the ring appears once the press is a hold")

        // ---------- the profile ----------

        let profileStore = InMemoryStealthStore()
        let profiles = ProfileStore(store: profileStore)
        precondition(!profiles.profile.showsOnlineStatus, "FAIL: online status must be off by default")
        precondition(profiles.profile.alias.isEmpty, "FAIL: a fresh profile has no alias")
        if case .builtIn(let index) = profiles.profile.avatar {
            precondition((0..<BuiltInAvatars.count).contains(index), "FAIL: the default avatar must come from the set")
        } else {
            preconditionFailure("FAIL: a fresh profile must start on a built-in avatar")
        }

        // A contact's face must not change between launches, so it cannot come from Swift's per-launch
        // hash seed.
        let faceA = BuiltInAvatars.index(forID: "contact-abc")
        precondition(faceA == BuiltInAvatars.index(forID: "contact-abc"), "FAIL: the derived face must be stable")
        precondition((0..<BuiltInAvatars.count).contains(faceA), "FAIL: the face must be inside the set")
        precondition(BuiltInAvatars.index(forID: "contact-abd") != faceA || BuiltInAvatars.count == 1,
                     "FAIL: two ids should normally land on different faces")
        precondition(BuiltInAvatars.name(0) == "avatar-01" && BuiltInAvatars.name(BuiltInAvatars.count - 1) == String(format: "avatar-%02d", BuiltInAvatars.count),
                     "FAIL: the asset names must run from avatar-01")

        profiles.setAlias("   Räv   ")
        precondition(profiles.profile.alias == "Räv", "FAIL: the alias must be trimmed")
        profiles.setAlias(String(repeating: "x", count: 90))
        precondition(profiles.profile.alias.count == 40, "FAIL: the alias must be capped at 40 characters")
        profiles.setShowsOnlineStatus(true)
        profiles.setDefaultBurn(.tenSeconds)
        profiles.setAvatar(.builtIn(7))

        // Reopening the same store brings the same profile back.
        let reopened = ProfileStore(store: profileStore)
        precondition(reopened.profile.alias == profiles.profile.alias, "FAIL: the alias must persist")
        precondition(reopened.profile.showsOnlineStatus, "FAIL: the online toggle must persist")
        precondition(reopened.profile.defaultBurn == .tenSeconds, "FAIL: the burn default must persist")
        precondition(reopened.profile.avatar == .builtIn(7), "FAIL: the avatar choice must persist")
        precondition(reopened.profile.dropCode == profiles.profile.dropCode, "FAIL: the drop code must persist")

        // ---------- the drop code ----------

        let code = profiles.profile.dropCode
        precondition(code.count == DropCode.length, "FAIL: the drop code must be 16 characters")
        precondition(code.allSatisfy { DropCode.alphabet.contains($0) }, "FAIL: the code must stay inside the alphabet")
        precondition(!code.contains("O") && !code.contains("I") && !code.contains("0") && !code.contains("1"),
                     "FAIL: the alphabet must leave out the characters that are read wrong")
        precondition(DropCode.grouped(code).split(separator: " ").count == 4, "FAIL: the code is shown in four groups")
        precondition(DropCode.normalize(DropCode.grouped(code).lowercased()) == code,
                     "FAIL: a spaced, lowercased code must normalise back")
        precondition(DropCode.normalize("ABC") == nil, "FAIL: a short code must not normalise")

        let queue = DropCode.queue(forCode: code)!
        precondition(DropCode.queue(forCode: DropCode.grouped(code).lowercased())!.queueId == queue.queueId,
                     "FAIL: both sides of the same code must land on the same queue")
        let otherCode = DropCode.generate()
        precondition(DropCode.queue(forCode: otherCode)!.queueId != queue.queueId,
                     "FAIL: another code must mean another queue")
        precondition(RelayQueue.queueId(forToken: queue.fetchToken) == queue.queueId,
                     "FAIL: the derived queue must be internally consistent")

        profiles.rollDropCode()
        precondition(profiles.profile.dropCode != code, "FAIL: a new code must actually be new")
        precondition(DropCode.queue(forCode: profiles.profile.dropCode)!.queueId != queue.queueId,
                     "FAIL: a new code must make the old queue unreachable")

        profiles.wipe()
        precondition(profileStore.storedAccounts.isEmpty, "FAIL: wiping the profile must empty its store")
        precondition(profiles.profile.alias.isEmpty && !profiles.profile.showsOnlineStatus,
                     "FAIL: a wiped profile is a fresh profile")

        // ---------- a dropped note ----------

        let dropCode = DropCode.generate()
        let sealed = DropEnvelope.seal("Hämta paketet 14:20.", code: dropCode, envelopeID: "env-1")!
        precondition(sealed.kind == DropEnvelope.kind, "FAIL: the envelope must be marked as a drop")
        precondition(!sealed.ciphertext.contains("Hämta"), "FAIL: the text must not be readable in the envelope")
        precondition(DropEnvelope.open(sealed, code: dropCode) == "Hämta paketet 14:20.",
                     "FAIL: the same code must open the drop")
        precondition(DropEnvelope.open(sealed, code: DropCode.grouped(dropCode).lowercased()) != nil,
                     "FAIL: the code must open the drop however it was written")
        precondition(DropEnvelope.open(sealed, code: DropCode.generate()) == nil,
                     "FAIL: another code must not open the drop")

        // The envelope id is bound in, so a blob cannot be moved to another id.
        let moved = EncryptedEnvelope(v: sealed.v, envelopeID: "env-2", kind: sealed.kind,
                                      ephemeralPub: sealed.ephemeralPub, ciphertext: sealed.ciphertext,
                                      createdAt: sealed.createdAt)
        precondition(DropEnvelope.open(moved, code: dropCode) == nil, "FAIL: the envelope id must be authenticated")

        let wrongKind = EncryptedEnvelope(v: sealed.v, envelopeID: sealed.envelopeID, kind: "text",
                                          ephemeralPub: sealed.ephemeralPub, ciphertext: sealed.ciphertext,
                                          createdAt: sealed.createdAt)
        precondition(DropEnvelope.open(wrongKind, code: dropCode) == nil, "FAIL: only a drop is opened as a drop")

        var flipped = Data(base64Encoded: sealed.ciphertext)!
        flipped[flipped.count - 1] ^= 0x01
        let tampered = EncryptedEnvelope(v: sealed.v, envelopeID: sealed.envelopeID, kind: sealed.kind,
                                         ephemeralPub: sealed.ephemeralPub,
                                         ciphertext: flipped.base64EncodedString(), createdAt: sealed.createdAt)
        precondition(DropEnvelope.open(tampered, code: dropCode) == nil, "FAIL: a flipped bit must fail the tag")

        precondition(DropEnvelope.seal("", code: dropCode, envelopeID: "env-3") == nil, "FAIL: an empty drop is refused")
        precondition(DropEnvelope.seal(String(repeating: "x", count: DropEnvelope.maxTextBytes + 1),
                                      code: dropCode, envelopeID: "env-4") == nil,
                     "FAIL: an oversized drop is refused")
        precondition(DropEnvelope.key(forCode: "nope") == nil, "FAIL: an invalid code yields no key")


        // ---------- ETAPP 16: temat, vagformen och nedrakningens takt ----------

        // Temat. Ljust ar standard vid forsta start, och standardvardet star pa ETT stalle.
        precondition(AppTheme.fallback == .light, "FAIL: ljust ska vara appens standardtema")
        precondition(Profile.fresh().appTheme == .light, "FAIL: en ny profil ska starta i ljust tema")
        precondition(AppTheme.allCases.count == 3, "FAIL: temavaljaren ska ha tre val")
        precondition(AppTheme.allCases.contains(.light) && AppTheme.allCases.contains(.dark)
                     && AppTheme.allCases.contains(.system), "FAIL: valen ar ljust, morkt och folj iOS")
        precondition(AppTheme.light.prefersDark == false, "FAIL: ljust ar inte morkt")
        precondition(AppTheme.dark.prefersDark == true, "FAIL: morkt ar morkt")
        precondition(AppTheme.system.prefersDark == nil, "FAIL: folj iOS avgors av systemet, inte av appen")
        precondition(AppTheme.webToken(dark: true) == "dark" && AppTheme.webToken(dark: false) == "light",
                     "FAIL: webbvyns tema-token ska vara dark eller light")

        // En profil som sparades fore Etapp 16 saknar tema-faltet. Den ska avkodas och falla till
        // ljust, inte kastas och ersattas av en ny profil som tappar alias och avatar.
        // JSON:en byggs ur en riktig profil som sedan far tema-faltet borttaget, i stallet for en
        // handskriven strang: en handskriven strang skulle testa min bild av formatet och inte formatet.
        let seedStore = InMemoryStealthStore()
        let seeded = ProfileStore(store: seedStore)
        seeded.setAlias("Gammal")
        seeded.setAvatar(.builtIn(3))
        seeded.setTheme(.dark)
        let seededData = seedStore.read(ProfileStore.account)!
        var fields = try! JSONSerialization.jsonObject(with: seededData) as! [String: Any]
        precondition(fields["theme"] != nil, "FAIL: temat ska finnas i den sparade profilen innan det tas bort")
        fields.removeValue(forKey: "theme")
        let legacyStore = InMemoryStealthStore()
        legacyStore.write(try! JSONSerialization.data(withJSONObject: fields), account: ProfileStore.account)
        let legacy = ProfileStore(store: legacyStore)
        precondition(legacy.profile.alias == "Gammal", "FAIL: en profil utan tema-falt ska avkodas, inte kastas")
        precondition(legacy.profile.avatar == .builtIn(3), "FAIL: avataren ska overleva en profil utan tema")
        precondition(legacy.profile.theme == nil, "FAIL: faltet ska verkligen saknas i provet")
        precondition(legacy.profile.appTheme == .light, "FAIL: en profil utan tema ska visa ljust")

        // Valet overlever en omstart.
        let themeStore = InMemoryStealthStore()
        let themed = ProfileStore(store: themeStore)
        precondition(themed.profile.appTheme == .light, "FAIL: forsta start ska vara ljus")
        themed.setTheme(.dark)
        precondition(ProfileStore(store: themeStore).profile.appTheme == .dark, "FAIL: temavalet ska sparas")
        themed.setTheme(.system)
        precondition(ProfileStore(store: themeStore).profile.appTheme == .system, "FAIL: folj iOS ska sparas")

        // Vagformens klocka: m:ss.t, med tiondelar.
        precondition(VoiceMemoWaveform.clock(0) == "0:00.0", "FAIL: klockan ska starta pa 0:00.0")
        precondition(VoiceMemoWaveform.clock(-3) == "0:00.0", "FAIL: negativ tid ska visas som noll")
        precondition(VoiceMemoWaveform.clock(0.4) == "0:00.4", "FAIL: tiondelar ska synas")
        precondition(VoiceMemoWaveform.clock(9.95) == "0:09.9", "FAIL: tiondelen ska huggas av, inte avrundas upp")
        precondition(VoiceMemoWaveform.clock(61.2) == "1:01.2", "FAIL: minuter och sekunder ska separeras")
        precondition(VoiceMemoWaveform.clock(600) == "10:00.0", "FAIL: tio minuter ska visas")

        // Tolv staplar i sekunden, och remsan ar bred nog for over trettio av dem.
        precondition(VoiceMemoWaveform.samplesPerSecond == 12, "FAIL: tolv niravlasningar per sekund")
        precondition(VoiceMemoWaveform.playbackBars == 30, "FAIL: pillen ska ha trettio staplar")
        precondition(VoiceMemoWaveform.stripWidth == 252 && VoiceMemoWaveform.stripHeight == 60,
                     "FAIL: remsan ska vara 252 x 60 punkter")
        precondition(VoiceMemoWaveform.barStep == 6.5, "FAIL: remsan ska rulla 6,5 punkter per stapel")
        precondition(VoiceMemoWaveform.visibleBars == Int(252.0 / 6.5),
                     "FAIL: antalet synliga staplar foljer av bredden och steget")

        // Ihopslagningen ger alltid exakt trettio staplar, ocksa fran ingenting och fran for fa.
        precondition(VoiceMemoWaveform.compress([]).count == 30, "FAIL: en tom tagning ger anda trettio staplar")
        precondition(VoiceMemoWaveform.compress([]).allSatisfy { $0 == 0 },
                     "FAIL: en tom tagning ska ge tysta staplar")
        precondition(VoiceMemoWaveform.compress([0.5, 0.5, 0.5]).count == 30,
                     "FAIL: en kort tagning strackts ut till trettio staplar")
        precondition(VoiceMemoWaveform.compress(Array(repeating: 0.25, count: 500)).count == 30,
                     "FAIL: en lang tagning pressas ned till trettio staplar")
        precondition(VoiceMemoWaveform.compress([0.1, 0.2], into: 0).isEmpty,
                     "FAIL: noll staplar ska ge en tom lista, inte en krasch")

        // Toppar ska overleva ihopslagningen: en stavelse mitt i en tagning far inte slatas bort.
        var spike = [Float](repeating: 0.05, count: 120)
        spike[60] = 0.95
        let squeezed = VoiceMemoWaveform.compress(spike)
        precondition(squeezed.max() == 0.95, "FAIL: den hogsta nivan ska overleva ihopslagningen")
        precondition(squeezed.filter { $0 > 0.5 }.count == 1, "FAIL: en topp ska landa i en enda stapel")

        // Nivan som stapelhojd: inom noll till ett, aven for skrap.
        precondition(VoiceMemoWaveform.normalized(0) == 0, "FAIL: tystnad ska ge ingen hojd")
        precondition(VoiceMemoWaveform.normalized(-1) == 0, "FAIL: en negativ niva ska klippas till noll")
        precondition(VoiceMemoWaveform.normalized(5) == 1, "FAIL: en overstyrd niva ska klippas till ett")
        precondition(VoiceMemoWaveform.normalized(0.04) > 0.1,
                     "FAIL: tyst tal ska anda synas, annars blir remsan en rak linje")

        // Att dra i pillen: andelen klipps och stapeln hamnar alltid inom listan.
        precondition(VoiceMemoWaveform.scrubFraction(x: -40, width: 252) == 0, "FAIL: till vanster om pillen ar borjan")
        precondition(VoiceMemoWaveform.scrubFraction(x: 999, width: 252) == 1, "FAIL: till hoger om pillen ar slutet")
        precondition(abs(VoiceMemoWaveform.scrubFraction(x: 126, width: 252) - 0.5) < 0.0001,
                     "FAIL: mitten av pillen ar mitten av klippet")
        precondition(VoiceMemoWaveform.scrubFraction(x: 10, width: 0) == 0, "FAIL: en bredd pa noll far inte dela med noll")
        precondition(VoiceMemoWaveform.scrubBar(x: -40, width: 252, bars: 30) == 0, "FAIL: forsta stapeln")
        precondition(VoiceMemoWaveform.scrubBar(x: 999, width: 252, bars: 30) == 29,
                     "FAIL: sista stapeln, aldrig en utanfor listan")
        precondition(VoiceMemoWaveform.scrubBar(x: 252, width: 252, bars: 30) == 29,
                     "FAIL: exakt hogerkanten ar sista stapeln och inte en over")
        precondition(VoiceMemoWaveform.scrubBar(x: 10, width: 252, bars: 0) == 0, "FAIL: noll staplar ska inte krascha")
        precondition((0..<30).contains(VoiceMemoWaveform.scrubBar(x: 7, width: 252, bars: 30)),
                     "FAIL: varje stapelindex ska ligga i listan")

        // Nedrakningens takt. Siffran far ALDRIG visa 0 innan de fem sekunderna verkligen gatt:
        // takten ar kortare an en sekund, och en nolla en blinkning for tidigt skulle lova en
        // radering medan fingret fortfarande kan radda allt.
        precondition(BurnCountdown.beat == 0.99, "FAIL: takten ska vara 0,99 s")
        precondition(BurnCountdown.total == 5.0, "FAIL: fem sekunder star kvar som sakerhetsgrans")
        var stepped = 0.0
        while stepped < BurnCountdown.total {
            precondition(BurnCountdown.secondsLeft(elapsed: stepped) >= 1,
                         "FAIL: siffran visade 0 vid \(stepped) s, innan nagot raderats")
            precondition(!BurnCountdown.hasDetonated(elapsed: stepped),
                         "FAIL: overlagget detonerade vid \(stepped) s, fore tiden")
            precondition(BurnCountdown.outcome(forPressOf: stepped) != .totalBurn,
                         "FAIL: ett slappt finger vid \(stepped) s maste avbryta utan att radera")
            stepped += 1.0 / 60.0
        }
        precondition(BurnCountdown.secondsLeft(elapsed: BurnCountdown.total) == 0, "FAIL: 0 nar det brinner")
        precondition(BurnCountdown.hasDetonated(elapsed: BurnCountdown.total), "FAIL: detonationen sker vid fem sekunder")
        precondition(BurnCountdown.hasDetonated(elapsed: 9.0), "FAIL: ett langre tryck ar ocksa en detonation")
        precondition(!BurnCountdown.hasDetonated(elapsed: 4.999), "FAIL: en tusendel fore ar ingen detonation")

        // Fem siffror, fem pulser, aldrig fler.
        precondition(BurnCountdown.secondsLeft(elapsed: 0) == 5, "FAIL: raknaren borjar pa 5")
        // En tusendel in i takten, inte exakt pa granslinjen: pa granslinjen mater provet
        // avrundningen av 0,99 och inte vad raknaren visar.
        let into = 0.001
        precondition(BurnCountdown.secondsLeft(elapsed: BurnCountdown.beat + into) == 4, "FAIL: 4 efter en takt")
        precondition(BurnCountdown.secondsLeft(elapsed: BurnCountdown.beat * 2 + into) == 3, "FAIL: 3 efter tva takter")
        precondition(BurnCountdown.secondsLeft(elapsed: BurnCountdown.beat * 3 + into) == 2, "FAIL: 2 efter tre takter")
        precondition(BurnCountdown.secondsLeft(elapsed: BurnCountdown.beat * 4 + into) == 1, "FAIL: 1 efter fyra takter")
        precondition(BurnCountdown.pulses(elapsed: BurnCountdown.beat * 4 + into) == 4,
                     "FAIL: fyra pulser efter fyra takter")
        // Siffran gar bara nedat, aldrig uppat, nagonstans langs trycket.
        var previous = 5
        var walk = 0.0
        while walk <= BurnCountdown.total {
            let now = BurnCountdown.secondsLeft(elapsed: walk)
            precondition(now <= previous, "FAIL: raknaren gick uppat vid \(walk) s")
            previous = now
            walk += 1.0 / 60.0
        }
        precondition(previous == 1, "FAIL: sista siffran fore brannningen ska vara 1, aldrig 0")
        precondition(BurnCountdown.pulses(elapsed: BurnCountdown.total) == 5, "FAIL: femte pulsen vid noll")
        precondition(BurnCountdown.pulses(elapsed: 30.0) == 5, "FAIL: aldrig fler an fem pulser")

        // Chockvagen ar ett overlagg, ingen fordrojning av raderingen.
        precondition(BurnCountdown.shockwaveDuration > 0 && BurnCountdown.shockwaveDuration <= 1.5,
                     "FAIL: chockvagen ska vara kort")
        precondition(BurnCountdown.shockwaveScale > 1, "FAIL: chockvagen ska vaxa utat")

        // Utvecklingsluckan: nar den ar pa oppnar den utan gest, och den sager ifran nar den ar av.
        let devStore = InMemoryStealthStore()
        let devLock = StealthLock(store: devStore)
        precondition(devLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: provet behover ett last las")
        devLock.completeOnboarding()
        devLock.lock()
        precondition(devLock.isLocked, "FAIL: lasset ska vara stangt infor provet")
        let opened = devLock.devUnlock()
        precondition(opened == DevUnlock.enabled,
                     "FAIL: devUnlock ska oppna nar luckan ar pa och saga nej nar den ar av")
        precondition(devLock.isLocked != DevUnlock.enabled, "FAIL: luckans lage ska avgora om appen oppnas")
        precondition(!devLock.devUnlock(), "FAIL: en redan oppen app har inget att oppna")

        print("PASS: gesture grid and stretched secrets, lock that survives a relaunch, silent duress burn, "
            + "lock and unlock handler order, burn-after-reading policy and clock, "
            + "five-second hold with cancel window, profile defaults and wipe, drop code and sealed drops, "
            + "light theme as the first-start default and a legacy profile that still decodes, "
            + "voice memo clock, twelve samples a second, thirty merged bars and scrub bounds, "
            + "a BURN digit that never shows zero before the burn, and the dev unlock switch")
    }
}
