import SwiftUI

struct ClipGainAutomation: View {
    struct Editing {
        let select: () -> Void
        let add: (Double, Double) -> Void
        let move: (UUID, Double, Double) -> Void
        let remove: (UUID) -> Void
    }

    let clip: TimelineClip
    let displayedSourceRange: ClosedRange<Double>
    let size: CGSize
    let editing: Editing?

    @GestureState private var preview: ClipGainPoint?

    private let tint = Color(nsColor: .systemYellow)
    private static let instructions: LocalizedStringKey = "按兩下音量線新增音量點，拖曳點可調整位置與音量"

    var body: some View {
        let envelope = ClipGainEnvelope(clip.gainPoints ?? [])
        let plot = ClipGainPlot(sourceRange: displayedSourceRange, size: size)
        let originalPoints = envelope.points.filter { displayedSourceRange.contains($0.time) }
        let shownEnvelope = preview.map { preview in
            ClipGainEnvelope(envelope.points.map { $0.id == preview.id ? preview : $0 })
        } ?? envelope
        let curve = plot.curve(for: shownEnvelope)

        ZStack(alignment: .topLeading) {
            paint(curve, zeroDB: plot.y(for: 0))
            if let editing {
                lineTarget(curve, plot: plot, envelope: envelope, editing: editing)
                ForEach(originalPoints) { point in
                    handle(point, plot: plot, editing: editing)
                }
            } else {
                ForEach(originalPoints) { point in
                    dot.frame(width: 8, height: 8)
                        .position(plot.location(of: point))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func paint(_ curve: ClipGainCurve, zeroDB: Double) -> some View {
        Canvas { context, size in
            var shade = curve.path
            shade.addLine(to: CGPoint(x: size.width, y: zeroDB))
            shade.addLine(to: CGPoint(x: 0, y: zeroDB))
            shade.closeSubpath()
            context.fill(shade, with: .color(tint.opacity(0.18)))
            context.stroke(curve.path, with: .color(BeatBlocksPalette.well.opacity(0.84)), lineWidth: 3.5)
            context.stroke(curve.path, with: .color(tint), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lineTarget(_ curve: ClipGainCurve, plot: ClipGainPlot, envelope: ClipGainEnvelope,
                            editing: Editing) -> some View {
        let hitShape = ClipGainCurve(path: curve.path.strokedPath(
            StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)
        ))
        return Rectangle().fill(.clear)
            .contentShape(hitShape)
            .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { taps in
                switch taps {
                case .first(let value):
                    let time = plot.sourceTime(at: value.location.x)
                    editing.add(time, envelope.decibels(at: time))
                case .second:
                    editing.select()
                }
            })
            .help(Text(Self.instructions))
            .accessibilityHidden(true)
    }

    private var dot: some View {
        Circle()
            .fill(tint)
            .overlay { Circle().strokeBorder(BeatBlocksPalette.well, lineWidth: 1) }
    }

    private func handle(_ point: ClipGainPoint, plot: ClipGainPlot, editing: Editing) -> some View {
        let current = preview?.id == point.id ? preview ?? point : point
        let range = clip.start...clip.end

        return dot
            .frame(width: 9, height: 9)
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("editor-surface"))
                .updating($preview) { event, preview, _ in
                    preview = plot.moving(point, by: event.translation, within: range)
                }
                .onEnded { event in
                    let change = plot.moving(point, by: event.translation, within: range)
                    editing.move(change.id, change.time, change.decibels)
                })
            .contextMenu {
                Button("移除音量點", role: .destructive) { editing.remove(point.id) }
            }
            .help(Text(Self.instructions))
            .accessibilityLabel("音量點")
            .accessibilityValue(Text(verbatim: "\(formatTime(current.time, precise: true)), \(current.decibels.formatted(.number.precision(.fractionLength(1)))) dB"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: editing.move(point.id, point.time, point.decibels + 1)
                case .decrement: editing.move(point.id, point.time, point.decibels - 1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("移除音量點")) { editing.remove(point.id) }
            .position(plot.location(of: current))
    }
}

private struct ClipGainCurve: Shape {
    let path: Path

    func path(in rect: CGRect) -> Path { path }
}

private struct ClipGainPlot {
    let sourceRange: ClosedRange<Double>
    let size: CGSize

    private let levels = ClipGainEnvelope.decibelRange
    private var top: Double { min(20, size.height * 0.3) }
    private var bottom: Double { max(top + 1, size.height - 9) }
    private var sourceSpan: Double { sourceRange.upperBound - sourceRange.lowerBound }
    private var pointsPerDecibel: Double { (bottom - top) / (levels.upperBound - levels.lowerBound) }

    func y(for decibels: Double) -> Double {
        top + (levels.upperBound - decibels) * pointsPerDecibel
    }

    func sourceTime(at x: Double) -> Double {
        sourceRange.lowerBound + min(1, max(0, x / size.width)) * sourceSpan
    }

    func location(of point: ClipGainPoint) -> CGPoint {
        let x = sourceSpan > 0 ? (point.time - sourceRange.lowerBound) / sourceSpan * size.width : 0
        return CGPoint(x: x, y: y(for: point.decibels))
    }

    func curve(for envelope: ClipGainEnvelope) -> ClipGainCurve {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y(for: envelope.decibels(at: sourceRange.lowerBound))))
        for point in envelope.points where sourceRange.contains(point.time) {
            path.addLine(to: location(of: point))
        }
        path.addLine(to: CGPoint(x: size.width, y: y(for: envelope.decibels(at: sourceRange.upperBound))))
        return ClipGainCurve(path: path)
    }

    func moving(_ point: ClipGainPoint, by translation: CGSize, within clipRange: ClosedRange<Double>) -> ClipGainPoint {
        let time = point.time + translation.width / size.width * sourceSpan
        let level = point.decibels - translation.height / pointsPerDecibel
        let rounded = translation.height == 0 ? level : (level * 10).rounded() / 10
        return ClipGainPoint(id: point.id, time: min(clipRange.upperBound, max(clipRange.lowerBound, time)),
                             decibels: min(levels.upperBound, max(levels.lowerBound, rounded)))
    }
}
