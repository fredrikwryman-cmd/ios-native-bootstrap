import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The voice memo itself: a timer, a strip that scrolls while you speak, a record button whose core
/// morphs, and a pill you can play back and drag through. The audio never leaves RAM.
struct VoiceMemoWidget: View {
    @ObservedObject var model: VoiceStudioModel

    /// How many bars have already left for the pill. Counted down from the end, so the newest bar
    /// goes first and the take folds in on itself from the right.
    @State private var collapsed = 0
    @State private var scrubBar = -1

    #if canImport(UIKit)
    private let ticker = UISelectionFeedbackGenerator()
    #endif

    private var bars: [Float] { model.isRecording ? model.levels : model.compressed }

    var body: some View {
        VStack(spacing: 18) {
            timer
            strip
            recordButton
            if let status = model.status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(model.failed ? .orange : .secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .onChange(of: model.hasClip) { _, has in
            // The collapse runs on the way into review, and resets on the way out, so a second take
            // does not start with the first one's bars already folded away.
            if has { runCollapse() } else { collapsed = 0 }
        }
    }

    // MARK: timer

    private var timer: some View {
        Text(VoiceMemoWaveform.clock(model.displayTime))
            .font(.system(size: 44, weight: .light, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(.linear(duration: 0.1), value: model.displayTime)
            .foregroundStyle(model.isRecording ? Color.red : Color.primary)
            .accessibilityLabel("Längd \(VoiceMemoWaveform.clock(model.displayTime))")
    }

    // MARK: waveform

    private var strip: some View {
        HStack(spacing: 10) {
            if model.hasClip {
                playButton
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            waveform
        }
        .frame(height: VoiceMemoWaveform.stripHeight)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: model.hasClip)
    }

    private var waveform: some View {
        GeometryReader { geo in
            let shown = bars
            let step = model.hasClip
                ? max(VoiceMemoWaveform.barWidth + 1, geo.size.width / CGFloat(max(shown.count, 1)))
                : VoiceMemoWaveform.barStep
            ZStack(alignment: .trailing) {
                HStack(alignment: .center, spacing: step - VoiceMemoWaveform.barWidth) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, level in
                        Capsule()
                            .fill(color(forBar: index, of: shown.count))
                            .frame(width: VoiceMemoWaveform.barWidth,
                                   height: max(3, VoiceMemoWaveform.normalized(level) * (VoiceMemoWaveform.stripHeight - 8)))
                            // While recording the newest bar sits under the head and is scaled up, so
                            // the live end of the strip reads as live rather than as more of the same.
                            .scaleEffect(y: model.isRecording && index == shown.count - 1 ? 1.25 : 1, anchor: .center)
                            .opacity(isFolded(index, of: shown.count) ? 0 : 1)
                            .scaleEffect(isFolded(index, of: shown.count) ? 0.2 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Steps of one bar width, linearly: the strip is a tape being pulled, and a spring
                // here would make it lurch.
                .animation(.linear(duration: 1.0 / Double(VoiceMemoWaveform.samplesPerSecond)),
                           value: shown.count)

                if model.isRecording {
                    // The recording head. Fixed at the right edge: the tape moves, not the head.
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.red)
                        .frame(width: 3)
                        .shadow(color: Color.red.opacity(0.7), radius: 5)
                }

                if model.isPlaying || model.playProgress > 0 {
                    // The playhead, glowing white, swept by the progress rather than animated on its
                    // own, so a scrub drags it straight to the finger.
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2)
                        .shadow(color: .white.opacity(0.9), radius: 6)
                        .position(x: geo.size.width * CGFloat(model.playProgress),
                                  y: VoiceMemoWaveform.stripHeight / 2)
                }
            }
            .frame(width: geo.size.width, height: VoiceMemoWaveform.stripHeight)
            // Soft at the left edge while recording, so bars leave the strip instead of being cut off
            // at a hard line.
            .mask(
                LinearGradient(stops: model.hasClip
                               ? [.init(color: .black, location: 0), .init(color: .black, location: 1)]
                               : [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                  .init(color: .black, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
            .contentShape(Rectangle())
            // Dragrorelsen ligger alltid pa vyn men slapps bara fram nar det finns ett klipp att
            // spola i: .subviews lamnar beroringen vidare i stallet for att svalja den.
            .gesture(scrub(width: geo.size.width), including: model.hasClip ? .all : .subviews)
        }
        .frame(width: VoiceMemoWaveform.stripWidth, height: VoiceMemoWaveform.stripHeight)
        .background(
            RoundedRectangle(cornerRadius: model.hasClip ? VoiceMemoWaveform.stripHeight / 2 : 14)
                .fill(Color.primary.opacity(0.06))
                .animation(.spring(response: 0.5, dampingFraction: 0.8), value: model.hasClip)
        )
        .accessibilityLabel(model.hasClip ? "Vågform, dra för att spola" : "Vågform")
    }

    /// Orange behind the playhead, grey ahead of it, red while recording.
    private func color(forBar index: Int, of count: Int) -> Color {
        guard model.hasClip, count > 0 else { return model.isRecording ? Color.red : Color.secondary }
        let played = Double(index + 1) / Double(count) <= model.playProgress
        return played ? Color.orange : Color.secondary.opacity(0.55)
    }

    /// A bar is folded away once the collapse has reached it, counting from the newest.
    private func isFolded(_ index: Int, of count: Int) -> Bool {
        guard collapsed > 0 else { return false }
        return index >= count - collapsed
    }

    /// Gathers the take, newest bar first, four milliseconds apart. Runs over the whole recording,
    /// including the bars that had already scrolled off the left edge.
    private func runCollapse() {
        let total = model.levels.count
        guard total > 0 else { return }
        collapsed = 0
        for step in 1...total {
            DispatchQueue.main.asyncAfter(deadline: .now() + VoiceMemoWaveform.collapseStagger * Double(step)) {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.78)) { collapsed = step }
            }
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let fraction = VoiceMemoWaveform.scrubFraction(x: value.location.x, width: width)
                let bar = VoiceMemoWaveform.scrubBar(x: value.location.x, width: width,
                                                     bars: VoiceMemoWaveform.playbackBars)
                if bar != scrubBar {
                    scrubBar = bar
                    #if canImport(UIKit)
                    ticker.selectionChanged()
                    ticker.prepare()
                    #endif
                }
                model.scrub(to: fraction)
            }
            .onEnded { value in
                scrubBar = -1
                model.play(from: VoiceMemoWaveform.scrubFraction(x: value.location.x, width: width))
            }
    }

    // MARK: buttons

    private var playButton: some View {
        Button {
            if model.isPlaying { model.stopPlayback() } else { model.play(from: model.playProgress >= 1 ? 0 : model.playProgress) }
        } label: {
            ZStack {
                Circle().fill(Color.orange.opacity(0.16))
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.orange)
            }
            .frame(width: 42, height: 42)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isPlaying ? "Pausa" : "Spela upp")
    }

    private var recordButton: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.25), lineWidth: 3)
                .frame(width: 64, height: 64)
            // One shape the whole time, with only its corner radius and size changing, so the core
            // morphs between circle and square instead of one view swapping for another.
            RoundedRectangle(cornerRadius: model.isRecording ? 8 : 26)
                .fill(Color.red)
                .frame(width: model.isRecording ? 24 : 52, height: model.isRecording ? 24 : 52)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.68), value: model.isRecording)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in model.beginRecording() }
                .onEnded { _ in model.endRecording() }
        )
        .accessibilityLabel(model.isRecording ? "Stoppa inspelningen" : "Håll inne för att spela in")
        .accessibilityHint("Håll inne för att spela in testfrasen. Släpp för att stoppa.")
    }
}
