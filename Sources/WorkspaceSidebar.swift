import AppKit
import SwiftUI

private let sidebarPanel = BeatBlocksPalette.panel
private let sidebarRow = BeatBlocksPalette.control
private let sidebarAccent = BeatBlocksPalette.accent
private let sidebarMuted = BeatBlocksPalette.secondary

struct WorkspaceSidebar<SongGesture: Gesture, SegmentGesture: Gesture>: View {
    @ObservedObject var model: SessionModel
    let dragSong: (SourceMedia) -> SongGesture
    let dragSegment: (SourceSegment) -> SegmentGesture
    var permitsTimelineRecut = true
    @State private var editingGrid = false
    @State private var showingSerato = false
    @State private var openedSerato = false
    @AppStorage("beatblocks.sameSongTimingAlert") private var timingAlertsEnabled = true

    var body: some View {
        ZStack(alignment: .top) {
            ResizableSidebar(files: filesPane, segments: segmentsPane, history: historyPane)
                .opacity(showingSerato ? 0 : 1)
                .allowsHitTesting(!showingSerato)
                .accessibilityHidden(showingSerato)
            if BuildEdition.isPro && openedSerato {
                SeratoLibraryBrowser(isVisible: showingSerato, isImporting: model.busy != nil,
                                     previewURL: model.seratoPreviewURL, previewPlaying: model.playing,
                                     onPreview: model.toggleSeratoPreview,
                                     onImport: { model.importSources([$0], seedTimeline: false) },
                                     onClose: {
                                         model.stopSeratoPreview()
                                         showingSerato = false
                                     })
                    .opacity(showingSerato ? 1 : 0)
                    .allowsHitTesting(showingSerato)
                    .accessibilityHidden(!showingSerato)
            }
        }
        .background(sidebarPanel)
    }

