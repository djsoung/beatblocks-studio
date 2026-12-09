import SwiftUI

struct FirstUseCalibrationAnchors: PreferenceKey {
    enum Target: Hashable { case control, card }

    static let defaultValue: [Target: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Target: Anchor<CGRect>],
                       nextValue: () -> [Target: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, next in next }
    }
}

struct BeatGridControls: View {
    enum Layout: Equatable { case popover, strip }

    private enum Field: Hashable { case tempo, firstBeat }

    @ObservedObject var model: SessionModel
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    let source: SourceMedia
    var sourceCursor: (() -> Double)? = nil
    var layout: Layout = .popover
    var firstBeatDraft: Binding<String>? = nil
    var permitsTimelineRecut = true
    var calibrationScale: Double? = nil
    var tempoTap = 0
    var tutorial: Binding<BeatGridGuideState.Step?>? = nil

    @State private var tempoText = ""
    @State private var localFirstBeatText = ""
    @State private var applied = false
    @State private var lastTap: TimeInterval?
    @State private var tapIntervals: [TimeInterval] = []
    @FocusState private var focusedField: Field?

    private let jade = BeatBlocksPalette.cue
    private var firstBeatInput: Binding<String> { firstBeatDraft ?? $localFirstBeatText }
    private var firstBeatText: String { firstBeatInput.wrappedValue }

    var body: some View {
        Group {
            switch layout {
            case .popover: popover
            case .strip: calibrationStrip
            }
        }
        .onAppear(perform: loadValues)
        .onChange(of: source.id) { _, _ in loadValues() }
        .onChange(of: tempoTap) { _, _ in
            if layout == .strip, model.busy == nil, focusedField == nil { tapTempo() }
        }
        .onChange(of: source.bpm) { _, value in tempoText = value.map(display) ?? "" }
        .onChange(of: source.firstBeat) { _, value in firstBeatInput.wrappedValue = display(value) }
        .accessibilityElement(children: .contain)
        .environment(\.locale, language.locale)
    }

    private var popover: some View {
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
                playheadButton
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
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    stripLabel("拍速 BPM")
                    tempoField.frame(width: 64)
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
                        tutorialAnchor(.calibrate, around: playheadButton)
                        tutorialAnchor(.apply, around: applyButton)
                    }
                    HStack(spacing: 6) { analysisButtons }
                }
                Spacer(minLength: 4)
                tapButton.disabled(model.busy != nil)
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
        TextField("0.000", text: firstBeatInput)
            .monospacedDigit()
            .accessibilityLabel("原曲第一拍的秒數")
            .help("輸入從原曲開頭算起的秒數")
            .focused($focusedField, equals: .firstBeat)
    }

    private var tapButton: some View {
        Button(action: tapTempo) {
            HStack(spacing: 6) {
                Label("跟著拍點按", systemImage: "hand.tap")
                if layout == .strip {
                    Text(verbatim: "Tab")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .help("連續跟拍點按至少四下，估算 BPM")
    }

    private func tutorialAnchor<Control: View>(_ step: BeatGridGuideState.Step, around control: Control) -> some View {
        let highlighted = tutorial?.wrappedValue == step
        return control
            .anchorPreference(key: FirstUseCalibrationAnchors.self, value: .bounds) {
                highlighted ? [.control: $0] : [:]
            }
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(jade.opacity(0.8), lineWidth: 1)
                        .padding(-2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private var nudgeButtons: some View {
        Button("−10 ms", systemImage: "arrow.left") { nudgeFirstBeat(-0.010) }
            .accessibilityLabel("第一拍提早 10 毫秒")
            .help("第一拍提早 10 毫秒")
        Button("+10 ms", systemImage: "arrow.right") { nudgeFirstBeat(0.010) }
            .accessibilityLabel("第一拍延後 10 毫秒")
            .help("第一拍延後 10 毫秒")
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

    private var playheadButton: some View {
        let canLocate = sourceCursor != nil || model.sourceTimeAtPlayhead(for: source.id) != nil
        return Button("校準第一拍", systemImage: "scope") {
            guard let time = sourceCursor?() ?? model.sourceTimeAtPlayhead(for: source.id) else { return }
            firstBeatInput.wrappedValue = SourceFirstBeatCalibration.draft(time, in: source, scale: calibrationScale)
            applied = false
            focusedField = nil
            if tutorial?.wrappedValue == .calibrate { tutorial?.wrappedValue = .apply }
        }
        .help(canLocate
              ? "以播放頭位置設定第一拍，再按套用拍格"
              : "先把播放頭移到這首歌在時間軸上的片段")
        .disabled(!canLocate || model.busy != nil)
    }

    private var applyButton: some View {
        Button(action: apply) {
            Text("套用拍格")
                .foregroundStyle(BeatBlocksPalette.onCue)
        }
        .buttonStyle(.borderedProminent)
        .tint(jade)
        .disabled(tempo == nil || firstBeat == nil || !canApply || model.busy != nil)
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
        if layout == .popover, permitsTimelineRecut, model.recutTarget(for: source.id) != nil {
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
        SourceFirstBeatCalibration.time(from: firstBeatText, in: source)
    }

    private var hasChanges: Bool { tempo != source.bpm || firstBeat != source.firstBeat }
    private var canApply: Bool { hasChanges || tutorial?.wrappedValue == .apply }

    private var validationMessage: String? {
        if !tempoText.isEmpty && tempo == nil { return "BPM 須介於 20 到 400。" }
        if !firstBeatText.isEmpty && firstBeat == nil { return "第一拍須落在原曲時間內。" }
        return nil
    }

    private func apply() {
        guard model.busy == nil, canApply, let tempo, let firstBeat else { return }
        if hasChanges { model.updateBeatGrid(source.id, bpm: tempo, firstBeat: firstBeat) }
        if let saved = model.media(source.id), saved.bpm == tempo, saved.firstBeat == firstBeat {
            focusedField = nil
            applied = true
            if tutorial?.wrappedValue != nil { tutorial?.wrappedValue = nil }
        }
    }

    private func loadValues() {
        tempoText = source.bpm.map(display) ?? ""
        firstBeatInput.wrappedValue = display(source.firstBeat)
        applied = false
        lastTap = nil
        tapIntervals.removeAll()
    }

    private func nudgeFirstBeat(_ delta: Double) {
        let time = (firstBeat ?? source.firstBeat) + delta
        firstBeatInput.wrappedValue = SourceFirstBeatCalibration.draft(time, in: source, scale: calibrationScale)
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
        SourceFirstBeatCalibration.numberInput(text)
    }

    private func display(_ value: Double) -> String { SourceFirstBeatCalibration.display(value) }
}

enum SourceFirstBeatCalibration {
    static func numberInput(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
    }

    static func display(_ value: Double) -> String { String(format: "%.3f", value) }

    static func time(from text: String, in source: SourceMedia) -> Double? {
        let input = numberInput(text)
        let value = input == display(source.firstBeat) ? source.firstBeat : Double(input)
        guard let value, value.isFinite, value >= 0, value < source.duration else { return nil }
        return value
    }

    static func draft(_ time: Double, in source: SourceMedia, scale: Double?) -> String {
        let drawingScale = min(100_000_000, max(1, scale ?? 1))
        // The displayed draft must resolve finer than a screen point at the current zoom.
        let places = max(3, Int(ceil(log10(drawingScale))) + 1)
        let last = max(0, source.duration - pow(10, -Double(places)))
        let bounded = min(max(0, time), last)
        return String(format: "%.*f", places, bounded)
    }
}
