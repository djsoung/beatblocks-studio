import AppKit
import SwiftUI
import UniformTypeIdentifiers

private let canvasColor = BeatBlocksPalette.canvas
private let panelColor = BeatBlocksPalette.panel
private let trackColor = BeatBlocksPalette.control
private let accent = BeatBlocksPalette.accent
private let textStrong = BeatBlocksPalette.ink
private let textSoft = BeatBlocksPalette.secondary
private let edge = BeatBlocksPalette.line
private let productName = "BeatBlocks Studio"

@main
struct BeatBlocksApp: App {
    @StateObject private var model = SessionModel()
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    @AppStorage("beatblocks.appearance") private var appearance: AppAppearance = .dark
    @AppStorage("beatblocks.hiddenInspectorSections") private var hiddenInspectorSections = ""

    var body: some Scene {
        Window(productName, id: "editor") {
            Editor(model: model)
                .releaseUpdates()
                .preferredColorScheme(appearance.colorScheme)
                .environment(\.locale, language.locale)
                .tint(accent)
                .frame(minWidth: 1070, minHeight: 650)
                .onOpenURL { url in model.openFromFinder(url) }
        }
        .defaultSize(width: 1340, height: 810)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(AppText.label("檢查更新…")) {
                    NotificationCenter.default.post(name: .beatBlocksCheckForUpdates, object: nil)
                }
            }
            CommandGroup(after: .windowList) {
                Menu(AppText.label("右側內容")) {
                    ForEach(InspectorSection.allCases, id: \.self) { section in
                        Toggle(AppText.label(section.title), isOn: inspectorVisibility(section))
                    }
                }
            }
            CommandGroup(replacing: .help) {
                Link(AppText.label("使用說明"),
                     destination: Bundle.main.url(forResource: "使用說明", withExtension: "html")
                     ?? URL(string: "https://djsoung.github.io/beatblocks-studio/")!)
            }
            CommandGroup(replacing: .newItem) {
                Button(AppText.label("新增 Session"), action: model.newSession)
                    .keyboardShortcut("n")
                Button(AppText.label("開啟 Session"), action: model.open)
                    .keyboardShortcut("o")
                RecentSessionsMenu(model: model)
                Button(AppText.label("匯入音檔"), action: model.chooseSource)
                    .keyboardShortcut("i")
            }
            CommandGroup(replacing: .saveItem) {
                Button(AppText.label("儲存 Session")) { model.save() }
                    .keyboardShortcut("s")
                Button(AppText.label("另存 Session…")) { model.save(saveAs: true) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button(AppText.label("輸出混音"), action: model.export)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.session.duration <= 0)
            }
            CommandMenu(AppText.label("時間軸")) {
                Button(AppText.label("復原（⌘Z）"), action: model.undo).disabled(!model.canUndo)
                Button(AppText.label("重做（⌘⇧Z）"), action: model.redo).disabled(!model.canRedo)
                Divider()
                Button(AppText.label("全選方塊（⌘A）")) { selectAllTimelineClips(model) }
                    .disabled(model.busy != nil || model.session.tracks.allSatisfy { $0.clips.isEmpty })
                Button(AppText.label("剪下方塊（⌘X）"), action: model.cutClip).disabled(model.selectedClip == nil)
                Button(AppText.label("複製方塊（⌘C）"), action: model.copyClip).disabled(model.selectedClip == nil)
                Button(AppText.label("貼上方塊（⌘V）"), action: model.pasteClip).disabled(!model.canPaste)
                Button(AppText.label("刪除方塊（Delete）"), action: model.removeClip).disabled(model.selectedClip == nil)
                Divider()
                Button(AppText.label("群組選取方塊"), action: model.groupSelectedClips)
                    .keyboardShortcut("g")
                    .disabled(!model.canGroupSelectedClips)
                Button(AppText.label("解除群組"), action: model.ungroupSelectedClips)
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(!model.canUngroupSelectedClips)
                Divider()
                Button(AppText.label("在播放頭加標記（M）"), action: model.addMarker)
                Button(AppText.label("加時間軸標記（⇧M）"), action: model.addSessionMarker)
                Button(AppText.label("切換自動吸附（S）"), action: model.toggleSnap)
                Button(AppText.label("在播放頭切開"), action: model.splitAtPlayhead).disabled(model.selectedClip == nil)
            }
        }
        Settings { AppSettingsView(model: model) }
    }

    private func inspectorVisibility(_ section: InspectorSection) -> Binding<Bool> {
        Binding {
            !hiddenInspectorSections.split(separator: ",").contains { $0 == section.rawValue }
        } set: { visible in
            var hidden = Set(hiddenInspectorSections.split(separator: ",").map(String.init))
            if visible { hidden.remove(section.rawValue) }
            else { hidden.insert(section.rawValue) }
            hiddenInspectorSections = hidden.sorted().joined(separator: ",")
        }
    }
}

private struct Editor: View {
    @ObservedObject var model: SessionModel
    @State private var scale = 17.0
    @AppStorage("beatblocks.trackHeight") private var trackHeight = 112.0
    @AppStorage("beatblocks.showDJTrackControls") private var showDJTrackControls = false
    @AppStorage("beatblocks.djTrackPanelWidth") private var djTrackPanelWidth = 216.0
    @AppStorage("beatblocks.showClipGainLine") private var showClipGainLine = false
    @AppStorage("beatblocks.showClipPanLine") private var showClipPanLine = false
    @State private var beats = 8
    @State private var selectedEightCounts: Set<Int> = []
    @State private var selectedHalfEightCount = false
    @State private var mode: WorkspaceMode = .multitrack
    @State private var tool: TimelineTool = .pointer
    @State private var sourceCursor = 0.0
    @State private var sourceFocus: TimelineFocus?
    @State private var sourceZoomRequest: SourceZoomRequest?
    @AppStorage("beatblocks.shortcutProfile") private var shortcutProfile: ShortcutProfile = .beatBlocks
    @AppStorage("beatblocks.sourceDJControls") private var sourceDJControlsVisible = false
    @State private var sourceOriginal = false
    @State private var sourceDJSettings: [UUID: SourceAuditionSettings] = [:]
    @State private var sourceAuditioning = false
    @State private var masterOpen = false
    @State private var editingTrackEffectID: UUID?
    @State private var pendingTrackRemoval: UUID?
    @State private var pendingTrackRename: UUID?
    @State private var newTrackName = ""
    @AppStorage("beatblocks.sameSongTimingAlert") private var timingAlertsEnabled = true
    @State private var seenTimingWarnings: Set<UUID> = []
    @State private var timingNotice: TimingNotice?
    @State private var visibleRange = TimelineVisibleRange(start: 0, duration: 0)
    @State private var groupOverlapMS = 250.0
    @State private var groupFadeInMS = 0.0
    @State private var groupFadeOutMS = 0.0
    @State private var groupRatePercent = 100.0
    @State private var groupPitchLock = true
    @State private var tempoReferenceClip: UUID?
    @State private var clipGridOpen = false
    @State private var pairFadeOpen = false
    @State private var laneFrames: [UUID: CGRect] = [:]
    @State private var timelineViewport = CGRect.zero
    @State private var dragPreview: DragPreview?
    @State private var marquee: MarqueeSelection?
    @State private var edgePreview: ClipEdgePreview?
    @State private var gainPreview: ClipGainPreview?
    @State private var joinPreview: CrossfadeWindow?
    @State private var timelineFocus: TimelineFocus?
    @State private var timelineSliderAnchor: TimelineFocus?
    @State private var externalAudioHover = false
    @State private var waveforms: [UUID: AudioEnvelope] = [:]
    @GestureState private var blockDragActive = false
    @GestureState private var edgeDragActive = false
    @GestureState private var gainDragActive = false
    @GestureState private var joinDragActive = false
    @GestureState private var marqueeActive = false
    @GestureState private var djTrackPanelDrag = 0.0
    private let trackHeightLimits = 80.0...240.0
    private var djTrackSizeFraction: Double { min(1, max(0, (trackHeight - trackHeightLimits.lowerBound) / 32)) }
    private var laneHeight: Double { trackHeight + (showDJTrackControls ? 58 + 24 * djTrackSizeFraction : 0) }
    private var trackHeaderWidth: Double {
        showDJTrackControls ? boundedDJPanelWidth(boundedDJPanelWidth(djTrackPanelWidth) + djTrackPanelDrag) : 146
    }
    private var djTrackButtonHeight: Double { 24 + 7 * djTrackSizeFraction }
    private let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    private var stretchEdges: Bool { tool == .stretch }
    private var snapTolerance: Double { min(0.45, 14 / scale) }
    private var trimSnapTolerance: Double { min(0.08, 8 / scale) }

