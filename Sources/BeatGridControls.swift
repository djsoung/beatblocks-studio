import SwiftUI

struct BeatGridControls: View {
    enum Layout { case popover, strip }

    private enum Field: Hashable { case tempo, firstBeat }

    @ObservedObject var model: SessionModel
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    let source: SourceMedia
    var sourceCursor: Double? = nil
    var layout: Layout = .popover

    @State private var tempoText = ""
    @State private var firstBeatText = ""
    @State private var applied = false
    @State private var lastTap: TimeInterval?
    @State private var tapIntervals: [TimeInterval] = []
    @FocusState private var focusedField: Field?

    private let jade = BeatBlocksPalette.cue

    var body: some View {
        Group {
            switch layout {
            case .popover: popover
            case .strip: calibrationStrip
            }
        }
        .onAppear(perform: loadValues)
        .onChange(of: source.id) { _, _ in loadValues() }
        .onChange(of: source.bpm) { _, value in tempoText = value.map(display) ?? "" }
        .onChange(of: source.firstBeat) { _, value in firstBeatText = display(value) }
        .accessibilityElement(children: .contain)
        .environment(\.locale, language.locale)
    }

    private var popover: some View {
        let playheadTime = sourceCursor ?? model.sourceTimeAtPlayhead(for: source.id)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("原曲拍格", systemImage: "metronome")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(source.label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text("拍速 BPM")
                    tempoField
                }
                GridRow {
                    Text("第一拍（秒）")
                    firstBeatField
                }
            }
            .font(.system(size: 12))
            .textFieldStyle(.roundedBorder)
            .onSubmit(apply)
            .disabled(model.busy != nil)

            HStack(spacing: 6) {
                tapButton
                Spacer(minLength: 0)
                nudgeButtons
            }
            .controlSize(.small)
            .disabled(model.busy != nil)
            feedback

            HStack(spacing: 8) {
                playheadButton(playheadTime)
                Spacer(minLength: 0)
                applyButton
            }
            .controlSize(.small)

