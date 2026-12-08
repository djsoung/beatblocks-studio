import Accelerate
import Foundation

struct MasteringMeter: Sendable {
    let peakDB: [Double]
    let rmsDB: [Double]
}

struct MasteringStereoPoint: Sendable {
    let side: Float
    let mid: Float
}

struct MasteringMonitorFrame: Sendable {
    let inputSpectrum: [Float]
    let outputSpectrum: [Float]
    let input: MasteringMeter
    let output: MasteringMeter
    let stereoPoints: [MasteringStereoPoint]
    let correlation: Double?
}

struct MasteringStereoCloudBlend: Sendable {
    let earlier: [MasteringStereoPoint]
    let later: [MasteringStereoPoint]
    let fraction: Double
}

struct MasteringMonitor: Sendable {
    fileprivate let frames: [MasteringMonitorFrame]
    fileprivate let duration: Double

    func frame(at seconds: Double) -> MasteringMonitorFrame? {
        guard !frames.isEmpty, duration > 0, seconds.isFinite else { return nil }
        let fraction = min(1, max(0, seconds / duration))
        let index = min(frames.count - 1, Int(fraction * Double(frames.count)))
        return frames[index]
    }

    func displayFrame(at seconds: Double) -> MasteringMonitorFrame? {
        guard let (earlier, later, fraction) = displayInterval(at: seconds) else { return nil }
        guard fraction > 0 else { return earlier }
        let nearest = fraction < 0.5 ? earlier : later
        let correlation: Double?
        if let start = earlier.correlation, let end = later.correlation {
            correlation = min(1, max(-1, start + fraction * (end - start)))
        } else {
            correlation = nearest.correlation
        }
        return MasteringMonitorFrame(
            inputSpectrum: Self.blendLevels(earlier.inputSpectrum, later.inputSpectrum, fraction: fraction),
            outputSpectrum: Self.blendLevels(earlier.outputSpectrum, later.outputSpectrum, fraction: fraction),
            input: Self.blendMeter(earlier.input, later.input, fraction: fraction),
            output: Self.blendMeter(earlier.output, later.output, fraction: fraction),
            stereoPoints: nearest.stereoPoints,
            correlation: correlation
        )
    }

    func stereoCloudBlend(at seconds: Double) -> MasteringStereoCloudBlend? {
        guard let (earlier, later, fraction) = displayInterval(at: seconds) else { return nil }
        return MasteringStereoCloudBlend(earlier: earlier.stereoPoints, later: later.stereoPoints, fraction: fraction)
    }

    private func displayInterval(at seconds: Double)
        -> (earlier: MasteringMonitorFrame, later: MasteringMonitorFrame, fraction: Double)? {
        guard !frames.isEmpty, duration.isFinite, duration > 0, seconds.isFinite else { return nil }
        let fraction = min(duration, max(0, seconds)) / duration
        let last = frames.count - 1
        // Each measurement represents the center of its recording interval.
        let position = min(Double(last), max(0, fraction * Double(frames.count) - 0.5))
        let index = Int(position)
        return (frames[index], frames[min(index + 1, last)], position - Double(index))
    }

    private static func blendMeter(_ earlier: MasteringMeter, _ later: MasteringMeter, fraction: Double) -> MasteringMeter {
        MasteringMeter(peakDB: blendLevels(earlier.peakDB, later.peakDB, fraction: fraction),
                       rmsDB: blendLevels(earlier.rmsDB, later.rmsDB, fraction: fraction))
    }

    private static func blendLevels<Value: BinaryFloatingPoint>(_ earlier: [Value], _ later: [Value],
                                                               fraction: Double) -> [Value] {
        let amount = Value(fraction)
        return zip(earlier, later).map { start, end in start + amount * (end - start) }
    }
}

struct MasteringSuggestion: Sendable {
    let settings: MasteringSettings
    let peakDB: Double
    let rmsDB: Double
    let crestDB: Double
}

enum MasteringAnalyzer {
    private static let floorDB = -90.0
    private static let bandCount = 96
    private static let maximumFrames = 2_400
    private static let stereoPointCount = 160

