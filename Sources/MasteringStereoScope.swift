import SwiftUI

struct MasteringStereoScope: View {
    let monitor: MasteringMonitor?
    let playing: Bool
    let position: () -> Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Canvas { context, size in
                drawScope(context, size: size)
            }
            .overlay {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playing || monitor == nil)) { _ in
                    let blend = position().flatMap { monitor?.stereoCloudBlend(at: $0) }
                    Canvas { context, size in
                        guard let blend else { return }
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)
                        let radius = max(1, min(center.x - 18, center.y - 14))
                        drawPoints(blend.earlier, context: context, center: center,
                                   radius: radius, opacity: 1 - blend.fraction)
                        drawPoints(blend.later, context: context, center: center,
                                   radius: radius, opacity: blend.fraction)
                    }
                    .accessibilityHidden(true)
                }
            }
            .frame(height: 126)
            .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(Text("立體聲相位圖"))

            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !playing || monitor == nil)) { _ in
                correlationBar(position().flatMap { monitor?.displayFrame(at: $0)?.correlation })
            }
        }
    }

    private func correlationBar(_ value: Double?) -> some View {
        let reading = value.map { String(format: "%+.2f", abs($0) < 0.005 ? 0 : $0) } ?? "—"
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("相位相關")
                Spacer()
                Text(verbatim: reading).monospacedDigit()
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(BeatBlocksPalette.secondary)

            Canvas { context, size in
                let center = size.width * 0.5
                let track = CGRect(x: 0, y: 2, width: size.width, height: 3)
                context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(BeatBlocksPalette.well))
                let tick = CGRect(x: center - 0.5, y: 0, width: 1, height: 7)
                context.fill(Path(tick), with: .color(BeatBlocksPalette.secondary.opacity(0.6)))
                if let value {
                    let color = value < 0 ? Color.orange : BeatBlocksPalette.cue
                    let x = min(size.width - 1, max(1, center * (1 + value)))
                    let span = CGRect(x: min(center, x), y: 2, width: abs(x - center), height: 3)
                    let indicator = CGRect(x: x - 1.5, y: 0, width: 3, height: 7)
                    context.fill(Path(span), with: .color(color.opacity(0.6)))
                    context.fill(Path(roundedRect: indicator, cornerRadius: 1), with: .color(color))
                }
            }
            .frame(height: 7)

            HStack {
                Text(verbatim: "−1")
                Spacer()
                Text(verbatim: "0")
                Spacer()
                Text(verbatim: "+1")
            }
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(BeatBlocksPalette.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("相位相關"))
        .accessibilityValue(Text(verbatim: reading))
    }

    private func drawScope(_ context: GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = max(1, min(center.x - 18, center.y - 14))
        let grid = BeatBlocksPalette.secondary
        var diamonds = Path()
        for distance in [radius * 0.5, radius] {
            diamonds.move(to: CGPoint(x: center.x, y: center.y - distance))
            diamonds.addLine(to: CGPoint(x: center.x + distance, y: center.y))
            diamonds.addLine(to: CGPoint(x: center.x, y: center.y + distance))
            diamonds.addLine(to: CGPoint(x: center.x - distance, y: center.y))
            diamonds.closeSubpath()
        }
        context.stroke(diamonds, with: .color(grid.opacity(0.3)), lineWidth: 1)

        var axes = Path()
        axes.move(to: CGPoint(x: center.x - radius, y: center.y))
        axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        axes.move(to: CGPoint(x: center.x, y: center.y - radius))
        axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        context.stroke(axes, with: .color(grid.opacity(0.24)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

        let labels: [(String, CGPoint)] = [
            ("M", CGPoint(x: center.x, y: center.y - radius - 7)),
            ("S", CGPoint(x: center.x + radius + 10, y: center.y)),
            ("L", CGPoint(x: center.x - radius * 0.62, y: center.y - radius * 0.58)),
            ("R", CGPoint(x: center.x + radius * 0.62, y: center.y - radius * 0.58))
        ]
        for (title, point) in labels {
            context.draw(Text(verbatim: title).font(.system(size: 9, design: .monospaced))
                .foregroundStyle(grid), at: point)
        }
    }

    private func drawPoints(_ points: [MasteringStereoPoint], context: GraphicsContext,
                            center: CGPoint, radius: Double, opacity: Double) {
        guard !points.isEmpty, opacity > 0 else { return }
        let reference = points.reduce(1.0) { largest, point in
            max(largest, abs(Double(point.side)) + abs(Double(point.mid)))
        }
        let scale = radius / reference
        var trace = Path()
        for point in points {
            let x = center.x - Double(point.side) * scale
            let y = center.y - Double(point.mid) * scale
            trace.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
        }
        context.fill(trace, with: .color(BeatBlocksPalette.cue.opacity(0.82 * opacity)))
    }
}
