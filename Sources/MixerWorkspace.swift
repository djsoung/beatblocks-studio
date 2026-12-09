import SwiftUI

struct MixerWorkspace: View {
    @ObservedObject var model: SessionModel

    private let stripWidth: CGFloat = 112

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { viewport in
                let available = max(0, viewport.size.width - 24)
                let trackWidth = min(max(0, available - stripWidth - 1), stripWidth * CGFloat(model.session.tracks.count))
                let railHeight = min(310, max(150, viewport.size.height - 284))

                HStack(alignment: .top, spacing: 0) {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 0) {
                            ForEach(Array(model.session.tracks.enumerated()), id: \.element.id) { index, track in
                                MixerChannelStrip(model: model, track: track, tint: trackTint(index), railHeight: railHeight)
                                    .frame(width: stripWidth)
                                    .overlay(alignment: .trailing) { mixerColumnDivider }
                            }
                        }
                    }
                    .defaultScrollAnchor(.leading)
                    .frame(width: trackWidth)

                    MixerOutputStrip(model: model, railHeight: railHeight)
                        .frame(width: stripWidth)
                        .overlay(alignment: .leading) { mixerColumnDivider }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
        }
        .background(BeatBlocksPalette.canvas)
        .foregroundStyle(BeatBlocksPalette.ink)
    }

    private var mixerColumnDivider: some View {
        Rectangle().fill(BeatBlocksPalette.line).frame(width: 1).allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label("混音器", systemImage: "slider.vertical.3")
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("停止並回到開頭", systemImage: "backward.end.fill") {
                model.stop()
                model.seek(0)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(EditorButton())
            Button(AppText.label(model.timelinePlaying ? "暫停混音" : "播放混音"),
                   systemImage: model.timelinePlaying ? "pause.fill" : "play.fill", action: model.play)
                .buttonStyle(EditorButton(primary: true))
                .disabled(model.busy != nil || model.session.duration <= 0)
            PlaybackLoopButton(model: model)
        }
        .padding(.horizontal, 12)
        .frame(height: 45)
        .background(BeatBlocksPalette.panel)
    }
}

private struct MixerChannelStrip: View {
    @ObservedObject var model: SessionModel
    let track: TrackLane
    let tint: Color
    let railHeight: Double

    var body: some View {
        VStack(spacing: 5) {
            if BuildEdition.isPro {
                MixerInsertButton(name: track.effect?.name, enabled: track.effect?.bypassed == false, label: "音軌效果") {
                    TrackEffectPanel(model: model, trackID: track.id)
                }
            }
            MixerDJStrip(model: model, track: track, tint: tint)
            MixerGainBank(model: model, trackID: track.id, volume: track.volume, tint: tint,
                          railHeight: railHeight, onChange: setVolume)
            HStack(spacing: 4) {
                toggle("M", label: "靜音", enabled: track.muted) {
                    model.editTrack(track.id) { $0.muted.toggle() }
                }
                toggle("S", label: "Solo", enabled: track.solo) {
                    model.editTrack(track.id) { $0.solo.toggle() }
                }
                mixerReset("將音軌音量重置為 0 dB", disabled: track.volume == 1) { setVolume(1) }
            }
            .disabled(model.busy != nil)
            stripName(track.name, tint: tint)
        }
        .padding(.horizontal, 6)
        .padding(.top, 7)
        .padding(.bottom, 5)
        .background(BeatBlocksPalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: track.name))
    }

    private func setVolume(_ volume: Double) {
        model.setTrackDJVolume(volume, on: track.id)
    }

    private func toggle(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .foregroundStyle(enabled ? BeatBlocksPalette.onAccent : BeatBlocksPalette.ink)
                .background(enabled ? BeatBlocksPalette.accent : BeatBlocksPalette.control,
                            in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.label(label))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .help(AppText.label(label))
    }
}

private struct MixerOutputStrip: View {
    @ObservedObject var model: SessionModel
    let railHeight: Double

