import SwiftUI

struct SourceZoomRequest: Identifiable {
    let id = UUID()
    let factor: Double
}

struct SourceWorkspace: View {
    private enum InlineTool: Hashable {
        case beatGrid, stems, continuousFX
    }

    @ObservedObject var model: SessionModel
    let envelope: AudioEnvelope?
    let cursor: () -> Double
    let playingSource: Bool
    let focus: TimelineFocus?
    let zoomRequest: SourceZoomRequest?
    let onSeek: (Double) -> Void
    let onRewind: () -> Void
    let onTogglePlayback: () -> Void
    let onMark: () -> Void
    @Binding var showDJControls: Bool
    let djSettings: SourceAuditionSettings
    let isOriginal: Bool
    let onOriginal: (Bool) -> Void
    let onDJChange: (SourceAuditionSettings) -> Void
    let onOpenMastering: () -> Void
    var tempoTap = 0

    @State private var zoom: Double?
    @State private var viewportFocus: TimelineFocus?
    @State private var wheelFocus: TimelineFocus?
    @State private var focusPending = false
    @State private var measuredViewport: SourceWaveformViewport?
    @State private var sliderAnchor: TimelineFocus?
    @State private var stemDraft: Set<StemPart>?
    @State private var stemsOpen = true
    @State private var continuousFXOpen = true
    @State private var inlineToolToReveal: InlineTool?
    @State private var calibrationStep = BeatGridGuideState.Step.calibrate
    @State private var insertEffectOpen = false
    @State private var firstBeatDraft: (sourceID: UUID, text: String)?
    @State private var firstBeatDragOrigin: Double?
    @GestureState private var draggingFirstBeat = false
    @AppStorage("beatblocks.sourceBeatGridControls") private var showBeatGridControls = true
    @AppStorage(BeatGridGuideState.enabledPreference) private var tutorialEnabled = !BuildEdition.isMacAppStore
    @AppStorage(BeatGridGuideState.completedPreference) private var tutorialCompleted = false
    @AppStorage(BeatGridGuideState.resetPreference) private var tutorialReset = 0
    @AppStorage("beatblocks.sourcePlaybackFollow") private var playbackFollow: PlaybackFollowMode = .off
    @AppStorage("beatblocks.sourceQuantizationInterval") private var sourceQuantizationInterval: SourceQuantizationInterval = .eightBeats
    @AppStorage("beatblocks.sourceQuantizationLineWidth") private var sourceQuantizationLineWidth: SourceQuantizationLineWidth = .thin

    private let background = BeatBlocksPalette.well
    private let panel = BeatBlocksPalette.panel
    private let waveFill = BeatBlocksPalette.waveform
    private let jade = BeatBlocksPalette.cue
    private let tileWidth: Double = 768
    private let rulerHeight: Double = 34
    private var tutorialStep: BeatGridGuideState.Step? {
        guard showBeatGridControls, tutorialEnabled, !tutorialCompleted, model.busy == nil else { return nil }
        return calibrationStep
    }

    private var calibrationTutorial: Binding<BeatGridGuideState.Step?> {
        Binding {
            tutorialStep
        } set: { step in
            if let step { calibrationStep = step }
            else { tutorialCompleted = true }
        }
    }

