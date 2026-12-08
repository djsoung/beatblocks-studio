import SwiftUI

enum MasteringScope: Hashable { case singleSong, mainOut }

struct MasteringWorkspace: View {
    @ObservedObject var model: SessionModel
    @State private var draft: MasteringSettings?
    @State private var externalEffectsOpen = false

    private var settings: MasteringSettings { draft ?? model.session.mastering ?? MasteringSettings() }
    private var hasAudio: Bool { model.session.duration > 0 }
    private var monitorPaused: Bool { !model.playing || model.previewingSource }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            MasteringRack(scope: .mainOut, committedSettings: model.session.mastering ?? MasteringSettings(),
                          draft: $draft, monitor: model.masteringMonitor, playing: model.timelinePlaying,
                          position: { model.playhead }, onCommit: { model.setMastering($0) }) {
                if let suggestion = model.masteringSuggestion {
                    MasteringSuggestionCard(suggestion: suggestion, onDiscard: model.discardMasteringSuggestion,
                                             onApply: model.applyMasteringSuggestion)
                }
            }
            .disabled(model.busy != nil)
            Divider()
            transport
        }
        .background(BeatBlocksPalette.canvas)
        .onAppear { model.setMasteringMonitoring(true) }
        .onDisappear {
            finishAdjustment()
            model.setMasteringMonitoring(false)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("多軌混音後的總輸出（Main Out）", systemImage: "slider.horizontal.3")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 5)
            MasteringAnalysisControls(scope: .mainOut, current: settings, hasAudio: hasAudio) { options in
                finishAdjustment()
                model.analyzeMastering(options: options)
            }
            Button("主輸出外掛", systemImage: "puzzlepiece.extension") { externalEffectsOpen.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton(primary: model.session.masterEffect?.bypassed == false))
                .help("主輸出外掛")
                .popover(isPresented: $externalEffectsOpen, arrowEdge: .bottom) { MasterEffectPanel(model: model) }
            auditionSelector
            Button("重置", systemImage: "arrow.counterclockwise") {
                draft = nil
                model.setMastering(nil)
            }
            .buttonStyle(EditorButton())
            .disabled(model.session.mastering == nil)
        }
        .padding(.horizontal, 18)
        .frame(height: 49)
        .background(BeatBlocksPalette.panel)
        .disabled(model.busy != nil)
    }

    private var auditionSelector: some View {
        Picker("調音試聽", selection: Binding(
            get: { model.masteringAuditionBypassed },
            set: { bypassed in
                guard model.busy == nil, bypassed != model.masteringAuditionBypassed else { return }
                finishAdjustment()
                model.setMasteringAuditionBypassed(bypassed)
            }
        )) {
            Text("調音前").tag(true)
            Text("調音後").tag(false)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("調音試聽")
        .help("切換試聽原始混音與調音結果")
        .disabled(!settings.isActive)
    }

    private func finishAdjustment() {
        guard let next = draft else { return }
        draft = nil
        if next != (model.session.mastering ?? MasteringSettings()) { model.setMastering(next) }
    }

    private var transport: some View {
        let end = max(0.001, model.playbackDuration)
        return HStack(spacing: 10) {
            Button("回到開頭", systemImage: "backward.end.fill") { model.seek(0) }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton())
            Button(AppText.label(model.timelinePlaying ? "暫停混音" : "播放混音"),
                   systemImage: model.timelinePlaying ? "pause.fill" : "play.fill", action: model.play)
                .buttonStyle(EditorButton(primary: true))
            PlaybackLoopButton(model: model)
            TimelineView(.animation(minimumInterval: 0.05, paused: monitorPaused)) { _ in
                HStack(spacing: 10) {
                    Text(formatTime(min(model.playhead, end), precise: true))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    Slider(value: Binding(get: { min(model.playhead, end) }, set: model.seek), in: 0...end) {
                        Text("混音播放位置")
                    }
                    .labelsHidden()
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .background(BeatBlocksPalette.panel)
        .disabled(!hasAudio || model.busy != nil)
    }
}

struct MasteringAnalysisControls: View {
    let scope: MasteringScope
    let current: MasteringSettings
    let hasAudio: Bool
    let onAnalyze: (MasteringAnalysisOptions) -> Void

    @State private var analysisOptions = MasteringAnalysisOptions()
    @State private var analysisOptionsOpen = false

    private var analyzeTitle: LocalizedStringKey { scope == .mainOut ? "自動分析" : "自動分析單曲" }
    private var wholeRangeTitle: LocalizedStringKey { scope == .mainOut ? "完整混音" : "完整單曲" }

    var body: some View {
        HStack(spacing: 8) {
            Button(analyzeTitle, systemImage: "waveform.badge.magnifyingglass", action: runAnalysis)
                .buttonStyle(EditorButton(primary: true))
                .disabled(!hasAudio)
            Button("分析設定", systemImage: "gearshape") { analysisOptionsOpen.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton())
                .help("分析設定")
                .popover(isPresented: $analysisOptionsOpen, arrowEdge: .bottom) { analysisOptionsPanel }
        }
    }

    private var analysisCeiling: Double { analysisOptions.ceilingDB ?? min(-0.1, max(-6, current.ceilingDB)) }

    private var analysisOptionsPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("分析設定").font(.headline)
            Picker("調音目標", selection: $analysisOptions.target) {
                Text("自然").tag(MasteringAnalysisOptions.Target.natural)
                Text("均衡").tag(MasteringAnalysisOptions.Target.balanced)
                Text("舞曲").tag(MasteringAnalysisOptions.Target.dance)
            }
            Picker("分析範圍", selection: $analysisOptions.seconds) {
                Text(wholeRangeTitle).tag(0)
                Text("從播放頭 8 秒").tag(8)
                Text("從播放頭 15 秒").tag(15)
                Text("從播放頭 30 秒").tag(30)
            }
            HStack {
                Slider(value: $analysisOptions.intensity, in: 0...1) { Text("調整強度") }
                Text(analysisOptions.intensity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            Toggle("自動調整動態", isOn: $analysisOptions.adjustDynamics)
            Toggle("自動調整峰值", isOn: $analysisOptions.adjustLimiter)
            if analysisOptions.adjustLimiter {
                HStack {
                    Slider(value: Binding(get: { analysisCeiling }, set: {
                        analysisOptions.ceilingDB = ($0 * 10).rounded() / 10
                    }), in: -6 ... -0.1) { Text("輸出上限") }
                    Text(verbatim: String(format: "%.1f dBFS", analysisCeiling)).monospacedDigit()
                }
            }
            Button("開始分析", systemImage: "waveform.badge.magnifyingglass", action: runAnalysis)
                .buttonStyle(EditorButton(primary: true))
                .disabled(!hasAudio || (!analysisOptions.adjustDynamics && !analysisOptions.adjustLimiter))
        }
        .padding(15)
        .frame(width: 310)
    }

    private func runAnalysis() {
        analysisOptionsOpen = false
        onAnalyze(analysisOptions)
    }
}

struct MasteringSuggestionCard: View {
    let suggestion: MasteringSuggestion
    let onDiscard: () -> Void
    let onApply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("調音建議", systemImage: "checkmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("略過", action: onDiscard).buttonStyle(EditorButton())
                Button("套用建議", action: onApply).buttonStyle(EditorButton(primary: true))
            }
            HStack(spacing: 14) {
                readout("輸入 Peak", number: suggestion.peakDB, suffix: " dBFS")
                readout("輸入 RMS", number: suggestion.rmsDB, suffix: " dBFS")
                readout("峰均差", number: suggestion.crestDB, suffix: " dB")
                Spacer()
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    suggestionParameters(suggestion.settings)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 5) { suggestionParameters(suggestion.settings) }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BeatBlocksPalette.accent.opacity(0.45)).allowsHitTesting(false) }
    }

    @ViewBuilder
    private func suggestionParameters(_ proposed: MasteringSettings) -> some View {
        readout("門檻", number: proposed.thresholdDB, suffix: " dB")
        readout("壓縮比", number: proposed.ratio, suffix: ":1")
        readout("補償增益", number: proposed.makeupDB, suffix: " dB")
        readout("輸出上限", number: proposed.ceilingDB, suffix: " dBFS")
    }

    private func readout(_ title: LocalizedStringKey, number: Double, suffix: String) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(BeatBlocksPalette.secondary)
            Text(verbatim: number.formatted(.number.precision(.fractionLength(1))) + suffix)
                .monospacedDigit()
        }
        .font(.system(size: 11)).fixedSize()
    }
}

