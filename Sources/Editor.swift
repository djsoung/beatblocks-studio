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
private let productName = BuildEdition.productName
private let productIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
    .flatMap { NSImage(contentsOf: $0) }

private extension Notification.Name {
    static let beatBlocksSplitAtPlayhead = Notification.Name("BeatBlocksSplitAtPlayhead")
}

@main
struct BeatBlocksApp: App {
    @StateObject private var model = SessionModel()
    @NSApplicationDelegateAdaptor private var closeDelegate: SessionCloseAppDelegate
    @AppStorage("beatblocks.language") private var language: AppLanguage = .traditionalChinese
    @AppStorage("beatblocks.appearance") private var appearance: AppAppearance = .dark
    @AppStorage("beatblocks.autoBackupMinutes") private var autoBackupMinutes = 5

    var body: some Scene {
        Window(productName, id: "editor") {
            Editor(model: model)
                .background { SessionCloseProtection(appDelegate: closeDelegate) }
                .onAppear { closeDelegate.confirmClose = model.confirmClose }
                .task(id: autoBackupMinutes) { await runAutomaticBackups() }
                .releaseUpdates()
                .preferredColorScheme(appearance.colorScheme)
                .environment(\.locale, language.locale)
                .tint(accent)
                .frame(minWidth: 1070, minHeight: 650)
                .onOpenURL { url in model.openFromFinder(url) }
        }
        .defaultSize(width: 1340, height: 810)
        .commands {
            BeatBlocksAboutCommands()
            CommandGroup(after: .appInfo) {
                if !BuildEdition.isMacAppStore {
                    Button(AppText.label("檢查更新…")) {
                        NotificationCenter.default.post(name: .beatBlocksCheckForUpdates, object: nil)
                    }
                }
            }
            CommandGroup(after: .windowList) {
                Menu(AppText.label("右側內容")) {
                    InspectorSectionMenuOptions()
                }
            }
            CommandGroup(replacing: .help) {
                if !BuildEdition.isMacAppStore {
                    Link(AppText.label("使用說明"),
                         destination: Bundle.main.url(forResource: "使用說明", withExtension: "html")
                         ?? URL(string: "https://djsoung.github.io/beatblocks-studio/")!)
                }
            }
            CommandGroup(replacing: .newItem) {
                Button(AppText.label("新增 Session"), action: model.newSession)
                    .keyboardShortcut("n")
                Button(AppText.label("開啟 Session"), action: model.open)
                    .keyboardShortcut("o")
                RecentSessionsMenu(model: model)
                Button(AppText.label("開啟自動備份…"), action: model.openAutomaticBackup)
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
                Button(AppText.label("在播放頭切開")) {
                    NotificationCenter.default.post(name: .beatBlocksSplitAtPlayhead, object: nil)
                }
                .disabled(model.selectedClip == nil)
            }
        }
        Settings { AppSettingsView(model: model) }
        Window(AppText.format("關於 %@", productName), id: "about") {
            BeatBlocksAboutView()
                .preferredColorScheme(appearance.colorScheme)
                .environment(\.locale, language.locale)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
    }

    private func runAutomaticBackups() async {
        guard autoBackupMinutes > 0 else { return }
        let interval = Duration.seconds(60 * min(autoBackupMinutes, 120))
        while !Task.isCancelled {
            do { try await Task.sleep(for: interval) }
            catch { return }
            if !Task.isCancelled { await model.autoBackup() }
        }
    }

}

private struct BeatBlocksAboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(AppText.format("關於 %@", productName)) { openWindow(id: "about") }
        }
    }
}

private struct BeatBlocksAboutView: View {
    @Environment(\.colorScheme) private var colorScheme
    private let producerWebsite = URL(string: "https://www.twstreetdance.com/")!
    private let producerLogo = Bundle.main.url(forResource: "dj-soung-logo", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        VStack(spacing: 12) {
            if let productIcon {
                Image(nsImage: productIcon)
                    .resizable()
                    .frame(width: 66, height: 66)
                    .accessibilityHidden(true)
            }
            Text(productName).font(.title2.bold())
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text(AppText.format("版本 %@", version))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(AppText.label("製作人")).font(.subheadline).foregroundStyle(.secondary)
                .padding(.top, 6)
            Link(destination: producerWebsite) {
                if let producerLogo {
                    Image(nsImage: producerLogo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 154)
                        .shadow(color: .black.opacity(colorScheme == .light ? 0.7 : 0), radius: 1.5)
                } else {
                    Text("DJ Soung")
                }
            }
            .accessibilityLabel("DJ Soung")
        }
        .padding(24)
        .frame(width: 340)
    }
}

private struct Editor: View {
    @ObservedObject var model: SessionModel
    @State private var scale = 17.0
    @AppStorage("beatblocks.trackHeight") private var savedTrackHeight = 112.0
    @State private var trackHeightPreview: Double?
    @State private var trackHeightSliderUpdates = TimelineFrameUpdates()
    @State private var trackHeightSliderEditing = false
    @State private var trackHeightWheelCommit: Task<Void, Never>?
    @AppStorage("beatblocks.showDJTrackControls") private var showDJTrackControls = false
    @AppStorage("beatblocks.multitrackPlaybackFollow") private var multitrackPlaybackFollow: PlaybackFollowMode = .off
    @AppStorage("beatblocks.djTrackPanelWidth") private var djTrackPanelWidth = 216.0
    @AppStorage("beatblocks.showClipGainLine") private var showClipGainLine = false
    @AppStorage("beatblocks.showClipPanLine") private var showClipPanLine = false
    @State private var selectedEightCounts: Set<Int> = []
    @AppStorage("beatblocks.showLeftSidebar") private var showsLeftSidebar = true
    @AppStorage("beatblocks.showRightSidebar") private var showsRightSidebar = true
    @State private var inspectorSectionsOpen = false
    @State private var mode: WorkspaceMode = .multitrack
    @State private var masteringScope: MasteringScope = .mainOut
    @State private var sourceMasteringBypassed = false
    @State private var arrangementSelection = ArrangementWorkspaceSelection()
    @State private var musicalTimeline = false
    @State private var manualMusicalBPM: (clipID: UUID?, bpm: Double)?
    @State private var musicalGainLine = true
    @State private var musicalPanLine = false
    @AppStorage("beatblocks.musicalSnapDivision") private var musicalSnapDivision: MusicalSnapDivision = .beat
    @State private var tool: TimelineTool = .pointer
    @State private var sourceCursor = 0.0
    @State private var sourcePlaybackPosition = SourcePlaybackPosition()
    @State private var playbackEditContext = PlaybackEditContext()
    @State private var sourceFocus: TimelineFocus?
    @State private var sourceZoomRequest: SourceZoomRequest?
    @AppStorage("beatblocks.shortcutProfile") private var shortcutProfile: ShortcutProfile = .beatBlocks
    @AppStorage("beatblocks.sourceDJControls") private var sourceDJControlsVisible = true
    @State private var sourceOriginal = false
    @State private var sourceDJSettings: [UUID: SourceAuditionSettings] = [:]
    @State private var sourceAuditioning = false
    @State private var masterOpen = false
    @State private var editingTrackEffectID: UUID?
    @State private var pendingTrackRemoval: UUID?
    @State private var pendingTrackRename: UUID?
    @State private var newTrackName = ""
    @AppStorage("beatblocks.sameSongTimingAlert") private var timingAlertsEnabled = true
    @AppStorage(BeatGridGuideState.enabledPreference) private var tutorialHintsEnabled = !BuildEdition.isMacAppStore
    @AppStorage(BeatGridGuideState.resetPreference) private var tutorialHintsReset = 0
    @AppStorage("beatblocks.sourceBeatGridControls") private var sourceGridVisible = true
    @State private var tempoTap = 0
    @State private var seenTimingWarnings: Set<UUID> = []
    @State private var firstUseGuide = FirstUseGuideState()
    @AppStorage(FirstUseGuideState.seenPreference) private var seenFirstUseTips = ""
    @AppStorage(InspectorSection.hiddenPreference) private var hiddenFirstUseSections = ""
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
    @State private var laneGeometry = TimelineLaneGeometry()
    @State private var timelineViewport = CGRect.zero
    @State private var dragPreview: DragPreview?
    @State private var marquee: MarqueeSelection?
    @State private var edgePreview: ClipEdgePreview?
    @State private var razorGuide = TimelineRazorGuide()
    @State private var gainPreview: ClipGainPreview?
    @State private var joinPreview: CrossfadeWindow?
    @State private var activeJoinEdge: CrossfadeHandleSide?
    @State private var timelineFocus: TimelineFocus?
    @State private var timelineZoomRenderFocus: TimelineFocus?
    @State private var timelineSliderAnchor: TimelineFocus?
    @State private var externalAudioHover = false
    @State private var waveforms: [UUID: AudioEnvelope] = [:]
    @GestureState private var blockDragActive = false
    @GestureState private var edgeDragActive = false
    @GestureState private var gainDragActive = false
    @GestureState private var joinDragActive = false
    @GestureState private var marqueeActive = false
    @GestureState private var djTrackPanelDrag = 0.0
    private let trackHeightLimits = TimelineZoom.trackHeightLimits
    private let fadeGripSize = 20.0
    private var trackHeight: Double { trackHeightPreview ?? savedTrackHeight }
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
    private var gainLineVisible: Bool { musicalTimeline ? musicalGainLine : showClipGainLine }
    private var panLineVisible: Bool { musicalTimeline ? musicalPanLine : showClipPanLine }
    private var musicalGrid: TimelineMusicalGrid? {
        guard musicalTimeline, let grid = model.timelineMusicalGrid else { return nil }
        if let manualMusicalBPM, manualMusicalBPM.clipID == model.clipID {
            return TimelineMusicalGrid(bpm: manualMusicalBPM.bpm, origin: grid.origin)
        }
        return grid
    }

