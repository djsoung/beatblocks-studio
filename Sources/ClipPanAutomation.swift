import SwiftUI

struct ClipPanAutomation: View {
    struct Editing {
        let select: () -> Void
        let setBalance: (Double) -> Void
        let add: (Double, Double) -> Void
        let move: (UUID, Double, Double) -> Void
        let remove: (UUID) -> Void
        var snapSourceTime: (Double) -> Double = { $0 }
    }

    private enum Preview {
        case balance(time: Double, pan: Double)
        case point(ClipPanPoint)

        var location: (time: Double, pan: Double) {
            switch self {
            case .balance(let time, let pan): return (time, pan)
            case .point(let point): return (point.time, point.pan)
            }
        }
    }

    let clip: TimelineClip
    let sourceRange: ClosedRange<Double>
    let size: CGSize
    let gainLineVisible: Bool
    let editing: Editing?

    @GestureState private var preview: Preview?

    private let tint = Color(red: 0.38, green: 0.72, blue: 1)
    private let pointTarget = 24.0
    private let lineTarget = 16.0
    private static let instructions: LocalizedStringKey = "點一下藍線加平衡點，上拖偏左、下拖偏右"

    private var sourceSpan: Double { sourceRange.upperBound - sourceRange.lowerBound }
    private var top: Double { min(18, size.height * 0.25) }
    private var bottom: Double { max(top + 1, size.height - 9) }

    var body: some View {
        let original = ClipPanEnvelope(clip.panPoints ?? [], basePan: clip.pan)
        let visiblePoints = original.points.filter { sourceRange.contains($0.time) }
        let curve = path(for: previewEnvelope(original))
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.stroke(curve, with: .color(BeatBlocksPalette.well.opacity(0.85)), lineWidth: 3.5)
                context.stroke(curve, with: .color(tint), lineWidth: 1.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if let editing {
                let hitRegion = panHitRegion(original)
                editableLine(curve, original: original, points: visiblePoints, hitRegion: hitRegion, editing: editing)
                ForEach(visiblePoints) { point in
                    editablePoint(point, hitRegion: hitRegion, envelope: original, editing: editing)
                }
            } else {
                ForEach(visiblePoints) { point in
                    diamond.position(location(time: point.time, pan: point.pan))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if let preview {
                let value = preview.location
                let point = location(time: value.time, pan: value.pan)
                if case .point(let inserted) = preview, !original.points.contains(where: { $0.id == inserted.id }) {
                    diamond.position(point).allowsHitTesting(false).accessibilityHidden(true)
                }
                Text(verbatim: panLabel(value.pan))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 3))
                    .position(x: min(max(20, point.x), max(20, size.width - 20)),
                              y: min(max(9, point.y - 14), size.height - 9))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private var diamond: some View {
        Rectangle().fill(tint)
            .overlay { Rectangle().strokeBorder(BeatBlocksPalette.well, lineWidth: 1) }
            .frame(width: 7, height: 7)
            .rotationEffect(.degrees(45))
    }

    private func editableLine(_ curve: Path, original: ClipPanEnvelope, points: [ClipPanPoint],
                              hitRegion: Path, editing: Editing) -> some View {
        let outline = curve.cgPath.copy(strokingWithWidth: lineTarget, lineCap: .round,
                                        lineJoin: .round, miterLimit: 10)
        let shape = ClipPanHitShape(outline: Path(outline).intersection(hitRegion))
        return Rectangle().fill(.clear)
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 3).exclusively(before: SpatialTapGesture())
                .updating($preview) { event, value, _ in
                    if case .first(let drag) = event { value = lineEdit(drag, original: original, editing: editing) }
                }
                .onEnded { event in
                    editing.select()
                    switch event {
                    case .first(let drag):
                        switch lineEdit(drag, original: original, editing: editing) {
                        case .balance(_, let pan): editing.setBalance(pan)
                        case .point(let point): editing.add(point.time, point.pan)
                        }
                    case .second(let tap):
                        guard !points.contains(where: { point in
                            let center = location(time: point.time, pan: point.pan)
                            return abs(center.x - tap.location.x) <= pointTarget / 2
                                && abs(center.y - tap.location.y) <= pointTarget / 2
                        }) else { return }
                        let time = automationPointSourceTime(sourceTime(at: tap.location.x),
                                                             within: clip.start...clip.end,
                                                             snapping: editing.snapSourceTime)
                        editing.add(time, original.pan(at: time))
                    }
                })
            .help(Text(Self.instructions))
            .accessibilityHidden(true)
    }

    private func editablePoint(_ point: ClipPanPoint, hitRegion: Path, envelope: ClipPanEnvelope,
                               editing: Editing) -> some View {
        let shown: ClipPanPoint
        if case .point(let changed) = preview, changed.id == point.id { shown = changed }
        else { shown = point }
        let center = location(time: shown.time, pan: shown.pan)
        let rect = CGRect(x: 0, y: 0, width: pointTarget, height: pointTarget)
        let localHitRegion = hitRegion.offsetBy(dx: pointTarget / 2 - center.x, dy: pointTarget / 2 - center.y)
        return diamond
            .frame(width: pointTarget, height: pointTarget)
            .contentShape(ClipPanHitShape(outline: Path(rect).intersection(localHitRegion)))
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("editor-surface"))
                .exclusively(before: SpatialTapGesture())
                .updating($preview) { event, value, _ in
                    if case .first(let drag) = event {
                        value = .point(move(point, by: drag.translation, envelope: envelope, editing: editing))
                    }
                }
                .onEnded { event in
                    editing.select()
                    if case .first(let drag) = event {
                        let moved = move(point, by: drag.translation, envelope: envelope, editing: editing)
                        editing.move(moved.id, moved.time, moved.pan)
                    }
                })
            .contextMenu {
                Button("移除聲道平衡點", role: .destructive) { editing.remove(point.id) }
            }
            .help(Text(Self.instructions))
            .accessibilityLabel("聲道平衡點")
            .accessibilityValue(Text(verbatim: "\(formatTime(shown.time, precise: true)) · \(panLabel(shown.pan))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: editing.move(point.id, point.time, min(1, point.pan + 0.01))
                case .decrement: editing.move(point.id, point.time, max(-1, point.pan - 0.01))
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("移除聲道平衡點")) { editing.remove(point.id) }
            .position(center)
    }

