import SwiftUI

struct ClipOutControls: View {
    let clip: TimelineClip
    let onSelect: (ClipOutPreset) -> Void
    let onToggle: (Bool) -> Void
    let onDivision: (ClipOutBeatDivision) -> Void
    let onMix: (Double) -> Void

    private var preset: ClipOutPreset { clip.outPreset ?? .echoOut }
    private var enabled: Bool { clip.isOutEffectEnabled }
    private let divisions: [ClipOutBeatDivision] = [.eighth, .quarter, .half, .one]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("片尾效果", systemImage: "waveform.badge.minus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BeatBlocksPalette.secondary)
            VStack(spacing: 0) {
                effectPicker
                    .padding(.horizontal, 3)
                    .padding(.vertical, 3)
                Divider()
                HStack(spacing: 3) {
                    enableButton
                    Spacer(minLength: 1)
                    beatPicker
                    Spacer(minLength: 1)
                    mixDial
                }
                .padding(5)
            }
            .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(BeatBlocksPalette.line).allowsHitTesting(false) }
        }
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
                .foregroundStyle(enabled ? BeatBlocksPalette.onAccent : BeatBlocksPalette.ink)
                .frame(width: 34, height: 24)
                .background(enabled ? BeatBlocksPalette.accent : BeatBlocksPalette.control,
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(enabled ? Text("停用片尾效果") : Text("開啟片尾效果"))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .help("開關片尾效果，保留效果設定")
    }

    private var beatPicker: some View {
        let selected = clip.outBeatDivision ?? .one
        let index = divisions.firstIndex(of: selected) ?? divisions.count - 1
        return HStack(spacing: 1) {
            arrow("minus", label: "縮短效果拍數") { onDivision(divisions[index - 1]) }
                .disabled(index == 0)
            Menu {
                ForEach(divisions.reversed(), id: \.self) { division in
                    Button {
                        onDivision(division)
                    } label: {
                        if clip.outBeatDivision == division { Label(division.displayValue, systemImage: "checkmark") }
                        else { Text(division.displayValue) }
                    }
                }
            } label: {
                let legacy = clip.outPreset != nil && clip.outBeatDivision == nil
                Text(verbatim: legacy ? "–" : selected.displayValue)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 24, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("效果拍數")
            .accessibilityValue(Text(verbatim: clip.outPreset != nil && clip.outBeatDivision == nil
                                     ? AppText.label("原設定") : selected.displayValue))
            arrow("plus", label: "增加效果拍數") { onDivision(divisions[index + 1]) }
                .disabled(index == divisions.count - 1)
        }
        .help(preset.beatExplanation)
    }

    private var mixDial: some View {
        HStack(spacing: 2) {
            Text(verbatim: "D").accessibilityHidden(true)
            DJMixerDial(title: "乾濕比例", caption: "", value: clip.outEffectStrength,
                        range: 0...1, step: 0.05, size: 25, tint: BeatBlocksPalette.accent,
                        resetValue: 1, display: { "\(Int(($0 * 100).rounded()))%" }, onChange: onMix)
            Text(verbatim: "W").accessibilityHidden(true)
        }
        .font(.system(size: 8, weight: .medium, design: .monospaced))
        .foregroundStyle(BeatBlocksPalette.secondary)
        .help("D 是乾聲，W 是效果強度")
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

private extension ClipOutBeatDivision {
    var displayValue: String {
        switch self {
        case .one: "1"
        case .half: "1/2"
        case .quarter: "1/4"
        case .eighth: "1/8"
        }
    }
}
