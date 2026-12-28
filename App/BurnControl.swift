import SwiftUI
#if canImport(UIKit)
import UIKit
import ImageIO
#endif

/// Drives one press, wherever it was made: the toolbar of any tab or the chat's own header.
///
/// Not actor-isolated on purpose: every entry point is already the main thread (a SwiftUI gesture, the
/// chat's web header through the bridge, or the timer below, which runs on the main run loop), and a
/// static `shared` on a main-actor class cannot be used as a default property value without warnings.
final class BurnController: ObservableObject {
    static let shared = BurnController()

    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isHolding = false
    /// Set for a moment after a burn so the UI can say what happened before it returns to onboarding.
    @Published private(set) var didBurn = false
    /// ETAPP 16: true while the shockwave plays. The destruction has already happened by then; this
    /// only keeps the overlay on screen long enough to show it.
    @Published private(set) var detonated = false

    private var started: Date?
    private var timer: Timer?
    private var firedPulses = 0

    var secondsLeft: Int { BurnCountdown.secondsLeft(elapsed: elapsed) }
    var ringProgress: Double { BurnCountdown.ringProgress(elapsed: elapsed) }
    var showsRing: Bool { detonated || (isHolding && BurnCountdown.showsRing(elapsed: elapsed)) }

    func beginHold() {
        guard !isHolding else { return }
        isHolding = true
        elapsed = 0
        firedPulses = 0
        started = Date()
        #if canImport(UIKit)
        Self.impact.prepare()
        #endif
        // Scheduled on the main run loop, so the callback is already on the main thread.
        let tick = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.advance()
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    private func advance() {
        guard isHolding, let started else { return }
        elapsed = Date().timeIntervalSince(started)
        let due = BurnCountdown.pulses(elapsed: elapsed)
        if due > firedPulses {
            firedPulses = due
            #if canImport(UIKit)
            Self.impact.impactOccurred()
            Self.impact.prepare()
            #endif
        }
        if elapsed >= BurnCountdown.total { finish() }
    }

    /// Called when the finger lifts. A press that already reached the end has burned on its own.
    func endHold() {
        guard isHolding, let started else { return }
        let total = Date().timeIntervalSince(started)
        stopTimer()
        isHolding = false
        self.started = nil
        switch BurnCountdown.outcome(forPressOf: total) {
        case .stealthLock:
            StealthLock.shared.lock()
        case .cancelled:
            elapsed = 0
        case .totalBurn:
            detonate()
        }
    }

    private func finish() {
        stopTimer()
        isHolding = false
        started = nil
        detonate()
    }

    /// ETAPP 16: zero. The ring goes to full glow, the word lands, the shockwave travels out, and the
    /// erasure runs now rather than at the end of the animation: an animation must never stand between
    /// the user and the thing they held the button down for.
    private func detonate() {
        detonated = true
        performBurn()
        // Keep the dark end screen through the ring expansion, then hold a snapshot
        // of that screen under the flames until they fully cover it.
        let reveal = Timer(timeInterval: BurnCountdown.shockwaveDuration, repeats: false) { [weak self] _ in
            guard let self else { return }
            #if canImport(UIKit)
            BurnTransitionCoordinator.shared.prepareSnapshot()
            let started = BurnTransitionCoordinator.shared.start { [weak self] in
                self?.detonated = false
            }
            if !started { self.detonated = false }
            #else
            self.detonated = false
            #endif
        }
        RunLoop.main.add(reveal, forMode: .common)
    }

    private func performBurn() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
        StealthLock.shared.burn()
        elapsed = 0
        didBurn = true
    }

    func acknowledgeBurn() { didBurn = false }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    #if canImport(UIKit)
    /// ETAPP 16: medium per digit. Heavy on every one of the five made the count feel like an alarm
    /// going off rather than a count running down.
    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    #endif
}

#if canImport(UIKit)
/// Keeps the old screen above the live app until the fire is fully opaque. The app is
/// erased immediately; only a transient in-memory image remains during the animation.
final class BurnTransitionCoordinator: NSObject {
    static let shared = BurnTransitionCoordinator()

