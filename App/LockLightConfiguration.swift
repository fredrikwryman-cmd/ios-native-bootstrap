import Foundation

/// Locked visual preset. Values originate in the approved HTML v4, not authentication.
public struct LockLightRGBA: Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        red = r / 255; green = g / 255; blue = b / 255; alpha = a
    }
}
public struct LockLightGradientStop: Sendable {
    public let location: Double
    public let color: LockLightRGBA
    public init(_ location: Double, _ color: LockLightRGBA) {
        self.location = location; self.color = color
    }
}
public struct LockLightConfiguration: Sendable {
    public static let approved = LockLightConfiguration()
    public let version = "1.0.0"
    public init() {}
    public let referenceWidth: Double = 390
    public let referenceHeight: Double = 844
    public let spacing: Double = 18
    public let dotRadius: Double = 1.12
    public let activeGridAlpha: Double = 0.075
    public let idleGridAlphaContribution: Double = 0.19
    public let litRadiusGain: Double = 0.4
    public let falloffExponent: Double = 1.55
    public let lightGridRadiusMultiplier: Double = 1.04
    public let minimumDotAlpha: Double = 0.006
    public let dotChargeGain: Double = 0.65
    public let responseSeconds: Double = 0.45
    public let dampingRatio: Double = 0.72
    public let maxFrameSeconds: Double = 0.04
    public let maxSubstepSeconds: Double = 0.005
    public let attackRate: Double = 12
    public let releaseSeconds: Double = 1.9
    public let wakeSnapThreshold: Double = 0.005
    public let renderThreshold: Double = 0.0001
    public let tapWindowSeconds: Double = 0.6
    public let tapDistance: Double = 45
    public let chargeIncrement: Double = 0.23
    public let chargeMinimum: Double = 0
    public let chargeMaximum: Double = 1
    public let unrelatedTapRetention: Double = 0.22
    public let chargeDecayRate: Double = 1.05
    public let visualChargeResponseRate: Double = 9
    public let secondaryGlowThreshold: Double = 0.01
    public let orbSize: Double = 150
    public let breathingAmplitude: Double = 0.08
    public let breathingSeconds: Double = 2.2
    public let sizeChargeGain: Double = 0.68
    public let haloRadiusMultiplier: Double = 1.14
    public let haloAlpha: Double = 0.92
    public let secondaryHaloRadiusMultiplier: Double = 1.12
    public let secondaryHaloAlphaGain: Double = 0.52
    public let angularRate: Double = 0.36
    public let primaryCoreRadiusMultiplier: Double = 0.37
    public let chargeCoreRadiusMultiplier: Double = 0.53
    public let chargeCoreAlphaGain: Double = 0.72
    public let whiteCoreRadiusMultiplier: Double = 0.12
    public let whiteCoreChargeGain: Double = 0.38
    public let firstFrameSeconds: Double = 0.016
    public let background = LockLightRGBA(8, 9, 15, 1)
    public let gridRGB = LockLightRGBA(157, 166, 193)
    public let litRGB = LockLightRGBA(232, 239, 255)
    public let conicStops: [LockLightGradientStop] = [.init(0, LockLightRGBA(104, 168, 255, 1)), .init(0.25, LockLightRGBA(99, 92, 255, 1)), .init(0.5, LockLightRGBA(172, 104, 255, 1)), .init(0.77, LockLightRGBA(239, 118, 196, 1)), .init(1, LockLightRGBA(104, 168, 255, 1))]
    public let primaryCoreStops: [LockLightGradientStop] = [.init(0, LockLightRGBA(249, 231, 255, 0.95)), .init(0.16, LockLightRGBA(196, 158, 255, 0.66)), .init(0.42, LockLightRGBA(133, 94, 255, 0.17)), .init(1, LockLightRGBA(133, 94, 255, 0))]
    public let chargeCoreStops: [LockLightGradientStop] = [.init(0, LockLightRGBA(255, 255, 255, 1)), .init(0.18, LockLightRGBA(197, 171, 255, 0.65)), .init(0.46, LockLightRGBA(128, 142, 255, 0.13)), .init(1, LockLightRGBA(128, 142, 255, 0))]
    public let whiteCoreStops: [LockLightGradientStop] = [.init(0, LockLightRGBA(255, 255, 255, 1)), .init(0.3, LockLightRGBA(255, 255, 255, 1)), .init(0.65, LockLightRGBA(255, 248, 255, 0.6)), .init(1, LockLightRGBA(255, 248, 255, 0))]
    public let maskStops: [LockLightGradientStop] = [.init(0, .init(255,255,255,1)), .init(0.18, .init(255,255,255,0.58)), .init(0.42, .init(255,255,255,0.25)), .init(0.72, .init(255,255,255,0.045)), .init(1, .init(255,255,255,0))]
}
