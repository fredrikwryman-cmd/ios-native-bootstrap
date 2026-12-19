import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// Captures a drawn gesture and hands back the cells it crossed. Used twice: visible, with the grid
/// drawn, while the user records a gesture, and invisible, over the whole lock screen, while opening.
struct GesturePad: View {
    enum Style { case visible, invisible }

    let style: Style
    var onComplete: (UnlockGesture?) -> Void

    @State private var points: [CGPoint] = []
    @State private var trail: [CGPoint] = []

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // A hit area has to be painted to receive touches; clear alone does not.
                Rectangle().fill(style == .visible ? Color.white.opacity(0.04) : Color.black.opacity(0.001))
                if style == .visible {
                    grid(in: geo.size)
                    Path { path in
                        guard let first = trail.first else { return }
                        path.move(to: first)
                        trail.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = max(geo.size.width, 1)
                        let height = max(geo.size.height, 1)
                        points.append(CGPoint(x: value.location.x / width, y: value.location.y / height))
                        if style == .visible { trail.append(value.location) }
                    }
                    .onEnded { _ in
                        let gesture = UnlockGesture(points: points)
                        points.removeAll()
                        if style == .visible {
                            withAnimation(.easeOut(duration: 0.4)) { trail.removeAll() }
                        } else {
                            trail.removeAll()
                        }
                        onComplete(gesture)
                    }
            )
        }
    }

    private func grid(in size: CGSize) -> some View {
        let columns = UnlockGesture.grid
        return ZStack {
            ForEach(0..<(columns * columns), id: \.self) { cell in
                let column = CGFloat(cell % columns)
                let row = CGFloat(cell / columns)
                let cellWidth = size.width / CGFloat(columns)
                let cellHeight = size.height / CGFloat(columns)
                Circle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 10, height: 10)
                    .position(x: (column + 0.5) * cellWidth, y: (row + 0.5) * cellHeight)
            }
        }
    }
}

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
            GesturePad(style: .invisible) { gesture in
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