    private var editorLayout: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                WorkspaceSidebar(model: model, dragSong: { source in
                    dragBlock(id: source.id, title: source.label, kind: .song)
                }, dragSegment: { segment in
                    dragBlock(id: segment.id, title: segment.title, kind: .segment)
                }, seedTimeline: mode != .arrangement)
                .frame(width: 256)
                Divider()
                if mode == .multitrack {
                    workstation
                    Divider()
                    inspector.frame(width: 245)
                } else if mode == .arrangement {
                    ArrangementWorkspace(model: model) { mode = .multitrack }
                } else {
                    sourceWorkstation
                }
            }
            Divider()
            statusBar
        }
    }

    var body: some View {
        let decorated = editorLayout.overlay(alignment: .topLeading) {
            if let marquee {
                Rectangle()
                    .fill(accent.opacity(0.12))
                    .overlay { Rectangle().strokeBorder(accent.opacity(0.9), lineWidth: 1) }
                    .frame(width: marquee.frame.width, height: marquee.frame.height)
                    .position(x: marquee.frame.midX, y: marquee.frame.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if let preview = dragPreview, preview.destination == nil {
                Text(preview.title)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(BeatBlocksPalette.onAccent)
                    .background(sectionColor(preview.title), in: RoundedRectangle(cornerRadius: 5))
                    .position(x: preview.point.x, y: preview.point.y - 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if let preview = dragPreview, model.beatSnap, let guide = preview.destination?.guide {
                snapBadge(guide, near: preview.point)
            }
        }
        .overlay(alignment: .topTrailing) {
            if mode == .multitrack, let timingNotice, timingAlertsEnabled {
                timingToast(timingNotice)
                    .padding(.top, 105)
                    .padding(.trailing, 258)
            }
        }
        .coordinateSpace(name: "editor-surface")

        let gestureState = decorated
        .onPreferenceChange(LaneFrames.self) { laneFrames = $0 }
        .onPreferenceChange(TimelineViewport.self) { timelineViewport = $0 }
        .onChange(of: blockDragActive) { _, active in if !active { dragPreview = nil } }
        .onChange(of: edgeDragActive) { _, active in if !active { edgePreview = nil } }
        .onChange(of: gainDragActive) { _, active in if !active { gainPreview = nil } }
        .onChange(of: joinDragActive) { _, active in if !active { joinPreview = nil } }
        .onChange(of: marqueeActive) { _, active in if !active { marquee = nil } }

        let selectionState = gestureState
        .onChange(of: model.selectedClipIDs) { _, _ in refreshGroupFields() }
        .onChange(of: model.clipID) { _, _ in
            clearEightCountSelection()
            clipGridOpen = false
        }
        .onChange(of: model.selectedClip?.duration) { _, _ in clearEightCountSelection() }

        let noticeState = selectionState
        .onChange(of: activeTimingNotices, initial: true) { _, notices in
            updateTimingNotices(notices)
        }
        .onChange(of: timingAlertsEnabled) { _, enabled in
            if enabled { seenTimingWarnings = []; updateTimingNotices(activeTimingNotices) }
            else { timingNotice = nil }
        }

        let workspaceState = noticeState
        .onChange(of: mode) { _, _ in
            model.stop()
            sourceAuditioning = false
        }
        .onChange(of: model.sourceID) { _, _ in
            if mode == .source { model.stop() }
            sourceAuditioning = false
            sourceCursor = 0
        }
        .onChange(of: sourceDJControlsVisible) { _, _ in refreshSourceAudition() }
        .onChange(of: model.session.sources.count) { before, after in
            if before == 0, after > 0 {
                timelineFocus = TimelineFocus(time: 0)
            }
        }

        let editorSurface = workspaceState
        .background(canvasColor)
        .foregroundStyle(textStrong)
        .editorShortcuts(model: model, editingTimeline: mode == .multitrack,
                         onSourcePlayback: toggleWorkspacePlayback, onSourceMarker: {
                             if mode == .source { markSource() }
                         },
                         onSelectTool: { tool = $0 }, onGainLine: toggleGainLineEditing,
                         onTimelineZoom: zoomCurrentWorkspace,
                         onToggleWorkspace: toggleWorkspaceMode,
                         profile: mode == .arrangement ? .beatBlocks : shortcutProfile,
                         onProfileAction: performProfileShortcut)
        .dropDestination(for: URL.self, action: placeDroppedAudio, isTargeted: { externalAudioHover = $0 })
        .task(id: model.session.sources.map(\.id)) { await loadWaveforms() }

        let dialogs = editorSurface
        .onReceive(ticker) { _ in
            model.tick()
            if mode == .source, sourceAuditioning, let elapsed = model.sourcePreviewElapsed {
                sourceCursor = elapsed
            }
        }
        .sheet(isPresented: $pairFadeOpen) {
            pairFadeEditor.environment(\.locale, AppLanguage.current.locale)
        }
        .sheet(isPresented: $model.exportOptionsPresented) {
            ExportOptionsView(model: model).environment(\.locale, AppLanguage.current.locale)
        }

        let trackDialogs = dialogs
        .confirmationDialog("移除音軌與其中方塊？", isPresented: Binding(
            get: { pendingTrackRemoval != nil },
            set: { if !$0 { pendingTrackRemoval = nil } }
        )) {
            if let id = pendingTrackRemoval {
                Button("移除音軌", role: .destructive) {
                    model.removeTrack(id)
                    pendingTrackRemoval = nil
                }
            }
            Button("取消", role: .cancel) { pendingTrackRemoval = nil }
        }
        .alert("重新命名音軌", isPresented: Binding(
            get: { pendingTrackRename != nil },
            set: { if !$0 { pendingTrackRename = nil } }
        ), presenting: pendingTrackRename) { trackID in
            TextField("音軌名稱", text: $newTrackName)
            Button("重新命名音軌") { model.renameTrack(trackID, to: newTrackName) }
                .disabled(newTrackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }

        return trackDialogs
        .alert("目前無法完成操作", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("好") { model.error = nil }
        } message: {
            Text(AppText.label(model.error ?? ""))
        }
    }

    private var topBar: some View {
        HStack(spacing: 13) {
            Image(systemName: "waveform.path")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 37, height: 37)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: productName).font(.system(size: 17, weight: .bold))
                Text((model.file?.deletingPathExtension().lastPathComponent ?? AppText.label("未命名 Session"))
                     + (model.dirty ? " •" : ""))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(textSoft)
                    .lineLimit(1)
                    .help(model.file?.path ?? AppText.label("未命名 Session"))
            }
            Picker("工作區", selection: $mode) {
                Text("單曲").tag(WorkspaceMode.source)
                Text("多軌剪輯").tag(WorkspaceMode.multitrack)
                Text("編曲").tag(WorkspaceMode.arrangement)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 222)
            .accessibilityLabel("工作區")
            Spacer(minLength: 12)
            Button("輸出", systemImage: "arrow.up.right", action: model.export)
                .buttonStyle(EditorButton(primary: true))
                .disabled(model.session.duration <= 0)
            SettingsLink { Label("設定", systemImage: "gearshape") }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton())
                .help("設定")
        }
        .disabled(model.busy != nil)
        .padding(.horizontal, 18)
        .frame(height: 72)
        .background(panelColor)
    }

    private var workstation: some View {
        VStack(spacing: 0) {
            toolBar
            Divider()
            overview
            Divider()
            timeline
                .overlay {
                    if externalAudioHover && model.busy == nil {
                        Rectangle().strokeBorder(accent.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            .allowsHitTesting(false)
                    }
                }
            Divider()
            transport
            Divider()
            HStack(spacing: 0) {
                MixLevels(levels: model.outputLevels)
                Button("Main Out", systemImage: "slider.horizontal.3") { masterOpen.toggle() }
                    .buttonStyle(EditorButton(primary: model.session.masterEffect?.bypassed == false))
                    .help("選擇並設定主輸出 Audio Unit")
                    .popover(isPresented: $masterOpen, arrowEdge: .top) { MasterEffectPanel(model: model) }
                    .padding(.trailing, 10)
            }
            .background(panelColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var timelineExtent: Double {
        max(model.playbackDuration, model.session.markers.map(\.time).max() ?? 0)
    }

    private var fittedTimelineScale: Double? {
        let usable = timelineViewport.width - trackHeaderWidth
        guard usable > 0, timelineExtent > 0 else { return nil }
        return usable / (timelineExtent * 1.03)
    }

    private var zoomLimits: ClosedRange<Double> {
        let limits = TimelineZoom.multitrackLimits
        return min(limits.lowerBound, fittedTimelineScale ?? limits.lowerBound)...limits.upperBound
    }

    private var timelineZoomAnchor: TimelineFocus { visibleRange.zoomFocus(near: model.playhead) }

    private func setZoom(_ requested: Double, at anchor: TimelineFocus) {
        let proposed = min(zoomLimits.upperBound, max(zoomLimits.lowerBound, requested))
        guard proposed.isFinite, anchor.time.isFinite else { return }
        scale = proposed
        timelineFocus = TimelineFocus(time: anchor.time, scale: proposed, viewportFraction: anchor.viewportFraction)
    }

    private func fitTimeline() {
        guard let fittedTimelineScale else { return }
        setZoom(fittedTimelineScale, at: TimelineFocus(time: 0, viewportFraction: 0))
    }

    private func adjustTimelineZoom(by factor: Double) {
        setZoom(scale * factor, at: timelineZoomAnchor)
    }

    private var zoomControl: some View {
        HStack(spacing: 3) {
            Button { adjustTimelineZoom(by: 1 / TimelineZoom.buttonFactor) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel("縮小時間軸")
            .disabled(scale <= zoomLimits.lowerBound)
            Slider(value: Binding(
                get: { TimelineZoom.sliderFraction(for: scale, in: zoomLimits) },
                set: {
                    setZoom(TimelineZoom.scale(forSliderFraction: $0, in: zoomLimits),
                            at: timelineSliderAnchor ?? timelineZoomAnchor)
                }
            ), in: 0...1, onEditingChanged: { editing in
                timelineSliderAnchor = editing ? timelineZoomAnchor : nil
            })
                .frame(minWidth: 152, idealWidth: 245, maxWidth: 340)
                .accessibilityLabel("時間軸縮放")
                .accessibilityValue(Text(verbatim: String(format: "%.2g pt/s", scale)))
                .help("在時間軸捏合觸控板或滾動滑鼠滾輪即可縮放")
            Button { adjustTimelineZoom(by: TimelineZoom.buttonFactor) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("放大時間軸")
            .disabled(scale >= zoomLimits.upperBound)
            Button("全覽", action: fitTimeline)
                .disabled(timelineExtent <= 0)
                .help("將完整編排顯示於時間軸")
            if scale >= 1_000, timelineViewport.width > trackHeaderWidth {
                let span = (timelineViewport.width - trackHeaderWidth) / scale
                Text(verbatim: span < 0.001 ? String(format: "%.0f µs", span * 1_000_000)
                    : String(format: "%.1f ms", span * 1_000))
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(textSoft)
                    .accessibilityLabel("可見時間範圍")
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 11, weight: .medium))
    }

    private var overview: some View {
        let usable = max(1, timelineViewport.width - trackHeaderWidth)
        let duration = max(usable / scale, timelineExtent + 12)
        return TimelineOverview(tracks: model.session.tracks, duration: duration,
                                playhead: model.playhead, viewport: visibleRange,
                                onNavigate: { timelineFocus = TimelineFocus(time: $0) },
                                onResize: { center, duration in
                                    guard duration.isFinite, duration > 0 else { return }
                                    setZoom(usable / duration, at: TimelineFocus(time: center))
                                })
    }

    private var toolBar: some View {
        HStack(spacing: 6) {
            ForEach(TimelineTool.allCases, id: \.self) { choice in
                Button(AppText.label(choice.title), systemImage: choice.symbol) { tool = choice }
                    .buttonStyle(EditorButton(primary: tool == choice))
                    .accessibilityAddTraits(tool == choice ? .isSelected : [])
                    .help("\(AppText.label(choice.help))  [\(choice.rawValue.uppercased())]")
            }
            snapButton
            Button("音量線", systemImage: "chart.xyaxis.line", action: toggleGainLineEditing)
                .buttonStyle(EditorButton(primary: showClipGainLine))
                .accessibilityAddTraits(showClipGainLine ? .isSelected : [])
                .help("\(AppText.label(showClipGainLine && tool == .pointer ? "隱藏音量線" : "顯示並編輯音量線"))  [E]")
            Button(action: togglePanLineEditing) {
                Text(verbatim: "LR").monospacedDigit()
            }
            .buttonStyle(EditorButton(primary: showClipPanLine))
            .accessibilityLabel("左右聲道平衡線")
            .accessibilityAddTraits(showClipPanLine ? .isSelected : [])
            .help(showClipPanLine && tool == .pointer ? "隱藏左右聲道平衡線" : "顯示並編輯左右聲道平衡")
            Spacer(minLength: 0)
            Toggle("疑似跑拍警告", isOn: $timingAlertsEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .help("只提示同一首歌的接點偏移")
        }
        .padding(.horizontal, 8)
        .frame(height: 41)
        .background(panelColor)
    }

    private func toggleGainLineEditing() {
        if showClipGainLine && tool == .pointer {
            showClipGainLine = false
        } else {
            tool = .pointer
            showClipGainLine = true
        }
    }

    private func togglePanLineEditing() {
        if showClipPanLine && tool == .pointer {
            showClipPanLine = false
        } else {
            tool = .pointer
            showClipPanLine = true
        }
    }

    private var sourceWorkstation: some View {
        VStack(spacing: 0) {
            SourceWorkspace(model: model, envelope: model.sourceID.flatMap { waveforms[$0] },
                            cursor: sourceCursor, focus: sourceFocus, zoomRequest: sourceZoomRequest, onSeek: seekSource,
                            showDJControls: $sourceDJControlsVisible,
                            djSettings: activeSourceDJSettings, isOriginal: sourceOriginal,
                            onOriginal: { original in
                                guard sourceOriginal != original else { return }
                                sourceOriginal = original
                                refreshSourceAudition()
                            }, onDJChange: { settings in
                                guard let id = model.sourceID, activeSourceDJSettings != settings else { return }
                                sourceDJSettings[id] = settings
                                if !sourceOriginal { refreshSourceAudition() }
                            })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Button("回到原曲開頭", systemImage: "backward.end.fill") {
                    seekSource(0)
                    sourceFocus = TimelineFocus(time: 0)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton())
                Button(AppText.label(model.playing ? "暫停原曲" : "播放原曲"),
                       systemImage: model.playing ? "pause.fill" : "play.fill", action: toggleSourcePlayback)
                    .buttonStyle(EditorButton(primary: true))
                Text(formatTime(sourceCursor, precise: true))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                Spacer(minLength: 2)
                Button("加歌曲標記", systemImage: "bookmark", action: markSource)
                    .buttonStyle(EditorButton())
            }
            .disabled(model.selectedSource == nil || model.busy != nil)
            .padding(.horizontal, 12)
            .frame(height: 55)
            .background(panelColor)
            Divider()
            MixLevels(levels: model.outputLevels)
        }
    }

    private func toggleSourcePlayback() {
        guard let source = model.selectedSource else { return }
        if sourceAuditioning, model.previewingSource {
            model.togglePlayback()
        } else {
            if sourceCursor >= source.duration - 0.001 { sourceCursor = 0 }
            startSourceAudition(source.id)
        }
    }

    private var activeSourceDJSettings: SourceAuditionSettings {
        model.sourceID.flatMap { sourceDJSettings[$0] } ?? SourceAuditionSettings()
    }

    private func startSourceAudition(_ id: UUID) {
        sourceAuditioning = true
        if sourceDJControlsVisible && !sourceOriginal {
            model.playAdjustedSource(id, at: sourceCursor, settings: activeSourceDJSettings)
        } else {
            model.playOriginalSource(id, at: sourceCursor)
        }
    }

    private func refreshSourceAudition() {
        guard mode == .source, sourceAuditioning, let id = model.sourceID else { return }
        if let elapsed = model.sourcePreviewElapsed { sourceCursor = elapsed }
        if model.playing && model.previewingSource {
            startSourceAudition(id)
        } else {
            model.stop()
            sourceAuditioning = false
        }
    }

    private func seekSource(_ seconds: Double) {
        guard let source = model.selectedSource, seconds.isFinite else { return }
        sourceCursor = min(source.duration, max(0, seconds))
        if sourceAuditioning { model.seekSourcePreview(sourceCursor) }
    }

    private func markSource() {
        guard let id = model.sourceID else { return }
        model.addSourceMarker(id, at: sourceCursor)
    }

    private func toggleWorkspaceMode() {
        mode = mode == .multitrack ? .source : .multitrack
    }

    private func toggleWorkspacePlayback() {
        if mode == .arrangement {
            if model.previewingSource { model.togglePlayback() }
        } else { toggleSourcePlayback() }
    }

    private var currentSourcePosition: Double {
        sourceAuditioning ? (model.sourcePreviewElapsed ?? sourceCursor) : sourceCursor
    }

    private func seekFromShortcut(_ target: Double?) -> Bool {
        guard let target else { return false }
        if mode == .source {
            seekSource(target)
            sourceFocus = TimelineFocus(time: sourceCursor)
        } else {
            model.seek(target)
            timelineFocus = TimelineFocus(time: model.playhead)
        }
        return true
    }

    private func performProfileShortcut(_ action: ShortcutAction) -> Bool {
        let sourceMode = mode == .source
        switch action {
        case .workspace:
            toggleWorkspaceMode()
        case .seekEndpoint(let forward):
            return seekFromShortcut(model.seekShortcutEndpoint(forward: forward, sourceMode: sourceMode))
        case .seekBoundary(let forward, let markersOnly):
            return seekFromShortcut(model.seekShortcutBoundary(forward: forward, markersOnly: markersOnly,
                sourceMode: sourceMode, sourcePosition: sourceMode ? currentSourcePosition : nil))
        case .zoom(let factor):
            if sourceMode {
                guard model.selectedSource != nil else { return false }
            }
            zoomCurrentWorkspace(by: factor)
        case .mark:
            if sourceMode {
                guard let id = model.sourceID else { return false }
                model.addSourceMarker(id, at: currentSourcePosition)
            } else { model.addMarker() }
        case .split:
            guard !sourceMode, model.selectedClip != nil else { return false }
            model.splitAtPlayhead()
        case .play:
            if sourceMode {
                guard model.selectedSource != nil else { return false }
                toggleSourcePlayback()
            } else {
                guard model.session.duration > 0 || model.previewingSource else { return false }
                model.togglePlayback()
            }
        case .beatJump(let forward):
            return jumpBeat(forward: forward)
        case .syncTempo:
            guard !sourceMode, model.selectedClipIDs.count == 2, let active = model.selectedClip,
                  let reference = model.selectedClips.first(where: { $0.id != active.id }) else { return false }
            model.syncSelectedTempo(to: reference.id)
        case .tempoStep(let forward):
            return adjustShortcutTempo(forward ? 0.1 : -0.1)
        case .toggleKeyLock:
            if sourceMode { return editSourceDJFromShortcut { $0.preservePitch.toggle() } }
            guard let clip = model.selectedClip else { return false }
            model.setSelectedPlayback(preservePitch: !clip.preservePitch)
        case .setDownbeat:
            return setDownbeatFromShortcut()
        case .gainStep(let forward):
            let step = forward ? 0.025 : -0.025
            if sourceMode { return editSourceDJFromShortcut { $0.volume = min(1.5, max(0, $0.volume + step)) } }
            guard let track = model.selectedTrack else { return false }
            model.setTrackDJVolume(track.volume + step, on: track.id)
        case .eqStep(let band, let forward):
            let key: WritableKeyPath<TrackDJMixer, Double>
            switch band {
            case .low: key = \.lowDB
            case .mid: key = \.midDB
            case .high: key = \.highDB
            }
            let step = forward ? 1.0 : -1.0
            if sourceMode { return editSourceDJFromShortcut { $0.mixer[keyPath: key] += step } }
            guard let track = model.selectedTrack else { return false }
            var mixer = track.djMixer
            mixer[keyPath: key] += step
            model.setTrackDJMixer(mixer, on: track.id)
        case .toggleFX:
            guard !sourceMode, let track = model.selectedTrack, var effect = track.effect else { return false }
            effect.bypassed.toggle()
            model.setTrackEffect(effect, on: track.id)
        case .cue(let slot, let set):
            guard sourceMode, let sourceID = model.sourceID else { return false }
            if set { model.setDJCueTime(currentSourcePosition, slot: slot, for: sourceID) }
            else { return seekFromShortcut(model.djCueTime(slot, for: sourceID)) }
        }
        return true
    }

    private func zoomCurrentWorkspace(by factor: Double) {
        if mode == .source {
            guard model.selectedSource != nil else { return }
            sourceZoomRequest = SourceZoomRequest(factor: factor)
        } else if mode == .multitrack {
            adjustTimelineZoom(by: factor)
        }
    }

    private func jumpBeat(forward: Bool) -> Bool {
        let bpm: Double?
        let position: Double
        if mode == .source {
            bpm = model.selectedSource?.bpm
            position = currentSourcePosition
        } else {
            let clip = model.selectedClip ?? model.selectedTrack?.clips.last {
                $0.position <= model.playhead && model.playhead < $0.finish
            }
            bpm = clip.flatMap { model.effectiveBPM(for: $0) }
            position = min(model.playbackDuration, model.playhead)
        }
        guard let bpm, bpm.isFinite, bpm > 0 else { return false }
        return seekFromShortcut(position + (forward ? 60 : -60) / bpm)
    }

    private func adjustShortcutTempo(_ step: Double) -> Bool {
        if mode == .source {
            guard let bpm = model.selectedSource?.bpm, bpm.isFinite, bpm > 0 else { return false }
            return editSourceDJFromShortcut { $0.rate = min(2, max(0.5, $0.rate + step / bpm)) }
        }
        guard let clip = model.selectedClip, let bpm = model.media(clip.source)?.bpm,
              bpm.isFinite, bpm > 0 else { return false }
        model.setClipBPM(min(bpm * 2, max(bpm * 0.5, bpm * clip.rate + step)), on: clip.id)
        return true
    }

    private func editSourceDJFromShortcut(_ edit: (inout SourceAuditionSettings) -> Void) -> Bool {
        guard let sourceID = model.sourceID else { return false }
        var settings = activeSourceDJSettings
        edit(&settings)
        settings.mixer = settings.mixer.normalized
        sourceDJSettings[sourceID] = settings
        let wasVisible = sourceDJControlsVisible
        sourceDJControlsVisible = true
        sourceOriginal = false
        if wasVisible { refreshSourceAudition() }
        return true
    }

    private func setDownbeatFromShortcut() -> Bool {
        guard let source = mode == .source ? model.selectedSource : model.selectedClip.flatMap({ model.media($0.source) }),
              let bpm = source.bpm else { return false }
        let time = mode == .source ? currentSourcePosition : model.sourceTimeAtPlayhead(for: source.id)
        guard let time, time >= 0, time < source.duration else { return false }
        model.updateBeatGrid(source.id, bpm: bpm, firstBeat: time)
        return true
    }

    private var snapButton: some View {
        Button(action: model.toggleSnap) {
            HStack(spacing: 5) {
                MagnetIcon()
                    .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 13, height: 13)
                    .accessibilityHidden(true)
                Text("S").monospaced()
            }
        }
        .buttonStyle(EditorButton(primary: model.beatSnap))
        .accessibilityAddTraits(model.beatSnap ? .isSelected : [])
        .accessibilityLabel("拍點吸附（S）")
        .help("按 S 切換。靠近第一拍、拍點、標記或方塊邊緣時吸附。")
    }

    private func snapBadge(_ guide: TimelineSnapGuide, near point: CGPoint) -> some View {
        let label: LocalizedStringKey
        switch guide.target {
        case .firstBeat: label = "第一拍對齊"
        case .marker: label = "已吸附標記"
        case .edge: label = "已吸附方塊邊緣"
        case .beat: label = "已吸附拍點"
        }
        let x = min(timelineViewport.maxX - 85, max(timelineViewport.minX + trackHeaderWidth + 85, point.x))
        return Label(label, systemImage: "scope")
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(.black)
            .background(.cyan, in: RoundedRectangle(cornerRadius: 5))
            .position(x: x, y: max(timelineViewport.minY + 14, point.y - 23))
            .allowsHitTesting(false)
    }

    private var transport: some View {
        HStack(spacing: 9) {
            Button {
                model.stop()
                model.seek(0)
            } label: {
                Image(systemName: "backward.end.fill").frame(width: 16)
            }
            .buttonStyle(EditorButton())
            .help("停止並回到開頭")
            .accessibilityLabel("停止並回到開頭")
            Button(action: model.play) {
                Image(systemName: model.playing && !model.previewingSource ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .buttonStyle(EditorButton(primary: true))
            .disabled(model.session.duration <= 0 || model.busy != nil)
            .help("播放或暫停編排（空白鍵）")
            .accessibilityLabel(AppText.label(model.playing && !model.previewingSource ? "暫停編排" : "播放編排"))
            Text(verbatim: scale >= 10_000
                 ? TimelineTickScale(pointsPerSecond: scale).label(at: model.playhead, minimumFractionDigits: 6)
                 : formatTime(model.playhead, precise: true))
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 3)
            Spacer(minLength: 3).layoutPriority(-1)
            zoomControl
            waveformHeightControl
        }
        .padding(.horizontal, 12)
        .frame(height: 55)
        .background(panelColor)
    }

    private var waveformHeightControl: some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform.path")
                .foregroundStyle(textSoft)
                .accessibilityHidden(true)
            Slider(value: $trackHeight, in: trackHeightLimits)
                .frame(width: 72)
                .accessibilityLabel("波形高度")
        }
        .help("調整波形高度，也可在音軌名稱區滾動滑鼠滾輪")
    }

    private var timeline: some View {
        GeometryReader { geometry in
            let viewportWidth = max(1, geometry.size.width - trackHeaderWidth)
            let documentDuration = timelineExtent + 12
            let width = max(viewportWidth, documentDuration * scale)
            let plot = visiblePlot(width: width, viewportWidth: viewportWidth)
            let ticks = TimelineTickScale(pointsPerSecond: scale)
            let snapGuide = model.beatSnap ? dragPreview?.destination?.guide : nil
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        trackHeaderBar
                        VStack(spacing: 0) {
                            ForEach(model.session.tracks) { track in trackHeader(track) }
                        }
                        .trackHeightWheel(height: $trackHeight, limits: trackHeightLimits)
                    }
                    .frame(width: trackHeaderWidth)
                    .overlay(alignment: .trailing) {
                        if showDJTrackControls { djPanelResizeHandle }
                    }
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            ruler(plot, ticks: ticks, snapGuide: snapGuide)
                            ForEach(model.session.tracks) { track in
                                trackTimeline(track, width: width, plot: plot, ticks: ticks, snapGuide: snapGuide)
                            }
                            if model.session.duration == 0 {
                                Label("把音檔拖到音軌，自動分析並切段", systemImage: "waveform.path")
                                    .font(.system(size: 12)).foregroundStyle(textSoft)
                                    .frame(width: max(0, geometry.size.width - trackHeaderWidth))
                                    .padding(.vertical, 22)
                            }
                        }
                        .frame(width: width, alignment: .topLeading)
                        .frame(minHeight: max(0, geometry.size.height - 12), alignment: .topLeading)
                        .background {
                            Rectangle().fill(Color.clear)
                                .contentShape(Rectangle())
                                .gesture(marqueeGesture)
                        }
                        .timelineWheelZoom(scale: $scale, limits: zoomLimits, focus: timelineFocus,
                                           documentWidth: { max(viewportWidth, documentDuration * $0) },
                                           onViewportChange: { visibleRange = $0 })
                    }
                }
                .padding(.bottom, 12)
            }
            .background {
                GeometryReader { viewport in
                    Color.clear.preference(key: TimelineViewport.self,
                        value: viewport.frame(in: .named("editor-surface")))
                }
            }
        }
    }

    private func visiblePlot(width: Double, viewportWidth: Double) -> ClosedRange<Double> {
        let measuredScale = visibleRange.pointsPerSecond > 0 ? visibleRange.pointsPerSecond : scale
        let left = visibleRange.duration > 0 ? min(max(0, visibleRange.start * measuredScale), width - viewportWidth) : 0
        return max(0, floor(left - 48))...min(width, ceil(left + viewportWidth + 48))
    }

    private func ruler(_ plot: ClosedRange<Double>, ticks: TimelineTickScale, snapGuide: TimelineSnapGuide?) -> some View {
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(panelColor)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { model.seek($0.location.x / scale) })
            ZStack(alignment: .topLeading) {
                TimelineGrid(plot: plot, scale: scale, ticks: ticks, isRuler: true)
                ForEach(timelineTickIndices(in: plot, spacing: ticks.majorInterval * scale), id: \.self) { index in
                    let time = Double(index) * ticks.majorInterval
                    Text(verbatim: ticks.label(at: time))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(textSoft)
                        .offset(x: time * scale - plot.lowerBound + 3, y: 5)
                }
            }
            .frame(width: plot.upperBound - plot.lowerBound, height: 34, alignment: .topLeading)
            .offset(x: plot.lowerBound)
            .allowsHitTesting(false)
            TimelineMarkers(markers: markers(in: plot), scale: scale, offset: -plot.lowerBound,
                            onSelect: { model.seek($0.time) }, onRemove: model.removeMarker)
                .frame(width: plot.upperBound - plot.lowerBound, height: 34, alignment: .topLeading)
                .offset(x: plot.lowerBound)
            if plot.contains(model.playhead * scale) {
                Rectangle().fill(accent).frame(width: 2, height: 34)
                    .offset(x: model.playhead * scale)
                    .allowsHitTesting(false)
            }
            if let snapGuide, plot.contains(snapGuide.time * scale) {
                Rectangle().fill(.cyan).frame(width: 2, height: 34)
                    .offset(x: snapGuide.time * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: 34)
    }

    private func markers(in plot: ClosedRange<Double>) -> [SessionMarker] {
        model.session.markers.filter { marker in
            let x = marker.time * scale
            return x >= plot.lowerBound - 94 && x <= plot.upperBound
        }
    }

    private var trackHeaderBar: some View {
        HStack(spacing: 8) {
            Button("加音軌", systemImage: "plus", action: model.addTrack)
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            Spacer(minLength: 0)
            Button {
                editingTrackEffectID = nil
                showDJTrackControls.toggle()
            } label: {
                Label("DJ", systemImage: "slider.vertical.3")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(showDJTrackControls ? BeatBlocksPalette.onAccent : textSoft)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(showDJTrackControls ? accent : edge, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("DJ 混音控制")
            .accessibilityAddTraits(showDJTrackControls ? .isSelected : [])
            .help(showDJTrackControls ? AppText.label("切回標準音軌控制") : AppText.label("切換到 DJ 混音控制"))
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 9)
        .frame(height: 34)
        .background(panelColor)
    }

    private func boundedDJPanelWidth(_ width: Double) -> Double {
        let available = timelineViewport.width > 0 ? timelineViewport.width - 220 : 340
        return min(min(340, max(176, available)), max(176, width))
    }

    private var djPanelResizeHandle: some View {
        Rectangle().fill(edge)
            .frame(width: 1)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { NSCursor.resizeLeftRight.set() }
                else { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($djTrackPanelDrag) { value, preview, _ in preview = value.translation.width }
                .onEnded { value in
                    djTrackPanelWidth = boundedDJPanelWidth(boundedDJPanelWidth(djTrackPanelWidth) + value.translation.width)
                })
            .onTapGesture(count: 2) { djTrackPanelWidth = 216 }
            .help("左右拖曳調整 DJ 面板寬度，按兩下可重置")
            .accessibilityLabel("DJ 面板寬度")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: djTrackPanelWidth = boundedDJPanelWidth(trackHeaderWidth + 12)
                case .decrement: djTrackPanelWidth = boundedDJPanelWidth(trackHeaderWidth - 12)
                @unknown default: break
                }
            }
    }

    private func trackHeader(_ track: TrackLane) -> some View {
        Group {
            if showDJTrackControls { djTrackHeader(track) }
            else { standardTrackHeader(track) }
        }
        .padding(.horizontal, 9)
        .frame(height: laneHeight)
        .background(model.trackID == track.id ? trackColor : panelColor)
        .contentShape(Rectangle())
        .contextMenu { trackContextMenu(track) }
        .overlay(alignment: .leading) { Rectangle().fill(color(for: track)).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1) }
    }

    private func trackName(_ track: TrackLane) -> some View {
        Button { model.select(nil, track: track.id) } label: {
            Text(track.name).lineLimit(1)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.trackID == track.id ? accent : textStrong)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .help(track.name)
    }

    private func trackAuditionButtons(_ track: TrackLane, djMode: Bool = false) -> some View {
        let height = djMode ? djTrackButtonHeight : 20
        return HStack(spacing: 5) {
            trackSwitch("靜音", on: track.muted, tint: .orange, abbreviation: djMode ? "M" : nil, height: height) {
                model.editTrack(track.id) { $0.muted.toggle() }
            }
            trackSwitch("Solo", on: track.solo, tint: accent, abbreviation: djMode ? "S" : nil, height: height) {
                model.editTrack(track.id) { $0.solo.toggle() }
            }
        }
    }

    private func standardTrackHeader(_ track: TrackLane) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                trackName(track)
                trackAuditionButtons(track)
                Text("音量 \(Int((track.volume * 100).rounded()))%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(textSoft)
                trackEffectSlot(track)
                if laneHeight >= 99 {
                    Text(AppText.label(track.automatic ? "自動接續" : "自由放置"))
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(textSoft)
                        .lineLimit(1)
                }
            }
            TrackLevelMeter(levels: model.trackOutputLevels[track.id] ?? [])
                .padding(.vertical, 10)
        }
    }

    private func djTrackHeader(_ track: TrackLane) -> some View {
        let selectedOnTrack = track.clips.filter { model.selectedClipIDs.contains($0.id) }
        let sourcesOnTrack = Set(track.clips.map(\.source))
        let deckClip = selectedOnTrack.first { $0.id == model.clipID } ?? selectedOnTrack.first
            ?? track.clips.last { $0.position <= model.playhead && model.playhead < $0.finish }
            ?? (sourcesOnTrack.count == 1 ? track.clips.first : nil)
        let bpm = deckClip.flatMap { model.effectiveBPM(for: $0) }
        let deckSource = deckClip.flatMap { model.media($0.source) }
        let originalBPM = deckSource?.bpm
        let reference = model.selectedClipIDs.count == 2 && selectedOnTrack.count == 1
            ? model.selectedClips.first { $0.id != deckClip?.id }
            : nil
        let referenceBPM = reference.flatMap { model.effectiveBPM(for: $0) }
        let buttonHeight = djTrackButtonHeight
        let spacing = 6.0
        let verticalPadding = 5.0
        return VStack(spacing: spacing) {
            HStack(spacing: 5) {
                trackName(track)
                Button {
                    guard let mixer = model.session.tracks.first(where: { $0.id == track.id })?.djMixer else { return }
                    model.setTrackDJMixer(mixer.resettingEQ, on: track.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                        Text(verbatim: "EQ")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(track.djMixer.hasEQ ? accent : textSoft)
                    .frame(width: 42, height: buttonHeight)
                    .background(edge, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置 EQ")
                .help("將高、中、低頻歸零")
                .disabled(!track.djMixer.hasEQ || model.busy != nil)
                trackAuditionButtons(track, djMode: true)
            }
            TrackDJControls(
                mixer: track.djMixer, volume: track.volume, levels: model.trackOutputLevels[track.id] ?? [],
                bpm: bpm, originalBPM: originalBPM, clip: deckClip, referenceBPM: referenceBPM,
                height: laneHeight - 2 * (buttonHeight + spacing + verticalPadding),
                width: trackHeaderWidth - 18, sourceName: deckSource?.label,
                tint: color(for: track), isBusy: model.busy != nil,
                sync: {
                    if let reference { model.syncSelectedTempo(to: reference.id) }
                },
                adjustBPM: { target in
                    if let deckClip { model.setClipBPM(target, on: deckClip.id) }
                },
                adjustMixer: { key, value in
                    guard var mixer = model.session.tracks.first(where: { $0.id == track.id })?.djMixer,
                          mixer[keyPath: key] != value else { return }
                    mixer[keyPath: key] = value
                    model.setTrackDJMixer(mixer, on: track.id)
                },
                adjustVolume: { value in
                    model.setTrackDJVolume(value, on: track.id)
                }
            )
            trackEffectSlot(track, height: buttonHeight)
        }
        .padding(.vertical, verticalPadding)
    }

    private func trackEffectSlot(_ track: TrackLane, height: Double = 16) -> some View {
        let installed = track.effect
        let fontSize = height > 16 ? 12.0 : 9.0
        return Button {
            editingTrackEffectID = track.id
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "FX").font(.system(size: fontSize, weight: .bold, design: .monospaced))
                Text(installed?.name ?? AppText.label("新增效果")).lineLimit(1)
                Spacer(minLength: 1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .font(.system(size: fontSize))
            .foregroundStyle(installed?.bypassed == false ? accent : textSoft)
            .padding(.horizontal, height > 16 ? 9 : 4)
            .frame(height: height)
            .background(edge, in: RoundedRectangle(cornerRadius: height > 16 ? 5 : 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("音軌 FX：\(installed?.name ?? AppText.label("新增效果"))")
        .disabled(model.busy != nil)
        .popover(isPresented: Binding(
            get: { editingTrackEffectID == track.id },
            set: { if !$0 && editingTrackEffectID == track.id { editingTrackEffectID = nil } }
        ), arrowEdge: .trailing) {
            TrackEffectPanel(model: model, trackID: track.id).environment(\.locale, AppLanguage.current.locale)
        }
    }

    private func color(for track: TrackLane) -> Color {
        trackTint(model.session.tracks.firstIndex(where: { $0.id == track.id }) ?? 0)
    }

    private func trackSwitch(_ title: String, on: Bool, tint: Color, abbreviation: String? = nil, height: Double,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(abbreviation ?? AppText.label(title))
                .font(.system(size: abbreviation == nil ? 10 : 13, weight: .semibold))
                .foregroundStyle(on ? BeatBlocksPalette.onAccent : textSoft)
                .frame(width: 42, height: height)
                .background(on ? tint : edge, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppText.label(title))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(AppText.label(title == "Solo" ? "只播放有開啟 Solo 且未靜音的音軌" : "靜音或恢復此音軌"))
        .disabled(model.busy != nil)
    }

    private func trackTimeline(_ track: TrackLane, width: Double, plot: ClosedRange<Double>,
                               ticks: TimelineTickScale, snapGuide: TimelineSnapGuide?) -> some View {
        let placements = dragPreview?.destination?.placements ?? []
        let receiving = placements.contains { $0.trackID == track.id }
        let drawableClips = track.clips.compactMap { clip -> TimelineDrawableClip? in
            let visible = adjustedClip(clip)
            guard let slice = TimelineDrawingSlice(start: visible.position * scale,
                width: max(5, visible.duration * scale), plot: plot) else { return nil }
            return TimelineDrawableClip(original: clip, visible: visible, slice: slice)
        }
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(model.trackID == track.id ? trackColor : canvasColor)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    guard model.busy == nil else { return }
                    model.select(nil, track: track.id)
                    model.seek(value.location.x / scale)
                })
                .simultaneousGesture(marqueeGesture)
                .contextMenu { laneContextMenu(track) }
            if receiving { Rectangle().fill(accent.opacity(0.055)).allowsHitTesting(false) }
            TimelineGrid(plot: plot, scale: scale, ticks: ticks)
                .frame(width: plot.upperBound - plot.lowerBound)
                .offset(x: plot.lowerBound)
                .allowsHitTesting(false)
            ForEach(markers(in: plot)) { marker in
                Rectangle().fill(Color.orange.opacity(0.28)).frame(width: 1)
                    .offset(x: marker.time * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            ForEach(drawableClips) { item in
                timelineBlock(item.original, showing: item.visible, track: track, slice: item.slice)
                    .offset(x: item.slice.origin, y: 6)
                    .opacity(placements.contains { $0.clip.id == item.id } ? 0.28 : 1)
            }
            ForEach(timingAlertsEnabled ? model.timingWarnings(in: track) : []) { warning in
                if plot.contains(warning.time * scale) {
                    Rectangle().fill(Color.orange.opacity(0.85)).frame(width: 1.5, height: laneHeight - 9)
                        .offset(x: warning.time * scale, y: 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            ForEach(placements.filter { $0.trackID == track.id }) { placement in
                if let slice = TimelineDrawingSlice(start: placement.clip.position * scale,
                    width: max(5, placement.clip.duration * scale), plot: plot) {
                    dropGhost(placement.clip, tint: color(for: track), slice: slice)
                        .allowsHitTesting(false)
                        .offset(x: slice.origin, y: 6)
                }
            }
            crossfades(in: track, placements: placements, plot: plot)
            if plot.contains(model.playhead * scale) {
                Rectangle().fill(accent.opacity(0.85)).frame(width: 1.5, height: laneHeight)
                    .offset(x: model.playhead * scale)
                    .allowsHitTesting(false)
            }
            if let snapGuide, plot.contains(snapGuide.time * scale) {
                Rectangle().fill(.cyan.opacity(0.85)).frame(width: 2, height: laneHeight)
                    .shadow(color: .cyan.opacity(0.6), radius: 4)
                    .offset(x: snapGuide.time * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: laneHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1).allowsHitTesting(false) }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: LaneFrames.self,
                                       value: [track.id: geometry.frame(in: .named("editor-surface"))])
            }
        }
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("editor-surface"))
            .updating($marqueeActive) { _, active, _ in active = true }
            .onChanged { value in
                guard model.busy == nil else { return }
                let mode = marquee?.mode ?? mouseSelectionMode
                marquee = marqueeSelection(from: value.startLocation, to: value.location, mode: mode)
            }
            .onEnded { value in
                defer { marquee = nil }
                guard model.busy == nil else { return }
                let result = marqueeSelection(from: value.startLocation, to: value.location,
                                              mode: marquee?.mode ?? mouseSelectionMode)
                model.selectClips(result.ids, mode: result.mode)
            }
    }

    private func marqueeSelection(from start: CGPoint, to end: CGPoint, mode: ClipSelectionMode) -> MarqueeSelection {
        let plot = CGRect(x: timelineViewport.minX + trackHeaderWidth, y: timelineViewport.minY,
                          width: max(0, timelineViewport.width - trackHeaderWidth), height: timelineViewport.height)
        let frame = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                           width: max(1, abs(start.x - end.x)), height: max(1, abs(start.y - end.y)))
            .intersection(plot)
        guard !frame.isNull else { return MarqueeSelection(frame: .zero, ids: [], mode: mode) }
        var hit: Set<UUID> = []
        for track in model.session.tracks {
            guard let lane = laneFrames[track.id], lane.intersects(frame) else { continue }
            for clip in track.clips {
                let bounds = CGRect(x: lane.minX + clip.position * scale, y: lane.minY + 6,
                                    width: max(5, clip.duration * scale), height: laneHeight - 12)
                if bounds.intersects(frame) { hit.insert(clip.id) }
            }
        }
        return MarqueeSelection(frame: frame, ids: model.expandClipGroups(hit), mode: mode)
    }

    private var mouseSelectionMode: ClipSelectionMode {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.command) { return .toggle }
        if flags.contains(.shift) { return .extend }
        return .replace
    }

    private var highlightedClips: Set<UUID> {
        guard let marquee else { return model.selectedClipIDs }
        switch marquee.mode {
        case .replace: return marquee.ids
        case .extend: return model.selectedClipIDs.union(marquee.ids)
        case .toggle: return model.selectedClipIDs.symmetricDifference(marquee.ids)
        }
    }

    private func selectBlock(_ clip: TimelineClip, in track: TrackLane) {
        guard model.busy == nil else { return }
        let mode = mouseSelectionMode
        if case .extend = mode,
           let anchor = track.clips.firstIndex(where: { $0.id == model.clipID }),
           let target = track.clips.firstIndex(where: { $0.id == clip.id }) {
            let range = min(anchor, target)...max(anchor, target)
            model.selectClips(Set(track.clips[range].map(\.id)), mode: .extend, primary: clip.id)
        } else {
            model.select(clip.id, track: track.id, mode: mode)
        }
    }

    private func dragBlock(id: UUID, title: String, kind: TimelineDragKind) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("editor-surface"))
            .updating($blockDragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard model.busy == nil else { return }
                let destination = dropTarget(value, id: id, kind: kind)
                if let guide = destination?.guide, dragPreview?.destination?.guide != guide {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                dragPreview = DragPreview(title: title, point: value.location, destination: destination)
            }
            .onEnded { value in
                dragPreview = nil
                guard model.busy == nil,
                      let destination = dropTarget(value, id: id, kind: kind)
                else { return }
                switch kind {
                case .song:
                    if let source = model.media(id) {
                        model.dropSongs([URL(fileURLWithPath: source.path)], on: destination.track,
                                        at: destination.pointerTime, snapTolerance: snapTolerance)
                    }
                case .segment:
                    model.add(id, to: destination.track, at: destination.pointerTime, snapTolerance: snapTolerance)
                case .clip:
                    model.move(id, to: destination.track, at: destination.pointerTime, snapTolerance: snapTolerance)
                }
            }
    }

    private func dropTarget(_ value: DragGesture.Value, id: UUID, kind: TimelineDragKind) -> DropDestination? {
        guard let (track, frame) = laneAt(value.location) else { return nil }
        var time = (value.location.x - frame.minX) / scale
        if kind == .clip,
           let origin = model.session.tracks.first(where: { $0.clips.contains { $0.id == id } }),
           let clip = origin.clips.first(where: { $0.id == id }),
           let originFrame = laneFrames[origin.id] {
            let grabOffset = (value.startLocation.x - originFrame.minX) / scale - clip.position
            time -= min(clip.duration, max(0, grabOffset))
        }
        if kind == .clip {
            let preview = model.movePreviewWithSnap(id, to: track, at: time, snapTolerance: snapTolerance)
            guard !preview.placements.isEmpty else { return nil }
            return DropDestination(track: track, pointerTime: time, placements: preview.placements, guide: preview.guide)
        }
        let preview = kind == .song
            ? model.songDropPreview(id, track: track, at: time, snapTolerance: snapTolerance)
            : model.segmentDropPreview(id, track: track, at: time, snapTolerance: snapTolerance)
        guard let preview else { return nil }
        var clip = preview.clip
        clip.id = id
        return DropDestination(track: track, pointerTime: time,
                               placements: [TimelineClipPlacement(trackID: track, clip: clip)], guide: preview.guide)
    }

    private func laneAt(_ point: CGPoint) -> (UUID, CGRect)? {
        guard timelineViewport.contains(point), point.x >= timelineViewport.minX + trackHeaderWidth,
              let lane = laneFrames.first(where: { $0.value.contains(point) }) else { return nil }
        return (lane.key, lane.value)
    }

    private func placeDroppedAudio(_ urls: [URL], at point: CGPoint) -> Bool {
        let audioFiles = urls.filter(\.isFileURL)
        guard !audioFiles.isEmpty else { return false }
        if mode == .arrangement {
            guard model.busy == nil else { return false }
            model.importSources(audioFiles, seedTimeline: false)
            return true
        }
        if let (track, frame) = laneAt(point) {
            return model.dropSongs(audioFiles, on: track, at: (point.x - frame.minX) / scale,
                                   snapTolerance: snapTolerance)
        }
        guard let track = model.selectedTrack?.id ?? model.session.tracks.first?.id else { return false }
        return model.dropSongs(audioFiles, on: track, at: nil)
    }

    private func loadWaveforms() async {
        let sources = model.session.sources
        let sourceIDs = Set(sources.map(\.id))
        waveforms = waveforms.filter { sourceIDs.contains($0.key) }
        for source in sources where waveforms[source.id] == nil {
            guard let audio = model.sourceAudio(source.id) else { continue }
            let display = await Task.detached(priority: .utility) { AudioEnvelope(audio) }.value
            guard !Task.isCancelled else { return }
            waveforms[source.id] = display
        }
    }

    @ViewBuilder
    private func crossfades(in track: TrackLane, placements: [TimelineClipPlacement],
                            plot: ClosedRange<Double>) -> some View {
        if placements.isEmpty {
            ForEach(model.crossfadeWindows(in: track)) { window in
                crossfade(window, plot: plot)
            }
        } else {
            let movedIDs = Set(placements.map(\.id))
            let placed = placements.filter { $0.trackID == track.id }.map(\.clip)
            let draft = track.clips.filter { !movedIDs.contains($0.id) } + placed
            let sorted = draft.sorted { $0.position < $1.position }
            ForEach(Array(zip(sorted, sorted.dropFirst()).enumerated()), id: \.offset) { pair in
                let (left, right) = pair.element
                if (movedIDs.contains(left.id) || movedIDs.contains(right.id)),
                   left.position < right.position, right.position < left.finish, left.finish < right.finish {
                    crossfadeOverlay(start: right.position, end: left.finish, plot: plot)
                }
            }
        }
    }

    private func crossfade(_ window: CrossfadeWindow, plot: ClosedRange<Double>) -> some View {
        let visible = joinPreview?.id == window.id ? joinPreview ?? window : window
        let milliseconds = Int((visible.duration * 1000).rounded())
        return ZStack(alignment: .topLeading) {
            crossfadeOverlay(start: visible.start, end: visible.end, plot: plot)
            if plot.contains(visible.start * scale) || joinPreview?.id == window.id {
                Image(systemName: "arrow.left.and.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.orange)
                .frame(width: 19, height: 17)
                .background(canvasColor, in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.orange.opacity(0.75)) }
                .contentShape(Rectangle())
                .help("拖曳調整交叉淡化，\(milliseconds) ms")
                .accessibilityLabel("拖曳調整交叉淡化，\(milliseconds) 毫秒")
                .gesture(joinDrag(window))
                .offset(x: max(0, visible.start * scale - 9), y: laneHeight - 25)
            }
        }
    }

    @ViewBuilder
    private func crossfadeOverlay(start: Double, end: Double, plot: ClosedRange<Double>) -> some View {
        if let slice = TimelineDrawingSlice(start: start * scale, width: max(1, (end - start) * scale), plot: plot) {
            CrossfadeCurves(fractions: slice.fractions)
                .frame(width: slice.width, height: laneHeight - 22)
                .offset(x: slice.origin, y: 15)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func joinDrag(_ window: CrossfadeWindow) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("editor-surface"))
            .updating($joinDragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard model.busy == nil else { return }
                joinPreview = model.crossfadePreview(on: window.incomingTrackID, incoming: window.incomingClipID,
                    seconds: max(0, window.duration - 2 * value.translation.width / scale))
            }
            .onEnded { value in
                joinPreview = nil
                guard model.busy == nil else { return }
                model.resizeCrossfade(on: window.incomingTrackID, incoming: window.incomingClipID,
                    seconds: max(0, window.duration - 2 * value.translation.width / scale))
            }
    }

    private func dropGhost(_ clip: TimelineClip, tint: Color, slice: TimelineDrawingSlice) -> some View {
        let width = slice.width
        let shape = slice.shape
        return ZStack(alignment: .topLeading) {
            shape.fill(canvasColor.opacity(0.72))
            shape.fill(tint.opacity(0.20))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(clip.title)
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if width >= 108 {
                        Text(formatTime(clip.position, precise: true))
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, min(7, width / 6))
                clipWaveform(clip, tint: tint, slice: slice)
            }
            .padding(.vertical, 6)
        }
        .frame(width: width, height: laneHeight - 12)
        .overlay {
            clipGrid(clip, emphasized: true, slice: slice)
            shape.strokeBorder(tint, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
        }
        .overlay(alignment: .topLeading) { firstBeatMarker(for: clip, slice: slice) }
        .overlay(alignment: .topLeading) { clipGainLine(clip, slice: slice) }
        .overlay(alignment: .topLeading) { clipPanLine(clip, slice: slice) }
        .clipped()
        .accessibilityLabel("放置預覽，\(clip.title)從\(formatTime(clip.position, precise: true))開始")
    }

    @ViewBuilder
    private func clipWaveform(_ clip: TimelineClip, tint: Color, slice: TimelineDrawingSlice) -> some View {
        if let source = model.media(clip.source), source.duration > 0 {
            let tileWidth = 1024.0
            ZStack(alignment: .topLeading) {
                ForEach(0..<max(1, Int(ceil(slice.width / tileWidth))), id: \.self) { tile in
                    let left = Double(tile) * tileWidth
                    let right = min(slice.width, left + tileWidth)
                    let start = slice.sourceTime(in: clip, at: left) / source.duration
                    let end = slice.sourceTime(in: clip, at: right) / source.duration
                    Group {
                        if let envelope = waveforms[clip.source] {
                            StereoWaveform(envelope: envelope, sourceStart: start, sourceEnd: end,
                                           color: tint.opacity(0.95), gain: clip.gainLinear)
                        } else {
                            WaveStripe(values: source.waveform, sourceStart: start, sourceEnd: end,
                                       color: tint.opacity(0.9), gain: clip.gainLinear)
                        }
                    }
                    .frame(width: right - left)
                    .offset(x: left)
                }
            }
            .frame(width: slice.width, alignment: .leading)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func clipGrid(_ clip: TimelineClip, emphasized: Bool, slice: TimelineDrawingSlice) -> some View {
        if let source = model.media(clip.source), let bpm = source.bpm {
            ClipBeatGrid(bpm: bpm, firstBeat: source.firstBeat,
                         sourceStart: slice.sourceTime(in: clip, at: 0),
                         sourceEnd: slice.sourceTime(in: clip, at: slice.width),
                         scale: slice.fullWidth / max(0.000_001, clip.end - clip.start), emphasized: emphasized)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func clipGainLine(_ clip: TimelineClip, slice: TimelineDrawingSlice,
                              editing: ClipGainAutomation.Editing? = nil) -> some View {
        if showClipGainLine, clip.end > clip.start {
            ClipGainAutomation(clip: clip,
                               displayedSourceRange: slice.sourceTime(in: clip, at: 0)...slice.sourceTime(in: clip, at: slice.width),
                               size: CGSize(width: slice.width, height: laneHeight - 12),
                               editing: editing)
        }
    }

    @ViewBuilder
    private func clipPanLine(_ clip: TimelineClip, slice: TimelineDrawingSlice,
                             editing: ClipPanAutomation.Editing? = nil) -> some View {
        if showClipPanLine, clip.end > clip.start {
            ClipPanAutomation(clip: clip,
                              sourceRange: slice.sourceTime(in: clip, at: 0)...slice.sourceTime(in: clip, at: slice.width),
                              size: CGSize(width: slice.width, height: laneHeight - 12),
                              gainLineVisible: showClipGainLine,
                              editing: editing)
        }
    }

    private func timelineBlock(_ clip: TimelineClip, showing visible: TimelineClip, track: TrackLane,
                               slice: TimelineDrawingSlice) -> some View {
        let tint = color(for: track)
        let width = slice.width
        let shape = slice.shape
        let selected = highlightedClips.contains(clip.id)
        let showHandles = selected && model.selectedClipIDs.count == 1 && marquee == nil
            && (tool == .pointer || tool == .stretch)
        let canResize = marquee == nil && (tool == .pointer || tool == .stretch)
            && model.selectedClipIDs.count <= 1 && (selected || clip.clipGroup == nil)
        let leadingEdge: ClipEdge = stretchEdges ? .stretchStart : .trimStart
        let trailingEdge: ClipEdge = stretchEdges ? .stretchEnd : .trimEnd
        let activeEdge = edgePreview?.id == clip.id ? edgePreview?.edge : nil
        let silenced = visible.muted || track.muted || (!track.solo && model.session.tracks.contains(where: \.solo))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if clip.clipGroup != nil, width >= 38 {
                    Image(systemName: "link").font(.system(size: 9, weight: .semibold))
                        .accessibilityLabel("已群組")
                }
                Text(clip.title).font(.system(size: 11, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
                if abs(visible.rate - 1) > 0.000_001, width > 68 {
                    Text(String(format: "%.1f%%", visible.rate * 100))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                }
            }
            .padding(.horizontal, showHandles && width >= 40 ? 20 : min(7, width / 6))
            clipWaveform(visible, tint: tint, slice: slice)
        }
        .padding(.vertical, 6)
        .frame(width: width, height: laneHeight - 12)
        .background(tint.opacity(0.16), in: shape)
        .overlay {
            clipGrid(visible, emphasized: selected, slice: slice)
            shape.strokeBorder(selected ? accent : tint.opacity(0.45), lineWidth: selected ? 2 : 1)
            ClipFadeShape(inFraction: visible.fadeIn / max(visible.duration, 0.001),
                          outFraction: visible.fadeOut / max(visible.duration, 0.001), fractions: slice.fractions)
                .foregroundStyle(tint)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) { firstBeatMarker(for: visible, slice: slice) }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { value in
            if tool == .razor {
                splitClip(clip, in: track, at: (slice.origin + value.location.x) / scale)
            } else {
                selectBlock(clip, in: track)
            }
        })
        .gesture(dragBlock(id: clip.id, title: clip.title, kind: .clip),
                 including: tool == .pointer || tool == .stretch ? .all : .subviews)
        .simultaneousGesture(marqueeGesture, including: tool == .marquee ? .all : .subviews)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selectBlock(clip, in: track) }
        .overlay(alignment: .topLeading) {
            let editing = tool == .pointer && model.busy == nil && dragPreview == nil && edgePreview == nil
            clipGainLine(visible, slice: slice, editing: editing ? .init(
                select: { selectBlock(clip, in: track) },
                add: { time, decibels in model.addClipGainPoint(to: clip.id, at: time, decibels: decibels) },
                move: { id, time, decibels in model.moveClipGainPoint(id, in: clip.id, to: time, decibels: decibels) },
                remove: { id in model.removeClipGainPoint(id, from: clip.id) }
            ) : nil)
        }
        .overlay(alignment: .topLeading) {
            let editing = tool == .pointer && model.busy == nil && dragPreview == nil && edgePreview == nil
            clipPanLine(visible, slice: slice, editing: editing ? .init(
                select: { selectBlock(clip, in: track) },
                setBalance: { value in model.setClipPan(value, on: clip.id) },
                add: { time, pan in model.addClipPanPoint(to: clip.id, at: time, pan: pan) },
                move: { id, time, pan in model.moveClipPanPoint(id, in: clip.id, to: time, pan: pan) },
                remove: { id in model.removeClipPanPoint(id, from: clip.id) }
            ) : nil)
        }
        .overlay(alignment: .topLeading) {
            if showHandles && width >= 33 && slice.hasLeadingEdge {
                handle(.fadeIn, clip: clip).padding(.leading, 3).padding(.top, 2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showHandles && width >= 33 && slice.hasTrailingEdge {
                handle(.fadeOut, clip: clip).padding(.trailing, 3).padding(.top, 2)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if canResize && (slice.hasLeadingEdge || activeEdge == leadingEdge) {
                HStack(alignment: .bottom, spacing: 3) {
                    waveformEdgeHandle(leadingEdge, clip: clip, track: track, width: width,
                                       hasEdge: slice.hasLeadingEdge, showsGrip: showHandles)
                    if showHandles, width >= 56, tool == .pointer, slice.hasLeadingEdge {
                        gainHandle(clip, value: visible.gainDB).padding(.bottom, 2)
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if canResize && (slice.hasTrailingEdge || activeEdge == trailingEdge) {
                waveformEdgeHandle(trailingEdge, clip: clip, track: track, width: width,
                                   hasEdge: slice.hasTrailingEdge, showsGrip: showHandles)
            }
        }
        .overlay(alignment: .topLeading) { clipMarkerOverlay(visible, slice: slice) }
        .clipped()
        .opacity(silenced ? 0.48 : 1)
        .accessibilityLabel("\(clip.title)，\(formatTime(clip.position)) 開始")
        .contextMenu { clipContextMenu(clip, in: track) }
    }

    private func gainHandle(_ clip: TimelineClip, value: Double) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "speaker.wave.2").imageScale(.small)
            Text(String(format: "%+.1f dB", value)).monospacedDigit()
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(textStrong)
        .padding(.horizontal, 4)
        .frame(height: 17)
        .background(canvasColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 3))
        .contentShape(Rectangle())
        .help("拖曳調整方塊音量，向右或向上加大，向左或向下減小")
        .accessibilityLabel("拖曳調整方塊音量，\(String(format: "%+.1f dB", value))")
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("editor-surface"))
            .updating($gainDragActive) { _, active, _ in active = true }
            .onChanged { event in
                guard model.busy == nil else { return }
                gainPreview = ClipGainPreview(id: clip.id, db: draggedGain(clip, translation: event.translation))
            }
            .onEnded { event in
                gainPreview = nil
                model.setClipGainDB(draggedGain(clip, translation: event.translation), on: clip.id)
            })
    }

    private func draggedGain(_ clip: TimelineClip, translation: CGSize) -> Double {
        let delta = (translation.width - translation.height) * 0.18
        return min(18, max(-60, ((clip.gainDB + delta) * 10).rounded() / 10))
    }

    private func splitClip(_ clip: TimelineClip, in track: TrackLane, at time: Double) {
        guard model.busy == nil, time > clip.position, time < clip.finish else { return }
        let sourceTime = clip.start + (time - clip.position) * clip.rate
        let snapped = model.snappedTrimTime(clip.id, leading: false, sourceTime: sourceTime,
                                           snapTolerance: trimSnapTolerance) ?? sourceTime
        let end = clip.position + (snapped - clip.start) / clip.rate
        model.select(clip.id, track: track.id)
        model.seek(end > clip.position && end < clip.finish ? end : time)
        model.splitAtPlayhead()
    }

    @ViewBuilder
    private func firstBeatMarker(for clip: TimelineClip, slice: TimelineDrawingSlice) -> some View {
        if let beat = model.firstBeatTime(in: clip) {
            let x = beat * scale - slice.origin
            if x >= 0, x <= slice.width {
                VStack(spacing: 0) {
                    Image(systemName: "triangle.fill")
                        .font(.system(size: 6))
                        .rotationEffect(.degrees(180))
                    Rectangle().frame(width: 1)
                }
                .frame(width: 7)
                .foregroundStyle(.cyan.opacity(0.68))
                .offset(x: x - 3.5, y: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func clipMarkerOverlay(_ clip: TimelineClip, slice: TimelineDrawingSlice) -> some View {
        if let source = model.media(clip.source) {
            let marks = (source.sourceMarkers ?? []).compactMap { marker -> SessionMarker? in
                guard marker.time >= clip.start && marker.time < clip.end else { return nil }
                let time = (marker.time - clip.start) / clip.rate
                let x = time * scale - slice.offset
                guard x >= -94 && x <= slice.width else { return nil }
                return SessionMarker(id: marker.id, time: time, title: marker.title)
            }
            if !marks.isEmpty {
                ZStack(alignment: .topLeading) {
                    ForEach(marks) { marker in
                        Rectangle().fill(Color.cyan.opacity(0.5)).frame(width: 1, height: laneHeight - 12)
                            .offset(x: marker.time * scale - slice.offset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    TimelineMarkers(markers: marks, scale: scale, isSource: true, offset: -slice.offset,
                        onSelect: { model.seek(clip.position + $0.time) },
                        onRemove: { model.removeSourceMarker($0, from: source.id) })
                }
            }
        }
    }

    @ViewBuilder
    private func clipContextMenu(_ clip: TimelineClip, in track: TrackLane) -> some View {
        let partOfSelection = model.selectedClipIDs.contains(clip.id)
        let pair = partOfSelection && model.selectedClipIDs.count == 2
        let targets = partOfSelection ? model.selectedClipIDs : model.groupedClipIDs(containing: clip.id)
        let muted = !targets.isEmpty && model.session.tracks.lazy.flatMap(\.clips)
            .filter { targets.contains($0.id) }.allSatisfy(\.muted)
        if pair {
            Button("交錯淡出淡入…") {
                pairFadeOpen = true
            }
            .disabled(!model.canCrossfadeSelection || model.busy != nil)
            if model.canFadeSelectedEdges {
                Button("接點邊緣淡化…") { pairFadeOpen = true }
                    .disabled(model.busy != nil)
            }
            Divider()
        }
        Button("試聽方塊") { model.previewClip(clip.id) }
            .disabled(model.busy != nil)
        if showClipGainLine {
            Button("在播放頭新增音量點") {
                let time = clip.start + (model.playhead - clip.position) * clip.rate
                model.addClipGainPoint(to: clip.id, at: time,
                                       decibels: ClipGainEnvelope(clip.gainPoints ?? []).decibels(at: time))
            }
            .disabled(model.busy != nil || model.playhead < clip.position || model.playhead > clip.finish)
        }
        Button("在播放頭切開") {
            model.select(clip.id, track: track.id)
            model.splitAtPlayhead()
        }
        .disabled(model.busy != nil || model.playhead <= clip.position || model.playhead >= clip.finish)
        Button("重新分析段落", systemImage: "arrow.clockwise") {
            guard let source = model.media(clip.source), let bpm = source.bpm else { return }
            model.reanalyzeSource(source.id, bpm: bpm, firstBeat: source.firstBeat)
        }
        .disabled(model.busy != nil || model.media(clip.source)?.bpm == nil)
        Button("重新分析並切割", systemImage: "scissors") {
            model.reanalyzeAndRecut(clip.source, at: clip.id)
        }
        .disabled(model.busy != nil || model.media(clip.source)?.bpm == nil
                  || model.recutTarget(for: clip.source, at: clip.id) == nil)
        Button("還原成整首", systemImage: "arrow.uturn.backward") {
            model.restoreUncut(clip.source, at: clip.id)
        }
        .disabled(model.busy != nil || !model.canRestoreUncut(clip.source, at: clip.id))
        Button(AppText.label(muted ? "取消方塊靜音" : "方塊靜音")) { model.setClipMuted(!muted, on: targets) }
            .disabled(model.busy != nil || targets.isEmpty)
        Menu("群組") {
            Button("群組選取方塊", action: model.groupSelectedClips)
                .disabled(!partOfSelection || !model.canGroupSelectedClips)
            Button("選取整組") { model.select(clip.id, track: track.id) }
                .disabled(clip.clipGroup == nil)
            Button("解除群組") {
                if !partOfSelection { model.select(clip.id, track: track.id) }
                model.ungroupSelectedClips()
            }
            .disabled(partOfSelection ? !model.canUngroupSelectedClips : clip.clipGroup == nil)
        }
        .disabled(model.busy != nil)
        Divider()
        Button("剪下") {
            if !partOfSelection { model.select(clip.id, track: track.id) }
            model.cutClip()
        }
        .disabled(model.busy != nil)
        Button("複製") {
            if !partOfSelection { model.select(clip.id, track: track.id) }
            model.copyClip()
        }
        .disabled(model.busy != nil)
        Button("貼到播放頭") {
            model.select(nil, track: track.id)
            model.pasteClip()
        }
        .disabled(!model.canPaste || model.busy != nil)
        Button(AppText.label(targets.count > 1 ? "刪除所選方塊" : "刪除方塊"),
               role: .destructive) {
            if !partOfSelection { model.select(clip.id, track: track.id) }
            model.removeClip()
        }
        .disabled(model.busy != nil)
    }

    @ViewBuilder
    private func laneContextMenu(_ track: TrackLane) -> some View {
        Button("貼到播放頭") {
            model.select(nil, track: track.id)
            model.pasteClip()
        }
        .disabled(!model.canPaste || model.busy != nil)
        Button("在播放頭加時間軸標記", action: model.addSessionMarker)
            .disabled(model.busy != nil)
        Divider()
        trackContextMenu(track)
    }

    @ViewBuilder
    private func trackContextMenu(_ track: TrackLane) -> some View {
        Button(AppText.label(track.muted ? "取消音軌靜音" : "靜音音軌")) {
            model.editTrack(track.id) { $0.muted.toggle() }
        }
        .disabled(model.busy != nil)
        Button(AppText.label(track.solo ? "取消音軌 Solo" : "Solo 音軌")) {
            model.editTrack(track.id) { $0.solo.toggle() }
        }
        .disabled(model.busy != nil)
        Button("選取此音軌的方塊") { model.selectTrackClips(track.id) }
            .disabled(track.clips.isEmpty || model.busy != nil)
        Menu("群組") {
            Button("群組選取方塊", action: model.groupSelectedClips)
                .disabled(!model.canGroupSelectedClips)
            Button("解除群組", action: model.ungroupSelectedClips)
                .disabled(!model.canUngroupSelectedClips)
        }
        .disabled(model.busy != nil || model.selectedClipIDs.isEmpty)
        Divider()
        Button("重新命名音軌") {
            newTrackName = track.name
            pendingTrackRename = track.id
        }
        .disabled(model.busy != nil)
        Button("在下方新增音軌") { model.addTrack(below: track.id) }
            .disabled(model.busy != nil)
        Button("上移音軌") { model.moveTrack(track.id, by: -1) }
            .disabled(!model.canMoveTrack(track.id, by: -1) || model.busy != nil)
        Button("下移音軌") { model.moveTrack(track.id, by: 1) }
            .disabled(!model.canMoveTrack(track.id, by: 1) || model.busy != nil)
        Button("移除音軌", role: .destructive) {
            if track.clips.isEmpty { model.removeTrack(track.id) }
            else { pendingTrackRemoval = track.id }
        }
        .disabled(model.session.tracks.count <= 1 || model.busy != nil)
    }

    private func handle(_ edge: ClipEdge, clip: TimelineClip) -> some View {
        edgeIcon(edge, width: 15)
            .contentShape(Rectangle())
            .help(edge.title)
            .accessibilityLabel(edge.title)
            .gesture(edgeDrag(edge, clip: clip))
    }

    private func waveformEdgeHandle(_ edge: ClipEdge, clip: TimelineClip, track: TrackLane, width: Double,
                                    hasEdge: Bool, showsGrip: Bool) -> some View {
        let hitWidth = min(16, width / 3)
        return Color.clear
            .frame(width: hitWidth, height: laneHeight - 12 - 22)
            .overlay(alignment: .bottom) {
                edgeIcon(edge, width: hitWidth)
                    .padding(.bottom, 2)
                    .opacity(hasEdge && showsGrip && hitWidth >= 10 ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .help(edge.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(edge.title)
            .accessibilityHidden(!hasEdge)
            .gesture(edgeDrag(edge, clip: clip, selectingIn: track.id).exclusively(
                before: TapGesture().onEnded { selectBlock(clip, in: track) }))
    }

    private func edgeIcon(_ edge: ClipEdge, width: Double) -> some View {
        Image(systemName: edge.icon)
            .font(.system(size: 10, weight: .bold))
            .rotationEffect(.degrees(edge == .fadeOut ? 90 : 0))
            .foregroundStyle(edge.isFade || edge.isStretch ? accent : textStrong)
            .frame(width: width, height: 17)
            .background(canvasColor.opacity(0.94), in: RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.25)) }
    }

    private func edgeDrag(_ edge: ClipEdge, clip: TimelineClip, selectingIn track: UUID? = nil) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("editor-surface"))
            .updating($edgeDragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard model.busy == nil else { return }
                if let track, !model.selectedClipIDs.contains(clip.id) {
                    guard case .replace = mouseSelectionMode else { return }
                    model.select(clip.id, track: track)
                }
                edgePreview = edgeAdjustment(edge, clip: clip, delta: value.translation.width / scale)
            }
            .onEnded { value in
                edgePreview = nil
                guard model.busy == nil, track == nil || model.selectedClipIDs.contains(clip.id) else { return }
                let adjustment = edgeAdjustment(edge, clip: clip, delta: value.translation.width / scale)
                switch edge {
                case .fadeIn: model.editClip(clip.id) { $0.fadeIn = adjustment.seconds }
                case .fadeOut: model.editClip(clip.id) { $0.fadeOut = adjustment.seconds }
                case .trimStart, .trimEnd:
                    model.trimClip(clip.id, leading: edge == .trimStart,
                                   sourceTime: adjustment.seconds, preservePlacement: true)
                case .stretchStart, .stretchEnd:
                    model.stretchClip(clip.id, rate: adjustment.rate, position: adjustment.position)
                }
            }
    }

    private func edgeAdjustment(_ edge: ClipEdge, clip: TimelineClip, delta: Double) -> ClipEdgePreview {
        var preview = ClipEdgePreview(id: clip.id, edge: edge, seconds: 0,
                                     rate: clip.rate, position: clip.position)
        switch edge {
        case .fadeIn: preview.seconds = min(clip.duration, max(0, clip.fadeIn + delta))
        case .fadeOut: preview.seconds = min(clip.duration, max(0, clip.fadeOut - delta))
        case .trimStart, .trimEnd:
            let leading = edge == .trimStart
            let sourceEdge = leading ? clip.start : clip.end
            preview.seconds = model.snappedTrimTime(clip.id, leading: leading, sourceTime: sourceEdge + delta * clip.rate,
                                                    snapTolerance: trimSnapTolerance)
                ?? sourceEdge
            if leading { preview.position = max(0, clip.position + (preview.seconds - clip.start) / clip.rate) }
        case .stretchStart, .stretchEnd:
            let leading = edge == .stretchStart
            let sourceLength = clip.end - clip.start
            let maxLength = leading ? min(clip.finish, sourceLength * 2) : sourceLength * 2
            let proposed = clip.duration + (leading ? -delta : delta)
            let duration = min(maxLength, max(sourceLength / 2, proposed))
            if duration > 0 {
                preview.rate = sourceLength / duration
                if leading { preview.position = max(0, clip.finish - duration) }
            }
        }
        return preview
    }

    private func adjustedClip(_ clip: TimelineClip) -> TimelineClip {
        var visible = clip
        if let gainPreview, gainPreview.id == clip.id { visible.gainDB = gainPreview.db }
        guard let preview = edgePreview, preview.id == clip.id else { return visible }
        switch preview.edge {
        case .fadeIn: visible.fadeIn = preview.seconds
        case .fadeOut: visible.fadeOut = preview.seconds
        case .trimStart:
            visible.start = preview.seconds
            visible.position = preview.position
        case .trimEnd: visible.end = preview.seconds
        case .stretchStart, .stretchEnd:
            visible.rate = preview.rate
            visible.position = preview.position
        }
        return visible
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("調整").font(.system(size: 15, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if model.selectedClipIDs.count > 1 {
                        groupControls
                    }
                    if let track = model.selectedTrack {
                        InspectorDisclosure(.track) { trackControls(track) }
                    }
                    if model.selectedClipIDs.count == 1, let clip = model.selectedClip {
                        clipControls(clip)
                    } else if model.selectedClipIDs.isEmpty {
                        Text("可從空白處拖曳框選多個方塊。")
                            .font(.system(size: 12)).foregroundStyle(textSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if timingAlertsEnabled, let track = model.selectedTrack {
                        let warnings = model.timingWarnings(in: track)
                        if !warnings.isEmpty {
                            InspectorDisclosure(.timingWarnings) { timingWarnings(warnings, on: track.id) }
                        }
                    }
                }
                .padding(.bottom, 5)
            }
        }
        .padding(14)
        .background(panelColor)
    }

    private var groupControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("已選取 \(model.selectedClipIDs.count) 個方塊")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
            if let overlap = model.crossfadeSelectionWindow {
                InspectorDisclosure(.crossfade) {
                    HStack(spacing: 5) {
                        groupNumber("淡化時間", value: $groupOverlapMS, unit: "ms")
                        Spacer(minLength: 2)
                        Button("套用") {
                            groupOverlapMS = min(groupOverlapMS, overlap.availableDuration * 1000)
                            model.crossfadeSelection(seconds: groupOverlapMS / 1000)
                        }
                        .buttonStyle(EditorButton(primary: true))
                        .disabled(!groupOverlapMS.isFinite || groupOverlapMS < 0)
                        .accessibilityLabel("套用交錯淡出淡入")
                        .help("在接點淡化，兩個方塊維持原位")
                    }
                }
            } else if model.canFadeSelectedEdges {
                InspectorDisclosure(.crossfade, label: "邊緣淡化") {
                    Text("兩段未重疊，可在原位淡出與淡入。")
                        .foregroundStyle(textSoft)
                    HStack(spacing: 5) {
                        groupNumber("淡化時間", value: $groupOverlapMS, unit: "ms")
                        Spacer(minLength: 2)
                        Button("邊緣淡化") { model.fadeSelectedEdges(seconds: groupOverlapMS / 1000) }
                            .buttonStyle(EditorButton())
                            .disabled(!groupOverlapMS.isFinite || groupOverlapMS < 0)
                            .help("前段淡出、後段淡入，保留原本留白")
                    }
                }
            }
            if Set(model.selectedClips.map(\.source)).count > 1 {
                InspectorDisclosure(.tempoSync) { tempoSyncControls }
            }
            InspectorDisclosure(.fades) {
                groupFade("淡入", value: $groupFadeInMS) { model.setSelectedFades(fadeIn: $0 / 1000) }
                groupFade("淡出", value: $groupFadeOutMS) { model.setSelectedFades(fadeOut: $0 / 1000) }
            }
            InspectorDisclosure(.playback) {
                Toggle("鎖定音高（Key）", isOn: $groupPitchLock).toggleStyle(.checkbox)
                HStack(spacing: 5) {
                    groupNumber("速度", value: $groupRatePercent, unit: "%")
                    Spacer(minLength: 2)
                    Button("套用速度") {
                        model.setSelectedPlayback(rate: groupRatePercent / 100, preservePitch: groupPitchLock)
                    }
                    .disabled(!(50...200).contains(groupRatePercent))
                }
                Button("重置速度", systemImage: "arrow.counterclockwise") {
                    groupRatePercent = 100
                    if model.selectedClips.contains(where: { $0.rate != 1 }) { model.setSelectedPlayback(rate: 1) }
                }
                .disabled(groupRatePercent == 100 && model.selectedClips.allSatisfy { $0.rate == 1 })
                .help("回到原速 100%，保留音高鎖定設定")
            }
            Button("移除所選方塊", systemImage: "trash", role: .destructive, action: model.removeClip)
                .buttonStyle(EditorButton())
        }
        .font(.system(size: 11))
        .disabled(model.busy != nil)
    }

    private var pairFadeEditor: some View {
        let window = model.crossfadeSelectionWindow
        let title = window == nil ? "接點邊緣淡化" : "交錯淡出淡入"
        return VStack(alignment: .leading, spacing: 16) {
            Text(AppText.label(title)).font(.title3.weight(.semibold))
            if let window {
                Text(window.usesSourceHandles
                     ? "使用切點旁的原音交接，兩個方塊保持原位。"
                     : "在兩段重疊的範圍內交接，兩個方塊保持原位。")
                    .foregroundStyle(.secondary)
                Text("可用 \(Int((window.availableDuration * 1000).rounded())) ms")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("前段淡出、後段淡入，保留原本的間隔。")
                    .foregroundStyle(.secondary)
            }
            groupNumber("淡化時間", value: $groupOverlapMS, unit: "ms")
            HStack {
                Spacer()
                Button("取消") { pairFadeOpen = false }
                    .keyboardShortcut(.cancelAction)
                Button("套用") {
                    if let window {
                        groupOverlapMS = min(groupOverlapMS, window.availableDuration * 1000)
                        model.crossfadeSelection(seconds: groupOverlapMS / 1000)
                    } else {
                        model.fadeSelectedEdges(seconds: groupOverlapMS / 1000)
                    }
                    pairFadeOpen = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy != nil || !groupOverlapMS.isFinite || groupOverlapMS < 0)
            }
        }
        .padding(22)
        .frame(width: 335)
    }

    @ViewBuilder
    private var tempoSyncControls: some View {
        let clips = model.selectedClips
        VStack(alignment: .leading, spacing: 6) {
            if clips.allSatisfy({ model.effectiveBPM(for: $0) != nil }) {
                Picker("基準片段", selection: $tempoReferenceClip) {
                    ForEach(clips) { clip in
                        let rate = model.effectiveBPM(for: clip) ?? 0
                        Text("\(clip.title) · \(String(format: "%.2f", rate)) BPM")
                            .tag(Optional(clip.id))
                    }
                }
                .help("以基準片段目前的 BPM 為準")
                Button("同步所選 BPM") {
                    if let tempoReferenceClip { model.syncSelectedTempo(to: tempoReferenceClip) }
                }
                .buttonStyle(EditorButton())
                .disabled(tempoReferenceClip == nil)
                .help("調整其他片段的播放速度，保留各自的起點和音高鎖定選擇")
                if clips.count == 2, Set(clips.map(\.source)).count == 2 {
                    Button("同步並疊齊第一拍") {
                        if let tempoReferenceClip {
                            model.syncSelectedTempo(to: tempoReferenceClip, alignFirstBeat: true)
                        }
                    }
                    .buttonStyle(EditorButton(primary: true))
                    .disabled(tempoReferenceClip == nil)
                    .help("移動另一首歌，讓兩個方塊的第一拍在時間軸上疊齊")
                }
            } else {
                Text("先校正選取歌曲的拍速，再同步。")
                    .foregroundStyle(textSoft)
            }
        }
    }

    private func groupFade(_ label: String, value: Binding<Double>, apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 5) {
            groupNumber(label, value: value, unit: "ms")
            Spacer(minLength: 2)
            Button("套用\(label)") { apply(value.wrappedValue) }
                .disabled(!value.wrappedValue.isFinite || value.wrappedValue < 0)
        }
    }

    private func groupNumber(_ label: String, value: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(textSoft)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 58)
            Text(unit).foregroundStyle(textSoft)
        }
    }

    private func refreshGroupFields() {
        let selected = model.selectedClips
        tempoReferenceClip = model.clipID ?? selected.first?.id
        guard selected.count > 1, let first = selected.min(by: { $0.position < $1.position }) else { return }
        groupFadeInMS = first.fadeIn * 1000
        groupFadeOutMS = first.fadeOut * 1000
        groupRatePercent = first.rate * 100
        groupPitchLock = first.preservePitch
        groupOverlapMS = 250
        if let overlap = model.crossfadeSelectionWindow {
            let lane = model.session.tracks.first { $0.id == overlap.incomingTrackID }
            let current = lane.flatMap { track in model.crossfadeWindows(in: track).first { $0.id == overlap.id } }
            groupOverlapMS = (current?.duration ?? min(0.25, overlap.availableDuration)) * 1000
        }
    }

    private func timingWarnings(_ warnings: [TimingWarning], on trackID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("同曲接點偏移 \(warnings.count) 處", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
            ForEach(warnings) { warning in
                let time = formatTime(warning.time, precise: true)
                let offset = timingOffset(warning.offsetMilliseconds)
                Button {
                    revealTimingWarning(warning, on: trackID)
                } label: {
                    HStack {
                        Text(time)
                        Spacer(minLength: 6)
                        Text(offset)
                        Image(systemName: "location")
                    }
                    .contentShape(Rectangle())
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .buttonStyle(.plain)
                .help("定位到接點。正數代表落後，負數代表提早。")
            }
        }
    }

    private func revealTimingWarning(_ warning: TimingWarning, on trackID: UUID) {
        model.select(warning.incomingClipID, track: trackID)
        model.seek(warning.time)
        timelineFocus = TimelineFocus(time: warning.time)
    }

    private var activeTimingNotices: [TimingNotice] {
        guard timingAlertsEnabled else { return [] }
        return model.session.tracks.flatMap { track in
            model.timingWarnings(in: track).map { TimingNotice(track: track.id, warning: $0) }
        }
    }

    private func updateTimingNotices(_ notices: [TimingNotice]) {
        if let current = timingNotice {
            timingNotice = notices.first { $0.warning.id == current.warning.id }
        }
        if let introduced = notices.first(where: { !seenTimingWarnings.contains($0.warning.id) }) {
            timingNotice = introduced
        }
        seenTimingWarnings = Set(notices.map(\.warning.id))
    }

    private func timingToast(_ notice: TimingNotice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("同曲接點疑似跑拍").font(.system(size: 12, weight: .semibold))
                Text("\(formatTime(notice.warning.time, precise: true))　\(timingOffset(notice.warning.offsetMilliseconds))")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(textSoft)
            }
            Button("定位") {
                revealTimingWarning(notice.warning, on: notice.track)
                timingNotice = nil
            }
            .buttonStyle(EditorButton())
            Button {
                timingNotice = nil
            } label: {
                Image(systemName: "xmark").frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉跑拍提示")
        }
        .padding(9)
        .background(panelColor, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.55)) }
        .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
    }

    private func trackControls(_ track: TrackLane) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("音軌名稱", text: Binding(
                get: { model.session.tracks.first(where: { $0.id == track.id })?.name ?? track.name },
                set: { title in
                    guard let current = model.session.tracks.first(where: { $0.id == track.id }),
                          title != current.name else { return }
                    model.editTrack(track.id) { $0.name = title }
                }
            )).textFieldStyle(.roundedBorder)
            Toggle("自動接續", isOn: Binding(
                get: { model.session.tracks.first(where: { $0.id == track.id })?.automatic ?? track.automatic },
                set: { enabled in model.editTrack(track.id) { $0.automatic = enabled } }
            )).toggleStyle(.checkbox)
            .help("開啟會把同軌方塊排在一起。新音軌預設自由放置，直接拖到指定時間就會保留空拍。")
            Toggle("同曲鎖拍", isOn: Binding(
                get: { model.session.tracks.first(where: { $0.id == track.id })?.beatLocked ?? track.beatLocked },
                set: { enabled in model.setBeatLock(on: track.id, enabled: enabled) }
            )).toggleStyle(.checkbox)
            .help("同一首歌共用原曲拍格。自由放置時按 S 開啟吸附即可對齊。")
            parameterSlider("音量", value: track.volume, range: 0...1.5, unit: "%", multiplier: 100) { value in
                model.editTrack(track.id) { $0.volume = value }
            }
        }
        .font(.system(size: 12))
    }

    private func clipControls(_ clip: TimelineClip) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            InspectorDisclosure(.clip) {
                TextField("段落名稱", text: Binding(
                    get: { model.selectedClip?.title ?? clip.title },
                    set: { title in model.editClip(clip.id) { $0.title = title } }
                )).textFieldStyle(.roundedBorder)
                parameterSlider("方塊音量", value: clip.gainDB, range: -60...18, unit: "dB", multiplier: 1) { value in
                    model.setClipGainDB(value, on: clip.id)
                }
            }
            InspectorDisclosure(.playback) {
                if let bpm = model.effectiveBPM(for: clip), let original = model.media(clip.source)?.bpm {
                    HStack {
                        Text("播放速度 BPM").foregroundStyle(textSoft)
                        Spacer(minLength: 4)
                        DJTempoField(bpm: bpm, range: (original * 0.5)...(original * 2), tint: accent,
                                     font: .system(size: 12, weight: .semibold, design: .monospaced)) {
                            model.setClipBPM($0, on: clip.id)
                        }
                        .frame(width: 62, height: 23)
                        .id(clip.id)
                    }
                }
                parameterSlider("速度", value: clip.rate, range: 0.5...2, unit: "%", multiplier: 100,
                                reset: (enabled: clip.rate != 1, action: { model.setSelectedPlayback(rate: 1) })) { value in
                    model.setSelectedPlayback(rate: value)
                }
                Toggle("鎖定音高（Key）", isOn: Binding(
                    get: { model.selectedClip?.preservePitch ?? clip.preservePitch },
                    set: { model.setSelectedPlayback(preservePitch: $0) }
                ))
                .toggleStyle(.checkbox)
                .help("開啟時變速會維持音高。關閉時音高會隨速度升降。")
                if let source = model.media(clip.source) {
                    Button("校正拍格", systemImage: "metronome") { clipGridOpen.toggle() }
                        .popover(isPresented: $clipGridOpen, arrowEdge: .leading) {
                            BeatGridControls(model: model, source: source).id(source.id)
                        }
                }
            }
            InspectorDisclosure(.stems) { stemControls(clip) }
            InspectorDisclosure(.outEffects) { clipOutControls(clip) }
            InspectorDisclosure(.clipTime) {
                timeField("來源起點", clip: clip, key: \.start)
                timeField("來源終點", clip: clip, key: \.end)
                if model.selectedTrack?.automatic == false {
                    timeField("時間軸位置", clip: clip, key: \.position)
                }
                HStack {
                    Text("長度")
                    Spacer()
                    Text(formatTime(clip.duration, precise: true)).monospacedDigit()
                }
                .foregroundStyle(textSoft)
            }
            if model.media(clip.source)?.bpm != nil {
                eightCountPicker(clip)
            }
            InspectorDisclosure(.beatEditing) {
                if model.media(clip.source)?.bpm != nil {
                    Picker("拍數", selection: $beats) {
                        Text("4 拍").tag(4)
                        Text("1 個八拍").tag(8)
                        Text("2 個八拍").tag(16)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    HStack {
                        Button("保留前段") { model.trimSelection(toBeats: beats) }
                            .help("從段落開頭保留選取的拍數")
                        Button("按拍數切開") { model.splitSelection(afterBeats: beats) }
                    }
                }
                HStack(spacing: 5) {
                    Button("在播放頭切開", systemImage: "scissors", action: model.splitAtPlayhead)
                    Menu("裁至播放頭") {
                        Button("將開頭裁到播放頭") { trimToPlayhead(clip, leading: true) }
                        Button("將結尾裁到播放頭") { trimToPlayhead(clip, leading: false) }
                    }
                    .fixedSize()
                }
                .disabled(model.playhead <= clip.position || model.playhead >= clip.finish)
            }
            InspectorDisclosure(.fades) {
                parameterSlider("淡入", value: clip.fadeIn, range: 0...fadeSliderLimit(clip.fadeIn, clip: clip),
                                unit: "ms", multiplier: 1000) { value in
                    model.editClip(clip.id) { $0.fadeIn = value }
                }
                parameterSlider("淡出", value: clip.fadeOut, range: 0...fadeSliderLimit(clip.fadeOut, clip: clip),
                                unit: "ms", multiplier: 1000) { value in
                    model.editClip(clip.id) { $0.fadeOut = value }
                }
            }
            if let track = model.selectedTrack,
               let fade = model.crossfadePreview(on: track.id, incoming: clip.id, seconds: 0),
               fade.availableDuration > 0 {
                let current = model.crossfadeWindows(in: track).first(where: { $0.id == clip.id })?.duration ?? 0
                InspectorDisclosure(.crossfade) {
                    parameterSlider("與前段交叉淡化", value: current, range: 0...fade.availableDuration,
                                    unit: "ms", multiplier: 1000) { value in
                        model.resizeCrossfade(on: track.id, incoming: clip.id, seconds: value)
                    }
                }
            }
            Button("移除方塊", systemImage: "trash", role: .destructive, action: model.removeClip)
                .buttonStyle(EditorButton())
        }
        .font(.system(size: 12))
        .disabled(model.busy != nil)
    }

    private func trimToPlayhead(_ clip: TimelineClip, leading: Bool) {
        guard model.playhead > clip.position, model.playhead < clip.finish else { return }
        let sourceTime = clip.start + (model.playhead - clip.position) * clip.rate
        model.trimClip(clip.id, leading: leading, sourceTime: sourceTime, preservePlacement: true)
    }

    private func stemControls(_ clip: TimelineClip) -> some View {
        let available = model.hasStems(for: clip)
        let active = model.activeStems(for: clip)
        return VStack(alignment: .leading, spacing: 6) {
            if clip.stemSelection != nil || !available {
                HStack {
                    Spacer(minLength: 2)
                    if clip.stemSelection != nil {
                        Button("回到原曲") { model.restoreOriginalStems(on: clip.id) }
                    }
                    if !available {
                        Button("讀取 Stem") { model.prepareStems(for: clip.id) }
                            .help("在本機分離原曲，供這首歌的各個片段使用。內建模型限非商業使用。")
                    }
                }
            }
            if let progress = model.stemProgress, progress.sourceID == clip.source {
                stemPreparation(progress)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                ForEach(StemPart.allCases, id: \.self) { part in
                    Button {
                        model.toggleStem(part, on: clip.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: active.contains(part) ? "checkmark.circle.fill" : "circle")
                                .imageScale(.small)
                            Text(AppText.label(stemTitle(part))).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .padding(.horizontal, 6)
                        .foregroundStyle(active.contains(part) ? accent : textSoft)
                        .background(trackColor, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active.contains(part) ? .isSelected : [])
                    .help(AppText.label(available ? "切換聲部。右鍵可單獨試聽。" : "第一次使用會先分離原曲"))
                    .contextMenu {
                        Button("只聽\(AppText.label(stemTitle(part)))") { model.isolateStem(part, on: clip.id) }
                    }
                }
            }
        }
        .font(.system(size: 11))
    }

    private func stemPreparation(_ progress: StemPreparationProgress) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(AppText.label(progress.stageText)).lineLimit(1)
                Spacer(minLength: 2)
                if let fraction = progress.fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
            }
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .tint(accent)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(textSoft)
        .accessibilityElement(children: .combine)
    }

    private func stemTitle(_ part: StemPart) -> String {
        switch part {
        case .vocals: "人聲"
        case .melody: "旋律／伴奏"
        case .bass: "Bass"
        case .drums: "鼓聲"
        }
    }

    private func clipOutControls(_ clip: TimelineClip) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ClipOutControls(clip: clip, onSelect: {
                model.setClipOutPreset($0, on: clip.id, enable: clip.isOutEffectEnabled)
            }, onToggle: {
                model.setClipOutEnabled($0, on: clip.id)
            }, onDivision: {
                model.setClipOutBeatDivision($0, on: clip.id)
            }, onMix: {
                model.setClipOutStrength($0, on: clip.id)
            })
            .id(clip.id)
            if clip.outPreset != nil {
                effectRoutingControls(clip)
            }
        }
    }

    private func effectRoutingControls(_ clip: TimelineClip) -> some View {
        let allParts = Set(StemPart.allCases)
        let route = clip.outEffectRoute ?? allParts
        let hasStems = model.hasStems(for: clip)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("效果路由", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 2)
                if route.isEmpty || route == allParts {
                    Text(AppText.label(route.isEmpty ? "全乾聲" : "全曲"))
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(textSoft)
            HStack(spacing: 4) {
                effectRouteButton("鼓聲", part: .drums, route: route, clipID: clip.id)
                effectRouteButton("Bass", part: .bass, route: route, clipID: clip.id)
                effectRouteButton("旋律", part: .melody, route: route, clipID: clip.id)
                effectRouteButton("人聲", part: .vocals, route: route, clipID: clip.id)
            }
            if !hasStems {
                Text("自訂路由首次使用會先分離四聲部。")
                    .font(.system(size: 10))
                    .foregroundStyle(textSoft)
            }
        }
        .help("亮起的聲部套用片尾效果，其餘聲部保留乾聲")
    }

    private func effectRouteButton(_ title: String, part: StemPart, route: Set<StemPart>, clipID: UUID) -> some View {
        let routed = route.contains(part)
        return Button {
            var nextRoute = route
            if routed { nextRoute.remove(part) } else { nextRoute.insert(part) }
            model.setClipOutEffectRoute(nextRoute, on: clipID)
        } label: {
            Text(AppText.label(title))
                .font(.system(size: 10, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .foregroundStyle(routed ? accent : textSoft)
                .background(routed ? accent.opacity(0.13) : trackColor,
                            in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(routed ? accent.opacity(0.5) : edge)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("效果路由：\(AppText.label(stemTitle(part)))")
        .accessibilityAddTraits(routed ? .isSelected : [])
        .help(routed ? AppText.format("讓%@保留乾聲", AppText.label(stemTitle(part)))
                     : AppText.format("將片尾效果套用到%@", AppText.label(stemTitle(part))))
    }

    @ViewBuilder
    private func eightCountPicker(_ clip: TimelineClip) -> some View {
        let slices = model.eightCountSlices(for: clip)
        if !slices.isEmpty {
            let remainder = trailingEightCountRemainder(for: clip, slices: slices)
            let visibleSlices = slices.filter { $0.index != remainder?.index }
            let retainsRemainder = selectedEightCounts.contains(8) && remainder != nil
            let fullCounts = visibleSlices.prefix { !$0.isPartial }.count
            InspectorDisclosure(.eightCounts) {
                HStack(spacing: 4) {
                    ForEach(EightCountPrefix.allCases, id: \.self) { prefix in
                        eightCountPrefixButton(prefix,
                                               available: prefix == .half ? halfEightCountFits(clip) : fullCounts >= prefix.rawValue)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 29, maximum: 44), spacing: 6)],
                          alignment: .leading, spacing: 6) {
                    ForEach(visibleSlices) { slice in
                        let selected = selectedEightCounts.contains(slice.index)
                        let label = slice.isPartial ? "\(slice.index)尾" : "\(slice.index)"
                        let displayedEnd = slice.index == 8 ? remainder?.end ?? slice.end : slice.end
                        Button {
                            selectedHalfEightCount = false
                            if selected { selectedEightCounts.remove(slice.index) }
                            else { selectedEightCounts.insert(slice.index) }
                        } label: {
                            Text(label)
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: 29)
                                .foregroundStyle(selected ? BeatBlocksPalette.onAccent : textStrong)
                                .background(selected ? accent : trackColor, in: RoundedRectangle(cornerRadius: 5))
                                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(edge) }
                        }
                        .buttonStyle(.plain)
                        .help("\(formatTime(slice.start, precise: true)) – \(formatTime(displayedEnd, precise: true))")
                        .accessibilityLabel(slice.isPartial ? "第 \(slice.index) 段尾拍" : "第 \(slice.index) 個八拍")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                HStack {
                    Button("保留所選", action: {
                        if selectedHalfEightCount {
                            model.trimSelection(toBeats: 4)
                        } else {
                            var indexes = selectedEightCounts
                            if retainsRemainder, let remainder { indexes.insert(remainder.index) }
                            model.keepEightCounts(indexes)
                        }
                        clearEightCountSelection()
                    })
                    .buttonStyle(EditorButton(primary: true))
                    .disabled(selectedEightCounts.isEmpty && !selectedHalfEightCount)
                    if !selectedEightCounts.isEmpty || selectedHalfEightCount {
                        Button("清除", action: clearEightCountSelection)
                    }
                }
            }
        }
    }

    private func eightCountPrefixButton(_ prefix: EightCountPrefix, available: Bool) -> some View {
        let indexes = prefix == .half ? Set<Int>() : Set(1...prefix.rawValue)
        let selected = prefix == .half ? selectedHalfEightCount : selectedEightCounts == indexes
        let title = prefix == .half ? AppText.label("選取前 4 拍") : AppText.format("選取前 %lld 個八拍", prefix.rawValue)
        return Button {
            selectedHalfEightCount = prefix == .half
            selectedEightCounts = indexes
        } label: {
            Text(verbatim: prefix.label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(minWidth: 22, minHeight: 22)
                .foregroundStyle(selected ? BeatBlocksPalette.onAccent : textStrong)
                .background(selected ? accent : trackColor, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0.45)
        .disabled(!available)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }

    private func clearEightCountSelection() {
        selectedEightCounts.removeAll()
        selectedHalfEightCount = false
    }

    private func halfEightCountFits(_ clip: TimelineClip) -> Bool {
        guard let source = model.media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0 else { return false }
        let interval = 60 / bpm
        let phase = max(0, ceil((clip.start - source.firstBeat - min(0.070, interval / 4)) / interval))
        let end = source.firstBeat + (phase + 4) * interval
        return end - clip.start >= 0.020 && end <= clip.end + 0.000_001
    }

    private func trailingEightCountRemainder(for clip: TimelineClip, slices: [EightCountSlice]) -> EightCountSlice? {
        guard clip.analyzedRange?.matches(clip) == true, let source = model.media(clip.source),
              abs(clip.end - source.duration) < 0.000_001, let bpm = source.bpm, bpm.isFinite, bpm > 0,
              let last = slices.last, last.index == 9, last.isPartial,
              last.end - last.start <= 4 * 60 / bpm else { return nil }
        return last
    }

    private func fadeSliderLimit(_ fade: Double, clip: TimelineClip) -> Double {
        max(0.02, fade, min(2, clip.duration))
    }

    private func timeField(_ label: String, clip: TimelineClip,
                           key: WritableKeyPath<TimelineClip, Double>) -> some View {
        HStack {
            Text(AppText.label(label)).foregroundStyle(textSoft)
            Spacer()
            TextField(AppText.label(label), value: Binding(
                get: { model.selectedClip?[keyPath: key] ?? clip[keyPath: key] },
                set: { value in
                    if value.isFinite { model.editClip(clip.id) { $0[keyPath: key] = value } }
                }
            ), format: .number.precision(.fractionLength(3)))
            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            .frame(width: 79)
            Text("秒").foregroundStyle(textSoft)
        }
    }

    private func parameterSlider(_ title: String, value: Double, range: ClosedRange<Double>,
                                 unit: String, multiplier: Double,
                                 reset: (enabled: Bool, action: () -> Void)? = nil,
                                 setter: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(AppText.label(title))
                Spacer()
                Text("\(Int((value * multiplier).rounded())) \(unit)").monospacedDigit()
                if let reset {
                    Button("重置", systemImage: "arrow.counterclockwise", action: reset.action)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(!reset.enabled)
                        .accessibilityLabel("重置速度")
                        .help("回到原速 100%，保留音高鎖定設定")
                }
            }
            .foregroundStyle(textSoft)
            Slider(value: Binding(get: { value }, set: setter), in: range)
                .accessibilityLabel(AppText.label(title))
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let progress = model.stemProgress {
                stemPreparation(progress).frame(width: 154)
                Text(progress.sourceName).lineLimit(1)
            } else if let busy = model.busy {
                ProgressView().controlSize(.small).tint(accent)
                Text(AppText.label(busy))
            } else {
                Circle().fill(accent).frame(width: 5, height: 5).accessibilityHidden(true)
                Text(AppText.label(model.status)).lineLimit(1)
            }
            Spacer()
            Text("混音長度  \(formatTime(model.playbackDuration, precise: true))")
                .monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(textSoft)
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(panelColor)
    }
}

enum InspectorSection: String, CaseIterable {
    case track, clip, playback, stems, outEffects, clipTime, eightCounts, beatEditing
    case fades, crossfade, tempoSync, timingWarnings

    var title: String {
        switch self {
        case .track: "音軌"
        case .clip: "段落"
        case .playback: "速度與拍格"
        case .stems: "Stem"
        case .outEffects: "片尾效果與路由"
        case .clipTime: "片段時間"
        case .eightCounts: "八拍選段"
        case .beatEditing: "拍數與裁切"
        case .fades: "淡入淡出"
        case .crossfade: "交錯淡出淡入"
        case .tempoSync: "同步 BPM"
        case .timingWarnings: "跑拍提醒"
        }
    }
}

private enum EightCountPrefix: Int, CaseIterable {
    case half = 0, one = 1, two = 2, four = 4, eight = 8

    var label: String {
        switch self {
        case .half: "1/2"
        case .one: "1"
        case .two: "12"
        case .four: "1234"
        case .eight: "12345678"
        }
    }
}

private struct InspectorDisclosure<Content: View>: View {
    let section: InspectorSection
    let label: LocalizedStringKey
    let content: Content
    @AppStorage("beatblocks.hiddenInspectorSections") private var hiddenSections = ""
    @State private var expanded: Bool

    init(_ section: InspectorSection, label: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.section = section
        self.label = label ?? LocalizedStringKey(section.title)
        self.content = content()
        _expanded = State(initialValue: section != .clipTime && section != .beatEditing)
    }

    var body: some View {
        if !hiddenSections.split(separator: ",").contains(Substring(section.rawValue)) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 7) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 5)
            } label: {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(textSoft)
            }
        }
    }
}

