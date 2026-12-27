import Foundation
import CoreGraphics

/// ETAPP 17: the elastic pattern pad, as numbers. Free of SwiftUI so the snapping, the taper, the
/// rollback order and the success sequence can be checked without a finger and without a screen.
enum GesturePadPhysics {
    /// A 3 x 3 grid on a 72 pt pitch: nine points, all of them inside a thumb's reach, which is what
    /// makes a pattern drawable one-handed while holding the phone.
    static let gridStride: CGFloat = 72
    static let dotSide: CGFloat = 14
    /// How close the finger has to come before an unused point claims it.
    static let snapRadius: CGFloat = 26

    // The live thread
    /// How wide the thread is where it leaves the last point.
    static let threadBaseWidth: CGFloat = 5
    /// How wide it is at the fingertip. The taper is what makes the thread read as pulled rather than
    /// drawn.
    static let threadTipWidth: CGFloat = 1.4
    /// The drag length over which the thread thins all the way to its tip width.
    static let taperLength: CGFloat = 160

    // The twang
    /// How far sideways a finished segment swings when it snaps home.
    static let twangAmplitude: CGFloat = 7
    static let twangResponse: Double = 0.22
    /// Very underdamped on purpose: the segment should ring out like a plucked string, not settle.
    static let twangDamping: Double = 0.16

    // The point that was just claimed
    static let dotSwell: CGFloat = 1.30
    static let ringFrom: CGFloat = 0.50
    static let ringTo: CGFloat = 1.70
    static let ringDuration: TimeInterval = 0.45

    // Refusal
    static let shakeDistance: CGFloat = 10
    static let shakeDuration: TimeInterval = 0.40
    /// How long between two segments being rolled back in.
    static let rollbackStagger: TimeInterval = 0.05

    // Acceptance
    static let lightWaveDuration: TimeInterval = 0.70
    static let popStagger: TimeInterval = 0.06
    /// ETAPP 18: hur lange den grona bekraftelsen star kvar innan ritytan tomms och slapps fri igen.
    /// Inspelningen ar tva drag, och det andra kan inte ritas pa en yta som fortfarande visar det
    /// forsta. Den vita ljusvagen ar 0,70 s och hinner darfor inte hela vagen fram har: bekraftelsen ar
    /// ett kvitto, inte en forestallning, och en halv sekund ar vad direktivet ger den.
    static let acceptedHoldDuration: TimeInterval = 0.50

    /// Where a cell sits in the unit square. The centre of its own square, so a finger drawn straight
    /// through the middle row passes through the middle of each point.
    static func unitPoint(forCell cell: Int, grid: Int = UnlockGesture.grid) -> CGPoint {
        let columns = max(grid, 1)
        let column = cell % columns
        let row = cell / columns
        return CGPoint(x: (CGFloat(column) + 0.5) / CGFloat(columns),
                       y: (CGFloat(row) + 0.5) / CGFloat(columns))
    }

    /// Where a cell is drawn, in points, on a pad of the given size.
    static func position(forCell cell: Int, in size: CGSize, grid: Int = UnlockGesture.grid) -> CGPoint {
        let unit = unitPoint(forCell: cell, grid: grid)
        return CGPoint(x: unit.x * size.width, y: unit.y * size.height)
    }

    /// Which unused point the finger has reached, if any. The nearest one wins, so two points inside the
    /// radius at once cannot both claim the same moment.
    static func snapTarget(for finger: CGPoint, in size: CGSize, used: [Int],
                           radius: CGFloat = snapRadius,
                           grid: Int = UnlockGesture.grid) -> Int? {
        let cells = max(grid, 1) * max(grid, 1)
        var best: (cell: Int, distance: CGFloat)?
        for cell in 0..<cells where !used.contains(cell) {
            let at = position(forCell: cell, in: size, grid: grid)
            let distance = hypot(finger.x - at.x, finger.y - at.y)
            guard distance <= radius else { continue }
            if best == nil || distance < best!.distance { best = (cell, distance) }
        }
        return best?.cell
    }

    /// How wide the live thread is a given fraction of the way to the fingertip.
    static func threadWidth(atFraction fraction: CGFloat, dragged length: CGFloat) -> CGFloat {
        let pulled = min(max(length, 0) / taperLength, 1)
        let tip = threadBaseWidth + (threadTipWidth - threadBaseWidth) * pulled
        let t = min(max(fraction, 0), 1)
        return threadBaseWidth + (tip - threadBaseWidth) * t
    }

    /// When the segment at `index` is rolled back in, counted from the moment the pattern was refused.
    /// Rolled back from the end, so the line retreats the way it was drawn rather than vanishing.
    static func rollbackDelay(forSegment index: Int, of count: Int) -> TimeInterval {
        guard count > 0 else { return 0 }
        let fromEnd = count - 1 - min(max(index, 0), count - 1)
        return Double(fromEnd) * rollbackStagger
    }

    /// When the point at `index` pops, counted from the moment the pattern was accepted. In the order it
    /// was drawn, so the sequence reads back the shape the finger made.
    static func popDelay(forPoint index: Int) -> TimeInterval {
        Double(max(index, 0)) * popStagger
    }

    /// How far along the path the light wave has travelled, 0 to 1.
    static func lightWaveProgress(elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        return min(1, elapsed / lightWaveDuration)
    }

    /// The whole refusal, from the red line to the last segment gone.
    static func rollbackTotal(segments: Int) -> TimeInterval {
        shakeDuration + rollbackDelay(forSegment: 0, of: segments)
    }
}
