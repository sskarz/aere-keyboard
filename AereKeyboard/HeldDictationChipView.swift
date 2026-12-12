import SwiftUI
import UIKit

/// The bar's hand-drawn Paste chip for a held dictation (`HeldDictationChip`): "Dictation stopped at 0:44 · Paste"
/// on an ink chip, and a small ink ✕ after it that forgets the dictation. Nothing animates. Taps are handled by
/// `SuggestionTapLayer` by position: the trailing `dismissWidth` is ✕ (zone `.dismissHeldDictation`), the rest
/// Paste (zone `.pasteDictation`, only once it's ready).
struct HeldDictationChipView: View {
    let chip: HeldDictationChip
    let keyText: Color
    let secondaryText: Color
    /// The bar's chip line: the capsule's height and top (`KeyboardLayoutMetrics.barChip`).
    let chipFrame: (height: CGFloat, top: CGFloat)

    /// The ✕ at the chip's trailing end, shared with the tap layer.
    static let dismissWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                InkIconView(systemName: "text.badge.plus", size: 13, lineWidth: 1.4)
                Text(chip.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
                Text("·")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(secondaryText)
                    .accessibilityHidden(true)
                Text(chip.actionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(chip.phase == .ready ? keyText : secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .modifier(ReadyUnderline(isReady: chip.phase == .ready, color: keyText))
            }
            .foregroundStyle(keyText)
            .padding(.horizontal, 12)
            .frame(height: chipFrame.height)
            .background(InkChipFace(seed: 67, cornerRadius: nil))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chip.accessibilityLabel)
            .accessibilityAddTraits(chip.phase == .ready ? .isButton : [])
            .accessibilityIdentifier("keyboard.dictation.pasteDictation")

            // A template image, not a Shape: a Shape-only label makes XCUITest report it in the extension's coordinates.
            Image(uiImage: Self.crossImage)
                .renderingMode(.template)
                .foregroundStyle(secondaryText)
                .frame(width: Self.dismissWidth - 8, height: chipFrame.height)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel("Dismiss Dictation")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("keyboard.dictation.dismissHeld")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .offset(y: chipFrame.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension HeldDictationChipView {
    /// The ✕'s ink cross (`InkCross`, 9 pt) drawn once as a template image.
    static let crossImage: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let side: CGFloat = 9, pad: CGFloat = 1.6
        return UIGraphicsImageRenderer(size: CGSize(width: side + 2 * pad, height: side + 2 * pad), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.addPath(InkCross(seed: 47).path(in: CGRect(x: pad, y: pad, width: side, height: side)).cgPath)
            cg.setLineWidth(1.6)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }()
}

/// "Paste" gets the bar's ink underline once it can be tapped.
private struct ReadyUnderline: ViewModifier {
    let isReady: Bool
    let color: Color

    func body(content: Content) -> some View {
        if isReady {
            content.inkUnderlined(color)
        } else {
            content
        }
    }
}