private enum WorkspaceMode: Hashable { case source, multitrack, arrangement }

private struct TimingNotice: Equatable {
    let track: UUID
    let warning: TimingWarning

    static func == (lhs: TimingNotice, rhs: TimingNotice) -> Bool {
        lhs.track == rhs.track && lhs.warning.id == rhs.warning.id && lhs.warning.time == rhs.warning.time
            && lhs.warning.offsetMilliseconds == rhs.warning.offsetMilliseconds
    }
}

enum TimelineTool: String, CaseIterable {
    case pointer = "v"
    case razor = "r"
    case stretch = "q"
    case marquee = "b"

    var title: String {
        switch self {
        case .pointer: "指標"
        case .razor: "切刀"
        case .stretch: "拉伸"
        case .marquee: "框選"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: "cursorarrow"
        case .razor: "scissors"
        case .stretch: "arrow.left.and.right"
        case .marquee: "rectangle.dashed"
        }
    }

    var help: String {
        switch self {
        case .pointer: "選取、拖曳或裁切方塊"
        case .razor: "點方塊切開，S 開啟時可吸附到拍點"
        case .stretch: "拖曳方塊兩端變速"
        case .marquee: "按住拖曳，跨軌框選多個方塊"
        }
    }
}

private struct DragPreview {
    let title: String
    let point: CGPoint
    let destination: DropDestination?
}

