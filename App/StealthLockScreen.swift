import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// What someone sees when they pick up a locked phone: a clock on black. No field, no button, no hint
/// that anything is behind it. The whole surface listens for the recorded gesture, and a wrong gesture
/// says nothing at all, because a lock that answers is a lock that has announced itself.
struct StealthLockScreen: View {
    @ObservedObject var lock: StealthLock = .shared
    @State private var now = Date()
    @State private var hitTimes: [Int: Date] = [:]

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 6) {
                Text(now, format: .dateTime.hour().minute())
                    .font(.system(size: 76, weight: .thin, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.white.opacity(0.45))
            }
            PatternFlashOverlay(lock: lock, hitTimes: hitTimes)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            GesturePad(style: .invisible, onCellClaimed: { cell in
                let hitAt = Date()
                hitTimes[cell] = hitAt
                DispatchQueue.main.asyncAfter(deadline: .now() + PatternFlashTimeline.fadeDuration) {
                    if hitTimes[cell] == hitAt { hitTimes.removeValue(forKey: cell) }
                }
            }, judge: { (_: UnlockGesture?) -> GesturePad.Verdict? in
                // ETAPP 17: inget omdöme ritas här. Ett rött streck på låsskärmen vore ett svar, och
                // ett svar berättar att det finns ett lås att svara med.
                nil
            }) { gesture in
                guard let gesture else { return }
                // The duress gesture opens exactly like the real one; by then everything is gone.
                // A rejected gesture is answered with silence.
                #if canImport(UIKit)
                BurnTransitionCoordinator.shared.prepareSnapshot()
                #endif
                let result = lock.attempt(gesture)
                #if canImport(UIKit)
                if result == .duress {
                    BurnTransitionCoordinator.shared.start()
                } else {
                    BurnTransitionCoordinator.shared.discardPreparedSnapshot()
                }
                #endif
            }
            .ignoresSafeArea()

            // ETAPP 16: tillfällig utvecklingslucka. Ligger ovanför gestytan, annars skulle gesten
            // svälja trycket. Den är diskret men inte gömd: en dold knapp vore värre, för då vet bara
            // den som byggde appen att den finns. Försvinner helt när DevUnlock.enabled står på false.
            if DevUnlock.enabled {
                VStack {
                    Spacer()
                    Button(DevUnlock.title) { lock.devUnlock() }
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(.white.opacity(0.07)))
                        .padding(.bottom, 24)
                        .accessibilityLabel("Lås upp utan gest, endast under utveckling")
                }
            }
        }
        .statusBarHidden(true)
        .onReceive(clock) { now = $0 }
        .onAppear { now = Date() }
    }
}

private struct PatternFlashOverlay: View {
    @ObservedObject var lock: StealthLock
    let hitTimes: [Int: Date]

    var body: some View {
        TimelineView(.animation(paused: !lock.isPatternFlashActive(at: lock.currentUptime()) && hitTimes.isEmpty)) { timeline in
            let exposureOpacity = lock.patternFlashOpacity(at: lock.currentUptime())
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let pad = CGRect(
                    x: (geo.size.width - side) / 2,
                    y: (geo.size.height - side) / 2,
                    width: side,
                    height: side
                )
                ZStack {
                    ForEach(0..<UnlockGesture.cellCount, id: \.self) { cell in
                        let unit = GesturePadPhysics.unitPoint(forCell: cell)
                        let age = hitTimes[cell].map { timeline.date.timeIntervalSince($0) } ?? PatternFlashTimeline.fadeDuration
                        let remaining = max(0, 1 - max(age, 0) / PatternFlashTimeline.fadeDuration)
                        let pointOpacity = remaining * remaining * remaining
                        let at = CGPoint(
                            x: pad.minX + unit.x * pad.width,
                            y: pad.minY + unit.y * pad.height
                        )
                        Circle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: GesturePadPhysics.dotSide, height: GesturePadPhysics.dotSide)
                            .position(at)
                            .opacity(max(exposureOpacity, pointOpacity))
                    }
                }
            }
        }
    }
}

