import SwiftUI

struct ClipGainAutomation: View {
    struct Editing {
        let select: () -> Void
        let add: (Double, Double) -> Void
        let move: (UUID, Double, Double) -> Void
        let remove: (UUID) -> Void
        var snapSourceTime: (Double) -> Double = { $0 }
    }

    let clip: TimelineClip
    let displayedSourceRange: ClosedRange<Double>
    let size: CGSize
    let editing: Editing?

    @GestureState private var preview: ClipGainPoint?

    private let tint = Color(nsColor: .systemYellow)
    private static let instructions: LocalizedStringKey = "點一下音量線新增音量點，拖曳點可調整位置與音量"
    private static let lineTargetWidth = 20.0
    private static let pointTargetSize = 26.0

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
                lineTarget(curve, plot: plot, envelope: envelope, points: originalPoints, editing: editing)
                ForEach(originalPoints) { point in
                    handle(point, plot: plot, envelope: envelope, editing: editing)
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
                            points: [ClipGainPoint], editing: Editing) -> some View {
        let outline = curve.path.cgPath.copy(strokingWithWidth: Self.lineTargetWidth,
                                             lineCap: .round, lineJoin: .round, miterLimit: 10)
        let hitPath = Path(outline).intersection(Path(CGRect(origin: .zero, size: size)))
        return Rectangle().fill(.clear)
            .contentShape(ClipGainCurve(path: hitPath))
            .gesture(SpatialTapGesture().onEnded { tap in
                editing.select()
                guard !points.contains(where: { point in
                    let center = plot.location(of: point)
                    return abs(tap.location.x - center.x) <= Self.pointTargetSize / 2
                        && abs(tap.location.y - center.y) <= Self.pointTargetSize / 2
                }) else { return }
                let time = automationPointSourceTime(plot.sourceTime(at: tap.location.x),
                                                     within: clip.start...clip.end,
                                                     snapping: editing.snapSourceTime)
                editing.add(time, envelope.decibels(at: time))
            })
            .help(Text(Self.instructions))
            .accessibilityHidden(true)
    }

    private var dot: some View {
        Circle()
            .fill(tint)
            .overlay { Circle().strokeBorder(BeatBlocksPalette.well, lineWidth: 1) }
    }

    private func handle(_ point: ClipGainPoint, plot: ClipGainPlot,
                        envelope: ClipGainEnvelope, editing: Editing) -> some View {
        let current = preview?.id == point.id ? preview ?? point : point
        let range = clip.start...clip.end

        func moved(by translation: CGSize) -> ClipGainPoint {
            let changed = plot.moving(point, by: translation, within: range, snapSourceTime: editing.snapSourceTime)
            return envelope.points.contains { $0.id != point.id && $0.time == changed.time } ? point : changed
        }

        return dot
            .frame(width: 9, height: 9)
            .frame(width: Self.pointTargetSize, height: Self.pointTargetSize)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("editor-surface"))
                .exclusively(before: SpatialTapGesture())
                .updating($preview) { event, preview, _ in
                    if case .first(let drag) = event {
                        preview = moved(by: drag.translation)
                    }
                }
                .onEnded { event in
                    switch event {
                    case .first(let drag):
                        let change = moved(by: drag.translation)
                        editing.move(change.id, change.time, change.decibels)
                    case .second:
                        editing.select()
                    }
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

struct ClipGainPlot {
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

    fileprivate func curve(for envelope: ClipGainEnvelope) -> ClipGainCurve {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y(for: envelope.decibels(at: sourceRange.lowerBound))))
        for point in envelope.points where sourceRange.contains(point.time) {
            path.addLine(to: location(of: point))
        }
        path.addLine(to: CGPoint(x: size.width, y: y(for: envelope.decibels(at: sourceRange.upperBound))))
        return ClipGainCurve(path: path)
    }

    func moving(_ point: ClipGainPoint, by translation: CGSize, within clipRange: ClosedRange<Double>,
                snapSourceTime: (Double) -> Double = { $0 }) -> ClipGainPoint {
        let rawTime = point.time + translation.width / max(size.width, 0.000_001) * sourceSpan
        let time = automationPointSourceTime(rawTime, within: clipRange,
                                             snapping: translation.width == 0 ? { $0 } : snapSourceTime)
        let level = point.decibels - translation.height / pointsPerDecibel
        let rounded = translation.height == 0 ? level : (level * 10).rounded() / 10
        return ClipGainPoint(id: point.id, time: time,
                             decibels: min(levels.upperBound, max(levels.lowerBound, rounded)))
    }
}

func automationPointSourceTime(_ time: Double, within range: ClosedRange<Double>,
                               snapping: (Double) -> Double) -> Double {
    let snapped = snapping(time)
    return min(range.upperBound, max(range.lowerBound, snapped.isFinite ? snapped : time))
}
