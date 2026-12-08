import Foundation

enum TimelineZoom {
    static let minimumPointsPerSecond = 5.0
    static let maximumPointsPerSecond = 3_072_000.0
    static let multitrackLimits = minimumPointsPerSecond...maximumPointsPerSecond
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
}

struct TimelineTickScale {
    let majorInterval: Double
    let minorInterval: Double
    private let fractionDigits: Int

    init(pointsPerSecond: Double) {
        let scale = pointsPerSecond.isFinite && pointsPerSecond > 0 ? pointsPerSecond : 1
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
        let fractionDigits = min(6, max(self.fractionDigits, minimumFractionDigits))
        let scale = Int(pow(10, Double(fractionDigits)))
        let seconds = time.isFinite ? max(0, min(86_400_000, time)) : 0
        let ticks = Int((seconds * Double(scale)).rounded())
        let whole = ticks / scale
        let prefix = String(format: "%d:%02d", whole / 60, whole % 60)
        return fractionDigits > 0 ? prefix + String(format: ".%0*d", fractionDigits, ticks % scale) : prefix
    }
}
