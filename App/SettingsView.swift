import SwiftUI
import UIKit

/// Flik 4. Everything that decides how the app behaves when it is attacked, in one place.
struct SettingsDetailsView: View {
    @ObservedObject var bridge: StudioBridge
    @ObservedObject var lock: StealthLock = .shared
    @ObservedObject var profiles: ProfileStore = .shared
    @ObservedObject var tor: TorTransportManager = .shared
    @ObservedObject var identity: IdentityManager = .shared
    @ObservedObject var cover: CoverTrafficController = .shared

    @State private var alias = ""
    @State private var changing: GestureKind?
    @State private var rotateWarning = false
    @State private var banner: String?
    @State private var bannerGeneration = 0

    enum GestureKind: Int, Identifiable {
        case unlock, duress
        var id: Int { rawValue }
        var title: String { self == .unlock ? "Ny upplåsningsgest" : "Ny nödgest" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Profil") {
                    ProfileEditor(profiles: profiles, alias: $alias, showsAlias: false, showsPortrait: false, showsAvatarActions: false)
                        .padding(.vertical, 6)
                }

                // ETAPP 17: mönsterlåset gick från 4x4 till 3x3. En gest som ritades på det gamla
                // rutnätet går inte att rita om på det nya, så appen säger det rakt ut i stället för att
                // stå låst bakom ett lås utan nyckel.
                if lock.needsGestureReenrollment {
                    Section {
                        Label("Rutnätet är nytt: 3x3 i stället för 4x4. Din gamla gest går inte att rita om. Rita en ny nu, så är appen skyddad igen.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Button { changing = .unlock } label: { Label("Rita ny upplåsningsgest", systemImage: "hand.draw") }
                    } header: {
                        Text("Mönsterlåset måste ritas om")
                    }
                }

                Section {
                    Button { changing = .unlock } label: { Label("Byt upplåsningsgest", systemImage: "hand.draw") }
                    Button { changing = .duress } label: { Label("Byt nödgest", systemImage: "exclamationmark.triangle") }
                    Button { lock.lock() } label: { Label("Lås appen nu", systemImage: "lock.fill") }
                } header: {
                    Text("Lås och nödgest")
                } footer: {
                    Text("Nödgesten öppnar appen precis som den vanliga gesten och raderar samtidigt allt, utan att visa något.")
                }

                Section {
                    Picker("Standardtid", selection: Binding(
                        get: { profiles.profile.defaultBurn },
                        set: { profiles.setDefaultBurn($0) }
                    )) {
                        ForEach(BurnAfterReading.allCases) { option in Text(option.title).tag(option) }
                    }
                } header: {
                    Text("Självförstörande meddelanden")
                } footer: {
                    Text("Gäller nya kontakter. Varje kontakt kan ha ett eget val.")
                }

                Section {
                    HStack {
                        Circle().fill(tor.state.isConnected ? Color.green : Color.orange).frame(width: 9, height: 9)
                        Text(tor.state.statusText).font(.subheadline)
                        Spacer()
                        Text("\(torPercent) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(torPercent), total: 100).tint(.green)
                    Button { tor.requestNewCircuit(); showBanner("Ny Tor-krets begärd.") } label: {
                        Label("Ny Tor-krets", systemImage: "arrow.triangle.2.circlepath")
                    }
                } header: {
                    Text("Tor-krets")
                } footer: {
                    Text("Ingen trafik går ut förrän kretsen är klar. Appen faller aldrig tillbaka på en direkt anslutning.")
                }

                // ETAPP 16: temat. Ljust är standard; "Följ iOS" finns för den som hellre låter systemet
                // bestämma, men är inte standard, eftersom en app som byter utseende av sig själv är en
                // app vars utseende användaren inte valt.
                Section {
                    Picker("Tema", selection: Binding(get: { profiles.profile.appTheme },
                                                      set: { profiles.setTheme($0) })) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Utseende")
                } footer: {
                    Text("Gäller hela appen.")
                }

                // ETAPP 15: cover traffic. The switch is the user's; the pauses are not, and the status
                // line says which of the two is keeping it quiet so the switch never lies about what is
                // happening on the wire.
                Section {
                    Toggle(isOn: Binding(get: { profiles.profile.usesCoverTraffic },
                                         set: { on in
                                             profiles.setCoverTraffic(on)
                                             cover.setEnabled(on)
                                         })) {
                        Text("Konstant brusflöde")
                    }
                    HStack {
                        Circle().fill(cover.isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 9, height: 9)
                        Text(cover.conditions.statusText).font(.subheadline)
                        Spacer()
                        if cover.sentCount > 0 {
                            Text("\(cover.sentCount) attrapper").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Cover Traffic")
                } footer: {
                    Text("Skickar tomma kuvert med varierande intervall så att tidpunkten för riktiga meddelanden blir svårare att se. Utan kontakter används en decoy-kö. Pausas vid lås, bakgrund eller tappad Tor-krets. Förbrukar data och batteri.")
                }

                // ETAPP 15: what the key exchange actually is on this device, not what it would be on a
                // newer one. Said plainly, because a security claim that is only true on some phones is
                // worse than no claim at all.
                Section {
                    HStack {
                        Image(systemName: PostQuantumKEM.isAvailable ? "lock.shield.fill" : "lock.shield")
                            .foregroundStyle(PostQuantumKEM.isAvailable ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PostQuantumKEM.isAvailable ? "X25519 + ML-KEM-768" : "Endast X25519")
                                .font(.subheadline)
                            Text(PostQuantumKEM.isAvailable
                                 ? "Nya parningar kombinerar båda. Motparten måste också ha ML-KEM."
                                 : "ML-KEM kräver iOS 26. Nya parningar blir klassiska på den här enheten.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Nyckelutbyte")
                } footer: {
                    Text("Nya parningar använder båda algoritmerna när båda enheter stöder ML-KEM. Det försvårar framtida kvantdekryptering; äldre parningar behåller sitt nuvarande skydd.")
                }

                Section {
                    Text("Ditt säkerhetsnummer byts när du roterar nycklarna. Alla kontakter måste verifiera dig på nytt.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(role: .destructive) { rotateWarning = true } label: {
                        Label("Rotera enhetsnycklar", systemImage: "key.horizontal")
                    }
                } header: {
                    Text("Nycklar")
                }

                Section("Röstskydd") {
                    NavigationLink { VoiceStudioView(bridge: bridge) } label: {
                        Label("Röstskyddsstudio", systemImage: "waveform")
                    }
                }

                Section {
                    Label("AI-avatargenerator", systemImage: "sparkles")
                        .foregroundStyle(.secondary)
                    Text("Avatargeneratorn är inte byggd ännu. Bilderna ska stanna på enheten.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text("Kommande")
                }
            }
            .navigationTitle("Inställningar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { BurnButton() } }
            .safeAreaInset(edge: .bottom) {
                if let banner {
                    Label(banner, systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: banner)
            .onAppear { alias = profiles.profile.alias }
            .sheet(item: $changing) { kind in
                GestureChangeView(kind: kind) { showBanner("\(kind.title) sparad.") }
            }
            .alert("Rotera enhetsnycklar?", isPresented: $rotateWarning) {
                Button("Avbryt", role: .cancel) {}
                Button("Rotera", role: .destructive) {
                    identity.burnIdentity()
                    tor.requestNewCircuit()
                    bridge.pushIdentityState()
                    showBanner("Nya enhetsnycklar skapade.")
                }
            } message: {
                Text("Dina gamla nycklar raderas. Befintliga kontakter kan inte längre skriva till dig förrän ni bytt inbjudan igen.")
            }
        }
    }

    private var torPercent: Int {
        switch tor.state {
        case .connected: return 100
        case .bootstrapping(let progress): return progress
        case .disconnected, .error: return 0
        }
    }

    private func showBanner(_ message: String) {
        bannerGeneration += 1
        let generation = bannerGeneration
        banner = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            guard bannerGeneration == generation else { return }
            banner = nil
        }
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

                    // Existing settings remain reachable until their dedicated screens are designed.
                    NavigationLink { SettingsDetailsView(bridge: bridge) } label: {
                        HStack {
                            Text("Fler inställningar")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 24)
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
