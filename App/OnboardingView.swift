import SwiftUI
import UIKit
import PhotosUI

/// First start, and every start after a total burn. Four steps: what the app is, the gesture that
/// opens it, an optional gesture that opens it and wipes it, and the profile.
struct OnboardingView: View {
    @ObservedObject var lock: StealthLock = .shared
    @ObservedObject var profiles: ProfileStore = .shared

    enum Step: Int, CaseIterable { case intro, unlockGesture, duressGesture, profile }

    @State private var step: Step = .intro
    @State private var flow = GestureEnrollmentFlow(requiresCurrent: false)
    @State private var unlockGesture: UnlockGesture?
    @State private var duressGesture: UnlockGesture?
    @State private var hint = ""
    @State private var alias = ""

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                Group {
                    switch step {
                    case .intro: intro
                    case .unlockGesture: gestureStep(duress: false)
                    case .duressGesture: gestureStep(duress: true)
                    case .profile: profileStep
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.light)
        .onAppear { alias = profiles.profile.alias }
    }

    private var progressBar: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? Color.green : Color.black.opacity(0.12))
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .accessibilityLabel("Steg \(step.rawValue + 1) av \(Step.allCases.count)")
    }

    // MARK: Step 1

    private var intro: some View {
        RabbitWelcomeView { step = .unlockGesture }
    }

    // MARK: Steps 2 and 3

    private func gestureStep(duress: Bool) -> some View {
        let accent = duress ? Color(red: 0.94, green: 0.22, blue: 0.52)
                            : Color(red: 0.19, green: 0.39, blue: 0.94)
        let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
        let paper = Color(red: 0.98, green: 0.97, blue: 0.99)
        let lime = Color(red: 0.76, green: 0.99, blue: 0.16)

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    RabbitWelcomeRabbit(monochrome: true)
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                    Text("RABBITNOTES")
                        .font(.system(.caption, design: .default, weight: .black))
                        .fontWidth(.condensed)
                        .tracking(1.5)
                    Spacer()
                    Text("\(step.rawValue + 1) av 4")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(ink)
                }
                .padding(.top, 16)

                HStack(spacing: 6) {
                    ForEach(0..<4) { index in
                        Capsule()
                            .fill(index < step.rawValue ? ink : (index == step.rawValue ? lime : ink.opacity(0.12)))
                            .frame(height: 4)
                    }
                }
                .padding(.top, 20)
                .accessibilityLabel("Steg \(step.rawValue + 1) av 4")

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if duress {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                    }
                    Text(duress ? "Burn Pin" : "Pinmönster")
                        .font(.system(size: 42, weight: .black))
                        .fontWidth(.condensed)
                        .tracking(-1)
                        .foregroundStyle(ink)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 48)

                HStack(spacing: 8) {
                    Image(systemName: flow.stage == .confirm ? "checkmark.circle.fill" : "circle.dotted")
                        .foregroundStyle(accent)
                    Text(flow.stage == .confirm ? "Rita samma mönster igen" : "Rita ditt mönster")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ink)
                }
                .padding(.top, 26)
                .accessibilityElement(children: .combine)

                GesturePad(style: .visible,
                           patternColor: accent,
                           showsClaimRings: false,
                           patternDotScale: 1.5,
                           judge: { (drawn: UnlockGesture?) -> GesturePad.Verdict? in
                               flow.refuses(drawn) ? .refused : .accepted
                           }) { drawn in
                    record(drawn, duress: duress)
                }
                .id(flow.padGeneration)
                .aspectRatio(1, contentMode: .fit)
                .background(Color(red: 0.94, green: 0.93, blue: 0.96))
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(ink.opacity(0.08), lineWidth: 1)
                }
                .padding(.top, 18)
                .accessibilityLabel(duress ? "Rita Burn Pin" : "Rita Pinmönster")

                Text(hint)
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.78, green: 0.12, blue: 0.30))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.top, 8)
                    .accessibilityHidden(hint.isEmpty)

                HStack(spacing: 12) {
                    if duress {
                        Button("Hoppa över") { skipDuress() }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Color(red: 1, green: 0.88, blue: 0.93), in: Capsule())
                            .foregroundStyle(Color(red: 0.62, green: 0.13, blue: 0.33))
                    }
                    Button { flow.restart(); hint = "" } label: {
                        Label("Börja om", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .background(Color(red: 0.86, green: 0.91, blue: 1), in: Capsule())
                    .foregroundStyle(Color(red: 0.10, green: 0.31, blue: 0.68))
                    .opacity(flow.canRestart ? 1 : 0)
                    .disabled(!flow.canRestart)
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(ink)
        .background(paper.ignoresSafeArea())
    }

    private func skipDuress() {
        flow.restart()
        hint = ""
        step = .profile
    }

    private func record(_ drawn: UnlockGesture?, duress: Bool) {
        switch flow.record(drawn) {
        case .tooShort:
            hint = "För kort. Banan måste röra minst \(UnlockGesture.minimumCells) punkter."
        case .advanced:
            hint = ""
        case .mismatch:
            hint = "Inte samma bana. Försök bekräfta igen, eller börja om."
        case .confirmed(let gesture):
            hint = ""
            if duress {
                guard gesture != unlockGesture else {
                    hint = "Burn Pin måste skilja sig från ditt Pinmönster."
                    return
                }
                duressGesture = gesture
                flow = GestureEnrollmentFlow(requiresCurrent: false)
                step = .profile
            } else {
                unlockGesture = gesture
                flow = GestureEnrollmentFlow(requiresCurrent: false)
                step = .duressGesture
            }
        case .wrongCurrent, .provenCurrent:
            // Det finns ingen gammal gest att bevisa under onboarding.
            break
        }
    }

    // MARK: Step 4

    private var profileStep: some View {
        let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
        let paper = Color(red: 0.98, green: 0.97, blue: 0.99)
        let lavender = Color(red: 0.91, green: 0.89, blue: 0.95)
        let lime = Color(red: 0.76, green: 0.99, blue: 0.16)

        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        RabbitWelcomeRabbit(monochrome: true)
                            .frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                        Text("RABBITNOTES")
                            .font(.system(.headline, design: .default, weight: .black))
                            .fontWidth(.condensed)
                        Spacer()
                        Text("4 av 4")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .padding(.top, 16)

                    HStack(spacing: 6) {
                        ForEach(0..<4) { index in
                            Capsule()
                                .fill(index == 3 ? lime : ink)
                                .frame(height: 4)
                        }
                    }
                    .padding(.top, 20)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Steg 4 av 4")

                    Text("DIN PROFIL")
                        .font(.system(size: 42, weight: .black))
                        .fontWidth(.condensed)
                        .tracking(-1)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 48)

                    Text("Allt här är frivilligt och ligger bara på enheten.")
                        .font(.body)
                        .foregroundStyle(ink.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)

                    AvatarCarousel(profiles: profiles)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                        .background(lavender, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .padding(.top, 28)

                    Text("VISNINGSNAMN")
                        .font(.caption.weight(.bold))
                        .tracking(1.3)
                        .foregroundStyle(ink.opacity(0.6))
                        .padding(.top, 30)

                    TextField("Välj ett namn (valfritt)", text: $alias)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(ink.opacity(0.12), lineWidth: 1)
                        }
                        .onChange(of: alias) { _, value in profiles.setAlias(value) }
                        .padding(.top, 10)

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Visa onlinestatus", isOn: Binding(
                            get: { profiles.profile.showsOnlineStatus },
                            set: { profiles.setShowsOnlineStatus($0) }
                        ))
                        .font(.body.weight(.semibold))
                        .tint(lime)
                        Text("Onlinestatus är avstängd som standard. Påslagen visar den för dina kontakter när du är aktiv.")
                            .font(.footnote)
                            .foregroundStyle(ink.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(ink.opacity(0.12), lineWidth: 1)
                    }
                    .padding(.top, 20)
                    .padding(.bottom, 28)
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)

            Button { finish() } label: {
                Label("Klar", systemImage: "checkmark")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(.plain)
            .background(lime, in: Capsule())
            .disabled(unlockGesture == nil)
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(paper)
        }
        .foregroundStyle(ink)
        .background(paper.ignoresSafeArea())
    }

    private func finish() {
        guard let unlockGesture else { return }
        profiles.setAlias(alias)
        guard lock.enroll(unlock: unlockGesture, duress: duressGesture) else {
            hint = "Gesten kunde inte sparas. Försök igen."
            step = .unlockGesture
            return
        }
        lock.completeOnboarding()
    }
}

