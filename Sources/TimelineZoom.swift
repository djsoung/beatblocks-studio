import Foundation

enum TimelineZoom {
    static let minimumPointsPerSecond = 5.0
    static let maximumPointsPerSecond = 3_072_000.0
    static let multitrackLimits = minimumPointsPerSecond...maximumPointsPerSecond
    static let trackHeightLimits = 80.0...720.0
    static let buttonFactor = sqrt(2.0)

    static func sliderFraction(for scale: Double, in limits: ClosedRange<Double>) -> Double {
        let span = log(limits.upperBound / limits.lowerBound)
        guard span > 0 else { return 0 }
        let bounded = min(limits.upperBound, max(limits.lowerBound, scale))
        return log(bounded / limits.lowerBound) / span
    }

    static func scale(forSliderFraction fraction: Double, in limits: ClosedRange<Double>) -> Double {
        let bounded = min(1, max(0, fraction))
        return min(limits.upperBound, limits.lowerBound * exp(log(limits.upperBound / limits.lowerBound) * bounded))
    }

    static func dragPreviewOffset(pointer: Double, anchor: Double, leading: Double, trailing: Double) -> Double {
        min(3600 - trailing, max(-leading, pointer - anchor))
    }
}

enum MusicalSnapDivision: String, CaseIterable, Sendable {
    case bar, beat, halfBeat, quarterBeat

    var beats: Double {
        switch self {
        case .bar: 4
        case .beat: 1
        case .halfBeat: 0.5
        case .quarterBeat: 0.25
        }
    }

    var title: String {
        switch self {
        case .bar: "小節"
        case .beat: "整拍"
        case .halfBeat: "半拍"
        case .quarterBeat: "四分之一拍"
        }
    }
}

struct TimelineMusicalGrid: Sendable, Equatable {
    let bpm: Double
    let origin: Double

    init?(bpm: Double, origin: Double) {
        guard (20...800).contains(bpm), origin.isFinite else { return nil }
        self.bpm = bpm
        self.origin = origin
    }

    var beatDuration: Double { 60 / bpm }
    var barDuration: Double { beatDuration * 4 }

    func clipPlacement(at position: Double, beatOffset: Double, division: MusicalSnapDivision)
        -> (position: Double, beatTime: Double) {
        let offset = beatOffset.isFinite ? max(0, beatOffset) : 0
        let time = snap(position + offset, division: division, in: offset...(3600 + offset))
        return (time - offset, time)
    }

    func splitTime(_ time: Double, in clip: TimelineClip, division: MusicalSnapDivision) -> Double {
        let inset = 0.020 / clip.rate
        let start = clip.position + inset
        let end = clip.finish - inset
        guard start <= end, time > clip.position, time < clip.finish else { return time }
        return snap(time, division: division, in: start...end)
    }

    func snap(_ time: Double, division: MusicalSnapDivision, in limits: ClosedRange<Double>? = nil) -> Double {
        guard time.isFinite else { return time }
        let interval = beatDuration * division.beats
        let nearest = ((time - origin) / interval).rounded()
        guard let limits else { return origin + nearest * interval }
        let first = ceil((limits.lowerBound - origin) / interval - 1e-9)
        let last = floor((limits.upperBound - origin) / interval + 1e-9)
        if first <= last {
            let snapped = origin + min(last, max(first, nearest)) * interval
            return min(limits.upperBound, max(limits.lowerBound, snapped))
        }
        return min(limits.upperBound, max(limits.lowerBound, time))
    }

    func sourceTime(_ time: Double, clipStart: Double, clipPosition: Double, rate: Double,
                    division: MusicalSnapDivision, within clipRange: ClosedRange<Double>? = nil) -> Double {
        guard rate.isFinite, rate > 0 else { return time }
        let limits = clipRange.map {
            (clipPosition + ($0.lowerBound - clipStart) / rate)...(clipPosition + ($0.upperBound - clipStart) / rate)
        }
        let timelineTime = clipPosition + (time - clipStart) / rate
        return clipStart + (snap(timelineTime, division: division, in: limits) - clipPosition) * rate
    }
}

struct TimelineTickScale {
    let majorInterval: Double
    let minorInterval: Double
    let origin: Double
    private let fractionDigits: Int
    private let musicalBeat: Double?
    var isMusical: Bool { musicalBeat != nil }

    init(pointsPerSecond: Double, musicalGrid: TimelineMusicalGrid? = nil,
         division: MusicalSnapDivision = .beat) {
        let scale = pointsPerSecond.isFinite && pointsPerSecond > 0 ? pointsPerSecond : 1
        origin = musicalGrid?.origin ?? 0
        musicalBeat = musicalGrid?.beatDuration
        if let grid = musicalGrid {
            let beat = grid.beatDuration
            let bar = grid.barDuration
            let labeledBarStride = pow(2, max(0, ceil(log2(64 / (bar * scale)))))
            majorInterval = beat * scale >= 64 ? beat : bar * labeledBarStride
            let requested = beat * division.beats
            if requested * scale >= 8, requested <= majorInterval {
                minorInterval = requested
            } else if beat * scale >= 8 {
                minorInterval = beat
            } else {
                minorInterval = max(bar, majorInterval / 4)
            }
            fractionDigits = 0
            return
        }
        let minimumInterval = 92 / scale
        if minimumInterval >= 1 {
            majorInterval = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1_800, 3_600]
                .first { $0 >= minimumInterval } ?? 3_600
        } else {
            let base = pow(10, floor(log10(minimumInterval)))
            majorInterval = ([1.0, 2, 2.5, 5, 10].first { $0 * base >= minimumInterval } ?? 10) * base
        }
        minorInterval = majorInterval / 5
        let interval = majorInterval
        fractionDigits = (0...6).first { digits in
            let scaled = interval * pow(10, Double(digits))
            return abs(scaled - scaled.rounded()) < 0.000_001
        } ?? 6
    }

    func label(at time: Double, minimumFractionDigits: Int = 0) -> String {
        if let beat = musicalBeat {
            let steps = ((time - origin) / beat).rounded()
            guard steps.isFinite, steps >= 0, steps < 1e9 else { return "" }
            let index = Int(steps)
            let beatInBar = index % 4
            let bar = (index - beatInBar) / 4 + 1
            return majorInterval == beat ? "\(bar).\(beatInBar + 1)" : "\(bar)"
        }
        let fractionDigits = min(6, max(self.fractionDigits, minimumFractionDigits))
        let scale = Int(pow(10, Double(fractionDigits)))
        let seconds = time.isFinite ? max(0, min(86_400_000, time)) : 0
        let ticks = Int((seconds * Double(scale)).rounded())
        let whole = ticks / scale
        let prefix = String(format: "%d:%02d", whole / 60, whole % 60)
        return fractionDigits > 0 ? prefix + String(format: ".%0*d", fractionDigits, ticks % scale) : prefix
    }
}
