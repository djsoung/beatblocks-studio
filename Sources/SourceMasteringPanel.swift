import SwiftUI

struct SingleSongMasteringWorkspace: View {
    @ObservedObject var model: SessionModel
    let settings: MasteringSettings
    let auditionSettings: SourceAuditionSettings
    @Binding var bypassed: Bool
    let ownsAudition: Bool
    let cursor: Double
    let onSeek: (Double) -> Void
    let onPlayback: () -> Void
    let onChange: (MasteringSettings) -> Void
    @State private var draft: MasteringSettings?

    private var hasSourcePlayer: Bool {
        ownsAudition && model.previewingSource && model.seratoPreviewURL == nil
    }

    private var playing: Bool { hasSourcePlayer && model.playing }

    private var analysisSettings: SourceAuditionSettings {
        var current = auditionSettings
        current.mastering = settings
        return current
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let source = model.selectedSource {
                MasteringRack(scope: .singleSong, committedSettings: settings, draft: $draft,
                              monitor: hasSourcePlayer ? model.sourceMasteringMonitor : nil, playing: playing,
                              position: { model.sourceMasteringMonitorPosition }, onCommit: {
                    if model.sourceID == source.id { onChange($0) }
                }) {
                    if let suggestion = model.sourceMasteringSuggestion {
                        MasteringSuggestionCard(suggestion: suggestion, onDiscard: model.discardSourceMasteringSuggestion) {
                            guard let proposed = model.takeSourceMasteringSuggestion(for: source.id) else { return }
                            draft = nil
                            onChange(proposed)
                        }
                    }
                }
                .id(source.id)
                .disabled(model.busy != nil)
                Divider()
                transport(duration: source.duration)
            } else {
                Text(AppText.label(model.session.sources.isEmpty ? "匯入一首歌來開始" : "選擇歌曲"))
                    .foregroundStyle(BeatBlocksPalette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(BeatBlocksPalette.canvas)
        .onChange(of: model.sourceID) { _, _ in draft = nil }
        .onChange(of: analysisSettings) { _, _ in model.cancelSourceMasteringAnalysis() }
        .onDisappear { model.cancelSourceMasteringAnalysis() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker("調音歌曲", selection: $model.sourceID) {
                if model.selectedSource == nil { Text("選擇歌曲").tag(nil as UUID?) }
                ForEach(model.session.sources) { source in
                    Text(verbatim: source.label).tag(Optional(source.id))
                }
            }
            .frame(maxWidth: 350)
            .disabled(model.session.sources.isEmpty)

            Spacer()
            MasteringAnalysisControls(scope: .singleSong, current: draft ?? settings,
                                      hasAudio: (model.selectedSource?.duration ?? 0) > 0) { options in
                guard let source = model.selectedSource else { return }
                let position = hasSourcePlayer ? model.sourcePreviewElapsed ?? cursor : cursor
                model.analyzeSourceMastering(source.id, at: position, settings: analysisSettings, options: options)
            }
            Picker("調音試聽", selection: $bypassed) {
                Text("調音前").tag(true)
                Text("調音後").tag(false)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("調音試聽")
            .disabled(!settings.isActive)
            Button("重置", systemImage: "arrow.counterclockwise") {
                draft = nil
                onChange(MasteringSettings())
            }
            .buttonStyle(EditorButton())
            .disabled(settings == MasteringSettings())
        }
        .padding(.horizontal, 18)
        .frame(height: 49)
        .background(BeatBlocksPalette.panel)
        .disabled(model.busy != nil)
    }

    private func transport(duration: Double) -> some View {
        let end = max(0.001, duration)
        return HStack(spacing: 10) {
            Button("回到開頭", systemImage: "backward.end.fill") { onSeek(0) }
                .labelStyle(.iconOnly)
                .buttonStyle(EditorButton())
            Button(AppText.label(playing ? "暫停單曲" : "試聽單曲"),
                   systemImage: playing ? "pause.fill" : "play.fill", action: onPlayback)
                .buttonStyle(EditorButton(primary: true))
            PlaybackLoopButton(model: model)
            TimelineView(.animation(minimumInterval: 0.05, paused: !playing)) { _ in
                let position = min(end, hasSourcePlayer ? (model.sourcePreviewElapsed ?? cursor) : cursor)
                HStack(spacing: 10) {
                    Text(formatTime(position, precise: true))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    Slider(value: Binding(get: { position }, set: onSeek), in: 0...end) {
                        Text("單曲播放位置")
                    }
                    .labelsHidden()
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .background(BeatBlocksPalette.panel)
        .disabled(model.busy != nil)
    }
}