    private let frameRate = 24.0
    private let revealFrame = 59 // The source is completely opaque at frames 53...64.
    private var preparedSnapshot: UIImage?
    private var overlayWindow: UIWindow?
    private var previousKeyWindow: UIWindow?
    private var oldScreenView: UIImageView?
    private var flameView: UIImageView?
    private var frames: CGImageSource?
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var shownFrame = -1
    private var resignObserver: NSObjectProtocol?
    private var onFullyCovered: (() -> Void)?

    func prepareSnapshot() {
        guard overlayWindow == nil else { return }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        preparedSnapshot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in
            if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) {
                window.layer.render(in: context.cgContext)
            }
        }
    }

    func discardPreparedSnapshot() { preparedSnapshot = nil }

    @discardableResult
    func start(onFullyCovered: (() -> Void)? = nil) -> Bool {
        guard overlayWindow == nil else { return false }
        guard let image = preparedSnapshot,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let url = Bundle.main.url(forResource: "BurnFlame", withExtension: "png", subdirectory: "Studio"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 96 else {
            preparedSnapshot = nil
            return false
        }

        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.isOpaque = false
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isOpaque = false
        window.rootViewController = controller
        let oldView = UIImageView(image: image)
        oldView.frame = controller.view.bounds
        oldView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        oldView.contentMode = .scaleToFill
        controller.view.addSubview(oldView)
        let fireView = UIImageView()
        fireView.frame = controller.view.bounds
        fireView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        fireView.contentMode = .scaleToFill
        controller.view.addSubview(fireView)

        frames = source
        oldScreenView = oldView
        flameView = fireView
        self.onFullyCovered = onFullyCovered
        previousKeyWindow = scene.windows.first(where: { $0.isKeyWindow })
        overlayWindow = window
        showFrame(0)
        window.makeKeyAndVisible()
        startTime = CACurrentMediaTime()
        shownFrame = 0
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.finish() }
        let link = CADisplayLink(target: self, selector: #selector(advanceFrame))
        link.add(to: .main, forMode: .common)
        displayLink = link
        return true
    }

    @objc private func advanceFrame() {
        let frame = min(95, Int((CACurrentMediaTime() - startTime) * frameRate))
        if frame != shownFrame { showFrame(frame); shownFrame = frame }
        if frame >= 95 { finish() }
    }

    private func showFrame(_ index: Int) {
        guard let frames, let cgImage = CGImageSourceCreateImageAtIndex(frames, index, nil) else { return }
        flameView?.image = UIImage(cgImage: cgImage)
        if index >= revealFrame {
            oldScreenView?.removeFromSuperview()
            oldScreenView = nil
            preparedSnapshot = nil
            let completion = onFullyCovered
            onFullyCovered = nil
            completion?()
        }
    }

    private func finish() {
        displayLink?.invalidate()
        displayLink = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        overlayWindow?.isHidden = true
        overlayWindow = nil
        previousKeyWindow?.makeKey()
        previousKeyWindow = nil
        oldScreenView = nil
        flameView = nil
        frames = nil
        preparedSnapshot = nil
        let completion = onFullyCovered
        onFullyCovered = nil
        completion?()
    }
}
#endif

/// The button itself. Same size and same behaviour in every toolbar: 36 x 36, red, always reachable.
struct BurnButton: View {
    @ObservedObject var controller: BurnController = .shared

    var body: some View {
        ZStack {
            AnimatedFlameView().frame(width: 36.4, height: 41.6)
        }
        .frame(width: 36, height: 36)
        .scaleEffect(controller.isHolding ? 0.92 : 1)
        .animation(.easeOut(duration: 0.15), value: controller.isHolding)
        .contentShape(Circle())
        // onChanged fires on the first touch and beginHold ignores every one after it, so the press
        // is measured from the finger landing rather than from a recogniser deciding what it is.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in controller.beginHold() }
                .onEnded { _ in controller.endHold() }
        )
        .accessibilityLabel("BURN")
        .accessibilityHint("Tryck kort för att låsa appen. Håll inne fem sekunder för att radera allt.")
    }
}

/// ETAPP 16: the countdown itself. A 170 pt glowing ring around one rounded digit, a beat that drives
/// the digit in from 180 % while the old one shrinks away, and at zero a word and a shockwave that
/// says plainly what just happened. The safety rule is untouched: let go before zero and the overlay
/// closes with nothing erased.
struct BurnCountdownOverlay: View {
    @ObservedObject var controller: BurnController = .shared