private struct DropDestination {
    let track: UUID
    let pointerTime: Double
    let placements: [TimelineClipPlacement]
    let guide: TimelineSnapGuide?
}

private struct MarqueeSelection {
    let frame: CGRect
    let ids: Set<UUID>
    let mode: ClipSelectionMode
}

private enum TimelineDragKind {
    case song, segment, clip
}

private struct TimelineDrawableClip: Identifiable {
    let original: TimelineClip
    let visible: TimelineClip
    let slice: TimelineDrawingSlice
    var id: UUID { original.id }
}

private struct TimelineDrawingSlice {
    let origin: Double
    let width: Double
    let offset: Double
    let fullWidth: Double

    init?(start: Double, width: Double, plot: ClosedRange<Double>) {
        guard start.isFinite, width.isFinite, width > 0 else { return nil }
        let origin = max(start, plot.lowerBound)
        let end = min(start + width, plot.upperBound)
        guard end > origin else { return nil }
        self.origin = origin
        self.width = end - origin
        offset = origin - start
        fullWidth = width
    }

    var hasLeadingEdge: Bool { offset == 0 }
    var hasTrailingEdge: Bool { offset + width >= fullWidth - 0.0001 }
    var fractions: ClosedRange<Double> { offset / fullWidth...min(1, (offset + width) / fullWidth) }

