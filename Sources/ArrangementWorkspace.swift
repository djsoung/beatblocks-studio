import SwiftUI

struct ArrangementWorkspace: View {
    @ObservedObject var model: SessionModel
    var onTransfer: () -> Void = {}

    @State private var selectedPad = 0
    @State private var selectedSceneID: UUID?
    @State private var selectedBar = 0
    @State private var scope: PlaybackScope = .scene
    @State private var rangeSourceID: UUID?
    @State private var sampleStart = 0.0
    @State private var sampleEnd = 0.0

    private enum PlaybackScope { case scene, song }

    private var source: SourceMedia? { model.selectedSource ?? model.session.sources.first }
    private var scene: ArrangementScene? {
        model.arrangement.scenes.first { $0.id == selectedSceneID } ?? model.arrangement.scenes.first
    }
    private var bar: Int { min(selectedBar, max(0, (scene?.bars ?? 1) - 1)) }
    private var padIndexes: [Int] { Array(model.arrangement.pads.indices) }
    private var assignedPads: [Int] { padIndexes.filter { model.arrangement.pads[$0] != nil } }
    private var playback: ArrangementPlayback? {
        switch scope {
        case .scene:
            guard let scene, hasNotes(scene) else { return nil }
            return .scene(scene.id)
        case .song:
            let scheduled = Set(model.arrangement.song.map(\.sceneID))
            guard model.arrangement.scenes.contains(where: { scheduled.contains($0.id) && hasNotes($0) }) else { return nil }
            return .song
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            transport
            Divider()
            GeometryReader { proxy in
                let stacked = proxy.size.width < 690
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
                            scenePanel
                            songPanel
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .disabled(model.busy != nil)
                }
            }
        }
        .background(BeatBlocksPalette.canvas)
        .onChange(of: source?.id, initial: true) { _, id in
            if rangeSourceID != id { resetSampleRange() }
        }
        .onChange(of: scene?.id) { _, _ in selectedBar = 0 }
    }

    private var transport: some View {
        HStack(spacing: 10) {
            Text("編曲")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            Picker("試聽與送出範圍", selection: $scope) {
                Text("目前場景").tag(PlaybackScope.scene)
                Text("歌曲順序").tag(PlaybackScope.song)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 168)
            Button("試聽編曲", systemImage: "play.fill") {
                if let playback { model.previewArrangement(playback) }
            }
            .disabled(playback == nil || model.busy != nil)
            Button("停止試聽", systemImage: "stop.fill", action: model.stop)
                .labelStyle(.iconOnly)
                .disabled(!(model.playing && model.previewingSource) && model.busy == nil)
            Button("送到多軌", systemImage: "arrow.right.to.line") {
                if let playback, model.insertArrangement(playback) { onTransfer() }
            }
            .buttonStyle(.borderedProminent)
            .tint(BeatBlocksPalette.accent)
            .disabled(playback == nil || model.busy != nil)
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
            sectionTitle("取樣")
            if let source {
                Picker("取樣來源", selection: Binding(
                    get: { Optional(source.id) }, set: { model.sourceID = $0 }
                )) {
                    ForEach(model.session.sources) { item in
                        Text(item.label).tag(Optional(item.id))
                    }
                }
                .labelsHidden()
                .help(source.label)

                ArrangementSampleWaveform(source: source, start: sampleStart, end: sampleEnd) { start, end in
                    sampleStart = start
                    sampleEnd = end
                }
                .frame(height: 55)

                HStack(spacing: 8) {
                    rangeField("起點（秒）", value: $sampleStart)
                    rangeField("終點（秒）", value: $sampleEnd)
                    Button("選取整首", systemImage: "arrow.left.and.right", action: resetSampleRange)
                        .labelStyle(.iconOnly)
                        .help("將取樣範圍設為整首音檔")
                }
                .font(.system(size: 11))

                HStack(spacing: 6) {
                    Button("指派取樣") {
                        if let range = validRange(for: source) {
                            _ = model.assignArrangementPad(selectedPad, sourceID: source.id,
                                                           start: range.lowerBound, end: range.upperBound)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BeatBlocksPalette.cue)
                    .disabled(validRange(for: source) == nil)
                    .help(AppText.format("指派目前範圍到 Pad %lld", selectedPad + 1))

                    Button("自動切格") {
                        if let range = validRange(for: source) {
                            _ = model.autoFillArrangementPads(sourceID: source.id, start: range.lowerBound, end: range.upperBound)
                        }
                    }
                    .disabled(!canChop(source))
                    .help("依原曲拍格取樣，最多填入 8 個空白 Pad")

                    Spacer(minLength: 0)
                    Menu("取樣選項", systemImage: "ellipsis.circle") {
                        Button("將所選方塊指派到 Pad") { _ = model.assignSelectedArrangementPad(selectedPad) }
                            .disabled(model.selectedClip == nil)
                        Button("依所選方塊的拍格填入空白 Pad") { _ = model.autoFillSelectedArrangementPads() }
                            .disabled(model.selectedClip == nil)
                    }
                    .labelStyle(.iconOnly)
                }
                .controlSize(.small)
            } else {
                Text("匯入音檔後即可選擇取樣範圍。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
                Button("匯入音檔", systemImage: "plus", action: model.chooseSource)
            }
        }
    }

    private var padsPanel: some View {
        panel {
            HStack {
                sectionTitle("取樣 Pad")
                Spacer(minLength: 0)
                Text(AppText.format("已選 Pad %lld", selectedPad + 1))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(padIndexes, id: \.self) { index in padButton(index) }
            }
        }
    }

    private func padButton(_ index: Int) -> some View {
        let pad = model.arrangement.pads[index]
        let label = pad.flatMap { model.media($0.sourceID)?.label }
        let selected = index == selectedPad
        let color = padColor(index)
        return Button {
            selectedPad = index
            if let pad {
                rangeSourceID = pad.sourceID
                model.sourceID = pad.sourceID
                sampleStart = pad.start
                sampleEnd = pad.end
                model.previewArrangementPad(index)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text(padNumber(index))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Spacer(minLength: 0)
                    Image(systemName: pad == nil ? "plus" : "waveform")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(pad == nil ? BeatBlocksPalette.secondary : color)
                        .accessibilityHidden(true)
                }
                if let pad {
                    Text(label ?? formatTime(pad.end - pad.start))
                        .font(.system(size: 10))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                        .lineLimit(1)
                }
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
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label ?? AppText.label("選取此 Pad 來指派取樣"))
        .contextMenu {
            if pad != nil {
                Button("清除 Pad", role: .destructive) { model.clearArrangementPad(index) }
            }
        }
    }

    private var scenePanel: some View {
        panel {
            HStack(spacing: 8) {
                sectionTitle("場景")
                Spacer(minLength: 1)
                Text("BPM").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                DJTempoField(bpm: model.arrangement.bpm, range: ArrangementProject.bpmRange, tint: BeatBlocksPalette.cue,
                             font: .system(size: 12, weight: .semibold, design: .monospaced),
                             fieldHeight: 27, onChange: model.setArrangementBPM)
                    .frame(width: 61)
                Button("新增場景", systemImage: "plus") {
                    if let id = model.addArrangementScene() { selectedSceneID = id }
                }
                .disabled(model.arrangement.scenes.count >= ArrangementProject.maximumScenes)
            }
            if let scene {
                sceneControls(scene)
                if assignedPads.isEmpty {
                    Text("先指派一個取樣 Pad，就可以編排步進。")
                        .foregroundStyle(BeatBlocksPalette.secondary)
                } else {
                    stepGrid(scene)
                }
            } else {
                Text("新增場景後，就可以用取樣 Pad 編排節奏。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
        }
    }

    private func sceneControls(_ scene: ArrangementScene) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Picker("目前場景", selection: Binding(
                    get: { Optional(scene.id) }, set: { selectedSceneID = $0 }
                )) {
                    ForEach(model.arrangement.scenes) { item in Text(item.name).tag(Optional(item.id)) }
                }
                .labelsHidden()
                ArrangementSceneName(name: scene.name) { model.updateArrangementScene(scene.id, name: $0) }
                    .id(scene.id)
                Button("移除場景", systemImage: "trash", role: .destructive) { model.removeArrangementScene(scene.id) }
                    .labelStyle(.iconOnly)
                    .help("移除場景與歌曲順序中的這個場景")
            }
            HStack(spacing: 8) {
                Picker("小節數", selection: Binding(
                    get: { scene.bars }, set: { model.updateArrangementScene(scene.id, bars: $0) }
                )) {
                    ForEach(ArrangementProject.barOptions, id: \.self) { count in Text("\(count) 小節").tag(count) }
                }
                .fixedSize()
                Spacer(minLength: 0)
                if scene.bars > 1 {
                    Picker("編輯小節", selection: Binding(get: { bar }, set: { selectedBar = $0 })) {
                        ForEach(0..<scene.bars, id: \.self) { index in Text("\(index + 1)").tag(index) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 145)
                }
            }
        }
        .controlSize(.small)
    }

    private func stepGrid(_ scene: ArrangementScene) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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
                HStack(spacing: 7) {
                    Button { selectedPad = index } label: {
                        Text(padNumber(index))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .frame(width: 34, height: 23)
                            .foregroundStyle(index == selectedPad ? padColor(index) : BeatBlocksPalette.secondary)
                            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AppText.format("Pad %lld", index + 1))
                    .accessibilityAddTraits(index == selectedPad ? .isSelected : [])
                    ForEach(0..<4) { beat in
                        HStack(spacing: 3) {
                            ForEach(0..<4) { division in
                                stepButton(scene, pad: index, step: bar * 16 + beat * 4 + division)
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
    }

    private func stepButton(_ scene: ArrangementScene, pad: Int, step: Int) -> some View {
        let enabled = scene.hits.contains(ArrangementHit(pad: pad, step: step))
        return Button {
            selectedPad = pad
            model.toggleArrangementStep(sceneID: scene.id, pad: pad, step: step)
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(enabled ? padColor(pad) : BeatBlocksPalette.control)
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

    private var songPanel: some View {
        panel {
            HStack(spacing: 8) {
                sectionTitle("歌曲順序")
                Spacer(minLength: 1)
                Button("加入目前場景", systemImage: "plus") {
                    if let scene { model.appendArrangementScene(scene.id) }
                }
                .disabled(scene == nil || model.arrangement.song.count >= ArrangementProject.maximumSongEntries)
            }
            if model.arrangement.song.isEmpty {
                Text("加入場景後，可以調整播放順序和重複次數。")
                    .foregroundStyle(BeatBlocksPalette.secondary)
            } else {
                ForEach(Array(model.arrangement.song.enumerated()), id: \.element.id) { position, entry in
                    songRow(entry, position: position)
                }
            }
        }
    }

    private func songRow(_ entry: ArrangementSongEntry, position: Int) -> some View {
        let title = model.arrangement.scenes.first { $0.id == entry.sceneID }?.name ?? ""
        return HStack(spacing: 7) {
            Text(padNumber(position))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(BeatBlocksPalette.secondary)
            Button(title) {
                selectedSceneID = entry.sceneID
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
                .disabled(position + 1 == model.arrangement.song.count)
            Button("從歌曲順序移除", systemImage: "xmark", role: .destructive) { model.removeArrangementSongEntry(entry.id) }
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(6)
        .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 5))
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

    private func sectionTitle(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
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
        guard ArrangementSample(sourceID: source.id, start: sampleStart, end: sampleEnd).fits(in: source.duration)
        else { return nil }
        return sampleStart...sampleEnd
    }

    private func canChop(_ source: SourceMedia) -> Bool {
        validRange(for: source) != nil && assignedPads.count < model.arrangement.pads.count
    }

    private func resetSampleRange() {
        rangeSourceID = source?.id
        sampleStart = 0
        sampleEnd = source?.duration ?? 0
    }

    private func hasNotes(_ scene: ArrangementScene) -> Bool {
        scene.hits.contains { assignedPads.contains($0.pad) }
    }

    private func padNumber(_ index: Int) -> String { String(format: "%02d", index + 1) }

    private func padColor(_ index: Int) -> Color {
        [BeatBlocksPalette.cue, BeatBlocksPalette.accent, .orange, .purple][index / 4 % 4]
    }
}

private struct ArrangementSampleWaveform: View {
    let source: SourceMedia
    let start: Double
    let end: Double
    let onRange: (Double, Double) -> Void
    @GestureState private var selection: ClosedRange<Double>?

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard source.duration.isFinite, source.duration > 0 else { return }
                let first = start.isFinite ? start : 0
                let last = end.isFinite ? end : source.duration
                let displayed = selection ?? (min(first, last)...max(first, last))
                let left = x(for: displayed.lowerBound, width: size.width)
                let right = x(for: displayed.upperBound, width: size.width)
                let selected = CGRect(x: left, y: 0, width: right - left, height: size.height)
                context.fill(Path(selected), with: .color(BeatBlocksPalette.cue.opacity(0.16)))

                var waveform = Path()
                let values = source.waveform
                let columns = min(values.count, max(0, Int(size.width / 2)))
                for column in 0..<columns {
                    let index = column * values.count / columns
                    let sample = values[index].isFinite ? min(1, max(0, Double(values[index]))) : 0
                    let x = (Double(column) + 0.5) / Double(columns) * size.width
                    let center = size.height / 2
                    let amplitude = max(0.5, center * 0.84 * sample)
                    waveform.move(to: CGPoint(x: x, y: center - amplitude))
                    waveform.addLine(to: CGPoint(x: x, y: center + amplitude))
                }
                context.stroke(waveform, with: .color(BeatBlocksPalette.accent), lineWidth: 1)
                context.stroke(Path(selected), with: .color(BeatBlocksPalette.cue.opacity(0.7)), lineWidth: 1)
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
        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 5))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityLabel("取樣波形")
        .accessibilityValue("\(formatTime(start, precise: true)) – \(formatTime(end, precise: true))")
        .help("在波形上拖曳選取取樣範圍，也可以輸入起點與終點")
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

private struct ArrangementSceneName: View {
    let name: String
    let onRename: (String) -> Void
    @FocusState private var editing: Bool
    @State private var draft = ""

    var body: some View {
        TextField("場景名稱", text: Binding(get: { editing ? draft : name }, set: { draft = $0 }))
            .textFieldStyle(.roundedBorder)
            .onChange(of: editing) { _, focused in
                if focused { draft = name } else { commit() }
            }
            .focused($editing)
            .onSubmit { editing = false }
    }

    private func commit() {
        let updated = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !updated.isEmpty, updated != name { onRename(updated) }
    }
}