/// The part of the profile that is identical in onboarding and in the settings tab, so the two can
/// never drift apart.
struct ProfileEditor: View {
    @ObservedObject var profiles: ProfileStore
    @Binding var alias: String
    var dark = false
    var showsAlias = true
    var showsPortrait = true
    var showsAvatarActions = true
    var showsCarousel = true
    var showsOnlineStatus = true

    @State private var picked: PhotosPickerItem?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 18) {
            if showsPortrait {
            AvatarView(avatar: profiles.profile.avatar,
                       initial: alias.isEmpty ? "?" : alias,
                       side: 96,
                       generation: profiles.avatarGeneration,
                       showsOnlineDot: profiles.profile.showsOnlineStatus)
            }

            if showsAvatarActions {
            HStack(spacing: 10) {
                PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                    Label("Egen bild", systemImage: "photo").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Button { profiles.shuffleAvatar() } label: {
                    Label("Slumpa", systemImage: "dice").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }

            }

            if showsAvatarActions, case .custom = profiles.profile.avatar {
                Button("Ta bort egen bild", role: .destructive) { profiles.removeCustomAvatar() }
                    .font(.footnote)
            }

            // ETAPP 17: rutnätet och remsan är ersatta av karusellen. Ett rutnät visar alla på en gång
            // och pekar inte ut något; karusellen har ett enda mittläge, och det är valet.
            if showsCarousel { AvatarCarousel(profiles: profiles, dark: dark) }

            if showsAlias {
                TextField("", text: $alias, prompt: Text("Visningsnamn (valfritt)"))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .onChange(of: alias) { _, value in profiles.setAlias(value) }
            }

            if showsOnlineStatus {
            Toggle("Visa onlinestatus", isOn: Binding(
                get: { profiles.profile.showsOnlineStatus },
                set: { profiles.setShowsOnlineStatus($0) }
            ))
            .tint(.green)

            Text("Onlinestatus är avstängd som standard. Påslagen visar den för dina kontakter när du är aktiv.")
                .font(.caption)
                .foregroundStyle(dark ? Color.white.opacity(0.5) : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            }

            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: picked) { _, item in Task { await load(item) } }
    }

    /// The picked picture is decoded and re-encoded before it is written, so no EXIF, GPS or maker
    /// note from the camera reaches the app container.
    private func load(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        guard let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty else {
            await MainActor.run { problem = "Bilden kunde inte läsas." }
            return
        }
        guard let stripped = AvatarImport.strippedJPEG(from: raw) else {
            await MainActor.run { problem = "Bildformatet stöds inte." }
            return
        }
        await MainActor.run {
            problem = profiles.storeStrippedAvatar(stripped) ? nil : "Bilden kunde inte sparas."
            picked = nil
        }
    }
}

