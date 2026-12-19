import AVFoundation

/// Native pitch processing: the only production transform used before the gate.
/// This is a pitch-shift prototype, NOT a validated anonymity guarantee.
final class VoiceModifier {
    enum ProcessingError: Error { case invalidInput, engineFailure, outputMismatch }
    let profile: AudioEgressGate.Profile = .dimma

    func transform(_ samples: [Float], sampleRate: Double) throws -> [Float] {
        guard !samples.isEmpty, samples.count <= 192_000,
              (8_000...192_000).contains(sampleRate),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else {
            throw ProcessingError.invalidInput
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = -450
        pitch.rate = 1.0
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format,
                                             maximumFrameCount: 4096)
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        input.frameLength = AVAudioFrameCount(samples.count)
        guard let channel = input.floatChannelData?[0] else { throw ProcessingError.engineFailure }
        for i in samples.indices { channel[i] = samples[i] }
        let renderBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: 4096)!
        var output: [Float] = []
        do {
            try engine.start()
            player.scheduleBuffer(input, completionHandler: nil)
            player.play()
            var attempts = 0
            while output.count < samples.count && attempts < 1000 {
                attempts += 1
                let remaining = samples.count - output.count
                let frames = AVAudioFrameCount(min(4096, remaining))
                let status = try engine.renderOffline(frames, to: renderBuffer)
                switch status {
                case .success:
                    guard let data = renderBuffer.floatChannelData?[0] else {
                        throw ProcessingError.engineFailure
                    }
                    output.append(contentsOf: UnsafeBufferPointer(start: data,
                                                count: Int(renderBuffer.frameLength)))
                case .cannotDoInCurrentContext, .insufficientDataFromInputNode:
                    continue
                case .error:
                    throw ProcessingError.engineFailure
                @unknown default:
                    throw ProcessingError.engineFailure
                }
            }
            player.stop()
            engine.stop()
        } catch {
            player.stop()
            engine.stop()
            throw error
        }
        guard output.count == samples.count else { throw ProcessingError.outputMismatch }
        return output.map { max(-1, min(1, $0)) }
    }
}
