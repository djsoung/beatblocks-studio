import SwiftUI

private let inputInk = BeatBlocksPalette.accent.opacity(0.65)
private let outputInk = BeatBlocksPalette.cue
private let eqInk = Color(red: 0.94, green: 0.63, blue: 0.24)

struct MasteringSignalView: View {
    let monitor: MasteringMonitor?
    let playing: Bool
    let position: () -> Double?
    let tone: MasteringTone?
    let scope: MasteringScope

    private var spectrumTitle: LocalizedStringKey { scope == .mainOut ? "混音頻譜" : "單曲頻譜" }
    private var spectrumLabel: LocalizedStringKey { scope == .mainOut ? "總輸出頻譜圖" : "單曲頻譜圖" }
    private var playbackHint: LocalizedStringKey {
        scope == .mainOut ? "播放混音時顯示頻譜" : "試聽單曲時顯示頻譜"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                spectrum.frame(minWidth: 348)
                meters.frame(width: 176)
            }
            VStack(alignment: .leading, spacing: 12) {
                spectrum
                meters
            }
        }
    }

    private var spectrum: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(spectrumTitle)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                key("調音前", tint: inputInk)
                key("實際播放", tint: outputInk)
                if tone?.enabled == true { key("EQ 響應", tint: eqInk) }
            }
            MasteringSpectrumScale(tone: tone)
                .equatable()
                .overlay {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playing || monitor == nil)) { _ in
                        let frame = position().flatMap { monitor?.displayFrame(at: $0) }
                        Canvas { context, size in
                            guard let frame else { return }
                            let bounds = MasteringSpectrumScale.bounds(for: size)
                            trace(frame.inputSpectrum, context: context, bounds: bounds, tint: inputInk)
                            trace(frame.outputSpectrum, context: context, bounds: bounds, tint: outputInk)
                        }
                        .accessibilityHidden(true)
                    }
                }
                .frame(height: 190)
                .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(Text(spectrumLabel))
            Text(playbackHint)
                .font(.system(size: 11))
                .foregroundStyle(BeatBlocksPalette.secondary)
                .opacity(monitor == nil ? 1 : 0)
                .accessibilityHidden(monitor != nil)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("輸入／輸出電平")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !playing || monitor == nil)) { _ in
                let frame = position().flatMap { monitor?.displayFrame(at: $0) }
                VStack(alignment: .leading, spacing: 11) {
                    meterGroup("調音前", value: frame?.input, tint: inputInk)
                    Divider()
                    meterGroup("實際播放", value: frame?.output, tint: outputInk)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeatBlocksPalette.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func meterGroup(_ title: LocalizedStringKey, value: MasteringMeter?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: "RMS")
                Text(verbatim: "Peak")
            }
            .font(.system(size: 10))
            .foregroundStyle(BeatBlocksPalette.secondary)
            meterChannel("L", peak: value?.peakDB.first, rms: value?.rmsDB.first, tint: tint)
            meterChannel("R", peak: value?.peakDB.last, rms: value?.rmsDB.last, tint: tint)
        }
    }

    private func meterChannel(_ label: String, peak: Double?, rms: Double?, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: label).frame(width: 10, alignment: .leading)
            GeometryReader { geometry in
                let width = geometry.size.width
                let rmsWidth = width * meterFraction(rms)
                let peakX = max(0, min(width - 1, width * meterFraction(peak)))
                ZStack(alignment: .leading) {
                    Capsule().fill(BeatBlocksPalette.well)
                    Capsule().fill(tint).frame(width: rmsWidth)
                    if peak != nil {
                        Rectangle().fill((peak ?? 0) > 0 ? Color.red : tint)
                            .frame(width: 1)
                            .offset(x: peakX)
                    }
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
            Text(verbatim: levelText(rms)).frame(width: 32, alignment: .trailing)
            Text(verbatim: levelText(peak)).frame(width: 32, alignment: .trailing)
                .foregroundStyle((peak ?? 0) > 0 ? Color.red : BeatBlocksPalette.ink)
        }
        .font(.system(size: 10, design: .monospaced))
        .accessibilityElement(children: .combine)
    }

    private func meterFraction(_ value: Double?) -> Double {
        min(1, max(0, ((value ?? -60) + 60) / 60))
    }

    private func levelText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return value <= -90 ? "−∞" : value.formatted(.number.precision(.fractionLength(1)))
    }

    private func key(_ title: LocalizedStringKey, tint: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(tint).frame(width: 13, height: 2).accessibilityHidden(true)
            Text(title)
        }
        .font(.system(size: 10))
    }

    private func trace(_ samples: [Float], context: GraphicsContext, bounds: CGRect, tint: Color) {
        guard samples.count > 1 else { return }
        var path = Path()
        for (index, value) in samples.enumerated() {
            let x = bounds.minX + bounds.width * Double(index) / Double(samples.count - 1)
            let location = CGPoint(x: x, y: MasteringSpectrumScale.y(for: Double(value), in: bounds))
            if index == 0 { path.move(to: location) }
            else { path.addLine(to: location) }
        }
        context.stroke(path, with: .color(tint), lineWidth: 1.45)
    }
}

