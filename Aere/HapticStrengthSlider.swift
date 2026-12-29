import CoreHaptics
import SwiftUI
import UIKit

// Sounds & Haptics › Haptics: one hand-drawn slider from off to the strongest tap, with marks where Light, Medium and
// Strong used to be. While it moves, the phone taps exactly as a key would at that strength.

struct HapticStrengthSlider: View {
    @Binding var strength: Double
    @State private var player = HapticPreviewPlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Strength").font(.body).foregroundStyle(.ink)
                Spacer(minLength: 8)
                Text(Self.valueText(strength))
                    .font(ScribbleKit.bodyFont(.body, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(strength > 0 ? ScribbleKit.ink : ScribbleKit.inkSecondary)
            }
            .accessibilityHidden(true) // the slider says both
            ScribbleSlider(value: $strength, marks: HapticStrength.anchors, step: 0.05,
                           title: "Haptic Strength", valueText: Self.valueText, identifier: "slider.haptics",
                           adjust: { HapticStrength.snapped($0) },
                           onMove: { player.play(strength: $0) })
        }
        .rowPadding()
        .onDisappear { player.stop() }
    }

    static func valueText(_ strength: Double) -> String {
        strength > 0 ? "\(Int((strength * 100).rounded()))%" : "Off"
    }
}

// MARK: - Slider

/// A slider in marker ink: a line with a mark at each of `marks`, scribbled red up to the knob. The touch, VoiceOver
/// and UI-test behaviour is an invisible `UISlider`'s (so a page still scrolls under a vertical drag); the whole row
/// height takes the finger, and the knob goes to it at once.
struct ScribbleSlider: View {
    @Binding var value: Double
    var marks: [Double]
    /// One VoiceOver swipe.
    var step: Double
    var title: String
    var valueText: (Double) -> String
    var identifier: String
    /// Where a finger's raw position lands (snapping).
    var adjust: (Double) -> Double
    /// Each new value while the finger moves (or a VoiceOver step).
    var onMove: (Double) -> Void

    @Environment(\.isEnabled) private var isEnabled
    static let height: CGFloat = 48
    static let knob: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let inset = Self.knob / 2
            let width = max(1, proxy.size.width - Self.knob)
            let x = inset + width * CGFloat(min(1, max(0, value)))
            let mid = proxy.size.height / 2
            let ink = isEnabled ? ScribbleKit.ink : ScribbleKit.inkFaint
            ZStack(alignment: .topLeading) {
                ScribbleWobblyLine(seed: 83, wobble: 0.6)
                    .stroke(ink, style: StrokeStyle(lineWidth: ScribbleKit.line, lineCap: .round))
                    .frame(width: width, height: 10)
                    .offset(x: inset, y: mid - 5)
                ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in
                    ScribbleTick(seed: 90 + index)
                        .stroke(ink, style: StrokeStyle(lineWidth: ScribbleKit.line, lineCap: .round))
                        .frame(width: 3, height: 13)
                        .offset(x: inset + width * CGFloat(mark) - 1.5, y: mid - 6.5)
                }
                // Drawn once at full width and clipped to the value, so the scribble stands still while it grows.
                ScribbleZigzag(spacing: 6, seed: 31, slant: 0.5)
                    .stroke(isEnabled ? ScribbleKit.accent : ScribbleKit.inkFaint,
                            style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                    .frame(width: width, height: 10)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: max(0, x - inset), height: 20)
                    }
                    .offset(x: inset, y: mid - 5)
                ScribbleBlob(seed: 7)
                    .fill(ScribbleKit.card)
                    .overlay(ScribbleBlob(seed: 7).stroke(ink, lineWidth: ScribbleKit.marker))
                    .frame(width: Self.knob, height: Self.knob)
                    .offset(x: x - Self.knob / 2, y: mid - Self.knob / 2)
            }
            .accessibilityHidden(true)
            .overlay {
                SliderTouches(value: $value, step: step, title: title, valueText: valueText, identifier: identifier,
                              adjust: adjust, onMove: onMove)
            }
        }
        .frame(height: Self.height)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// A short, slightly leaning upright stroke.
private struct ScribbleTick: Shape {
    var seed: Int
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX + ScribblePen.jitter(seed, 1), y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX + ScribblePen.jitter(seed, 2), y: rect.maxY))
        return path
    }
}

