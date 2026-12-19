import Foundation
import CoreGraphics

/// ETAPP 17: the camera lens over the avatar carousel, as numbers. Kept free of SwiftUI so the curve,
/// the spacing and the erf integral can be checked in a command-line build, where there is no scroll
/// view to measure and no screen to look at.
///
/// A Gaussian decides how much attention a tile gets from its distance to the focus brackets. That one
/// weight then drives everything the eye reads as focus: size, sharpness, colour and how far the tile's
/// neighbours have to step aside.
enum AvatarLens {
    /// One tile, and the gap to the next.
    static let side: CGFloat = 72
    static let spacing: CGFloat = 18
    /// How far the carousel travels between two tiles. The snapping stride.
    static var stride: CGFloat { side + spacing }

    /// The lens width. Wide enough that the tile beside the focused one is clearly touched by it, narrow
    /// enough that the third one out is not.
    static let sigma: CGFloat = 68
    /// The weight is squared before it is used. A plain Gaussian at this width would still hold the
    /// neighbour at 121 %, which reads as two focused tiles rather than one; squaring brings the
    /// neighbour back to its natural size and leaves the centre alone.
    static let sharpness: Double = 2

    static let peakScale: CGFloat = 1.70
    /// What a tile far from the lens rests at.
    static let restScale: CGFloat = 0.86
    static let maxBlur: CGFloat = 3.2
    /// The dimmest a tile gets. A tile one step out lands near 0,55, which is the 40-50 % dimming the
    /// design asks for; further out it settles here.
    static let minOpacity: CGFloat = 0.46
    static let minSaturation: CGFloat = 0.35

    /// The raw Gaussian: 1 under the brackets, falling away on both sides.
    static func weight(distance: CGFloat) -> Double {
        let d = Double(distance)
        let s = Double(sigma)
        return exp(-(d * d) / (2 * s * s))
    }

    /// The weight the lens actually uses. Always between 0 and 1.
    static func focus(distance: CGFloat) -> Double {
        let w = weight(distance: distance)
        guard w > 0 else { return 0 }
        return pow(w, sharpness)
    }

    /// 170 % under the brackets, natural size one step out, 86 % at rest.
    static func scale(distance: CGFloat) -> CGFloat {
        restScale + (peakScale - restScale) * CGFloat(focus(distance: distance))
    }

    /// Sharp under the brackets, 2,5-3 pt of blur one step out.
    static func blur(distance: CGFloat) -> CGFloat {
        maxBlur * (1 - CGFloat(focus(distance: distance)))
    }

    static func opacity(distance: CGFloat) -> CGFloat {
        minOpacity + (1 - minOpacity) * CGFloat(focus(distance: distance))
    }

    static func saturation(distance: CGFloat) -> CGFloat {
        minSaturation + (1 - minSaturation) * CGFloat(focus(distance: distance))
    }

    /// How far a tile has to step aside, so that the enlarged tile in the middle has room and the row
    /// bulges instead of overlapping.
    ///
    /// The row is treated as having a local stretch, `(scale(t) - 1) * side / stride` per point of
    /// length. Integrating that from the brackets out to the tile gives how much width has appeared
    /// between them, which is exactly how far the tile must move. The Gaussian part of that integral is
    /// an error function, which is why this is the erf the design asks for:
    ///
    ///     ∫₀^d exp(-t²/σ²) dt = (σ√π / 2) · erf(d / σ)
    ///
    /// The second part is the opposite: a tile resting at 86 % takes up less width than its slot, so far
    /// out the row draws back in slightly. That pull is capped at the slack a resting tile actually has,
    /// so no amount of distance can drag two tiles through each other.
    static func offset(distance: CGFloat) -> CGFloat {
        let direction: CGFloat = distance < 0 ? -1 : 1
        let x = abs(distance)
        guard x > 0 else { return 0 }
        let density = side / Self.stride
        let gaussian = CGFloat(erf(Double(x / sigma)))
        let bulge = density * (peakScale - restScale) * (sigma * CGFloat(Double.pi.squareRoot()) / 2) * gaussian
        let settle = density * (restScale - 1) * x
        let slack = (Self.stride - side * restScale) / 2
        return direction * max(bulge + settle, -slack)
    }

    /// Where a tile's own centre ends up: its slot plus the step aside.
    static func centre(forSlot slot: Int, focusedSlot: Int) -> CGFloat {
        let distance = CGFloat(slot - focusedSlot) * Self.stride
        return distance + offset(distance: distance)
    }

    /// Whether two neighbouring tiles still clear each other at the worst moment, which is when one of
    /// them is directly under the brackets. Used by the tests rather than by the view.
    static func gap(betweenSlot a: Int, and b: Int, focusedSlot: Int) -> CGFloat {
        let centreA = centre(forSlot: a, focusedSlot: focusedSlot)
        let centreB = centre(forSlot: b, focusedSlot: focusedSlot)
        let halfA = side * scale(distance: CGFloat(a - focusedSlot) * Self.stride) / 2
        let halfB = side * scale(distance: CGFloat(b - focusedSlot) * Self.stride) / 2
        return abs(centreB - centreA) - (halfA + halfB)
    }

    /// Which tile the carousel has landed on, from how far it has scrolled.
    static func focusedSlot(scrollOffset: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let raw = Int((scrollOffset / Self.stride).rounded())
        return max(0, min(count - 1, raw))
    }
}

/// ETAPP 17: one shape for every avatar in the app. A circle crops a face at the temples and makes two
/// avatars of different sizes look like two different systems; a continuous rounded square keeps the
/// same silhouette at 28 pt and at 122 pt, because the radius is a fraction of the side rather than a
/// fixed number.
enum AvatarGeometry {
    /// The corner radius as a share of the side. 0,30 reads as soft without reading as a circle.
    static let cornerRatio: CGFloat = 0.30

    static func cornerRadius(forSide side: CGFloat) -> CGFloat { side * cornerRatio }

    /// The same number for the chat page, which draws its avatars in CSS. Expressed as a percentage so
    /// the page does not have to know how large the element is.
    static var cssRadiusPercent: Int { Int((cornerRatio * 100).rounded()) }
}