struct MasteringRack<Supplement: View>: View {
    let scope: MasteringScope
    let committedSettings: MasteringSettings
    @Binding var draft: MasteringSettings?
    let monitor: MasteringMonitor?
    let playing: Bool
    let position: () -> Double?
    let onCommit: (MasteringSettings) -> Void
    @ViewBuilder let supplement: () -> Supplement

    private var settings: MasteringSettings { draft ?? committedSettings }
    private var toneTitle: LocalizedStringKey { scope == .mainOut ? "總輸出 EQ" : "單曲 EQ" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                supplement()
                MasteringSignalView(monitor: monitor, playing: playing, position: position,
                                    tone: settings.tone, scope: scope)
                tonePanel
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        stereoPanel.frame(minWidth: 210, maxWidth: .infinity)
                        dynamicsPanel.frame(minWidth: 300, maxWidth: .infinity)
                    }
                    VStack(spacing: 14) {
                        stereoPanel
                        dynamicsPanel
                    }
                }
                limiterPanel
            }
            .frame(maxWidth: 1_020)
            .padding(18)
            .frame(maxWidth: .infinity)
        }
    }

    private var tonePanel: some View {
        module(toneTitle, enabled: settings.tone?.enabled == true, setEnabled: { enabled in
            var next = settings
            var tone = next.tone ?? MasteringTone()
            tone.enabled = enabled
            next.tone = tone
            onCommit(next)
        }) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    toneControl("低頻・100 Hz", key: \.lowDB).frame(minWidth: 126)
                    toneControl("中頻・1 kHz", key: \.midDB).frame(minWidth: 126)
                    toneControl("高頻・8 kHz", key: \.highDB).frame(minWidth: 126)
                }
                VStack(spacing: 10) {
                    toneControl("低頻・100 Hz", key: \.lowDB)
                    toneControl("中頻・1 kHz", key: \.midDB)
                    toneControl("高頻・8 kHz", key: \.highDB)
                }
            }
        }
    }

    private func toneControl(_ title: LocalizedStringKey, key: WritableKeyPath<MasteringTone, Double>) -> some View {
        valueControl(title, value: { settings.tone?[keyPath: key] ?? 0 }, set: { next, value in
            var tone = next.tone ?? MasteringTone()
            tone[keyPath: key] = value
            next.tone = tone
        }, range: -9...9, step: 0.1, unit: " dB")
    }

    private var stereoPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            MasteringStereoScope(monitor: monitor, playing: playing, position: position)
            module("立體聲音場", switchKey: \.imagerEnabled) {
                valueControl("立體聲寬度", key: \.stereoWidth, range: 0...200, step: 1, unit: "%", digits: 0)
                HStack {
                    Text("置中")
                    Spacer()
                    Text("原寬度")
                    Spacer()
                    Text("加寬")
                }
                .font(.system(size: 10))
                .foregroundStyle(BeatBlocksPalette.secondary)
                .accessibilityHidden(true)
            }
        }
    }

    private var dynamicsPanel: some View {
        module("動態壓縮", switchKey: \.dynamicsEnabled) {
            MasteringDynamicsView(settings: settings)
            valueControl("門檻", key: \.thresholdDB, range: -60...0, step: 0.5, unit: " dB")
            valueControl("壓縮比", key: \.ratio, range: 1...20, step: 0.1, unit: ":1")
            valueControl("起動時間", key: \.attackMS, range: 0.1...300, step: 0.1, unit: " ms")
            valueControl("釋放時間", key: \.releaseMS, range: 5...2_000, step: 1, unit: " ms", digits: 0)
            valueControl("補償增益", key: \.makeupDB, range: -24...24, step: 0.5, unit: " dB")
        }
    }

    private var limiterPanel: some View {
        module("峰值限制器", switchKey: \.limiterEnabled) {
            valueControl("輸出上限", key: \.ceilingDB, range: -24...0, step: 0.1, unit: " dBFS")
        }
    }

    private func module<Content: View>(_ title: LocalizedStringKey, switchKey: WritableKeyPath<MasteringSettings, Bool>,
                                       @ViewBuilder content: () -> Content) -> some View {
        module(title, enabled: settings[keyPath: switchKey], setEnabled: { value in
            var next = settings
            next[keyPath: switchKey] = value
            onCommit(next)
        }, content: content)
    }

    private func module<Content: View>(_ title: LocalizedStringKey, enabled: Bool, setEnabled: @escaping (Bool) -> Void,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle(title, isOn: Binding(get: { enabled }, set: setEnabled))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }
            VStack(spacing: 10, content: content)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.55)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BeatBlocksPalette.line).allowsHitTesting(false) }
    }

    private func valueControl(_ title: LocalizedStringKey, key: WritableKeyPath<MasteringSettings, Double>,
                              range: ClosedRange<Double>, step: Double, unit: String, digits: Int = 1) -> some View {
        valueControl(title, value: { settings[keyPath: key] }, set: { $0[keyPath: key] = $1 },
                     range: range, step: step, unit: unit, digits: digits)
    }

    private func valueControl(_ title: LocalizedStringKey, value: @escaping () -> Double,
                              set: @escaping (inout MasteringSettings, Double) -> Void,
                              range: ClosedRange<Double>, step: Double, unit: String, digits: Int = 1) -> some View {
        let current = min(range.upperBound, max(range.lowerBound, value()))
        let displayValue = current.formatted(.number.precision(.fractionLength(digits))) + unit
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                Text(verbatim: displayValue)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.accent)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value())) }, set: { proposed in
                var next = settings
                let ticks = ((proposed - range.lowerBound) / step).rounded()
                set(&next, min(range.upperBound, range.lowerBound + ticks * step))
                if draft != nil { draft = next }
                else if next != committedSettings { onCommit(next) }
            }), in: range) {
                Text(title)
            } onEditingChanged: { editing in
                if editing { draft = settings }
                else { finishAdjustment() }
            }
            .labelsHidden()
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: displayValue))
            .tint(BeatBlocksPalette.accent)
        }
    }

    private func finishAdjustment() {
        guard let next = draft else { return }
        draft = nil
        if next != committedSettings { onCommit(next) }
    }
}