    private func previewEnvelope(_ original: ClipPanEnvelope) -> ClipPanEnvelope {
        switch preview {
        case .balance(_, let pan): return ClipPanEnvelope([], basePan: pan)
        case .point(let point):
            return ClipPanEnvelope(original.points.filter { $0.id != point.id } + [point], basePan: clip.pan)
        case nil: return original
        }
    }

    private func lineEdit(_ drag: DragGesture.Value, original: ClipPanEnvelope, editing: Editing) -> Preview {
        let rawTime = sourceTime(at: drag.startLocation.x)
        if original.points.isEmpty {
            return .balance(time: rawTime, pan: shiftedPan(original.pan(at: rawTime), by: drag.translation.height))
        }
        let time = automationPointSourceTime(rawTime, within: clip.start...clip.end, snapping: editing.snapSourceTime)
        let pan = shiftedPan(original.pan(at: time), by: drag.translation.height)
        return .point(ClipPanPoint(time: time, pan: pan))
    }

    private func move(_ point: ClipPanPoint, by translation: CGSize, envelope: ClipPanEnvelope,
                      editing: Editing) -> ClipPanPoint {
        let rawTime = point.time + translation.width / max(size.width, 0.000_001) * sourceSpan
        let time = automationPointSourceTime(rawTime, within: clip.start...clip.end,
                                             snapping: translation.width == 0 ? { $0 } : editing.snapSourceTime)
        guard !envelope.points.contains(where: { $0.id != point.id && $0.time == time }) else { return point }
        return ClipPanPoint(id: point.id, time: time, pan: shiftedPan(point.pan, by: translation.height))
    }

    private func shiftedPan(_ start: Double, by offset: Double) -> Double {
        min(1, max(-1, start + 2 * offset / (bottom - top)))
    }

    private func sourceTime(at x: Double) -> Double {
        sourceRange.lowerBound + min(1, max(0, x / max(size.width, 0.000_001))) * sourceSpan
    }

    private func location(time: Double, pan: Double) -> CGPoint {
        let x = sourceSpan > 0 ? (time - sourceRange.lowerBound) / sourceSpan * size.width : 0
        return CGPoint(x: x, y: top + (1 + pan) * 0.5 * (bottom - top))
    }

    private func path(for envelope: ClipPanEnvelope) -> Path {
        var curve = Path()
        curve.move(to: location(time: sourceRange.lowerBound, pan: envelope.pan(at: sourceRange.lowerBound)))
        for point in envelope.points where sourceRange.contains(point.time) {
            curve.addLine(to: location(time: point.time, pan: point.pan))
        }
        curve.addLine(to: location(time: sourceRange.upperBound, pan: envelope.pan(at: sourceRange.upperBound)))
        return curve
    }

    private func panHitRegion(_ pan: ClipPanEnvelope) -> Path {
        let bounds = Path(CGRect(origin: .zero, size: size))
        guard gainLineVisible else { return bounds }
        let gain = ClipGainEnvelope(clip.gainPoints ?? [])
        let gainPlot = ClipGainPlot(sourceRange: sourceRange, size: size)
        let times = Set(([sourceRange.lowerBound, sourceRange.upperBound]
                         + pan.points.map(\.time) + gain.points.map(\.time)).filter(sourceRange.contains)).sorted()
        let positions = times.map { time in
            (pan: location(time: time, pan: pan.pan(at: time)), gain: gainPlot.y(for: gain.decibels(at: time)))
        }
        var region = Path()
        for (start, end) in zip(positions, positions.dropFirst()) {
            let startDelta = start.pan.y - start.gain
            let endDelta = end.pan.y - end.gain
            let startMiddle = CGPoint(x: start.pan.x, y: (start.pan.y + start.gain) * 0.5)
            let endMiddle = CGPoint(x: end.pan.x, y: (end.pan.y + end.gain) * 0.5)
            if startDelta * endDelta < 0 {
                let fraction = startDelta / (startDelta - endDelta)
                let cross = CGPoint(x: startMiddle.x + (endMiddle.x - startMiddle.x) * fraction,
                                    y: startMiddle.y + (endMiddle.y - startMiddle.y) * fraction)
                addHitBand(from: startMiddle, to: cross, above: startDelta < 0, to: &region)
                addHitBand(from: cross, to: endMiddle, above: endDelta < 0, to: &region)
            } else {
                addHitBand(from: startMiddle, to: endMiddle, above: startDelta + endDelta < 0, to: &region)
            }
        }
        return region
    }

    private func addHitBand(from start: CGPoint, to end: CGPoint, above: Bool, to path: inout Path) {
        let edge = above ? 0 : size.height
        path.move(to: start)
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x, y: edge))
        path.addLine(to: CGPoint(x: start.x, y: edge))
        path.closeSubpath()
    }

    private func panLabel(_ pan: Double) -> String {
        let amount = (abs(pan) * 100).formatted(.number.precision(.fractionLength(1)))
        if abs(pan) < 0.0005 { return amount }
        return (pan < 0 ? "L" : "R") + amount
    }
}

private struct ClipPanHitShape: Shape {
    let outline: Path

    func path(in rect: CGRect) -> Path { outline }
}