    var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: hasLeadingEdge ? 5 : 0,
                              bottomLeadingRadius: hasLeadingEdge ? 5 : 0,
                              bottomTrailingRadius: hasTrailingEdge ? 5 : 0,
                              topTrailingRadius: hasTrailingEdge ? 5 : 0)
    }

    func sourceTime(in clip: TimelineClip, at localX: Double) -> Double {
        clip.start + min(1, (offset + localX) / fullWidth) * (clip.end - clip.start)
    }
}

private struct CrossfadeCurves: View {
    let fractions: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.orange.opacity(0.13)))
            var incoming = Path()
            var outgoing = Path()
            let height = max(1.0, Double(size.height) - 2)
            for step in 0...32 {
                let local = Double(step) / 32
                let time = fractions.lowerBound + local * (fractions.upperBound - fractions.lowerBound)
                let gain = time * time * (3 - 2 * time)
                let x = local * Double(size.width)
                let rising = CGPoint(x: x, y: (1 - gain) * height + 1)
                let falling = CGPoint(x: x, y: gain * height + 1)
                if step == 0 {
                    incoming.move(to: rising)
                    outgoing.move(to: falling)
                } else {
                    incoming.addLine(to: rising)
                    outgoing.addLine(to: falling)
                }
            }
            context.stroke(incoming, with: .color(accent), lineWidth: 1.7)
            context.stroke(outgoing, with: .color(Color.orange), lineWidth: 1.7)
        }
    }
}