    private var editorLayout: some View {
        VStack(spacing: 0) {
            topBarActions
            Divider()
            HStack(spacing: 0) {
                if showsLeftSidebar {
                    WorkspaceSidebar(model: model, dragSong: { source in
                        dragBlock(id: source.id, title: source.label, kind: .song)
                    }, dragSegment: { segment in
                        dragBlock(id: segment.id, title: segment.title, kind: .segment)
                    }, permitsTimelineRecut: mode != .source)
                    .frame(width: 256)
                    Divider()
                }
                if mode == .multitrack {
                    workstation
                    if showsRightSidebar {
                        Divider()
                        inspector.frame(width: 245)
                    }
                } else if BuildEdition.isPro && mode == .arrangement {
                    ArrangementWorkspace(model: model, selection: $arrangementSelection,
                                         onPad: activateArrangementPad) { mode = .multitrack }
                } else if mode == .mixer {
                    MixerWorkspace(model: model)
                } else if BuildEdition.isPro && mode == .mastering {
                    masteringWorkstation
                } else {
                    sourceWorkstation
                }
            }
            Divider()
            statusBar
        }
        .onChange(of: showsRightSidebar) { _, visible in
            if !visible {
                inspectorSectionsOpen = false
                clipGridOpen = false
            }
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
                snapBadge(guide, near: preview.point, pending: preview.destination?.followsPointer == true)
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
        .onPreferenceChange(LaneFrames.self) { laneGeometry.frames = $0 }
        .onPreferenceChange(TimelineViewport.self) { timelineViewport = $0 }
        .onChange(of: blockDragActive) { _, active in if !active { dragPreview = nil } }
        .onChange(of: edgeDragActive) { _, active in if !active { edgePreview = nil } }
        .onChange(of: tool) { previous, _ in
            razorGuide.clear()
            if previous == .razor { NSCursor.arrow.set() }
        }
        .onChange(of: model.beatSnap) { _, _ in refreshRazorGuide(bypass: NSEvent.modifierFlags.contains(.option)) }
        .onChange(of: musicalGrid) { _, _ in refreshRazorGuide(bypass: NSEvent.modifierFlags.contains(.option)) }
        .onChange(of: musicalSnapDivision) { _, _ in refreshRazorGuide(bypass: NSEvent.modifierFlags.contains(.option)) }
        .onChange(of: scale) { _, _ in razorGuide.clear() }
        .onChange(of: gainDragActive) { _, active in if !active { gainPreview = nil } }
        .onChange(of: joinDragActive) { _, active in
            if !active {
                joinPreview = nil
                activeJoinEdge = nil
            }
        }
        .onChange(of: marqueeActive) { _, active in if !active { marquee = nil } }

        let selectionState = gestureState
        .onChange(of: model.selectedClipIDs) { _, _ in
            clearEightCountSelection()
            refreshGroupFields()
        }
        .onChange(of: model.clipID) { _, _ in
            clearEightCountSelection()
            clipGridOpen = false
            manualMusicalBPM = nil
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
        .onChange(of: mode, initial: true) { previous, current in
            model.seedsTimelineOnImport = current != .arrangement
            guard previous != current else { return }
            if current == .source { firstUseGuide.dismiss(.importSong) }
            if model.timelinePlaying,
               (previous == .multitrack && current == .mixer) || (previous == .mixer && current == .multitrack) {
                return
            }
            if previous == .source { sourceCursor = currentSourcePosition }
            sourcePlaybackPosition.lastElapsed = nil
            model.stop()
            sourceAuditioning = false
        }
        .onChange(of: model.sourceID) { _, _ in
            if mode == .source || isSingleSongMastering { model.stop() }
            sourceAuditioning = false
            sourceCursor = 0
            sourcePlaybackPosition.lastElapsed = nil
            sourceMasteringBypassed = false
        }
        .onChange(of: model.lastImportedAudioSourceID) { _, sourceID in
            if sourceID != nil { presentFirstUse(.importSong) }
        }
        .onChange(of: firstUseContext()) { _, context in
            advanceFirstUse(in: context)
        }
        .onChange(of: tutorialHintsEnabled) { _, _ in firstUseGuide = FirstUseGuideState() }
        .onChange(of: tutorialHintsReset) { _, _ in firstUseGuide = FirstUseGuideState() }
        .onChange(of: sourceDJControlsVisible) { _, _ in refreshSourceAudition() }
        .onChange(of: model.documentRevision) { _, _ in
            firstUseGuide = FirstUseGuideState()
            manualMusicalBPM = nil
            if model.importedAuditionSessionName != nil {
                mode = .multitrack
                timelineFocus = TimelineFocus(time: 0)
            }
        }
        .onChange(of: model.session.sources.count) { before, after in
            if before == 0, after > 0 {
                timelineFocus = TimelineFocus(time: 0)
            }
        }

        let waveformRequest = WaveformLoadRequest(sourceIDs: model.session.sources.map(\.id),
                                                  displaysWaveforms: mode == .source || mode == .multitrack)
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
                         onArrangementPad: BuildEdition.isPro && mode == .arrangement ? activateArrangementPad : nil,
                         onTapTempo: mode == .source && sourceGridVisible && model.selectedSource != nil
                             ? { tempoTap &+= 1 } : nil,
                         onOptionChange: refreshRazorGuide,
                         loopPlaybackShortcutEnabled: mode != .arrangement,
                         profile: mode == .mastering || mode == .arrangement || mode == .mixer ? .beatBlocks : shortcutProfile,
                         onProfileAction: performProfileShortcut)
        .dropDestination(for: URL.self, action: placeDroppedAudio, isTargeted: { externalAudioHover = $0 })
        .task(id: waveformRequest) { await loadWaveforms(for: waveformRequest) }

        let dialogs = editorSurface
        .onReceive(NotificationCenter.default.publisher(for: .beatBlocksSplitAtPlayhead)) { _ in
            splitAtPlayhead()
        }
        .onReceive(ticker) { _ in
            let sourceElapsed = mode == .source && sourceAuditioning && model.isSourceWorkspacePreview
                ? model.sourcePreviewElapsed : nil
            if let sourceElapsed { sourcePlaybackPosition.lastElapsed = sourceElapsed }
            model.tick()
            if mode == .multitrack, model.timelinePlaying {
                updatePlaybackEditContext()
                if multitrackPlaybackFollow != .off, timelineZoomRenderFocus == nil,
                   dragPreview == nil, edgePreview == nil, gainPreview == nil, joinPreview == nil, marquee == nil,
                   let focus = multitrackPlaybackFollow.focus(at: model.playhead, viewport: visibleRange,
                                                               documentDuration: timelineExtent + 12) {
                    timelineFocus = focus
                }
            } else if let sourceElapsed, !model.isSourceWorkspacePreview {
                sourceCursor = sourceElapsed
                sourcePlaybackPosition.lastElapsed = nil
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

    private func firstUseContext(checkEightCounts: Bool = false) -> FirstUseGuideContext {
        guard tutorialHintsEnabled, BuildEdition.isPro, !model.session.sources.isEmpty else {
            return FirstUseGuideContext(visible: [], ready: false)
        }
        var visible: Set<FirstUseTip> = mode == .source ? [] : [.importSong]
        if mode == .multitrack, showsRightSidebar {
            if model.selectedClipIDs.count == 1, model.selectedClip != nil {
                if InspectorSection.stems.isVisible(in: hiddenFirstUseSections) { visible.insert(.stem) }
                if InspectorSection.continuousEffects.isVisible(in: hiddenFirstUseSections) { visible.insert(.continuousEffects) }
                if InspectorSection.outEffects.isVisible(in: hiddenFirstUseSections) { visible.insert(.outEffects) }
            }
            if (checkEightCounts || firstUseGuide.isTrackingEightCounts),
               !model.selectedClipIDs.isEmpty,
               InspectorSection.eightCounts.isVisible(in: hiddenFirstUseSections),
               !model.selectedEightCountSlices.isEmpty {
                visible.insert(.eightCounts)
            }
        }
        return FirstUseGuideContext(visible: visible, ready: model.busy == nil)
    }

    private func presentFirstUse(_ tip: FirstUseTip) {
        guard tutorialHintsEnabled, BuildEdition.isPro else { return }
        let seen = FirstUseGuideState.readSeen(seenFirstUseTips)
        guard !seen.contains(tip) else { return }
        let context = firstUseContext(checkEightCounts: tip == .eightCounts)
        if let presented = firstUseGuide.request(tip, in: context, seen: seen) {
            seenFirstUseTips = FirstUseGuideState.record(presented, in: seenFirstUseTips)
        }
    }

    private func advanceFirstUse(in context: FirstUseGuideContext) {
        guard BuildEdition.isPro else { return }
        let seen = FirstUseGuideState.readSeen(seenFirstUseTips)
        if let presented = firstUseGuide.advance(in: context, seen: seen) {
            seenFirstUseTips = FirstUseGuideState.record(presented, in: seenFirstUseTips)
        }
    }

    private func firstUsePresentation(for tip: FirstUseTip) -> FirstUseGuidePresentation? {
        guard tutorialHintsEnabled, BuildEdition.isPro, firstUseGuide.active == tip else { return nil }
        return FirstUseGuidePresentation(tip: tip) {
            firstUseGuide.dismiss(tip)
            advanceFirstUse(in: firstUseContext())
        }
    }

    private var topBarActions: some View {
        HStack(spacing: 13) {
            sidebarToggle($showsLeftSidebar, symbol: "sidebar.left",
                          show: "顯示左側欄", hide: "隱藏左側欄")
            Group {
                if let productIcon {
                    Image(nsImage: productIcon)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                }
            }
            .frame(width: 37, height: 37)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: productName).font(.system(size: 17, weight: .bold))
                Text((model.file?.deletingPathExtension().lastPathComponent ?? model.importedAuditionSessionName
                      ?? AppText.label("未命名 Session"))
                     + (model.dirty ? " •" : ""))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(textSoft)
                    .lineLimit(1)
                    .help(model.file?.path ?? AppText.label("未命名 Session"))
            }
            Picker("工作區", selection: $mode) {
                Text("單曲").tag(WorkspaceMode.source)
                Text("多軌剪輯").tag(WorkspaceMode.multitrack)
                if BuildEdition.isPro {
                    Text("編曲").tag(WorkspaceMode.arrangement)
                }
                Text("混音器").tag(WorkspaceMode.mixer)
                if BuildEdition.isPro {
                    Text("調音").tag(WorkspaceMode.mastering)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: BuildEdition.isPro ? 370 : 250)
            .accessibilityLabel("工作區")
            Spacer(minLength: 8)
            if mode != .source, let guide = firstUsePresentation(for: .importSong) {
                FirstUseGuideCard(presentation: guide, pointer: .none)
                    .fixedSize(horizontal: true, vertical: true)
            }
            Button("輸出", systemImage: "arrow.up.right", action: model.export)
                .buttonStyle(EditorButton(primary: true))
                .disabled(model.session.duration <= 0)
            if mode == .multitrack {
                sidebarToggle($showsRightSidebar, symbol: "sidebar.right",
                              show: "顯示右側調整欄", hide: "隱藏右側調整欄")
            }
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

    private func sidebarToggle(_ visible: Binding<Bool>, symbol: String,
                               show: String, hide: String) -> some View {
        let title = AppText.label(visible.wrappedValue ? hide : show)
        return Button {
            visible.wrappedValue.toggle()
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
        }
        .buttonStyle(EditorButton(primary: visible.wrappedValue))
        .accessibilityLabel(title)
        .accessibilityIdentifier(symbol)
        .help(title)
    }

    private var workstation: some View {
        VStack(spacing: 0) {
            toolBar
            Divider()
            if musicalTimeline {
                musicalControls(musicalGrid)
                Divider()
            }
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
                PlaybackMixLevels(meters: model.playbackMeters)
                if BuildEdition.isPro {
                    Button("Main Out", systemImage: "slider.horizontal.3") { masterOpen.toggle() }
                        .buttonStyle(EditorButton(primary: model.session.masterEffect?.bypassed == false))
                        .help("選擇並設定主輸出 Audio Unit")
                        .popover(isPresented: $masterOpen, arrowEdge: .top) { MasterEffectPanel(model: model) }
                        .padding(.trailing, 10)
                }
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

    private var timelineZoomAnchor: TimelineFocus {
        timelineZoomRenderFocus ?? visibleRange.zoomFocus(near: model.playhead)
    }

    private func setZoom(_ requested: Double, at anchor: TimelineFocus) {
        let proposed = min(zoomLimits.upperBound, max(zoomLimits.lowerBound, requested))
        guard proposed.isFinite, anchor.time.isFinite else { return }
        scale = proposed
        let focus = TimelineFocus(time: anchor.time, scale: proposed, viewportFraction: anchor.viewportFraction)
        timelineFocus = focus
        timelineZoomRenderFocus = focus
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
        return TimelineOverview(tracks: model.session.tracks, duration: duration, running: model.timelinePlaying,
                                playhead: { model.playhead }, viewport: visibleRange,
                                onNavigate: {
                                    timelineZoomRenderFocus = nil
                                    timelineFocus = TimelineFocus(time: $0)
                                },
                                onResize: { center, duration in
                                    guard duration.isFinite, duration > 0 else { return }
                                    setZoom(usable / duration, at: TimelineFocus(time: center))
                                })
    }


    private var toolBar: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                timelineEditingTools(compact: false).fixedSize(horizontal: true, vertical: false)
                timelineEditingTools(compact: true).fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { timelineEditingTools(compact: true) }
                    .scrollIndicators(.hidden)
            }
            beatGridTools.fixedSize()
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Toggle("疑似跑拍警告", isOn: $timingAlertsEnabled)
                    .fixedSize()
                Toggle(isOn: $timingAlertsEnabled) { Image(systemName: "exclamationmark.triangle") }
                    .accessibilityLabel("疑似跑拍警告")
                    .fixedSize()
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .help("只提示同一首歌的接點偏移")
        }
        .padding(.horizontal, 8)
        .frame(height: 41)
        .background(panelColor)
    }

    private func timelineEditingTools(compact: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(TimelineTool.allCases, id: \.self) { choice in
                Button { tool = choice } label: {
                    if compact { Image(systemName: choice.symbol) }
                    else { Label(AppText.label(choice.title), systemImage: choice.symbol) }
                }
                .buttonStyle(EditorButton(primary: tool == choice))
                .accessibilityLabel(AppText.label(choice.title))
                .accessibilityAddTraits(tool == choice ? .isSelected : [])
                .help("\(AppText.label(choice.help))  [\(choice.rawValue.uppercased())]")
            }
            snapButton
            Button(action: toggleGainLineEditing) {
                if compact { Image(systemName: "chart.xyaxis.line") }
                else { Label("音量線", systemImage: "chart.xyaxis.line") }
            }
            .buttonStyle(EditorButton(primary: gainLineVisible))
            .accessibilityLabel("音量線")
            .accessibilityAddTraits(gainLineVisible ? .isSelected : [])
            .help("\(AppText.label(gainLineVisible && tool == .pointer ? "隱藏音量線" : "顯示並編輯音量線"))  [E]")
            Button(action: togglePanLineEditing) {
                Text(verbatim: "LR").monospacedDigit()
            }
            .buttonStyle(EditorButton(primary: panLineVisible))
            .accessibilityLabel("左右聲道平衡線")
            .accessibilityAddTraits(panLineVisible ? .isSelected : [])
            .help(panLineVisible && tool == .pointer ? "隱藏左右聲道平衡線" : "顯示並編輯左右聲道平衡")
        }
    }

    private var beatGridTools: some View {
        Button("拍格", systemImage: "metronome.fill", action: toggleMusicalTimeline)
            .buttonStyle(EditorButton(primary: musicalTimeline))
            .accessibilityLabel("拍格與自動化模式")
            .accessibilityAddTraits(musicalTimeline ? .isSelected : [])
            .help(tutorialHintsEnabled ? AppText.label(BeatGridGuideState.hoverHelp) : "")
    }

    private func toggleGainLineEditing() {
        let visible = !gainLineVisible || tool != .pointer
        if visible { tool = .pointer }
        if musicalTimeline { musicalGainLine = visible }
        else { showClipGainLine = visible }
    }

    private func activateArrangementPad(_ index: Int) {
        guard model.busy == nil, (0..<ArrangementProject.padCount).contains(index) else { return }
        arrangementSelection.pad = index
        guard let sample = model.arrangement.pads[index] else { return }
        arrangementSelection.rangeSourceID = sample.sourceID
        model.sourceID = sample.sourceID
        arrangementSelection.sampleStart = sample.start
        arrangementSelection.sampleEnd = sample.end
        model.previewArrangementPad(index)
    }

    private func togglePanLineEditing() {
        let visible = !panLineVisible || tool != .pointer
        if visible { tool = .pointer }
        if musicalTimeline { musicalPanLine = visible }
        else { showClipPanLine = visible }
    }

    private func toggleMusicalTimeline() {
        musicalTimeline.toggle()
        if musicalTimeline { tool = .pointer }
        else { manualMusicalBPM = nil }
    }

    private var bypassTimelineSnap: Bool {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
    }

    private var activeMusicalSnap: TimelineMusicalGrid? {
        guard model.beatSnap, !bypassTimelineSnap else { return nil }
        return musicalGrid
    }

    private var placementSnapTolerance: Double { musicalTimeline ? 0 : snapTolerance }
    private var edgeSnapTolerance: Double { musicalTimeline ? 0 : trimSnapTolerance }

    private func snapMusicalTime(_ time: Double, in range: ClosedRange<Double> = 0...3600) -> Double {
        activeMusicalSnap?.snap(time, division: musicalSnapDivision, in: range) ?? time
    }

    private func snapAutomationTime(_ time: Double, in clip: TimelineClip) -> Double {
        activeMusicalSnap?.sourceTime(time, clipStart: clip.start, clipPosition: clip.position, rate: clip.rate,
                                      division: musicalSnapDivision, within: clip.start...clip.end) ?? time
    }

    private func musicalControls(_ grid: TimelineMusicalGrid?) -> some View {
        let clipID = model.clipID
        return HStack(spacing: 8) {
            Text("小節／拍")
                .font(.system(size: 11, weight: .semibold))
            if let grid {
                DJTempoField(bpm: grid.bpm, range: 20...800, tint: accent,
                             font: .system(size: 12, weight: .semibold, design: .monospaced),
                             fieldHeight: 23) { bpm in
                    guard model.clipID == clipID else { return }
                    manualMusicalBPM = (clipID, bpm)
                }
                .frame(width: 61)
                .id(clipID)
            } else {
                Text(verbatim: "—")
                    .frame(width: 61)
                    .foregroundStyle(textSoft)
            }
            Text("BPM").font(.system(size: 10)).foregroundStyle(textSoft)
            if grid == nil {
                Text("此方塊尚無拍格")
                    .font(.system(size: 11)).foregroundStyle(textSoft)
            } else if manualMusicalBPM != nil {
                Button("恢復自動拍格", systemImage: "waveform.path") { manualMusicalBPM = nil }
            } else if clipID != nil {
                Label("跟隨選取方塊", systemImage: "waveform.path")
                    .font(.system(size: 11)).foregroundStyle(textSoft)
                    .help("以方塊的播放 BPM 和歌曲第一拍畫拍格")
            }
            Button("設定拍格起點", systemImage: "scope", action: model.setSelectedClipBeatGridOrigin)
                .buttonStyle(EditorButton())
                .disabled(model.selectedClip == nil || model.busy != nil)
                .help("以目前播放指針的位置，設定所選方塊的拍格第一拍。")
            Spacer(minLength: 4)
            Picker("吸附單位", selection: $musicalSnapDivision) {
                ForEach(MusicalSnapDivision.allCases, id: \.self) { division in
                    Text(AppText.label(division.title)).tag(division)
                }
            }
            .fixedSize()
            .disabled(!model.beatSnap || grid == nil)
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(panelColor)
    }

    private var sourceWorkstation: some View {
        VStack(spacing: 0) {
            SourceWorkspace(model: model, envelope: model.sourceID.flatMap { waveforms[$0] },
                            cursor: { currentSourcePosition },
                            playingSource: sourceAuditioning && model.playing && model.isSourceWorkspacePreview,
                            focus: sourceFocus, zoomRequest: sourceZoomRequest, onSeek: seekSource,
                            onRewind: {
                                seekSource(0)
                                sourceFocus = TimelineFocus(time: 0)
                            }, onTogglePlayback: toggleSourcePlayback, onMark: markSource,
                            showDJControls: $sourceDJControlsVisible,
                            djSettings: activeSourceDJSettings, isOriginal: sourceOriginal,
                            onOriginal: { original in
                                guard sourceOriginal != original else { return }
                                sourceOriginal = original
                                refreshSourceAudition()
                            }, onDJChange: updateSourceAuditionSettings,
                            onOpenMastering: {
                                guard BuildEdition.isPro else { return }
                                setMasteringScope(.singleSong)
                                mode = .mastering
                            }, tempoTap: tempoTap)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PlaybackMixLevels(meters: model.playbackMeters)
        }
    }

    private var isSingleSongMastering: Bool { mode == .mastering && masteringScope == .singleSong }

    private var masteringWorkstation: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("調音範圍", selection: Binding(get: { masteringScope }, set: setMasteringScope)) {
                    Text("單曲調音").tag(MasteringScope.singleSong)
                    Text("總輸出調音").tag(MasteringScope.mainOut)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("調音範圍")
                .disabled(model.busy != nil)
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: 39)
            .background(panelColor)
            Divider()

            if masteringScope == .mainOut {
                MasteringWorkspace(model: model)
            } else {
                SingleSongMasteringWorkspace(model: model, settings: activeSourceDJSettings.mastering,
                                             auditionSettings: sourcePlaybackSettings,
                                             bypassed: Binding(get: { sourceMasteringBypassed },
                                                               set: setSourceMasteringBypassed),
                                             ownsAudition: sourceAuditioning,
                                             cursor: sourceCursor,
                                             onSeek: seekSource, onPlayback: toggleSourcePlayback) { mastering in
                    var settings = activeSourceDJSettings
                    settings.mastering = mastering
                    if !mastering.isActive { sourceMasteringBypassed = false }
                    updateSourceAuditionSettings(settings)
                }
            }
        }
    }

    private func setMasteringScope(_ scope: MasteringScope) {
        guard scope != masteringScope, model.busy == nil else { return }
        if sourceAuditioning, model.seratoPreviewURL == nil, let elapsed = model.sourcePreviewElapsed {
            sourceCursor = elapsed
        }
        model.stop()
        sourceAuditioning = false
        masteringScope = scope
        if scope == .singleSong, model.selectedSource == nil {
            model.sourceID = model.session.sources.first?.id
        }
    }

    private func setSourceMasteringBypassed(_ bypassed: Bool) {
        guard bypassed != sourceMasteringBypassed, model.busy == nil else { return }
        sourceMasteringBypassed = bypassed
        refreshSourceAudition()
    }

    private func toggleSourcePlayback() {
        guard let source = model.selectedSource else { return }
        if sourceAuditioning, model.isSourceWorkspacePreview {
            sourceCursor = currentSourcePosition
            model.togglePlayback()
        } else {
            sourceCursor = currentSourcePosition
            if sourceCursor >= source.duration - 0.001 { sourceCursor = 0 }
            startSourceAudition(source.id)
        }
    }

    private var activeSourceDJSettings: SourceAuditionSettings {
        model.sourceID.flatMap { sourceDJSettings[$0] } ?? SourceAuditionSettings()
    }

    private var sourcePlaybackSettings: SourceAuditionSettings {
        if sourceOriginal && !isSingleSongMastering { return SourceAuditionSettings() }
        let settings = activeSourceDJSettings
        var playback = settings
        if !sourceDJControlsVisible {
            playback = SourceAuditionSettings(continuousFX: settings.continuousFX,
                                              insertEffect: settings.insertEffect, mastering: settings.mastering)
        }
        if isSingleSongMastering && sourceMasteringBypassed { playback.mastering = MasteringSettings() }
        return playback
    }

    private func updateSourceAuditionSettings(_ settings: SourceAuditionSettings) {
        let before = activeSourceDJSettings
        guard let id = model.sourceID, before != settings else { return }
        sourceDJSettings[id] = settings
        if before.continuousFX != settings.continuousFX || before.insertEffect != settings.insertEffect
            || before.mastering != settings.mastering {
            sourceOriginal = false
        }
        if !sourceOriginal { refreshSourceAudition() }
    }

    private func startSourceAudition(_ id: UUID) {
        sourceAuditioning = true
        sourcePlaybackPosition.lastElapsed = nil
        model.playAdjustedSource(id, at: sourceCursor, settings: sourcePlaybackSettings,
                                 captureMasteringMonitor: isSingleSongMastering)
    }

    private func refreshSourceAudition() {
        guard mode == .source || isSingleSongMastering, sourceAuditioning,
              model.seratoPreviewURL == nil, let id = model.sourceID else { return }
        sourceCursor = currentSourcePosition
        if model.playing && model.isSourceWorkspacePreview {
            if let stem = model.sourceStemPreview {
                model.playSourceStem(stem, at: sourceCursor, settings: sourcePlaybackSettings)
            } else {
                startSourceAudition(id)
            }
        } else {
            model.stop()
            sourceAuditioning = false
        }
    }

    private func seekSource(_ seconds: Double) {
        guard let source = model.selectedSource, seconds.isFinite else { return }
        sourceCursor = min(source.duration, max(0, seconds))
        sourcePlaybackPosition.lastElapsed = nil
        guard sourceAuditioning, model.isSourceWorkspacePreview else { return }
        if let stem = model.sourceStemPreview, !stem.range.contains(sourceCursor) {
            model.stop()
            sourceAuditioning = false
        } else {
            model.seekSourcePreview(sourceCursor)
        }
    }

    private func markSource() {
        guard let id = model.sourceID else { return }
        model.addSourceMarker(id, at: currentSourcePosition)
    }

    private func toggleWorkspaceMode() {
        mode = mode == .multitrack ? .source : .multitrack
    }

    private func toggleWorkspacePlayback() {
        switch mode {
        case .arrangement:
            if model.previewingSource { model.togglePlayback() }
        case .mastering where isSingleSongMastering:
            toggleSourcePlayback()
        case .mixer, .mastering:
            if model.session.duration > 0 { model.play() }
        case .source, .multitrack:
            toggleSourcePlayback()
        }
    }

    private var currentSourcePosition: Double {
        guard sourceAuditioning else { return sourceCursor }
        if model.isSourceWorkspacePreview, let elapsed = model.sourcePreviewElapsed { return elapsed }
        return sourcePlaybackPosition.lastElapsed ?? sourceCursor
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
            splitAtPlayhead()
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
            guard BuildEdition.isPro, !sourceMode, let track = model.selectedTrack, var effect = track.effect else { return false }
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
        .help(musicalTimeline ? "按 S 切換吸附。裁切時可對齊其他片段的邊緣或拍格，按住 Option 暫時取消。"
              : "按 S 切換吸附。裁切時可對齊其他音軌的片段邊緣，按住 Option 暫時取消。")
    }

    private func snapBadge(_ guide: TimelineSnapGuide, near point: CGPoint, pending: Bool = false) -> some View {
        let label: LocalizedStringKey
        switch guide.target {
        case .firstBeat: label = "第一拍對齊"
        case .marker: label = "已吸附標記"
        case .edge: label = "已吸附方塊邊緣"
        case .beat: label = pending ? "放開時對齊拍點" : "已吸附拍點"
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
            PlaybackLoopButton(model: model)
            TimelineView(.animation(minimumInterval: 0.05, paused: !model.timelinePlaying)) { _ in
                let position = model.playhead
                Text(verbatim: scale >= 10_000
                     ? TimelineTickScale(pointsPerSecond: scale).label(at: position, minimumFractionDigits: 6)
                     : formatTime(position, precise: true))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 3)
            }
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
            Slider(value: Binding(
                get: { TimelineZoom.sliderFraction(for: trackHeight, in: trackHeightLimits) },
                set: { updateTrackHeight(TimelineZoom.scale(forSliderFraction: $0, in: trackHeightLimits)) }
            ), in: 0...1, onEditingChanged: trackHeightEditingChanged)
                .frame(minWidth: 92, idealWidth: 124, maxWidth: 148)
                .accessibilityLabel("波形高度")
                .accessibilityValue(Text(verbatim: String(format: "%.0f pt", trackHeight)))
        }
        .help("調整波形高度，也可在音軌名稱區滾動滑鼠滾輪")
    }

    private func updateTrackHeight(_ height: Double) {
        if trackHeightPreview != nil {
            trackHeightSliderUpdates.submit {
                if height != trackHeight { trackHeightPreview = height }
            }
        } else if height != savedTrackHeight {
            savedTrackHeight = height
        }
    }

    private func previewTrackHeightFromWheel(_ height: Double) {
        guard !trackHeightSliderEditing, height != trackHeight else { return }
        trackHeightPreview = height
        trackHeightWheelCommit?.cancel()
        trackHeightWheelCommit = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            trackHeightEditingChanged(false)
        }
    }

