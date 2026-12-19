import AVFoundation
import Foundation

/// Local voice colouration, not an anonymity guarantee.
final class VoiceModifier {
    enum ProcessingError: Error { case invalidInput, engineFailure, outputMismatch }

    func transformAndSign(_ samples: [Float], sampleRate: Double,
                          profile: AudioEgressGate.Profile, signer: AudioEgressGate.Signer) throws -> AudioEgressGate.SignedFrame {
        guard !samples.isEmpty, samples.count <= 192_000,
              (8_000...192_000).contains(sampleRate),
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else {
            throw ProcessingError.invalidInput
        }
        if profile == .ren { return signer.sign(samples, sampleRate: sampleRate) }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        let eq = AVAudioUnitEQ(numberOfBands: 3)
        pitch.rate = 1.0
        let config: (Float, [(AVAudioUnitEQFilterType, Float, Float)])
        switch profile {
        case .vind:
            config = (380, [(.highPass,220,0),(.parametric,1800,5),(.lowPass,6800,0)])
        case .radio:
            config = (-60, [(.highPass,340,0),(.parametric,1450,8),(.lowPass,2750,0)])
        case .skugga:
            config = (-140, [(.highPass,190,0),(.parametric,620,-11),(.parametric,2100,9)])
        case .dimma:
            config = (-450, [(.highPass,170,0),(.parametric,900,-9),(.parametric,2600,7)])
        case .ren:
            throw ProcessingError.invalidInput
        }
        pitch.pitch = config.0
        for (index, setting) in config.1.enumerated() {
            let band = eq.bands[index]
            band.filterType = setting.0
            band.frequency = setting.1
            band.gain = setting.2
            band.bandwidth = 1.0
            band.bypass = false
        }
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
        let clipped: [Float] = output.enumerated().map { index, value in
            var v = Double(value)
            switch profile {
            case .radio, .dimma:
                v = tanh(v * 1.35) / tanh(1.35)
            case .skugga:
                v *= 0.72 + 0.28 * sin(2 * .pi * 38 * Double(index) / sampleRate)
            case .vind, .ren:
                break
            }
            return Float(max(-1, min(1, v)))
        }
        guard zip(samples, clipped).contains(where: { abs($0 - $1) > 0.00001 }) else {
            throw ProcessingError.outputMismatch
        }
        return signer.sign(clipped, sampleRate: sampleRate)
    }
}
