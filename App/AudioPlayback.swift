import AVFoundation

/// Only accepts frames released by the gate or clips assembled from those frames.
@MainActor
final class AudioPlayback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var configuredRate: Double?
    init() { engine.attach(player) }

    func play(samples: [Float], rate: Double) throws {
        guard !samples.isEmpty, samples.count <= 48_000 * 120,
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              rate.isFinite, (8_000...192_000).contains(rate) else { return }
        stop()
        if configuredRate != rate {
            engine.disconnectNodeOutput(player)
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            engine.connect(player, to: engine.mainMixerNode, format: format)
            configuredRate = rate
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        guard let data = buffer.floatChannelData?[0] else { return }
        for i in samples.indices { data[i] = samples[i] }
        try engine.start()
        player.scheduleBuffer(buffer, completionHandler: nil)
        player.play()
    }
    func stop() { player.stop(); engine.stop() }
}
