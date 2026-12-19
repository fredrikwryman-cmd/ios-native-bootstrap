import AVFoundation

/// Capture -> native Dimma processing -> authenticated gate -> in-memory clip.
/// No raw monitor, network transport, file output, or JS PCM API.
@MainActor
final class AudioPipeline {
    enum PipelineError: Error { case permissionDenied, invalidBuffer, noVerifiedAudio }
    struct Clip { let samples: [Float]; let rate: Double }
    private let permissions = AudioSessionManager()
    private let modifier = VoiceModifier()
    private let gate = AudioEgressGate()
    private let playback = AudioPlayback()
    private let capture = AVAudioEngine()
    private var session: AudioEgressGate.Session?
    private var signer: AudioEgressGate.Signer?
    private var recorded: [Float] = []
    private var recordedRate: Double?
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
    func start() async throws {
        cancel()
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
            let pair = gate.begin(profile: .dimma)
            session = pair.0; signer = pair.1
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                guard let channel = buffer.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: channel,
                                                        count: Int(buffer.frameLength)))
                Task { @MainActor [weak self] in
                    self?.process(samples, rate: format.sampleRate, generation: attempt)
                }
            }
            tapInstalled = true
            try capture.start()
            recording = true
        } catch {
            cancel(); throw error
        }
    }
    private func process(_ raw: [Float], rate: Double, generation attempt: UInt64) {
        guard recording, generation == attempt,
              let current = session, let signer = signer else { return }
        do {
            let signed = try modifier.transformAndSign(raw, sampleRate: rate, signer: signer)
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
        let clip = Clip(samples: recorded, rate: rate)
        cancel()
        return clip
    }
    func play(_ clip: Clip) throws { try playback.play(samples: clip.samples, rate: clip.rate) }
    func stopPlayback() { playback.stop() }
    func cancel() {
        generation &+= 1
        recording = false; session = nil; signer = nil
        gate.block()
        recorded.removeAll(keepingCapacity: false)
        recordedRate = nil
        if tapInstalled { capture.inputNode.removeTap(onBus: 0); tapInstalled = false }
        capture.stop()
        playback.stop()
        permissions.deactivate()
    }
}