    var body: some View {
        VStack(spacing: 5) {
            if BuildEdition.isPro {
                MixerInsertButton(name: model.session.masterEffect?.name, enabled: model.session.masterEffect?.bypassed == false,
                                  label: "主輸出外掛") {
                    MasterEffectPanel(model: model)
                }
            }
            Color.clear.frame(height: MixerDJStrip.height).accessibilityHidden(true)
            MixerGainBank(model: model, trackID: nil, volume: model.session.masterVolume,
                          tint: BeatBlocksPalette.accent, railHeight: railHeight, onChange: model.setMasterVolume)
            HStack(spacing: 4) {
                MixerOutputReadout(meters: model.playbackMeters)
                mixerReset("將主輸出音量重置為 0 dB", disabled: model.session.masterVolume == 1 || model.busy != nil) {
                    model.setMasterVolume(1)
                }
            }
            stripName("Main Out", tint: BeatBlocksPalette.accent)
        }
        .padding(.horizontal, 6)
        .padding(.top, 7)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity)
        .background(BeatBlocksPalette.well)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Main Out"))
    }
}

private struct MixerDJStrip: View {
    static let height: CGFloat = 124

    @ObservedObject var model: SessionModel
    let track: TrackLane
    let tint: Color

    var body: some View {
        VStack(spacing: 3) {
            VStack(spacing: 2) {
                eqRow("高頻", caption: "HI", key: \.highDB)
                eqRow("中頻", caption: "MID", key: \.midDB)
                eqRow("低頻", caption: "LO", key: \.lowDB)
                parameterRow("音軌濾波", caption: "FLT", key: \.filter, range: TrackDJMixer.filterRange,
                             factor: 100, unit: "%", step: 0.05, display: filterLabel)
            }
            tempoControls
        }
        .frame(height: Self.height)
        .disabled(model.busy != nil)
    }

    private var tempoControls: some View {
        let selected = track.clips.filter { model.selectedClipIDs.contains($0.id) }
        let oneSong = Set(track.clips.map(\.source)).count == 1
        let clip = selected.first { $0.id == model.clipID } ?? selected.first ?? (oneSong ? track.clips.first : nil)
        let source = clip.flatMap { model.media($0.source) }
        let target = source?.label ?? clip?.title
        let baseBPM = source?.bpm
        let bpm = clip.flatMap { model.effectiveBPM(for: $0) }
        let reference = model.selectedClipIDs.count == 2 && selected.count == 1
            ? model.selectedClips.first { $0.id != clip?.id } : nil
        let referenceBPM = reference.flatMap { model.effectiveBPM(for: $0) }
        let needsSelection = clip == nil && !track.clips.isEmpty
        let tempoHelp = needsSelection ? "此音軌含多首歌曲，請在多軌剪輯選取要調整的片段" : "音軌還沒有可用的 BPM"

        return VStack(spacing: 3) {
            HStack(spacing: 3) {
                Group {
                    if let bpm, let baseBPM, let clip {
                        DJTempoField(bpm: bpm, range: (baseBPM * 0.5)...(baseBPM * 2), tint: tint,
                                     font: .system(size: 9, weight: .semibold, design: .monospaced),
                                     targetName: target, fieldHeight: 19) {
                            model.setClipBPM($0, on: clip.id)
                        }
                        .id(clip.id)
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(BeatBlocksPalette.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 19)
                            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
                            .accessibilityLabel(AppText.label(tempoHelp))
                            .help(AppText.label(tempoHelp))
                    }
                }
                .frame(width: 45)
                axisCaption("BPM").accessibilityHidden(true)
                syncButton(reference: reference, bpm: bpm, originalBPM: baseBPM, referenceBPM: referenceBPM)
            }
            HStack(spacing: 3) {
                Text(target ?? "—")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(target ?? AppText.label(tempoHelp))
                Spacer(minLength: 0)
                Button {
                    guard let current = model.session.tracks.first(where: { $0.id == track.id }) else { return }
                    model.setTrackDJMixer(current.djMixer.resettingEQ, on: track.id)
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.counterclockwise")
                        Text(verbatim: "EQ")
                    }
                    .font(.system(size: 8, weight: .semibold))
                    .frame(width: 26, height: 16)
                    .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置 EQ")
                .help("將高、中、低頻歸零")
                .disabled(!track.djMixer.hasEQ)
            }
        }
    }