    private func trackHeightEditingChanged(_ editing: Bool) {
        trackHeightSliderEditing = editing
        trackHeightWheelCommit?.cancel()
        trackHeightWheelCommit = nil
        if editing {
            trackHeightPreview = trackHeight
        } else {
            trackHeightSliderUpdates.flush()
            if let height = trackHeightPreview {
                if height != savedTrackHeight { savedTrackHeight = height }
                trackHeightPreview = nil
            }
        }
    }

    private var timeline: some View {
        GeometryReader { geometry in
            let viewportWidth = max(1, geometry.size.width - trackHeaderWidth)
            let documentDuration = timelineExtent + 12
            let width = max(viewportWidth, documentDuration * scale)
            let plots = TimelineDrawingPlot.visible(in: width, viewportWidth: viewportWidth, scale: scale,
                                                     measured: visibleRange, focus: timelineZoomRenderFocus)
            let ticks = TimelineTickScale(pointsPerSecond: scale, musicalGrid: musicalGrid,
                                          division: musicalSnapDivision)
            let snapGuide = model.beatSnap ? (edgePreview?.guide ?? dragPreview?.destination?.guide) : nil
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        trackHeaderBar
                        VStack(spacing: 0) {
                            ForEach(model.session.tracks) { track in trackHeader(track) }
                        }
                        .trackHeightWheel(height: Binding(get: { trackHeight }, set: previewTrackHeightFromWheel),
                                          limits: trackHeightLimits)
                    }
                    .frame(width: trackHeaderWidth)
                    .overlay(alignment: .trailing) {
                        if showDJTrackControls { djPanelResizeHandle }
                    }
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            ruler(plots, ticks: ticks, snapGuide: snapGuide)
                            ForEach(model.session.tracks) { track in
                                trackTimeline(track, width: width, plots: plots, ticks: ticks, snapGuide: snapGuide)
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
                        .overlay(alignment: .topLeading) {
                            TimelinePlaybackCursor(running: model.timelinePlaying, position: { model.playhead },
                                                   scale: scale, plots: plots,
                                                   height: 34 + laneHeight * Double(model.session.tracks.count))
                        }
                        .overlay(alignment: .topLeading) {
                            if tool == .razor {
                                TimelineRazorLine(guide: razorGuide, scale: scale,
                                                  height: max(geometry.size.height, 34 + laneHeight * Double(model.session.tracks.count)))
                            }
                        }
                        .background {
                            Rectangle().fill(Color.clear)
                                .contentShape(Rectangle())
                                .gesture(marqueeGesture)
                        }
                        .timelineWheelZoom(scale: $scale, limits: zoomLimits, focus: timelineFocus,
                                           documentWidth: { max(viewportWidth, documentDuration * $0) },
                                           onZoom: { timelineZoomRenderFocus = $0 },
                                           onViewportChange: { updateTimelineViewport($0, documentDuration: documentDuration) })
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
            .onDisappear { razorGuide.clear() }
        }
    }

