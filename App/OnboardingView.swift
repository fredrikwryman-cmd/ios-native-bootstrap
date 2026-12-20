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
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                progressBar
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
        .preferredColorScheme(.dark)
        .onAppear { alias = profiles.profile.alias }
    }

    private var progressBar: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? Color.green : Color.white.opacity(0.18))
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .accessibilityLabel("Steg \(step.rawValue + 1) av \(Step.allCases.count)")
    }

    // MARK: Step 1

    private var intro: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer(minLength: 0)
            Image(systemName: "lock.shield.fill").font(.system(size: 46)).foregroundStyle(.green)
            Text("Inget konto. Ingen adress.").font(.largeTitle.bold()).foregroundStyle(.white)
            Text("""
            Appen har inget konto och frågar aldrig efter ett telefonnummer eller en e-postadress. \
            Din identitet är ett nyckelpar som bara finns på den här enheten.

            All trafik går genom Tor till en dold tjänst, så servern ser aldrig din IP-adress. \
            Meddelanden krypteras och dekrypteras bara på enheterna, med en ny nyckel per meddelande.

            Nu väljer du gesten som öppnar appen. Den lagras aldrig som den ritas.
            """)
            .font(.body).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { step = .unlockGesture } label: {
                Text("Välj upplåsningsgest").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.green).controlSize(.large)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 32)
    }

    // MARK: Steps 2 and 3

    private func gestureStep(duress: Bool) -> some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Text(duress ? "Nödgest (valfri)" : "Hemlig upplåsningsgest")
                    .font(.title2.bold()).foregroundStyle(.white)
                // ETAPP 18: rubriken säger vilket av de två dragen som efterfrågas just nu. Att stå
                // framför en tom ruta och läsa "rita samma bana två gånger" säger ingenting om var i
                // de två man är.
                Text(flow.title)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if duress {
                    Text("Den här gesten öppnar appen och raderar allt, tyst. Hoppa över om du inte vill ha en.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.52))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 18)

            // ETAPP 17: här ÄR omdömet poängen. Den som spelar in ett mönster ska se att det togs
            // emot, och se att ett för kort mönster inte gjorde det.
            GesturePad(style: .visible,
                       judge: { (drawn: UnlockGesture?) -> GesturePad.Verdict? in
                           // ETAPP 18b: ett bekräftelsedrag som inte stämmer besvaras i rött, inte i
                           // grönt. Grön bekräftelse på fel bana är det enda svar som faktiskt
                           // vilseleder: den som ser grönt tror att mönstret är sparat.
                           flow.refuses(drawn) ? GesturePad.Verdict.refused : GesturePad.Verdict.accepted
                       }) { drawn in
                record(drawn, duress: duress)
            }
                // ETAPP 18: ny identitet varje gång ytan ska vara tom, så steg 2 börjar på en pad utan
                // kvarvarande punkter, utan omdöme och utan frysning.
                .id(flow.padGeneration)
                .aspectRatio(1, contentMode: .fit)
                .background(Color.white.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(.horizontal, 26)

            Text(hint.isEmpty ? stepHint : hint)
                .font(.footnote)
                .foregroundStyle(hint.isEmpty ? Color.white.opacity(0.6) : Color.orange)
                .frame(height: 20)

            HStack(spacing: 12) {
                if duress {
                    Button("Hoppa över") { skipDuress() }
                        .buttonStyle(.bordered).tint(.gray).controlSize(.large)
                }
                if flow.canRestart {
                    Button("Börja om") { flow.restart(); hint = "" }
                        .buttonStyle(.bordered).tint(.gray).controlSize(.large)
                }
            }
            .frame(height: 50)
            .padding(.bottom, 26)
        }
        .padding(.horizontal, 10)
    }

    /// Vad som står under rutan i respektive steg, när inget fel står där i stället.
    private var stepHint: String {
        flow.stage == .confirm ? "Rita den en gång till." : "Rita en bana över minst \(UnlockGesture.minimumCells) punkter."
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
                    hint = "Nödgesten måste skilja sig från upplåsningsgesten."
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
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    Text("Din profil").font(.title2.bold()).foregroundStyle(.white).padding(.top, 20)
                    Text("Allt här är frivilligt och ligger bara på enheten.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.65))
                    ProfileEditor(profiles: profiles, alias: $alias, dark: true)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            Button { finish() } label: {
                Text("Klar").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.green).controlSize(.large)
            .disabled(unlockGesture == nil)
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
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

            if case .custom = profiles.profile.avatar {
                Button("Ta bort egen bild", role: .destructive) { profiles.removeCustomAvatar() }
                    .font(.footnote)
            }

            // ETAPP 17: rutnätet och remsan är ersatta av karusellen. Ett rutnät visar alla på en gång
            // och pekar inte ut något; karusellen har ett enda mittläge, och det är valet.
            AvatarCarousel(profiles: profiles, dark: dark)

            if showsAlias {
                TextField("", text: $alias, prompt: Text("Visningsnamn (valfritt)"))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .onChange(of: alias) { _, value in profiles.setAlias(value) }
            }

            Toggle("Visa onlinestatus", isOn: Binding(
                get: { profiles.profile.showsOnlineStatus },
                set: { profiles.setShowsOnlineStatus($0) }
            ))
            .tint(.green)

            Text("Onlinestatus är avstängd som standard. Påslagen visar den för dina kontakter när du är aktiv.")
                .font(.caption)
                .foregroundStyle(dark ? Color.white.opacity(0.5) : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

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
