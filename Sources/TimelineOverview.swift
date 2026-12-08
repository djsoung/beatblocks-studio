import SwiftUI

struct TimelineOverview: View {
    let tracks: [TrackLane]
    let duration: Double
    let running: Bool
    let playhead: () -> Double
    let viewport: TimelineVisibleRange
    let onNavigate: (Double) -> Void
    let onResize: (Double, Double) -> Void

    private enum DragTarget {
        case center(Double)
        case left(start: Double, end: Double)
        case right(start: Double, end: Double)
    }

    private struct Drag {
        let target: DragTarget
        let extent: Double
        let span: Double
        let secondsPerPoint: Double
    }

    @State private var drag: Drag?
    @GestureState private var dragging = false

    private let bed = BeatBlocksPalette.well
    private let selection = BeatBlocksPalette.overviewSelection
    private let cursor = BeatBlocksPalette.cue

    var body: some View {
        GeometryReader { geometry in
            let width = Double(geometry.size.width)
            let extent = projectExtent
            let range = boundedViewport(within: extent)
            Canvas { context, size in
                guard width > 1, size.height > 1 else { return }
                drawTracks(in: context, size: size, extent: extent)
                drawViewport(range, in: context, size: size, extent: extent)
            }
            .background(bed)
            .overlay { playbackCursor(width: width, extent: extent) }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: width, extent: extent, viewport: range))
            .help("拖曳可視範圍移動時間軸，拖曳兩側調整縮放。也可以點擊總覽定位。")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("專案總覽")
            .accessibilityValue("\(formatTime(range.lowerBound)) 到 \(formatTime(range.upperBound))")
            .accessibilityAdjustableAction { direction in
                let center = (range.lowerBound + range.upperBound) / 2
                let page = (range.upperBound - range.lowerBound) * 0.75
                switch direction {
                case .increment: navigate(to: center + page, within: extent, width: range.upperBound - range.lowerBound)
                case .decrement: navigate(to: center - page, within: extent, width: range.upperBound - range.lowerBound)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "放大時間軸") {
                onResize((range.lowerBound + range.upperBound) / 2, (range.upperBound - range.lowerBound) / 1.4)
            }
            .accessibilityAction(named: "縮小時間軸") {
                onResize((range.lowerBound + range.upperBound) / 2,
                         min(extent, (range.upperBound - range.lowerBound) * 1.4))
            }
        }
        .frame(minHeight: 27, idealHeight: 38, maxHeight: 58)
        .onChange(of: dragging) { _, active in
            if !active { drag = nil }
        }
    }

    private func playbackCursor(width: Double, extent: Double) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { _ in
            let time = playhead()
            Canvas { context, size in
                guard width > 1, size.height > 1, time.isFinite, (0...extent).contains(time) else { return }
                let x = min(width - 0.5, max(0.5, time / extent * width))
                var line = Path()
                line.move(to: CGPoint(x: x, y: 1))
                line.addLine(to: CGPoint(x: x, y: size.height - 1))
                context.stroke(line, with: .color(cursor), lineWidth: 1.25)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var projectExtent: Double {
        let project = duration.isFinite ? max(0, duration) : 0
        let visibleDuration = viewport.duration.isFinite ? max(0, viewport.duration) : 0
        return max(0.01, project, visibleDuration)
    }

    private func boundedViewport(within extent: Double) -> ClosedRange<Double> {
        let size = viewport.duration.isFinite && viewport.duration > 0 ? min(extent, viewport.duration) : extent
        let start = viewport.start.isFinite ? min(max(0, viewport.start), extent - size) : 0
        return start...(start + size)
    }

    private func drawTracks(in context: GraphicsContext, size: CGSize, extent: Double) {
        guard !tracks.isEmpty else { return }
        let band = max(0.1, (size.height - 6) / Double(tracks.count))
        let gap = min(1, band * 0.2)
        for (index, track) in tracks.enumerated() {
            let y = 3 + Double(index) * band
            var clips = Path()
            for clip in track.clips where clip.position.isFinite && clip.finish.isFinite && clip.finish > clip.position {
                let start = max(0, clip.position)
                let end = min(extent, clip.finish)
                guard start < end else { continue }
                let x = start / extent * size.width
                let width = min(size.width - x, max(1, (end - start) / extent * size.width))
                clips.addRect(CGRect(x: x, y: y + gap / 2, width: width, height: band - gap))
            }
            context.fill(clips, with: .color(trackTint(index).opacity(track.muted ? 0.30 : 0.76)))
        }
    }

    private func drawViewport(_ range: ClosedRange<Double>, in context: GraphicsContext, size: CGSize,
                              extent: Double) {
        let left = range.lowerBound / extent * size.width
        let right = range.upperBound / extent * size.width
        var outside = Path()
        outside.addRect(CGRect(x: 0, y: 0, width: left, height: size.height))
        outside.addRect(CGRect(x: right, y: 0, width: max(0, size.width - right), height: size.height))
        context.fill(outside, with: .color(bed.opacity(0.52)))

        let visibleWidth = min(size.width - 1, max(2, right - left - 1))
        let x = min(size.width - visibleWidth - 0.5, left + 0.5)
        let rect = CGRect(x: x, y: 0.75, width: visibleWidth, height: max(0.5, size.height - 1.5))
        let outline = Path(roundedRect: rect, cornerRadius: min(3, visibleWidth / 2))
        context.fill(outline, with: .color(selection.opacity(0.09)))
        context.stroke(outline, with: .color(selection.opacity(0.86)), lineWidth: 1.3)
        if visibleWidth > 17 {
            var handles = Path()
            for x in [rect.minX + 4, rect.maxX - 4] {
                handles.move(to: CGPoint(x: x, y: rect.midY - 4))
                handles.addLine(to: CGPoint(x: x, y: rect.midY + 4))
            }
            context.stroke(handles, with: .color(selection.opacity(0.75)), lineWidth: 1.2)
        }
    }

    private func dragGesture(width: Double, extent: Double, viewport range: ClosedRange<Double>) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard width > 1 else { return }
                if drag == nil {
                    let secondsPerPoint = extent / width
                    let span = range.upperBound - range.lowerBound
                    let start = Double(value.startLocation.x) * secondsPerPoint
                    let edge = min(secondsPerPoint * 8, span * 0.30)
                    let target: DragTarget
                    if abs(start - range.lowerBound) <= edge {
                        target = .left(start: range.lowerBound, end: range.upperBound)
                    } else if abs(start - range.upperBound) <= edge {
                        target = .right(start: range.lowerBound, end: range.upperBound)
                    } else {
                        let center = range.contains(start) ? (range.lowerBound + range.upperBound) / 2 : start
                        target = .center(center)
                    }
                    drag = Drag(target: target, extent: extent, span: span, secondsPerPoint: secondsPerPoint)
                }
                guard let drag else { return }
                let delta = Double(value.translation.width) * drag.secondsPerPoint
                let minimumSpan = min(drag.extent, max(0.01, drag.secondsPerPoint * 6))
                switch drag.target {
                case let .center(center):
                    navigate(to: center + delta, within: drag.extent, width: drag.span)
                case let .left(start, end):
                    guard abs(delta) > 0.000_001 else { return }
                    let edge = min(max(0, end - minimumSpan), max(0, start + delta))
                    onResize((edge + end) / 2, end - edge)
                case let .right(start, end):
                    guard abs(delta) > 0.000_001 else { return }
                    let edge = max(min(drag.extent, start + minimumSpan), min(drag.extent, end + delta))
                    onResize((start + edge) / 2, edge - start)
                }
            }
            .onEnded { _ in drag = nil }
    }

    private func navigate(to center: Double, within extent: Double, width: Double) {
        onNavigate(max(width / 2, min(extent - width / 2, center)))
    }
}
