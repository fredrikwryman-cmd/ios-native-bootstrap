import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Namnet pa karusellens koordinatrymd. På filnivå och inte i vyn: linsen läses av en Sendable-closure,
/// och en statisk egenskap på en huvudaktorsisolerad vy får inte läsas därifrån.
private let carouselSpace = "avatar-carousel"

/// ETAPP 17: the shipped avatar set as a focused carousel. The row slides under the visual centre;
/// the Gaussian lens makes the selected tile large and sharp while neighbours soften around it.
struct AvatarCarousel: View {
    @ObservedObject var profiles: ProfileStore
    /// Drawn on the dark onboarding background as well as on a normal form.
    var dark = false

    @State private var focused: Int?
    @State private var containerWidth: CGFloat = 0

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
                }
                .onAppear {
                    containerWidth = outer.size.width
                    if focused == nil { focused = selectedIndex ?? 0 }
                }
                .onChange(of: outer.size.width) { _, width in containerWidth = width }
            }
            .frame(height: AvatarLens.side * AvatarLens.peakScale + 26)

            HStack {
                Button("Befintliga") { withAnimation { focused = 0 } }
                Spacer()
                Button("Nya porträtt · 36 →") {
                    withAnimation { focused = BuiltInAvatars.legacyCount }
                }
            }
            .font(.caption.weight(.semibold))
            .tint(dark ? .white : .primary)

            title
        }
        .onChange(of: focused) { _, now in
            guard let now else { return }
            // The centred tile is the choice. No separate tap is needed, and a tap would
            // only be a second way of saying the same thing.
            profiles.setAvatar(.builtIn(now))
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
                                .scaleEffect(x: AvatarLens.scale(distance: distance),
                                             y: AvatarLens.scale(distance: distance) + 10 / AvatarLens.side)
                                .offset(y: -5) // +10 pt height: top -10 pt, bottom unchanged.
                                .saturation(AvatarLens.saturation(distance: distance))
                                .blur(radius: AvatarLens.blur(distance: distance))
                                .opacity(AvatarLens.opacity(distance: distance))
                        }
                }
            }
            .scrollTargetLayout()
        }
        .coordinateSpace(.named(carouselSpace))
        // One tile per flick, landing in the centre. The stride is the tile plus its gap.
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
            .accessibilityLabel("Avatar \(index + 1)")
    }

    // MARK: the caption

    private var title: some View {
        Text(focused.map { $0 >= BuiltInAvatars.legacyCount ? "Nya porträtt · \($0 - BuiltInAvatars.legacyCount + 1) av 36" : "Avatar \($0 + 1)" } ?? "Avatar")
            .font(.footnote.weight(.medium))
            .foregroundStyle(dark ? Color.white.opacity(0.65) : Color.secondary)
            .id(focused ?? -1)
            // Crossing over rather than sliding: the caption belongs to the tile above it, and a slide
            // would suggest it travelled with the row.
            .transition(.opacity.animation(.easeInOut(duration: 0.22)))
            .animation(.easeInOut(duration: 0.22), value: focused)
    }

}
