import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// ETAPP 17: a segment of a drawn pattern, which can bend. The thread between two points is drawn as a
/// quadratic curve whose control point sits to one side of the straight line; `bend` is how far, in
/// points. Animatable, so a spring can ring the value out through zero and back and the segment
/// visibly twangs.
struct PatternSegment: Shape {
    var from: CGPoint
    var to: CGPoint
    var bend: CGFloat

    var animatableData: CGFloat {
        get { bend }
        set { bend = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        guard abs(bend) > 0.01 else {
            path.addLine(to: to)
            return path
        }
        // The control point is pushed out along the segment's normal, so the bow always bends sideways
        // rather than along the direction the finger travelled.
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = max(hypot(dx, dy), 0.001)
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        // Twice the bend, because a quadratic curve only reaches half way to its control point.
        let control = CGPoint(x: middle.x + normal.x * bend * 2, y: middle.y + normal.y * bend * 2)
        path.addQuadCurve(to: to, control: control)
        return path
    }
}

/// ETAPP 17: the live thread from the last claimed point to the fingertip. Narrows towards the tip, and
/// the further the finger is dragged the thinner the tip gets, so the thread reads as being stretched
/// rather than drawn.
struct TaperedThread: Shape {
    var from: CGPoint
    var to: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return path }
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let steps = 14
        var upper: [CGPoint] = []
        var lower: [CGPoint] = []
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let half = GesturePadPhysics.threadWidth(atFraction: t, dragged: length) / 2
            let at = CGPoint(x: from.x + dx * t, y: from.y + dy * t)
            upper.append(CGPoint(x: at.x + normal.x * half, y: at.y + normal.y * half))
            lower.append(CGPoint(x: at.x - normal.x * half, y: at.y - normal.y * half))
        }
        path.move(to: upper[0])
        upper.dropFirst().forEach { path.addLine(to: $0) }
        lower.reversed().forEach { path.addLine(to: $0) }
        path.closeSubpath()
        return path
    }
}

/// Captures a drawn gesture and hands back the cells it crossed. Used twice: visible, with the grid
/// drawn, while the user records a gesture, and invisible, over the whole lock screen, while opening.
///
/// ETAPP 17: the pad now snaps to points, twangs each finished segment, and answers a wrong pattern by
/// shaking and rolling the line back in. The cells it reports and the hashing behind them are unchanged;
/// everything here is what the finger sees while it draws.
struct GesturePad: View {
    enum Style { case visible, invisible }
    /// What the pad is showing right now.
    enum Verdict: Equatable { case drawing, accepted, refused }

    @Environment(\.colorScheme) private var colorScheme
    let style: Style
    var patternColor: Color = .green
    var showsClaimRings = true
    var patternDotScale: CGFloat = 1
    /// Optional feedback for existing consumers. Raw visual callbacks do not receive cell indices.
    var onCellClaimed: ((Int) -> Void)? = nil
    var onTouchBegan: ((CGPoint) -> Void)? = nil
    var onTouchMoved: ((CGPoint) -> Void)? = nil
    var onTouchEnded: (() -> Void)? = nil
    var onTouchCancelled: (() -> Void)? = nil
    /// Lets the screen answer a gesture and have the pad play the answer. Returning `nil` means the pad
    /// should simply reset, which is what the lock screen wants: a refused gesture there is answered
    /// with silence, not with a red line that confirms a lock exists.
    var judge: ((UnlockGesture?) -> Verdict?)? = nil
    var onComplete: (UnlockGesture?) -> Void

    @GestureState private var dragActive = false
    @State private var reportingTouch = false
    @State private var claimed: [Int] = []
    @State private var finger: CGPoint?
    @State private var bends: [Int: CGFloat] = [:]
    @State private var rings: [Int: Date] = [:]
    @State private var verdict: Verdict = .drawing
    @State private var shake: CGFloat = 0
    @State private var rolledBack = 0
    @State private var popped: Set<Int> = []
    @State private var waveStarted: Date?
    @State private var frozen = false

    #if canImport(UIKit)
    private let tick = UISelectionFeedbackGenerator()
    private let lockTick = UIImpactFeedbackGenerator(style: .heavy)
    #endif

