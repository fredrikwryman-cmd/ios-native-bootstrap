import SwiftUI

/// Decorative, full-screen layer. The lock host supplies events from its existing gesture path.
/// This view never consumes touches and must not be used as an authentication or privacy gate.
@MainActor
public struct LockLightEffect: View {
    @ObservedObject private var controller: LockLightController
    @Environment(\.scenePhase) private var scenePhase

    public init(controller: LockLightController) { self.controller = controller }

    public var body: some View {
        GeometryReader { geometry in
            let snapshot = controller.frame
            let renderer = LockLightRenderer(configuration: controller.configuration)
            Canvas(opaque: true, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
                renderer.draw(in: context, size: size, frame: snapshot)
            }
            .onAppear {
                controller.resize(geometry.size)
                controller.start()
                if scenePhase == .active { controller.resume() } else { controller.pause() }
            }
            .onChange(of: geometry.size) { controller.resize($0) }
            .onChange(of: scenePhase) { phase in
                if phase == .active { controller.resume() } else { controller.pause() }
            }
            .onDisappear { controller.stop() }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