private struct MasteringSpectrumScale: View, Equatable {
    let tone: MasteringTone?

    static func bounds(for size: CGSize) -> CGRect {
        CGRect(x: 39, y: 10, width: max(1, size.width - 66), height: max(1, size.height - 35))
    }

    static func y(for level: Double, in bounds: CGRect) -> Double {
        bounds.maxY - bounds.height * (min(6, max(-90, level)) + 90) / 96
    }

    var body: some View {
        let eqResponse = tone?.enabled == true ? (0...96).map { step in
            MasteringDSP.toneResponse(at: 20 * pow(1000, Double(step) / 96), sampleRate: 48_000, tone: tone)
        } : []
        Canvas { context, size in
            let bounds = Self.bounds(for: size)
            drawGrid(context, bounds: bounds)
            guard !eqResponse.isEmpty else { return }
            var path = Path()
            for (index, gain) in eqResponse.enumerated() {
                let point = CGPoint(x: bounds.minX + bounds.width * Double(index) / 96,
                                    y: bounds.midY - bounds.height * min(1, max(-1, gain / 18)) * 0.5)
                if index == 0 { path.move(to: point) }
                else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(eqInk), style: StrokeStyle(lineWidth: 1.35, dash: [4, 2]))
            for (label, y) in [("+18", bounds.minY), ("0", bounds.midY), ("−18", bounds.maxY)] {
                context.draw(Text(verbatim: label).font(.system(size: 9, design: .monospaced)).foregroundStyle(eqInk),
                             at: CGPoint(x: bounds.maxX + 4, y: y), anchor: .leading)
            }
        }
    }

    private func drawGrid(_ context: GraphicsContext, bounds: CGRect) {
        let labels: [(Double, String)] = [(20, "20"), (50, "50"), (100, "100"), (250, "250"),
                                         (500, "500"), (1000, "1k"), (2500, "2.5k"), (5000, "5k"),
                                         (10000, "10k"), (20000, "20k")]
        var grid = Path()
        for (frequency, label) in labels {
            let x = bounds.minX + bounds.width * log(frequency / 20) / log(1000)
            grid.move(to: CGPoint(x: x, y: bounds.minY))
            grid.addLine(to: CGPoint(x: x, y: bounds.maxY))
            context.draw(Text(verbatim: label).font(.system(size: 9, design: .monospaced))
                .foregroundStyle(BeatBlocksPalette.secondary), at: CGPoint(x: x, y: bounds.maxY + 6), anchor: .top)
        }
        for level in [-90.0, -72, -54, -36, -18, 0] {
            let y = Self.y(for: level, in: bounds)
            grid.move(to: CGPoint(x: bounds.minX, y: y))
            grid.addLine(to: CGPoint(x: bounds.maxX, y: y))
            context.draw(Text(verbatim: "\(Int(level))").font(.system(size: 9, design: .monospaced))
                .foregroundStyle(BeatBlocksPalette.secondary), at: CGPoint(x: bounds.minX - 6, y: y), anchor: .trailing)
        }
        context.stroke(grid, with: .color(BeatBlocksPalette.line))
    }
}

struct MasteringDynamicsView: View {
    let settings: MasteringSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("壓縮曲線（輸入 → 輸出 dBFS）")
                .font(.system(size: 10))
                .foregroundStyle(BeatBlocksPalette.secondary)
            Canvas { context, size in
                let bounds = CGRect(x: 24, y: 8, width: max(1, size.width - 32), height: max(1, size.height - 28))
                func point(_ input: Double, _ output: Double) -> CGPoint {
                    CGPoint(x: bounds.minX + bounds.width * (input + 60) / 66,
                            y: bounds.maxY - bounds.height * (min(6, max(-60, output)) + 60) / 66)
                }
                var grid = Path()
                for value in [-60.0, -40, -20, 0] {
                    let start = point(value, -60)
                    grid.move(to: start)
                    grid.addLine(to: point(value, 6))
                    let side = point(-60, value)
                    grid.move(to: side)
                    grid.addLine(to: point(6, value))
                    let label = Text(verbatim: "\(Int(value))").font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(BeatBlocksPalette.secondary)
                    context.draw(label, at: CGPoint(x: start.x, y: start.y + 5), anchor: .top)
                    context.draw(label, at: CGPoint(x: side.x - 4, y: side.y), anchor: .trailing)
                }
                context.stroke(grid, with: .color(BeatBlocksPalette.line))
                var unity = Path()
                unity.move(to: point(-60, -60))
                unity.addLine(to: point(6, 6))
                context.stroke(unity, with: .color(BeatBlocksPalette.secondary.opacity(0.45)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                var curve = Path()
                for index in 0...66 {
                    let input = Double(index - 60)
                    let location = point(input, MasteringDSP.steadyOutputDB(input, settings: settings))
                    if index == 0 { curve.move(to: location) }
                    else { curve.addLine(to: location) }
                }
                context.stroke(curve, with: .color(outputInk), lineWidth: 1.6)
            }
            .frame(height: 123)
            .background(BeatBlocksPalette.well, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
        }
    }
}
