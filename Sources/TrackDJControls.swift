import SwiftUI

struct TrackDJControls: View {
    let mixer: TrackDJMixer
    let volume: Double
    let meters: PlaybackMeters
    let trackID: UUID
    let bpm: Double?
    let originalBPM: Double?
    let clip: TimelineClip?
    let referenceBPM: Double?
    let height: Double
    var width: Double = 216
    var sourceName: String? = nil
    let tint: Color
    let isBusy: Bool
    let sync: () -> Void
    let adjustBPM: (Double) -> Void
    let adjustMixer: (WritableKeyPath<TrackDJMixer, Double>, Double) -> Void
    let adjustVolume: (Double) -> Void

    private var sizeFraction: Double { min(1, max(0, (height - 72) / 36), max(0, (width - 158) / 48)) }
    private var dialSize: Double { 22 + 12 * sizeFraction }
    private var dialHitWidth: Double { 26 + 12 * sizeFraction }
    private var captionSize: Double { 7 + 2 * sizeFraction }
    private var tempoButtonHeight: CGFloat { 23 + 9 * sizeFraction }
    private var volumeFieldHeight: CGFloat { 16 + 4 * sizeFraction }
    private var faderSpacing: Double { 2 + 2 * sizeFraction }

    var body: some View {
        HStack(spacing: 6) {
            tempo
                .frame(width: 44 + 16 * sizeFraction)
            VStack(spacing: 2 + 2 * sizeFraction) {
                HStack(spacing: 4 + 2 * sizeFraction) {
                    equalizer("高頻", caption: "Hi", key: \.highDB)
                    equalizer("中頻", caption: "Mid", key: \.midDB)
                }
                HStack(spacing: 4 + 2 * sizeFraction) {
                    equalizer("低頻", caption: "Lo", key: \.lowDB)
                    DJMixerDial(title: "音軌濾波", caption: "FLT", value: mixer.filter,
                                range: TrackDJMixer.filterRange, step: 0.05, size: dialSize,
                                tint: tint, captionFontSize: captionSize, hitWidth: dialHitWidth, display: filterValue,
                                onChange: { adjustMixer(\.filter, $0) })
                }
            }
            VStack(spacing: faderSpacing) {
                HStack(spacing: 4) {
                    DJMixerFader(volume: volume, tint: tint, thumbHeight: 8 + 5 * sizeFraction,
                                 onChange: adjustVolume)
                        .frame(width: 24 + 6 * sizeFraction)
                    PlaybackTrackLevelMeter(meters: meters, trackID: trackID)
                }
                .frame(height: max(1, height - volumeFieldHeight - faderSpacing))
                TrackVolumeField(volume: volume, tint: tint, fieldHeight: volumeFieldHeight,
                                 font: .system(size: 9 + sizeFraction, weight: .semibold, design: .monospaced),
                                 onChange: adjustVolume)
                    .frame(width: 46 + 8 * sizeFraction)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .disabled(isBusy)
    }

    private var tempo: some View {
        VStack(spacing: 3 + sizeFraction) {
            VStack(spacing: 1 + sizeFraction) {
                if let bpm, let originalBPM, originalBPM > 0, originalBPM.isFinite, let clip {
                    DJTempoField(bpm: bpm, range: (originalBPM * 0.5)...(originalBPM * 2), tint: tint,
                                 font: .system(size: 11 + 3 * sizeFraction, weight: .semibold, design: .monospaced),
                                 targetName: sourceName ?? clip.title, fieldHeight: tempoButtonHeight, onChange: adjustBPM)
                        .id(clip.id)
                } else {
                    Text("—").font(.system(size: 11 + 3 * sizeFraction, weight: .semibold))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                        .frame(height: tempoButtonHeight)
                        .help("音軌還沒有可用的 BPM")
                }
                Text("BPM").font(.system(size: 8 + sizeFraction, weight: .medium))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .accessibilityHidden(true)
            }
            if let clip, height >= 77 {
                Text(sourceName ?? clip.title)
                    .font(.system(size: 8 + 2 * sizeFraction, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(sourceName ?? clip.title) · \((clip.rate - 1).formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always())))")
            }
            Button(action: sync) {
                Text("SYNC")
                    .font(.system(size: 9 + 3 * sizeFraction, weight: .semibold, design: .monospaced))
                    .foregroundStyle(bpm != nil && referenceBPM != nil ? BeatBlocksPalette.onAccent : BeatBlocksPalette.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: tempoButtonHeight)
                    .background(bpm != nil && referenceBPM != nil ? BeatBlocksPalette.accent : BeatBlocksPalette.control,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(bpm == nil || referenceBPM == nil)
            .accessibilityLabel("將此音軌選取片段同步 BPM")
            .help("選取兩軌各一個片段，再將此片段的 BPM 同步到另一軌")
        }
    }

    private func equalizer(_ title: String, caption: String, key: WritableKeyPath<TrackDJMixer, Double>) -> some View {
        DJMixerDial(title: title, caption: caption, value: mixer[keyPath: key], range: TrackDJMixer.eqRange,
                    step: 1, size: dialSize, tint: tint, centerValue: 0, captionFontSize: captionSize,
                    hitWidth: dialHitWidth,
                    display: { $0 == 0 ? "0 dB" : String(format: "%+.1f dB", $0) },
                    onChange: { adjustMixer(key, $0) })
    }

    private func filterValue(_ value: Double) -> String {
        if value == 0 { return AppText.label("關閉") }
        let mode = AppText.label(value < 0 ? "低通" : "高通")
        return "\(mode) \(abs(value).formatted(.percent.precision(.fractionLength(0))))"
    }
}

struct DJTempoField: View {
    let bpm: Double
    let range: ClosedRange<Double>
    let tint: Color
    let font: Font
    var targetName: String? = nil
    var fieldHeight: CGFloat? = nil
    let onChange: (Double) -> Void

    @Environment(\.locale) private var locale
    @FocusState private var focused: Bool
    @State private var input = ""
    @State private var initial = ""
    @State private var rejected = false

    private var number: FloatingPointFormatStyle<Double> {
        .number.locale(locale).precision(.fractionLength(1...2)).grouping(.never)
    }

    private var rangeHelp: String {
        let help = AppText.format("輸入 %.2f 到 %.2f BPM，按 Return 套用",
                                  ceil(range.lowerBound * 100) / 100, floor(range.upperBound * 100) / 100)
        return targetName.map { "\($0)\n\(help)" } ?? help
    }

    var body: some View {
        TextField("輸入 BPM", text: Binding(get: { focused ? input : number.format(bpm) }, set: { input = $0 }))
            .textFieldStyle(.plain)
            .font(font)
            .multilineTextAlignment(.center)
            .foregroundStyle(rejected ? Color.orange : tint)
            .frame(height: fieldHeight)
            .background {
                RoundedRectangle(cornerRadius: 3)
                    .fill(focused ? BeatBlocksPalette.well : BeatBlocksPalette.control)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(rejected ? Color.orange : BeatBlocksPalette.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .focused($focused)
            .onChange(of: focused) { _, editing in
                if editing {
                    initial = number.format(bpm)
                    input = initial
                    rejected = false
                } else {
                    commit()
                }
            }
            .onSubmit {
                commit()
                focused = false
            }
            .accessibilityLabel("輸入 BPM")
            .accessibilityHint(rangeHelp)
            .help(rangeHelp)
    }

    private func commit() {
        guard input != initial else { return }
        initial = input
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.components(separatedBy: locale.decimalSeparator ?? ".")
        guard digits.count <= 2,
              digits.contains(where: { !$0.isEmpty }),
              digits.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
              let value = try? number.parseStrategy.parse(text), value.isFinite, range.contains(value) else {
            rejected = true
            return
        }
        onChange(value)
    }
}

struct TrackVolumeField: View {
    let volume: Double
    let tint: Color
    var title = "音軌音量"
    var fieldHeight: CGFloat = 22
    var font: Font = .system(size: 11, weight: .semibold, design: .monospaced)
    let onChange: (Double) -> Void

    @Environment(\.locale) private var locale
    @FocusState private var focused: Bool
    @State private var draft: String?
    @State private var rejected = false

    private var display: String {
        volume.formatted(.percent.locale(locale).precision(.fractionLength(0...2)).grouping(.never))
    }

    private var rangeHelp: String { AppText.label("輸入 0 至 150%，按 Return 或點其他地方套用") }

    var body: some View {
        TextField(AppText.label(title), text: Binding(get: { draft ?? display }, set: { draft = $0; rejected = false }))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(font)
            .foregroundStyle(rejected ? Color.orange : tint)
            .frame(height: fieldHeight)
            .background {
                RoundedRectangle(cornerRadius: 3)
                    .fill(focused ? BeatBlocksPalette.well : BeatBlocksPalette.control)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(rejected ? Color.orange : BeatBlocksPalette.line)
                    .allowsHitTesting(false)
            }
            .focused($focused)
            .onChange(of: focused) { _, editing in
                if editing { rejected = false }
                else { commit() }
            }
            .onSubmit {
                commit()
                focused = false
            }
            .accessibilityLabel(AppText.label(title))
            .accessibilityHint(rangeHelp)
            .help(rangeHelp)
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        guard let updated = Self.parseVolume(draft, locale: locale) else {
            rejected = true
            return
        }
        if updated != volume { onChange(updated) }
    }

    private static func parseVolume(_ input: String, locale: Locale) -> Double? {
        let percent = NumberFormatter()
        percent.locale = locale
        percent.numberStyle = .percent
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffix = [percent.percentSymbol ?? "%", "%", "％"].first(where: { !$0.isEmpty && text.hasSuffix($0) }) {
            text = text.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let digits = text.components(separatedBy: locale.decimalSeparator ?? ".")
        let number: FloatingPointFormatStyle<Double> = .number.locale(locale).grouping(.never)
        guard digits.count <= 2, digits.contains(where: { !$0.isEmpty }),
              digits.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }),
              let value = try? number.parseStrategy.parse(text),
              value.isFinite, (0...150).contains(value) else { return nil }
        return value / 100
    }
}

struct DJMixerDial: View {
    let title: String
    let caption: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let size: Double
    let tint: Color
    var resetValue: Double = 0
    var centerValue: Double? = nil
    var captionFontSize: Double = 7
    var hitWidth: Double = 20
    let display: (Double) -> String
    let onChange: (Double) -> Void

    @GestureState private var draft: Double?
    private var current: Double { clamped(draft ?? value) }
    private var neutral: Double { clamped(resetValue) }
    private var strokeExpansion: Double { min(1, max(0, (size - 32) / 12)) }

    private var angle: Angle {
        let center = centerValue.map(clamped) ?? (range.lowerBound + range.upperBound) / 2
        let span = current >= center ? range.upperBound - center : center - range.lowerBound
        return .degrees(span > 0 ? 135 * (current - center) / span : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(current == neutral ? BeatBlocksPalette.line : tint,
                            style: StrokeStyle(lineWidth: 1.25 + 0.75 * strokeExpansion, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(BeatBlocksPalette.well).padding(2.5)
                Capsule()
                    .fill(current == neutral ? BeatBlocksPalette.ink : tint)
                    .frame(width: 1.5 + strokeExpansion, height: max(3, size * 0.2))
                    .offset(y: -size * 0.24)
                    .rotationEffect(angle)
            }
            .frame(width: size, height: size)
            if !caption.isEmpty {
                Text(verbatim: caption)
                    .font(.system(size: captionFontSize, weight: .medium))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(minWidth: hitWidth)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onChange(neutral) }
        .gesture(DragGesture(minimumDistance: 2)
            .updating($draft) { gesture, draft, _ in draft = dragged(gesture.translation) }
            .onEnded { onChange(dragged($0.translation)) })
        .focusable(interactions: .edit)
        .onKeyPress(.upArrow) { adjust(step); return .handled }
        .onKeyPress(.downArrow) { adjust(-step); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.label(title))
        .accessibilityValue(display(current))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(step)
            case .decrement: adjust(-step)
            @unknown default: break
            }
        }
        .help("\(AppText.label(title)) · \(display(current))")
    }

    private func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    private func dragged(_ translation: CGSize) -> Double {
        let fraction = (translation.width - translation.height) / 100
        return clamped(value + fraction * (range.upperBound - range.lowerBound))
    }

    private func adjust(_ amount: Double) {
        onChange(clamped(value + amount))
    }
}

struct DJMixerFader: View {
    let volume: Double
    let tint: Color
    var title: String = "音軌音量"
    var thumbHeight: Double = 6
    let onChange: (Double) -> Void

    @GestureState private var draft: Double?
    private var current: Double { draft ?? volume }

    var body: some View {
        GeometryReader { geometry in
            let height = max(1, geometry.size.height - thumbHeight - 1)
            let top = (geometry.size.height - height) / 2
            let centerX = geometry.size.width / 2
            let valueAtY: (CGFloat) -> Double = { y in
                clamped(1.5 * (1 - Double((y - top) / height)))
            }
            ZStack(alignment: .topLeading) {
                Capsule().fill(BeatBlocksPalette.well)
                    .frame(width: max(4, thumbHeight * 0.5), height: height)
                    .position(x: centerX, y: geometry.size.height / 2)
                Rectangle().fill(BeatBlocksPalette.line)
                    .frame(width: geometry.size.width, height: 1)
                    .position(x: centerX, y: top + height / 3)
                RoundedRectangle(cornerRadius: max(2, thumbHeight / 3)).fill(tint)
                    .frame(width: geometry.size.width - 2, height: thumbHeight)
                    .position(x: centerX, y: top + height * (1 - current / 1.5))
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(1) }
            .gesture(DragGesture(minimumDistance: 1)
                .updating($draft) { gesture, draft, _ in
                    draft = valueAtY(gesture.location.y)
                }
                .onEnded { onChange(valueAtY($0.location.y)) })
        }
        .focusable(interactions: .edit)
        .onKeyPress(.upArrow) { adjust(0.05); return .handled }
        .onKeyPress(.downArrow) { adjust(-0.05); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.label(title))
        .accessibilityValue(current.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(0.05)
            case .decrement: adjust(-0.05)
            @unknown default: break
            }
        }
        .help("上下拖曳調整音量，按兩下回到 100%")
    }

    private func adjust(_ amount: Double) {
        onChange(clamped(volume + amount))
    }

    private func clamped(_ value: Double) -> Double {
        min(1.5, max(0, value))
    }
}
