import SwiftUI

struct ArrangementWorkspaceSelection: Equatable {
    enum PlaybackScope { case scene, song }

    var pad = 0
    var sceneID: UUID?
    var bar = 0
    var scope: PlaybackScope = .scene
    var rangeSourceID: UUID?
    var sampleStart = 0.0
    var sampleEnd = 0.0
    var chopBeats = 1
}

struct ArrangementWorkspace: View {
    @ObservedObject var model: SessionModel
    @Binding var selection: ArrangementWorkspaceSelection
    let onPad: (Int) -> Void
    var onTransfer: () -> Void = {}
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        ArrangementWorkspaceContent(
            model: model, project: model.arrangement, sources: model.session.sources,
            source: model.selectedSource ?? model.session.sources.first,
            hasSelectedClip: model.selectedClip != nil, busy: model.busy != nil,
            previewingSource: model.previewingSource,
            language: locale.identifier, appearance: appearance, displayedSelection: selection,
            selection: $selection, onPad: onPad, onTransfer: onTransfer
        )
        .equatable()
    }
}

// The session also publishes live meters and playback time. These do not change the
// arrangement editor, so keep its grid and timeline outside those redraws.
private struct ArrangementWorkspaceContent: View, Equatable {
    let model: SessionModel
    let project: ArrangementProject
    let sources: [SourceMedia]
    let source: SourceMedia?
    let hasSelectedClip: Bool
    let busy: Bool
    let previewingSource: Bool
    let language: String
    let appearance: ColorScheme
    let displayedSelection: ArrangementWorkspaceSelection
    @Binding var selection: ArrangementWorkspaceSelection
    let onPad: (Int) -> Void
    let onTransfer: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.project == rhs.project
            && lhs.hasSelectedClip == rhs.hasSelectedClip && lhs.busy == rhs.busy
            && lhs.previewingSource == rhs.previewingSource && lhs.language == rhs.language
            && lhs.appearance == rhs.appearance && lhs.displayedSelection == rhs.displayedSelection
            && lhs.source?.id == rhs.source?.id && lhs.source?.path == rhs.source?.path
            && lhs.source?.duration == rhs.source?.duration && lhs.source?.bpm == rhs.source?.bpm
            && lhs.source?.firstBeat == rhs.source?.firstBeat && lhs.source?.waveform == rhs.source?.waveform
            && lhs.sources.elementsEqual(rhs.sources, by: { $0.id == $1.id && $0.path == $1.path })
    }

    private var scene: ArrangementScene? {
        project.scenes.first { $0.id == selection.sceneID } ?? project.scenes.first
    }
    private var bar: Int { min(selection.bar, max(0, (scene?.bars ?? 1) - 1)) }

    private func playback(for assignedPads: [Int]) -> ArrangementPlayback? {
        let padMask = assignedPads.reduce(UInt16(0)) { $0 | (1 << $1) }
        func hasNotes(_ scene: ArrangementScene) -> Bool {
            scene.hits.contains { padMask & (1 << $0.pad) != 0 }
        }
        switch selection.scope {
        case .scene:
            guard let scene, hasNotes(scene) else { return nil }
            return .scene(scene.id)
        case .song:
            let scheduled = Set(project.song.map(\.sceneID))
            guard project.scenes.contains(where: { scheduled.contains($0.id) && hasNotes($0) }) else { return nil }
            return .song
        }
    }

    var body: some View {
        let assignedPads = project.pads.indices.filter { project.pads[$0] != nil }
        VStack(spacing: 0) {
            transport(playback(for: assignedPads))
            Divider()
            GeometryReader { proxy in
                let stacked = proxy.size.width < 740
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                     : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                ScrollView {
                    layout {
                        VStack(spacing: 12) {
                            samplePanel
                            padsPanel
                        }
                        .frame(width: stacked ? nil : min(322, max(262, (proxy.size.width - 42) * 0.38)))
                        VStack(spacing: 12) {
                            scenePanel(assignedPads: assignedPads)
                            songPanel
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .disabled(busy)
                }
            }
        }
        .background(BeatBlocksPalette.canvas)
        .onChange(of: source?.id, initial: true) { _, id in
            if selection.rangeSourceID != id { resetSampleRange() }
        }
        .onChange(of: scene?.id) { _, _ in selection.bar = 0 }
    }

    private func transport(_ playback: ArrangementPlayback?) -> some View {
        HStack(spacing: 10) {
            Text("編曲")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            Picker("試聽與送出範圍", selection: $selection.scope) {
                Text("目前場景").tag(ArrangementWorkspaceSelection.PlaybackScope.scene)
                Text("歌曲順序").tag(ArrangementWorkspaceSelection.PlaybackScope.song)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 168)
            Button("試聽編曲", systemImage: "play.fill") {
                if let playback { model.previewArrangement(playback) }
            }
            .disabled(playback == nil || busy)
            Button("停止試聽", systemImage: "stop.fill", action: model.stop)
                .labelStyle(.iconOnly)
                .disabled(!previewingSource && !busy)
            Button("送到多軌", systemImage: "arrow.right.to.line") {
                if let playback, model.insertArrangement(playback) { onTransfer() }
            }
            .buttonStyle(.borderedProminent)
            .tint(BeatBlocksPalette.accent)
            .disabled(playback == nil || busy)
            .help("從多軌播放頭的位置插入編排")
        }
        .font(.system(size: 12, weight: .medium))
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(BeatBlocksPalette.panel)
    }

    private var samplePanel: some View {
        panel {
            arrangementSectionTitle("取樣")
            if let source {
                Picker("取樣來源", selection: Binding(
                    get: { Optional(source.id) }, set: { model.sourceID = $0 }
                )) {
                    ForEach(sources) { item in
                        Text(item.label).tag(Optional(item.id))
                    }
                }
                .labelsHidden()
                .help(source.label)

                ArrangementSampleWaveform(source: source, start: selection.sampleStart, end: selection.sampleEnd,
                                          appearance: appearance, language: language) { start, end in
                    selection.sampleStart = start
                    selection.sampleEnd = end
                }
                .equatable()
                .frame(height: 55)

                HStack(spacing: 8) {
                    rangeField("起點（秒）", value: $selection.sampleStart)
                    rangeField("終點（秒）", value: $selection.sampleEnd)
                    Button("選取整首", systemImage: "arrow.left.and.right", action: resetSampleRange)
                        .labelStyle(.iconOnly)
                        .help("將取樣範圍設為整首音檔")
                }
                .font(.system(size: 11))

                sampleActions(source)
            } else {
                Text("匯入音檔後即可選擇取樣範圍。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
                Button("匯入音檔", systemImage: "plus", action: model.chooseSource)
            }
        }
    }

    private func sampleActions(_ source: SourceMedia) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                assignSampleButton(source)
                chopControls(source)
                sampleOptions
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    assignSampleButton(source)
                    sampleOptions
                }
                chopControls(source)
            }
        }
        .controlSize(.small)
    }

    private func assignSampleButton(_ source: SourceMedia) -> some View {
        Button("指派取樣") {
            if let range = validRange(for: source) {
                _ = model.assignArrangementPad(selection.pad, sourceID: source.id,
                                               start: range.lowerBound, end: range.upperBound)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(BeatBlocksPalette.cue)
        .disabled(validRange(for: source) == nil)
        .help(AppText.format("指派目前範圍到 Pad %lld", selection.pad + 1))
    }

    private func chopControls(_ source: SourceMedia) -> some View {
        HStack(spacing: 6) {
            Button("自動切格") {
                if let range = validRange(for: source) {
                    _ = model.autoFillArrangementPads(sourceID: source.id, start: range.lowerBound,
                                                      end: range.upperBound, beats: selection.chopBeats)
                }
            }
            .disabled(!canChop(source))
            .help("依原曲拍格取樣，最多填入 8 個空白 Pad")

            Picker("每片拍數", selection: $selection.chopBeats) {
                ForEach(SessionModel.arrangementSliceBeatOptions, id: \.self) { beats in
                    Text(beats == 1 ? AppText.label("1 拍") : AppText.format("%lld 拍", beats)).tag(beats)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("每片拍數")
            .help("自動切格時每個 Pad 的長度")
        }
    }

    private var sampleOptions: some View {
        Menu("取樣選項", systemImage: "ellipsis.circle") {
            Button("將所選方塊指派到 Pad") { _ = model.assignSelectedArrangementPad(selection.pad) }
                .disabled(!hasSelectedClip)
            Button("依所選方塊的拍格填入空白 Pad") { _ = model.autoFillSelectedArrangementPads(beats: selection.chopBeats) }
                .disabled(!hasSelectedClip)
        }
        .labelStyle(.iconOnly)
        .fixedSize()
    }

    private var padsPanel: some View {
        panel {
            HStack {
                arrangementSectionTitle("取樣 Pad")
                Spacer(minLength: 0)
                Text(AppText.format("已選 Pad %lld", selection.pad + 1))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(project.pads.indices, id: \.self) { index in padButton(index) }
            }
        }
    }

    private func padButton(_ index: Int) -> some View {
        let pad = project.pads[index]
        let label = pad.flatMap { sample in sources.first { $0.id == sample.sourceID }?.label }
        let selected = index == selection.pad
        let color = arrangementPadColor(index)
        let key = ArrangementPadShortcut.key(for: index)
        let shortcutHint = AppText.format("鍵盤快捷鍵 %@", key)
        return Button { onPad(index) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text(padNumber(index))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Spacer(minLength: 0)
                    Text(verbatim: key)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(selected ? color : BeatBlocksPalette.secondary)
                        .frame(width: 16, height: 16)
                        .background(BeatBlocksPalette.canvas, in: RoundedRectangle(cornerRadius: 3))
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(BeatBlocksPalette.line) }
                        .accessibilityHidden(true)
                }
                HStack(spacing: 4) {
                    Image(systemName: pad == nil ? "plus" : "waveform")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(pad == nil ? BeatBlocksPalette.secondary : color)
                        .accessibilityHidden(true)
                    if let pad {
                        Text(label ?? formatTime(pad.end - pad.start))
                            .font(.system(size: 10))
                            .foregroundStyle(BeatBlocksPalette.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(height: 13)
            }
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .padding(.horizontal, 7)
            .background(selected ? color.opacity(0.15) : BeatBlocksPalette.control,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? color : BeatBlocksPalette.line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.format("Pad %lld", index + 1))
        .accessibilityValue(Text(label ?? AppText.label("空白")))
        .accessibilityHint(shortcutHint)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help([label ?? AppText.label("選取此 Pad 來指派取樣"), shortcutHint].joined(separator: "\n"))
        .contextMenu {
            if pad != nil {
                Button("清除 Pad", role: .destructive) { model.clearArrangementPad(index) }
            }
        }
    }

    private func scenePanel(assignedPads: [Int]) -> some View {
        panel {
            HStack(spacing: 8) {
                arrangementSectionTitle("場景")
                Spacer(minLength: 1)
                Text("BPM").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                DJTempoField(bpm: project.bpm, range: ArrangementProject.bpmRange, tint: BeatBlocksPalette.cue,
                             font: .system(size: 12, weight: .semibold, design: .monospaced),
                             fieldHeight: 27, onChange: model.setArrangementBPM)
                    .frame(width: 61)
                syncButton
                Button("新增場景", systemImage: "plus") {
                    if let id = model.addArrangementScene() { selection.sceneID = id }
                }
                .disabled(project.scenes.count >= ArrangementProject.maximumScenes)
            }
            if let scene {
                sceneControls(scene)
                if assignedPads.isEmpty {
                    Text("先指派一個取樣 Pad，就可以編排步進。")
                        .foregroundStyle(BeatBlocksPalette.secondary)
                } else {
                    stepGrid(scene, assignedPads: assignedPads)
                }
            } else {
                Text("新增場景後，就可以用取樣 Pad 編排節奏。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
        }
    }

    private var syncButton: some View {
        let synced = project.syncTempo
        return Button { model.setArrangementSync(!synced) } label: {
            Text(verbatim: "SYNC")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .frame(minWidth: 38, minHeight: 23)
                .foregroundStyle(synced ? BeatBlocksPalette.onAccent : BeatBlocksPalette.secondary)
                .background(synced ? BeatBlocksPalette.cue : BeatBlocksPalette.control,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("BPM 同步")
        .accessibilityAddTraits(synced ? .isSelected : [])
        .help(AppText.label(synced ? "取樣依專案 BPM 變速並保留音高。按一下改回原速。"
                                   : "取樣以原速播放。按一下依專案 BPM 同步。"))
    }

    private func sceneControls(_ scene: ArrangementScene) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Picker("目前場景", selection: Binding(
                    get: { Optional(scene.id) }, set: { selection.sceneID = $0 }
                )) {
                    ForEach(project.scenes) { item in Text(arrangementSceneTitle(item)).tag(Optional(item.id)) }
                }
                .labelsHidden()
                ArrangementSceneName(name: scene.name, display: arrangementSceneTitle(scene)) {
                    model.updateArrangementScene(scene.id, name: $0)
                }
                    .id(scene.id)
                Button("移除場景", systemImage: "trash", role: .destructive) { model.removeArrangementScene(scene.id) }
                    .labelStyle(.iconOnly)
                    .help("移除場景與歌曲順序中的這個場景")
            }
            HStack(spacing: 8) {
                Picker("小節數", selection: Binding(
                    get: { scene.bars }, set: { model.updateArrangementScene(scene.id, bars: $0) }
                )) {
                    ForEach(ArrangementProject.barOptions, id: \.self) { count in
                        Text(count == 1 ? AppText.label("1 小節") : AppText.format("%lld 小節", count)).tag(count)
                    }
                }
                .fixedSize()
                Spacer(minLength: 0)
                if scene.bars > 1 {
                    Picker("編輯小節", selection: Binding(get: { bar }, set: { selection.bar = $0 })) {
                        ForEach(0..<scene.bars, id: \.self) { index in Text("\(index + 1)").tag(index) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: scene.bars > 4 ? 280 : 145)
                }
            }
        }
        .controlSize(.small)
    }

    private func stepGrid(_ scene: ArrangementScene, assignedPads: [Int]) -> some View {
        let firstStep = bar * 16
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text("Pad")
                    .frame(width: 34, alignment: .leading)
                ForEach(0..<4) { beat in
                    Text("\(beat + 1)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(BeatBlocksPalette.secondary)
            .accessibilityHidden(true)

            ForEach(assignedPads, id: \.self) { index in
                let mask = (0..<16).reduce(UInt16(0)) { mask, division in
                    scene.hits.contains(ArrangementHit(pad: index, step: firstStep + division))
                        ? mask | (1 << division) : mask
                }
                ArrangementStepRow(sceneID: scene.id, pad: index, firstStep: firstStep, activeSteps: mask,
                                   selected: index == selection.pad, language: language,
                                   onSelect: { selection.pad = index },
                                   onToggle: { step in
                                       selection.pad = index
                                       model.toggleArrangementStep(sceneID: scene.id, pad: index, step: step)
                                   })
                    .equatable()
            }
        }
        .padding(8)
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
    }

    private var songPanel: some View {
        panel {
            ArrangementSongContent(model: model, project: project, selectedSceneID: scene?.id,
                                   language: language, appearance: appearance,
                                   onSelect: { selection.sceneID = $0 })
                .equatable()
        }
    }

    private func rangeField(_ label: LocalizedStringKey, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).foregroundStyle(BeatBlocksPalette.secondary)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
        }
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9, content: content)
            .font(.system(size: 12))
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BeatBlocksPalette.line).allowsHitTesting(false) }
    }

    private func validRange(for source: SourceMedia) -> ClosedRange<Double>? {
        guard ArrangementSample(sourceID: source.id, start: selection.sampleStart, end: selection.sampleEnd).fits(in: source.duration)
        else { return nil }
        return selection.sampleStart...selection.sampleEnd
    }

    private func canChop(_ source: SourceMedia) -> Bool {
        validRange(for: source) != nil && project.pads.contains { $0 == nil }
    }

    private func resetSampleRange() {
        selection.rangeSourceID = source?.id
        selection.sampleStart = 0
        selection.sampleEnd = source?.duration ?? 0
    }

    private func padNumber(_ index: Int) -> String { String(format: "%02d", index + 1) }

}

/// Names the app generated follow the interface language; typed names and scenes saved
/// before the naming source was recorded are shown exactly as stored.
private func arrangementSceneTitle(_ scene: ArrangementScene) -> String {
    guard scene.autoNamed == true, scene.name.hasPrefix("場景 "),
          let number = Int(scene.name.dropFirst(3)), number > 0 else { return scene.name }
    return AppText.format("場景 %lld", number)
}

private func arrangementSectionTitle(_ label: LocalizedStringKey) -> some View {
    Text(label)
        .font(.system(size: 13, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
}

private func arrangementPadColor(_ index: Int) -> Color {
    [BeatBlocksPalette.cue, BeatBlocksPalette.accent, .orange, .purple][index / 4 % 4]
}

private struct ArrangementStepRow: View, Equatable {
    let sceneID: UUID
    let pad: Int
    let firstStep: Int
    let activeSteps: UInt16
    let selected: Bool
    let language: String
    let onSelect: () -> Void
    let onToggle: (Int) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sceneID == rhs.sceneID && lhs.pad == rhs.pad && lhs.firstStep == rhs.firstStep
            && lhs.activeSteps == rhs.activeSteps && lhs.selected == rhs.selected && lhs.language == rhs.language
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onSelect) {
                Text(String(format: "%02d", pad + 1))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 34, height: 23)
                    .foregroundStyle(selected ? arrangementPadColor(pad) : BeatBlocksPalette.secondary)
                    .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppText.format("Pad %lld", pad + 1))
            .accessibilityAddTraits(selected ? .isSelected : [])
            ForEach(0..<4) { beat in
                HStack(spacing: 3) {
                    ForEach(0..<4) { division in
                        stepButton(beat * 4 + division)
                    }
                }
            }
        }
    }

    private func stepButton(_ division: Int) -> some View {
        let enabled = activeSteps & (1 << division) != 0
        let step = firstStep + division
        return Button { onToggle(step) } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(enabled ? arrangementPadColor(pad) : BeatBlocksPalette.control)
                .overlay {
                    if enabled {
                        Circle().fill(BeatBlocksPalette.onAccent).frame(width: 4, height: 4)
                    }
                }
                .frame(height: 23)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.format("Pad %lld，第 %lld 步", pad + 1, step + 1))
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }
}