    private func syncButton(reference: TimelineClip?, bpm: Double?, originalBPM: Double?, referenceBPM: Double?) -> some View {
        let inRange = originalBPM.map { original in
            referenceBPM.map { (original * 0.5...original * 2).contains($0) } ?? false
        } ?? false
        let enabled = bpm != nil && inRange
        return Button {
            if let reference { model.syncSelectedTempo(to: reference.id) }
        } label: {
            Text(verbatim: "SYNC")
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(enabled ? BeatBlocksPalette.onAccent : BeatBlocksPalette.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 19)
                .background(enabled ? tint : BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("將此音軌選取片段同步 BPM")
        .help(AppText.label(referenceBPM != nil && !inRange
                            ? "目標 BPM 超出片段可調整的範圍"
                            : "選取兩軌各一個片段，再將此片段的 BPM 同步到另一軌"))
    }

    private func eqRow(_ title: String, caption: String, key: WritableKeyPath<TrackDJMixer, Double>) -> some View {
        parameterRow(title, caption: caption, key: key, range: TrackDJMixer.eqRange, factor: 1, unit: " dB", step: 1,
                     display: { $0 == 0 ? "0 dB" : String(format: "%+.1f dB", $0) })
    }

    private func parameterRow(_ title: String, caption: String, key: WritableKeyPath<TrackDJMixer, Double>,
                              range: ClosedRange<Double>, factor: Double, unit: String, step: Double,
                              display: @escaping (Double) -> String) -> some View {
        let value = track.djMixer[keyPath: key]
        let setValue = { (value: Double) in
            guard var settings = model.session.tracks.first(where: { $0.id == track.id })?.djMixer else { return }
            settings[keyPath: key] = value
            model.setTrackDJMixer(settings, on: track.id)
        }
        return HStack(spacing: 3) {
            axisCaption(caption).frame(width: 19, alignment: .leading).accessibilityHidden(true)
            DJMixerDial(title: title, caption: "", value: value, range: range, step: step, size: 18,
                        tint: tint, centerValue: 0, hitWidth: 20, display: display, onChange: setValue)
            Spacer(minLength: 0)
            MixerEQValueField(title: title, value: value, range: range, factor: factor, unit: unit,
                              tint: tint, onChange: setValue)
                .frame(width: 49)
        }
        .frame(height: 19)
    }

    private func filterLabel(_ value: Double) -> String {
        guard value != 0 else { return AppText.label("關閉") }
        let mode = AppText.label(value < 0 ? "低通" : "高通")
        return "\(mode) \(abs(value).formatted(.percent.precision(.fractionLength(0))))"
    }
}

private struct MixerEQValueField: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let factor: Double
    let unit: String
    let tint: Color
    let onChange: (Double) -> Void

    @Environment(\.locale) private var locale
    @FocusState private var focused: Bool
    @State private var draft: String?
    @State private var invalid = false

    private var number: FloatingPointFormatStyle<Double> {
        .number.locale(locale).precision(.fractionLength(0...1)).grouping(.never)
    }

    var body: some View {
        TextField(AppText.label(title), text: Binding(
            get: { draft ?? number.format(value * factor) + (focused ? "" : unit) },
            set: {
                draft = $0
                invalid = false
            }
        ))
        .textFieldStyle(.plain)
        .multilineTextAlignment(.center)
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(invalid ? .orange : value == 0 ? BeatBlocksPalette.secondary : tint)
        .frame(height: 18)
        .background {
            RoundedRectangle(cornerRadius: 3)
                .fill(focused ? BeatBlocksPalette.well : BeatBlocksPalette.control)
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(invalid ? .orange : BeatBlocksPalette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .focused($focused)
        .onChange(of: focused) { _, editing in
            if editing { invalid = false } else { commit() }
        }
        .onSubmit {
            commit()
            focused = false
        }
        .accessibilityLabel(AppText.label(title))
        .accessibilityHint(AppText.label("輸入數值，按 Return 套用"))
        .help("輸入數值，按 Return 套用")
    }

    private func commit() {
        guard var text = draft?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        draft = nil
        let suffix = unit.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasSuffix(suffix.lowercased()) {
            text = text.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = text.replacingOccurrences(of: "−", with: "-")
        if text.first == "+" { text.removeFirst() }
        let unsigned = text.first == "-" ? String(text.dropFirst()) : text
        let digits = unsigned.components(separatedBy: locale.decimalSeparator ?? ".")
        guard digits.count <= 2, digits.contains(where: { !$0.isEmpty }),
              digits.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
              let input = try? number.parseStrategy.parse(text), range.contains(input / factor) else {
            invalid = true
            return
        }
        let updated = input / factor
        if updated != value { onChange(updated) }
    }
}

private struct MixerGainBank: View {
    @ObservedObject var model: SessionModel
    let trackID: UUID?
    let volume: Double
    let tint: Color
    let railHeight: Double
    let onChange: (Double) -> Void

    private var level: Double { volume.isFinite ? min(1.5, max(0, volume)) : 1 }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 3) {
                TrackVolumeField(volume: level, tint: tint, title: trackID == nil ? "主輸出音量" : "音軌音量",
                                 fieldHeight: 20, onChange: onChange)
                    .frame(width: 53)
                Text(verbatim: MixerFaderScale.decibelsLabel(level))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .disabled(model.busy != nil)
            HStack(spacing: 2) {
                HStack(spacing: 2) {
                    MixerAxis(ticks: MixerFaderScale.ticks, highlightZero: true)
                        .frame(width: 23)
                    MixerGainFader(volume: level, tint: tint, trackID: trackID, onChange: onChange)
                        .frame(width: 25)
                        .disabled(model.busy != nil)
                }
                MixerStereoLevels(meters: model.playbackMeters, trackID: trackID)
            }
            .frame(height: railHeight)
            HStack(spacing: 2) {
                axisCaption("dB").frame(width: 50, alignment: .leading)
                axisCaption("L R").frame(width: 19)
                axisCaption("dBFS").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .accessibilityHidden(true)
        }
    }
}

private func mixerReset(_ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "arrow.counterclockwise")
            .font(.system(size: 10, weight: .medium))
            .frame(width: 22, height: 22)
            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(AppText.label(label))
    .help(AppText.label(label))
    .disabled(disabled)
}

private func axisCaption(_ title: String) -> some View {
    Text(verbatim: title)
        .font(.system(size: 8, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(BeatBlocksPalette.secondary)
}

private func stripName(_ name: String, tint: Color) -> some View {
    HStack(spacing: 5) {
        RoundedRectangle(cornerRadius: 1).fill(tint).frame(width: 4, height: 12)
            .accessibilityHidden(true)
        Text(verbatim: name)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .help(name)
            .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
    }
    .padding(.horizontal, 5)
    .frame(height: 23)
    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
}

private struct MixerInsertButton<Panel: View>: View {
    let name: String?
    let enabled: Bool
    let label: String
    @ViewBuilder let panel: () -> Panel
    @State private var open = false

    var body: some View {
        let title = name ?? AppText.label("無效果")
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(verbatim: "FX").fontWeight(.semibold)
                    .foregroundStyle(enabled ? BeatBlocksPalette.accent : BeatBlocksPalette.secondary)
                Text(verbatim: title).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 7))
            }
            .font(.system(size: 10))
            .padding(.horizontal, 5)
            .frame(height: 22)
            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.label(label))
        .accessibilityValue(title)
        .help(title)
        .popover(isPresented: $open, arrowEdge: .bottom, content: panel)
    }
}