    var body: some View {
        GeometryReader { geo in
            let pad = padRect(in: geo.size)
            ZStack {
                // A hit area has to be painted to receive touches; clear alone does not.
                Rectangle().fill(style == .visible ? (colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.025)) : Color.black.opacity(0.001))
                if style == .visible {
                    grid(in: pad)
                    segments(in: pad)
                    liveThread(in: pad)
                }
            }
            .offset(x: shake)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragActive) { _, active, _ in active = true }
                    .onChanged { value in
                        // Raw local coordinates, before any pad translation or snapping.
                        if !reportingTouch {
                            reportingTouch = true
                            onTouchBegan?(value.startLocation)
                        }
                        onTouchMoved?(value.location)
                        track(value.location, pad: pad, size: geo.size)
                    }
                    .onEnded { _ in
                        if reportingTouch {
                            reportingTouch = false
                            onTouchEnded?()
                        }
                        finish(size: geo.size)
                    }
            )
            .onChange(of: dragActive) { _, active in
                // GestureState is reset by SwiftUI even when a drag is cancelled.
                if !active && reportingTouch {
                    reportingTouch = false
                    onTouchCancelled?()
                }
            }
            .onDisappear {
                if reportingTouch {
                    reportingTouch = false
                    onTouchCancelled?()
                }
            }
            .onAppear {
                #if canImport(UIKit)
                if style == .invisible { lockTick.prepare() }
                #endif
            }
        }
    }

    // MARK: drawing

    /// The nine points sit on a square pad centred in whatever space the view was given, so the pattern
    /// has the same proportions on every screen.
    private func padRect(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    private func point(_ cell: Int, in pad: CGRect) -> CGPoint {
        let unit = GesturePadPhysics.unitPoint(forCell: cell)
        return CGPoint(x: pad.minX + unit.x * pad.width, y: pad.minY + unit.y * pad.height)
    }

    private var lineColor: Color {
        switch verdict {
        case .drawing: return patternColor
        case .accepted: return patternColor
        case .refused: return Color.red
        }
    }

    private func grid(in pad: CGRect) -> some View {
        ZStack {
            ForEach(0..<UnlockGesture.cellCount, id: \.self) { cell in
                let at = point(cell, in: pad)
                let claimedHere = claimed.contains(cell)
                ZStack {
                    // The ring that spreads out from a point as it is claimed.
                    if showsClaimRings && rings[cell] != nil {
                        TimelineView(.animation) { timeline in
                            let age = timeline.date.timeIntervalSince(rings[cell] ?? timeline.date)
                            let t = min(max(age / GesturePadPhysics.ringDuration, 0), 1)
                            Circle()
                                .stroke(lineColor.opacity(1 - t), lineWidth: 2)
                                .frame(width: GesturePadPhysics.dotSide * (GesturePadPhysics.ringFrom
                                        + (GesturePadPhysics.ringTo - GesturePadPhysics.ringFrom) * CGFloat(t)) * 2.4,
                                       height: GesturePadPhysics.dotSide * (GesturePadPhysics.ringFrom
                                        + (GesturePadPhysics.ringTo - GesturePadPhysics.ringFrom) * CGFloat(t)) * 2.4)
                        }
                    }
                    Circle()
                        .fill(claimedHere ? lineColor : (showsClaimRings ? (colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.24)) : patternColor.opacity(0.42)))
                        .frame(width: GesturePadPhysics.dotSide * patternDotScale,
                               height: GesturePadPhysics.dotSide * patternDotScale)
                        .scaleEffect(dotScale(cell))
                        .animation(.spring(response: 0.26, dampingFraction: 0.5), value: dotScale(cell))
                }
                .position(at)
            }
        }
    }

    private func dotScale(_ cell: Int) -> CGFloat {
        if verdict == .accepted {
            return popped.contains(cell) ? GesturePadPhysics.dotSwell : 1
        }
        guard claimed.last == cell else { return claimed.contains(cell) ? 1.1 : 1 }
        return GesturePadPhysics.dotSwell
    }

    private func segments(in pad: CGRect) -> some View {
        let visible = max(0, claimed.count - 1 - rolledBack)
        return ZStack {
            ForEach(0..<max(visible, 0), id: \.self) { index in
                PatternSegment(from: point(claimed[index], in: pad),
                               to: point(claimed[index + 1], in: pad),
                               bend: bends[index] ?? 0)
                    .stroke(lineColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .overlay { lightWave(index: index, in: pad) }
            }
        }
    }

    /// A white glow that runs along the finished path once the pattern is accepted.
    @ViewBuilder
    private func lightWave(index: Int, in pad: CGRect) -> some View {
        if verdict == .accepted, let waveStarted {
            TimelineView(.animation) { timeline in
                let progress = GesturePadPhysics.lightWaveProgress(
                    elapsed: timeline.date.timeIntervalSince(waveStarted))
                let count = max(claimed.count - 1, 1)
                let here = (Double(index) + 0.5) / Double(count)
                let nearness = max(0, 1 - abs(progress - here) * Double(count) * 1.6)
                PatternSegment(from: point(claimed[index], in: pad),
                               to: point(claimed[index + 1], in: pad),
                               bend: bends[index] ?? 0)
                    .stroke(Color.white.opacity(nearness), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .blur(radius: 3)
            }
        }
    }

    @ViewBuilder
    private func liveThread(in pad: CGRect) -> some View {
        if verdict == .drawing, let finger, let last = claimed.last {
            TaperedThread(from: point(last, in: pad), to: finger)
                .fill(lineColor.opacity(0.85))
        }
    }

    // MARK: the finger

    private func track(_ location: CGPoint, pad: CGRect, size: CGSize) {
        guard !frozen else { return }
        if verdict != .drawing { reset() }
        finger = location
        let padded = CGPoint(x: location.x - pad.minX, y: location.y - pad.minY)
        guard let cell = GesturePadPhysics.snapTarget(for: padded,
                                                      in: CGSize(width: pad.width, height: pad.height),
                                                      used: claimed,
                                                      radius: GesturePadPhysics.snapRadius * patternDotScale) else { return }
        claimed.append(cell)
        rings[cell] = Date()
        onCellClaimed?(cell)
        #if canImport(UIKit)
        if style == .invisible {
            lockTick.impactOccurred(intensity: 1.0)
            lockTick.prepare()
        } else {
            tick.selectionChanged()
            tick.prepare()
        }
        #endif
        // The segment that just closed is plucked: the bend is thrown to one side and a very underdamped
        // spring rings it back out through zero.
        if claimed.count >= 2 {
            let index = claimed.count - 2
            let direction: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            bends[index] = GesturePadPhysics.twangAmplitude * direction
            withAnimation(.spring(response: GesturePadPhysics.twangResponse,
                                  dampingFraction: GesturePadPhysics.twangDamping)) {
                bends[index] = 0
            }
        }
    }

    private func finish(size: CGSize) {
        guard !frozen else { return }
        finger = nil
        let gesture = UnlockGesture(cells: claimed)
        let answer = judge?(gesture)
        onComplete(gesture)
        guard let answer else {
            // No verdict to show. Fade the line and forget it.
            withAnimation(.easeOut(duration: 0.35)) { claimed.removeAll() }
            bends.removeAll(); rings.removeAll()
            return
        }
        switch answer {
        case .drawing:
            withAnimation(.easeOut(duration: 0.35)) { claimed.removeAll() }
            bends.removeAll(); rings.removeAll()
        case .accepted:
            accept()
        case .refused:
            refuse()
        }
    }

    private func accept() {
        frozen = true
        verdict = .accepted
        waveStarted = Date()
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
        for (index, cell) in claimed.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + GesturePadPhysics.popDelay(forPoint: index)) {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.5)) { _ = popped.insert(cell) }
            }
        }
        // ETAPP 18: och sedan slapper den. Fram till nu satte en accepterad gest `frozen` och lamnade den
        // sa: ritytan visade kvar det gronmarkta monstret och tog inte emot en enda beroring till. Det ar
        // precis det som hande i steg 2 av inspelningen. Bekraftelsen far sin halvsekund, sedan ar rutan
        // tom och redo igen.
        DispatchQueue.main.asyncAfter(deadline: .now() + GesturePadPhysics.acceptedHoldDuration) {
            withAnimation(.easeOut(duration: 0.18)) { reset() }
        }
    }

    private func refuse() {
        frozen = true
        verdict = .refused
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
        // Three throws inside the shake window: out, back past centre, and home.
        let beat = GesturePadPhysics.shakeDuration / 3
        withAnimation(.easeInOut(duration: beat)) { shake = GesturePadPhysics.shakeDistance }
        DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
            withAnimation(.easeInOut(duration: beat)) { shake = -GesturePadPhysics.shakeDistance }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + beat * 2) {
            withAnimation(.easeInOut(duration: beat)) { shake = 0 }
        }
        // Then the line retreats the way it was drawn, newest segment first.
        let segments = max(claimed.count - 1, 0)
        for index in 0..<max(segments, 0) {
            let delay = GesturePadPhysics.shakeDuration
                + GesturePadPhysics.rollbackDelay(forSegment: index, of: segments)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeIn(duration: 0.12)) { rolledBack += 1 }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + GesturePadPhysics.rollbackTotal(segments: segments) + 0.2) {
            reset()
        }
    }

    private func reset() {
        claimed.removeAll()
        bends.removeAll()
        rings.removeAll()
        popped.removeAll()
        rolledBack = 0
        shake = 0
        waveStarted = nil
        verdict = .drawing
        frozen = false
    }
}

