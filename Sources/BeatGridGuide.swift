import SwiftUI

struct BeatGridGuideBanner: View {
    let notice: BeatGridGuideState.Notice
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(AppText.label(notice.title))
                    .font(.system(size: 12, weight: .semibold))
                Text(AppText.label(notice.directions))
                    .font(.system(size: 11))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉拍格提示")
            .help("關閉拍格提示")
        }
        .padding(.vertical, 8)
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .background(BeatBlocksPalette.cue.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(BeatBlocksPalette.cue.opacity(0.28), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }
}
