import AVFoundation

/// Capture -> native Dimma processing -> authenticated gate -> in-memory clip.
/// No raw monitor, network transport, file output, or JS PCM API.
@MainActor
final class AudioPipeline {
    enum PipelineError: Error { case permissionDenied, invalidBuffer, noVerifiedAudio }
    struct Clip {
        var samples: [Float]
        let rate: Double
        let profile: AudioEgressGate.Profile
        mutating func zeroize() {
            for i in samples.indices { samples[i] = 0 }
            samples.removeAll(keepingCapacity: false)
        }
    }
    var onLevel: ((Float) -> Void)?
    private let permissions = AudioSessionManager()
    private let modifier = VoiceModifier()
    private let gate = AudioEgressGate()
    private let playback = AudioPlayback()
    private let capture = AVAudioEngine()
    private var session: AudioEgressGate.Session?
    private var signer: AudioEgressGate.Signer?
    private var recorded: [Float] = []
    private var recordedRate: Double?
    private var selectedProfile: AudioEgressGate.Profile = .dimma
    private var recording = false
    private var tapInstalled = false
    private var generation: UInt64 = 0
    private var interruptionObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }
    func start(profile: AudioEgressGate.Profile = .dimma) async throws {
        cancel()
        selectedProfile = profile
        let attempt = generation
        guard await permissions.requestMicrophone() else {
            cancel(); throw PipelineError.permissionDenied
        }
        guard generation == attempt else { throw PipelineError.invalidBuffer }
        do {
            try permissions.configure()
            let input = capture.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.commonFormat == .pcmFormatFloat32, format.channelCount > 0 else {
                throw PipelineError.invalidBuffer
            }
            let pair = gate.begin(profile: profile)
            session = pair.0; signer = pair.1
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                guard let channel = buffer.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: channel,
                                                        count: Int(buffer.frameLength)))
                let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
                let rms = Float(sqrt(sum / Double(max(1, samples.count))))
                Task { @MainActor [weak self] in
                    var raw = samples
                    self?.onLevel?(rms)
                    self?.process(&raw, rate: format.sampleRate, generation: attempt)
                }
            }
            tapInstalled = true
            try capture.start()
            recording = true
        } catch {
            cancel(); throw error
        }
    }
    private func process(_ raw: inout [Float], rate: Double, generation attempt: UInt64) {
        defer { for i in raw.indices { raw[i] = 0 } }
        guard recording, generation == attempt,
              let current = session, let signer = signer else { return }
        do {
            let signed = try modifier.transformAndSign(raw, sampleRate: rate, profile: selectedProfile, signer: signer)
            guard gate.accept(signed, session: current),
                  let verified = gate.dequeue(session: current),
                  recorded.count + verified.samples.count <= 48_000 * 120,
                  recordedRate == nil || recordedRate == verified.sampleRate else {
                cancel(); return
            }
            recordedRate = verified.sampleRate
            recorded.append(contentsOf: verified.samples)
        } catch {
            cancel()
        }
    }
    func commit() throws -> Clip {
        guard recording, let rate = recordedRate, !recorded.isEmpty else {
            cancel(); throw PipelineError.noVerifiedAudio
        }
        let clip = Clip(samples: recorded, rate: rate, profile: selectedProfile)
        cancel()
        return clip
    }
    func play(_ clip: Clip) throws { try playback.play(samples: clip.samples, rate: clip.rate) }

    /// ETAPP 16: play from a point inside the clip, which is what scrubbing needs. The slice is made
    /// here rather than in the player, so the player keeps its one job and the clip itself is never
    /// mutated by being listened to.
    func play(_ clip: Clip, from fraction: Double) throws {
        let safe = max(0, min(1, fraction))
        let start = min(Int(Double(clip.samples.count) * safe), clip.samples.count)
        guard start < clip.samples.count else { return }
        try playback.play(samples: Array(clip.samples[start...]), rate: clip.rate)
    }
    func stopPlayback() { playback.stop() }
    func cancel() {
        generation &+= 1
        recording = false; session = nil; signer = nil
        gate.block()
        for i in recorded.indices { recorded[i] = 0 }
        recorded.removeAll(keepingCapacity: false)
        onLevel?(0)
        recordedRate = nil
        if tapInstalled { capture.inputNode.removeTap(onBus: 0); tapInstalled = false }
        capture.stop()
        playback.stop()
        permissions.deactivate()
    }
}
