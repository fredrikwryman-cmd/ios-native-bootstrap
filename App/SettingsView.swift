import SwiftUI
import UIKit

/// Flik 4. Everything that decides how the app behaves when it is attacked, in one place.
struct SettingsDetailsView: View {
    @ObservedObject var bridge: StudioBridge
    @ObservedObject var lock: StealthLock = .shared
    @ObservedObject var profiles: ProfileStore = .shared
    @Environment(\.dismiss) private var dismiss
    @State private var changing: GestureKind?
    @State private var banner: String?

    enum GestureKind: Int, Identifiable {
        case unlock, duress
        var id: Int { rawValue }
        var title: String { self == .unlock ? "Ny upplåsningsgest" : "Ny nödgest" }
    }

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let canvas = Color(red: 0.98, green: 0.97, blue: 0.99)
    private let lime = Color(red: 0.74, green: 0.99, blue: 0.09)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                Text("INSTÄLLNINGAR")
                    .font(.system(size: 39, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
                    .foregroundStyle(ink)

                VStack(spacing: 13) {
                    AvatarCarousel(profiles: profiles)
                    Divider()
                    Toggle("Visa onlinestatus", isOn: Binding(
                        get: { profiles.profile.showsOnlineStatus },
                        set: { profiles.setShowsOnlineStatus($0) }
                    ))
                    .tint(lime)
                    .font(.system(size: 16, weight: .medium))
                }
                .padding(16)
                .background(.white, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(ink.opacity(0.12)))

                Text("Dina kontakter kan se när du är aktiv.")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.top, -10)

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("LÅS OCH NÖDGEST")
                    VStack(spacing: 0) {
                        settingAction("Byt upplåsningsgest", icon: "hand.draw") { changing = .unlock }
                        Divider()
                        settingAction("Byt nödgest", icon: "exclamationmark.triangle") { changing = .duress }
                        Divider()
                        settingAction("Lås appen nu", icon: "lock") { lock.lock() }
                    }
                    .padding(.horizontal, 16)
                    .background(.white, in: RoundedRectangle(cornerRadius: 19))
                    .overlay(RoundedRectangle(cornerRadius: 19).stroke(ink.opacity(0.12)))

                    Text("Nödgesten öppnar appen och raderar innehållet utan att visa det på skärmen.")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.top, 5)
                }

                if lock.needsGestureReenrollment {
                    Button("Rita ny upplåsningsgest för 3×3-rutnätet") { changing = .unlock }
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("SJÄLVFÖRSTÖRANDE MEDDELANDEN")
                    defaultBurnRow
                }

                if let banner {
                    Text(banner).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $changing) { kind in
            GestureChangeView(kind: kind) { banner = "\(kind.title) sparad." }
        }
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Label("Tillbaka", systemImage: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ink)
            }
            .accessibilityLabel("Tillbaka")
            Spacer()
            BurnButton()
        }
        .padding(.bottom, 16)
    }

    private var defaultBurnRow: some View {
        Menu {
            ForEach(BurnAfterReading.allCases) { option in
                Button(option.title) { profiles.setDefaultBurn(option) }
            }
        } label: {
            HStack {
                Label("Standardtid", systemImage: "clock")
                    .fontWeight(.medium)
                Spacer()
                Text(profiles.profile.defaultBurn.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(ink)
            .font(.system(size: 15))
            .padding(17)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(ink.opacity(0.12)))
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
    }

    private func settingAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 19)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(ink)
            .frame(minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ConnectionSettingsView: View {
    @ObservedObject private var profiles: ProfileStore = .shared
    @ObservedObject private var tor: TorTransportManager = .shared
    @ObservedObject private var cover: CoverTrafficController = .shared
    @Environment(\.dismiss) private var dismiss

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let canvas = Color(red: 0.98, green: 0.97, blue: 0.99)
    private let lime = Color(red: 0.74, green: 0.99, blue: 0.09)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                HStack {
                    Button { dismiss() } label: {
                        Label("RABBITNOTES", systemImage: "hare")
                            .font(.system(size: 19, weight: .black, design: .rounded))
                            .foregroundStyle(ink)
                    }
                    Spacer()
                    BurnButton()
                }
                .padding(.bottom, 5)

                VStack(alignment: .leading, spacing: 8) {
                    sectionHeading("INSTÄLLNINGAR")
                    Text("ANSLUTNING")
                        .font(.system(size: 40, weight: .black, design: .rounded))
                        .foregroundStyle(ink)
                }

                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Circle().fill(tor.state.isConnected ? lime : .orange).frame(width: 8, height: 8)
                        Text("TOR-KRETS").font(.system(size: 11, weight: .bold)).foregroundStyle(lime)
                        Spacer()
                        Text("\(torPercent) %").font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
                    }
                    Text(tor.state.isConnected ? "Ansluten via Tor" : tor.state.statusText)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white)
                    HStack(spacing: 0) {
                        ForEach(0..<4) { step in
                            Circle()
                                .fill(torPercent >= step * 33 ? lime : Color.white.opacity(0.25))
                                .frame(width: 8, height: 8)
                            if step < 3 {
                                Rectangle().fill(lime.opacity(0.75)).frame(height: 1)
                            }
                        }
                    }
                    Button { tor.requestNewCircuit() } label: {
                        Label("Ny Tor-krets", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }
                .padding(19)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ink, in: RoundedRectangle(cornerRadius: 21))

                Text("Trafik skickas först när kretsen är klar.")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.top, -13)

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("UTSEENDE")
                    Picker("Utseende", selection: Binding(
                        get: { profiles.profile.appTheme },
                        set: { profiles.setTheme($0) }
                    )) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("SKYDDSTRAFIK")
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Konstant brusflöde", isOn: Binding(
                            get: { profiles.profile.usesCoverTraffic },
                            set: { on in
                                profiles.setCoverTraffic(on)
                                cover.setEnabled(on)
                            }
                        ))
                        .tint(lime)
                        .font(.system(size: 16, weight: .medium))
                        Text("Skickar tomma kuvert med varierande intervall. Använder extra data och batteri.")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white, in: RoundedRectangle(cornerRadius: 19))
                    .overlay(RoundedRectangle(cornerRadius: 19).stroke(ink.opacity(0.12)))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("SJÄLVFÖRSTÖRANDE MEDDELANDEN")
                    Menu {
                        ForEach(BurnAfterReading.allCases) { option in
                            Button(option.title) { profiles.setDefaultBurn(option) }
                        }
                    } label: {
                        HStack {
                            Label("Standardtid", systemImage: "clock").fontWeight(.medium)
                            Spacer()
                            Text(profiles.profile.defaultBurn.title).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(ink)
                        .font(.system(size: 15))
                        .padding(17)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(ink.opacity(0.12)))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var torPercent: Int {
        switch tor.state {
        case .connected: return 100
        case .bootstrapping(let progress): return progress
        case .disconnected, .error: return 0
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
    }
}

/// Records a replacement gesture. The old pair is only overwritten once the new gesture has been drawn
/// twice the same way, so a half-finished change cannot lock the user out.
struct GestureChangeView: View {
    let kind: SettingsDetailsView.GestureKind
    var onSaved: () -> Void

    @ObservedObject private var lock: StealthLock = .shared
    @Environment(\.dismiss) private var dismiss
    @State private var hint = ""
    /// ETAPP 18: samma tvastegsflode som onboarding kor, och av samma skal: steg 2 maste bli ritat pa en
    /// tom yta. ETAPP 17: det finns inget att bevisa nar gesten pa filen ritades pa ett rutnat som inte
    /// finns langre, eller nar ingen gest ar inspelad alls, sa da hoppas beviset over.
    @State private var flow = GestureEnrollmentFlow(requiresCurrent: true)

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text(flow.title)
                    .font(.headline).multilineTextAlignment(.center)
                GesturePad(style: .visible,
                           judge: { (drawn: UnlockGesture?) -> GesturePad.Verdict? in
                               // ETAPP 18b: rött på fel bekräftelse, och rött på fel nuvarande gest.
                               flow.refuses(drawn, currentMatches: { lock.verifiesUnlockGesture($0) })
                                   ? GesturePad.Verdict.refused : GesturePad.Verdict.accepted
                           }) { handle($0) }
                    .id(flow.padGeneration)
                    .aspectRatio(1, contentMode: .fit)
                    .background(Color.black.opacity(0.9))
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text(hint).font(.footnote).foregroundStyle(.orange).frame(height: 18)
                if flow.canRestart {
                    Button("Börja om") { flow.restart(); hint = "" }
                        .buttonStyle(.bordered).tint(.gray)
                }
                Spacer()
            }
            .padding(20)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } } }
            .onAppear { flow = GestureEnrollmentFlow(requiresCurrent: lock.isEnrolled) }
        }
    }

    private func handle(_ drawn: UnlockGesture?) {
        switch flow.record(drawn, currentMatches: { lock.verifiesUnlockGesture($0) }) {
        case .tooShort:
            hint = "För kort bana."
        case .wrongCurrent:
            hint = "Fel gest."
        case .provenCurrent, .advanced:
            hint = ""
        case .mismatch:
            hint = "Inte samma bana. Försök bekräfta igen, eller börja om."
        case .confirmed(let gesture):
            switch kind {
            case .unlock:
                guard lock.replaceUnlockGesture(gesture) else {
                    hint = "Den nya gesten är samma som nödgesten."
                    return
                }
            case .duress:
                guard lock.replaceDuressGesture(gesture) else {
                    hint = "Nödgesten måste skilja sig från upplåsningsgesten."
                    return
                }
            }
            hint = ""
            onSaved()
            dismiss()
        }
    }
}



