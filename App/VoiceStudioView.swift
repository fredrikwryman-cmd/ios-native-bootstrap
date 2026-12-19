import SwiftUI
import UIKit

/// Röstskyddsstudio. Record a short test phrase, hear it back through a chosen voice profile, and
/// discard it. Nothing is sent and nothing is written to disk: the clip lives in RAM and is zeroized
/// when the screen goes away, when the app is backgrounded, and when the lock closes.
struct VoiceStudioView: View {
    @ObservedObject var bridge: StudioBridge
    /// Opened as a sheet from the chat's voice panel, and pushed from the settings tab.
    var presentedAsSheet = false

    @StateObject private var model = VoiceStudioModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                ForEach(AudioEgressGate.Profile.allCases, id: \.rawValue) { profile in
                    Button { model.select(profile) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(VoiceStudioModel.title(profile)).foregroundStyle(.primary)
                                Text(VoiceStudioModel.blurb(profile)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.profile == profile {
                                Image(systemName: "checkmark").foregroundStyle(.green)
                            }
                        }
                    }
                }
            } header: {
                Text("Röstprofil")
            } footer: {
                Text("Profilen läggs på medan rösten spelas in, inte efteråt. Därför gäller en inspelning en profil: byt profil och spela in testfrasen igen för att jämföra.")
            }

            Section {
                recordButton
                if model.hasClip {
                    Button { model.playBack() } label: { Label("Lyssna igen", systemImage: "play.circle") }
                    Button("Radera testklippet", role: .destructive) { model.discard() }
                }
                if let status = model.status {
                    Text(status).font(.caption).foregroundStyle(model.failed ? .orange : .secondary)
                }
            } header: {
                Text("Testfras")
            } footer: {
                Text("Klippet skickas aldrig och sparas aldrig. Det ligger i minnet tills du lämnar sidan.")
            }
        }
        .navigationTitle("Röstskyddsstudio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { BurnButton() }
            if presentedAsSheet { ToolbarItem(placement: .topBarTrailing) { Button("Klar") { dismiss() } } }
        }
        // Only one capture pipeline may hold the audio session, so the chat's is emptied on the way in.
        .onAppear { bridge.purgeAllAudio() }
        .onDisappear { model.discard() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.discard() } }
    }

    private var recordButton: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(model.isRecording ? Color.green : Color.green.opacity(0.16))
                Image(systemName: "mic.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(model.isRecording ? .white : .green)
            }
            .frame(width: 44, height: 44)
            .scaleEffect(model.isRecording ? 1.12 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.isRecording)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.isRecording ? "Spelar in…" : "Håll inne för att spela in").font(.subheadline)
                Text("Säg till exempel: \"Det här är min röst genom \(VoiceStudioModel.title(model.profile)).\"")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in model.beginRecording() }
                .onEnded { _ in model.endRecording() }
        )
        .accessibilityLabel("Spela in testfras")
    }
}

@MainActor
final class VoiceStudioModel: ObservableObject {
    @Published private(set) var profile: AudioEgressGate.Profile = .dimma
    @Published private(set) var isRecording = false
    @Published private(set) var hasClip = false
    @Published private(set) var status: String?
    @Published private(set) var failed = false

    private let pipeline = AudioPipeline()
    private var clip: AudioPipeline.Clip?

    static func title(_ profile: AudioEgressGate.Profile) -> String {
        switch profile {
        case .vind: return "Vind"
        case .radio: return "Radio"
        case .skugga: return "Skugga"
        case .dimma: return "Dimma"
        case .ren: return "Ren"
        }
    }

    static func blurb(_ profile: AudioEgressGate.Profile) -> String {
        switch profile {
        case .vind: return "Ljusare och luftigare."
        case .radio: return "Smalbandig, som en komradio."
        case .skugga: return "Mörkare och tyngre."
        case .dimma: return "Dämpad och otydlig. Standard."
        case .ren: return "Obehandlad röst."
        }
    }

    func select(_ next: AudioEgressGate.Profile) {
        guard next != profile else { return }
        discard()
        profile = next
    }

    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        failed = false
        status = nil
        discardClipOnly()
        Task {
            do {
                try await pipeline.start(profile: profile)
            } catch {
                isRecording = false
                failed = true
                status = error is AudioPipeline.PipelineError
                    ? "Mikrofonen är inte tillgänglig. Kontrollera behörigheten i iOS-inställningarna."
                    : "Inspelningen kunde inte starta."
            }
        }
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        do {
            let committed = try pipeline.commit()
            clip = committed
            hasClip = true
            status = String(format: "%.1f sekunder genom %@.",
                            Double(committed.samples.count) / max(committed.rate, 1),
                            Self.title(committed.profile))
            failed = false
            try pipeline.play(committed)
        } catch {
            discardClipOnly()
            failed = true
            status = "Ingen verifierad ljudström. Inget sparades."
        }
    }

    func playBack() {
        guard let clip else { return }
        failed = false
        do { try pipeline.play(clip) } catch { failed = true; status = "Uppspelningen misslyckades." }
    }

    func discard() {
        pipeline.stopPlayback()
        pipeline.cancel()
        discardClipOnly()
        isRecording = false
        status = nil
    }

    private func discardClipOnly() {
        clip?.zeroize()
        clip = nil
        hasClip = false
    }
}