    /// Drives the shockwave. Flipped once, when zero arrives, so the ring travels out exactly once.
    @State private var shock = false

    private let ringSize: CGFloat = 170
    private let track: CGFloat = 10

    /// Red into orange: the hotter end arrives as the ring fills, so the colour itself counts down.
    private var glow: AngularGradient {
        AngularGradient(colors: [Color(red: 0.90, green: 0.18, blue: 0.20),
                                 Color(red: 1.00, green: 0.45, blue: 0.10),
                                 Color(red: 1.00, green: 0.72, blue: 0.25),
                                 Color(red: 0.90, green: 0.18, blue: 0.20)],
                        center: .center)
    }

    var body: some View {
        if controller.showsRing {
            ZStack {
                Color.black.opacity(controller.detonated ? 1 : 0.86).ignoresSafeArea()

                ZStack {
                    Circle()
                        .stroke(Color.red.opacity(0.18), lineWidth: track)
                        .frame(width: ringSize, height: ringSize)

                    Circle()
                        .trim(from: 0, to: controller.detonated ? 1 : controller.ringProgress)
                        .stroke(glow, style: StrokeStyle(lineWidth: track, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: ringSize, height: ringSize)
                        .shadow(color: Color.red.opacity(controller.detonated ? 0.95 : 0.55),
                                radius: controller.detonated ? 26 : 14)
                        // Linear inside the beat: an eased ring would make the last tenth of every
                        // second look longer than the first, and this is a clock, not a flourish.
                        .animation(.linear(duration: 1.0 / 60.0), value: controller.ringProgress)
                        .animation(.easeOut(duration: 0.18), value: controller.detonated)

                    // A separate ring, thinner, that leaves the first one behind. It is drawn whether
                    // or not the app underneath has already been torn down.
                    Circle()
                        .stroke(Color(red: 1.0, green: 0.42, blue: 0.16), lineWidth: 3)
                        .frame(width: ringSize, height: ringSize)
                        .scaleEffect(shock ? BurnCountdown.shockwaveScale : 1)
                        .opacity(shock ? 0 : (controller.detonated ? 0.9 : 0))
                        .allowsHitTesting(false)

                    if controller.detonated {
                        Text("BURN")
                            .font(.system(size: 42, weight: .heavy, design: .rounded))
                            .kerning(2)
                            .foregroundStyle(.white)
                            .shadow(color: Color.red.opacity(0.8), radius: 18)
                            // Overshoot: a low damping so the word arrives past its size and settles.
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    } else {
                        Text("\(controller.secondsLeft)")
                            .font(.system(size: 72, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            // A fresh identity per digit, so the old one leaves and the new one lands
                            // instead of the glyph morphing in place.
                            .id(controller.secondsLeft)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 1.8).combined(with: .opacity),
                                removal: .scale(scale: 0.4).combined(with: .opacity)))
                    }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.6), value: controller.secondsLeft)
                .animation(.spring(response: 0.3, dampingFraction: 0.5), value: controller.detonated)

                VStack {
                    Spacer()
                    if !controller.detonated {
                        VStack(spacing: 6) {
                            Text("Raderar allt om \(controller.secondsLeft) s")
                                .font(.headline).foregroundStyle(.white)
                            Text("Släpp fingret för att avbryta.")
                                .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        }
                        .padding(.bottom, 64)
                    }
                }
            }
            .transition(.opacity)
            .onChange(of: controller.detonated) { _, now in
                guard now else { shock = false; return }
                shock = false
                withAnimation(.easeOut(duration: BurnCountdown.shockwaveDuration)) { shock = true }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(controller.detonated
                                ? "Allt raderat."
                                : "Raderar allt om \(controller.secondsLeft) sekunder. Släpp för att avbryta.")
        }
    }
}

