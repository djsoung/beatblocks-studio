import SwiftUI

struct SourceDJPanel: View {
    let source: SourceMedia
    let settings: SourceAuditionSettings
    let isOriginal: Bool
    let onOriginal: (Bool) -> Void
    let onChange: (SourceAuditionSettings) -> Void

    private let tint = BeatBlocksPalette.cue
    private let rateRange = 0.5...2.0
    private var auditionMode: Binding<Bool> { Binding(get: { isOriginal }, set: onOriginal) }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("試聽方式")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                Picker("試聽方式", selection: auditionMode) {
                    Text("原音").tag(true)
                    Text(verbatim: "DJ").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)
                .help("比較 DJ 調整前後的聲音")
            }
            separator
            tempo
            separator
            HStack(spacing: 13) {
                equalizer("高頻", caption: "Hi", key: \.highDB)
                equalizer("中頻", caption: "Mid", key: \.midDB)
                equalizer("低頻", caption: "Lo", key: \.lowDB)
                Button("重置 EQ") {
                    change { $0.mixer = $0.mixer.resettingEQ }
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(!settings.mixer.hasEQ)
                .help("將高、中、低頻歸零")
                DJMixerDial(title: "濾波", caption: "FLT", value: settings.mixer.filter,
                            range: TrackDJMixer.filterRange, step: 0.05, size: 32, tint: tint,
                            display: filterValue, onChange: { value in change { $0.mixer.filter = value } })
            }
            separator
            volume
            Spacer(minLength: 8)
            Button("重置 DJ 設定", systemImage: "arrow.counterclockwise") {
                onChange(SourceAuditionSettings())
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .disabled(settings == SourceAuditionSettings())
            .help("將速度、音量、EQ 和濾波回到預設")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .frame(height: 77)
        .background(BeatBlocksPalette.panel)
    }

    private var separator: some View {
        Rectangle()
            .fill(BeatBlocksPalette.line)
            .frame(width: 1, height: 45)
            .accessibilityHidden(true)
    }

    private var tempo: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if let originalBPM = source.bpm, originalBPM.isFinite, originalBPM > 0 {
                    DJTempoField(bpm: originalBPM * settings.rate,
                                 range: (originalBPM * rateRange.lowerBound)...(originalBPM * rateRange.upperBound),
                                 tint: tint, font: .system(size: 13, weight: .semibold, design: .monospaced),
                                 onChange: { changeRate(to: $0 / originalBPM) })
                        .frame(width: 69, height: 21)
                        .id(source.id)
                } else {
                    Text("—")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                        .frame(width: 69, height: 21)
                        .help("請先用拍格校正設定原曲 BPM")
                }
                Text(verbatim: "BPM")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                Toggle("鎖定音高", isOn: Binding(
                    get: { settings.preservePitch },
                    set: { value in change { $0.preservePitch = value } }
                ))
                .toggleStyle(.checkbox)
                .fixedSize()
                .font(.system(size: 11))
            }

            HStack(spacing: 4) {
                Button("降低速度", systemImage: "minus") { changeRate(to: settings.rate - 0.01) }
                    .disabled(settings.rate <= rateRange.lowerBound)
                Text(settings.rate.formatted(.percent.precision(.fractionLength(1))))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .frame(minWidth: 55)
                Button("提高速度", systemImage: "plus") { changeRate(to: settings.rate + 0.01) }
                    .disabled(settings.rate >= rateRange.upperBound)
                Button("重置速度", systemImage: "arrow.uturn.backward") { changeRate(to: 1) }
                    .disabled(settings.rate == 1)
                    .help("將試聽速度還原到 100%")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
        }
    }

    private var volume: some View {
        HStack(spacing: 7) {
            DJMixerFader(volume: settings.volume, tint: tint, title: "試聽音量",
                         onChange: { value in change { $0.volume = value } })
                .frame(width: 17, height: 47)
            VStack(alignment: .leading, spacing: 3) {
                Text("試聽音量")
                    .font(.system(size: 11, weight: .semibold))
                Text(settings.volume.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            .accessibilityHidden(true)
        }
    }

    private func equalizer(_ title: String, caption: String, key: WritableKeyPath<TrackDJMixer, Double>) -> some View {
        DJMixerDial(title: title, caption: caption, value: settings.mixer[keyPath: key], range: TrackDJMixer.eqRange,
                    step: 1, size: 32, tint: tint, centerValue: 0,
                    display: { $0 == 0 ? "0 dB" : String(format: "%+.1f dB", $0) },
                    onChange: { value in change { $0.mixer[keyPath: key] = value } })
    }

    private func filterValue(_ value: Double) -> String {
        guard value != 0 else { return AppText.label("關閉") }
        let mode = AppText.label(value < 0 ? "低通" : "高通")
        return "\(mode) \(abs(value).formatted(.percent.precision(.fractionLength(0))))"
    }

    private func changeRate(to rate: Double) {
        let bounded = min(rateRange.upperBound, max(rateRange.lowerBound, rate))
        change { $0.rate = abs(bounded - 1) < 1e-9 ? 1 : bounded }
    }

    private func change(_ edit: (inout SourceAuditionSettings) -> Void) {
        var result = settings
        edit(&result)
        onChange(result)
    }
}
