import SwiftUI

struct PlaybackLoopButton: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        let enabled = model.loopPlaybackEnabled
        Button(action: model.toggleLoopPlayback) {
            Image(systemName: "repeat")
                .frame(width: 16)
        }
        .buttonStyle(EditorButton(primary: enabled))
        .accessibilityLabel("循環播放")
        .accessibilityValue(AppText.label(enabled ? "已開啟" : "關閉"))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .help(AppText.label(enabled ? "關閉循環播放" : "開啟循環播放"))
    }
}
