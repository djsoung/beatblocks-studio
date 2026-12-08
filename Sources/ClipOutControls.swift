import SwiftUI

struct ClipOutControls: View {
    let clip: TimelineClip
    let onSelect: (ClipOutPreset) -> Void
    let onToggle: (Bool) -> Void
    let onDivision: (ClipOutBeatDivision) -> Void
    let onMix: (Double) -> Void
    let onRoute: (Set<StemPart>?) -> Void

    private var preset: ClipOutPreset { clip.outPreset ?? .echoOut }
    private var enabled: Bool { clip.isOutEffectEnabled }
    private var beatValue: ClipOutBeatDivision? {
        clip.outBeatDivision ?? (clip.outPreset == nil ? .one : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                effectPicker
                enableButton
            }
            ClipFXBeatPicker(value: beatValue, onChange: onDivision)
                .help(beatValue == nil ? AppText.label("原設定") + " · " + preset.beatExplanation : preset.beatExplanation)
            ClipFXAmount("D/W", value: clip.outEffectStrength, onCommit: onMix)
                .accessibilityLabel("乾濕比例")
                .help("調整原聲和效果聲的比例")
            Divider()
            EffectStemRoutingControls(selection: clip.outEffectRoute, effect: .clipOut, onChange: onRoute)
        }
        .padding(7)
        .controlSize(.small)
        .font(.system(size: 11))
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(BeatBlocksPalette.line).allowsHitTesting(false) }
    }

    private var effectPicker: some View {
        HStack(spacing: 3) {
            arrow("chevron.left", label: "上一個片尾效果") { stepPreset(-1) }
            Menu {
                ForEach(ClipOutPreset.allCases, id: \.self) { choice in
                    Button {
                        onSelect(choice)
                    } label: {
                        if choice == preset { Label(choice.title, systemImage: "checkmark") }
                        else { Text(choice.title) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(preset.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("選擇片尾效果")
            .accessibilityValue(Text(preset.title))
            .help(preset.explanation)
            arrow("chevron.right", label: "下一個片尾效果") { stepPreset(1) }
        }
    }

    private var enableButton: some View {
        Button { onToggle(!enabled) } label: {
            Text(verbatim: enabled ? "ON" : "OFF")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .frame(minWidth: 27)
        }
        .buttonStyle(EditorButton(primary: enabled))
        .accessibilityLabel(enabled ? Text("停用片尾效果") : Text("開啟片尾效果"))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .help("開關片尾效果，保留效果設定")
    }

    private func arrow(_ icon: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 19, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func stepPreset(_ direction: Int) {
        let presets = ClipOutPreset.allCases
        guard let index = presets.firstIndex(of: preset) else { return }
        onSelect(presets[(index + direction + presets.count) % presets.count])
    }
}
private extension ClipOutPreset {
    var title: String {
        switch self {
        case .echoOut: "Echo Out"
        case .reverbOut: "Reverb Out"
        case .vinylBrake: "Vinyl Brake"
        }
    }

    var explanation: String {
        switch self {
        case .echoOut: AppText.label("從片段結尾送出逐漸衰減的回聲")
        case .reverbOut: AppText.label("從片段結尾送出逐漸衰減的殘響")
        case .vinylBrake: AppText.label("在片段結束前逐漸降速、降調並煞停")
        }
    }

    var beatExplanation: String {
        switch self {
        case .echoOut: AppText.label("以片段目前速度的 BPM 計算每次回聲的間隔")
        case .reverbOut: AppText.label("以片段目前速度的 BPM 計算片尾殘響長度")
        case .vinylBrake: AppText.label("用片段目前的 BPM 設定煞停時間")
        }
    }
}
