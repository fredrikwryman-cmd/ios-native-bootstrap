import Foundation
import CoreGraphics

/// ETAPP 16: the numbers behind the voice memo. Kept apart from the view so the sampling rate, the
/// clock and the compression can be checked in a command-line build, where there is no SwiftUI to
/// render and no microphone to record from.
enum VoiceMemoWaveform {
    /// Twelve bars a second. Slow enough that a bar is a syllable rather than a waveform sample, fast
    /// enough that the strip visibly moves while someone speaks.
    static let samplesPerSecond = 12
    /// How far the strip travels for each new bar.
    static let barStep: CGFloat = 6.5
    static let barWidth: CGFloat = 3
    static let stripWidth: CGFloat = 252
    static let stripHeight: CGFloat = 60
    /// What the whole take is squeezed down to once recording stops.
    static let playbackBars = 30
    /// How long the compression spring takes, and how far apart the bars leave.
    static let collapseStagger: TimeInterval = 0.004

    /// How many bars fit on the strip at once. Everything older has scrolled off the left edge, which
    /// is why the collapse has to gather the whole take and not only what is still visible.
    static var visibleBars: Int { Int(stripWidth / barStep) }

    /// m:ss.t — minutes, seconds, and one tenth. Tenths because a voice memo is measured in moments,
    /// and a timer that only counts whole seconds looks stopped while someone is still talking.
    static func clock(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let total = Int(clamped * 10)
        return String(format: "%d:%02d.%d", total / 600, (total / 10) % 60, total % 10)
    }

    /// An RMS level turned into a bar height between 0 and 1. The square root opens up the quiet end,
    /// where speech actually lives; a linear mapping leaves every normal voice as a flat line.
    static func normalized(_ rms: Float) -> CGFloat {
        let clamped = CGFloat(max(0, min(1, rms)))
        return min(1, sqrt(clamped) * 1.6)
    }

    /// Squeezes a whole take into exactly `count` bars. Each output bar is the loudest part of its
    /// slice rather than the average: an average flattens a take into a smooth hill, and the shape of a
    /// recording is in its peaks.
    static func compress(_ levels: [Float], into count: Int = playbackBars) -> [Float] {
        guard count > 0 else { return [] }
        guard !levels.isEmpty else { return Array(repeating: 0, count: count) }
        var out: [Float] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let from = levels.count * i / count
            let to = max(from + 1, levels.count * (i + 1) / count)
            out.append(levels[from..<min(to, levels.count)].max() ?? 0)
        }
        return out
    }

    /// Where a finger at `x` lands in the clip, as a fraction from 0 to 1.
    static func scrubFraction(x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(max(0, min(1, x / width)))
    }

    /// Which bar that fraction falls on. Used to decide when a scrub has crossed into a new bar and
    /// therefore owes the finger one tick of feedback.
    static func scrubBar(x: CGFloat, width: CGFloat, bars: Int) -> Int {
        guard bars > 0 else { return 0 }
        let index = Int(scrubFraction(x: x, width: width) * Double(bars))
        return max(0, min(bars - 1, index))
    }
}
