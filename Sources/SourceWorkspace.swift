import SwiftUI

struct SourceZoomRequest: Identifiable {
    let id = UUID()
    let factor: Double
}

struct SourceWorkspace: View {
    @ObservedObject var model: SessionModel
    let envelope: AudioEnvelope?
    let cursor: Double
    let focus: TimelineFocus?
    let zoomRequest: SourceZoomRequest?
    let onSeek: (Double) -> Void
    @Binding var showDJControls: Bool
    let djSettings: SourceAuditionSettings
    let isOriginal: Bool
    let onOriginal: (Bool) -> Void
    let onDJChange: (SourceAuditionSettings) -> Void

    @State private var zoom: Double?
    @State private var viewportFocus: TimelineFocus?
    @State private var focusPending = false
    @State private var measuredViewport: SourceWaveformViewport?
    @State private var sliderAnchor: TimelineFocus?
    @AppStorage("beatblocks.sourceBeatGridControls") private var showBeatGridControls = false
    @AppStorage("beatblocks.sourceQuantizationInterval") private var sourceQuantizationInterval: SourceQuantizationInterval = .sixteenBeats
    @AppStorage("beatblocks.sourceQuantizationLineWidth") private var sourceQuantizationLineWidth: SourceQuantizationLineWidth = .thin

