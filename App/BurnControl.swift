import SwiftUI
#if canImport(UIKit)
import UIKit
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

    private var started: Date?
    private var timer: Timer?
    private var firedPulses = 0

    var secondsLeft: Int { BurnCountdown.secondsLeft(elapsed: elapsed) }
    var ringProgress: Double { BurnCountdown.ringProgress(elapsed: elapsed) }
    var showsRing: Bool { isHolding && BurnCountdown.showsRing(elapsed: elapsed) }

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
            performBurn()
        }
    }

    private func finish() {
        stopTimer()
        isHolding = false
        started = nil
        performBurn()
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
    private static let impact = UIImpactFeedbackGenerator(style: .heavy)
    #endif
}

/// The button itself. Same size and same behaviour in every toolbar: 36 x 36, red, always reachable.
struct BurnButton: View {
    @ObservedObject var controller: BurnController = .shared

    var body: some View {
        ZStack {
            Circle().fill(Color.red.opacity(controller.isHolding ? 0.28 : 0.14))
            Image(systemName: "flame.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.red)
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

/// The ring, shown over whatever is on screen while a hold is running. One revolution per second, the
/// seconds left in the middle, and a line that says what letting go does.
struct BurnCountdownOverlay: View {
    @ObservedObject var controller: BurnController = .shared

    var body: some View {
        if controller.showsRing {
            ZStack {
                Color.black.opacity(0.82).ignoresSafeArea()
                VStack(spacing: 22) {
                    ZStack {
                        Circle().stroke(Color.red.opacity(0.22), lineWidth: 10).frame(width: 164, height: 164)
                        Circle()
                            .trim(from: 0, to: controller.ringProgress)
                            .stroke(Color.red, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 164, height: 164)
                        Text("\(controller.secondsLeft)")
                            .font(.system(size: 64, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    Text("Raderar allt om \(controller.secondsLeft) s")
                        .font(.headline).foregroundStyle(.white)
                    Text("Släpp fingret för att avbryta.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                }
            }
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Raderar allt om \(controller.secondsLeft) sekunder. Släpp för att avbryta.")
        }
    }
}
