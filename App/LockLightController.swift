import SwiftUI
import QuartzCore
import UIKit

/// An adapter for the existing GesturePad. It never authenticates and contains no recognizer.
@MainActor
public final class LockLightController: ObservableObject {
    @Published public private(set) var frame: LockLightFrame = .idle
    public let configuration: LockLightConfiguration
    private var motion: LockLightMotion
    private var displayLink: CADisplayLink?
    private var visible = false
    private var foreground = true

    public init(configuration: LockLightConfiguration = .approved) {
        self.configuration = configuration
        motion = LockLightMotion(configuration: configuration)
    }

    public func resize(_ size: CGSize) { motion.resize(size); frame = motion.frame }
    public func start() { visible = true; if foreground && motion.needsFrames { schedule() } }
    public func stop() { visible = false; reset() }
    public func pause() { foreground = false; reset() }
    public func resume() { foreground = true; if visible && motion.needsFrames { schedule() } }
    public func reset() {
        displayLink?.invalidate(); displayLink = nil
        motion.reset(); frame = motion.frame
    }
    public func pointerDown(_ position: CGPoint, timestamp: CFTimeInterval = CACurrentMediaTime()) {
        guard visible && foreground else { return }
        motion.pointerDown(position, at: timestamp); if motion.needsFrames { schedule() }
    }
    public func pointerMove(_ position: CGPoint) {
        guard visible && foreground else { return }
        motion.pointerMove(position)
    }
    public func pointerUp(timestamp: CFTimeInterval = CACurrentMediaTime()) {
        guard visible && foreground else { return }
        motion.pointerUp(at: timestamp); if motion.needsFrames { schedule() }
    }
    public func pointerCancel(timestamp: CFTimeInterval = CACurrentMediaTime()) {
        pointerUp(timestamp: timestamp)
    }

    private func schedule() {
        guard displayLink == nil, visible, foreground else { return }
        let target = DisplayLinkTarget(owner: self)
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        // The default display refresh rate honors the system's supported refresh behavior.
        // No override of the application's Info.plist or ProMotion settings.
        link.add(to: .main, forMode: .common)
        displayLink = link
    }
    fileprivate func tick(_ link: CADisplayLink) {
        guard visible && foreground else { reset(); return }
        motion.step(at: link.timestamp)
        frame = motion.frame
        if !motion.needsFrames { reset() }
    }
}

@MainActor
private final class DisplayLinkTarget: NSObject {
    weak var owner: LockLightController?
    init(owner: LockLightController) { self.owner = owner; super.init() }
    @objc func tick(_ link: CADisplayLink) {
        guard let owner = owner else { link.invalidate(); return }
        owner.tick(link)
    }
}