    private let background = BeatBlocksPalette.well
    private let panel = BeatBlocksPalette.panel
    private let waveFill = BeatBlocksPalette.waveform
    private let jade = BeatBlocksPalette.cue
    private let tileWidth: Double = 768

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
                        if showDJControls {
                            SourceDJPanel(source: source, settings: djSettings,
                                          isOriginal: isOriginal, onOriginal: onOriginal, onChange: onDJChange)
                                .id(source.id)
                                .disabled(model.busy != nil)
                            Divider()
                        }
                        if showBeatGridControls {
                            BeatGridControls(model: model, source: source, sourceCursor: cursor, layout: .strip)
                                .id(source.id)
                            Divider()
                        }
                        GeometryReader { plot in
                            waveform(for: source, in: plot.size, scale: scale, limits: limits)
                        }
                    }
                    .onChange(of: zoomRequest?.id) { _, _ in
                        if let zoomRequest {
                            resizeWaveform(to: scale * zoomRequest.factor, source: source, limits: limits)
                        }
                    }
                }
            } else {
                ContentUnavailableView("尚未選取原曲", systemImage: "waveform",
                                       description: Text("從左側音檔列表選一首歌。"))
            }
        }
        .background(background)
        .onAppear { reveal(focus) }
        .onChange(of: focus?.id) { _, _ in reveal(focus) }
        .onChange(of: model.sourceID) { _, _ in
            zoom = nil
            measuredViewport = nil
            sliderAnchor = nil
            reveal(TimelineFocus(time: 0))
        }
    }

    private func header(for source: SourceMedia, scale: Double, limits: ClosedRange<Double>) -> some View {
        let cursorLabel = sourceTimeLabel(bounded(cursor, to: source.duration), scale: scale)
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
            Button { showDJControls.toggle() } label: {
                Label("DJ", systemImage: "slider.horizontal.3")
                    .foregroundStyle(showDJControls ? BeatBlocksPalette.accent : BeatBlocksPalette.ink)
            }
            .controlSize(.small)
            .disabled(model.busy != nil)
            .accessibilityLabel("單曲 DJ 控制")
            .accessibilityAddTraits(showDJControls ? .isSelected : [])
            .help("切換單曲波形的 DJ 控制")
            Button { showBeatGridControls.toggle() } label: {
                Label("拍格校正", systemImage: "metronome")
                    .foregroundStyle(showBeatGridControls ? BeatBlocksPalette.accent : BeatBlocksPalette.ink)
            }
            .controlSize(.small)
            .accessibilityAddTraits(showBeatGridControls ? .isSelected : [])
            .help("在波形上方顯示或隱藏拍格校正")
            SourceQuantizationMenu(interval: $sourceQuantizationInterval, lineWidth: $sourceQuantizationLineWidth)
            Button("整首", systemImage: "arrow.left.and.right") {
                zoom = nil
                reveal(TimelineFocus(time: 0, scale: limits.lowerBound))
            }
            .controlSize(.small)
            .help("縮放至完整原曲")
            .disabled(scale <= limits.lowerBound)
            zoomControls(for: source, scale: scale, limits: limits)
            Text("\(cursorLabel) / \(formatTime(source.duration))")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(jade)
                .accessibilityLabel("原曲播放頭 \(cursorLabel)")
        }
        .padding(.horizontal, 12)
        .background(panel)
    }

    private func zoomControls(for source: SourceMedia, scale: Double, limits: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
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
                .frame(width: 91)
                .accessibilityLabel("原曲波形縮放")
            }
            Button("放大原曲波形", systemImage: "plus.magnifyingglass") {
                resizeWaveform(to: scale * TimelineZoom.buttonFactor, source: source, limits: limits)
            }
            .disabled(scale >= limits.upperBound)
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .help("縮放原曲波形")
    }

    private func reveal(_ focus: TimelineFocus?) {
        viewportFocus = focus
        focusPending = focus != nil
    }

    private func zoomAnchor(for source: SourceMedia) -> TimelineFocus {
        let playhead = bounded(cursor, to: source.duration)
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

    private func waveform(for source: SourceMedia, in viewport: CGSize, scale: Double,
                          limits: ClosedRange<Double>) -> some View {
        let sourceWidth = source.duration * scale
        let width = max(viewport.width, sourceWidth + 92)
        let height = max(0, viewport.height - 14)
        let visible = measuredViewport.flatMap { $0.source == source.id ? $0 : nil }
        let tiles = SourceWaveformViewport.displayedTiles(documentWidth: width, viewportWidth: viewport.width,
            tileWidth: tileWidth, scale: scale, measured: visible, focus: focusPending ? viewportFocus : nil)
        let playhead = bounded(cursor, to: source.duration)
        let markers = (source.sourceMarkers ?? []).filter { marker in
            marker.time.isFinite && (0...source.duration).contains(marker.time)
                && tiles.contains(Int((marker.time * scale / tileWidth).rounded(.down)))
        }

        return ScrollView(.horizontal) {
            background
                .frame(width: width, height: height)
                .overlay(alignment: .topLeading) {
                    panel.frame(height: 34)
                }
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(tiles, id: \.self) { index in
                            let offset = Double(index) * tileWidth
                            let tile = min(tileWidth, width - offset)
                            waveformTile(for: source, offset: offset, width: tile, height: height,
                                         scale: scale, sourceWidth: sourceWidth)
                                .offset(x: offset)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { onSeek(bounded($0.location.x / scale, to: source.duration)) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("原曲波形")
            .accessibilityValue(sourceTimeLabel(playhead, scale: scale))
            .accessibilityAdjustableAction { direction in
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
                Rectangle().fill(jade)
                    .frame(width: 1.5, height: height)
                    .overlay(alignment: .top) {
                        Rectangle().fill(jade).frame(width: 7, height: 5)
                    }
                    .offset(x: playhead * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .timelineWheelZoom(
                scale: Binding(get: { scale }, set: { zoom = $0 }),
                limits: limits,
                focus: viewportFocus,
                documentWidth: { max(viewport.width, source.duration * $0 + 92) },
                onViewportChange: { range in
                    guard model.sourceID == source.id else { return }
                    let reportedScale = range.pointsPerSecond
                    guard reportedScale.isFinite, reportedScale > 0 else { return }
                    let report = SourceWaveformViewport(source: source.id, documentStart: range.start * reportedScale,
                                                        width: range.duration * reportedScale, scale: reportedScale)
                    measuredViewport = report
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

    private func waveformTile(for source: SourceMedia, offset: Double, width: Double, height: Double,
                              scale: Double, sourceWidth: Double) -> some View {
        let activeWidth = max(0, min(width, sourceWidth - offset))
        return VStack(spacing: 0) {
            ruler(offset: offset, width: width, scale: scale, duration: source.duration)
                .frame(height: 34)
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
                        SourceQuantizationGrid(bpm: bpm, firstBeat: source.firstBeat, sourceStart: offset / scale,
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