    static func monitor(input: SongAudio, output: SongAudio) -> MasteringMonitor {
        let duration = max(validDuration(input), validDuration(output))
        guard duration > 0 else { return MasteringMonitor(frames: [], duration: 0) }
        let count = Int(min(Double(maximumFrames), ceil(duration * 16)))
        let interval = duration / Double(count)
        let inputSpectrum = Spectrum(sampleRate: input.sampleRate)
        let outputSpectrum = input.sampleRate == output.sampleRate ? inputSpectrum : Spectrum(sampleRate: output.sampleRate)
        var frames: [MasteringMonitorFrame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            if Task.isCancelled { return MasteringMonitor(frames: [], duration: duration) }
            let start = Double(index) * interval
            let end = Double(index + 1) * interval
            let center = (start + end) * 0.5
            let stereo = measureStereo(output, start: start, end: end)
            frames.append(MasteringMonitorFrame(
                inputSpectrum: inputSpectrum?.levels(input, at: center) ?? quietSpectrum,
                outputSpectrum: outputSpectrum?.levels(output, at: center) ?? quietSpectrum,
                input: meter(input, start: start, end: end),
                output: meter(output, start: start, end: end),
                stereoPoints: stereo.points,
                correlation: stereo.correlation
            ))
        }
        return MasteringMonitor(frames: frames, duration: duration)
    }

    static func suggest(_ audio: SongAudio, current: MasteringSettings) -> MasteringSuggestion? {
        guard validDuration(audio) > 0, let frameCount = audio.channels.first?.count else { return nil }
        let channels = audio.channels.filter { $0.count == frameCount }
        guard !channels.isEmpty else { return nil }
        let blockLength = max(1, Int(min(Double(frameCount), (audio.sampleRate * 0.05).rounded())))
        var full = SignalStatistics()
        var blocks: [SignalStatistics] = []
        for start in stride(from: 0, to: frameCount, by: blockLength) {
            if Task.isCancelled { return nil }
            let range = start..<min(frameCount, start + blockLength)
            var block = SignalStatistics()
            for channel in channels {
                block.add(statistics(channel, in: range))
            }
            full.add(block)
            blocks.append(block)
        }
        guard full.peak > 0.000_316_23, full.rms > 0.000_031_62 else { return nil }
        let peakDB = decibels(full.peak)
        let rmsDB = decibels(full.rms)
        let activeGate = max(0.000_316_23, full.peak * 0.002)
        let active = blocks.filter { $0.peak >= activeGate }
        guard !active.isEmpty else { return nil }

        var activeSignal = SignalStatistics()
        for block in active { activeSignal.add(block) }
        let activeRMS = decibels(activeSignal.rms)
        let blockPeaks = active.map { decibels($0.peak) }.sorted()
        let medianPeak = percentile(0.50, of: blockPeaks)
        let highPeak = percentile(0.95, of: blockPeaks)
        let typicalPeak = percentile(0.80, of: blockPeaks)
        let spread = highPeak - medianPeak
        let useCompression = active.count >= 4 && spread >= 3 && (highPeak - activeRMS >= 8 || spread >= 7)

        var settings = current
        settings.thresholdDB = min(-6, max(-36, typicalPeak - 2.5))
        settings.ratio = useCompression ? min(2.4, 1.4 + spread / 24) : 1
        settings.attackMS = 20
        settings.releaseMS = 140
        settings.ceilingDB = min(-1, max(-24, current.ceilingDB.isFinite ? current.ceilingDB : -1))
        let expectedReduction = useCompression
            ? min(3, max(0, typicalPeak - settings.thresholdDB) * (1 - 1 / settings.ratio))
            : 0
        let gainBudget = settings.ceilingDB - peakDB + expectedReduction
        let desiredLift = max(0, -16 - activeRMS + expectedReduction)
        let gain = min(3, max(-6, min(desiredLift, gainBudget)))
        settings.makeupDB = abs(gain) >= 0.1 ? gain : 0
        settings.dynamicsEnabled = useCompression || settings.makeupDB != 0
        settings.limiterEnabled = true
        return MasteringSuggestion(settings: settings, peakDB: peakDB, rmsDB: rmsDB, crestDB: peakDB - rmsDB)
    }

    private static var quietSpectrum: [Float] { [Float](repeating: Float(floorDB), count: bandCount) }

