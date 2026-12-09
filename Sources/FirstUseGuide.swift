import SwiftUI

struct FirstUseGuidePresentation {
    let tip: FirstUseTip
    let dismiss: () -> Void
}

struct FirstUseGuideCard: View {
    enum Pointer { case none, above }

    let presentation: FirstUseGuidePresentation
    let pointer: Pointer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if pointer == .above { arrow }
            HStack(alignment: .top, spacing: 6) {
                Text(AppText.label(presentation.tip.message))
                    .font(.system(size: 11))
                    .foregroundStyle(BeatBlocksPalette.ink)
                    .fixedSize(horizontal: presentation.tip == .importSong, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 5)
                Button(action: presentation.dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppText.label("關閉首次操作提示"))
                .accessibilityIdentifier("dismiss-first-use-\(presentation.tip.rawValue)")
            }
            .padding(.leading, 9)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(BeatBlocksPalette.accent.opacity(0.65))
                    .allowsHitTesting(false)
            }
        }
        .environment(\.isEnabled, true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("first-use-\(presentation.tip.rawValue)")
    }

    private var arrow: some View {
        Image(systemName: "triangle.fill")
            .font(.system(size: 8))
            .foregroundStyle(BeatBlocksPalette.accent)
            .padding(.leading, 11)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