private enum ClipEdge {
    case fadeIn, fadeOut, trimStart, trimEnd, stretchStart, stretchEnd

    var isFade: Bool { self == .fadeIn || self == .fadeOut }
    var isStretch: Bool { self == .stretchStart || self == .stretchEnd }
    var title: String {
        switch self {
        case .fadeIn: "拖曳調整淡入"
        case .fadeOut: "拖曳調整淡出"
        case .trimStart: "向左延伸或向右裁切開頭"
        case .trimEnd: "向右延伸或向左裁切結尾"
        case .stretchStart: "拖曳左側調整速度"
        case .stretchEnd: "拖曳右側調整速度"
        }
    }
    var icon: String {
        switch self {
        case .fadeIn: "line.diagonal"
        case .fadeOut: "line.diagonal"
        case .trimStart: "chevron.right"
        case .trimEnd: "chevron.left"
        case .stretchStart, .stretchEnd: "timer"
        }
    }
}

private struct ClipEdgePreview {
    let id: UUID
    let edge: ClipEdge
    var seconds: Double
    var rate: Double
    var position: Double
}

private struct ClipGainPreview {
    let id: UUID
    let db: Double
}

private struct ClipFadeShape: View {
    let inFraction: Double
    let outFraction: Double
    let fractions: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            let start = max(0, min(inFraction, 1))
            let end = max(0, min(outFraction, 1))
            drawWedge(context, size: size, from: 0, to: start)
            drawWedge(context, size: size, from: 1, to: 1 - end)
        }
    }

    private func drawWedge(_ context: GraphicsContext, size: CGSize, from start: Double, to end: Double) {
        let lower = max(fractions.lowerBound, min(start, end))
        let upper = min(fractions.upperBound, max(start, end))
        let span = fractions.upperBound - fractions.lowerBound
        guard upper > lower, span > 0 else { return }
        func point(_ fraction: Double) -> CGPoint {
            let x = (fraction - fractions.lowerBound) / span * size.width
            let progress = (fraction - start) / (end - start)
            return CGPoint(x: x, y: 2 + (1 - progress) * max(0, size.height - 4))
        }
        let leading = point(lower)
        let trailing = point(upper)
        var triangle = Path()
        triangle.move(to: leading)
        triangle.addLine(to: trailing)
        triangle.addLine(to: CGPoint(x: trailing.x, y: 2))
        triangle.addLine(to: CGPoint(x: leading.x, y: 2))
        triangle.closeSubpath()
        context.fill(triangle, with: .color(canvasColor.opacity(0.62)))
        var line = Path()
        line.move(to: leading)
        line.addLine(to: trailing)
        context.stroke(line, with: .color(accent.opacity(0.9)), lineWidth: 1)
    }
}

