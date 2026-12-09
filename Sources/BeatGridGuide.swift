import SwiftUI

struct BeatGridGuideHint: View {
    let step: BeatGridGuideState.Step
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "lightbulb")
                .foregroundStyle(BeatBlocksPalette.cue)
                .accessibilityHidden(true)
            Text(AppText.label(step.instructions))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(BeatBlocksPalette.secondary)
            .accessibilityLabel(AppText.label("略過拍格教學"))
            .accessibilityIdentifier("dismiss-beat-grid-tutorial")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(BeatBlocksPalette.ink)
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .padding(.vertical, 2)
        .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(BeatBlocksPalette.cue.opacity(0.45))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(step == .calibrate ? "beat-grid-tutorial-calibrate" : "beat-grid-tutorial-apply")
    }
}
