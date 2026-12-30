import SwiftUI

/// Native Canvas renderer mirroring the HTML compositing sequence.
/// It deliberately does not render phone chrome, text, controls or pattern-lock cells.
public struct LockLightRenderer {
    public let configuration: LockLightConfiguration
    public init(configuration: LockLightConfiguration = .approved) { self.configuration = configuration }

    private func color(_ rgba: LockLightRGBA, alpha: Double = 1) -> Color {
        Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue,
              opacity: min(max(rgba.alpha * alpha, 0), 1))
    }
    private func gradient(_ stops: [LockLightGradientStop]) -> Gradient {
        Gradient(stops: stops.map { .init(color: color($0.color), location: CGFloat($0.location)) })
    }
    private func disk(_ radius: Double, at center: CGPoint) -> Path {
        let r = CGFloat(radius)
        return Path(ellipseIn: CGRect(x: center.x-r, y: center.y-r, width: r*2, height: r*2))
    }
    private func square(_ radius: Double, at center: CGPoint) -> Path {
        let r = CGFloat(radius)
        return Path(CGRect(x: center.x-r, y: center.y-r, width: r*2, height: r*2))
    }
    private func radial(_ context: GraphicsContext, _ center: CGPoint, _ radius: Double,
                        _ stops: [LockLightGradientStop], alpha: Double) {
        var layer = context
        layer.opacity *= alpha
        layer.fill(square(radius, at: center), with: .radialGradient(
            gradient(stops), center: center, startRadius: 0, endRadius: CGFloat(radius)))
    }
    private func halo(_ context: GraphicsContext, _ center: CGPoint,
                      _ radius: Double, _ time: Double, _ alpha: Double) {
        var additive = context
        additive.opacity *= min(max(alpha, 0), 1)
        let area = square(radius, at: center)
        let p = configuration
        // Render the conic field into an isolated layer, then apply its radial alpha mask.
        additive.drawLayer { layer in
            layer.blendMode = .normal
            layer.fill(area, with: .conicGradient(gradient(p.conicStops), center: center,
                                                 angle: .radians(time*p.angularRate)))
            layer.blendMode = .destinationIn
            layer.fill(area, with: .radialGradient(gradient(p.maskStops), center: center,
                                                   startRadius: 0, endRadius: CGFloat(radius)))
        }
    }

    public func draw(in context: GraphicsContext, size: CGSize, frame: LockLightFrame) {
        let p = configuration
        let width = Double(size.width), height = Double(size.height)
        guard width > 0, height > 0 else { return }
        let scale = width/p.referenceWidth, spacing = p.spacing*scale
        let background = Path(CGRect(origin: .zero, size: size))
        context.fill(background, with: .color(color(p.background)))
        let level = min(max(frame.level, 0), 1)
        let baseAlpha = p.activeGridAlpha+p.idleGridAlphaContribution*(1-level)
        var dots = Path()
        for row in stride(from: spacing/2, to: height, by: spacing) {
            for column in stride(from: spacing/2, to: width, by: spacing) {
                let r = p.dotRadius*scale
                dots.addEllipse(in: CGRect(x: CGFloat(column-r), y: CGFloat(row-r),
                                           width: CGFloat(r*2), height: CGFloat(r*2)))
            }
        }
        context.fill(dots, with: .color(color(p.gridRGB, alpha: baseAlpha)))
        guard level > p.renderThreshold else { return }

        let power = frame.charge
        let orb = p.orbSize*scale*(1+p.breathingAmplitude*sin(frame.time/p.breathingSeconds*2*Double.pi))*(1+p.sizeChargeGain*power)
        let radius = orb*p.haloRadiusMultiplier
        let center = CGPoint(x: CGFloat(frame.x), y: CGFloat(frame.y))
        var light = context
        light.blendMode = .plusLighter
        halo(light, center, radius, frame.time, level*p.haloAlpha)
        if power > p.secondaryGlowThreshold {
            halo(light, center, radius*p.secondaryHaloRadiusMultiplier, frame.time, level*power*p.secondaryHaloAlphaGain)
        }
        let litRadius = orb*p.lightGridRadiusMultiplier
        for row in stride(from: spacing/2, to: height, by: spacing) {
            for column in stride(from: spacing/2, to: width, by: spacing) {
                let distance = hypot(column-frame.x, row-frame.y)
                let q = min(max(1-distance/litRadius, 0), 1)
                let a = min(max(pow(q,p.falloffExponent)*level*(1+power*p.dotChargeGain), 0), 1)
                if a < p.minimumDotAlpha { continue }
                light.fill(disk((p.dotRadius+a*p.litRadiusGain)*scale,
                                at: CGPoint(x: CGFloat(column), y: CGFloat(row))),
                           with: .color(color(p.litRGB, alpha: a)))
            }
        }
        radial(light, center, orb*p.primaryCoreRadiusMultiplier, p.primaryCoreStops, alpha: level)
        if power > p.secondaryGlowThreshold {
            radial(light, center, orb*p.chargeCoreRadiusMultiplier, p.chargeCoreStops, alpha: level*power*p.chargeCoreAlphaGain)
        }
        radial(light, center, orb*p.whiteCoreRadiusMultiplier*(1+power*p.whiteCoreChargeGain),
               p.whiteCoreStops, alpha: level)
    }
}