private struct RabbitWelcomeView: View {
    let continueToGesture: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 46

    private let ink = Color(red: 0.102, green: 0.094, blue: 0.125)
    private let paper = Color(red: 0.980, green: 0.976, blue: 0.988)
    private let lime = Color(red: 0.761, green: 0.988, blue: 0.157)

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        RabbitWelcomeRabbit(monochrome: true)
                            .frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                        Text("RABBITNOTES")
                            .font(.system(.headline, design: .default, weight: .black))
                            .fontWidth(.condensed)
                        Spacer(minLength: 12)
                        Text("1 av 4")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(ink.opacity(0.65))
                    }
                    .padding(.top, 14)

                    HStack(spacing: 6) {
                        ForEach(0..<4) { index in
                            Capsule()
                                .fill(index == 0 ? lime : ink.opacity(0.12))
                                .frame(height: 4)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Steg 1 av 4")
                    .padding(.top, 20)

                    RabbitWelcomeArtwork()
                        .frame(height: min(356, max(210, geometry.size.height * 0.49)))
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .accessibilityHidden(true)
                        .padding(.top, 32)

                    Text("LÅS UPP MED\nEN GEST.")
                        .font(.system(size: titleSize, weight: .black))
                        .fontWidth(.condensed)
                        .tracking(-1)
                        .lineSpacing(-2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 30)

                    Text("Du väljer ett mönster som öppnar Rabbitnotes på din iPhone.")
                        .font(.body)
                        .foregroundStyle(ink.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .foregroundStyle(ink)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: continueToGesture) {
                HStack(spacing: 12) {
                    Text("Välj upplåsningsgest")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.right")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 24)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(lime)
            .foregroundStyle(ink)
            .accessibilityHint("Fortsätt till att välja ditt upplåsningsmönster.")
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(paper)
        }
        .background(paper.ignoresSafeArea())
    }
}

private struct RabbitWelcomeArtwork: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.102, green: 0.094, blue: 0.125)
                Canvas { context, size in
                    var dots = Path()
                    for x in stride(from: CGFloat(28), to: size.width - 20, by: 15) {
                        for y in stride(from: CGFloat(28), to: size.height - 20, by: 15) {
                            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.2, height: 1.2))
                        }
                    }
                    context.fill(dots, with: .color(.white.opacity(0.17)))
                    var marks = Path()
                    for x in [CGFloat(18), size.width - 18] {
                        for y in [CGFloat(20), size.height - 20] {
                            marks.move(to: CGPoint(x: x - 3, y: y))
                            marks.addLine(to: CGPoint(x: x + 3, y: y))
                            marks.move(to: CGPoint(x: x, y: y - 3))
                            marks.addLine(to: CGPoint(x: x, y: y + 3))
                        }
                    }
                    context.stroke(marks, with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                }
                RabbitWelcomeRabbit()
                    .frame(width: min(geometry.size.width, geometry.size.height) * 0.84,
                           height: min(geometry.size.width, geometry.size.height) * 0.84)
                    .rotationEffect(.degrees(-3))
            }
        }
    }
}

