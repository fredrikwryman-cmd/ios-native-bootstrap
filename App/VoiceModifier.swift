import AVFoundation

/// Local voice colouration, not an anonymity guarantee.
final class VoiceModifier {
    enum ProcessingError: Error { case invalidInput, engineFailure, outputMismatch }
    let profile: AudioEgressGate.Profile = .dimma

    func transformAndSign(_ samples: [Float], sampleRate: Double,
                          signer: AudioEgressGate.Signer) throws -> AudioEgressGate.SignedFrame {
        guard !samples.isEmpty, samples.count <= 192_000,
              (8_000...192_000).contains(sampleRate),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else {
            throw ProcessingError.invalidInput
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        let eq = AVAudioUnitEQ(numberOfBands: 3)
        pitch.pitch = -450
        pitch.rate = 1.0
        eq.bands[0].filterType = .highPass
        eq.bands[0].frequency = 170
        eq.bands[0].bypass = false
        eq.bands[1].filterType = .parametric
        eq.bands[1].frequency = 900
        eq.bands[1].bandwidth = 0.8
        eq.bands[1].gain = -9
        eq.bands[1].bypass = false
        eq.bands[2].filterType = .parametric
        eq.bands[2].frequency = 2600
        eq.bands[2].bandwidth = 1.1
        eq.bands[2].gain = 7
        eq.bands[2].bypass = false
        engine.attach(player); engine.attach(pitch); engine.attach(eq)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        input.frameLength = AVAudioFrameCount(samples.count)
        guard let channel = input.floatChannelData?[0] else { throw ProcessingError.engineFailure }
        for i in samples.indices { channel[i] = samples[i] }
        let rendered = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        var output: [Float] = []
        do {
            try engine.start()
            player.scheduleBuffer(input, completionHandler: nil)
            player.play()
            var attempts = 0
            while output.count < samples.count && attempts < 1000 {
                attempts += 1
                let frames = AVAudioFrameCount(min(4096, samples.count - output.count))
                switch try engine.renderOffline(frames, to: rendered) {
                case .success:
                    guard let data = rendered.floatChannelData?[0] else {
                        throw ProcessingError.engineFailure
                    }
                    output.append(contentsOf: UnsafeBufferPointer(start: data,
                                                count: Int(rendered.frameLength)))
                case .cannotDoInCurrentContext, .insufficientDataFromInputNode:
                    continue
                case .error:
                    throw ProcessingError.engineFailure
                @unknown default:
                    throw ProcessingError.engineFailure
                }
            }
            player.stop(); engine.stop()
        } catch {
            player.stop(); engine.stop()
            throw error
        }
        guard output.count == samples.count else { throw ProcessingError.outputMismatch }
        let clipped = output.map { max(-1, min(1, $0)) }
        guard zip(samples, clipped).contains(where: { abs($0 - $1) > 0.00001 }) else {
            throw ProcessingError.outputMismatch
        }
        return signer.sign(clipped, sampleRate: sampleRate)
    }
}
