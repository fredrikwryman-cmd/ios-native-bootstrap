import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The lock is still owned by StealthLock; this is only its full-screen presentation.
@MainActor
struct StealthLockScreen: View {
    @ObservedObject var lock: StealthLock = .shared
    @StateObject private var light = LockLightController()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LockLightEffect(controller: light)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            GesturePad(
                style: .invisible,
                onTouchBegan: { light.pointerDown($0) },
                onTouchMoved: { light.pointerMove($0) },
                onTouchEnded: { light.pointerUp() },
                onTouchCancelled: { light.pointerCancel() },
                judge: { (_: UnlockGesture?) -> GesturePad.Verdict? in nil }
            ) { gesture in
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
            .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}
