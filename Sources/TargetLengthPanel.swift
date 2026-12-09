import SwiftUI

/// Shortens the selected song to a typed length, removing whole eight-counts.
struct TargetLengthPanel: View {
    @ObservedObject var model: SessionModel
    let clip: TimelineClip
    @AppStorage("beatblocks.targetLength") private var target = 150.0
    @AppStorage("beatblocks.targetLengthFit") private var fit: TargetLengthFit = .nearest
    @State private var text = ""
    @FocusState private var editing: Bool

    private static let presets: [Double] = [60, 90, 120, 150, 180, 210]

    var body: some View {
        let preview = model.targetLengthPreview(for: clip.id, target: target, fit: fit)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("目標長度").foregroundStyle(BeatBlocksPalette.secondary)
                Spacer(minLength: 4)
                TextField("2:30", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 66)
                    .focused($editing)
                    .onSubmit { text = inputText(target) }
                    .accessibilityLabel("目標長度")
                    .help("輸入分:秒，例如 2:30，或直接輸入秒數")
                Menu {
                    ForEach(Self.presets, id: \.self) { seconds in
                        Button(TargetLengthEditor.formatDuration(seconds)) {
                            target = seconds
                            text = inputText(seconds)
                        }
                    }
                } label: {
                    Image(systemName: "clock")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("常用長度")
                .help("常用長度")
            }
            Picker("長度方式", selection: $fit) {
                Text("最接近").tag(TargetLengthFit.nearest)
                Text("不超過").tag(TargetLengthFit.atMost)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("「不超過」會選不超過目標的最長結果，適合有時間上限的比賽與演出")
            if let preview {
                summary(preview)
            } else if fit == .atMost, let minimum = model.targetLengthMinimumDuration(for: clip.id),
                      target + 0.000_001 < minimum {
                Text(AppText.format("目標太短，保留開頭和結尾至少需要 %.1f 秒。", minimum))
                    .font(.system(size: 11))
                    .foregroundStyle(BeatBlocksPalette.secondary)
            } else {
                Text("需要拍格，且片段至少有三個八拍。")
                    .font(.system(size: 11))
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
        }
        .onAppear { text = inputText(target) }
        .onChange(of: text) { _, value in
            if let seconds = TargetLengthEditor.parseDuration(value) { target = seconds }
        }
        .onChange(of: editing) { _, focused in
            if !focused { text = inputText(target) }
        }
    }

    private func summary(_ preview: TargetLengthPreview) -> some View {
        let plan = preview.plan
        return VStack(alignment: .leading, spacing: 6) {
            TargetLengthStrip(plan: plan)
                .frame(height: 14)
            HStack(spacing: 6) {
                Text("剪後長度").foregroundStyle(BeatBlocksPalette.secondary)
                Spacer(minLength: 4)
                Text(TargetLengthEditor.formatDuration(preview.duration))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Text(AppText.format("%+.1f 秒", preview.duration - target))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            Group {
                if plan.removesAudio {
                    Text(AppText.format("原長 %@・刪除 %lld 個八拍・%lld 個接點",
                                        TargetLengthEditor.formatDuration(preview.originalDuration),
                                        plan.removedCount, plan.joinCount))
                } else {
                    Text(AppText.format("原長 %@，已符合目標", TargetLengthEditor.formatDuration(preview.originalDuration)))
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(BeatBlocksPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Button("套用指定長度") { model.applyTargetLength(target, fit: fit, to: clip.id) }
                .buttonStyle(EditorButton(primary: true))
                .disabled(!plan.removesAudio)
                .help("保留前奏、結尾與第一次副歌，優先刪除重複段落。接點落在八拍上並加短交叉淡化，可復原。")
        }
    }

    private func inputText(_ seconds: Double) -> String {
        let whole = seconds.rounded()
        guard abs(seconds - whole) >= 0.05 else { return TargetLengthEditor.formatDuration(seconds) }
        return String(format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }
}

/// Kept eight-counts in the accent color, removed ones dimmed.
private struct TargetLengthStrip: View {
    let plan: TargetLengthPlan

    var body: some View {
        Canvas { context, size in
            guard let first = plan.units.first, let last = plan.units.last, last.end > first.start else { return }
            let span = last.end - first.start
            for (unit, kept) in zip(plan.units, plan.kept) {
                let x = (unit.start - first.start) / span * size.width
                let width = max(1, unit.duration / span * size.width - 1)
                let rect = CGRect(x: x, y: kept ? 0 : size.height * 0.3, width: width,
                                  height: kept ? size.height : size.height * 0.4)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(kept ? BeatBlocksPalette.accent : BeatBlocksPalette.secondary.opacity(0.35)))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(AppText.format("保留 %lld 個八拍，刪除 %lld 個",
                                           plan.kept.count - plan.removedCount, plan.removedCount))
        .help("亮色是保留的八拍，暗色是會刪除的八拍")
    }
}