private struct MixerAxisTick: Identifiable {
    let label: String
    let fraction: Double
    var id: String { label }
}

private struct MixerAxis: View {
    static let inset: Double = 7

    let ticks: [MixerAxisTick]
    var highlightZero = false

    var body: some View {
        GeometryReader { geometry in
            let length = max(0, geometry.size.height - 2 * Self.inset)
            ForEach(ticks) { tick in
                let color = highlightZero && tick.label == "0" ? BeatBlocksPalette.ink : BeatBlocksPalette.secondary
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    Text(verbatim: tick.label)
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Rectangle().fill(color).frame(width: 3, height: 1)
                }
                .foregroundStyle(color)
                .frame(width: geometry.size.width)
                .position(x: geometry.size.width / 2, y: Self.inset + length * tick.fraction)
            }
        }
        .accessibilityHidden(true)
    }
}

private enum MixerFaderScale {
    static let unity = 0.17
    private static let minimumAt = 0.94
    private static let minDB = -60.0
    private static let maxDB = 20 * log10(1.5)
    private static let minGain = pow(10, minDB / 20)

    static let ticks = [
        MixerAxisTick(label: "+3.5", fraction: 0),
        MixerAxisTick(label: "0", fraction: unity),
        MixerAxisTick(label: "−12", fraction: fraction(for: pow(10, -12.0 / 20))),
        MixerAxisTick(label: "−24", fraction: fraction(for: pow(10, -24.0 / 20))),
        MixerAxisTick(label: "−36", fraction: fraction(for: pow(10, -36.0 / 20))),
        MixerAxisTick(label: "−48", fraction: fraction(for: pow(10, -48.0 / 20))),
        MixerAxisTick(label: "−∞", fraction: 1),
    ]

