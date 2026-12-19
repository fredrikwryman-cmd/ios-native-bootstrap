import AVFoundation

/// Playback has no API accepting raw microphone buffers.
@MainActor
final class AudioPlayback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var configuredRate: Double?

    init() {
        engine.attach(player)
    }
    func playNext(from gate: AudioEgressGate, session: AudioEgressGate.Session) throws {
        guard let frame = gate.dequeue(session: session) else { return }
        if configuredRate != frame.sampleRate {
            player.stop()
            engine.stop()
            engine.disconnectNodeOutput(player)
            let format = AVAudioFormat(standardFormatWithSampleRate: frame.sampleRate, channels: 1)!
            engine.connect(player, to: engine.mainMixerNode, format: format)
            configuredRate = frame.sampleRate
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: frame.sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                      frameCapacity: AVAudioFrameCount(frame.samples.count))!
        buffer.frameLength = AVAudioFrameCount(frame.samples.count)
        guard let data = buffer.floatChannelData?[0] else { return }
        for i in frame.samples.indices { data[i] = frame.samples[i] }
        if !engine.isRunning { try engine.start() }
        player.scheduleBuffer(buffer, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }
    func stop() {
        player.stop()
        engine.stop()
    }
}
