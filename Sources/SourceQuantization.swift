import SwiftUI

enum SourceQuantizationInterval: Int, CaseIterable {
    case fourBeats = 4
    case eightBeats = 8
    case sixteenBeats = 16
    case thirtyTwoBeats = 32

    var title: LocalizedStringKey {
        switch self {
        case .fourBeats: "4 拍"
        case .eightBeats: "1 個八拍"
        case .sixteenBeats: "2 個八拍"
        case .thirtyTwoBeats: "4 個八拍"
        }
    }
}

enum SourceQuantizationLineWidth: Int, CaseIterable {
    case thin = 1
    case medium = 2
    case thick = 3

    var stroke: StrokeStyle {
        StrokeStyle(lineWidth: CGFloat(rawValue), dash: [4, 3])
    }

    var title: LocalizedStringKey {
        switch self {
        case .thin: "1 點（細）"
        case .medium: "2 點（中）"
        case .thick: "3 點（粗）"
        }
    }
}

struct SourceQuantizationMenu: View {
    @Binding var interval: SourceQuantizationInterval
    @Binding var lineWidth: SourceQuantizationLineWidth

    var body: some View {
        Menu {
            Picker("量化間隔", selection: $interval) {
                ForEach(SourceQuantizationInterval.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            Divider()
            Picker("藍色虛線寬度", selection: $lineWidth) {
                ForEach(SourceQuantizationLineWidth.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 4))
                    path.addLine(to: CGPoint(x: 13, y: 4))
                }
                .stroke(BeatBlocksPalette.accent, style: lineWidth.stroke)
                .frame(width: 13, height: 8)
                .accessibilityHidden(true)
                Text(interval.title).lineLimit(1)
            }
            .fixedSize()
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .frame(width: 96)
        .accessibilityLabel("量化線")
        .accessibilityValue(Text(interval.title) + Text(verbatim: ", ") + Text(lineWidth.title))
        .help("量化線")
    }
}

struct SourceQuantizationTicks {
    struct Tick {
        let beat: Double
        let x: Double
    }

    let bpm: Double
    let firstBeat: Double
    let sourceStart: Double
    let sourceEnd: Double
    let scale: Double

    var beatSpacing: Double { (60 / bpm) * scale }

    func quantizationStep(_ interval: SourceQuantizationInterval, lineWidth: SourceQuantizationLineWidth) -> Double {
        let beats = Double(interval.rawValue)
        let spacing = beatSpacing * beats
        guard spacing.isFinite, spacing > 0 else { return beats }
        let legibleSpacing = Double(lineWidth.rawValue) + 3
        let ratio = legibleSpacing / spacing
        // At far zoom, the visible lines remain a subset of the selected beat intervals.
        return ratio > 1 ? beats * pow(2, ceil(log2(ratio))) : beats
    }

    func positions(every beats: Double, padding: Double) -> [Tick] {
        guard (20...400).contains(bpm), firstBeat.isFinite, sourceStart.isFinite, sourceEnd.isFinite,
              sourceEnd >= sourceStart, scale.isFinite, scale > 0, beats.isFinite, beats > 0 else { return [] }
        let duration = (60 / bpm) * beats
        let overlap = padding / scale
        let first = max(0, ceil((sourceStart - overlap - firstBeat) / duration - 0.000_000_1))
        let last = floor((sourceEnd + overlap - firstBeat) / duration + 0.000_000_1)
        guard first <= last, last - first < 2_048, last < Double(Int.max) else { return [] }
        return (Int(first)...Int(last)).map { index in
            let step = Double(index)
            return Tick(beat: step * beats, x: (firstBeat - sourceStart + step * duration) * scale)
        }
    }
}

struct SourceQuantizationGrid: View {
    let bpm: Double
    let firstBeat: Double
    let sourceStart: Double
    let sourceEnd: Double
    let scale: Double
    let interval: SourceQuantizationInterval
    let lineWidth: SourceQuantizationLineWidth

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 25 else { return }
            let ticks = SourceQuantizationTicks(bpm: bpm, firstBeat: firstBeat,
                                               sourceStart: sourceStart, sourceEnd: sourceEnd, scale: scale)
            let step = ticks.quantizationStep(interval, lineWidth: lineWidth)
            var context = context
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            var beats = Path()
            var counts = Path()
            var quantization = Path()
            let subdivisions: Double = ticks.beatSpacing >= 7 ? 1 : 4
            if ticks.beatSpacing >= 2.5 {
                for tick in ticks.positions(every: subdivisions, padding: 0.5) {
                    guard tick.beat.truncatingRemainder(dividingBy: step) != 0 else { continue }
                    if tick.beat.truncatingRemainder(dividingBy: 8) == 0 {
                        counts.move(to: CGPoint(x: tick.x, y: 19))
                        counts.addLine(to: CGPoint(x: tick.x, y: size.height - 5))
                    } else {
                        beats.move(to: CGPoint(x: tick.x, y: 25))
                        beats.addLine(to: CGPoint(x: tick.x, y: size.height - 5))
                    }
                }
            }
            for tick in ticks.positions(every: step, padding: Double(lineWidth.rawValue) / 2) {
                quantization.move(to: CGPoint(x: tick.x, y: 17))
                quantization.addLine(to: CGPoint(x: tick.x, y: size.height - 3))
            }
            context.stroke(beats, with: .color(BeatBlocksPalette.grid.opacity(0.19)), lineWidth: 1)
            context.stroke(counts, with: .color(BeatBlocksPalette.grid.opacity(0.42)), lineWidth: 1)
            context.stroke(quantization, with: .color(BeatBlocksPalette.accent.opacity(0.90)), style: lineWidth.stroke)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
