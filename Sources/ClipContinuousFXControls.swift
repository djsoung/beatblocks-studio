import SwiftUI

struct ClipContinuousFXControls: View {
    enum Layout { case stacked, strip }

    let settings: ClipContinuousSettings
    var layout: Layout = .stacked
    let onChange: (ClipContinuousSettings) -> Void

    var body: some View {
        Group {
            switch layout {
            case .stacked:
                VStack(alignment: .leading, spacing: 7) {
                    presetAndToggle
                    beatControl
                    amounts
                    if BuildEdition.isPro {
                        Divider()
                        routing
                    }
                }
            case .strip:
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        presetAndToggle
                        beatControl
                    }
                    .frame(width: 204)
                    Divider().frame(height: 45)
                    amounts.frame(width: 167)
                    if BuildEdition.isPro {
                        Divider().frame(height: 45)
                        routing.frame(width: 216)
                    }
                }
                .frame(height: 57)
            }
        }
        .padding(7)
        .controlSize(.small)
        .font(.system(size: 11))
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(BeatBlocksPalette.line).allowsHitTesting(false) }
    }

    private var presetAndToggle: some View {
        HStack(spacing: 7) {
            presetMenu
            Button { update(\.enabled, !settings.enabled) } label: {
                Text(verbatim: settings.enabled ? "ON" : "OFF")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .frame(minWidth: 27)
            }
            .buttonStyle(EditorButton(primary: settings.enabled))
            .accessibilityLabel(settings.enabled ? "停用持續效果" : "開啟持續效果")
        }
    }

    @ViewBuilder
    private var beatControl: some View {
        if settings.preset.usesBeatDivision {
            ClipFXBeatPicker(value: settings.division) { update(\.division, $0) }
                .help("依照方塊目前的 BPM 設定效果的節奏")
        }
    }

    private var amounts: some View {
        VStack(spacing: 5) {
            ClipFXAmount("強度", value: settings.strength) { update(\.strength, $0) }
                .help(settings.preset.strengthHelp)
            ClipFXAmount("D/W", value: settings.wet) { update(\.wet, $0) }
                .accessibilityLabel("乾濕比例")
                .help("調整原聲和效果聲的比例")
        }
    }

    private var routing: some View {
        EffectStemRoutingControls(selection: settings.route, effect: .continuous) { update(\.route, $0) }
    }

    private var presetMenu: some View {
        Menu {
            ForEach(ContinuousFXCategory.allCases, id: \.self) { category in
                Section(category.title) {
                    ForEach(category.presets, id: \.self) { preset in
                        Button { update(\.preset, preset) } label: {
                            if preset == settings.preset {
                                Label(preset.title, systemImage: "checkmark")
                            } else {
                                Text(preset.title)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(settings.preset.title).lineLimit(1)
                Spacer(minLength: 3)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 25)
            .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("選擇持續效果")
        .accessibilityValue(Text(settings.preset.title))
    }

    private func update<Value>(_ key: WritableKeyPath<ClipContinuousSettings, Value>, _ value: Value) {
        var updated = settings
        updated[keyPath: key] = value
        onChange(updated)
    }
}

struct ClipFXBeatPicker: View {
    let value: ClipOutBeatDivision?
    let onChange: (ClipOutBeatDivision) -> Void

    var body: some View {
        Picker("效果拍數", selection: Binding(get: { value }, set: {
            if let division = $0 { onChange(division) }
        })) {
            Text(verbatim: "1").tag(Optional(ClipOutBeatDivision.one))
            Text(verbatim: "1/2").tag(Optional(ClipOutBeatDivision.half))
            Text(verbatim: "1/4").tag(Optional(ClipOutBeatDivision.quarter))
            Text(verbatim: "1/8").tag(Optional(ClipOutBeatDivision.eighth))
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("效果拍數")
    }
}

struct EffectStemRoutingControls: View {
    enum Effect { case continuous, clipOut }

    let selection: Set<StemPart>?
    let effect: Effect
    let onChange: (Set<StemPart>?) -> Void

    private static let allStems = Set(StemPart.allCases)
    private var route: Set<StemPart> { selection ?? Self.allStems }
    private var effectHelp: LocalizedStringKey {
        effect == .continuous ? "亮起的聲部套用持續效果，其餘聲部保留乾聲" : "亮起的聲部套用片尾效果，其餘聲部保留乾聲"
    }

    var body: some View {
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("效果路由", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 2)
                if route.isEmpty || route == Self.allStems {
                    Text(AppText.label(route.isEmpty ? "全乾聲" : "全曲"))
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(BeatBlocksPalette.secondary)
            HStack(spacing: 4) {
                routeButton("鼓聲", symbol: "metronome", part: .drums)
                routeButton("Bass", symbol: "guitars", part: .bass)
                routeButton("旋律", symbol: "music.note.list", part: .melody)
                routeButton("人聲", symbol: "mic", part: .vocals)
            }
        }
        .help(Text(effectHelp))
    }

    private func routeButton(_ title: String, symbol: String, part: StemPart) -> some View {
        let selected = route.contains(part)
        let label = AppText.label(title)
        let tint = selected ? BeatBlocksPalette.accent : BeatBlocksPalette.secondary
        return Button {
            var next = route
            if selected { next.remove(part) } else { next.insert(part) }
            onChange(next == Self.allStems ? nil : next)
        } label: {
            ViewThatFits(in: .horizontal) {
                Label(label, systemImage: symbol).lineLimit(1)
                Text(label).lineLimit(1)
            }
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 25)
            .background(selected ? tint.opacity(0.13) : BeatBlocksPalette.panel,
                        in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? tint.opacity(0.55) : BeatBlocksPalette.line)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.format("效果路由：%@", label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(AppText.format(selected ? "讓%@保留乾聲"
                             : effect == .continuous ? "將持續效果套用到%@" : "將片尾效果套用到%@", label))
    }
}

struct ClipFXAmount: View {
    let label: LocalizedStringKey
    let value: Double
    let onCommit: (Double) -> Void

    @State private var draft: Double?

    init(_ label: LocalizedStringKey, value: Double, onCommit: @escaping (Double) -> Void) {
        self.label = label
        self.value = value
        self.onCommit = onCommit
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(label).lineLimit(1).frame(width: 42, alignment: .leading)
            Slider(value: Binding(get: { draft ?? value }, set: { newValue in
                if draft == nil { onCommit(newValue) }
                else { draft = newValue }
            }), in: 0...1, onEditingChanged: { editing in
                if editing {
                    draft = value
                } else if let draft {
                    self.draft = nil
                    onCommit(draft)
                }
            }) { Text(label) }
            .labelsHidden()
            .accessibilityLabel(Text(label))
            Text(verbatim: "\(Int(((draft ?? value) * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 34, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

private enum ContinuousFXCategory: CaseIterable {
    case delay, reverb, filters, modulation, rhythm, drive

    var title: LocalizedStringKey {
        switch self {
        case .delay: "延遲與回聲"
        case .reverb: "空間與殘響"
        case .filters: "濾波"
        case .modulation: "調變"
        case .rhythm: "節奏"
        case .drive: "失真"
        }
    }

    var presets: [ClipContinuousPreset] {
        switch self {
        case .delay: [.echo, .pingPong, .tapeEcho]
        case .reverb: [.reverb, .roomReverb, .plateReverb]
        case .filters: [.lowPass, .highPass, .bandPass]
        case .modulation: [.chorus, .flanger, .phaser]
        case .rhythm: [.tremolo, .gate]
        case .drive: [.bitCrusher, .overdrive]
        }
    }
}

private extension ClipContinuousPreset {
    var title: LocalizedStringKey {
        switch self {
        case .echo: "Echo"
        case .pingPong: "Ping Pong"
        case .tapeEcho: "Tape Echo"
        case .reverb: "Reverb"
        case .roomReverb: "Room Reverb"
        case .plateReverb: "Plate Reverb"
        case .lowPass: "低通濾波"
        case .highPass: "高通濾波"
        case .bandPass: "帶通濾波"
        case .chorus: "Chorus"
        case .flanger: "Flanger"
        case .phaser: "Phaser"
        case .tremolo: "Tremolo"
        case .gate: "Gate"
        case .bitCrusher: "Bit Crusher"
        case .overdrive: "Overdrive"
        }
    }

    var strengthHelp: LocalizedStringKey {
        switch self {
        case .echo, .pingPong, .tapeEcho: "調整回聲的回授"
        case .reverb, .roomReverb, .plateReverb: "調整殘響的衰減"
        case .lowPass, .highPass: "調整濾波器的截止頻率"
        case .bandPass: "調整帶通濾波的中心頻率"
        case .chorus, .flanger, .phaser: "調整調變深度"
        case .tremolo, .gate: "調整週期性音量變化的幅度"
        case .bitCrusher: "調整取樣保持與位元深度"
        case .overdrive: "調整飽和失真的強度"
        }
    }
}
