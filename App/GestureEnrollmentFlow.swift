import Foundation

/// ETAPP 18: the two-step recording of a pattern, as a plain value.
///
/// Both places that record a gesture — onboarding and the security centre — ran the same two steps with
/// their own copies of the same two state variables, and both inherited the same bug: the pad was told
/// the first draw was accepted and then nothing told it to let go. The flow is pulled out here so the
/// steps are one thing, testable without a screen, and so the pad can be cleared between them on
/// purpose rather than by luck.
///
/// What fixes the lock is that the pad lets go of itself: an accepted pattern holds its green
/// confirmation for `GesturePadPhysics.acceptedHoldDuration` and then clears, where before it froze and
/// stayed frozen.
///
/// `padGeneration` is the second mechanism, and it is deliberately narrow. Handing it to the pad as its
/// SwiftUI identity makes the surface rebuild from nothing: no claimed points, no bends, no verdict,
/// nothing frozen. That is exactly right when the user presses "Börja om", because no animation is
/// running and the square should empty at once. It is exactly wrong after a finished draw: the rebuild
/// happens before the pad's own green or red answer has played, and the user sees the square blink
/// empty instead of seeing what their drawing did. So the step transitions do not touch it, and the
/// pad's own verdict animation does the clearing there.
struct GestureEnrollmentFlow: Equatable {
    /// Where the recording stands.
    enum Stage: Equatable {
        /// Changing a gesture starts by proving the current one.
        case verifyCurrent
        /// Step 1: draw the pattern.
        case first
        /// Step 2: draw the same pattern again.
        case confirm
    }

    /// What a finished draw did, so the screen can say it in its own words.
    enum Outcome: Equatable {
        /// Below the minimum number of points. Nothing moved.
        case tooShort
        /// Not the gesture on file. Still proving.
        case wrongCurrent
        /// The current gesture was proven; step 1 is open.
        case provenCurrent
        /// Step 1 taken; step 2 is open. The pad plays its green confirmation and then clears itself.
        case advanced
        /// ETAPP 18b: the two draws were not the same. The flow STAYS in step 2 and keeps the first draw,
        /// so the next thing the user does is another attempt at the confirmation rather than a rerun of
        /// a pattern they already drew correctly. Getting the second draw wrong is a slip of the finger,
        /// not a reason to throw away the first one.
        case mismatch
        /// Both draws matched. This is the gesture to store.
        case confirmed(UnlockGesture)
    }

    private(set) var stage: Stage
    private(set) var firstDraw: UnlockGesture?
    /// Bumped whenever the drawing surface must start empty. The screens use it as the pad's `id`.
    private(set) var padGeneration = 0

    /// - Parameter requiresCurrent: whether there is a gesture on file worth proving. False during
    ///   onboarding, and false in the security centre when nothing valid is enrolled, because demanding
    ///   a gesture nobody can give would be a lock without a key.
    init(requiresCurrent: Bool) {
        stage = requiresCurrent ? .verifyCurrent : .first
    }

    /// The heading above the pad. One sentence that says which of the two draws is being asked for,
    /// because "draw it again" on an empty square is the single most confusing thing this flow can say.
    var title: String {
        switch stage {
        case .verifyCurrent: return "Rita din nuvarande upplåsningsgest"
        case .first: return "Rita ditt mönster"
        case .confirm: return "Rita samma mönster en gång till för att bekräfta"
        }
    }

    /// Whether to offer a way back to step 1. Only in step 2: in step 1 there is nothing to start over
    /// from, and during the proof the way out is to close the sheet.
    var canRestart: Bool { stage == .confirm }

    /// ETAPP 18b: whether a finished draw is about to be refused. The pad asks this before `record` is
    /// called, so a wrong confirmation can be answered in red — the shake and the segment-by-segment
    /// rollback — instead of in green. Judge and record read the same predicate on purpose: two separate
    /// rules would eventually disagree, and the one the user sees is the colour.
    func refuses(_ drawn: UnlockGesture?,
                 currentMatches: (UnlockGesture) -> Bool = { _ in false }) -> Bool {
        guard let drawn else { return true }
        switch stage {
        case .verifyCurrent: return !currentMatches(drawn)
        case .first: return false
        case .confirm: return firstDraw != drawn
        }
    }

    /// Takes a finished draw. `currentMatches` answers whether a drawing is the gesture on file, and is
    /// only ever asked during the proof.
    mutating func record(_ drawn: UnlockGesture?,
                         currentMatches: (UnlockGesture) -> Bool = { _ in false }) -> Outcome {
        guard let drawn else { return .tooShort }
        switch stage {
        case .verifyCurrent:
            guard currentMatches(drawn) else { return .wrongCurrent }
            stage = .first
            return .provenCurrent
        case .first:
            firstDraw = drawn
            stage = .confirm
            return .advanced
        case .confirm:
            guard firstDraw == drawn else {
                // Kvar i steg 2, med det forsta draget orort. Ritytan tomms inte harifran heller: paden
                // spelar sin roda vagran och rullar upp linjen sjalv, och ett generationsbyte har hade
                // byggt om paden mitt i den animationen och slackt den.
                return .mismatch
            }
            firstDraw = nil
            stage = .first
            return .confirmed(drawn)
        }
    }

    /// Back to step 1 with an empty square, now. Nothing is animating when the user presses the button,
    /// so there is nothing for the rebuild to cut short.
    mutating func restart() {
        firstDraw = nil
        stage = .first
        clearPad()
    }

    private mutating func clearPad() { padGeneration &+= 1 }
}