    private func updateTimelineViewport(_ report: TimelineVisibleRange, documentDuration: Double) {
        if report.start != visibleRange.start { razorGuide.clear() }
        visibleRange = report
        guard let focus = timelineZoomRenderFocus, focus.scale == report.pointsPerSecond else { return }
        let scale = report.pointsPerSecond
        let viewportWidth = report.duration * scale
        let expected = focus.offset(at: scale, viewportWidth: viewportWidth,
                                    documentWidth: max(viewportWidth, documentDuration * scale))
        if abs(report.start * scale - expected) <= 2 { timelineZoomRenderFocus = nil }
    }

    private func ruler(_ plots: [TimelineDrawingPlot], ticks: TimelineTickScale, snapGuide: TimelineSnapGuide?) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(panelColor)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { model.seek(snapMusicalTime($0.location.x / scale)) })
            ForEach(plots) { region in
                let plot = region.bounds
                ZStack(alignment: .topLeading) {
                    TimelineGrid(plot: plot, scale: scale, ticks: ticks, isRuler: true)
                    ForEach(timelineTickIndices(in: plot, spacing: ticks.majorInterval * scale,
                                               origin: ticks.origin * scale), id: \.self) { index in
                        let time = ticks.origin + Double(index) * ticks.majorInterval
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
            }
            if let snapGuide, plots.contains(where: { $0.bounds.contains(snapGuide.time * scale) }) {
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
                HStack(spacing: 4) {
                    Text("音量").font(.system(size: 10)).foregroundStyle(textSoft)
                    TrackVolumeField(volume: track.volume, tint: color(for: track), fieldHeight: 17,
                                     font: .system(size: 10, weight: .medium, design: .monospaced)) {
                        model.setTrackDJVolume($0, on: track.id)
                    }
                    .frame(width: 55)
                    .disabled(model.busy != nil)
                }
                if BuildEdition.isPro { trackEffectSlot(track) }
                if laneHeight >= 99 {
                    Text(AppText.label(track.automatic ? "自動接續" : "自由放置"))
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(textSoft)
                        .lineLimit(1)
                }
            }
            PlaybackTrackLevelMeter(meters: model.playbackMeters, trackID: track.id)
                .padding(.vertical, 10)
        }
    }

    private func djTrackHeader(_ track: TrackLane) -> some View {
        let selectedOnTrack = track.clips.filter { model.selectedClipIDs.contains($0.id) }
        let sourcesOnTrack = Set(track.clips.map(\.source))
        let clipUnderPlayhead = model.timelinePlaying
            ? track.clips.first { $0.id == playbackEditContext.djClips[track.id] }
            : track.clips.last { $0.position <= model.playhead && model.playhead < $0.finish }
        let deckClip = selectedOnTrack.first { $0.id == model.clipID } ?? selectedOnTrack.first
            ?? clipUnderPlayhead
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
                mixer: track.djMixer, volume: track.volume, meters: model.playbackMeters, trackID: track.id,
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
            if BuildEdition.isPro { trackEffectSlot(track, height: buttonHeight) }
        }
        .padding(.vertical, verticalPadding)
    }

    private func updatePlaybackEditContext() {
        let position = model.playhead
        var context = PlaybackEditContext()
        if let clip = model.selectedClip {
            context.canEditSelectedClip = position > clip.position && position < clip.finish
        }
        if showDJTrackControls {
            for track in model.session.tracks {
                context.djClips[track.id] = track.clips.last {
                    $0.position <= position && position < $0.finish
                }?.id
            }
        }
        if context != playbackEditContext { playbackEditContext = context }
    }

    private func canEditAtPlayhead(_ clip: TimelineClip) -> Bool {
        if model.timelinePlaying, model.clipID == clip.id { return playbackEditContext.canEditSelectedClip }
        let time = model.playhead
        return time > clip.position && time < clip.finish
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

    private func trackTimeline(_ track: TrackLane, width: Double, plots: [TimelineDrawingPlot],
                               ticks: TimelineTickScale, snapGuide: TimelineSnapGuide?) -> some View {
        let placements = dragPreview?.destination?.placements ?? []
        let receiving = placements.contains { $0.trackID == track.id }
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(model.trackID == track.id ? trackColor : canvasColor)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    guard model.busy == nil else { return }
                    model.select(nil, track: track.id)
                    model.seek(snapMusicalTime(value.location.x / scale))
                })
                .simultaneousGesture(marqueeGesture)
                .contextMenu { laneContextMenu(track) }
            if receiving { Rectangle().fill(accent.opacity(0.055)).allowsHitTesting(false) }
            ForEach(plots) { region in
                trackTimelineContent(track, plot: region.bounds, ticks: ticks, placements: placements)
            }
            if let snapGuide, plots.contains(where: { $0.bounds.contains(snapGuide.time * scale) }) {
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

    @ViewBuilder
    private func trackTimelineContent(_ track: TrackLane, plot: ClosedRange<Double>,
                                      ticks: TimelineTickScale, placements: [TimelineClipPlacement]) -> some View {
        let drawableClips = track.clips.compactMap { clip -> TimelineDrawableClip? in
            let visible = adjustedClip(clip)
            guard let slice = TimelineDrawingSlice(start: visible.position * scale,
                width: max(5, visible.duration * scale), plot: plot) else { return nil }
            return TimelineDrawableClip(original: clip, visible: visible, slice: slice)
        }
        let previewClips = placements.filter { $0.trackID == track.id }
        if ticks.isMusical {
            let occupied = drawableClips.map { $0.slice.origin...($0.slice.origin + $0.slice.width) }
                + previewClips.map { $0.clip.position * scale...($0.clip.position * scale + max(5, $0.clip.duration * scale)) }
            TimelineGrid(plot: plot, scale: scale, ticks: ticks, occupied: occupied)
                .frame(width: plot.upperBound - plot.lowerBound)
                .offset(x: plot.lowerBound)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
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
        ForEach(previewClips) { placement in
            if let slice = TimelineDrawingSlice(start: placement.clip.position * scale,
                width: max(5, placement.clip.duration * scale), plot: plot) {
                dropGhost(placement.clip, tint: color(for: track), slice: slice)
                    .allowsHitTesting(false)
                    .offset(x: slice.origin, y: 6)
            }
        }
        crossfades(in: track, placements: placements, plot: plot)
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
            guard let lane = laneGeometry.frames[track.id], lane.intersects(frame) else { continue }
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
                if let destination, let previous = dragPreview?.destination,
                   previous.placements == destination.placements, previous.guide == destination.guide,
                   previous.followsPointer == destination.followsPointer { return }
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
                                        at: destination.pointerTime, snapTolerance: placementSnapTolerance)
                    }
                case .segment:
                    model.add(id, to: destination.track, at: destination.pointerTime, snapTolerance: placementSnapTolerance)
                case .clip:
                    model.move(id, to: destination.track, at: destination.pointerTime, snapTolerance: placementSnapTolerance)
                }
            }
    }

    private func dropTarget(_ value: DragGesture.Value, id: UUID, kind: TimelineDragKind) -> DropDestination? {
        guard let (track, frame) = laneAt(value.location) else { return nil }
        var time = (value.location.x - frame.minX) / scale
        var beatOffset = 0.0
        if kind == .clip, let origin = model.movePreviewOrigin(id),
           let originFrame = laneGeometry.frames[origin.trackID] {
            let clip = origin.clip
            let grabOffset = (value.startLocation.x - originFrame.minX) / scale - clip.position
            time -= min(clip.duration, max(0, grabOffset))
            beatOffset = origin.firstBeatOffset
        } else if kind == .song, let firstBeat = model.media(id)?.firstBeat, firstBeat.isFinite, firstBeat >= 0 {
            beatOffset = firstBeat
        }
        let musicalGuide: TimelineSnapGuide?
        let unsnappedTime = time
        if let grid = activeMusicalSnap {
            let placement = grid.clipPlacement(at: time, beatOffset: beatOffset, division: musicalSnapDivision)
            time = placement.position
            musicalGuide = TimelineSnapGuide(time: placement.beatTime, target: .beat)
        } else {
            musicalGuide = nil
        }
        if kind == .clip {
            let preview = model.movePreviewWithSnap(id, to: track, at: time, snapTolerance: placementSnapTolerance)
            guard let anchor = preview.placements.first(where: { $0.id == id }) else { return nil }
            let guide = abs(anchor.clip.position - time) < 1e-6 ? musicalGuide ?? preview.guide : preview.guide
            if musicalGuide != nil, let leading = preview.placements.map(\.clip.position).min(),
               let trailing = preview.placements.map(\.clip.position).max() {
                let offset = TimelineZoom.dragPreviewOffset(pointer: unsnappedTime, anchor: anchor.clip.position,
                                                           leading: leading, trailing: trailing)
                let display = preview.placements.map { placement in
                    var clip = placement.clip
                    clip.position += offset
                    return TimelineClipPlacement(trackID: placement.trackID, clip: clip)
                }
                return DropDestination(track: track, pointerTime: time, placements: display,
                                       guide: guide, followsPointer: abs(offset * scale) > 0.5)
            }
            return DropDestination(track: track, pointerTime: time, placements: preview.placements, guide: guide)
        }
        let preview = kind == .song
            ? model.songDropPreview(id, track: track, at: time, snapTolerance: placementSnapTolerance)
            : model.segmentDropPreview(id, track: track, at: time, snapTolerance: placementSnapTolerance)
        guard let preview else { return nil }
        var clip = preview.clip
        clip.id = id
        let guide = abs(clip.position - time) < 1e-6 ? musicalGuide ?? preview.guide : preview.guide
        return DropDestination(track: track, pointerTime: time,
                               placements: [TimelineClipPlacement(trackID: track, clip: clip)], guide: guide)
    }

    private func laneAt(_ point: CGPoint) -> (UUID, CGRect)? {
        guard timelineViewport.contains(point), point.x >= timelineViewport.minX + trackHeaderWidth,
              let lane = laneGeometry.frames.first(where: { $0.value.contains(point) }) else { return nil }
        return (lane.key, lane.value)
    }

    private func placeDroppedAudio(_ urls: [URL], at point: CGPoint) -> Bool {
        let audioFiles = urls.filter(\.isFileURL)
        guard !audioFiles.isEmpty else { return false }
        if model.handleAuditionSessionSelection(audioFiles) { return true }
        if mode == .arrangement {
            guard model.busy == nil else { return false }
            model.importSources(audioFiles, seedTimeline: false)
            return true
        }
        if mode == .multitrack, let (track, frame) = laneAt(point) {
            return model.dropSongs(audioFiles, on: track, at: (point.x - frame.minX) / scale,
                                   snapTolerance: placementSnapTolerance, musicalGrid: activeMusicalSnap,
                                   division: musicalSnapDivision)
        }
        guard let track = model.selectedTrack?.id ?? model.session.tracks.first?.id else { return false }
        return model.dropSongs(audioFiles, on: track, at: nil)
    }

    private func loadWaveforms(for request: WaveformLoadRequest) async {
        guard !Task.isCancelled else { return }
        let sourceIDs = Set(request.sourceIDs)
        if waveforms.keys.contains(where: { !sourceIDs.contains($0) }) {
            waveforms = waveforms.filter { sourceIDs.contains($0.key) }
        }
        // Arrangement already displays its source overview. Defer sample-accurate
        // waveforms until the source or multitrack editor is visible.
        guard request.displaysWaveforms else { return }
        for id in request.sourceIDs where waveforms[id] == nil {
            guard !Task.isCancelled else { return }
            guard let audio = model.sourceAudio(id) else { continue }
            let display = await Task.detached(priority: .utility) { AudioEnvelope(audio) }.value
            guard !Task.isCancelled else { return }
            waveforms[id] = display
        }
    }

    @ViewBuilder
    private func crossfades(in track: TrackLane, placements: [TimelineClipPlacement],
                            plot: ClosedRange<Double>) -> some View {
        let movedIDs = Set(placements.map(\.id))
        let incoming = placements.filter { $0.trackID == track.id }.map(\.clip)
        let laneChanges = !movedIDs.isEmpty && (!incoming.isEmpty || track.clips.contains { movedIDs.contains($0.id) })
        let draft = laneChanges
            ? (track.clips.filter { !movedIDs.contains($0.id) } + incoming).sorted { $0.position < $1.position }
            : []
        let predecessors = Dictionary(zip(draft, draft.dropFirst()).map { left, right in
            (right.id, left)
        }, uniquingKeysWith: { _, latest in latest })
        ForEach(model.crossfadeWindows(in: track)) { window in
            if !movedIDs.contains(window.outgoingClipID), !movedIDs.contains(window.incomingClipID),
               window.isFixed || !laneChanges || predecessors[window.incomingClipID]?.id == window.outgoingClipID {
                crossfade(window, plot: plot)
            }
        }
        ForEach(draft.dropFirst()) { right in
            if let left = predecessors[right.id], movedIDs.contains(left.id) || movedIDs.contains(right.id),
               left.position < right.position, right.position < left.finish, left.finish < right.finish {
                crossfadeOverlay(start: right.position, end: left.finish, plot: plot)
            }
        }
    }

    private func crossfade(_ window: CrossfadeWindow, plot: ClosedRange<Double>) -> some View {
        let preview = joinPreview.flatMap { $0.id == window.id ? $0 : nil }
        let visible = preview ?? window
        return ZStack(alignment: .topLeading) {
            crossfadeOverlay(start: visible.start, end: visible.end, bend: visible.bend, plot: plot)
            if tool == .pointer, marquee == nil {
                if window.duration * scale >= 36 || (preview != nil && activeJoinEdge == .leading) {
                    crossfadeHandle(window, visible: visible, side: .leading, plot: plot)
                }
                crossfadeHandle(window, visible: visible, side: .trailing, plot: plot)
            }
        }
    }

    @ViewBuilder
    private func crossfadeHandle(_ window: CrossfadeWindow, visible: CrossfadeWindow,
                                 side: CrossfadeHandleSide, plot: ClosedRange<Double>) -> some View {
        let center = (side == .leading ? visible.start : visible.end) * scale
        let active = joinPreview?.id == window.id && activeJoinEdge == side
        if plot.contains(center) || active {
            fadeGrip(outgoing: side == .leading, tint: .orange)
                .accessibilityLabel(side == .leading ? "交叉淡化左側手把" : "交叉淡化右側手把")
                .gesture(joinDrag(window, side: side))
                .overlay(alignment: .bottomTrailing) {
                    if active {
                        fadeReadout(seconds: visible.duration, bend: visible.bend)
                            .fixedSize().offset(y: 23)
                    }
                }
                .offset(x: max(0, center - fadeGripSize / 2), y: 6)
        }
    }

    @ViewBuilder
    private func crossfadeOverlay(start: Double, end: Double, bend: Double = 0, plot: ClosedRange<Double>) -> some View {
        if end > start, let slice = TimelineDrawingSlice(start: start * scale, width: max(1, (end - start) * scale), plot: plot) {
            CrossfadeCurves(fractions: slice.fractions, bend: bend)
                .frame(width: slice.width, height: laneHeight - 22)
                .offset(x: slice.origin, y: 15)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func joinDrag(_ window: CrossfadeWindow, side: CrossfadeHandleSide) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("editor-surface"))
            .updating($joinDragActive) { _, active, _ in active = true }
            .onChanged { value in
                guard model.busy == nil else { return }
                activeJoinEdge = side
                let adjustment = fadeDragDelta(value.translation)
                joinPreview = model.crossfadePreview(on: window.incomingTrackID, incoming: window.incomingClipID,
                    seconds: max(0, window.duration + side.widthDirection * 2 * adjustment.seconds),
                    bend: window.bend + adjustment.bend)
            }
            .onEnded { value in
                joinPreview = nil
                activeJoinEdge = nil
                guard model.busy == nil else { return }
                let adjustment = fadeDragDelta(value.translation)
                model.resizeCrossfade(on: window.incomingTrackID, incoming: window.incomingClipID,
                    seconds: max(0, window.duration + side.widthDirection * 2 * adjustment.seconds),
                    bend: window.bend + adjustment.bend)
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
        if let source = model.media(clip.source), source.duration > 0, clip.end > clip.start {
            let pointsPerSecond = max(scale / clip.rate, 5 / (clip.end - clip.start))
            let sourceWidth = source.duration * pointsPerSecond
            let cropStart = max(0, clip.start * pointsPerSecond + slice.offset)
            let cropEnd = min(sourceWidth, cropStart + slice.width)
            let tileWidth = 1024.0
            if sourceWidth.isFinite, cropEnd > cropStart, cropEnd / tileWidth < Double(Int.max) {
                // Anchor tiles to source samples so a clip move or trim changes their offsets rather than their paths.
                let first = Int(floor(cropStart / tileWidth))
                let end = Int(ceil(cropEnd / tileWidth))
                ZStack(alignment: .topLeading) {
                    ForEach(first..<end, id: \.self) { tile in
                        let left = Double(tile) * tileWidth
                        let right = min(sourceWidth, left + tileWidth)
                        Group {
                            if let envelope = waveforms[clip.source] {
                                StereoWaveform(envelope: envelope, sourceStart: left / sourceWidth,
                                               sourceEnd: right / sourceWidth, color: tint.opacity(0.95),
                                               gain: clip.gainLinear)
                            } else {
                                WaveStripe(values: source.waveform, sourceStart: left / sourceWidth,
                                           sourceEnd: right / sourceWidth, color: tint.opacity(0.9),
                                           gain: clip.gainLinear)
                            }
                        }
                        .frame(width: right - left)
                        .offset(x: left - cropStart)
                    }
                }
                .frame(width: slice.width, alignment: .leading)
                .clipped()
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func clipGainLine(_ clip: TimelineClip, slice: TimelineDrawingSlice,
                              editing: ClipGainAutomation.Editing? = nil) -> some View {
        if gainLineVisible, clip.end > clip.start {
            ClipGainAutomation(clip: clip,
                               displayedSourceRange: slice.sourceTime(in: clip, at: 0)...slice.sourceTime(in: clip, at: slice.width),
                               size: CGSize(width: slice.width, height: laneHeight - 12),
                               editing: editing)
        }
    }

    @ViewBuilder
    private func clipPanLine(_ clip: TimelineClip, slice: TimelineDrawingSlice,
                             editing: ClipPanAutomation.Editing? = nil) -> some View {
        if panLineVisible, clip.end > clip.start {
            ClipPanAutomation(clip: clip,
                              sourceRange: slice.sourceTime(in: clip, at: 0)...slice.sourceTime(in: clip, at: slice.width),
                              size: CGSize(width: slice.width, height: laneHeight - 12),
                              gainLineVisible: gainLineVisible,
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
            shape.strokeBorder(selected ? accent : tint.opacity(0.45), lineWidth: selected ? 2 : 1)
            ClipFadeShape(inFraction: visible.fadeIn / max(visible.duration, 0.001),
                          outFraction: visible.fadeOut / max(visible.duration, 0.001),
                          inBend: visible.fadeInBend ?? 0, outBend: visible.fadeOutBend ?? 0,
                          fractions: slice.fractions)
                .foregroundStyle(tint)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { value in
            if tool == .razor {
                let time = (slice.origin + value.location.x) / scale
                if let cut = razorCut(clip, at: time, bypass: bypassTimelineSnap) {
                    model.splitWithRazor(clip.id, at: cut)
                    razorGuide.clear()
                }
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
                remove: { id in model.removeClipGainPoint(id, from: clip.id) },
                snapSourceTime: { snapAutomationTime($0, in: clip) }
            ) : nil)
        }
        .overlay(alignment: .topLeading) {
            let editing = tool == .pointer && model.busy == nil && dragPreview == nil && edgePreview == nil
            clipPanLine(visible, slice: slice, editing: editing ? .init(
                select: { selectBlock(clip, in: track) },
                setBalance: { value in model.setClipPan(value, on: clip.id) },
                add: { time, pan in model.addClipPanPoint(to: clip.id, at: time, pan: pan) },
                move: { id, time, pan in model.moveClipPanPoint(id, in: clip.id, to: time, pan: pan) },
                remove: { id in model.removeClipPanPoint(id, from: clip.id) },
                snapSourceTime: { snapAutomationTime($0, in: clip) }
            ) : nil)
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
        .overlay(alignment: .topLeading) {
            clipMarkerOverlay(visible, slice: slice).allowsHitTesting(tool != .razor)
        }
        .overlay(alignment: .topLeading) {
            if showHandles && width >= 33 && tool == .pointer {
                let duration = max(visible.duration, 0.001)
                let inX = min(1, visible.fadeIn / duration) * slice.fullWidth - slice.offset
                let outX = (1 - min(1, visible.fadeOut / duration)) * slice.fullWidth - slice.offset
                fadeHandle(.fadeIn, clip: clip, x: inX, width: width, y: 15)
                fadeHandle(.fadeOut, clip: clip, x: outX, width: width,
                           y: abs(inX - outX) < fadeGripSize ? 15 + fadeGripSize : 15)
            }
        }
        .clipped()
        .opacity(silenced ? 0.48 : 1)
        .accessibilityLabel("\(clip.title)，\(formatTime(clip.position)) 開始")
        .contextMenu { clipContextMenu(clip, in: track) }
        .modifier(TimelineRazorHover(enabled: tool == .razor) { phase in
            switch phase {
            case .active(let point):
                TimelineRazorHover.cursor.set()
                let time = (slice.origin + point.x) / scale
                razorGuide.update(clip: clip, sliceOrigin: slice.origin, time: time,
                                  cut: razorCut(clip, at: time, bypass: bypassTimelineSnap))
            case .ended:
                if razorGuide.clear(clipID: clip.id, sliceOrigin: slice.origin) { NSCursor.arrow.set() }
            }
        })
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

    private func razorCut(_ clip: TimelineClip, at time: Double, bypass: Bool) -> TimelineRazorCut? {
        model.razorCut(in: clip, at: time, snap: !bypass,
                       edgeTolerance: trimSnapTolerance, sourceBeatTolerance: edgeSnapTolerance,
                       musicalGrid: musicalGrid, division: musicalSnapDivision)
    }

    private func refreshRazorGuide(bypass: Bool) {
        guard tool == .razor, let pointer = razorGuide.pointer else { return }
        razorGuide.update(clip: pointer.clip, sliceOrigin: pointer.sliceOrigin, time: pointer.time,
                          cut: razorCut(pointer.clip, at: pointer.time, bypass: bypass))
    }

    private func splitAtPlayhead() {
        model.splitAtPlayhead(musicalGrid: mode == .multitrack ? activeMusicalSnap : nil,
                              division: musicalSnapDivision)
    }

    @ViewBuilder
    private func firstBeatMarker(for clip: TimelineClip, slice: TimelineDrawingSlice) -> some View {
        if musicalTimeline, let beat = model.firstBeatTime(in: clip) {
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

    private func requestMergeSelectedClips() {
        guard model.canMergeSelectedClips else { return }
        if model.canMergeSelectedClipsDirectly {
            model.mergeSelectedClips()
            return
        }

        let alert = NSAlert()
        alert.messageText = AppText.label("另存音檔並合併方塊？")
        alert.informativeText = AppText.label("會先儲存編輯檔，再把所選方塊另存成 WAV，放在 Conformed Files。與其他方塊的交錯淡化需重設。")
        alert.addButton(withTitle: AppText.label("儲存並合併"))
        alert.addButton(withTitle: AppText.label("取消"))
        if alert.runModal() == .alertFirstButtonReturn { model.saveAndMergeSelectedClipsAsAudio() }
    }

    @ViewBuilder
    private func clipContextMenu(_ clip: TimelineClip, in track: TrackLane) -> some View {
        let partOfSelection = model.selectedClipIDs.contains(clip.id)
        let pair = partOfSelection && model.selectedClipIDs.count == 2
        let targets = partOfSelection ? model.selectedClipIDs : model.groupedClipIDs(containing: clip.id)
        let muted = !targets.isEmpty && model.session.tracks.lazy.flatMap(\.clips)
            .filter { targets.contains($0.id) }.allSatisfy(\.muted)
        if pair {
            Button("合併方塊", systemImage: "arrow.triangle.merge", action: requestMergeSelectedClips)
                .disabled(!model.canMergeSelectedClips)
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
        if gainLineVisible {
            Button("在播放頭新增音量點") {
                let time = snapAutomationTime(clip.start + (model.playhead - clip.position) * clip.rate, in: clip)
                model.addClipGainPoint(to: clip.id, at: time,
                                       decibels: ClipGainEnvelope(clip.gainPoints ?? []).decibels(at: time))
            }
            .disabled(model.busy != nil || model.playhead < clip.position || model.playhead > clip.finish)
        }
        Button("在播放頭切開") {
            model.select(clip.id, track: track.id)
            splitAtPlayhead()
        }
        .disabled(model.busy != nil || model.playhead <= clip.position || model.playhead >= clip.finish)
        Menu("裁至播放頭") {
            Button("將開頭裁到播放頭") { trimToPlayhead(clip, leading: true) }
            Button("將結尾裁到播放頭") { trimToPlayhead(clip, leading: false) }
        }
        .disabled(model.busy != nil || !canEditAtPlayhead(clip))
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

    @ViewBuilder
    private func fadeHandle(_ edge: ClipEdge, clip: TimelineClip, x: Double, width: Double, y: Double) -> some View {
        let preview = edgePreview.flatMap { $0.id == clip.id && $0.edge == edge ? $0 : nil }
        if (0...width).contains(x) || preview != nil {
            fadeGrip(outgoing: edge == .fadeOut, tint: accent)
                .accessibilityLabel(edge.title)
                .gesture(edgeDrag(edge, clip: clip))
                .overlay(alignment: .bottomLeading) {
                    if let preview {
                        fadeReadout(seconds: preview.seconds, bend: preview.bend)
                            .fixedSize().offset(y: 23)
                    }
                }
                .offset(x: min(max(0, x - fadeGripSize / 2), width - fadeGripSize), y: y)
        }
    }

    private func fadeGrip(outgoing: Bool, tint: Color) -> some View {
        Image(systemName: "line.diagonal")
            .font(.system(size: 10, weight: .heavy))
            .rotationEffect(.degrees(outgoing ? 90 : 0))
            .foregroundStyle(tint)
            .frame(width: fadeGripSize, height: fadeGripSize)
            .background(canvasColor.opacity(0.96), in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.8)) }
            .contentShape(Rectangle())
            .help("左右拖曳改時間，上下拖曳改淡化曲線")
    }

    private func fadeReadout(seconds: Double, bend: Double) -> some View {
        Text(verbatim: String(format: "%.0f ms  ·  %+.0f%%", seconds * 1000, bend * 100))
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(canvasColor, in: RoundedRectangle(cornerRadius: 4))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func fadeDragDelta(_ translation: CGSize) -> (seconds: Double, bend: Double) {
        (Double(translation.width) / scale, -Double(translation.height) / 100)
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
            .foregroundStyle(edge.isStretch ? accent : textStrong)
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
                edgePreview = edgeAdjustment(edge, clip: clip, translation: value.translation)
            }
            .onEnded { value in
                edgePreview = nil
                guard model.busy == nil, track == nil || model.selectedClipIDs.contains(clip.id) else { return }
                let adjustment = edgeAdjustment(edge, clip: clip, translation: value.translation)
                switch edge {
                case .fadeIn, .fadeOut:
                    model.adjustClipFade(clip.id, leading: edge == .fadeIn, seconds: adjustment.seconds,
                                         bend: adjustment.bend)
                case .trimStart, .trimEnd:
                    model.trimClip(clip.id, leading: edge == .trimStart,
                                   sourceTime: adjustment.seconds, preservePlacement: true)
                case .stretchStart, .stretchEnd:
                    model.stretchClip(clip.id, rate: adjustment.rate, position: adjustment.position)
                }
            }
    }

    private func edgeAdjustment(_ edge: ClipEdge, clip: TimelineClip, translation: CGSize) -> ClipEdgePreview {
        let (delta, bendDelta) = fadeDragDelta(translation)
        var preview = ClipEdgePreview(id: clip.id, edge: edge, seconds: 0,
                                     rate: clip.rate, position: clip.position)
        switch edge {
        case .fadeIn:
            preview.seconds = min(clip.duration, max(0, clip.fadeIn + delta))
            preview.bend = FadeCurve.clampedBend((clip.fadeInBend ?? 0) + bendDelta)
        case .fadeOut:
            preview.seconds = min(clip.duration, max(0, clip.fadeOut - delta))
            preview.bend = FadeCurve.clampedBend((clip.fadeOutBend ?? 0) + bendDelta)
        case .trimStart, .trimEnd:
            let leading = edge == .trimStart
            let sourceEdge = leading ? clip.start : clip.end
            let bypass = bypassTimelineSnap
            let adjustment = model.trimPreview(clip.id, leading: leading, sourceTime: sourceEdge + delta * clip.rate,
                                               snapTolerance: bypass ? 0 : snapTolerance,
                                               musicalGrid: activeMusicalSnap, division: musicalSnapDivision,
                                               sourceBeatTolerance: bypass ? 0 : edgeSnapTolerance)
            preview.seconds = adjustment?.sourceTime ?? sourceEdge
            preview.guide = adjustment?.guide
            if leading { preview.position = max(0, clip.position + (preview.seconds - clip.start) / clip.rate) }
        case .stretchStart, .stretchEnd:
            let leading = edge == .stretchStart
            let sourceLength = clip.end - clip.start
            let maxLength = leading ? min(clip.finish, sourceLength * 2) : sourceLength * 2
            let edgeTime = leading ? clip.position : clip.finish
            let limits = leading ? (clip.finish - maxLength)...max(clip.finish - maxLength, clip.finish - sourceLength / 2)
                : (clip.position + sourceLength / 2)...(clip.position + maxLength)
            let target = snapMusicalTime(edgeTime + delta, in: limits)
            let proposed = leading ? clip.finish - target : target - clip.position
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
        case .fadeIn:
            visible.fadeIn = preview.seconds
            visible.fadeInBend = preview.bend
        case .fadeOut:
            visible.fadeOut = preview.seconds
            visible.fadeOutBend = preview.bend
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
            HStack(spacing: 7) {
                Text("調整").font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                Button { inspectorSectionsOpen.toggle() } label: {
                    Label("右側內容", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 24)
                        .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("勾選要顯示的右側區塊")
                .popover(isPresented: $inspectorSectionsOpen, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 7) {
                        InspectorSectionMenuOptions()
                    }
                    .padding(12)
                    .frame(minWidth: 205, alignment: .leading)
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if let track = model.selectedTrack {
                        InspectorDisclosure(.track) { trackControls(track) }
                    }
                    if model.selectedClipIDs.count == 1, let clip = model.selectedClip {
                        clipControls(clip)
                    } else if model.selectedClipIDs.count > 1 {
                        groupControls
                    } else if tutorialHintsEnabled {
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
            InspectorDisclosure(.clip) {
                Text("已選取 \(model.selectedClipIDs.count) 個方塊")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                if model.selectedClipIDs.count == 2 {
                    Button("合併方塊", systemImage: "arrow.triangle.merge", action: requestMergeSelectedClips)
                        .buttonStyle(EditorButton())
                        .disabled(!model.canMergeSelectedClips)
                }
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
            eightCountPicker()
            InspectorDisclosure(.fades) {
                groupFade("淡入", value: $groupFadeInMS) { model.setSelectedFades(fadeIn: $0 / 1000) }
                groupFade("淡出", value: $groupFadeOutMS) { model.setSelectedFades(fadeOut: $0 / 1000) }
            }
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
            if model.media(clip.source)?.bpm != nil {
                eightCountPicker(clip)
            }
            guidedInspectorDisclosure(.stems, tip: .stem) { stemControls(clip) }
            if BuildEdition.isPro {
                guidedInspectorDisclosure(.continuousEffects, tip: .continuousEffects) {
                    ClipContinuousFXControls(settings: clip.continuousFXSettings) {
                        presentFirstUse(.continuousEffects)
                        model.setClipContinuousFX($0, on: clip.id)
                    }
                    .id(clip.id)
                }
                guidedInspectorDisclosure(.outEffects, tip: .outEffects) { clipOutControls(clip) }
            }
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
            InspectorDisclosure(.targetLength) { TargetLengthPanel(model: model, clip: clip) }
            Button("移除方塊", systemImage: "trash", role: .destructive, action: model.removeClip)
                .buttonStyle(EditorButton())
        }
        .font(.system(size: 12))
        .disabled(model.busy != nil)
    }

    private func guidedInspectorDisclosure<Content: View>(_ section: InspectorSection, tip: FirstUseTip,
                                                          @ViewBuilder content: () -> Content) -> some View {
        InspectorDisclosure(section, guide: firstUsePresentation(for: tip), guideOnHover: tip != .eightCounts,
                            onGuideInteraction: BuildEdition.isPro ? { presentFirstUse(tip) } : nil,
                            content: content)
    }

    private func trimToPlayhead(_ clip: TimelineClip, leading: Bool) {
        guard model.playhead > clip.position, model.playhead < clip.finish else { return }
        let time = activeMusicalSnap?.splitTime(model.playhead, in: clip, division: musicalSnapDivision) ?? model.playhead
        let sourceTime = clip.start + (time - clip.position) * clip.rate
        model.trimClip(clip.id, leading: leading, sourceTime: sourceTime, preservePlacement: true)
    }

    private func stemControls(_ clip: TimelineClip) -> some View {
        let available = model.hasStems(for: clip)
        let active = model.activeStems(for: clip)
        let canRestoreOriginal = active.count < StemPart.allCases.count
            || (clip.stemSelection != nil && model.media(clip.source)?.wholeSongStemParts == nil)
        return VStack(alignment: .leading, spacing: 6) {
            if canRestoreOriginal || !available {
                HStack {
                    Spacer(minLength: 2)
                    if canRestoreOriginal {
                        Button("回到原曲") {
                            presentFirstUse(.stem)
                            model.restoreOriginalStems(on: clip.id)
                        }
                    }
                    if !available {
                        Button("讀取 Stem") {
                            presentFirstUse(.stem)
                            model.prepareStems(for: clip.id)
                        }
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
                        presentFirstUse(.stem)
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
                        Button("只聽\(AppText.label(stemTitle(part)))") {
                            presentFirstUse(.stem)
                            model.isolateStem(part, on: clip.id)
                        }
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
        case .melody: "旋律"
        case .bass: "Bass"
        case .drums: "鼓聲"
        }
    }

    private func clipOutControls(_ clip: TimelineClip) -> some View {
        ClipOutControls(clip: clip, onSelect: {
            presentFirstUse(.outEffects)
            model.setClipOutPreset($0, on: clip.id, enable: clip.isOutEffectEnabled)
        }, onToggle: {
            presentFirstUse(.outEffects)
            model.setClipOutEnabled($0, on: clip.id)
        }, onDivision: {
            presentFirstUse(.outEffects)
            model.setClipOutBeatDivision($0, on: clip.id)
        }, onMix: {
            presentFirstUse(.outEffects)
            model.setClipOutStrength($0, on: clip.id)
        }, onRoute: {
            presentFirstUse(.outEffects)
            model.setClipOutEffectRoute($0, on: clip.id)
        })
        .id(clip.id)
    }

    @ViewBuilder
    private func eightCountPicker(_ clip: TimelineClip? = nil) -> some View {
        let slices = model.selectedEightCountSlices
        if !slices.isEmpty {
            guidedInspectorDisclosure(.eightCounts, tip: .eightCounts) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 29, maximum: 44), spacing: 6)],
                          alignment: .leading, spacing: 6) {
                    ForEach(slices) { slice in
                        let selected = selectedEightCounts.contains(slice.index)
                        Button {
                            presentFirstUse(.eightCounts)
                            if selected { selectedEightCounts.remove(slice.index) }
                            else { selectedEightCounts.insert(slice.index) }
                        } label: {
                            Text(verbatim: slice.index.formatted())
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: 29)
                                .foregroundStyle(selected ? BeatBlocksPalette.onAccent : textStrong)
                                .background(selected ? accent : trackColor, in: RoundedRectangle(cornerRadius: 5))
                                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(edge) }
                        }
                        .buttonStyle(.plain)
                        .help("\(formatTime(slice.start, precise: true)) – \(formatTime(slice.end, precise: true))")
                        .accessibilityLabel("第 \(slice.index) 個八拍")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                HStack {
                    Button("保留所選", action: {
                        model.keepEightCounts(selectedEightCounts)
                        clearEightCountSelection()
                    })
                    .buttonStyle(EditorButton(primary: true))
                    .disabled(selectedEightCounts.isEmpty)
                    if !selectedEightCounts.isEmpty {
                        Button("清除", action: clearEightCountSelection)
                    }
                }
                if let clip, model.eightCountRemainderBoundary(for: clip, slices: model.eightCountSlices(for: clip)) != nil {
                    Button("切開不足八拍", systemImage: "scissors") {
                        presentFirstUse(.eightCounts)
                        model.splitEightCountRemainder()
                    }
                    .buttonStyle(EditorButton())
                }
            }
            .onChange(of: slices) { _, _ in clearEightCountSelection() }
            .disabled(model.busy != nil)
        }
    }

    private func clearEightCountSelection() {
        selectedEightCounts.removeAll()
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
                Text(AppText.status(model.status)).lineLimit(1)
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
    static let hiddenPreference = "beatblocks.hiddenInspectorSections"
    static var available: [Self] { allCases.filter(\.isAvailable) }

    case track, clip, playback, eightCounts, stems, continuousEffects, outEffects, clipTime
    case fades, crossfade, tempoSync, targetLength, timingWarnings

    private var isAvailable: Bool {
        BuildEdition.isPro || (self != .continuousEffects && self != .outEffects)
    }

    func isVisible(in hidden: String) -> Bool {
        isAvailable && !hidden.split(separator: ",").contains(Substring(rawValue))
    }

    var title: String {
        switch self {
        case .track: "音軌"
        case .clip: "段落"
        case .playback: "速度與拍格"
        case .eightCounts: "八拍選段"
        case .stems: "Stem"
        case .continuousEffects: "持續效果"
        case .outEffects: "片尾效果"
        case .clipTime: "片段時間"
        case .fades: "淡入淡出"
        case .crossfade: "交錯淡出淡入"
        case .tempoSync: "同步 BPM"
        case .targetLength: "預計剪短長度"
        case .timingWarnings: "跑拍提醒"
        }
    }
}

private struct InspectorSectionMenuOptions: View {
    @AppStorage(InspectorSection.hiddenPreference) private var hiddenSections = ""

    var body: some View {
        ForEach(InspectorSection.available, id: \.self) { section in
            Toggle(AppText.label(section.title), isOn: visibility(of: section))
        }
        Divider()
        Button(AppText.label("顯示全部右側區塊")) { hiddenSections = "" }
            .disabled(InspectorSection.available.allSatisfy { $0.isVisible(in: hiddenSections) })
    }

    private func visibility(of section: InspectorSection) -> Binding<Bool> {
        Binding {
            section.isVisible(in: hiddenSections)
        } set: { visible in
            var hidden = Set(hiddenSections.split(separator: ",").map(String.init))
            if visible { hidden.remove(section.rawValue) }
            else { hidden.insert(section.rawValue) }
            hiddenSections = hidden.sorted().joined(separator: ",")
        }
    }
}

private struct InspectorDisclosure<Content: View>: View {
    let section: InspectorSection
    let label: LocalizedStringKey
    let guide: FirstUseGuidePresentation?
    let guideOnHover: Bool
    let onGuideInteraction: (() -> Void)?
    let content: Content
    @AppStorage(InspectorSection.hiddenPreference) private var hiddenSections = ""
    @State private var expanded: Bool

    init(_ section: InspectorSection, label: LocalizedStringKey? = nil, guide: FirstUseGuidePresentation? = nil,
         guideOnHover: Bool = false, onGuideInteraction: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.section = section
        self.label = label ?? LocalizedStringKey(section.title)
        self.guide = guide
        self.guideOnHover = guideOnHover
        self.onGuideInteraction = onGuideInteraction
        self.content = content()
        _expanded = State(initialValue: section != .clipTime && section != .targetLength)
    }

    private var expansion: Binding<Bool> {
        Binding {
            expanded
        } set: { value in
            guard value != expanded else { return }
            expanded = value
            onGuideInteraction?()
        }
    }

    var body: some View {
        if section.isVisible(in: hiddenSections) {
            DisclosureGroup(isExpanded: expansion) {
                VStack(alignment: .leading, spacing: 7) {
                    guideCard
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 5)
            } label: {
                let title = Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(textSoft)
                if guideOnHover, let onGuideInteraction {
                    title.onHover { hovering in
                        if hovering { onGuideInteraction() }
                    }
                } else {
                    title
                }
            }
            if !expanded { guideCard }
        }
    }

    @ViewBuilder
    private var guideCard: some View {
        if let guide {
            FirstUseGuideCard(presentation: guide, pointer: .above)
                .frame(maxWidth: 192, alignment: .leading)
                .environment(\.isEnabled, true)
        }
    }
}

private enum WorkspaceMode: Hashable { case source, multitrack, arrangement, mixer, mastering }

private struct WaveformLoadRequest: Equatable {
    let sourceIDs: [UUID]
    let displaysWaveforms: Bool
}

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
        case .razor: "移動滑鼠預覽切線，點擊切開。S 吸附至方塊邊緣或拍點，Option 暫停吸附"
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
    var followsPointer = false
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
    let bend: Double

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.orange.opacity(0.13)))
            var incoming = Path()
            var outgoing = Path()
            let height = max(1.0, Double(size.height) - 2)
            for step in 0...32 {
                let local = Double(step) / 32
                let time = fractions.lowerBound + local * (fractions.upperBound - fractions.lowerBound)
                let gain = FadeCurve.progress(time, bend: bend)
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

private enum CrossfadeHandleSide {
    case leading, trailing

    var widthDirection: Double { self == .leading ? -1 : 1 }
}

private enum ClipEdge {
    case fadeIn, fadeOut, trimStart, trimEnd, stretchStart, stretchEnd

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
    var bend: Double = 0
    var guide: TimelineSnapGuide?
}

private struct ClipGainPreview {
    let id: UUID
    let db: Double
}

private struct ClipFadeShape: View {
    let inFraction: Double
    let outFraction: Double
    let inBend: Double
    let outBend: Double
    let fractions: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            let start = max(0, min(inFraction, 1))
            let end = max(0, min(outFraction, 1))
            drawWedge(context, size: size, from: 0, to: start, bend: inBend)
            drawWedge(context, size: size, from: 1, to: 1 - end, bend: outBend)
        }
    }

    private func drawWedge(_ context: GraphicsContext, size: CGSize, from start: Double, to end: Double, bend: Double) {
        let lower = max(fractions.lowerBound, min(start, end))
        let upper = min(fractions.upperBound, max(start, end))
        let span = fractions.upperBound - fractions.lowerBound
        guard upper > lower, span > 0 else { return }
        func point(_ fraction: Double) -> CGPoint {
            let x = (fraction - fractions.lowerBound) / span * size.width
            let gain = FadeCurve.progress((fraction - start) / (end - start), bend: bend)
            return CGPoint(x: x, y: 2 + (1 - gain) * max(0, size.height - 4))
        }
        let leading = point(lower)
        let trailing = point(upper)
        var line = Path()
        line.move(to: leading)
        for step in 1...32 {
            line.addLine(to: point(lower + (upper - lower) * Double(step) / 32))
        }
        var shade = line
        shade.addLine(to: CGPoint(x: trailing.x, y: 2))
        shade.addLine(to: CGPoint(x: leading.x, y: 2))
        shade.closeSubpath()
        context.fill(shade, with: .color(canvasColor.opacity(0.52)))
        context.stroke(line, with: .color(accent.opacity(0.9)), lineWidth: 1.5)
    }
}

private final class TimelineLaneGeometry {
    // Drag and drop reads these frames. Publishing them would relayout the lanes again.
    var frames: [UUID: CGRect] = [:]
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

private struct PlaybackEditContext: Equatable {
    var canEditSelectedClip = false
    var djClips: [UUID: UUID] = [:]
}

private final class SourcePlaybackPosition {
    // Keep the last audible position without invalidating the editor on every playback tick.
    var lastElapsed: Double?
}

private struct TimelinePlaybackCursor: View {
    let running: Bool
    let position: () -> Double
    let scale: Double
    let plots: [TimelineDrawingPlot]
    let height: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { _ in
            let x = position() * scale
            ZStack(alignment: .topLeading) {
                if plots.contains(where: { $0.bounds.contains(x) }) {
                    Rectangle().fill(accent.opacity(0.85))
                        .frame(width: 1.5, height: height)
                        .offset(x: x)
                }
            }
            .frame(width: 1, height: height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private final class TimelineRazorGuide: ObservableObject {
    // Only the line observes pointer movement, so hovering does not redraw the waveforms.
    @Published private(set) var cut: TimelineRazorCut?
    private(set) var pointer: (clip: TimelineClip, sliceOrigin: Double, time: Double)?

    func update(clip: TimelineClip, sliceOrigin: Double, time: Double, cut: TimelineRazorCut?) {
        pointer = (clip, sliceOrigin, time)
        if self.cut != cut { self.cut = cut }
    }

    @discardableResult
    func clear(clipID: UUID? = nil, sliceOrigin: Double? = nil) -> Bool {
        if let clipID, let pointer, pointer.clip.id != clipID || pointer.sliceOrigin != sliceOrigin { return false }
        pointer = nil
        if cut != nil { cut = nil }
        return true
    }
}

private struct TimelineRazorLine: View {
    @ObservedObject var guide: TimelineRazorGuide
    let scale: Double
    let height: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let cut = guide.cut {
                Rectangle()
                    .fill(cut.snapped ? Color.cyan : accent.opacity(0.75))
                    .frame(width: cut.snapped ? 1.5 : 1, height: height)
                    .offset(x: cut.time * scale)
            }
        }
        .frame(width: 1, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TimelineRazorHover: ViewModifier {
    let enabled: Bool
    let onHover: (HoverPhase) -> Void

    static let cursor: NSCursor = {
        guard let symbol = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white])) else { return .crosshair }
        let image = NSImage(size: NSSize(width: 23, height: 23), flipped: false) { _ in
            let shadow = NSShadow()
            shadow.shadowColor = .black
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
            symbol.draw(in: NSRect(x: 2, y: 2, width: 19, height: 19))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 11.5))
    }()

    func body(content: Content) -> some View {
        if enabled {
            content.onContinuousHover(perform: onHover)
                .onDisappear { onHover(.ended) }
        } else {
            content
        }
    }
}

private func timelineTickIndices(in plot: ClosedRange<Double>, spacing: Double, origin: Double) -> Range<Int> {
    guard spacing.isFinite, spacing > 0 else { return 0..<0 }
    let lower = (plot.lowerBound - origin) / spacing
    let upper = (plot.upperBound - origin) / spacing
    guard abs(lower) < Double(Int.max / 2), abs(upper) < Double(Int.max / 2) else { return 0..<0 }
    let first = Int(ceil(lower - 1e-7))
    let end = max(first, min(first + 500, Int(floor(upper + 1e-7)) + 1))
    return first..<end
}

private struct TimelineGrid: View {
    let plot: ClosedRange<Double>
    let scale: Double
    let ticks: TimelineTickScale
    var isRuler = false
    var occupied: [ClosedRange<Double>] = []

    var body: some View {
        Canvas { canvas, size in
            var context = canvas
            if !occupied.isEmpty {
                var gaps = Path()
                var nextStart = plot.lowerBound
                for range in occupied.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    let gapEnd = min(range.lowerBound, plot.upperBound)
                    if gapEnd > nextStart {
                        gaps.addRect(CGRect(x: nextStart - plot.lowerBound, y: 0,
                                            width: gapEnd - nextStart, height: size.height))
                    }
                    nextStart = max(nextStart, range.upperBound)
                    if nextStart >= plot.upperBound { break }
                }
                if nextStart < plot.upperBound {
                    gaps.addRect(CGRect(x: nextStart - plot.lowerBound, y: 0,
                                        width: plot.upperBound - nextStart, height: size.height))
                }
                context.clip(to: gaps)
            }
            let origin = ticks.origin * scale
            func lines(spacing: Double, height: Double) -> Path {
                var path = Path()
                for tick in timelineTickIndices(in: plot, spacing: spacing, origin: origin) {
                    let x = origin + Double(tick) * spacing - plot.lowerBound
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

private struct WaveStripe: View {
    var values: [Float]
    var sourceStart: Double
    var sourceEnd: Double
    var color: Color
    var gain = 1.0
    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty, size.width > 0 else { return }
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

struct EditorButton: ButtonStyle {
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
