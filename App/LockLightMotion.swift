import Foundation
import CoreGraphics

public struct LockLightFrame: Sendable {
    public let x: Double
    public let y: Double
    public let level: Double
    public let charge: Double
    public let time: Double
    public static let idle = LockLightFrame(x: 0, y: 0, level: 0, charge: 0, time: 0)
}

/// Pure animation state. Holds only transient coordinates, no patterns or credentials.
struct LockLightMotion {
    let configuration: LockLightConfiguration
    private(set) var size: CGSize = .zero
    private(set) var touching = false
    private var x = 0.0, y = 0.0, tx = 0.0, ty = 0.0, vx = 0.0, vy = 0.0
    private var level = 0.0, releaseLevel = 0.0, releaseTime = -Double.infinity
    private var charge = 0.0, visualCharge = 0.0, lastTap = -Double.infinity
    private var tapX = 0.0, tapY = 0.0
    private var lastTime: Double?
    private var time = 0.0

    init(configuration: LockLightConfiguration) { self.configuration = configuration }
    var frame: LockLightFrame { .init(x: x, y: y, level: level, charge: visualCharge, time: time) }
    var needsFrames: Bool { touching || level > 0 }
    private var scale: Double { Double(size.width) / configuration.referenceWidth }
    private func clamp(_ value: Double, _ minValue: Double, _ maxValue: Double) -> Double {
        min(max(value, minValue), maxValue)
    }

    mutating func resize(_ newSize: CGSize) {
        guard newSize.width > 0, newSize.height > 0 else { return }
        if size.width > 0, size.height > 0 {
            let sx = Double(newSize.width / size.width), sy = Double(newSize.height / size.height)
            x *= sx; tx *= sx; tapX *= sx; vx *= sx
            y *= sy; ty *= sy; tapY *= sy; vy *= sy
        }
        size = newSize
        if level == 0 { x = Double(size.width)/2; tx = x; y = Double(size.height)/2; ty = y }
    }
    private mutating func retarget(_ point: CGPoint) {
        tx = clamp(Double(point.x), 0, Double(size.width))
        ty = clamp(Double(point.y), 0, Double(size.height))
    }

    mutating func pointerDown(_ point: CGPoint, at now: Double) {
        guard !touching, point.x.isFinite, point.y.isFinite, now.isFinite,
              size.width > 0, size.height > 0 else { return }
        let p = configuration
        touching = true
        retarget(point)
        if now - lastTap < p.tapWindowSeconds && hypot(tx-tapX, ty-tapY) < p.tapDistance*scale {
            charge = clamp(charge+p.chargeIncrement, p.chargeMinimum, p.chargeMaximum)
        } else {
            charge *= p.unrelatedTapRetention
        }
        lastTap = now; tapX = tx; tapY = ty
        if level < p.wakeSnapThreshold { x = tx; y = ty; vx = 0; vy = 0 }
    }
    mutating func pointerMove(_ point: CGPoint) {
        guard touching, point.x.isFinite, point.y.isFinite else { return }
        retarget(point)
    }
    mutating func pointerUp(at now: Double) {
        guard touching, now.isFinite else { return }
        touching = false; releaseLevel = level; releaseTime = now
    }

    mutating func step(at now: Double) {
        guard now.isFinite else { return }
        let p = configuration
        let dt = lastTime.map { clamp(now-$0, 0, p.maxFrameSeconds) } ?? p.firstFrameSeconds
        lastTime = now; time = now
        if touching {
            level += (1-level)*(1-exp(-dt*p.attackRate))
        } else {
            let f = clamp((now-releaseTime)/p.releaseSeconds, 0, 1)
            level = releaseLevel*(1-f*f*(3-2*f))
        }
        if now-lastTap > p.tapWindowSeconds { charge *= exp(-dt*p.chargeDecayRate) }
        visualCharge += (charge-visualCharge)*(1-exp(-dt*p.visualChargeResponseRate))
        let omega = 2*Double.pi/p.responseSeconds
        let count = max(1, Int(ceil(dt/p.maxSubstepSeconds)))
        let step = dt/Double(count)
        for _ in 0..<count {
            vx += (omega*omega*(tx-x)-2*p.dampingRatio*omega*vx)*step
            vy += (omega*omega*(ty-y)-2*p.dampingRatio*omega*vy)*step
            x += vx*step; y += vy*step
        }
        if !needsFrames { reset() }
    }

    mutating func reset() {
        let savedSize = size
        self = LockLightMotion(configuration: configuration)
        resize(savedSize)
    }
}
