import Foundation
import CoreGraphics

@main
struct StealthLockTests {
    /// ETAPP 17: a 3 x 3 grid has only three cells in a row, and the minimum is four, so the two test
    /// gestures turn a corner. Across the top row and down the right side: 0, 1, 2, 5, 8.
    static func topRow() -> UnlockGesture {
        let across: [CGPoint] = (0..<30).map { CGPoint(x: Double($0) / 30.0, y: 0.1) }
        let down: [CGPoint] = (0..<30).map { CGPoint(x: 0.95, y: Double($0) / 30.0) }
        return UnlockGesture(points: across + down)!
    }

    /// Down the left column and across the bottom: 0, 3, 6, 7, 8.
    static func leftColumn() -> UnlockGesture {
        let down: [CGPoint] = (0..<30).map { CGPoint(x: 0.1, y: Double($0) / 30.0) }
        let across: [CGPoint] = (0..<30).map { CGPoint(x: Double($0) / 30.0, y: 0.95) }
        return UnlockGesture(points: down + across)!
    }

    @MainActor static func main() throws {
        // ---------- the gesture itself ----------

        precondition(topRow().cells == [0, 1, 2, 5, 8],
                     "FAIL: the top row and right side must map to 0,1,2,5,8, got \(topRow().cells)")
        precondition(leftColumn().cells == [0, 3, 6, 7, 8],
                     "FAIL: the left column and bottom must map to 0,3,6,7,8, got \(leftColumn().cells)")

        // A finger that lingers in one cell must not multiply it: speed cannot change the secret.
        let lingering = UnlockGesture(points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.12, y: 0.11),
                                               CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.52, y: 0.12),
                                               CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.92, y: 0.12),
                                               CGPoint(x: 0.9, y: 0.5), CGPoint(x: 0.92, y: 0.52)])
        precondition(lingering?.cells == [0, 1, 2, 5], "FAIL: repeats within one cell must collapse")

        precondition(UnlockGesture(points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.4, y: 0.1)]) == nil,
                     "FAIL: a two-cell path is below the minimum and must be refused")
        precondition(UnlockGesture(cells: [0, 1, 2]) == nil, "FAIL: three cells is below the minimum")
        precondition(UnlockGesture(cells: [0, 1, 2, 9]) == nil, "FAIL: a cell outside the grid must be refused")

        // A finger that slides off the edge is clamped back onto the pad, not thrown away.
        let offEdge = UnlockGesture(points: [CGPoint(x: -0.4, y: 0.1), CGPoint(x: 0.5, y: 0.1),
                                             CGPoint(x: 1.9, y: 0.1), CGPoint(x: 1.9, y: 0.5),
                                             CGPoint(x: 1.9, y: 1.9)])
        precondition(offEdge?.cells == [0, 1, 2, 5, 8], "FAIL: points outside the unit square must clamp")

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
        let wrong = UnlockGesture(cells: [8, 5, 2, 1, 0])!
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

        let newUnlock = UnlockGesture(cells: [6, 7, 8, 5])!
        precondition(!afterRelaunch.replaceUnlockGesture(leftColumn()),
                     "FAIL: the new unlock gesture must not be allowed to equal the duress gesture")
        precondition(afterRelaunch.replaceUnlockGesture(newUnlock), "FAIL: replacing the unlock gesture must succeed")
        precondition(afterRelaunch.verifiesUnlockGesture(newUnlock), "FAIL: the new gesture must verify")
        precondition(!afterRelaunch.verifiesUnlockGesture(topRow()), "FAIL: the old gesture must stop working")
        precondition(!afterRelaunch.replaceDuressGesture(newUnlock),
                     "FAIL: the duress gesture must not be allowed to equal the unlock gesture")
        let newDuress = UnlockGesture(cells: [8, 5, 2, 1])!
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
        precondition(cycleLock.attempt(UnlockGesture(cells: [1, 2, 5, 4])!) == .rejected, "FAIL: wrong gesture")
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


        // ---------- ETAPP 17: rutnatet, linsen och ritytans fysik ----------

        // Rutnatet ar 3 x 3. Nio punkter, och minimilangden star kvar.
        precondition(UnlockGesture.grid == 3, "FAIL: rutnatet ska vara 3 x 3")
        precondition(UnlockGesture.cellCount == 9, "FAIL: nio punkter")
        precondition(UnlockGesture.minimumCells == 4, "FAIL: minst fyra punkter star kvar som krav")
        // En bana genom cell 9 fanns pa det gamla rutnatet och far inte finnas pa det nya.
        precondition(UnlockGesture(cells: [0, 1, 2, 9]) == nil, "FAIL: cell 9 finns inte pa ett 3 x 3-rutnat")
        precondition(UnlockGesture(cells: [0, 1, 2, 5]) != nil, "FAIL: en bana inom rutnatet ska tas emot")
        precondition(UnlockGesture(cells: [0, 1, 2]) == nil, "FAIL: tre punkter ar for kort")

        // Punkterna ligger dar fingret faktiskt drar: raden i mitten gar rakt genom mitten.
        let topLeftCell = UnlockGesture(points: [CGPoint(x: 0.05, y: 0.05)])
        precondition(topLeftCell == nil, "FAIL: en enda punkt ar ingen bana")
        // En rad eller en diagonal ar bara tre rutor pa ett 3 x 3-rutnat, och minimilangden ar fyra.
        // Banorna vander darfor ned i sista rutan, sa att mappningen gar att mata utan att provet
        // hamnar under gransen.
        // Banorna byggs rad for rad. Satta ihop till ett enda uttryck gav kompilatorn ett typproblem
        // den inte loste pa rimlig tid, och ett prov ska vara latt att lasa for bade manniska och
        // kompilator.
        var middlePath: [CGPoint] = []
        for step in 0..<30 { middlePath.append(CGPoint(x: Double(step) / 30.0, y: 0.5)) }
        for step in 15..<30 { middlePath.append(CGPoint(x: 0.95, y: Double(step) / 30.0)) }
        let middleRow = UnlockGesture(points: middlePath)
        let middleCells: [Int] = middleRow?.cells ?? []
        precondition(middleCells == [3, 4, 5, 8],
                     "FAIL: mittenraden ska vara 3, 4, 5 och sedan 8")

        var diagonalPath: [CGPoint] = []
        for step in 0..<30 { diagonalPath.append(CGPoint(x: Double(step) / 30.0, y: Double(step) / 30.0)) }
        for step in 15..<30 { diagonalPath.append(CGPoint(x: Double(29 - step + 15) / 30.0, y: 0.95)) }
        let diagonal = UnlockGesture(points: diagonalPath)
        let diagonalCells: [Int] = diagonal?.cells ?? []
        precondition(diagonalCells == [0, 4, 8, 7],
                     "FAIL: diagonalen ska vara 0, 4, 8 och sedan 7")

        // En gest som ritades pa det gamla rutnatet gar inte att rita om pa det nya. Den far INTE lamna
        // appen last, for da finns ett las utan nyckel.
        let staleStore = InMemoryStealthStore()
        let staleLock = StealthLock(store: staleStore)
        precondition(staleLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: provet behover en gest pa filen")
        staleLock.completeOnboarding()
        staleLock.lock()
        var stored = try! JSONSerialization.jsonObject(
            with: staleStore.read(StealthLock.Account.enrollment)!) as! [String: Any]
        precondition(stored["gridSize"] as? Int == 3, "FAIL: en ny gest ska minnas vilket rutnat den ritades pa")
        stored["gridSize"] = 4
        staleStore.write(try! JSONSerialization.data(withJSONObject: stored),
                         account: StealthLock.Account.enrollment)
        let afterUpgrade = StealthLock(store: staleStore)
        precondition(!afterUpgrade.isLocked, "FAIL: en app far aldrig starta last bakom en gest som inte gar att rita")
        precondition(!afterUpgrade.isEnrolled, "FAIL: en gest fran ett annat rutnat raknas inte som inspelad")
        precondition(afterUpgrade.needsGestureReenrollment, "FAIL: appen ska saga att gesten maste ritas om")
        precondition(!afterUpgrade.verifiesUnlockGesture(topRow()),
                     "FAIL: den gamla gesten far inte kunna verifieras mot det nya rutnatet")
        precondition(afterUpgrade.attempt(topRow()) == .opened,
                     "FAIL: utan giltig gest ska appen vara oppen, inte omojlig att oppna")
        // Och nar en ny gest ritats ar varningen borta.
        precondition(afterUpgrade.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: en ny gest ska kunna spelas in")
        precondition(!afterUpgrade.needsGestureReenrollment, "FAIL: varningen ska slockna nar gesten ritats om")
        precondition(afterUpgrade.verifiesUnlockGesture(topRow()), "FAIL: den nya gesten ska verifieras")

        // Ritytans fysik. Punkternas lagen och vad fingret snappar till.
        let pad = CGSize(width: 240, height: 240)
        precondition(GesturePadPhysics.unitPoint(forCell: 0) == CGPoint(x: 1.0 / 6, y: 1.0 / 6),
                     "FAIL: forsta punkten ska ligga i mitten av sin ruta")
        precondition(GesturePadPhysics.unitPoint(forCell: 4) == CGPoint(x: 0.5, y: 0.5),
                     "FAIL: mittpunkten ska ligga i mitten")
        precondition(GesturePadPhysics.unitPoint(forCell: 8) == CGPoint(x: 5.0 / 6, y: 5.0 / 6),
                     "FAIL: sista punkten ska ligga i mitten av sin ruta")
        let centreOfPad = GesturePadPhysics.position(forCell: 4, in: pad)
        precondition(centreOfPad == CGPoint(x: 120, y: 120), "FAIL: mittpunkten ska ligga mitt pa plattan")
        precondition(GesturePadPhysics.snapTarget(for: centreOfPad, in: pad, used: []) == 4,
                     "FAIL: ett finger pa punkten ska snappa till den")
        precondition(GesturePadPhysics.snapTarget(for: centreOfPad, in: pad, used: [4]) == nil,
                     "FAIL: en redan anvand punkt ska inte tas igen")
        // Precis inom och precis utanfor radien.
        let justInside = CGPoint(x: 120 + GesturePadPhysics.snapRadius - 1, y: 120)
        let justOutside = CGPoint(x: 120 + GesturePadPhysics.snapRadius + 1, y: 120)
        precondition(GesturePadPhysics.snapTarget(for: justInside, in: pad, used: []) == 4,
                     "FAIL: innanfor radien ska punkten knappa fast")
        precondition(GesturePadPhysics.snapTarget(for: justOutside, in: pad, used: []) != 4,
                     "FAIL: utanfor radien ska mittpunkten inte ta fingret")
        precondition(GesturePadPhysics.snapRadius == 26, "FAIL: radien ska vara 26 punkter")
        // Nar tva punkter ligger inom radien vinner den narmaste, sa att ett drag aldrig hoppar fel.
        let betweenTwo = CGPoint(x: 60, y: 42)
        if let claimedCell = GesturePadPhysics.snapTarget(for: betweenTwo, in: pad, used: []) {
            let here = GesturePadPhysics.position(forCell: claimedCell, in: pad)
            let near = hypot(betweenTwo.x - here.x, betweenTwo.y - here.y)
            for other in 0..<9 where other != claimedCell {
                let at = GesturePadPhysics.position(forCell: other, in: pad)
                let far = hypot(betweenTwo.x - at.x, betweenTwo.y - at.y)
                precondition(far >= near - 0.0001, "FAIL: en langre bort liggande punkt tog fingret")
            }
        }

        // Traden smalnar av ju langre den dras, och aldrig at fel hall.
        precondition(GesturePadPhysics.threadWidth(atFraction: 0, dragged: 0) == GesturePadPhysics.threadBaseWidth,
                     "FAIL: traden ska vara full bredd dar den lamnar punkten")
        let shortPull = GesturePadPhysics.threadWidth(atFraction: 1, dragged: 10)
        let longPull = GesturePadPhysics.threadWidth(atFraction: 1, dragged: 400)
        precondition(longPull < shortPull, "FAIL: ett langre drag ska ge en tunnare spets")
        precondition(longPull >= GesturePadPhysics.threadTipWidth - 0.0001,
                     "FAIL: spetsen ska aldrig bli tunnare an sitt minimum")
        precondition(GesturePadPhysics.threadWidth(atFraction: 2, dragged: 400)
                     == GesturePadPhysics.threadWidth(atFraction: 1, dragged: 400),
                     "FAIL: en andel over ett ska klippas")

        // Upprullningen: sista segmentet forst, 50 ms isar, och hela svaret far plats.
        precondition(GesturePadPhysics.rollbackStagger == 0.05, "FAIL: 50 ms mellan segmenten")
        precondition(GesturePadPhysics.rollbackDelay(forSegment: 3, of: 4) == 0,
                     "FAIL: det sista segmentet ska rullas in forst")
        precondition(abs(GesturePadPhysics.rollbackDelay(forSegment: 0, of: 4) - 0.15) < 0.0001,
                     "FAIL: det forsta segmentet ska rullas in sist")
        precondition(GesturePadPhysics.rollbackDelay(forSegment: 0, of: 0) == 0,
                     "FAIL: noll segment ska inte rakna")
        precondition(GesturePadPhysics.rollbackTotal(segments: 4) > GesturePadPhysics.shakeDuration,
                     "FAIL: upprullningen ska ligga efter skakningen, inte ovanpa den")
        precondition(GesturePadPhysics.shakeDistance == 10 && GesturePadPhysics.shakeDuration == 0.40,
                     "FAIL: skakningen ska vara 10 punkter pa 400 ms")

        // Acceptansen: punkterna poppar i ritordning, 60 ms isar, och ljusvagen tar 0,7 s.
        precondition(GesturePadPhysics.popDelay(forPoint: 0) == 0, "FAIL: forsta punkten poppar direkt")
        precondition(abs(GesturePadPhysics.popDelay(forPoint: 4) - 0.24) < 0.0001,
                     "FAIL: 60 ms mellan punkterna")
        precondition(GesturePadPhysics.lightWaveProgress(elapsed: 0) == 0, "FAIL: ljusvagen borjar vid noll")
        precondition(abs(GesturePadPhysics.lightWaveProgress(elapsed: 0.35) - 0.5) < 0.0001,
                     "FAIL: halva vagen efter halva tiden")
        precondition(GesturePadPhysics.lightWaveProgress(elapsed: 5) == 1, "FAIL: ljusvagen slutar vid ett")
        precondition(GesturePadPhysics.twangAmplitude == 7, "FAIL: utslaget ska vara 7 punkter")
        precondition(GesturePadPhysics.twangDamping < 0.3,
                     "FAIL: fjadern ska vara underdampad, annars ringer segmentet inte ut")
        precondition(GesturePadPhysics.dotSwell == 1.30, "FAIL: punkten ska svalla till 130 %")
        precondition(GesturePadPhysics.ringFrom == 0.50 && GesturePadPhysics.ringTo == 1.70,
                     "FAIL: ringen ska ga fran 50 % till 170 %")
        precondition(GesturePadPhysics.ringDuration == 0.45, "FAIL: ringen ska ta 450 ms")

        // ---------- ETAPP 17: kameralinsen over avatarkarusellen ----------

        precondition(AvatarLens.side == 72 && AvatarLens.spacing == 18,
                     "FAIL: rutorna ska vara 72 punkter med 18 punkters mellanrum")
        precondition(AvatarLens.stride == 90, "FAIL: steget ar rutan plus mellanrummet")
        precondition(AvatarLens.sigma == 68, "FAIL: linsen ska vara 68 punkter bred")

        // Mitten: 170 %, full skarpa, full mattnad.
        precondition(abs(AvatarLens.scale(distance: 0) - 1.70) < 0.0001, "FAIL: mittrutan ska vara 170 %")
        precondition(AvatarLens.blur(distance: 0) < 0.0001, "FAIL: mittrutan ska vara helt skarp")
        precondition(abs(AvatarLens.opacity(distance: 0) - 1) < 0.0001, "FAIL: mittrutan ska vara helt synlig")
        precondition(abs(AvatarLens.saturation(distance: 0) - 1) < 0.0001, "FAIL: mittrutan ska ha full mattnad")

        // Ett steg bort: naturlig storlek, 40-50 % dimning, 2,5-3,0 punkters oskarpa.
        let oneStep = AvatarLens.stride
        let neighbourScale = AvatarLens.scale(distance: oneStep)
        precondition(abs(neighbourScale - 1.0) < 0.05,
                     "FAIL: grannrutan ska vara tillbaka pa naturlig storlek, var \(neighbourScale)")
        let dimming = 1 - AvatarLens.opacity(distance: oneStep)
        precondition(dimming >= 0.40 && dimming <= 0.50,
                     "FAIL: grannrutan ska dimmas 40-50 %, var \(dimming)")
        let neighbourBlur = AvatarLens.blur(distance: oneStep)
        precondition(neighbourBlur >= 2.5 && neighbourBlur <= 3.0,
                     "FAIL: grannrutan ska ha 2,5-3,0 punkters oskarpa, var \(neighbourBlur)")

        // Yttre rutor vilar pa 86 %.
        precondition(abs(AvatarLens.scale(distance: oneStep * 3) - AvatarLens.restScale) < 0.001,
                     "FAIL: yttre rutor ska vila pa 86 %")
        precondition(AvatarLens.restScale == 0.86, "FAIL: vilolaget ar 86 %")
        precondition(AvatarLens.peakScale == 1.70, "FAIL: toppen ar 170 %")

        // Vikten ligger alltid mellan noll och ett, och faller monotont fran mitten.
        var lastFocus = 1.0
        var at: CGFloat = 0
        while at <= oneStep * 6 {
            let f = AvatarLens.focus(distance: at)
            precondition(f >= 0 && f <= 1, "FAIL: vikten gick utanfor noll till ett vid \(at)")
            precondition(f <= lastFocus + 0.0001, "FAIL: vikten steg igen vid \(at)")
            lastFocus = f
            precondition(AvatarLens.scale(distance: at) <= AvatarLens.peakScale + 0.0001,
                         "FAIL: skalan gick over toppen vid \(at)")
            precondition(AvatarLens.scale(distance: at) >= AvatarLens.restScale - 0.0001,
                         "FAIL: skalan gick under vilolaget vid \(at)")
            at += 5
        }
        // Linsen ar symmetrisk: vanster och hoger om mitten ser likadana ut.
        precondition(abs(AvatarLens.scale(distance: -oneStep) - AvatarLens.scale(distance: oneStep)) < 0.0001,
                     "FAIL: linsen ska vara symmetrisk")

        // erf-integralen: grannarna flyttas utat, at ratt hall, och tillrackligt langt for att inte
        // overlappa den forstorade mittrutan.
        precondition(AvatarLens.offset(distance: 0) == 0, "FAIL: mittrutan flyttas inte")
        precondition(AvatarLens.offset(distance: oneStep) > 0, "FAIL: grannen till hoger flyttas at hoger")
        precondition(AvatarLens.offset(distance: -oneStep) < 0, "FAIL: grannen till vanster flyttas at vanster")
        precondition(abs(AvatarLens.offset(distance: -oneStep) + AvatarLens.offset(distance: oneStep)) < 0.0001,
                     "FAIL: forskjutningen ska vara spegelvand")
        let grownHalf = AvatarLens.side * AvatarLens.peakScale / 2
        let neighbourHalf = AvatarLens.side * neighbourScale / 2
        let pushed = oneStep + AvatarLens.offset(distance: oneStep)
        precondition(pushed - neighbourHalf >= grownHalf,
                     "FAIL: grannrutan overlappar den forstorade mittrutan: \(pushed - neighbourHalf) mot \(grownHalf)")

        // Och ingen av de narmaste rutorna ror nagon annan, oavsett var linsen star.
        for focusedSlot in 0..<6 {
            for slot in 0..<5 {
                let clearance = AvatarLens.gap(betweenSlot: slot, and: slot + 1, focusedSlot: focusedSlot)
                precondition(clearance >= -0.0001,
                             "FAIL: ruta \(slot) och \(slot + 1) overlappar nar \(focusedSlot) ar i fokus: \(clearance)")
            }
        }

        // Vilket steg karusellen landat pa, ocksa utanfor listan.
        precondition(AvatarLens.focusedSlot(scrollOffset: 0, count: 5) == 0, "FAIL: noll ar forsta rutan")
        precondition(AvatarLens.focusedSlot(scrollOffset: oneStep * 2, count: 5) == 2, "FAIL: tva steg in")
        precondition(AvatarLens.focusedSlot(scrollOffset: oneStep * 2 + 10, count: 5) == 2,
                     "FAIL: narmaste steg vinner")
        precondition(AvatarLens.focusedSlot(scrollOffset: oneStep * 99, count: 5) == 4,
                     "FAIL: bortom listan ar sista rutan")
        precondition(AvatarLens.focusedSlot(scrollOffset: -500, count: 5) == 0,
                     "FAIL: fore listan ar forsta rutan")
        precondition(AvatarLens.focusedSlot(scrollOffset: 0, count: 0) == 0, "FAIL: en tom lista ska inte krascha")

        // Samma form overallt: radien ar en andel av sidan och foljer med nar sidan andras.
        precondition(AvatarGeometry.cornerRatio == 0.30, "FAIL: radien ska vara 30 % av sidan")
        precondition(abs(AvatarGeometry.cornerRadius(forSide: 72) - 21.6) < 0.0001,
                     "FAIL: 72 punkter ger 21,6")
        precondition(AvatarGeometry.cornerRadius(forSide: 44) < AvatarGeometry.cornerRadius(forSide: 96),
                     "FAIL: en storre avatar ska ha en storre radie, annars ar det inte samma form")
        precondition(AvatarGeometry.cssRadiusPercent == 30,
                     "FAIL: chattsidans radie maste vara samma andel som appens")

        // Skrivsignalen ar en systemnotis bland de andra, och vokabularen ar fortfarande sluten.
        precondition(SystemNotice(rawValue: "typing") == .typing, "FAIL: skrivsignalen ska finnas")
        precondition(SystemNotice(rawValue: "whatever") == nil, "FAIL: vokabularen ska vara sluten")
        precondition(SystemNotice.allCases.count == 2, "FAIL: tva notiser: skarmdump och skriver")


        // =============== ETAPP 18: tvastegsinspelningen slapper ritytan ===============

        // Det har ar buggen i ett prov. Steg 1 tog emot ett monster, den grona vagen spelades, och sedan
        // tog ritytan inte emot en enda beroring till: `frozen` sattes och ingenting nollstallde den.
        // Flodet bar nu ett generationsnummer som andras varje gang ytan maste vara tom, och skarmarna
        // ger det till ritytan som dess identitet. Andras det, byggs en ny pad: inga klamda punkter,
        // inget omdome, ingen frysning.
        var flow = GestureEnrollmentFlow(requiresCurrent: false)
        precondition(flow.stage == .first, "FAIL: utan en gest pa filen borjar inspelningen pa steg 1")
        precondition(flow.title == "Rita ditt mönster", "FAIL: steg 1 ska be om ett monster, fick \(flow.title)")
        precondition(!flow.canRestart, "FAIL: i steg 1 finns inget att borja om fran")
        let generationAtStart = flow.padGeneration

        // Ett for kort monster flyttar ingenting, och far darfor inte heller tomma rutan: den som ritade
        // tre punkter ska se sina tre punkter rullas bort, inte se dem bytas mot en tom ruta.
        precondition(flow.record(nil) == .tooShort, "FAIL: for kort bana ska sagas vara for kort")
        precondition(flow.stage == .first, "FAIL: for kort bana flyttar inte steget")
        precondition(flow.padGeneration == generationAtStart, "FAIL: for kort bana ska inte bygga om ritytan")

        // Steg 1 taget: steget flyttas, det forsta draget sparas, och ritytan byggs INTE om.
        //
        // ETAPP 18b: den sista raden ar en rattelse av Etapp 18. Dar kravde provet ett generationsbyte
        // har, och generationsbytet gav paden en ny identitet mitt i den grona bekraftelsen. SwiftUI
        // kastade da den pad som just hade accepterat gesten, och det anvandaren sag var en ruta som
        // blinkade tom i stallet for en bekraftelse. Ytan tomms i stallet av paden sjalv, efter
        // acceptedHoldDuration, vilket ar det som gor att steg 2 gar att rita.
        let pattern = topRow()
        precondition(flow.record(pattern) == .advanced, "FAIL: ett giltigt monster ska ta steg 1")
        precondition(flow.stage == .confirm, "FAIL: efter steg 1 ska steg 2 vara oppet")
        precondition(flow.padGeneration == generationAtStart,
                     "FAIL: steg 1 far inte bygga om paden: det slacker den grona bekraftelsen")
        precondition(flow.title == "Rita samma mönster en gång till för att bekräfta",
                     "FAIL: rubriken ska saga vad steg 2 ar, fick \(flow.title)")
        precondition(flow.canRestart, "FAIL: i steg 2 ska det ga att borja om")
        precondition(flow.firstDraw == pattern, "FAIL: det forsta draget ska ligga kvar att jamfora mot")
        precondition(!flow.refuses(topRow()), "FAIL: ratt bekraftelse ska besvaras i gront")

        // Och steg 2 tas emot. Det ar hela poangen med etappen: ett andra drag gar igenom.
        guard case .confirmed(let stored) = flow.record(topRow()) else {
            preconditionFailure("FAIL: ett andra likadant drag ska bekraftas, inte avvisas")
        }
        precondition(stored == pattern, "FAIL: den bekraftade gesten ska vara den som ritades")
        precondition(flow.firstDraw == nil, "FAIL: inget drag far ligga kvar efter en bekraftelse")
        precondition(flow.stage == .first, "FAIL: efter en bekraftelse star flodet redo for nasta inspelning")

        // ETAPP 18b: en felaktig bekraftelse besvaras i ROTT och lamnar anvandaren kvar i steg 2.
        //
        // Det har ar en andrad kravstallning, inte ett sankt prov. Etapp 18 tog flodet tillbaka till
        // steg 1 vid en krock och visade gront pa vagen dit. Att fa det andra draget fel ar ett
        // fingerfel, inte ett skal att kasta det forsta draget som redan var ratt, och ett gront svar pa
        // fel bana ar det enda svar som faktiskt vilseleder: den som ser gront tror att monstret sparats.
        var mismatching = GestureEnrollmentFlow(requiresCurrent: false)
        precondition(mismatching.record(topRow()) == .advanced, "FAIL: forsta draget tas emot")
        let beforeMismatch = mismatching.padGeneration
        // Domaren tillfragas fore record, sa att paden hinner spela rott i stallet for gront.
        precondition(mismatching.refuses(leftColumn()),
                     "FAIL: fel bekraftelse ska avvisas, sa att paden skakar och rullar upp linjen")
        precondition(mismatching.record(leftColumn()) == .mismatch, "FAIL: tva olika banor ska sagas vara olika")
        precondition(mismatching.stage == .confirm,
                     "FAIL: en krock ska lamna anvandaren kvar i steg 2 for ett nytt bekraftelseforsok")
        precondition(mismatching.firstDraw == topRow(),
                     "FAIL: det forsta draget ska overleva ett felaktigt bekraftelseforsok")
        precondition(mismatching.canRestart, "FAIL: Borja om ska finnas kvar efter en krock")
        precondition(mismatching.padGeneration == beforeMismatch,
                     "FAIL: en krock far inte bygga om paden: det slacker den roda upprullningen")
        // Och ett nytt forsok pa samma stalle gar igenom.
        guard case .confirmed(let afterRetry) = mismatching.record(topRow()) else {
            preconditionFailure("FAIL: ett korrekt forsok efter en krock ska bekraftas")
        }
        precondition(afterRetry == topRow(), "FAIL: det bekraftade monstret ska vara det ur steg 1")

        // Flera fel i rad far inte heller flytta flodet eller tappa det forsta draget.
        var stubborn = GestureEnrollmentFlow(requiresCurrent: false)
        _ = stubborn.record(topRow())
        for attempt in 0..<5 {
            precondition(stubborn.record(leftColumn()) == .mismatch, "FAIL: forsok \(attempt) ska sagas vara fel")
            precondition(stubborn.stage == .confirm, "FAIL: forsok \(attempt) ska lamna flodet i steg 2")
            precondition(stubborn.firstDraw == topRow(), "FAIL: forsok \(attempt) far inte tappa steg 1")
        }

        // Borja om: samma sak, pa anvandarens begaran.
        var restarting = GestureEnrollmentFlow(requiresCurrent: false)
        precondition(restarting.record(topRow()) == .advanced, "FAIL: forsta draget tas emot")
        let beforeRestart = restarting.padGeneration
        restarting.restart()
        precondition(restarting.stage == .first && restarting.firstDraw == nil,
                     "FAIL: Borja om ska lamna flodet pa steg 1 utan kvarvarande drag")
        precondition(restarting.padGeneration == beforeRestart + 1, "FAIL: Borja om ska tomma rutan")

        // Sakerhetscentret: byte av gest borjar med att bevisa den nuvarande, och fel gest flyttar
        // ingenting. Ratt gest oppnar steg 1 och tomms, sa det forsta nya draget inte ritas ovanpa
        // beviset.
        var changing = GestureEnrollmentFlow(requiresCurrent: true)
        precondition(changing.stage == .verifyCurrent, "FAIL: med en gest pa filen ska den bevisas forst")
        precondition(changing.title == "Rita din nuvarande upplåsningsgest", "FAIL: bevisets rubrik")
        precondition(!changing.canRestart, "FAIL: under beviset finns inget att borja om fran")
        let beforeProof = changing.padGeneration
        precondition(changing.refuses(leftColumn(), currentMatches: { $0 == topRow() }),
                     "FAIL: fel nuvarande gest ska ocksa besvaras i rott")
        precondition(changing.record(leftColumn(), currentMatches: { $0 == topRow() }) == .wrongCurrent,
                     "FAIL: fel gest ska sagas vara fel")
        precondition(changing.stage == .verifyCurrent, "FAIL: fel gest flyttar inte steget")
        precondition(changing.padGeneration == beforeProof, "FAIL: fel gest ska inte bygga om ritytan")
        precondition(!changing.refuses(topRow(), currentMatches: { $0 == topRow() }),
                     "FAIL: ratt nuvarande gest ska besvaras i gront")
        precondition(changing.record(topRow(), currentMatches: { $0 == topRow() }) == .provenCurrent,
                     "FAIL: ratt gest ska slappa fram inspelningen")
        precondition(changing.stage == .first, "FAIL: efter beviset ritas den nya gesten")
        precondition(changing.padGeneration == beforeProof,
                     "FAIL: beviset far inte bygga om paden: det slacker den grona bekraftelsen")

        // Hela vagen igenom i sakerhetscentret, med generationsnumret som bevis pa att varje steg fick en
        // tom ruta att rita pa.
        var full = GestureEnrollmentFlow(requiresCurrent: true)
        let generationThroughout = full.padGeneration
        precondition(full.record(topRow(), currentMatches: { $0 == topRow() }) == .provenCurrent,
                     "FAIL: beviset ska ga igenom")
        precondition(full.stage == .first, "FAIL: efter beviset ritas steg 1")
        precondition(full.record(leftColumn()) == .advanced, "FAIL: steg 1 ska tas emot")
        precondition(full.stage == .confirm, "FAIL: efter steg 1 kommer steg 2")
        guard case .confirmed = full.record(leftColumn()) else {
            preconditionFailure("FAIL: bevis, drag och bekraftelse ska ga hela vagen igenom")
        }
        precondition(full.padGeneration == generationThroughout,
                     "FAIL: inget av de tre stegen far bygga om paden, fick \(full.padGeneration)")

        // Borja om ar det enda som bygger om, och det ar ratt dar: ingen animation pagar nar knappen
        // trycks, och rutan ska tomms pa en gang.
        var pressing = GestureEnrollmentFlow(requiresCurrent: false)
        _ = pressing.record(topRow())
        let beforeButton = pressing.padGeneration
        pressing.restart()
        precondition(pressing.padGeneration == beforeButton + 1, "FAIL: Borja om ska tomma rutan direkt")
        precondition(pressing.stage == .first && pressing.firstDraw == nil,
                     "FAIL: Borja om ska lamna flodet pa steg 1")

        // En for kort bana avvisas i varje steg, sa att paden alltid skakar i stallet for att saga gront.
        for flowUnderTest in [GestureEnrollmentFlow(requiresCurrent: false),
                              GestureEnrollmentFlow(requiresCurrent: true)] {
            precondition(flowUnderTest.refuses(nil), "FAIL: en for kort bana ska alltid avvisas")
        }

        // =============== ETAPP 18b: BURN i chatt-headern ===============

        // Chattens header har INGEN egen tidtagning. Knappen i sidan rapporterar bara ner och upp, och
        // native mater pressen med samma BurnController som varje flikfalt. Det ar det som gor att
        // korttryck och langtryck beter sig likadant dar: det finns bara en implementation att bete sig
        // enligt. Troskelvardena mats har, och att sidan inte bar nagra egna mats i
        // tests/studio-bridge.test.mjs.
        precondition(BurnCountdown.shortPress == 0.3, "FAIL: korttrycket ar under 0,3 s")
        precondition(BurnCountdown.total == 5.0, "FAIL: langtrycket ar 5,0 s")
        precondition(BurnCountdown.outcome(forPressOf: 0.0) == .stealthLock, "FAIL: ett tryck laser appen")
        precondition(BurnCountdown.outcome(forPressOf: 0.299) == .stealthLock,
                     "FAIL: strax under 0,3 s ar fortfarande ett korttryck")
        precondition(BurnCountdown.outcome(forPressOf: 0.3) == .cancelled, "FAIL: 0,3 s ar forbi korttrycket")
        precondition(BurnCountdown.outcome(forPressOf: 4.999) == .cancelled,
                     "FAIL: att slappa fore 5,0 s ska inte radera nagot")
        precondition(BurnCountdown.outcome(forPressOf: 5.0) == .totalBurn, "FAIL: 5,0 s raderar")
        // Och ringen ar densamma: den visas under hallningen och star pa fullt vid noll.
        precondition(!BurnCountdown.showsRing(elapsed: 0), "FAIL: ingen ring pa ett korttryck")
        precondition(BurnCountdown.showsRing(elapsed: 1.0), "FAIL: ringen ska synas under hallningen")
        precondition(abs(BurnCountdown.ringProgress(elapsed: BurnCountdown.total) - 1.0) < 0.001,
                     "FAIL: ringen ska vara full vid noll")

        // ---------- ETAPP 19: Voice Memo-kortet ----------
        let arbitrarySamples = (0..<113).map { CGFloat($0 % 17) / 16 }
        let normalizedBars = VoiceMemoCaptureCardView.compressSamples(arbitrarySamples)
        precondition(normalizedBars.count == 30, "FAIL: godtycklig sampellangd ska komprimeras till 30 staplar")
        precondition(normalizedBars.allSatisfy { (0.12...1.0).contains($0) },
                     "FAIL: komprimerade staplar ska ligga mellan 0,12 och 1,0")
        precondition(VoiceMemoCaptureCardView.compressSamples([]) == Array(repeating: 0.12, count: 30),
                     "FAIL: tom sampling ska ge 30 minsta normaliserade staplar")


        // Bekraftelsen star kvar en halv sekund och slapper sedan. Blir den noll ser anvandaren aldrig att
        // draget togs emot; blir den lang tror anvandaren att rutan hangt sig, vilket var precis buggen.
        precondition(GesturePadPhysics.acceptedHoldDuration == 0.50,
                     "FAIL: bekraftelsen ska sta kvar en halv sekund")
        precondition(GesturePadPhysics.acceptedHoldDuration > GesturePadPhysics.popDelay(forPoint: 4),
                     "FAIL: alla punkter ska hinna poppa innan rutan tomms")

        precondition(PatternFlashTimeline.delay == 1.5, "FAIL: delay")
        precondition(PatternFlashTimeline.fadeDuration == 1.0, "FAIL: fade")
        precondition(PatternFlashTimeline.opacity(elapsed: 0.0) == 0.0, "FAIL: at 0s")
        precondition(PatternFlashTimeline.opacity(elapsed: 1.499) == 0.0, "FAIL: before 1.5s")
        precondition(PatternFlashTimeline.opacity(elapsed: 1.5) == 1.0, "FAIL: at 1.5s")
        precondition(abs(PatternFlashTimeline.opacity(elapsed: 2.0) - 0.125).isLess(than: 0.0001), "FAIL: at 2.0s")
        precondition(PatternFlashTimeline.opacity(elapsed: 2.5) == 0.0, "FAIL: at 2.5s")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        var fakeUptime: TimeInterval = 100.0
        let flashStore = InMemoryStealthStore()
        let flashLock = StealthLock(store: flashStore, uptimeProvider: { fakeUptime })
        precondition(flashLock.enroll(unlock: topRow(), duress: leftColumn()), "FAIL: enroll")
        flashLock.completeOnboarding()
        precondition(flashLock.lockSessionID == nil, "FAIL: unlocked no session")
        flashLock.lock()
        let s1 = flashLock.lockSessionID
        precondition(s1 != nil, "FAIL: lock creates session")
        precondition(flashLock.patternFlashOpacity(at: 101.5) == 1.0, "FAIL: flash at 1.5s")
        precondition(flashLock.patternFlashOpacity(at: 102.5) == 0.0, "FAIL: hidden at 2.5s")
        fakeUptime = 105.0
        flashLock.lock()
        precondition(flashLock.lockSessionID == s1, "FAIL: redundant lock same session")
        _ = flashLock.attempt(wrong)
        precondition(flashLock.lockSessionID == s1, "FAIL: wrong attempt keeps session")
        precondition(flashLock.attempt(topRow()) == .opened, "FAIL: unlock opens")
        precondition(flashLock.lockSessionID == nil, "FAIL: unlock clears session")
        fakeUptime = 200.0
        flashLock.lock()
        precondition(flashLock.lockSessionID != nil, "FAIL: second lock creates session")
        precondition(flashLock.lockSessionID != s1, "FAIL: second lock distinct session")
        let relaunchedFlash = StealthLock(store: flashStore, uptimeProvider: { 300.0 })
        precondition(relaunchedFlash.isLocked, "FAIL: relaunch locked")
        precondition(relaunchedFlash.patternFlashOpacity(at: 301.5) == 1.0, "FAIL: relaunch flashes")

        print("PASS: gesture grid and stretched secrets, lock that survives a relaunch, silent duress burn, "
            + "lock and unlock handler order, burn-after-reading policy and clock, "
            + "five-second hold with cancel window, profile defaults and wipe, drop code and sealed drops, "
            + "light theme as the first-start default and a legacy profile that still decodes, "
            + "voice memo clock, twelve samples a second, thirty merged bars and scrub bounds, "
            + "a BURN digit that never shows zero before the burn, the dev unlock switch, "
            + "a 3x3 grid that refuses the old cells and never leaves the app sealed behind a stale gesture, "
            + "snap radius, taper, rollback order and the success sequence, "
            + "and a camera lens whose erf offset keeps every tile clear of its neighbours, "
              + "and a two-step recording that answers a wrong confirmation in red and keeps the first draw, "
              + "and one burn press model behind both the chat header and every toolbar")
    }
}