private struct ArrangementSampleWaveform: View, Equatable {
    let source: SourceMedia
    let start: Double
    let end: Double
    let appearance: ColorScheme
    let language: String
    let onRange: (Double, Double) -> Void
    @GestureState private var selection: ClosedRange<Double>?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source.id == rhs.source.id && lhs.source.duration == rhs.source.duration
            && lhs.source.waveform == rhs.source.waveform && lhs.start == rhs.start && lhs.end == rhs.end
            && lhs.appearance == rhs.appearance && lhs.language == rhs.language
    }

    var body: some View {
        GeometryReader { geometry in
            if source.duration.isFinite, source.duration > 0 {
                let rectangle = selectionPath(in: geometry.size)
                ZStack {
                    rectangle.fill(BeatBlocksPalette.cue.opacity(0.16))
                    ArrangementWaveformTrace(samples: source.waveform, appearance: appearance).equatable()
                    rectangle.stroke(BeatBlocksPalette.cue.opacity(0.7), lineWidth: 1)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3)
                    .updating($selection) { value, draft, _ in draft = range(for: value, width: geometry.size.width) }
                    .onEnded { value in
                        let next = range(for: value, width: geometry.size.width)
                        let sample = ArrangementSample(sourceID: source.id, start: next.lowerBound, end: next.upperBound)
                        if sample.fits(in: source.duration) { onRange(sample.start, sample.end) }
                    })
            }
        }
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 5))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityLabel("取樣波形")
        .accessibilityValue("\(formatTime(start, precise: true)) – \(formatTime(end, precise: true))")
        .help("在波形上拖曳選取取樣範圍，也可以輸入起點與終點")
    }

    private func selectionPath(in size: CGSize) -> Path {
        let first = start.isFinite ? start : 0
        let last = end.isFinite ? end : source.duration
        let displayed = selection ?? (min(first, last)...max(first, last))
        let left = x(for: displayed.lowerBound, width: size.width)
        let right = x(for: displayed.upperBound, width: size.width)
        return Path(CGRect(x: left, y: 0, width: right - left, height: size.height))
    }

    private func range(for gesture: DragGesture.Value, width: Double) -> ClosedRange<Double> {
        let first = time(at: gesture.startLocation.x, width: width)
        let last = time(at: gesture.location.x, width: width)
        return min(first, last)...max(first, last)
    }

    private func time(at x: Double, width: Double) -> Double {
        min(1, max(0, x / max(width, 1))) * source.duration
    }

    private func x(for time: Double, width: Double) -> Double {
        min(1, max(0, time / source.duration)) * width
    }
}