/// The slider's touches: a `UISlider` nobody sees.
private struct SliderTouches: UIViewRepresentable {
    @Binding var value: Double
    var step: Double
    var title: String
    var valueText: (Double) -> String
    var identifier: String
    var adjust: (Double) -> Double
    var onMove: (Double) -> Void

    final class Coordinator: NSObject {
        var parent: SliderTouches
        init(_ parent: SliderTouches) { self.parent = parent }

        /// A finger or VoiceOver moved it.
        func moved(to raw: Double) {
            let new = parent.adjust(raw)
            guard new != parent.value else { return }
            parent.value = new
            parent.onMove(new)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WholeRowSlider {
        let slider = WholeRowSlider(frame: .zero)
        slider.alpha = 0.02 // drawn by ScribbleSlider; not 0, or touches and accessibility would skip it
        slider.onMove = { [weak coordinator = context.coordinator] in coordinator?.moved(to: $0) }
        return slider
    }

    func updateUIView(_ slider: WholeRowSlider, context: Context) {
        context.coordinator.parent = self
        slider.isEnabled = context.environment.isEnabled
        slider.step = step
        slider.accessibilityLabel = title
        slider.accessibilityValue = valueText(value)
        slider.accessibilityIdentifier = identifier
        if slider.value != Float(value) { slider.setValue(Float(value), animated: false) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WholeRowSlider, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 200, height: ScribbleSlider.height))
    }
}

/// Follows a finger that lands anywhere on it, not only on the knob.
final class WholeRowSlider: UISlider {
    var onMove: ((Double) -> Void)?
    var step = 0.05

    private func raw(_ touch: UITouch) -> Double {
        let inset = ScribbleSlider.knob / 2
        return Double((touch.location(in: self).x - inset) / max(1, bounds.width - 2 * inset))
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        onMove?(raw(touch))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        onMove?(raw(touch))
        return true
    }

    override func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {
        let knob = ScribbleSlider.knob
        return CGRect(x: (bounds.width - knob) * CGFloat(value), y: bounds.midY - knob / 2, width: knob, height: knob)
    }

    override func accessibilityIncrement() { onMove?(Double(value) + step) }
    override func accessibilityDecrement() { onMove?(Double(value) - step) }
}

// MARK: - Preview taps

/// Plays the keyboard's own key pattern at a strength, at most every `interval` while the slider moves. Core Haptics
/// starts with the first move, not with the page.
@MainActor
final class HapticPreviewPlayer {
    static let interval: CFTimeInterval = 0.07

    private var engine: CHHapticEngine?
    private var isRunning = false
    private var lastPlayed: CFTimeInterval = 0
    private var trailing: Task<Void, Never>?

    /// Taps now, or for a move that comes too soon, once the interval is over (so the last position is always felt).
    func play(strength: Double) {
        trailing?.cancel()
        trailing = nil
        guard strength > 0 else { return }
        let wait = lastPlayed + Self.interval - CACurrentMediaTime()
        guard wait > 0 else { return tap(strength) }
        trailing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.tap(strength) }
        }
    }

    func stop() {
        trailing?.cancel()
        trailing = nil
        engine?.stop()
        engine = nil
        isRunning = false
    }

    private func tap(_ strength: Double) {
        lastPlayed = CACurrentMediaTime()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        guard let engine = engine ?? makeEngine() else { return }
        if isRunning, (try? start(strength, on: engine)) != nil { return }
        // Not started yet, or iOS stopped it: tap once it runs (starting takes a moment, so never on the main thread).
        isRunning = false
        let id = ObjectIdentifier(engine)
        engine.start { [weak self] error in
            let started = error == nil
            Task { @MainActor in
                guard let self, started, let engine = self.engine, ObjectIdentifier(engine) == id else { return }
                self.isRunning = true
                try? self.start(strength, on: engine)
            }
        }
    }

    private func makeEngine() -> CHHapticEngine? {
        guard let made = try? CHHapticEngine() else { return nil }
        made.playsHapticsOnly = true
        made.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.isRunning = false } }
        made.resetHandler = { [weak self] in Task { @MainActor in self?.isRunning = false } }
        engine = made
        return made
    }

    private func start(_ strength: Double, on engine: CHHapticEngine) throws {
        let events = HapticKind.key.taps(strength: strength).map {
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: $0.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: $0.sharpness),
            ], relativeTime: $0.time)
        }
        try engine.makePlayer(with: CHHapticPattern(events: events, parameters: [])).start(atTime: CHHapticTimeImmediate)
    }
}