    private static func validDuration(_ audio: SongAudio) -> Double {
        let rate = audio.sampleRate
        guard rate.isFinite, rate >= 1 else { return 0 }
        return Double(audio.channels.first?.count ?? 0) / rate
    }

    private static func decibels(_ amplitude: Double) -> Double {
        let minimum = 0.000_031_622_776_6
        return max(floorDB, 20 * log10(max(amplitude, minimum)))
    }

    private static func percentile(_ fraction: Double, of sorted: [Double]) -> Double {
        let index = fraction * Double(sorted.count - 1)
        let lower = Int(index)
        return sorted[lower] + (sorted[min(lower + 1, sorted.count - 1)] - sorted[lower]) * (index - Double(lower))
    }

    private static func meter(_ audio: SongAudio, start: Double, end: Double) -> MasteringMeter {
        let duration = validDuration(audio)
        guard start < duration else {
            return MasteringMeter(peakDB: [floorDB, floorDB], rmsDB: [floorDB, floorDB])
        }
        let rate = audio.sampleRate
        let levels = audio.channels.prefix(2).map { channel in
            let lower = min(channel.count, Int((start * rate).rounded(.down)))
            let upper = min(channel.count, Int((min(duration, end) * rate).rounded(.up)))
            return statistics(channel, in: lower..<max(lower, upper))
        }
        let stereo = levels.count == 1 ? levels + levels : levels
        return MasteringMeter(peakDB: stereo.map { decibels($0.peak) }, rmsDB: stereo.map { decibels($0.rms) })
    }

    private static func measureStereo(_ audio: SongAudio, start: Double, end: Double)
        -> (points: [MasteringStereoPoint], correlation: Double?) {
        let duration = validDuration(audio)
        guard start < duration, let left = audio.channels.first else { return ([], nil) }
        let right = audio.channels.count > 1 ? audio.channels[1] : left
        let sampleCount = min(left.count, right.count)
        let low = min(sampleCount, Int((start * audio.sampleRate).rounded(.down)))
        let high = min(sampleCount, Int((min(end, duration) * audio.sampleRate).rounded(.up)))
        guard high > low else { return ([], nil) }

        let count = high - low
        let displayCount = min(count, stereoPointCount)
        var points: [MasteringStereoPoint] = []
        points.reserveCapacity(displayCount)
        for bucket in 0..<displayCount {
            let first = low + bucket * count / displayCount
            let last = low + (bucket + 1) * count / displayCount
            let index = first + (bucket * 53) % (last - first)
            let l = Double(left[index])
            let r = Double(right[index])
            if l.isFinite, r.isFinite {
                points.append(MasteringStereoPoint(side: Float((l - r) * 0.5), mid: Float((l + r) * 0.5)))
            }
        }

        // Center the samples before computing the correlation so DC bias cannot mimic coherent stereo.
        var valid = 0.0
        var leftMean = 0.0
        var rightMean = 0.0
        var leftPower = 0.0
        var rightPower = 0.0
        var crossPower = 0.0
        for index in low..<high {
            let l = Double(left[index])
            let r = Double(right[index])
            guard l.isFinite, r.isFinite else { continue }
            valid += 1
            let leftDelta = l - leftMean
            let rightDelta = r - rightMean
            leftMean += leftDelta / valid
            rightMean += rightDelta / valid
            leftPower += leftDelta * (l - leftMean)
            rightPower += rightDelta * (r - rightMean)
            crossPower += leftDelta * (r - rightMean)
        }

        let floor = 1e-9
        guard valid > 0 else { return ([], nil) }
        let leftVariance = leftPower / valid
        let rightVariance = rightPower / valid
        guard max(leftVariance + leftMean * leftMean, rightVariance + rightMean * rightMean) >= floor else {
            return ([], nil)
        }
        guard min(leftVariance, rightVariance) >= floor else { return (points, nil) }
        let correlation = crossPower / sqrt(leftPower * rightPower)
        return (points, min(1, max(-1, correlation)))
    }

    private struct SignalStatistics {
        var peak = 0.0
        var squareSum = 0.0
        var count = 0
        var rms: Double { count > 0 ? sqrt(squareSum / Double(count)) : 0 }

        mutating func add(_ other: SignalStatistics) {
            peak = max(peak, other.peak)
            squareSum += other.squareSum
            count += other.count
        }
    }

