import AVFoundation

/// Local-only prototype: microphone -> offline native pitch transform -> gate -> speaker.
/// No network transport, file output, or JS connection.
@MainActor
final class AudioPipeline {
    enum PipelineError: Error { case permissionDenied, invalidBuffer }
    private let permissions = AudioSessionManager()
    private let modifier = VoiceModifier()
    private let gate = AudioEgressGate()
    private let playback = AudioPlayback()
    private let capture = AVAudioEngine()
    private var session: AudioEgressGate.Session?
    private var recording = false
    private var tapInstalled = false
    private var interruptionObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    func start() async throws {
        stop()
        guard await permissions.requestMicrophone() else {
            gate.block()
            throw PipelineError.permissionDenied
        }
        do {
            try permissions.configure()
            let input = capture.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.commonFormat == .pcmFormatFloat32, format.channelCount > 0 else {
                throw PipelineError.invalidBuffer
            }
            let current = gate.begin(profile: .dimma)
            session = current
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                // Audio callback never routes raw input to a player or network sink.
                guard let channel = buffer.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: channel,
                                                        count: Int(buffer.frameLength)))
                Task { @MainActor [weak self] in
                    self?.process(samples, rate: format.sampleRate, session: current)
                }
            }
            tapInstalled = true
            try capture.start()
            recording = true
        } catch {
            stop()
            throw error
        }
    }

    private func process(_ raw: [Float], rate: Double, session current: AudioEgressGate.Session) {
        guard recording, session == current else { return }
        do {
            let processed = try modifier.transform(raw, sampleRate: rate)
            guard gate.accept(raw: raw, transformed: processed, sampleRate: rate,
                              session: current, profile: modifier.profile) else {
                stop()
                return
            }
            try playback.playNext(from: gate, session: current)
        } catch {
            stop()
        }
    }

    func stop() {
        recording = false
        session = nil
        gate.block()
        if tapInstalled {
            capture.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        capture.stop()
        playback.stop()
        permissions.deactivate()
    }
}
