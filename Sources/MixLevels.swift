import SwiftUI

struct PlaybackMixLevels: View {
    @ObservedObject var meters: PlaybackMeters

    var body: some View {
        MixLevels(levels: meters.output)
    }
}

struct PlaybackTrackLevelMeter: View {
    @ObservedObject var meters: PlaybackMeters
    let trackID: UUID

    var body: some View {
        TrackLevelMeter(levels: meters.tracks[trackID] ?? [])
    }
}

struct MixLevels: View {
    let levels: [Float]

    private let panel = BeatBlocksPalette.panel
    private let unlit = BeatBlocksPalette.control
    private let muted = BeatBlocksPalette.secondary
    private let red = Color(red: 1, green: 0.36, blue: 0.35)
    private let marks: [Int] = [-60, -48, -36, -24, -12, -6, 0]
    private let channelWidth: CGFloat = 12
    private let valueWidth: CGFloat = 51

    var body: some View {
        HStack(spacing: 12) {
            Text("輸出電平")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BeatBlocksPalette.ink)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 3) {
                HStack(spacing: 8) {
                    Color.clear.frame(width: channelWidth, height: 10)
                    ruler
                    Text("dBFS")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(muted)
                        .frame(width: valueWidth, alignment: .trailing)
                }
                .accessibilityHidden(true)
                channel("L", name: "左聲道", level: readLevel(0))
                channel("R", name: "右聲道", level: readLevel(1))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(panel)
    }

    private var ruler: some View {
        GeometryReader { geometry in
            ForEach(marks, id: \.self) { mark in
                let tick = geometry.size.width * CGFloat(mark + 60) / 60
                Text("\(mark)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(mark == 0 ? red : muted)
                    .position(x: min(max(tick, 8), max(8, geometry.size.width - 4)), y: 5)
            }
        }
        .frame(height: 10)
    }

    private func readLevel(_ index: Int) -> Float {
        guard levels.indices.contains(index), levels[index].isFinite else { return -60 }
        return min(0, max(-60, levels[index]))
    }

    private func channel(_ abbreviation: String, name: String, level: Float) -> some View {
        let fullScale = level == 0
        let number = level <= -60 ? "≤−60" : String(format: level > -0.05 ? "%.2f" : "%.1f", level)
        return HStack(spacing: 8) {
            Text(abbreviation)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(muted)
                .frame(width: channelWidth, alignment: .leading)
            rail(level: level)
            Text(fullScale ? "CLIP" : number)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(fullScale ? red : muted)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.label(name))
        .accessibilityValue(fullScale ? AppText.label("達到滿刻度，0 dBFS") : "\(number) dBFS")
    }

    private func rail(level: Float) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let progress = CGFloat(level + 60) / 60
            ZStack(alignment: .leading) {
                Capsule().fill(unlit)
                Capsule()
                    .fill(LinearGradient(stops: [
                        .init(color: Color(red: 0.31, green: 0.77, blue: 0.62), location: 0),
                        .init(color: Color(red: 0.63, green: 0.91, blue: 0.51), location: 0.79),
                        .init(color: Color(red: 0.96, green: 0.80, blue: 0.40), location: 0.82),
                        .init(color: Color(red: 0.98, green: 0.64, blue: 0.40), location: 0.94),
                        .init(color: red, location: 1),
                    ], startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: width * progress)
                    }
                Rectangle().fill(red.opacity(level == 0 ? 1 : 0.63))
                    .frame(width: 1)
                    .offset(x: max(0, width - 1))
            }
        }
        .frame(height: 7)
    }
}

func trackTint(_ index: Int) -> Color {
    let palette: [Color] = [
        Color(red: 0.30, green: 0.79, blue: 0.67),
        Color(red: 0.67, green: 0.49, blue: 0.95),
        Color(red: 0.96, green: 0.74, blue: 0.32),
        Color(red: 0.35, green: 0.71, blue: 0.98),
        Color(red: 0.93, green: 0.45, blue: 0.72),
        Color(red: 0.62, green: 0.83, blue: 0.39),
        Color(red: 0.43, green: 0.76, blue: 0.94),
    ]
    return palette[max(0, index) % palette.count]
}

struct TrackLevelMeter: View {
    let levels: [Float]

    var body: some View {
        HStack(spacing: 2) {
            rail(levels.first ?? -80)
            rail(levels.dropFirst().first ?? -80)
        }
        .frame(width: 13)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("音軌立體聲電平")
        .accessibilityValue(AppText.format("左 %.1f，右 %.1f dBFS",
                                           levels.first ?? -80, levels.dropFirst().first ?? -80))
    }

    private func rail(_ level: Float) -> some View {
        GeometryReader { geometry in
            let progress = CGFloat(max(0, min(1, (level + 60) / 60)))
            let color: Color = level >= 0 ? .red : level >= -6 ? .yellow : Color(red: 0.42, green: 0.79, blue: 0.51)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(.black.opacity(0.52))
                RoundedRectangle(cornerRadius: 2).fill(color)
                    .frame(height: geometry.size.height * progress)
            }
        }
    }
}