    private static func statistics(_ samples: [Float], in range: Range<Int>) -> SignalStatistics {
        guard !range.isEmpty else { return SignalStatistics() }
        var peak: Float = 0
        var squareSum: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            let first = buffer.baseAddress! + range.lowerBound
            vDSP_maxmgv(first, 1, &peak, vDSP_Length(range.count))
            vDSP_svesq(first, 1, &squareSum, vDSP_Length(range.count))
        }
        if peak.isFinite, squareSum.isFinite {
            return SignalStatistics(peak: Double(peak), squareSum: Double(squareSum), count: range.count)
        }
        var clean = SignalStatistics(count: range.count)
        for sample in samples[range] where sample.isFinite {
            let amplitude = Double(sample)
            clean.peak = max(clean.peak, abs(amplitude))
            clean.squareSum += amplitude * amplitude
        }
        return clean
    }

    private final class Spectrum {
        private struct Band {
            let bin: Double
            let first: Int
            let last: Int
        }

        private let exponent: vDSP_Length
        private let size: Int
        private let setup: FFTSetup
        private let window: [Float]
        private let powerScale: Float
        private let bands: [Band?]
        private var real: [Float]
        private var imaginary: [Float]
        private var power: [Float]

        init?(sampleRate: Double) {
            guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= 768_000 else { return nil }
            let exponent = vDSP_Length(min(14, max(10, (log2(sampleRate * 0.085)).rounded())))
            guard let setup = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2)) else { return nil }
            let size = 1 << Int(exponent)
            self.setup = setup
            self.exponent = exponent
            self.size = size

            var taper = [Float](repeating: 0, count: size)
            vDSP_hann_window(&taper, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
            window = taper
            let gain = 2 / taper.reduce(0, +)
            powerScale = gain * gain
            real = [Float](repeating: 0, count: size)
            imaginary = real
            power = [Float](repeating: 0, count: size / 2 + 1)

            let step = pow(1_000.0, 1 / Double(bandCount - 1))
            let halfStep = sqrt(step)
            let binSpacing = sampleRate / Double(size)
            bands = (0..<bandCount).map { index in
                let center = 20 * pow(1_000, Double(index) / Double(bandCount - 1))
                guard center <= sampleRate / 2 else { return nil }
                let bin = center / binSpacing
                return Band(bin: bin, first: max(1, Int(ceil(bin / halfStep))),
                            last: min(size / 2, Int(floor(bin * halfStep))))
            }
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        func levels(_ audio: SongAudio, at seconds: Double) -> [Float] {
            let duration = validDuration(audio)
            guard seconds < duration else { return quietSpectrum }
            let middle = Int((seconds * audio.sampleRate).rounded(.down))
            let start = middle - size / 2
            let channels = audio.channels.prefix(2)
            vDSP_vclr(&power, 1, vDSP_Length(power.count))

            for channel in channels {
                vDSP_vclr(&real, 1, vDSP_Length(size))
                vDSP_vclr(&imaginary, 1, vDSP_Length(size))
                let first = max(0, start)
                let last = min(channel.count, start + size)
                if first < last {
                    for index in first..<last {
                        let offset = index - start
                        let sample = channel[index]
                        real[offset] = sample.isFinite ? sample * window[offset] : 0
                    }
                }
                real.withUnsafeMutableBufferPointer { realBuffer in
                    imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                        var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                        vDSP_fft_zip(setup, &split, 1, exponent, FFTDirection(FFT_FORWARD))
                    }
                }
                for bin in power.indices {
                    let re = real[bin]
                    let im = imaginary[bin]
                    power[bin] += re * re + im * im
                }
            }
            let scale = powerScale / Float(channels.count)
            return bands.map { band in
                guard let band else { return Float(floorDB) }
                let level: Float
                if band.first <= band.last {
                    level = power[band.first...band.last].max() ?? 0
                } else {
                    let lower = Int(band.bin)
                    let fraction = Float(band.bin - Double(lower))
                    let upper = min(lower + 1, power.count - 1)
                    level = power[lower] + fraction * (power[upper] - power[lower])
                }
                let normalized = min(Float.greatestFiniteMagnitude, max(1e-9, level * scale))
                return max(Float(floorDB), 10 * log10(normalized))
            }
        }
    }
}