/// Normalized vector facets keep the illustration sharp at every display size.
private struct RabbitWelcomeRabbit: View {
    var monochrome = false

    private struct Facet {
        let color: UInt32
        let points: [CGPoint]
    }

    private static let facets: [Facet] = [
        Facet(color: 0xCCFF43, points: [CGPoint(x: 19, y: 55), CGPoint(x: 36, y: 40), CGPoint(x: 54, y: 53), CGPoint(x: 41, y: 72)]),
        Facet(color: 0xA5CE44, points: [CGPoint(x: 19, y: 55), CGPoint(x: 41, y: 72), CGPoint(x: 14, y: 76)]),
        Facet(color: 0x729638, points: [CGPoint(x: 36, y: 40), CGPoint(x: 61, y: 35), CGPoint(x: 54, y: 53)]),
        Facet(color: 0xDDFF81, points: [CGPoint(x: 61, y: 35), CGPoint(x: 79, y: 33), CGPoint(x: 73, y: 48), CGPoint(x: 54, y: 53)]),
        Facet(color: 0xA7CA53, points: [CGPoint(x: 61, y: 35), CGPoint(x: 53, y: 4), CGPoint(x: 69, y: 29)]),
        Facet(color: 0x749937, points: [CGPoint(x: 69, y: 29), CGPoint(x: 73, y: 0), CGPoint(x: 79, y: 33), CGPoint(x: 61, y: 35)]),
        Facet(color: 0xBDEE52, points: [CGPoint(x: 79, y: 33), CGPoint(x: 92, y: 44), CGPoint(x: 73, y: 48)]),
        Facet(color: 0xDBFF78, points: [CGPoint(x: 54, y: 53), CGPoint(x: 73, y: 48), CGPoint(x: 64, y: 64), CGPoint(x: 41, y: 72)]),
        Facet(color: 0x92BB42, points: [CGPoint(x: 41, y: 72), CGPoint(x: 64, y: 64), CGPoint(x: 69, y: 75), CGPoint(x: 53, y: 69)]),
        Facet(color: 0xB5E34C, points: [CGPoint(x: 41, y: 72), CGPoint(x: 28, y: 82), CGPoint(x: 8, y: 82), CGPoint(x: 14, y: 76)]),
        Facet(color: 0x719034, points: [CGPoint(x: 19, y: 55), CGPoint(x: 10, y: 56), CGPoint(x: 14, y: 64)]),
        Facet(color: 0xDAFF7B, points: [CGPoint(x: 73, y: 48), CGPoint(x: 84, y: 51), CGPoint(x: 92, y: 44)])
    ]

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 100
            let origin = CGPoint(x: (size.width - 100 * scale) / 2,
                                 y: (size.height - 82 * scale) / 2)
            for facet in Self.facets {
                var path = Path()
                for (index, point) in facet.points.enumerated() {
                    let mapped = CGPoint(x: origin.x + point.x * scale,
                                         y: origin.y + point.y * scale)
                    if index == 0 {
                        path.move(to: mapped)
                    } else {
                        path.addLine(to: mapped)
                    }
                }
                path.closeSubpath()
                let color = monochrome
                    ? Color(red: 0.102, green: 0.094, blue: 0.125)
                    : Color(red: Double((facet.color >> 16) & 255) / 255,
                            green: Double((facet.color >> 8) & 255) / 255,
                            blue: Double(facet.color & 255) / 255)
                context.fill(path, with: .color(color))
            }
        }
    }
}
