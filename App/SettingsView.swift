import SwiftUI
import UIKit

/// Flik 4. Everything that decides how the app behaves when it is attacked, in one place.
struct SettingsView: View {
    @ObservedObject var bridge: StudioBridge
    @ObservedObject var lock: StealthLock = .shared
    @ObservedObject var profiles: ProfileStore = .shared
    @ObservedObject var tor: TorTransportManager = .shared
    @ObservedObject var identity: IdentityManager = .shared

    @State private var alias = ""
    @State private var changing: GestureKind?
    @State private var rotateWarning = false
    @State private var banner: String?

    enum GestureKind: Int, Identifiable {
        case unlock, duress
        var id: Int { rawValue }
        var title: String { self == .unlock ? "Ny upplåsningsgest" : "Ny nödgest" }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let banner {
                    Section { Label(banner, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }

                Section("Profil") {
                    ProfileEditor(profiles: profiles, alias: $alias)
                        .padding(.vertical, 6)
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
                    Text("Gäller nya kontakter. Varje kontakt kan ha en egen tid på sitt kontaktkort.")
                }

                Section {
                    HStack {
                        Circle().fill(tor.state.isConnected ? Color.green : Color.orange).frame(width: 9, height: 9)
                        Text(tor.state.statusText).font(.subheadline)
                        Spacer()
                        Text("\(torPercent) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(torPercent), total: 100).tint(.green)
                    Button { tor.requestNewCircuit(); banner = "Ny Tor-krets begärd." } label: {
                        Label("Ny Tor-krets", systemImage: "arrow.triangle.2.circlepath")
                    }
                } header: {
                    Text("Tor-krets")
                } footer: {
                    Text("Ingen trafik går ut förrän kretsen är klar. Appen faller aldrig tillbaka på en direkt anslutning.")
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
                    Text("Förberedd plats. Generatorn ska skapa en avatar lokalt på enheten, utan att bilden lämnar telefonen. Inget är byggt ännu.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text("Kommande")
                }
            }
            .navigationTitle("Inställningar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { BurnButton() } }
            .onAppear { alias = profiles.profile.alias }
            .sheet(item: $changing) { kind in
                GestureChangeView(kind: kind) { banner = "\(kind.title) sparad." }
            }
            .alert("Rotera enhetsnycklar?", isPresented: $rotateWarning) {
                Button("Avbryt", role: .cancel) {}
                Button("Rotera", role: .destructive) {
                    identity.burnIdentity()
                    tor.requestNewCircuit()
                    bridge.pushIdentityState()
                    banner = "Nya enhetsnycklar skapade."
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
}

/// Records a replacement gesture. The old pair is only overwritten once the new gesture has been drawn
/// twice the same way, so a half-finished change cannot lock the user out.
struct GestureChangeView: View {
    let kind: SettingsView.GestureKind
    var onSaved: () -> Void

    @ObservedObject private var lock: StealthLock = .shared
    @Environment(\.dismiss) private var dismiss
    @State private var firstDraw: UnlockGesture?
    @State private var hint = ""
    @State private var stage: Stage = .verifyCurrent

    /// Changing either gesture starts by proving you know the current one.
    enum Stage { case verifyCurrent, draw }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text(stage == .verifyCurrent ? "Rita din nuvarande upplåsningsgest" : "Rita den nya gesten två gånger")
                    .font(.headline).multilineTextAlignment(.center)
                GesturePad(style: .visible) { handle($0) }
                    .aspectRatio(1, contentMode: .fit)
                    .background(Color.black.opacity(0.9))
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text(hint).font(.footnote).foregroundStyle(.orange).frame(height: 18)
                Spacer()
            }
            .padding(20)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } } }
        }
    }

    private func handle(_ drawn: UnlockGesture?) {
        guard let drawn else { hint = "För kort bana."; return }
        if stage == .verifyCurrent {
            guard lock.verifiesUnlockGesture(drawn) else { hint = "Fel gest."; return }
            stage = .draw
            hint = ""
            return
        }
        guard let first = firstDraw else { firstDraw = drawn; hint = ""; return }
        guard first == drawn else { firstDraw = nil; hint = "Banorna var inte lika. Börja om."; return }
        firstDraw = nil
        switch kind {
        case .unlock:
            guard lock.replaceUnlockGesture(drawn) else { hint = "Den nya gesten är samma som nödgesten."; return }
        case .duress:
            guard lock.replaceDuressGesture(drawn) else { hint = "Nödgesten måste skilja sig från upplåsningsgesten."; return }
        }
        onSaved()
        dismiss()
    }
}
