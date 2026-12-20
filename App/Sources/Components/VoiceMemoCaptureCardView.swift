import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum VoiceMemoCapturePhase: Equatable, Sendable {
    case recording
    case review
}

public struct VoiceMemoCaptureCardView: View {
    public let phase: VoiceMemoCapturePhase
    public let elapsedSeconds: Double
    public let liveSamples: [CGFloat]
    public let isPlayingBack: Bool
    public let playbackProgress: Double
    public let availableVoiceFilters: [String]
    public let selectedVoiceFilter: String
    public let onSelectVoiceFilter: (String) -> Void
    public let onStopRecording: () -> Void
    public let onTogglePlayback: () -> Void
    public let onScrub: (Double) -> Void
    public let onDiscard: () -> Void
    public let onSend: () -> Void

    @State private var squeezedBars: [CGFloat] = Array(repeating: 0.18, count: 30)
    @State private var lastScrubBarIndex = -1

    private let stripWidth: CGFloat = 252
    private let stripHeight: CGFloat = 60
    private let playbackBarCount = 30

    public init(phase: VoiceMemoCapturePhase, elapsedSeconds: Double, liveSamples: [CGFloat],
                isPlayingBack: Bool, playbackProgress: Double, availableVoiceFilters: [String],
                selectedVoiceFilter: String, onSelectVoiceFilter: @escaping (String) -> Void,
                onStopRecording: @escaping () -> Void, onTogglePlayback: @escaping () -> Void,
                onScrub: @escaping (Double) -> Void, onDiscard: @escaping () -> Void,
                onSend: @escaping () -> Void) {
        self.phase = phase
        self.elapsedSeconds = elapsedSeconds
        self.liveSamples = liveSamples
        self.isPlayingBack = isPlayingBack
        self.playbackProgress = playbackProgress
        self.availableVoiceFilters = availableVoiceFilters
        self.selectedVoiceFilter = selectedVoiceFilter
        self.onSelectVoiceFilter = onSelectVoiceFilter
        self.onStopRecording = onStopRecording
        self.onTogglePlayback = onTogglePlayback
        self.onScrub = onScrub
        self.onDiscard = onDiscard
        self.onSend = onSend
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if phase == .recording {
                    Circle().fill(Color(red: 0.96, green: 0.24, blue: 0.22)).frame(width: 8, height: 8)
                    Text("NYTT RÖSTMEMO").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.75))
                    Spacer()
                    Text("INSPELNING").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(Color(red: 0.96, green: 0.24, blue: 0.22))
                } else {
                    Image(systemName: "waveform").font(.system(size: 11, weight: .bold)).foregroundColor(Color(red: 0.98, green: 0.45, blue: 0.14))
                    Text("RÖSTMEMO").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.75))
                    Spacer()
                    Text("SPARAD").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(Color(red: 0.30, green: 0.85, blue: 0.48))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.formatTime(phase == .recording ? elapsedSeconds : (isPlayingBack ? elapsedSeconds * playbackProgress : 0)))
                    .font(.system(size: 34, weight: .bold, design: .monospaced)).foregroundColor(.white)
                    .contentTransition(.numericText())
                if phase == .review {
                    Text("/ \(Self.formatTime(elapsedSeconds))")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundColor(.white.opacity(0.45))
                }
                Spacer()
            }
            ZStack {
                if phase == .recording { liveWaveformStrip } else { playbackPillStrip }
            }
            .frame(maxWidth: .infinity).frame(height: stripHeight)
            if !availableVoiceFilters.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(availableVoiceFilters, id: \.self) { filter in
                            let selected = filter == selectedVoiceFilter
                            Button { onSelectVoiceFilter(filter) } label: {
                                Text(filter).font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(selected ? .black : .white.opacity(0.78))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Capsule().fill(selected ? Color(red: 0.98, green: 0.45, blue: 0.14) : Color.white.opacity(0.10)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if phase == .recording {
                HStack {
                    Text("SLÄPP FÖR ATT\nPROVLYSSNA").font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundColor(.white.opacity(0.45))
                    Spacer()
                    Button(action: onStopRecording) {
                        ZStack {
                            Circle().stroke(Color.white, lineWidth: 3).frame(width: 52, height: 52)
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(red: 0.96, green: 0.24, blue: 0.22)).frame(width: 24, height: 24)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    HStack(spacing: 4) { Image(systemName: "mic.fill"); Text("AAC") }
                        .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.white.opacity(0.45))
                }
                .padding(.top, 2)
            } else {
                HStack(spacing: 10) {
                    Button(action: onDiscard) {
                        Label("Kasta", systemImage: "trash").font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.85)).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    Button(action: onSend) {
                        Label("Skicka", systemImage: "paperplane.fill").font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(.white).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 0.98, green: 0.45, blue: 0.14)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(red: 0.09, green: 0.09, blue: 0.10))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 1)))
        .onChange(of: phase) { _, next in if next == .review { runSqueezeIntoPlaybackBars() } }
        .onAppear { if phase == .review { runSqueezeIntoPlaybackBars() } }
    }

    private var liveWaveformStrip: some View {
        ZStack(alignment: .trailing) {
            HStack(alignment: .center, spacing: 3.5) {
                let visible = Array(liveSamples.suffix(36))
                ForEach(Array(visible.enumerated()), id: \.offset) { index, sample in
                    let fade = visible.count > 10 && index < 5 ? Double(index + 1) / 6 : 1
                    Capsule().fill(Color.white.opacity(fade))
                        .frame(width: 3, height: max(5, min(54, sample * stripHeight)))
                        .animation(.linear(duration: 1.0 / 12.0), value: sample)
                }
            }
            .frame(width: stripWidth, height: stripHeight, alignment: .trailing)
            .clipped()
        }
        .frame(width: stripWidth, height: stripHeight)
        .accessibilityLabel("Vågform under inspelning")
    }

    private var playbackPillStrip: some View {
        GeometryReader { geometry in
            HStack(alignment: .center, spacing: 3) {
                Button(action: onTogglePlayback) {
                    Image(systemName: isPlayingBack ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                HStack(alignment: .center, spacing: 3) {
                    ForEach(0..<playbackBarCount, id: \.self) { index in
                        Capsule()
                            .fill(Double(index) / Double(playbackBarCount) <= playbackProgress ? Color(red: 0.98, green: 0.45, blue: 0.14) : Color.white.opacity(0.62))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(6, squeezedBars[index] * (stripHeight - 14)))
                    }
                }
                .frame(height: stripHeight - 8)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let width = max(1, geometry.size.width - 40)
                    let x = max(0, min(width, value.location.x - 38))
                    let fraction = Double(x / width)
                    let bar = min(playbackBarCount - 1, max(0, Int(fraction * Double(playbackBarCount))))
                    if bar != lastScrubBarIndex {
                        lastScrubBarIndex = bar
                        #if canImport(UIKit)
                        UISelectionFeedbackGenerator().selectionChanged()
                        #endif
                    }
                    onScrub(fraction)
                }.onEnded { _ in lastScrubBarIndex = -1 })
            }
            .padding(.horizontal, 10)
            .frame(width: geometry.size.width, height: stripHeight)
            .background(Capsule().fill(Color.white.opacity(0.11)))
        }
        .frame(width: stripWidth, height: stripHeight)
        .accessibilityLabel("Uppspelning, dra för att söka i klippet")
    }

    private func runSqueezeIntoPlaybackBars() {
        withAnimation(.spring(response: 0.60, dampingFraction: 0.78)) {
            squeezedBars = Self.compressSamples(liveSamples)
        }
    }

    public static func compressSamples(_ samples: [CGFloat]) -> [CGFloat] {
        let count = 30
        guard !samples.isEmpty else { return Array(repeating: 0.12, count: count) }
        return (0..<count).map { index in
            let start = samples.count * index / count
            let end = max(start + 1, samples.count * (index + 1) / count)
            let peak = samples[start..<min(end, samples.count)].max() ?? 0.12
            return max(0.12, min(1.0, peak))
        }
    }

    public static func formatTime(_ seconds: Double) -> String {
        let tenths = Int(max(0, seconds) * 10)
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}