    static func fraction(for gain: Double) -> Double {
        if gain < minGain { return 1 - (1 - minimumAt) * max(0, gain) / minGain }
        let dB = 20 * log10(gain)
        if dB >= 0 { return unity * (1 - min(maxDB, dB) / maxDB) }
        return unity + (minimumAt - unity) * dB / minDB
    }

    static func gain(at fraction: Double) -> Double {
        let fraction = min(1, max(0, fraction))
        if fraction > minimumAt { return minGain * (1 - fraction) / (1 - minimumAt) }
        let dB = fraction <= unity ? maxDB * (1 - fraction / unity)
            : minDB * (fraction - unity) / (minimumAt - unity)
        return min(1.5, pow(10, dB / 20))
    }

    static func decibelsLabel(_ gain: Double) -> String {
        gain > 0 ? String(format: "%.1f dB", 20 * log10(gain)) : "−∞ dB"
    }
}

private struct MixerGainFader: View {
    let volume: Double
    let tint: Color
    let trackID: UUID?
    let onChange: (Double) -> Void
    @GestureState private var draft: Double?

    var body: some View {
        GeometryReader { geometry in
            let top = MixerAxis.inset
            let length = max(1, geometry.size.height - 2 * top)
            let center = geometry.size.width / 2
            let thumbY = top + MixerFaderScale.fraction(for: draft ?? volume) * length
            ZStack(alignment: .topLeading) {
                Capsule().fill(BeatBlocksPalette.mixerRail)
                    .overlay { Capsule().strokeBorder(BeatBlocksPalette.mixerRailEdge, lineWidth: 1) }
                    .frame(width: 8, height: length)
                    .position(x: center, y: top + length / 2)
                Rectangle().fill(BeatBlocksPalette.ink.opacity(0.7)).frame(width: 23, height: 1)
                    .position(x: center, y: top + MixerFaderScale.unity * length)
                RoundedRectangle(cornerRadius: 3).fill(tint).frame(width: 23, height: 13)
                    .overlay { Rectangle().fill(BeatBlocksPalette.onAccent.opacity(0.65)).frame(width: 12, height: 1) }
                    .position(x: center, y: thumbY)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(1) }
            .gesture(DragGesture(minimumDistance: 1)
                .updating($draft) { event, draft, _ in draft = gain(at: event.location.y, top: top, length: length) }
                .onEnded { event in onChange(gain(at: event.location.y, top: top, length: length)) })
        }
        .focusable(interactions: .edit)
        .onKeyPress(.upArrow) { adjust(by: -0.015); return .handled }
        .onKeyPress(.downArrow) { adjust(by: 0.015); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.label(trackID == nil ? "主輸出增益" : "音軌增益"))
        .accessibilityValue(MixerFaderScale.decibelsLabel(draft ?? volume))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(by: -0.015)
            case .decrement: adjust(by: 0.015)
            @unknown default: break
            }
        }
        .help("上下拖曳調整音量，按兩下回到 100%")
    }

    private func gain(at y: Double, top: Double, length: Double) -> Double {
        let fraction = (y - top) / length
        if abs(fraction - MixerFaderScale.unity) * length < 3 { return 1 }
        return MixerFaderScale.gain(at: fraction)
    }

    private func adjust(by delta: Double) {
        onChange(MixerFaderScale.gain(at: MixerFaderScale.fraction(for: volume) + delta))
    }
}

