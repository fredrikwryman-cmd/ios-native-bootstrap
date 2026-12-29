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
        GeometryReader { geometry in
            VStack(spacing: 16) {
                VStack(spacing: 0) {
                    ForEach(AudioEgressGate.Profile.allCases, id: \.rawValue) { profile in
                        Button { model.select(profile) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(VoiceStudioModel.title(profile)).foregroundStyle(.primary)
                                    Text(VoiceStudioModel.blurb(profile)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.profile == profile { Image(systemName: "checkmark").foregroundStyle(.green) }
                            }
                            .padding(.horizontal, 16)
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if profile != AudioEgressGate.Profile.allCases.last { Divider().padding(.leading, 16) }
                    }
                }
                .frame(height: max(220, geometry.size.height * 0.46))
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                VStack {
                    Spacer(minLength: 0)
                    VoiceMemoWidget(model: model)
                    Spacer(minLength: 0)
                    Button("Radera testklippet", role: .destructive) { model.discard() }
                        .opacity(model.hasClip ? 1 : 0)
                        .disabled(!model.hasClip)
                        .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, presentedAsSheet ? 12 : 132)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Röstskyddsstudio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            if !presentedAsSheet {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("Tillbaka", systemImage: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel("Tillbaka")
                }
            }
            if presentedAsSheet { ToolbarItem(placement: .topBarTrailing) { Button("Klar") { dismiss() } } }
        }
        // Only one capture pipeline may hold the audio session, so the chat's is emptied on the way in.
        .onAppear { bridge.purgeAllAudio() }
        .onDisappear { model.discard() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.discard() } }
    }

}

@MainActor
final class VoiceStudioModel: ObservableObject {
    @Published private(set) var profile: AudioEgressGate.Profile = .dimma
    @Published private(set) var isRecording = false
    @Published private(set) var hasClip = false
    @Published private(set) var status: String?
    @Published private(set) var failed = false
    /// ETAPP 16: en nivå per 1/12 sekund, hela tagningen, även det som rullat av remsans vänsterkant.
    @Published private(set) var levels: [Float] = []
    /// Samma tagning hopslagen till pillens staplar.
    @Published private(set) var compressed: [Float] = []
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isPlaying = false
    /// 0 till 1 genom klippet. Driver både playheadet och vilka staplar som färgats.
    @Published private(set) var playProgress: Double = 0

    /// Vad timern visar: inspelningens längd medan den pågår, och 0:00.0 så fort tagningen är klar, så
    /// att siffran rullar tillbaka samtidigt som staplarna faller ihop.
    var displayTime: TimeInterval { isRecording ? elapsed : 0 }

    private let pipeline = AudioPipeline()
    private var clip: AudioPipeline.Clip?
    private var peak: Float = 0
    private var sampler: Timer?
    private var progressTimer: Timer?
    private var playStarted: Date?
    private var playFrom: Double = 0

    private var clipDuration: TimeInterval {
        guard let clip, clip.rate > 0 else { return 0 }
        return Double(clip.samples.count) / clip.rate
    }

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
        stopPlayback()
        isRecording = true
        failed = false
        status = nil
        discardClipOnly()
        levels = []
        elapsed = 0
        peak = 0
        // ETAPP 16: ljudmotorn rapporterar per buffert, långt oftare än tolv gånger i sekunden. Den
        // högsta nivån mellan två avläsningar sparas och läses av på takt, så remsan får exakt tolv
        // staplar per sekund oavsett hur stora buffertarna råkar vara.
        pipeline.onLevel = { [weak self] rms in
            // Kommer från ljudtråden, därför en hopp till huvudaktören i stället för assumeIsolated.
            Task { @MainActor in
                guard let self else { return }
                self.peak = max(self.peak, rms)
            }
        }
        let started = Date()
        let tick = Timer(timeInterval: 1.0 / Double(VoiceMemoWaveform.samplesPerSecond), repeats: true) { [weak self] _ in
            // Timern ligger på huvudkörslingan, så det här ÄR huvudtråden. assumeIsolated i stället för
            // en Task: en asynkron hopp hit skulle göra takten ojämn, och takten är hela poängen.
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.levels.append(self.peak)
                self.peak = 0
                self.elapsed = Date().timeIntervalSince(started)
            }
        }
        sampler = tick
        RunLoop.main.add(tick, forMode: .common)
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
        stopSampler()
        do {
            let committed = try pipeline.commit()
            clip = committed
            // ETAPP 16: hela tagningen slås ihop en gång, här, och inte om vid varje omritning.
            compressed = VoiceMemoWaveform.compress(levels)
            hasClip = true
            playProgress = 0
            status = String(format: "%.1f sekunder genom %@.",
                            Double(committed.samples.count) / max(committed.rate, 1),
                            Self.title(committed.profile))
            failed = false
            play(from: 0)
        } catch {
            discardClipOnly()
            failed = true
            status = "Ingen verifierad ljudström. Inget sparades."
        }
    }

    /// ETAPP 16: spelar från en punkt i klippet. Playheadet drivs av en egen klocka mot klippets kända
    /// längd: uppspelningen själv rapporterar ingen position, så det här är en mätning av tid, inte av
    /// var nålen faktiskt står. Skillnaden är försumbar för ett klipp på några sekunder.
    func play(from fraction: Double) {
        guard let clip, clipDuration > 0 else { return }
        failed = false
        let safe = max(0, min(1, fraction))
        do {
            try pipeline.play(clip, from: safe)
        } catch {
            failed = true
            status = "Uppspelningen misslyckades."
            return
        }
        playFrom = safe
        playProgress = safe
        isPlaying = true
        playStarted = Date()
        startProgressTimer()
    }

    /// Dra i pillen: nålen flyttas med fingret utan att starta om ljudet för varje stapel.
    func scrub(to fraction: Double) {
        guard hasClip else { return }
        if isPlaying { pipeline.stopPlayback(); isPlaying = false; stopProgressTimer() }
        playProgress = max(0, min(1, fraction))
    }

    func stopPlayback() {
        pipeline.stopPlayback()
        isPlaying = false
        stopProgressTimer()
    }

    func discard() {
        stopPlayback()
        stopSampler()
        pipeline.cancel()
        pipeline.onLevel = nil
        discardClipOnly()
        isRecording = false
        status = nil
        levels = []
        elapsed = 0
        peak = 0
    }

    private func startProgressTimer() {
        stopProgressTimer()
        let tick = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let started = self.playStarted, self.clipDuration > 0 else { return }
                let played = Date().timeIntervalSince(started) / self.clipDuration
                let at = self.playFrom + played
                if at >= 1 {
                    self.playProgress = 1
                    self.isPlaying = false
                    self.stopProgressTimer()
                } else {
                    self.playProgress = at
                }
            }
        }
        progressTimer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
        playStarted = nil
    }

    private func stopSampler() {
        sampler?.invalidate()
        sampler = nil
    }

    private func discardClipOnly() {
        // Nollställs på plats innan referensen släpps: en kopia skulle dela bufferten tills den skrevs
        // till, så att nollställa kopian vore att nollställa fel minne.
        clip?.zeroize()
        clip = nil
        hasClip = false
        compressed = []
        playProgress = 0
    }
}