    private var filesPane: some View {
        VStack(alignment: .leading, spacing: 7) {
            fileCommands
            HStack(spacing: 6) {
                Button(action: { model.chooseSource() }) {
                    Label("匯入音檔", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .foregroundStyle(sidebarAccent)
                        .background(sidebarAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .disabled(model.busy != nil)
                .help("選擇一首或多首音檔")
                if BuildEdition.isPro {
                    Button {
                        openedSerato = true
                        showingSerato = true
                    } label: {
                        Label("Serato 歌單", systemImage: "music.note.list")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 7)
                            .frame(height: 27)
                            .foregroundStyle(sidebarAccent)
                            .background(sidebarAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("瀏覽 Serato 歌單並匯入音檔")
                }
            }

            if model.session.sources.isEmpty {
                empty("也可從 Finder 拖入音檔")
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.session.sources) { source in fileRow(source) }
                    }
                    .padding(.bottom, 2)
                }
                .accessibilityLabel("已匯入音檔")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var fileCommands: some View {
        HStack(spacing: 7) {
            Menu("檔案", systemImage: "doc") {
                Button("新增 Session", action: model.newSession)
                Button(AppText.label("開啟 Session…"), action: model.open)
                RecentSessionsMenu(model: model)
                Button("開啟自動備份…", action: model.openAutomaticBackup)
            }
            Button("開啟", systemImage: "folder", action: model.open)
            Menu("儲存", systemImage: "square.and.arrow.down") {
                Button("儲存 Session") { model.save() }
                Button("另存 Session…") { model.save(saveAs: true) }
            }
        }
        .controlSize(.small)
        .disabled(model.busy != nil)
    }

    private func fileRow(_ source: SourceMedia) -> some View {
        let selected = model.sourceID == source.id
        let duration = formatTime(source.duration)
        return Button { model.sourceID = source.id } label: {
            HStack(spacing: 7) {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? sidebarAccent : sidebarMuted)
                    .frame(width: 15)
                Text(source.label)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 3)
                Text(duration)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(sidebarMuted)
                    .fixedSize()
            }
            .padding(.horizontal, 7)
            .frame(height: 29)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? sidebarAccent.opacity(0.12) : sidebarRow, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(source.label)，長度 \(duration)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(source.label)・可拖曳整首歌到時間軸")
        .gesture(dragSong(source))
        .disabled(model.busy != nil)
    }

    private var segmentsPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("分析段落").font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 3)
                if let source = model.selectedSource {
                    Text(source.bpm.map { String(format: "%.2f BPM", $0) } ?? AppText.label("拍速未確認"))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(sidebarMuted)
                    Button("拍格", systemImage: "metronome") { editingGrid.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(sidebarAccent)
                        .help("調整原曲的 BPM 和第一拍")
                        .accessibilityLabel("調整拍格")
                        .disabled(model.busy != nil)
                        .popover(isPresented: $editingGrid, arrowEdge: .trailing) {
                            BeatGridControls(model: model, source: source, permitsTimelineRecut: permitsTimelineRecut)
                                .id(source.id)
                        }
                }
            }
            if let source = model.selectedSource {
                if timingAlertsEnabled, let check = model.beatGridCheck(for: source.id) {
                    sourceTiming(check)
                }
                if permitsTimelineRecut, source.bpm != nil { recutControls(source) }
            }
            if let source = model.selectedSource, !source.segments.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(source.segments) { segment in segmentRow(segment) }
                    }
                    .padding(.bottom, 2)
                }
                .accessibilityLabel("\(source.label) 的分析段落")
            } else {
                empty("選取音檔查看分析段落")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.sourceID) { _, _ in editingGrid = false }
    }

    private func recutControls(_ source: SourceMedia) -> some View {
        let target = model.recutTarget(for: source.id)
        return VStack(alignment: .leading, spacing: 3) {
            Button("重新分析並切割", systemImage: "scissors") { model.reanalyzeAndRecut(source.id) }
                .controlSize(.small)
                .disabled(target == nil || model.busy != nil)
                .help("依目前的 BPM 和第一拍，重切時間軸上這首歌的自動段落")
            if let target {
                Text(AppText.format("%@ · %@ 開始", target.trackName, formatTime(target.position, precise: true)))
                    .lineLimit(1)
            } else {
                Text("請選取時間軸上的整首歌或完整的自動段落。")
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(sidebarMuted)
    }

    private func sourceTiming(_ check: BeatGridCheck) -> some View {
        let title: String
        let icon: String
        let color: Color
        switch check.status {
        case .aligned:
            title = AppText.label("原曲未發現跑拍")
            icon = "checkmark.circle"
            color = sidebarMuted
        case .shifted:
            title = check.averageOffset.map { AppText.format("原曲拍點偏移 %@", timingOffset($0 * 1000)) }
                ?? AppText.label("原曲拍點偏移")
            icon = "exclamationmark.triangle"
            color = .orange
        case .drifting:
            let offset = check.drift.map { AppText.format(" 約 %.0f ms", abs($0) * 1000) } ?? ""
            let location = check.firstIssueAt.map { " · \(formatTime($0))" } ?? ""
            title = AppText.format("原曲疑似跑拍%@%@", offset, location)
            icon = "exclamationmark.triangle"
            color = .orange
        case .uncertain:
            title = AppText.label("原曲拍點訊號不足")
            icon = "questionmark.circle"
            color = sidebarMuted
        }
        return Label(title, systemImage: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .help(check.status == .shifted ? AppText.format("%@．正數為拍點落後，負數為拍點提早", title) : title)
    }

    private func segmentRow(_ segment: SourceSegment) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(segmentColor(segment.title))
                .frame(width: 3, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppText.label(segment.title))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text("\(formatTime(segment.start)) – \(formatTime(segment.end))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(sidebarMuted)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 1)
            Button { model.preview(segment) } label: {
                Image(systemName: "play.fill").frame(width: 24, height: 28)
            }
            .buttonStyle(.plain)
            .help("試聽\(AppText.label(segment.title))")
            .accessibilityLabel("試聽\(AppText.label(segment.title))")
            Button { model.add(segment.id) } label: {
                Image(systemName: "plus").frame(width: 24, height: 28)
            }
            .buttonStyle(.plain)
            .help("加到選取的音軌")
            .accessibilityLabel("加入\(AppText.label(segment.title))到選取的音軌")
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(height: 41)
        .background(sidebarRow, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .gesture(dragSegment(segment))
        .disabled(model.busy != nil)
    }

    private var historyPane: some View {
        let rows = model.historyRows
        let currentRow = rows.first(where: \.isCurrent)?.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("剪輯紀錄").font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: model.undo) {
                    Label("復原", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5)
                        .frame(height: 20)
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.canUndo ? sidebarAccent : sidebarMuted.opacity(0.55))
                .disabled(!model.canUndo || model.busy != nil)
                .help("復原上一步（⌘Z）")
            }
            if rows.isEmpty {
                empty("還沒有剪輯紀錄")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(rows) { row in
                                historyRow(row).id(row.id)
                            }
                        }
                    }
                    .accessibilityLabel("剪輯紀錄，依操作時間排序")
                    .task(id: currentRow) {
                        guard let currentRow else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        scroll.scrollTo(currentRow)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func historyRow(_ row: SessionHistoryRow) -> some View {
        Button {
            model.jumpToHistory(row.id)
        } label: {
            HStack(spacing: 5) {
                Text(AppText.label(row.label))
                    .font(.system(size: 11, weight: row.isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if row.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(row.isCurrent ? sidebarAccent : sidebarMuted)
            .opacity(row.isRedo ? 0.70 : 1)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .background(row.isCurrent ? sidebarAccent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
        .help(AppText.label(row.isCurrent ? "目前的剪輯狀態" : "跳到此剪輯紀錄"))
        .disabled(model.busy != nil)
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(sidebarMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func segmentColor(_ title: String) -> Color {
        if title.contains("前奏") { return Color(red: 0.45, green: 0.86, blue: 0.77) }
        if title.contains("主歌") { return Color(red: 0.47, green: 0.68, blue: 1) }
        if title.contains("副歌") { return sidebarAccent }
        if title.contains("尾") { return Color(red: 0.97, green: 0.68, blue: 0.46) }
        return Color(red: 0.78, green: 0.65, blue: 0.96)
    }
}

private struct ResizableSidebar<Files: View, Segments: View, History: View>: View {
    let files: Files
    let segments: Segments
    let history: History
    @GestureState private var paneDrag: PaneDrag? = nil
    @AppStorage("beatblocks.sidebarPaneSplit") private var savedPaneSplit = ""

    private struct PaneDrag {
        let divider: SidebarPaneLayout.Divider
        let offset: Double
    }

    var body: some View {
        GeometryReader { geometry in
            let stored = SidebarPaneLayout(height: geometry.size.height,
                                           split: SidebarPaneLayout.Split(rawValue: savedPaneSplit))
            let layout = paneDrag.map { stored.moving($0.divider, by: $0.offset) } ?? stored
            VStack(spacing: 0) {
                files.frame(height: layout.files).clipped()
                resizeHandle(.files, from: stored, displayed: layout)
                segments.frame(height: layout.segments).clipped()
                resizeHandle(.history, from: stored, displayed: layout)
                history.frame(height: layout.history).clipped()
            }
        }
    }

    private func resizeHandle(_ divider: SidebarPaneLayout.Divider, from stored: SidebarPaneLayout,
                              displayed layout: SidebarPaneLayout) -> some View {
        let adjustingFiles = divider == .files
        let label = AppText.label(adjustingFiles ? "調整歌曲清單高度" : "調整剪輯紀錄高度")
        let height = adjustingFiles ? layout.files : layout.history
        let track = DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($paneDrag) { value, preview, transaction in
                guard stored.canResize else { return }
                transaction.disablesAnimations = true
                preview = PaneDrag(divider: divider, offset: value.translation.height)
            }
            .onEnded { value in
                saveLayout(stored.moving(divider, by: value.translation.height), replacing: stored)
            }

        return SidebarPaneHandle(height: layout.dividerHeight, canResize: stored.canResize,
                                 active: paneDrag?.divider == divider)
            .gesture(track)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(Text(verbatim: String(format: "%.0f pt", height)))
            .accessibilityAdjustableAction { direction in
                let increase = adjustingFiles ? 12.0 : -12.0
                switch direction {
                case .increment: saveLayout(stored.moving(divider, by: increase), replacing: stored)
                case .decrement: saveLayout(stored.moving(divider, by: -increase), replacing: stored)
                @unknown default: break
                }
            }
            .help(AppText.label("上下拖曳分隔線調整區塊高度"))
    }

    private func saveLayout(_ layout: SidebarPaneLayout, replacing stored: SidebarPaneLayout) {
        guard layout != stored, let split = layout.split else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { savedPaneSplit = split.rawValue }
    }
}

private struct SidebarPaneHandle: View {
    let height: Double
    let canResize: Bool
    let active: Bool
    @State private var hovering = false

    var body: some View {
        let highlighted = canResize && (hovering || active)
        Rectangle()
            .fill(sidebarPanel)
            .overlay { Rectangle().fill(BeatBlocksPalette.line).frame(height: 1) }
            .overlay {
                Capsule()
                    .fill(highlighted ? sidebarAccent : sidebarMuted.opacity(0.55))
                    .frame(width: 24, height: 3)
            }
            .frame(height: height)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside, canResize {
                    hovering = true
                    NSCursor.resizeUpDown.set()
                } else if hovering {
                    hovering = false
                    if !active { NSCursor.arrow.set() }
                }
            }
            .onChange(of: active) { _, dragging in
                if !dragging, !hovering { NSCursor.arrow.set() }
            }
            .onDisappear {
                if hovering || active { NSCursor.arrow.set() }
            }
            .accessibilityElement(children: .ignore)
    }
}

struct RecentSessionsMenu: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        Menu(AppText.label("最近開啟項目")) {
            if model.recentSessions.isEmpty {
                Text(AppText.label("沒有最近開啟的 Session"))
            } else {
                ForEach(model.recentSessions, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { model.openRecentSession(url) }
                        .help(url.path)
                }
            }
        }
        .disabled(model.busy != nil)
    }
}