private struct LaneFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct TimelineViewport: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let frame = nextValue()
        if !frame.isEmpty { value = frame }
    }
}

private func timelineTickIndices(in plot: ClosedRange<Double>, spacing: Double) -> Range<Int> {
    guard spacing.isFinite, spacing > 0, plot.upperBound / spacing < Double(Int.max - 500) else { return 0..<0 }
    let first = max(0, Int(ceil(plot.lowerBound / spacing - 0.000_000_1)))
    let end = max(first, min(first + 500, Int(floor(plot.upperBound / spacing + 0.000_000_1)) + 1))
    return first..<end
}

private struct TimelineGrid: View {
    let plot: ClosedRange<Double>
    let scale: Double
    let ticks: TimelineTickScale
    var isRuler = false

    var body: some View {
        Canvas { context, size in
            func lines(spacing: Double, height: Double) -> Path {
                var path = Path()
                for tick in timelineTickIndices(in: plot, spacing: spacing) {
                    let x = Double(tick) * spacing - plot.lowerBound
                    path.move(to: CGPoint(x: x, y: size.height - height))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                return path
            }
            let minor = lines(spacing: ticks.minorInterval * scale, height: isRuler ? 3 : size.height)
            let major = lines(spacing: ticks.majorInterval * scale, height: isRuler ? 7 : size.height)
            context.stroke(minor, with: .color(edge.opacity(0.55)), lineWidth: 0.7)
            context.stroke(major, with: .color(edge), lineWidth: 1)
        }
    }
}

struct ClipBeatGrid: View {
    let bpm: Double
    let firstBeat: Double
    let sourceStart: Double
    let sourceEnd: Double
    let scale: Double
    let emphasized: Bool