    var body: some View {
        Group {
            if let source = model.selectedSource, source.duration.isFinite, source.duration > 0 {
                GeometryReader { geometry in
                    let fit = max(1, geometry.size.width - 92) / source.duration
                    let limits = fit...max(TimelineZoom.maximumPointsPerSecond, fit)
                    let scale = min(limits.upperBound, max(fit, zoom ?? fit))
                    VStack(spacing: 0) {
                        header(for: source, scale: scale, limits: limits)
                            .frame(height: 43)
                        Divider()
                        toolRail(for: source, scale: scale)
                        if tutorialStep != nil {
                            Rectangle().fill(panel)
                                .frame(height: 44)
                                .anchorPreference(key: FirstUseCalibrationAnchors.self, value: .bounds) {
                                    [.card: $0]
                                }
                        }
                        Divider()
                        GeometryReader { plot in
                            waveform(for: source, in: plot.size, scale: scale, limits: limits)
                        }
                        transportBar { zoomControls(for: source, scale: scale, limits: limits) }
                    }
                    .overlayPreferenceValue(FirstUseCalibrationAnchors.self) { anchors in
                        if let tutorialStep, let control = anchors[.control], let card = anchors[.card] {
                            GeometryReader { geometry in
                                let row = geometry[card]
                                let controlX = geometry[control].midX
                                if controlX >= row.minX, controlX <= row.maxX {
                                    let width = min(360, max(1, row.width - 20))
                                    let center = min(row.maxX - width / 2 - 10, max(row.minX + width / 2 + 10, controlX))
                                    let arrowX = min(center + width / 2 - 9, max(center - width / 2 + 9, controlX))
                                    BeatGridGuideHint(step: tutorialStep) { tutorialCompleted = true }
                                        .frame(width: width)
                                        .position(x: center, y: row.midY + 3)
                                    Image(systemName: "arrowtriangle.up.fill")
                                        .font(.system(size: 7, weight: .semibold))
                                        .foregroundStyle(jade)
                                        .position(x: arrowX, y: row.minY + 5)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                    .onChange(of: zoomRequest?.id) { _, _ in
                        if let zoomRequest {
                            resizeWaveform(to: scale * zoomRequest.factor, source: source, limits: limits)
                        }
                    }
                    .background {
                        if playbackFollow != .off {
                            TimelineView(.animation(minimumInterval: 0.05, paused: !playingSource)) { _ in
                                Color.clear.onChange(of: cursor()) { _, position in
                                    followPlayback(position, source: source, scale: scale)
                                }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ContentUnavailableView("尚未選取原曲", systemImage: "waveform",
                                           description: Text("從左側音檔列表選一首歌。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    transportBar { EmptyView() }
                }
            }
        }
        .background(background)
        .onAppear { reveal(focus) }
        .onChange(of: focus?.id) { _, _ in reveal(focus) }
        .onChange(of: model.sourceID) { _, _ in
            zoom = nil
            measuredViewport = nil
            sliderAnchor = nil
            stemDraft = nil
            insertEffectOpen = false
            firstBeatDraft = nil
            firstBeatDragOrigin = nil
            calibrationStep = .calibrate
            reveal(TimelineFocus(time: 0))
        }
        .onChange(of: model.selectedSource?.wholeSongStemParts) { _, _ in stemDraft = nil }
        .onChange(of: tutorialReset) { _, _ in calibrationStep = .calibrate }
        .onChange(of: showBeatGridControls) { _, visible in
            if !visible {
                firstBeatDraft = nil
                calibrationStep = .calibrate
            }
        }
    }

    private func header(for source: SourceMedia, scale: Double, limits: ClosedRange<Double>) -> some View {
        return HStack(spacing: 10) {
            Image(systemName: "waveform")
                .foregroundStyle(jade)
                .accessibilityHidden(true)
            Text(source.label)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
                .help(source.label)
            Spacer(minLength: 0)
            if let bpm = source.bpm {
                Text("\(bpm.formatted(.number.precision(.fractionLength(0...2)))) BPM")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            SourceQuantizationMenu(interval: $sourceQuantizationInterval, lineWidth: $sourceQuantizationLineWidth)
            Button("整首", systemImage: "arrow.left.and.right") {
                zoom = nil
                reveal(TimelineFocus(time: 0, scale: limits.lowerBound))
            }
            .controlSize(.small)
            .help("縮放至完整原曲")
            .disabled(scale <= limits.lowerBound)
            TimelineView(.animation(minimumInterval: 0.05, paused: !playingSource)) { _ in
                let label = sourceTimeLabel(bounded(cursor(), to: source.duration), scale: scale)
                Text("\(label) / \(formatTime(source.duration))")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(jade)
                    .accessibilityLabel("原曲播放頭 \(label)")
            }
        }
        .padding(.horizontal, 12)
        .background(panel)
    }

    private func toolRail(for source: SourceMedia, scale: Double) -> some View {
        let progress = model.stemProgress.flatMap { $0.sourceID == source.id ? $0 : nil }
        let showsStems = BuildEdition.isPro && stemsOpen
        let showsContinuousFX = continuousFXOpen
        let toolRowHeight: CGFloat = showBeatGridControls || showsContinuousFX ? 77 : 64
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                sourceActions(for: source, progress: progress)
                    .padding(.horizontal, 10)
                    .fixedSize(horizontal: true, vertical: false)
                if showDJControls {
                    toolRailDivider
                    ScrollView(.horizontal) {
                        sourceDJStrip(for: source)
                    }
                    .defaultScrollAnchor(.leading)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(height: showDJControls ? 77 : 42)
            if showBeatGridControls || showsStems || showsContinuousFX {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            if showBeatGridControls {
                                BeatGridControls(model: model, source: source, sourceCursor: cursor, layout: .strip,
                                                 firstBeatDraft: firstBeatInput(for: source),
                                                 calibrationScale: scale,
                                                 tempoTap: tempoTap, tutorial: calibrationTutorial)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(source.id)
                                    .id(InlineTool.beatGrid)
                            }
                            if showsStems {
                                if showBeatGridControls { toolRailDivider }
                                stemStrip(for: source, progress: progress)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(InlineTool.stems)
                            }
                            if showsContinuousFX {
                                if showBeatGridControls || showsStems { toolRailDivider }
                                continuousFXStrip
                                    .id(InlineTool.continuousFX)
                            }
                        }
                        .frame(height: toolRowHeight)
                    }
                    .defaultScrollAnchor(.leading)
                    .task(id: inlineToolToReveal) {
                        guard let inlineToolToReveal else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(inlineToolToReveal, anchor: .leading)
                    }
                    .task(id: tutorialStep != nil) {
                        guard tutorialStep != nil else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(InlineTool.beatGrid, anchor: .leading)
                    }
                }
                .frame(height: toolRowHeight)
            }
        }
        .font(.system(size: 10, weight: .medium))
        .lineLimit(1)
        .background(panel)
    }

    private var toolRailDivider: some View {
        Rectangle().fill(BeatBlocksPalette.line).frame(width: 1, height: 45)
            .accessibilityHidden(true)
    }

    private var continuousFXStrip: some View {
        ClipContinuousFXControls(settings: djSettings.continuousFX, layout: .strip) {
            var next = djSettings
            next.continuousFX = $0
            onDJChange(next)
        }
        .padding(.horizontal, 10)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(model.busy != nil)
    }

    private func toggleInline(_ tool: InlineTool, open: Binding<Bool>) {
        open.wrappedValue.toggle()
        if open.wrappedValue {
            inlineToolToReveal = tool
        } else if inlineToolToReveal == tool {
            inlineToolToReveal = nil
        }
    }

    private func sourceDJStrip(for source: SourceMedia) -> some View {
        var controls = djSettings
        controls.continuousFX = SourceAuditionSettings().continuousFX
        controls.insertEffect = nil
        controls.mastering = MasteringSettings()
        return SourceDJPanel(source: source, settings: controls, isOriginal: isOriginal, onOriginal: onOriginal) {
            var next = $0
            next.continuousFX = djSettings.continuousFX
            next.insertEffect = djSettings.insertEffect
            next.mastering = djSettings.mastering
            onDJChange(next)
        }
        .fixedSize(horizontal: true, vertical: false)
        .id(source.id)
        .disabled(model.busy != nil)
    }

    private func sourceActions(for source: SourceMedia, progress: StemPreparationProgress?) -> some View {
        HStack(spacing: 5) {
            Button("拍格校正", systemImage: "metronome") {
                toggleInline(.beatGrid, open: $showBeatGridControls)
            }
            .buttonStyle(EditorButton(primary: showBeatGridControls))
            .accessibilityAddTraits(showBeatGridControls ? .isSelected : [])
            .help("在波形上方顯示或隱藏拍格校正")
            if BuildEdition.isPro {
                Button { toggleInline(.stems, open: $stemsOpen) } label: {
                    if progress != nil {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(verbatim: "Stem")
                        }
                    } else {
                        Label("Stem", systemImage: "waveform")
                    }
                }
                .buttonStyle(EditorButton(primary: stemsOpen || source.wholeSongStemParts != nil))
                .accessibilityLabel("整首 Stem")
                .accessibilityValue(progress.map { AppText.label($0.stageText) }
                    ?? AppText.label(source.wholeSongStemParts == nil ? "原音" : "已套用整首"))
                .accessibilityAddTraits(stemsOpen ? .isSelected : [])
            }
            Button("持續效果", systemImage: "waveform.path.ecg") {
                toggleInline(.continuousFX, open: $continuousFXOpen)
            }
            .buttonStyle(EditorButton(primary: continuousFXOpen || djSettings.continuousFX.enabled))
            .accessibilityAddTraits(continuousFXOpen ? .isSelected : [])
            if BuildEdition.isPro {
                Button { insertEffectOpen.toggle() } label: {
                    Label { Text(verbatim: "FX / VST") } icon: { Image(systemName: "puzzlepiece.extension") }
                }
                .buttonStyle(EditorButton(primary: insertEffectOpen || djSettings.insertEffect?.bypassed == false))
                .accessibilityLabel("單曲外掛")
                .popover(isPresented: $insertEffectOpen, arrowEdge: .bottom) {
                    InsertEffectPanel(title: "單曲外掛", selected: Binding(get: { djSettings.insertEffect }, set: {
                        var next = djSettings
                        next.insertEffect = $0
                        onDJChange(next)
                    }), disabled: model.busy != nil)
                }
                Button("單曲調音", systemImage: "dial.medium", action: onOpenMastering)
                    .buttonStyle(EditorButton(primary: djSettings.mastering.isActive))
                    .disabled(model.busy != nil)
            }
            Button("DJ", systemImage: "slider.horizontal.3") { showDJControls.toggle() }
                .buttonStyle(EditorButton(primary: showDJControls))
                .accessibilityLabel("單曲 DJ 控制")
                .accessibilityAddTraits(showDJControls ? .isSelected : [])
                .help("切換單曲波形的 DJ 控制")
        }
    }

    private func stemStrip(for source: SourceMedia, progress: StemPreparationProgress?) -> some View {
        let selection = stemDraft ?? source.wholeSongStemParts
        let parts = selection ?? []
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                ForEach([StemPart.vocals, .drums, .bass, .melody], id: \.self) { part in
                    stemButton(part, selected: parts.contains(part)) {
                        var next = parts
                        if !next.insert(part).inserted { next.remove(part) }
                        stemDraft = next
                    }
                }
            }
            HStack(spacing: 6) {
                Button("套用整首") {
                    guard let selection else { return }
                    if selection.count == StemPart.allCases.count { stemDraft = nil }
                    model.setSourceStemParts(selection, for: source.id)
                }
                .buttonStyle(EditorButton(primary: true))
                .disabled(selection == nil)
                Button("還原原音") {
                    stemDraft = nil
                    model.restoreSourceStems(for: source.id)
                }
                .buttonStyle(EditorButton())
                .disabled(source.wholeSongStemParts == nil && stemDraft == nil)
                if let progress {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(AppText.label(progress.stageText)).lineLimit(1)
                            if let fraction = progress.fraction {
                                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                            }
                        }
                        ProgressView(value: progress.fraction)
                    }
                    .frame(width: 125, alignment: .leading)
                    .controlSize(.mini)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if stemDraft == nil {
                    Text(AppText.label(source.wholeSongStemParts == nil ? "原音" : "已套用整首"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .disabled(model.busy != nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("整首 Stem")
    }

    private func stemButton(_ part: StemPart, selected: Bool, action: @escaping () -> Void) -> some View {
        let title: String
        let symbol: String
        switch part {
        case .vocals: (title, symbol) = ("人聲", "mic")
        case .drums: (title, symbol) = ("鼓聲", "metronome")
        case .bass: (title, symbol) = ("Bass", "waveform")
        case .melody: (title, symbol) = ("旋律", "music.note")
        }
        let label = AppText.label(title)
        return Button(action: action) {
            Label(label, systemImage: symbol)
                .fixedSize()
        }
        .buttonStyle(EditorButton(primary: selected))
        .accessibilityLabel(AppText.format("保留%@聲部", label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func transportBar<Zoom: View>(@ViewBuilder zoom: () -> Zoom) -> some View {
        let transportDisabled = model.selectedSource == nil || model.busy != nil
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Group {
                    Button("回到原曲開頭", systemImage: "backward.end.fill", action: onRewind)
                        .labelStyle(.iconOnly)
                        .buttonStyle(EditorButton())
                    Button(AppText.label(playingSource ? "暫停原曲" : "播放原曲"),
                           systemImage: playingSource ? "pause.fill" : "play.fill", action: onTogglePlayback)
                        .buttonStyle(EditorButton(primary: true))
                    PlaybackLoopButton(model: model)
                    TimelineView(.animation(minimumInterval: 0.05, paused: !playingSource)) { _ in
                        Text(formatTime(cursor(), precise: true))
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    }
                }
                .disabled(transportDisabled)
                Spacer(minLength: 3).layoutPriority(-1)
                zoom()
                Button("加歌曲標記", systemImage: "bookmark", action: onMark)
                    .buttonStyle(EditorButton())
                    .disabled(transportDisabled)
            }
            .padding(.horizontal, 12)
            .frame(height: 55)
            .background(panel)
        }
    }

    private func zoomControls(for source: SourceMedia, scale: Double, limits: ClosedRange<Double>) -> some View {
        HStack(spacing: 3) {
            Button("縮小原曲波形", systemImage: "minus.magnifyingglass") {
                resizeWaveform(to: scale / TimelineZoom.buttonFactor, source: source, limits: limits)
            }
            .disabled(scale <= limits.lowerBound)
            if limits.upperBound > limits.lowerBound {
                Slider(value: Binding(get: { TimelineZoom.sliderFraction(for: scale, in: limits) }, set: {
                    let next = TimelineZoom.scale(forSliderFraction: $0, in: limits)
                    resizeWaveform(to: next, source: source, limits: limits)
                }), in: 0...1, onEditingChanged: { editing in
                    sliderAnchor = editing ? zoomAnchor(for: source) : nil
                }) {
                    Text("原曲波形縮放")
                }
                .labelsHidden()
                .frame(minWidth: 152, idealWidth: 245, maxWidth: 340)
                .accessibilityLabel("原曲波形縮放")
                .accessibilityValue(Text(verbatim: String(format: "%.2g pt/s", scale)))
                .help("點波形移動播放頭。用滑鼠滾輪或觸控板捏合縮放。")
            }
            Button("放大原曲波形", systemImage: "plus.magnifyingglass") {
                resizeWaveform(to: scale * TimelineZoom.buttonFactor, source: source, limits: limits)
            }
            .disabled(scale >= limits.upperBound)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 11, weight: .medium))
        .help("縮放原曲波形")
    }

    private func reveal(_ focus: TimelineFocus?) {
        viewportFocus = focus
        wheelFocus = nil
        focusPending = focus != nil
    }

    private func zoomAnchor(for source: SourceMedia) -> TimelineFocus {
        let playhead = bounded(cursor(), to: source.duration)
        guard let observed = measuredViewport, observed.source == source.id else { return TimelineFocus(time: playhead) }
        return TimelineVisibleRange(start: observed.documentStart / observed.scale,
                                    duration: observed.width / observed.scale, pointsPerSecond: observed.scale)
            .zoomFocus(near: playhead)
    }

    private func resizeWaveform(to proposedScale: Double, source: SourceMedia, limits: ClosedRange<Double>) {
        let anchor = sliderAnchor ?? zoomAnchor(for: source)
        let targetScale = min(limits.upperBound, max(limits.lowerBound, proposedScale))
        zoom = targetScale
        reveal(TimelineFocus(time: anchor.time, scale: targetScale, viewportFraction: anchor.viewportFraction))
    }

    private func followPlayback(_ position: Double, source: SourceMedia, scale: Double) {
        guard playingSource, !focusPending, wheelFocus == nil,
              let viewport = measuredViewport, viewport.source == source.id,
              viewport.scale == scale else { return }
        let visible = TimelineVisibleRange(start: viewport.documentStart / scale, duration: viewport.width / scale,
                                           pointsPerSecond: scale)
        if let focus = playbackFollow.focus(at: position, viewport: visible, documentDuration: source.duration + 92 / scale) {
            reveal(focus)
        }
    }

    private func waveform(for source: SourceMedia, in viewport: CGSize, scale: Double,
                          limits: ClosedRange<Double>) -> some View {
        let sourceWidth = source.duration * scale
        let width = max(viewport.width, sourceWidth + 92)
        let height = max(0, viewport.height - 14)
        let visible = measuredViewport.flatMap { $0.source == source.id ? $0 : nil }
        let tiles = SourceWaveformViewport.displayedTiles(documentWidth: width, viewportWidth: viewport.width,
            tileWidth: tileWidth, scale: scale, measured: visible,
            focus: wheelFocus?.scale == scale ? wheelFocus : (focusPending ? viewportFocus : nil))
        let firstBeat = showBeatGridControls
            ? SourceFirstBeatCalibration.time(from: firstBeatInput(for: source).wrappedValue, in: source) ?? source.firstBeat
            : source.firstBeat
        let markers = (source.sourceMarkers ?? []).filter { marker in
            marker.time.isFinite && (0...source.duration).contains(marker.time)
                && tiles.contains(Int((marker.time * scale / tileWidth).rounded(.down)))
        }

        return ScrollView(.horizontal) {
            background
                .frame(width: width, height: height)
                .overlay(alignment: .topLeading) {
                    panel.frame(height: rulerHeight)
                }
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(tiles, id: \.self) { index in
                            let offset = Double(index) * tileWidth
                            let tile = min(tileWidth, width - offset)
                            waveformTile(for: source, firstBeat: firstBeat, offset: offset, width: tile, height: height,
                                         scale: scale, sourceWidth: sourceWidth)
                                .offset(x: offset)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                guard model.sourceID == source.id else { return }
                onSeek(bounded(event.location.x / scale, to: source.duration))
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("原曲波形")
            .accessibilityValue(sourceTimeLabel(bounded(cursor(), to: source.duration), scale: scale))
            .accessibilityAdjustableAction { direction in
                let playhead = bounded(cursor(), to: source.duration)
                switch direction {
                case .decrement: onSeek(bounded(playhead - 1, to: source.duration))
                case .increment: onSeek(bounded(playhead + 1, to: source.duration))
                @unknown default: break
                }
            }
            .overlay(alignment: .topLeading) {
                TimelineMarkers(markers: markers, scale: scale, isSource: true,
                                onSelect: { onSeek($0.time) },
                                onRemove: { model.removeSourceMarker($0, from: source.id) })
            }
            .overlay(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playingSource)) { _ in
                    let playhead = bounded(cursor(), to: source.duration)
                    Rectangle().fill(jade)
                        .frame(width: 1.5, height: height)
                        .overlay(alignment: .top) {
                            if tutorialStep == .calibrate {
                                Image(systemName: "arrowtriangle.down.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(jade)
                                    .fixedSize()
                            } else {
                                Rectangle().fill(jade).frame(width: 7, height: 5)
                            }
                        }
                        .offset(x: playhead * scale)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .topLeading) {
                if showBeatGridControls, firstBeat.isFinite {
                    calibrationLine(for: source, at: firstBeat, scale: scale, height: height)
                }
            }
            .coordinateSpace(name: "source-waveform")
            .timelineWheelZoom(
                scale: Binding(get: { scale }, set: { zoom = $0 }),
                limits: limits,
                focus: viewportFocus,
                documentWidth: { max(viewport.width, source.duration * $0 + 92) },
                onZoom: {
                    wheelFocus = $0
                    focusPending = false
                },
                onViewportChange: { range in
                    guard model.sourceID == source.id else { return }
                    let reportedScale = range.pointsPerSecond
                    guard reportedScale.isFinite, reportedScale > 0 else { return }
                    let report = SourceWaveformViewport(source: source.id, documentStart: range.start * reportedScale,
                                                        width: range.duration * reportedScale, scale: reportedScale)
                    measuredViewport = report
                    if let wheelFocus, wheelFocus.scale == reportedScale {
                        let expected = wheelFocus.offset(at: reportedScale, viewportWidth: report.width, documentWidth: width)
                        if abs(report.documentStart - expected) <= 2 { self.wheelFocus = nil }
                    }
                    if reportedScale == scale, focusPending, let focus = viewportFocus {
                        let expected = focus.offset(at: scale, viewportWidth: report.width, documentWidth: width)
                        if abs(report.documentStart - expected) <= 2 { focusPending = false }
                    }
                }
            )
        }
        .defaultScrollAnchor(.leading)
        .help("點波形移動播放頭。用滑鼠滾輪或觸控板捏合縮放。")
    }

    private func waveformTile(for source: SourceMedia, firstBeat: Double, offset: Double, width: Double, height: Double,
                              scale: Double, sourceWidth: Double) -> some View {
        let activeWidth = max(0, min(width, sourceWidth - offset))
        return VStack(spacing: 0) {
            ruler(offset: offset, width: width, scale: scale, duration: source.duration)
                .frame(height: rulerHeight)
            ZStack(alignment: .leading) {
                background
                if activeWidth > 0 {
                    waveFill.frame(width: activeWidth)
                    if let envelope {
                        StereoWaveform(envelope: envelope, sourceStart: offset / sourceWidth,
                                       sourceEnd: (offset + activeWidth) / sourceWidth, color: jade)
                            .frame(width: activeWidth)
                    }
                    if let bpm = source.bpm {
                        SourceQuantizationGrid(bpm: bpm, firstBeat: firstBeat, sourceStart: offset / scale,
                                               sourceEnd: (offset + activeWidth) / scale, scale: scale,
                                               interval: sourceQuantizationInterval, lineWidth: sourceQuantizationLineWidth)
                            .frame(width: activeWidth)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if activeWidth < width {
                        Rectangle().fill(BeatBlocksPalette.grid.opacity(0.24)).frame(width: 1).offset(x: activeWidth)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: width, height: height)
    }

    private func firstBeatInput(for source: SourceMedia) -> Binding<String> {
        Binding(get: {
            if let firstBeatDraft, firstBeatDraft.sourceID == source.id { return firstBeatDraft.text }
            return SourceFirstBeatCalibration.display(source.firstBeat)
        }, set: {
            firstBeatDraft = (source.id, $0)
        })
    }

    private func calibrationLine(for source: SourceMedia, at time: Double, scale: Double, height: Double) -> some View {
        let accent = BeatBlocksPalette.accent
        let x = time * scale
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(accent.opacity(0.9))
                .frame(width: 1.5, height: max(0, height - rulerHeight))
                .offset(x: x - 0.75, y: rulerHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(BeatBlocksPalette.onAccent)
                .frame(width: 22, height: 17)
                .background(accent, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("source-waveform"))
                    .updating($draggingFirstBeat) { _, active, _ in active = true }
                    .onChanged { value in
                        let origin = firstBeatDragOrigin ?? time
                        firstBeatDragOrigin = origin
                        setFirstBeatDraft(origin + value.translation.width / scale, for: source, scale: scale)
                    }
                    .onEnded { _ in firstBeatDragOrigin = nil })
                .onChange(of: draggingFirstBeat) { _, dragging in
                    if !dragging { firstBeatDragOrigin = nil }
                }
                .offset(x: x - 11, y: rulerHeight - 17)
                .help("左右拖曳校準線，再按套用拍格")
                .accessibilityLabel("第一拍校準線")
                .accessibilityValue(sourceTimeLabel(time, scale: scale))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .decrement: setFirstBeatDraft(time - 0.010, for: source, scale: scale)
                    case .increment: setFirstBeatDraft(time + 0.010, for: source, scale: scale)
                    @unknown default: break
                    }
                }
                .disabled(model.busy != nil)
        }
    }

    private func setFirstBeatDraft(_ time: Double, for source: SourceMedia, scale: Double) {
        guard model.sourceID == source.id, model.busy == nil else { return }
        firstBeatInput(for: source).wrappedValue = SourceFirstBeatCalibration.draft(time, in: source, scale: scale)
    }

    private func ruler(offset: Double, width: Double, scale: Double, duration: Double) -> some View {
        let ticks = TimelineTickScale(pointsPerSecond: scale)
        let labelSpace = 92.0
        return Canvas { context, size in
            for (interval, major) in [(ticks.minorInterval, false), (ticks.majorInterval, true)] {
                let first = max(0, Int(ceil(offset / scale / interval - 0.000_001)))
                let last = Int(floor(min(duration, (offset + width) / scale) / interval + 0.000_001))
                guard first <= last else { continue }
                var path = Path()
                for tick in first...last {
                    let time = Double(tick) * interval
                    let x = time * scale - offset
                    guard x < width || abs(time - duration) < 0.000_000_001 else { continue }
                    path.move(to: CGPoint(x: x, y: major ? 23 : 28))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    if major {
                        let label = Text(verbatim: ticks.label(at: time))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        context.draw(label, at: CGPoint(x: x + 5, y: 11), anchor: .leading)
                    }
                }
                context.stroke(path, with: .color(BeatBlocksPalette.grid.opacity(major ? 0.35 : 0.18)), lineWidth: 1)
            }
        }
        .frame(width: width + labelSpace)
        .frame(width: width, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func bounded(_ time: Double, to duration: Double) -> Double {
        time.isFinite ? max(0, min(time, duration)) : 0
    }

    private func sourceTimeLabel(_ time: Double, scale: Double) -> String {
        let ticks = TimelineTickScale(pointsPerSecond: scale)
        return ticks.majorInterval < 0.001 ? ticks.label(at: time, minimumFractionDigits: 6) : formatTime(time, precise: true)
    }
}

private struct SourceWaveformViewport {
    let source: UUID
    let documentStart: Double
    let width: Double
    let scale: Double

    static func displayedTiles(documentWidth: Double, viewportWidth: Double, tileWidth: Double, scale: Double,
                               measured: Self?, focus: TimelineFocus?) -> [Int] {
        let width = max(1, min(documentWidth, measured?.width ?? viewportWidth))
        let maxStart = documentWidth - width
        var starts = [measured?.documentStart ?? 0]
        if let focus {
            starts.append(focus.offset(at: scale, viewportWidth: width, documentWidth: documentWidth))
        } else if let measured, measured.scale != scale {
            // Until the native scroll anchor catches up, keep its likely destination and current pixels warm.
            let centerTime = (measured.documentStart + width / 2) / measured.scale
            starts.append(centerTime * scale - width / 2)
        }
        let last = Int(ceil(documentWidth / tileWidth)) - 1
        var indexes: Set<Int> = []
        for start in starts {
            let clamped = min(maxStart, max(0, start))
            let first = max(0, Int(clamped / tileWidth) - 1)
            let end = min(last, Int((clamped + width) / tileWidth) + 1)
            if first <= end { indexes.formUnion(first...end) }
        }
        return indexes.sorted()
    }
}
