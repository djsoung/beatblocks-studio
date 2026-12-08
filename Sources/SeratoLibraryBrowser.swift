import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SeratoLibraryBrowser: View {
    let isVisible: Bool
    let isImporting: Bool
    let previewURL: URL?
    let previewPlaying: Bool
    let onPreview: (URL) -> Void
    let onImport: (URL) -> Void
    let onClose: () -> Void

    @State private var location: URL?
    @State private var revision = 0
    @State private var crates: [SeratoCrate] = []
    @State private var tracks: [SeratoTrack] = []
    @State private var selectedCrateID: String?
    @State private var search = ""
    @State private var readingCrates = true
    @State private var readingTracks = false
    @State private var nextOffset: Int?
    @State private var pageTask: Task<Void, Never>?
    @State private var libraryIssue: String?
    @State private var trackIssue: String?
    @State private var displayedQuery: TrackScope?
    @State private var cachedCrates: [String: [SeratoTrack]] = [:]
    @State private var recentCrates: [String] = []
    @FocusState private var searchFocused: Bool

    private enum TrackScope: Equatable {
        case crate(String, filter: String)
        case library(String)
    }

    private struct TrackQuery: Equatable {
        let scope: TrackScope?
        let revision: Int
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedCrate: SeratoCrate? { crates.first { $0.id == selectedCrateID } }
    private var visibleTracks: [SeratoTrack] { displayedQuery == trackQuery.scope ? tracks : [] }
    private var trackSearchPending: Bool { readingTracks || displayedQuery != trackQuery.scope }

    private var trackQuery: TrackQuery {
        if let selectedCrateID {
            return TrackQuery(scope: .crate(selectedCrateID, filter: query), revision: revision)
        }
        return TrackQuery(scope: query.isEmpty ? nil : .library(query), revision: revision)
    }

    private var matchingCrates: [SeratoCrate] {
        guard !query.isEmpty else { return crates }
        return crates.filter { "\($0.path) \($0.volumeName)".localizedStandardContains(query) }
    }

    var body: some View {
        let request = trackQuery
        VStack(alignment: .leading, spacing: 8) {
            toolbar
            searchField
            if let selectedCrate {
                selectedCrateHeader(selectedCrate)
            }
            if readingCrates, crates.isEmpty {
                ProgressView("讀取 Serato 歌單中")
                    .controlSize(.small)
                    .padding(.top, 6)
            } else if let libraryIssue {
                message("無法讀取 Serato 歌單", detail: libraryIssue)
            } else if crates.isEmpty, query.isEmpty {
                message("沒有找到 Serato 歌單")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        results
                    }
                    .padding(.bottom, 4)
                }
                .id(selectedCrateID)
                .accessibilityLabel("Serato 歌單")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: revision) { await readCrates() }
        .task(id: request) { await readTracks(for: request) }
        .onDisappear { pageTask?.cancel() }
        .onChange(of: isVisible) { _, visible in
            if !visible { searchFocused = false }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button(action: onClose) {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("返回專案音檔")
            .help("返回專案音檔")
            Text("Serato 歌單")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(readingCrates)
            .accessibilityLabel("重新讀取 Serato 歌單")
            .help("重新讀取 Serato 歌單")
            Menu {
                Button("選擇 Serato 曲庫…", action: chooseLibrary)
                if location != nil {
                    Button("使用預設 Serato 曲庫") {
                        changeLibrary(to: nil)
                    }
                }
            } label: {
                Image(systemName: "folder")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Serato 曲庫位置")
            .help("Serato 曲庫位置")
        }
        .controlSize(.small)
    }

    private var searchField: some View {
        let prompt: LocalizedStringKey = selectedCrateID == nil ? "搜尋歌曲、藝人或歌單" : "搜尋這份歌單"
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(BeatBlocksPalette.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $search)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(BeatBlocksPalette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜尋")
            }
        }
        .padding(7)
        .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 5))
    }

    private func selectedCrateHeader(_ crate: SeratoCrate) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Button {
                selectedCrateID = nil
                search = ""
                tracks = []
            } label: {
                Image(systemName: "chevron.left")
            }
            .controlSize(.small)
            .accessibilityLabel("返回歌單列表")
            .help("返回歌單列表")
            VStack(alignment: .leading, spacing: 2) {
                Text(crate.path)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .help(crate.path)
                Text(crate.volumeName)
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if selectedCrateID == nil, !matchingCrates.isEmpty {
            sectionTitle("歌單")
            ForEach(matchingCrates) { crate in
                crateRow(crate)
            }
        }
        if selectedCrateID != nil || !query.isEmpty {
            sectionTitle("歌曲")
            if trackSearchPending, visibleTracks.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("讀取歌曲中")
                    .padding(.vertical, 4)
            } else {
                ForEach(visibleTracks) { track in
                    trackRow(track)
                }
                if let trackIssue {
                    message("無法讀取歌曲", detail: trackIssue)
                } else if visibleTracks.isEmpty {
                    message(query.isEmpty ? "這份歌單沒有歌曲" : "沒有符合的歌曲")
                } else if selectedCrateID == nil, visibleTracks.count == SeratoLibrary.searchResultLimit {
                    Text(AppText.format("顯示前 %lld 首歌曲", Int64(visibleTracks.count)))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                        .padding(.vertical, 4)
                }
                if !trackSearchPending, nextOffset != nil {
                    Button("載入更多", action: loadMore)
                        .controlSize(.small)
                        .disabled(pageTask != nil)
                }
            }
        }
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(BeatBlocksPalette.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func crateRow(_ crate: SeratoCrate) -> some View {
        Button {
            selectCrate(crate)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: crate.available ? "music.note.list" : "externaldrive.badge.exclamationmark")
                    .foregroundStyle(crate.available ? BeatBlocksPalette.accent : BeatBlocksPalette.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(crate.path)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                        .truncationMode(.head)
                    if crate.available {
                        Text(crate.volumeName)
                            .font(.system(size: 10))
                            .foregroundStyle(BeatBlocksPalette.secondary)
                            .lineLimit(1)
                    } else {
                        Text("磁碟未掛載")
                            .font(.system(size: 10))
                            .foregroundStyle(BeatBlocksPalette.secondary)
                    }
                }
                Spacer(minLength: 3)
                Text(crate.count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BeatBlocksPalette.control, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(crate.path)
    }

    private func selectCrate(_ crate: SeratoCrate) {
        readingTracks = true
        trackIssue = nil
        search = ""
        selectedCrateID = crate.id
    }

    private func trackRow(_ track: SeratoTrack) -> some View {
        let isPlaying = previewPlaying && track.url != nil && track.url == previewURL
        let previewTitle = AppText.label(isPlaying ? "暫停試聽" : "試聽此歌曲")
        return HStack(spacing: 5) {
            trackDragLabel(track)
            Button {
                if let url = track.url { onPreview(url) }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 23, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: previewTitle))
            .accessibilityValue(Text(verbatim: track.title))
            .help(previewTitle)
            .disabled(track.url == nil)
            Button {
                if let url = track.url { onImport(url) }
            } label: {
                Image(systemName: "plus")
                    .frame(width: 23, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("匯入此歌曲")
            .help("匯入此歌曲")
            .disabled(track.url == nil)
        }
        .foregroundStyle(track.url == nil ? BeatBlocksPalette.secondary : BeatBlocksPalette.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(BeatBlocksPalette.control.opacity(track.url == nil ? 0.55 : 1),
                    in: RoundedRectangle(cornerRadius: 5))
        .disabled(isImporting)
    }

    @ViewBuilder
    private func trackDragLabel(_ track: SeratoTrack) -> some View {
        if let url = track.url {
            trackTitle(track)
                .contentShape(Rectangle())
                .draggable(url)
                .help("拖到多軌剪輯")
        } else {
            trackTitle(track)
                .help("找不到可剪輯的本機音檔")
        }
    }

    private func trackTitle(_ track: SeratoTrack) -> some View {
        HStack(spacing: 6) {
            Image(systemName: track.url == nil ? "exclamationmark.circle" : "waveform")
                .foregroundStyle(track.url == nil ? BeatBlocksPalette.secondary : BeatBlocksPalette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .fontWeight(.semibold)
                    .foregroundStyle(BeatBlocksPalette.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let bpm = track.bpm {
                        (Text(bpm, format: .number.precision(.fractionLength(0...2))) + Text(verbatim: " BPM"))
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Text(verbatim: "— BPM")
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel("沒有 BPM 資料")
                    }
                    if !track.artist.isEmpty {
                        Text(track.artist).lineLimit(1)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(BeatBlocksPalette.secondary)
                if track.url == nil {
                    Text(track.isStreaming ? "串流歌曲" : "無可用的本機音檔")
                        .font(.system(size: 10))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func message(_ title: LocalizedStringKey, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .fontWeight(.medium)
            if let detail {
                Text(detail)
                    .foregroundStyle(BeatBlocksPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }

    @MainActor
    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = AppText.label("選擇 Serato 曲庫")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = ["sqlite", "crate"].compactMap { UTType(filenameExtension: $0) }
        if let location {
            panel.directoryURL = location.hasDirectoryPath ? location : location.deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url {
            changeLibrary(to: url)
        }
    }

    private func changeLibrary(to url: URL?) {
        location = url
        crates = []
        tracks = []
        selectedCrateID = nil
        refresh()
    }

    private func refresh() {
        cachedCrates.removeAll()
        recentCrates.removeAll()
        revision += 1
    }

    @MainActor
    private func readCrates() async {
        let source = location
        readingCrates = true
        libraryIssue = nil
        do {
            let loaded = try await readAwayFromUI {
                try SeratoLibrary.crates(from: source)
            }
            guard !Task.isCancelled else { return }
            crates = loaded.filter(\.available) + loaded.filter { !$0.available }
            if let selectedCrateID, !loaded.contains(where: { $0.id == selectedCrateID }) {
                self.selectedCrateID = nil
            }
        } catch {
            guard !Task.isCancelled else { return }
            libraryIssue = error.localizedDescription
        }
        readingCrates = false
    }

    @MainActor
    private func readTracks(for request: TrackQuery) async {
        guard !Task.isCancelled, request == trackQuery else { return }
        pageTask?.cancel()
        pageTask = nil
        nextOffset = nil
        trackIssue = nil
        if displayedQuery != request.scope { tracks = [] }
        displayedQuery = request.scope
        guard let scope = request.scope else {
            readingTracks = false
            return
        }
        if case .crate(let id, let filter) = scope, filter.isEmpty, let cached = cachedCrates[id] {
            useCrateCache(cached, id: id)
            acceptPage(cached, startingAt: 0, scope: scope)
            readingTracks = false
            return
        }
        readingTracks = true
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(225)) }
            let results = try await readPage(scope, startingAt: 0)
            guard !Task.isCancelled, request == trackQuery else { return }
            acceptPage(results, startingAt: 0, scope: scope)
            if case .crate(let id, let filter) = scope, filter.isEmpty {
                useCrateCache(results, id: id)
            }
        } catch {
            guard !Task.isCancelled, request == trackQuery else { return }
            trackIssue = error.localizedDescription
        }
        readingTracks = false
    }

    @MainActor
    private func loadMore() {
        let request = trackQuery
        guard let scope = request.scope, let offset = nextOffset, pageTask == nil else { return }
        trackIssue = nil
        pageTask = Task {
            do {
                let results = try await readPage(scope, startingAt: offset)
                guard !Task.isCancelled, request == trackQuery else { return }
                acceptPage(results, startingAt: offset, scope: scope)
            } catch {
                guard !Task.isCancelled, request == trackQuery else { return }
                trackIssue = error.localizedDescription
            }
            pageTask = nil
        }
    }

    @MainActor
    private func readPage(_ scope: TrackScope, startingAt offset: Int) async throws -> [SeratoTrack] {
        switch scope {
        case .crate(let id, let filter):
            guard let crate = crates.first(where: { $0.id == id }) else { return [] }
            return try await readAwayFromUI {
                try SeratoLibrary.tracks(in: crate, matching: filter, offset: offset, limit: SeratoLibrary.searchResultLimit)
            }
        case .library(let term):
            let source = location
            return try await readAwayFromUI {
                try SeratoLibrary.search(term, from: source)
            }
        }
    }

    private func acceptPage(_ results: [SeratoTrack], startingAt offset: Int, scope: TrackScope) {
        if offset == 0 {
            tracks = results
        } else {
            tracks += results
        }
        guard case .crate = scope else { return }
        nextOffset = results.count == SeratoLibrary.searchResultLimit ? offset + results.count : nil
    }

    private func useCrateCache(_ results: [SeratoTrack], id: String) {
        recentCrates.removeAll { $0 == id }
        recentCrates.append(id)
        cachedCrates[id] = results
        if recentCrates.count > 6 {
            cachedCrates.removeValue(forKey: recentCrates.removeFirst())
        }
    }

    private func readAwayFromUI<Result: Sendable>(_ operation: @escaping @Sendable () throws -> Result) async throws -> Result {
        let worker = Task.detached(priority: .userInitiated, operation: operation)
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
