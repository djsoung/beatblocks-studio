import Foundation

struct MasteringTone: Codable, Equatable, Sendable {
    var enabled = false
    var lowDB = 0.0
    var midDB = 0.0
    var highDB = 0.0

    static let frequencies = [100.0, 1_000.0, 8_000.0]
    var gains: [Double] { [lowDB, midDB, highDB] }
}

struct MasteringSettings: Codable, Equatable, Sendable {
    var imagerEnabled = false
    var stereoWidth = 100.0
    var dynamicsEnabled = false
    var thresholdDB = -18.0
    var ratio = 2.0
    var attackMS = 25.0
    var releaseMS = 150.0
    var makeupDB = 0.0
    var limiterEnabled = false
    var ceilingDB = -1.0
    var tone: MasteringTone?

    var isActive: Bool { imagerEnabled || dynamicsEnabled || limiterEnabled || tone?.enabled == true }
}

enum MasteringDSP {
    static func process(_ audio: SongAudio, settings: MasteringSettings) -> SongAudio {
        guard settings.isActive, audio.sampleRate.isFinite, audio.sampleRate > 0,
              let first = audio.channels.first, !first.isEmpty,
              audio.channels.allSatisfy({ $0.count == first.count }) else { return audio }

        let width = bounded(settings.stereoWidth, to: 0...200, default: 100) / 100
        let ratio = bounded(settings.ratio, to: 1...20, default: 2)
        let makeup = bounded(settings.makeupDB, to: -24...24, default: 0)
        let image = settings.imagerEnabled && width != 1 && audio.channels.count >= 2
        let compress = settings.dynamicsEnabled && (ratio > 1 || makeup != 0)
        let toneFilters = filters(for: settings.tone, sampleRate: audio.sampleRate)
        guard image || compress || settings.limiterEnabled || !toneFilters.isEmpty else { return audio }

        var channels = audio.channels
        if !toneFilters.isEmpty {
            for channel in channels.indices {
                var filters = toneFilters
                var samples = channels[channel]
                for frame in samples.indices {
                    var sample = finite(samples[frame])
                    for index in filters.indices { sample = filters[index].process(sample) }
                    samples[frame] = asSample(sample)
                }
                channels[channel] = samples
            }
        }
        if image {
            var left = channels[0]
            var right = channels[1]
            for frame in left.indices {
                let l = finite(left[frame])
                let r = finite(right[frame])
                let mid = (l + r) * 0.5
                let side = (l - r) * 0.5 * width
                left[frame] = asSample(mid + side)
                right[frame] = asSample(mid - side)
            }
            channels[0] = left
            channels[1] = right
        }

        if compress || settings.limiterEnabled {
            let rate = audio.sampleRate
            var compressor = Compressor(
                thresholdDB: bounded(settings.thresholdDB, to: -60...0, default: -18),
                ratio: ratio,
                makeupDB: makeup,
                attack: smoothing(milliseconds: bounded(settings.attackMS, to: 0.1...300, default: 25), rate: rate),
                release: smoothing(milliseconds: bounded(settings.releaseMS, to: 5...2_000, default: 150), rate: rate)
            )
            let ceiling = settings.limiterEnabled ? sampleCeiling(settings.ceilingDB) : nil
            let limiterRelease = smoothing(milliseconds: 80, rate: rate)
            var limiterGain = 1.0
            for frame in first.indices {
                var peak = 0.0
                for channel in channels.indices { peak = max(peak, abs(finite(channels[channel][frame]))) }
                var gain = compress ? compressor.gain(at: peak) : 1
                if let ceiling {
                    let compressedPeak = peak * gain
                    let permitted = compressedPeak > ceiling ? ceiling / compressedPeak : 1
                    limiterGain = min(permitted, limiterGain + (1 - limiterGain) * limiterRelease)
                    gain *= limiterGain
                }
                for channel in channels.indices {
                    let sample = finite(channels[channel][frame]) * gain
                    channels[channel][frame] = asSample(ceiling.map { min($0, max(-$0, sample)) } ?? sample)
                }
            }
        }
        return SongAudio(sampleRate: audio.sampleRate, channels: channels)
    }

    static func toneResponse(at frequency: Double, sampleRate: Double, tone: MasteringTone?) -> Double {
        guard sampleRate.isFinite, sampleRate > 0, frequency.isFinite else { return 0 }
        let angle = min(max(0, frequency), sampleRate / 2) * 2 * .pi / sampleRate
        return filters(for: tone, sampleRate: sampleRate).reduce(0) { sum, filter in
            sum + filter.responseDB(angle: angle)
        }
    }