private struct ArrangementWaveformTrace: View, Equatable {
    let samples: [Float]
    let appearance: ColorScheme

    var body: some View {
        Canvas { context, size in
            var waveform = Path()
            let columns = min(samples.count, max(0, Int(size.width / 2)))
            let center = size.height / 2
            for column in 0..<columns {
                let index = column * samples.count / columns
                let sample = samples[index].isFinite ? min(1, max(0, Double(samples[index]))) : 0
                let x = (Double(column) + 0.5) / Double(columns) * size.width
                let amplitude = max(0.5, center * 0.84 * sample)
                waveform.move(to: CGPoint(x: x, y: center - amplitude))
                waveform.addLine(to: CGPoint(x: x, y: center + amplitude))
            }
            context.stroke(waveform, with: .color(BeatBlocksPalette.accent), lineWidth: 1)
        }
    }
}

// Note edits change scene hits but leave the song's order and layout unchanged.
private struct ArrangementSongContent: View, Equatable {
    let model: SessionModel
    let project: ArrangementProject
    let selectedSceneID: UUID?
    let language: String
    let appearance: ColorScheme
    let onSelect: (UUID) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.project.bpm == rhs.project.bpm
            && lhs.project.song == rhs.project.song && lhs.selectedSceneID == rhs.selectedSceneID
            && lhs.language == rhs.language && lhs.appearance == rhs.appearance
            && lhs.project.scenes.elementsEqual(rhs.project.scenes) {
                $0.id == $1.id && $0.bars == $1.bars && $0.name == $1.name && $0.autoNamed == $1.autoNamed
            }
    }

    var body: some View {
        let layout = project.songLayout()
        let palette: [Color] = [BeatBlocksPalette.cue, BeatBlocksPalette.accent, .orange, .purple, .pink, .teal]
        let sceneLabels = Dictionary(project.scenes.enumerated().map { index, scene in
            (scene.id, (title: arrangementSceneTitle(scene), tint: palette[index % palette.count]))
        }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                arrangementSectionTitle("歌曲順序")
                if !project.song.isEmpty {
                    Text(AppText.format("%lld 小節・%@", layout.totalBars, formatTime(layout.duration)))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                }
                Spacer(minLength: 1)
                Button("加入目前場景", systemImage: "plus") {
                    if let selectedSceneID { model.appendArrangementScene(selectedSceneID) }
                }
                .disabled(selectedSceneID == nil || project.song.count >= ArrangementProject.maximumSongEntries)
            }
            if project.song.isEmpty {
                Text("加入場景後，可以調整播放順序和重複次數。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
            } else {
                ArrangementSongTimeline(layout: layout, selectedSceneID: selectedSceneID,
                                        title: { sceneLabels[$0]?.title ?? "" },
                                        color: { sceneLabels[$0]?.tint ?? BeatBlocksPalette.cue }, onSelect: onSelect)
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(project.song.enumerated()), id: \.element.id) { position, entry in
                        songRow(entry, position: position, title: sceneLabels[entry.sceneID]?.title ?? "")
                    }
                }
            }
        }
    }

    private func songRow(_ entry: ArrangementSongEntry, position: Int, title: String) -> some View {
        HStack(spacing: 7) {
            Text(String(format: "%02d", position + 1))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(BeatBlocksPalette.secondary)
            Button(title) {
                onSelect(entry.sceneID)
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .help(title)
            Spacer(minLength: 0)
            Stepper(value: Binding(get: { entry.repeats }, set: { model.setArrangementRepeat(entry.id, count: $0) }),
                    in: ArrangementProject.repeatRange) {
                Text("×\(entry.repeats)")
                    .font(.system(size: 11, design: .monospaced))
            }
            .fixedSize()
            .accessibilityLabel("場景重複次數")
            Button("上移場景", systemImage: "arrow.up") { model.moveArrangementSongEntry(entry.id, offset: -1) }
                .disabled(position == 0)
            Button("下移場景", systemImage: "arrow.down") { model.moveArrangementSongEntry(entry.id, offset: 1) }
                .disabled(position + 1 == project.song.count)
            Button("從歌曲順序移除", systemImage: "xmark", role: .destructive) { model.removeArrangementSongEntry(entry.id) }
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(6)
        .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Scene blocks laid out across the song's bars.
private struct ArrangementSongTimeline: View {
    let layout: ArrangementSongLayout
    let selectedSceneID: UUID?
    let title: (UUID) -> String
    let color: (UUID) -> Color
    let onSelect: (UUID) -> Void

    private let minimumBarWidth = 18.0
    private let minimumBlockWidth = 80.0
    private let rulerHeight = 15.0
    private let blockHeight = 38.0

    var body: some View {
        GeometryReader { proxy in
            let bars = max(1, layout.totalBars)
            let shortestBlock = max(1, layout.blocks.map(\.bars).min() ?? 1)
            let unit = max(proxy.size.width / Double(bars), minimumBarWidth,
                           minimumBlockWidth / Double(shortestBlock))
            let width = Double(bars) * unit
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 3) {
                    ruler(bars: bars, unit: unit)
                        .frame(width: width, height: rulerHeight)
                    LazyHStack(spacing: 2) {
                        ForEach(layout.blocks, id: \.entryID) { block in
                            blockButton(block, unit: unit)
                        }
                    }
                    .frame(width: width, height: blockHeight, alignment: .topLeading)
                }
                .padding(.bottom, 6)
            }
        }
        .frame(height: rulerHeight + blockHeight + 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("歌曲編排時間軸")
    }

    private func ruler(bars: Int, unit: Double) -> some View {
        Canvas { context, size in
            var majorTicks = Path()
            var minorTicks = Path()
            for bar in 0...bars {
                let x = min(size.width - 0.5, Double(bar) * unit)
                if bar % 4 == 0 {
                    majorTicks.move(to: CGPoint(x: x, y: 2))
                    majorTicks.addLine(to: CGPoint(x: x, y: size.height))
                } else {
                    minorTicks.move(to: CGPoint(x: x, y: size.height - 5))
                    minorTicks.addLine(to: CGPoint(x: x, y: size.height))
                }
            }
            context.stroke(majorTicks, with: .color(BeatBlocksPalette.line), lineWidth: 1)
            context.stroke(minorTicks, with: .color(BeatBlocksPalette.line), lineWidth: 0.5)
            for bar in stride(from: 0, to: bars, by: 4) {
                let x = min(size.width - 0.5, Double(bar) * unit)
                context.draw(Text(verbatim: "\(bar + 1)")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(BeatBlocksPalette.secondary),
                             at: CGPoint(x: x + 3, y: 1), anchor: .topLeading)
            }
        }
        .accessibilityHidden(true)
    }

    private func blockButton(_ block: ArrangementSongLayout.Block, unit: Double) -> some View {
        let tint = color(block.sceneID)
        let selected = block.sceneID == selectedSceneID
        let name = title(block.sceneID)
        return Button { onSelect(block.sceneID) } label: {
            HStack(spacing: 4) {
                Text(name).lineLimit(1)
                Text(verbatim: "×\(block.repeats)").monospacedDigit().fixedSize()
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(BeatBlocksPalette.ink)
            .padding(.horizontal, 5)
            .frame(width: max(4, Double(block.bars) * unit - 2), height: blockHeight, alignment: .leading)
            .background(tint.opacity(selected ? 0.42 : 0.22), in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(tint, lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(AppText.format("%@・第 %lld 小節起・%lld 小節", name, block.startBar + 1, block.bars))
        .accessibilityLabel(AppText.format("%@・第 %lld 小節起・%lld 小節", name, block.startBar + 1, block.bars))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ArrangementSceneName: View {
    let name: String
    /// Shown while the field is not being edited; editing always starts from the stored name.
    let display: String
    let onRename: (String) -> Void
    @FocusState private var editing: Bool
    @State private var pendingName: String?

    var body: some View {
        TextField("場景名稱", text: Binding(get: { editing ? pendingName ?? name : display },
                                           set: { pendingName = $0 }))
            .textFieldStyle(.roundedBorder)
            .onChange(of: name) { _, _ in pendingName = nil }
            .onChange(of: editing) { _, focused in
                if !focused { commit() }
            }
            .focused($editing)
            .onSubmit { editing = false }
            .onDisappear(perform: commit)
    }

    private func commit() {
        guard let pendingName else { return }
        self.pendingName = nil
        let updated = pendingName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !updated.isEmpty, updated != name { onRename(updated) }
    }
}