private struct MixerStereoLevels: View {
    @ObservedObject var meters: PlaybackMeters
    let trackID: UUID?

    private static let ticks = [0, -6, -12, -24, -36, -48, -60].map {
        MixerAxisTick(label: $0 == 0 ? "0" : "−\(abs($0))", fraction: Double(-$0) / 60)
    }

    var body: some View {
        let levels = trackID.map { meters.tracks[$0] ?? [] } ?? meters.output
        let left = mixerMeterLevel(levels.first)
        let right = mixerMeterLevel(levels.dropFirst().first)
        HStack(spacing: 3) {
            HStack(spacing: 2) {
                rail(left)
                rail(right)
            }
            .padding(.vertical, MixerAxis.inset)
            MixerAxis(ticks: Self.ticks).frame(width: 23)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.label(trackID == nil ? "主輸出立體聲電平" : "音軌立體聲電平"))
        .accessibilityValue(AppText.format("左 %.1f，右 %.1f dBFS", left, right))
    }

    private func rail(_ level: Float) -> some View {
        GeometryReader { geometry in
            let progress = CGFloat((level + 60) / 60)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(BeatBlocksPalette.mixerRail)
                LinearGradient(stops: [
                    .init(color: Color(red: 0.16, green: 0.62, blue: 0.53), location: 0),
                    .init(color: Color(red: 0.55, green: 0.83, blue: 0.48), location: 0.82),
                    .init(color: Color(red: 0.96, green: 0.76, blue: 0.32), location: 0.91),
                    .init(color: Color(red: 1, green: 0.45, blue: 0.36), location: 1),
                ], startPoint: .bottom, endPoint: .top)
                .mask(alignment: .bottom) {
                    Rectangle().frame(height: geometry.size.height * progress)
                }
                if level >= 0 {
                    RoundedRectangle(cornerRadius: 1).fill(.red).frame(height: 3)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay {
                RoundedRectangle(cornerRadius: 2).strokeBorder(BeatBlocksPalette.mixerRailEdge, lineWidth: 1)
            }
        }
    }
}

private struct MixerOutputReadout: View {
    @ObservedObject var meters: PlaybackMeters

    var body: some View {
        HStack(spacing: 6) {
            outputValue(meters.output.first)
            outputValue(meters.output.dropFirst().first)
        }
        .accessibilityHidden(true)
    }

    private func outputValue(_ value: Float?) -> some View {
        let level = mixerMeterLevel(value)
        return Text(verbatim: level <= -60 ? "−∞" : String(format: "%.1f", level))
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(level >= 0 ? Color.red : BeatBlocksPalette.secondary)
            .frame(width: 32, height: 17)
            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 3))
    }
}

private func mixerMeterLevel(_ value: Float?) -> Float {
    guard let value, value.isFinite else { return -60 }
    return min(0, max(-60, value))
}