    static func steadyOutputDB(_ input: Double, settings: MasteringSettings) -> Double {
        var output = input
        if settings.dynamicsEnabled {
            let ratio = bounded(settings.ratio, to: 1...20, default: 2)
            let threshold = bounded(settings.thresholdDB, to: -60...0, default: -18)
            output += compressionDB(over: input - threshold, slope: 1 / ratio - 1)
                + bounded(settings.makeupDB, to: -24...24, default: 0)
        }
        if settings.limiterEnabled { output = min(output, bounded(settings.ceilingDB, to: -24...0, default: -1)) }
        return output
    }

    private static func filters(for tone: MasteringTone?, sampleRate: Double) -> [BellFilter] {
        guard let tone, tone.enabled else { return [] }
        return zip(MasteringTone.frequencies, tone.gains).compactMap { frequency, proposedGain in
            let gain = bounded(proposedGain, to: -9...9, default: 0)
            guard gain != 0, frequency < sampleRate / 2 else { return nil }
            return BellFilter(frequency: frequency, gainDB: gain, sampleRate: sampleRate)
        }
    }

    private struct BellFilter {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double
        var first = 0.0
        var second = 0.0

        init(frequency: Double, gainDB: Double, sampleRate: Double) {
            let angle = 2 * .pi * frequency / sampleRate
            let alpha = sin(angle) / (2 * 0.65)
            let amplitude = pow(10, gainDB / 40)
            let scale = 1 / (1 + alpha / amplitude)
            b0 = (1 + alpha * amplitude) * scale
            b1 = -2 * cos(angle) * scale
            b2 = (1 - alpha * amplitude) * scale
            a1 = b1
            a2 = (1 - alpha / amplitude) * scale
        }

        mutating func process(_ sample: Double) -> Double {
            let output = b0 * sample + first
            first = b1 * sample - a1 * output + second
            second = b2 * sample - a2 * output
            return output
        }

        func responseDB(angle: Double) -> Double {
            let c1 = cos(angle)
            let s1 = sin(angle)
            let c2 = cos(2 * angle)
            let s2 = sin(2 * angle)
            let numerator = hypot(b0 + b1 * c1 + b2 * c2, b1 * s1 + b2 * s2)
            let denominator = hypot(1 + a1 * c1 + a2 * c2, a1 * s1 + a2 * s2)
            return 20 * log10(max(1e-12, numerator) / max(1e-12, denominator))
        }
    }

    private static func compressionDB(over: Double, slope: Double) -> Double {
        guard over > -3 else { return 0 }
        let kneeOffset = over + 3
        return over >= 3 ? slope * over : slope * kneeOffset * kneeOffset / 12
    }

    private struct Compressor {
        private let thresholdDB: Double
        private let kneeStart: Double
        private let slope: Double
        private let makeupDB: Double
        private let attack: Double
        private let release: Double
        private var reductionDB = 0.0

        init(thresholdDB: Double, ratio: Double, makeupDB: Double, attack: Double, release: Double) {
            self.thresholdDB = thresholdDB
            self.kneeStart = amplitude(thresholdDB - 3)
            self.slope = 1 / ratio - 1
            self.makeupDB = makeupDB
            self.attack = attack
            self.release = release
        }

        mutating func gain(at peak: Double) -> Double {
            var desired = 0.0
            if slope < 0, peak > kneeStart {
                desired = MasteringDSP.compressionDB(over: 20 * log10(peak) - thresholdDB, slope: slope)
            }
            let fraction = desired < reductionDB ? attack : release
            reductionDB += (desired - reductionDB) * fraction
            let level = reductionDB + makeupDB
            return abs(level) < 0.000_000_1 ? 1 : amplitude(level)
        }
    }

    private static func bounded(_ value: Double, to range: ClosedRange<Double>, default fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }

    private static func amplitude(_ decibels: Double) -> Double { pow(10, decibels / 20) }

    private static func sampleCeiling(_ decibels: Double) -> Double {
        let maximum = amplitude(bounded(decibels, to: -24...0, default: -1))
        let rounded = Float(maximum)
        return Double(rounded) > maximum ? Double(rounded.nextDown) : Double(rounded)
    }

    private static func smoothing(milliseconds: Double, rate: Double) -> Double {
        -expm1(-1_000 / (rate * milliseconds))
    }

    private static func finite(_ value: Float) -> Double { value.isFinite ? Double(value) : 0 }

    private static func asSample(_ value: Double) -> Float {
        let limit = Double(Float.greatestFiniteMagnitude)
        return Float(min(limit, max(-limit, value)))
    }
}