// The Security screen is the Settings tab. Its own content scrolls while the system TabView
// keeps the same footer in place on every tab, including screens designed later.
struct SettingsView: View {
    @ObservedObject var bridge: StudioBridge
    @ObservedObject private var identity: IdentityManager = .shared
    @ObservedObject private var tor: TorTransportManager = .shared
    @State private var rotateWarning = false

    private let ink = Color(red: 0.10, green: 0.09, blue: 0.13)
    private let canvas = Color(red: 0.98, green: 0.97, blue: 0.99)
    private let lime = Color(red: 0.74, green: 0.99, blue: 0.09)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack {
                        Text("♧  RABBITNOTES").font(.system(size: 19, weight: .black, design: .rounded))
                        Spacer()
                        BurnButton()
                    }
                    .padding(.bottom, 8)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("INSTÄLLNINGAR").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                        Text("SÄKERHET").font(.system(size: 42, weight: .black, design: .rounded)).foregroundStyle(ink)
                    }

                    VStack(alignment: .leading, spacing: 19) {
                        Label("NYCKELUTBYTE", systemImage: "checkmark.shield")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        Text(PostQuantumKEM.isAvailable ? "X25519 + ML-KEM-768" : "Endast X25519")
                            .font(.system(size: 24, weight: .medium)).foregroundStyle(ink)
                        Text(PostQuantumKEM.isAvailable
                             ? "Nya parningar kombinerar båda. Motparten måste också ha ML-KEM."
                             : "ML-KEM kräver iOS 26. Nya parningar använder X25519 på den här enheten.")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(19)
                    .background(Color(red: 0.90, green: 0.88, blue: 0.95), in: RoundedRectangle(cornerRadius: 21))

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeading("ENHETSNYCKLAR")
                        VStack(alignment: .leading, spacing: 15) {
                            Text("Ditt säkerhetsnummer byts. Alla kontakter måste verifiera dig på nytt.")
                                .font(.system(size: 15)).foregroundStyle(.secondary)
                            Divider()
                            Button { rotateWarning = true } label: {
                                HStack {
                                    Label("Rotera enhetsnycklar", systemImage: "key.horizontal")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color(red: 0.66, green: 0.18, blue: 0.31))
                            }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white, in: RoundedRectangle(cornerRadius: 19))
                        .overlay(RoundedRectangle(cornerRadius: 19).stroke(Color.black.opacity(0.10)))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeading("RÖSTSKYDD")
                        NavigationLink { VoiceStudioView(bridge: bridge) } label: {
                            HStack {
                                Label("Röstskyddsstudio", systemImage: "waveform")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ink)
                            .padding(18)
                            .background(.white, in: RoundedRectangle(cornerRadius: 19))
                            .overlay(RoundedRectangle(cornerRadius: 19).stroke(Color.black.opacity(0.10)))
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeading("KOMMANDE")
                        VStack(alignment: .leading, spacing: 8) {
                            Text("AI-avatargenerator").font(.system(size: 16, weight: .medium))
                            Text("Ännu inte tillgänglig.").font(.system(size: 14))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(Color(red: 0.93, green: 0.92, blue: 0.94), in: RoundedRectangle(cornerRadius: 19))
                    }

                    NavigationLink { SettingsDetailsView(bridge: bridge) } label: {
                        HStack {
                            Text("Profil och applås")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)

                    NavigationLink { ConnectionSettingsView() } label: {
                        HStack {
                            Text("Anslutning och utseende")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 150)
            }
            .background(canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .alert("Rotera enhetsnycklar?", isPresented: $rotateWarning) {
                Button("Avbryt", role: .cancel) {}
                Button("Rotera", role: .destructive) {
                    identity.burnIdentity()
                    tor.requestNewCircuit()
                    bridge.pushIdentityState()
                }
            } message: {
                Text("Dina gamla nycklar raderas. Befintliga kontakter kan inte längre skriva till dig förrän ni bytt inbjudan igen.")
            }
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
    }
}

