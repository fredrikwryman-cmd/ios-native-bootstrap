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
            GesturePad(style: .invisible, judge: { (_: UnlockGesture?) -> GesturePad.Verdict? in
                // ETAPP 17: inget omdöme ritas här. Ett rött streck på låsskärmen vore ett svar, och
                // ett svar berättar att det finns ett lås att svara med.
                nil
            }) { gesture in
                guard let gesture else { return }
                // The duress gesture opens exactly like the real one; by then everything is gone.
                // A rejected gesture is answered with silence.
                _ = lock.attempt(gesture)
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