            analysisButtons
        }
        .frame(width: 270)
        .padding(14)
    }

    private var calibrationStrip: some View {
        let playheadTime = sourceCursor ?? model.sourceTimeAtPlayhead(for: source.id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    stripLabel("拍速 BPM")
                    HStack(spacing: 6) {
                        tempoField.frame(width: 64)
                        tapButton
                    }
                }
                .disabled(model.busy != nil)
                stripSeparator
                VStack(alignment: .leading, spacing: 6) {
                    stripLabel("第一拍（秒）")
                    HStack(spacing: 6) {
                        firstBeatField.frame(width: 81)
                        nudgeButtons
                    }
                }
                .disabled(model.busy != nil)
                stripSeparator
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        playheadButton(playheadTime)
                        applyButton
                    }
                    HStack(spacing: 6) { analysisButtons }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .onSubmit(apply)
            HStack(spacing: 8) { feedback }
                .lineLimit(1)
                .frame(height: 12, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 77)
        .background(BeatBlocksPalette.panel)
        .accessibilityLabel("原曲拍格")
    }

    private func stripLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(BeatBlocksPalette.secondary)
            .accessibilityHidden(true)
    }

    private var stripSeparator: some View {
        Rectangle()
            .fill(BeatBlocksPalette.line)
            .frame(width: 1, height: 43)
            .accessibilityHidden(true)
    }

    private var tempoField: some View {
        TextField("未設定", text: $tempoText)
            .monospacedDigit()
            .accessibilityLabel("拍速 BPM")
            .help("輸入每分鐘拍數，可用範圍為 20 到 400")
            .focused($focusedField, equals: .tempo)
    }

    private var firstBeatField: some View {
        TextField("0.000", text: $firstBeatText)
            .monospacedDigit()
            .accessibilityLabel("原曲第一拍的秒數")
            .help("輸入從原曲開頭算起的秒數")
            .focused($focusedField, equals: .firstBeat)
    }

    private var tapButton: some View {
        Button("跟著拍點按", systemImage: "hand.tap", action: tapTempo)
            .help("連續跟拍點按至少四下，估算 BPM")
    }

    @ViewBuilder private var nudgeButtons: some View {
        Button("−10 ms") { nudgeFirstBeat(-0.010) }
            .accessibilityLabel("第一拍提早 10 毫秒")
        Button("+10 ms") { nudgeFirstBeat(0.010) }
            .accessibilityLabel("第一拍延後 10 毫秒")
    }

    @ViewBuilder private var feedback: some View {
        if lastTap != nil, tapIntervals.count < 3 {
            Text("已點按 \(tapIntervals.count + 1) 下，再跟著拍子點按。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        if let error = validationMessage {
            Text(AppText.label(error))
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        } else if applied, !hasChanges {
            Label("已套用", systemImage: "checkmark")
                .font(.system(size: 11))
                .foregroundStyle(jade)
        }
    }

    private func playheadButton(_ playheadTime: Double?) -> some View {
        Button("從播放頭填入", systemImage: "scope") {
            guard let time = playheadTime else { return }
            firstBeatText = display(time)
            applied = false
            focusedField = nil
        }
        .help(playheadTime == nil
              ? "先把播放頭移到這首歌在時間軸上的片段"
              : "將播放頭對應的原曲時間填入第一拍，再按套用拍格")
        .disabled(playheadTime == nil || model.busy != nil)
    }

    private var applyButton: some View {
        Button(action: apply) {
            Text("套用拍格")
                .foregroundStyle(BeatBlocksPalette.onCue)
        }
        .buttonStyle(.borderedProminent)
        .tint(jade)
        .disabled(tempo == nil || firstBeat == nil || !hasChanges || model.busy != nil)
    }

    @ViewBuilder private var analysisButtons: some View {
        Button("重新分析段落", systemImage: "arrow.clockwise") {
            guard let tempo, let firstBeat else { return }
            focusedField = nil
            applied = false
            model.reanalyzeSource(source.id, bpm: tempo, firstBeat: firstBeat)
        }
        .controlSize(.small)
        .disabled(tempo == nil || firstBeat == nil || model.busy != nil)
        .help("以這組 BPM 和第一拍更新段落建議，時間軸上的片段維持原位")
        if model.recutTarget(for: source.id) != nil {
            Button("重新分析並切割", systemImage: "scissors") {
                guard let tempo, let firstBeat else { return }
                focusedField = nil
                applied = false
                model.reanalyzeAndRecut(source.id, bpm: tempo, firstBeat: firstBeat)
            }
            .controlSize(.small)
            .disabled(tempo == nil || firstBeat == nil || model.busy != nil)
            .help("依目前的 BPM 和第一拍，重切時間軸上這首歌的自動段落")
        }
    }

    private var tempo: Double? {
        let input = numberInput(tempoText)
        let value = source.bpm.map(display) == input ? source.bpm : Double(input)
        guard let value, value.isFinite, (20...400).contains(value) else { return nil }
        return value
    }

    private var firstBeat: Double? {
        let input = numberInput(firstBeatText)
        let value = input == display(source.firstBeat) ? source.firstBeat : Double(input)
        guard let value, value.isFinite, value >= 0, value < source.duration else { return nil }
        return value
    }

    private var hasChanges: Bool { tempo != source.bpm || firstBeat != source.firstBeat }

    private var validationMessage: String? {
        if !tempoText.isEmpty && tempo == nil { return "BPM 須介於 20 到 400。" }
        if !firstBeatText.isEmpty && firstBeat == nil { return "第一拍須落在原曲時間內。" }
        return nil
    }

    private func apply() {
        guard model.busy == nil, hasChanges, let tempo, let firstBeat else { return }
        model.updateBeatGrid(source.id, bpm: tempo, firstBeat: firstBeat)
        if let saved = model.media(source.id), saved.bpm == tempo, saved.firstBeat == firstBeat {
            focusedField = nil
            applied = true
        }
    }

    private func loadValues() {
        tempoText = source.bpm.map(display) ?? ""
        firstBeatText = display(source.firstBeat)
        applied = false
        lastTap = nil
        tapIntervals.removeAll()
    }

    private func nudgeFirstBeat(_ delta: Double) {
        let latest = max(0, source.duration - 0.001)
        firstBeatText = display(min(latest, max(0, (firstBeat ?? source.firstBeat) + delta)))
        focusedField = nil
        applied = false
    }

    private func tapTempo() {
        let now = ProcessInfo.processInfo.systemUptime
        focusedField = nil
        guard let previous = lastTap else {
            lastTap = now
            return
        }
        let interval = now - previous
        guard interval >= 0.15 else { return }
        lastTap = now
        if interval > 3 {
            tapIntervals.removeAll()
            return
        }
        tapIntervals = Array((tapIntervals + [interval]).suffix(6))
        guard tapIntervals.count >= 3 else { return }
        let sorted = tapIntervals.sorted()
        let center = (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
        tempoText = display(60 / center)
        applied = false
    }

    private func numberInput(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
    }

    private func display(_ value: Double) -> String { String(format: "%.3f", value) }
}
