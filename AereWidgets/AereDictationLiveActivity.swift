import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The Lock Screen banner and Dynamic Island while Aere records outside the keyboard: the elapsed time, a level meter
/// and the last words heard, with ✕ (Cancel) and Done (Stop); then "Copied · paste in Aere keyboard".
/// After Hex's `ios/HEXWidgets/HexDictationLiveActivity.swift` (github.com/anomalyco/hex, MIT).
struct AereDictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AereDictationActivityAttributes.self) { context in
            DictationBanner(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(AereWidgetColors.paper)
                .activitySystemActionForegroundColor(AereWidgetColors.ink)
        } dynamicIsland: { context in
            let stage = AereDictationActivityAttributes.shownStage(context.state, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageMark(stage: stage)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if stage == .recording {
                        ElapsedTime(startedAt: context.state.startedAt)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        StageText(state: context.state, isStale: context.isStale, onDark: true)
                        if stage == .recording { DictationButtons(onDark: true) }
                    }
                }
            } compactLeading: {
                StageMark(stage: stage, size: 14)
            } compactTrailing: {
                if stage == .recording {
                    ElapsedTime(startedAt: context.state.startedAt)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 44, alignment: .trailing)
                } else {
                    Image(systemName: stage == .copied ? "doc.on.clipboard" : stage == .failed ? "exclamationmark" : "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            } minimal: {
                StageMark(stage: stage, size: 14)
            }
            .keylineTint(AereWidgetColors.accent)
        }
    }
}

enum AereWidgetColors {
    /// The app's paper, ink and cursor red (ScribbleKit), as the Lock Screen shows them.
    static let paper = Color(red: 0xF7 / 255, green: 0xF5 / 255, blue: 0xEF / 255)
    static let ink = Color(red: 0x15 / 255, green: 0x15 / 255, blue: 0x15 / 255)
    static let inkSecondary = Color(red: 0x5B / 255, green: 0x59 / 255, blue: 0x53 / 255)
    static let accent = Color(red: 0xC9 / 255, green: 0x2A / 255, blue: 0x2A / 255)
    /// The red on the Dynamic Island's black.
    static let accentOnDark = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x6B / 255)
}

private struct DictationBanner: View {
    let state: AereDictationActivityAttributes.ContentState
    let isStale: Bool

    private var stage: AereDictationActivityAttributes.Stage {
        AereDictationActivityAttributes.shownStage(state, isStale: isStale)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            StageMark(stage: stage, size: 22, onDark: false)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(stage == .recording ? "Aere is listening" : stage == .copied ? "Copied" : "Aere")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AereWidgetColors.ink)
                    if stage == .recording {
                        ElapsedTime(startedAt: state.startedAt)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AereWidgetColors.inkSecondary)
                        LevelMeter(level: state.level)
                    }
                }
                StageText(state: state, isStale: isStale, onDark: false)
            }
            Spacer(minLength: 6)
            if stage == .recording { DictationButtons(onDark: false) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// The words heard (recording), or the stage's message.
private struct StageText: View {
    let state: AereDictationActivityAttributes.ContentState
    let isStale: Bool
    let onDark: Bool

    var body: some View {
        Text(AereDictationActivityAttributes.shownLine(state, isStale: isStale))
            .font(.system(size: 13))
            .foregroundStyle(onDark ? Color.white.opacity(0.8) : AereWidgetColors.inkSecondary)
            .lineLimit(2)
    }
}

private struct StageMark: View {
    let stage: AereDictationActivityAttributes.Stage
    var size: CGFloat = 18
    /// The Dynamic Island is black; the Lock Screen banner is paper.
    var onDark = true

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(stage == .failed ? Color.orange : onDark ? AereWidgetColors.accentOnDark : AereWidgetColors.accent)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch stage {
        case .recording: return "mic.fill"
        case .transcribing: return "waveform"
        case .copied: return "checkmark"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var label: String {
        switch stage {
        case .recording: return "Recording"
        case .transcribing: return "Transcribing"
        case .copied: return "Copied"
        case .failed: return "Didn't work"
        }
    }
}

private struct ElapsedTime: View {
    let startedAt: Date

    var body: some View {
        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
            .monospacedDigit()
    }
}

/// Five bars lit by the last level the app sent.
private struct LevelMeter: View {
    let level: Double

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                let lit = level >= Double(index + 1) / 6
                Capsule()
                    .fill(lit ? AereWidgetColors.accent : AereWidgetColors.inkSecondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(5 + index * 2))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct DictationButtons: View {
    let onDark: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button(intent: CancelAereDictationIntent()) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(onDark ? .white : AereWidgetColors.ink)
                    .frame(width: 36, height: 36)
                    .background(onDark ? Color.white.opacity(0.18) : AereWidgetColors.ink.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")

            Button(intent: StopAereDictationIntent()) {
                Text("Done")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(onDark ? AereWidgetColors.ink : AereWidgetColors.paper)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(onDark ? Color.white : AereWidgetColors.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish dictation")
        }
    }
}