// Visual-only animation. The existing BurnButton owns all press handling.
struct AnimatedFlameView: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5) / 5 * 2 * Double.pi
            let a = sin(phase)
            let b = cos(2 * phase)
            let shift = (sin(phase) + 1) / 2
            ZStack {
                AnimatedFlameBody(a: a, b: b)
                    .fill(LinearGradient(colors: [Color(red: 0.85 + 0.10 * shift, green: 0.22 + 0.14 * shift, blue: 0.12), Color(red: 1, green: 0.37 + 0.18 * shift, blue: 0.14)], startPoint: .bottom, endPoint: .top))
                AnimatedFlameBody(a: a, b: b).stroke(Color(red: 0.54, green: 0.14, blue: 0.03), lineWidth: 3)
                AnimatedFlameCore(a: a, b: b).fill(LinearGradient(colors: [.orange.opacity(0.8), .yellow.opacity(0.65)], startPoint: .bottom, endPoint: .top)).blur(radius: 0.5)
                AnimatedFlameGlow(a: a).stroke(Color(red: 1, green: 0.72 + 0.15 * shift, blue: 0.23), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                AnimatedFlameMotion(a: a, b: b).stroke(Color(red: 0.72, green: 0.20, blue: 0.05), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .rotationEffect(.degrees(4.5 * a), anchor: .bottom)
            .scaleEffect(x: 1 + 0.045 * b, y: 1 + 0.025 * a, anchor: .bottom)
            .offset(x: 1.2 * a, y: -1.0 * b)
        }
        .accessibilityHidden(true)
    }
}
private struct AnimatedFlameBody: Shape {
    let a: Double; let b: Double
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.5, y: h * 0.9))
        p.addCurve(to: CGPoint(x: w * (0.28 - 0.025*b), y: h * (0.24 + 0.02*a)), control1: CGPoint(x: w*0.16,y:h*0.88), control2: CGPoint(x:w*0.14,y:h*0.48))
        p.addQuadCurve(to: CGPoint(x:w*0.39,y:h*0.33), control: CGPoint(x:w*0.35,y:h*0.25))
        p.addQuadCurve(to: CGPoint(x:w*(0.46+0.045*a),y:h*(0.08+0.025*b)), control: CGPoint(x:w*0.46,y:h*0.20))
        p.addCurve(to: CGPoint(x:w*0.65,y:h*0.49), control1: CGPoint(x:w*0.64,y:h*0.14), control2: CGPoint(x:w*0.62,y:h*0.40))
        p.addQuadCurve(to: CGPoint(x:w*(0.76+0.03*a),y:h*(0.36-0.025*b)), control: CGPoint(x:w*0.69,y:h*0.37))
        p.addCurve(to: CGPoint(x:w*0.5,y:h*0.9), control1: CGPoint(x:w*0.88,y:h*0.54), control2: CGPoint(x:w*0.84,y:h*0.88))
        p.closeSubpath(); return p
    }
}
private struct AnimatedFlameCore: Shape {
    let a: Double; let b: Double
    func path(in r: CGRect) -> Path {
        let w=r.width, h=r.height
        var p=Path(); p.move(to: CGPoint(x:w*0.5,y:h*0.82))
        p.addCurve(to: CGPoint(x:w*(0.49-0.035*a),y:h*(0.34+0.03*b)),control1:CGPoint(x:w*0.28,y:h*0.8),control2:CGPoint(x:w*0.32,y:h*0.5))
        p.addCurve(to: CGPoint(x:w*0.5,y:h*0.82),control1:CGPoint(x:w*0.66,y:h*0.48),control2:CGPoint(x:w*0.72,y:h*0.8))
        p.closeSubpath(); return p
    }
}
private struct AnimatedFlameGlow: Shape {
    let a: Double
    func path(in r: CGRect) -> Path {
        let w=r.width,h=r.height,y=h*(0.76+0.008*a)
        var p=Path();p.move(to:CGPoint(x:w*0.35,y:y))
        p.addQuadCurve(to:CGPoint(x:w*0.66,y:y-h*0.01),control:CGPoint(x:w*0.5,y:y+h*0.05));return p
    }
}
private struct AnimatedFlameMotion: Shape {
    let a: Double;let b: Double
    func path(in r: CGRect) -> Path {
        let w=r.width,h=r.height
        var p=Path();let l=h*0.02*a,rr=h*0.02*b
        p.move(to:CGPoint(x:w*0.14,y:h*0.5+l))
        p.addQuadCurve(to:CGPoint(x:w*0.17,y:h*0.74+l),control:CGPoint(x:w*0.11,y:h*0.62+l))
        p.move(to:CGPoint(x:w*0.66,y:h*0.21-rr))
        p.addQuadCurve(to:CGPoint(x:w*0.70,y:h*0.33-rr),control:CGPoint(x:w*0.69,y:h*0.27-rr));return p
    }
}