    var body: some View {
        Canvas { context, size in
            guard (20...400).contains(bpm), firstBeat.isFinite,
                  sourceStart.isFinite, sourceEnd.isFinite, sourceEnd >= firstBeat else { return }
            let interval = 60 / bpm
            let spacing = interval * scale
            let division = spacing >= (emphasized ? 7 : 17) ? 1 : spacing >= 2.5 ? 4 : 16
            guard spacing * Double(division) >= 8 else { return }
            let groupDuration = interval * Double(division)
            let first = ceil(max(0, sourceStart - firstBeat) / groupDuration - 0.000_001)
            let last = floor((sourceEnd - firstBeat) / groupDuration + 0.000_001)
            guard first <= last, last - first < 100_000 else { return }
            var beats = Path()
            var counts = Path()
            var twoCounts = Path()
            for group in stride(from: first, through: last, by: 1) {
                let x = (firstBeat + group * groupDuration - sourceStart) * scale
                let index = group * Double(division)
                if index.truncatingRemainder(dividingBy: 16) == 0 {
                    twoCounts.move(to: CGPoint(x: x, y: 17))
                    twoCounts.addLine(to: CGPoint(x: x, y: size.height - 3))
                } else if index.truncatingRemainder(dividingBy: 8) == 0 {
                    counts.move(to: CGPoint(x: x, y: 19))
                    counts.addLine(to: CGPoint(x: x, y: size.height - 5))
                } else {
                    beats.move(to: CGPoint(x: x, y: 25))
                    beats.addLine(to: CGPoint(x: x, y: size.height - 5))
                }
            }
            context.stroke(beats, with: .color(BeatBlocksPalette.grid.opacity(emphasized ? 0.19 : 0.10)), lineWidth: 1)
            context.stroke(counts, with: .color(BeatBlocksPalette.grid.opacity(emphasized ? 0.42 : 0.25)), lineWidth: 1)
            context.stroke(twoCounts, with: .color(accent.opacity(emphasized ? 0.9 : 0.68)),
                           style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
        }
    }
}

private struct WaveStripe: View {
    var values: [Float]
    var sourceStart: Double
    var sourceEnd: Double
    var color: Color
    var gain = 1.0
    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty, size.width > 1 else { return }
            let columns = max(1, Int(size.width / 2.3))
            var waveform = Path()
            for column in 0..<columns {
                let fraction = Double(column) / Double(columns)
                let time = sourceStart + fraction * (sourceEnd - sourceStart)
                let i = min(values.count - 1, max(0, Int(time * Double(values.count))))
                let height = max(0.35, min(1, Double(values[i]) * gain) * size.height * 0.46)
                let x = fraction * size.width
                waveform.move(to: CGPoint(x: x, y: size.height / 2 - height))
                waveform.addLine(to: CGPoint(x: x, y: size.height / 2 + height))
            }
            context.stroke(waveform, with: .color(color), lineWidth: 1)
        }
    }
}

private struct MagnetIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let left = rect.minX + 1.5
        let right = rect.maxX - 1.5
        let top = rect.minY + 1.2
        let bend = rect.midY
        var shape = Path()
        shape.move(to: CGPoint(x: left, y: top))
        shape.addLine(to: CGPoint(x: left, y: bend))
        shape.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY - 1),
                           control: CGPoint(x: left, y: rect.maxY - 1))
        shape.addQuadCurve(to: CGPoint(x: right, y: bend),
                           control: CGPoint(x: right, y: rect.maxY - 1))
        shape.addLine(to: CGPoint(x: right, y: top))
        shape.move(to: CGPoint(x: left, y: top + 2.6))
        shape.addLine(to: CGPoint(x: left + 1.7, y: top + 2.6))
        shape.move(to: CGPoint(x: right, y: top + 2.6))
        shape.addLine(to: CGPoint(x: right - 1.7, y: top + 2.6))
        return shape
    }
}

private struct EditorButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .foregroundStyle(primary ? BeatBlocksPalette.onAccent : textStrong)
            .background(primary ? accent : trackColor, in: RoundedRectangle(cornerRadius: 6))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.42)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(edge, lineWidth: 1) }
    }
}

private func sectionColor(_ title: String) -> Color {
    if title.contains("前奏") { return Color(red: 0.45, green: 0.86, blue: 0.77) }
    if title.contains("主歌") { return Color(red: 0.47, green: 0.68, blue: 1) }
    if title.contains("副歌") { return accent }
    if title.contains("尾") { return Color(red: 0.97, green: 0.68, blue: 0.46) }
    return Color(red: 0.78, green: 0.65, blue: 0.96)
}

func timingOffset(_ milliseconds: Double) -> String {
    String(format: "%+.0f ms", milliseconds)
}
