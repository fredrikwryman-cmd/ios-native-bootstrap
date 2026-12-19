import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Namnet pa karusellens koordinatrymd. På filnivå och inte i vyn: linsen läses av en Sendable-closure,
/// och en statisk egenskap på en huvudaktorsisolerad vy får inte läsas därifrån.
private let carouselSpace = "avatar-carousel"

/// ETAPP 17: the shipped avatar set as a carousel under a camera's focus brackets. The brackets do not
/// move; the row slides under them, and whatever is beneath them is the choice. A Gaussian lens makes
/// that unmistakable: the tile under the brackets is large, sharp and fully coloured, its neighbours
/// step aside and soften, and everything further out rests small and quiet.
struct AvatarCarousel: View {
    @ObservedObject var profiles: ProfileStore
    /// Drawn on the dark onboarding background as well as on a normal form.
    var dark = false

    @State private var focused: Int?
    @State private var containerWidth: CGFloat = 0
    /// Bumped on every snap, so the brackets pinch again even when the same tile comes back.
    @State private var pinch = 0

    #if canImport(UIKit)
    private let tick = UISelectionFeedbackGenerator()
    #endif

    private var selectedIndex: Int? {
        if case .builtIn(let index) = profiles.profile.avatar { return index }
        return nil
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { outer in
                ZStack {
                    carousel(containerWidth: outer.size.width)
                    brackets
                        .allowsHitTesting(false)
                }
                .onAppear {
                    containerWidth = outer.size.width
                    if focused == nil { focused = selectedIndex ?? 0 }
                }
                .onChange(of: outer.size.width) { _, width in containerWidth = width }
            }
            .frame(height: AvatarLens.side * AvatarLens.peakScale + 16)

            title
        }
        .onChange(of: focused) { _, now in
            guard let now else { return }
            // The tile under the brackets is the choice. No separate tap is needed, and a tap would
            // only be a second way of saying the same thing.
            profiles.setAvatar(.builtIn(now))
            pinch += 1
            #if canImport(UIKit)
            tick.selectionChanged()
            tick.prepare()
            #endif
        }
    }

    // MARK: the row

    private func carousel(containerWidth width: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: AvatarLens.spacing) {
                ForEach(0..<BuiltInAvatars.count, id: \.self) { index in
                    tile(index)
                        .id(index)
                        .visualEffect { content, proxy in
                            let distance = proxy.frame(in: .named(carouselSpace)).midX - width / 2
                            return content
                                .offset(x: AvatarLens.offset(distance: distance))
                                .scaleEffect(AvatarLens.scale(distance: distance))
                                .saturation(AvatarLens.saturation(distance: distance))
                                .blur(radius: AvatarLens.blur(distance: distance))
                                .opacity(AvatarLens.opacity(distance: distance))
                        }
                }
            }
            .scrollTargetLayout()
        }
        .coordinateSpace(.named(carouselSpace))
        // One tile per flick, landing under the brackets. The stride is the tile plus its gap.
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $focused)
        .scrollIndicators(.hidden)
        // Enough room on both sides that the first and the last avatar can reach the middle.
        .contentMargins(.horizontal, max((width - AvatarLens.side) / 2, 0), for: .scrollContent)
        .accessibilityLabel("Välj avatar")
        .accessibilityValue(focused.map { "Avatar \($0 + 1) av \(BuiltInAvatars.count)" } ?? "")
    }

    private func tile(_ index: Int) -> some View {
        AvatarView(avatar: .builtIn(index), initial: "", side: AvatarLens.side)
            .overlay {
                AvatarView.shape(side: AvatarLens.side)
                    .stroke(Color.green.opacity(selectedIndex == index ? 0.9 : 0), lineWidth: 2)
            }
            .accessibilityLabel("Avatar \(index + 1)")
    }

    // MARK: the brackets

    /// Four corner marks, like a camera telling you what it has focused on. They pinch inward each time
    /// a new avatar lands, which is the one piece of motion that says "this one" rather than "something
    /// moved".
    private var brackets: some View {
        let side = AvatarLens.side * AvatarLens.peakScale + 10
        return ZStack {
            ForEach(0..<4, id: \.self) { corner in
                BracketCorner()
                    .stroke(dark ? Color.white.opacity(0.85) : Color.primary.opacity(0.7),
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 18)
                    .rotationEffect(.degrees(Double(corner) * 90))
                    .offset(x: (corner == 0 || corner == 3) ? -side / 2 + 9 : side / 2 - 9,
                            y: (corner == 0 || corner == 1) ? -side / 2 + 9 : side / 2 - 9)
            }
        }
        .frame(width: side, height: side)
        .keyframeAnimator(initialValue: 1.0, trigger: pinch) { content, value in
            content.scaleEffect(value)
        } keyframes: { _ in
            KeyframeTrack(\.self) {
                SpringKeyframe(1.12, duration: 0.10, spring: .snappy)
                SpringKeyframe(1.00, duration: 0.32, spring: .bouncy)
            }
        }
    }

    // MARK: the caption

    private var title: some View {
        Text(focused.map { "Avatar \($0 + 1)" } ?? "Avatar")
            .font(.footnote.weight(.medium))
            .foregroundStyle(dark ? Color.white.opacity(0.65) : Color.secondary)
            .id(focused ?? -1)
            // Crossing over rather than sliding: the caption belongs to the tile above it, and a slide
            // would suggest it travelled with the row.
            .transition(.opacity.animation(.easeInOut(duration: 0.22)))
            .animation(.easeInOut(duration: 0.22), value: focused)
    }

}

/// One corner of the focus brackets: two short strokes meeting at a right angle.
struct BracketCorner: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
