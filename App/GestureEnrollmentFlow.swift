import Foundation

/// ETAPP 18: the two-step recording of a pattern, as a plain value.
///
/// Both places that record a gesture — onboarding and the security centre — ran the same two steps with
/// their own copies of the same two state variables, and both inherited the same bug: the pad was told
/// the first draw was accepted and then nothing told it to let go. The flow is pulled out here so the
/// steps are one thing, testable without a screen, and so the pad can be cleared between them on
/// purpose rather than by luck.
///
/// `padGeneration` is the part that fixes the lock. It changes every time the surface must be empty for
/// the next draw, and the screens hand it to the pad as its identity, so SwiftUI builds a pad with no
/// claimed points, no bends, no verdict and nothing frozen. A pad that kept its state between the two
/// steps would still be showing the accepted pattern, and a frozen pad takes no touches at all.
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
        /// Step 1 taken. The pad is cleared and step 2 is open.
        case advanced
        /// The two draws were not the same. Back to step 1, pad cleared.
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

    /// Takes a finished draw. `currentMatches` answers whether a drawing is the gesture on file, and is
    /// only ever asked during the proof.
    mutating func record(_ drawn: UnlockGesture?,
                         currentMatches: (UnlockGesture) -> Bool = { _ in false }) -> Outcome {
        guard let drawn else { return .tooShort }
        switch stage {
        case .verifyCurrent:
            guard currentMatches(drawn) else { return .wrongCurrent }
            stage = .first
            clearPad()
            return .provenCurrent
        case .first:
            firstDraw = drawn
            stage = .confirm
            clearPad()
            return .advanced
        case .confirm:
            guard firstDraw == drawn else {
                restart()
                return .mismatch
            }
            firstDraw = nil
            stage = .first
            clearPad()
            return .confirmed(drawn)
        }
    }

    /// Back to step 1 with an empty square.
    mutating func restart() {
        firstDraw = nil
        stage = .first
        clearPad()
    }

    private mutating func clearPad() { padGeneration &+= 1 }
}
