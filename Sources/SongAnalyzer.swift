import Accelerate
import Foundation

struct SongAnalysis: Sendable {
    let bpm: Double?
    let firstBeat: Double
    let sections: [SectionSuggestion]
    let waveform: [Float]
    let beatGridDiagnostics: BeatGridDiagnostics?
}

struct SectionSuggestion: Sendable {
    let title: String
    let start: Double
    let end: Double
}

struct BeatGridOverride: Sendable {
    let bpm: Double
    let firstBeat: Double
}

enum BeatGridStatus: String, Sendable {
    case aligned, shifted, drifting, uncertain
}

struct BeatGridReading: Codable, Sendable {
    let start: Double
    let end: Double
    let observedBeat: Double?
    let observedBPM: Double?
    let confidence: Double
}

struct BeatGridWindow: Sendable {
    let start: Double
    let end: Double
    let offset: Double?
    let confidence: Double
}

struct BeatGridCheck: Sendable {
    let status: BeatGridStatus
    let averageOffset: Double?
    let drift: Double?
    let firstIssueAt: Double?
    let windows: [BeatGridWindow]
    let reliableWindowCount: Int
}

struct BeatGridDiagnostics: Codable, Sendable {
    let detectedBPM: Double
    let readings: [BeatGridReading]

    func check(bpm: Double, firstBeat: Double) -> BeatGridCheck {
        guard bpm.isFinite, (20...400).contains(bpm), firstBeat.isFinite, firstBeat >= 0 else {
            return BeatGridCheck(status: .uncertain, averageOffset: nil, drift: nil,
                                 firstIssueAt: nil, windows: [], reliableWindowCount: 0)
        }

        let beat = 60 / bpm
        var previous: Double?
        let windows = readings.map { reading -> BeatGridWindow in
            var offset: Double?
            if reading.confidence >= 0.55, let hit = reading.observedBeat, hit.isFinite, hit >= firstBeat {
                let position = hit - firstBeat
                var difference = position - (position / beat).rounded() * beat
                if let previous { difference += ((previous - difference) / beat).rounded() * beat }
                offset = difference
            }
            previous = offset
            return BeatGridWindow(start: reading.start, end: reading.end, offset: offset,
                                  confidence: reading.confidence)
        }

        let supported = windows.compactMap(\.offset)
        guard supported.count >= 2, supported.count * 2 >= windows.count else {
            return BeatGridCheck(status: .uncertain, averageOffset: nil, drift: nil,
                                 firstIssueAt: nil, windows: windows, reliableWindowCount: supported.count)
        }

        // A pair of nearby readings establishes a sustained phase, excluding single-window spikes.
        let spreadLimit = min(0.110, beat * 0.27)
        let threshold = min(0.065, beat * 0.25)
        let settled = windows.indices.dropLast().compactMap { index -> (Int, Double)? in
            guard let left = windows[index].offset, let right = windows[index + 1].offset,
                  abs(left - right) <= spreadLimit else { return nil }
            return (index, (left + right) / 2)
        }
        let tempoThreshold = max(0.9, bpm * 0.009)
        var tempoIssue: Double?
        var tempoDrift = 0.0
        for index in windows.indices.dropLast() {
            guard windows[index].offset != nil, windows[index + 1].offset != nil,
                  let left = readings[index].observedBPM, let right = readings[index + 1].observedBPM else { continue }
            let early = left - bpm
            let late = right - bpm
            if abs(early) >= tempoThreshold, abs(late) >= tempoThreshold, early.sign == late.sign {
                tempoIssue = tempoIssue ?? windows[index].start
                let duration = windows[index + 1].end - windows[index].start
                tempoDrift = max(tempoDrift, duration * min(abs(early), abs(late)) / bpm)
            }
        }

        var phaseIssue: Double?
        var phaseDrift = 0.0
        if let baseline = settled.first {
            for (index, offset) in settled where index >= baseline.0 + 2 {
                let change = abs(offset - baseline.1)
                phaseDrift = max(phaseDrift, change)
                if change >= max(0.070, threshold * 1.25) {
                    phaseIssue = phaseIssue ?? windows[index].start
                }
            }
        }

        let typical = Self.median(supported)
        if let first = [phaseIssue, tempoIssue].compactMap({ $0 }).min() {
            return BeatGridCheck(status: .drifting, averageOffset: typical,
                                 drift: max(phaseDrift, tempoDrift), firstIssueAt: first,
                                 windows: windows, reliableWindowCount: supported.count)
        }

        let shifted = settled.first { _, offset in
            abs(offset) >= threshold && abs(typical) >= threshold && offset.sign == typical.sign
        }
        if let shifted {
            return BeatGridCheck(status: .shifted, averageOffset: typical, drift: phaseDrift,
                                 firstIssueAt: windows[shifted.0].start, windows: windows,
                                 reliableWindowCount: supported.count)
        }

        let stable = !settled.isEmpty && supported.filter { abs($0) < threshold }.count * 2 > supported.count
        return BeatGridCheck(status: stable ? .aligned : .uncertain,
                             averageOffset: stable ? typical : nil, drift: stable ? phaseDrift : nil,
                             firstIssueAt: nil, windows: windows, reliableWindowCount: supported.count)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
}

enum SongAnalyzer {
    private struct Frame {
        let onset: Float
        let bassOnset: Float
        let rms: Float
        let texture: [Float]
    }

    private struct Pulse {
        let bpm: Double
        let period: Double
        let firstBeat: Double
    }

    private struct Boundary {
        let time: Double
        let strength: Float
    }

    private struct WindowFit {
        let center: Double
        let period: Double
        let strength: Float
        let coverage: Float
        let score: Float
    }

    private static let fftSize = 1024
    private static let hop = 256
    private static let waveformBins = 720

    static func analyze(_ audio: SongAudio, cueTimes: [Double] = [],
                        beatGridOverride: BeatGridOverride? = nil,
                        quantizeSectionLengths: Bool = true) -> SongAnalysis {
        guard audio.sampleRate.isFinite, audio.sampleRate > 0,
              let count = audio.channels.first?.count, count > 0 else {
            return SongAnalysis(bpm: nil, firstBeat: 0, sections: [], waveform: [], beatGridDiagnostics: nil)
        }

        let channels = audio.channels.filter { $0.count == count }
        let divisor = Float(channels.count)
        let reduction = max(1, Int(audio.sampleRate / 12_000))
        let rate = audio.sampleRate / Double(reduction)
        let binCount = min(waveformBins, count)
        var waveform = [Float](repeating: 0, count: binCount)
        var mono = [Float]()
        mono.reserveCapacity(count / reduction + 1)

        for start in stride(from: 0, to: count, by: reduction) {
            let end = min(start + reduction, count)
            var sum: Float = 0
            var peak: Float = 0
            for channel in channels {
                for i in start..<end {
                    let sample = channel[i].isFinite ? channel[i] : 0
                    sum += sample
                    peak = max(peak, abs(sample))
                }
            }
            mono.append(sum / (divisor * Float(end - start)))
            let column = start * binCount / count
            waveform[column] = max(waveform[column], min(1, peak))
        }

        let secondsPerFrame = Double(hop) / rate
        let frames = extractFrames(mono, rate: rate)
        let acousticPulse = estimatePulse(frames, frameLength: secondsPerFrame, cueTimes: cueTimes)
        let correctedPulse: Pulse? = beatGridOverride.flatMap { grid in
            guard (20...400).contains(grid.bpm), grid.firstBeat.isFinite,
                  grid.firstBeat >= 0, grid.firstBeat < audio.duration else { return nil }
            return Pulse(bpm: grid.bpm, period: 60 / grid.bpm, firstBeat: grid.firstBeat)
        }
        let pulse = correctedPulse ?? acousticPulse
        let structuralSections = suggestSections(
            frames, frameLength: secondsPerFrame, duration: audio.duration,
            pulse: pulse, cueTimes: cueTimes, useCorrectedGrid: correctedPulse != nil
        )
        let sections = quantizeSectionLengths
            ? phraseAlignedSections(structuralSections, duration: audio.duration,
                                    bpm: pulse?.bpm, firstBeat: pulse?.firstBeat ?? 0)
            : structuralSections
        // Keep measured evidence independent of the grid the user is checking.
        let timing = acousticPulse.map {
            diagnoseGrid(frames, frameLength: secondsPerFrame, duration: audio.duration, pulse: $0)
        }
        return SongAnalysis(
            bpm: pulse?.bpm, firstBeat: pulse?.firstBeat ?? 0,
            sections: sections, waveform: waveform, beatGridDiagnostics: timing
        )
    }

    private static func extractFrames(_ mono: [Float], rate: Double) -> [Frame] {
        let half = fftSize / 2
        let logSize = vDSP_Length(10)
        guard let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        let edgeFrequencies: [Double] = [90, 200, 400, 800, 1_600, 3_200]
        let bandCount = edgeFrequencies.count + 1
        var bands = [Int](repeating: 0, count: half)
        var pitchClasses = [Int](repeating: -1, count: half)
        for bin in 1..<half {
            let frequency = Double(bin) * rate / Double(fftSize)
            bands[bin] = edgeFrequencies.firstIndex { frequency < $0 } ?? edgeFrequencies.count
            if (100...2_400).contains(frequency) {
                let midi = Int((69 + 12 * log2(frequency / 440)).rounded())
                pitchClasses[bin] = (midi % 12 + 12) % 12
            }
        }

        var real = [Float](repeating: 0, count: half)
        var imag = real
        var power = real
        var lastLogMagnitude = real
        var frames = [Frame]()
        frames.reserveCapacity(mono.count / hop + 1)

        for center in stride(from: 0, to: mono.count, by: hop) {
            var meanSquare: Float = 0
            for bin in 0..<half {
                let i = center - half + 2 * bin
                let even: Float = mono.indices.contains(i) ? mono[i] : 0
                let odd: Float = mono.indices.contains(i + 1) ? mono[i + 1] : 0
                real[bin] = even * window[2 * bin]
                imag[bin] = odd * window[2 * bin + 1]
                meanSquare += even * even + odd * odd
            }
            real.withUnsafeMutableBufferPointer { realBuffer in
                imag.withUnsafeMutableBufferPointer { imagBuffer in
                    var split = DSPSplitComplex(
                        realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!
                    )
                    vDSP_fft_zrip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }

            var bandEnergies = [Float](repeating: 0, count: bandCount)
            var chroma = [Float](repeating: 0, count: 12)
            var onset: Float = 0
            var bassOnset: Float = 0
            for bin in 1..<half {
                let magnitude = sqrt(max(0, power[bin]))
                let logMagnitude = log1p(magnitude)
                let increase = max(0, logMagnitude - lastLogMagnitude[bin])
                let band = bands[bin]
                onset += increase
                if band < 2 { bassOnset += increase }
                lastLogMagnitude[bin] = logMagnitude
                bandEnergies[band] += power[bin]
                let pitch = pitchClasses[bin]
                if pitch >= 0 { chroma[pitch] += magnitude }
            }

            let total = max(0.000001, bandEnergies.reduce(0, +))
            let tonal = max(0.000001, chroma.reduce(0, +))
            let rms = sqrt(meanSquare / Float(fftSize))
            let texture = [log1p(10 * rms)] + bandEnergies.map { sqrt($0 / total) }
                + chroma.map { $0 / tonal }
            frames.append(Frame(onset: onset, bassOnset: bassOnset, rms: rms, texture: texture))
        }
        return frames
    }

    private static func estimatePulse(
        _ frames: [Frame], frameLength: Double, cueTimes: [Double]
    ) -> Pulse? {
        guard Double(frames.count) * frameLength >= 4,
              let maximum = frames.map(\.rms).max(), maximum > 0.0003 else { return nil }

        let envelope = onsetEnvelope(frames)
        let mean = envelope.reduce(0, +) / Float(frames.count)
        let centered = envelope.map { $0 - mean }
        let shortest = max(2, Int(60 / (200 * frameLength)))
        let longest = Int(60 / (55 * frameLength))
        let maximumLag = min(longest * 4 + 4, frames.count / 2)
        guard maximumLag > longest else { return nil }

        var correlations = [Float](repeating: 0, count: maximumLag + 1)
        for lag in 1...maximumLag {
            var sum: Float = 0
            var firstEnergy: Float = 0
            var secondEnergy: Float = 0
            for i in lag..<centered.count {
                let first = centered[i - lag]
                let second = centered[i]
                sum += first * second
                firstEnergy += first * first
                secondEnergy += second * second
            }
            correlations[lag] = sum / max(0.0001, sqrt(firstEnergy * secondEnergy))
        }

        func correlation(_ lag: Int, tolerance: Int = 0) -> Float {
            let lower = max(1, lag - tolerance)
            let upper = min(maximumLag, lag + tolerance)
            guard lower <= upper else { return 0 }
            return correlations[lower...upper].max() ?? 0
        }

        func score(_ lag: Int) -> Float {
            let bpm = 60 / (Double(lag) * frameLength)
            let preference = max(0, 1 - Float(abs(log2(bpm / 114))))
            return 0.65 * correlation(lag) + 0.25 * correlation(2 * lag, tolerance: 1)
                + 0.12 * correlation(4 * lag, tolerance: 2)
                - 0.08 * max(0, correlation(lag / 2)) + 0.09 * preference
        }

        let candidates = (shortest...longest).filter {
            correlations[$0] >= correlations[$0 - 1] && correlations[$0] >= correlations[$0 + 1]
        }
        guard let lag = candidates.max(by: { score($0) < score($1) }),
              correlation(lag) > 0.12, score(lag) > 0.19 else { return nil }

        let before = correlations[lag - 1]
        let current = correlations[lag]
        let after = correlations[lag + 1]
        let curvature = before - 2 * current + after
        let correction: Float = curvature < -0.0001 ? (before - after) / (2 * curvature) : 0
        let initialPeriod = (Double(lag) + Double(correction)) * frameLength

        // Interpolate the onset envelope so the grid can drift by less than one frame per beat.
        func onset(at time: Double) -> Float {
            sample(envelope, at: time, frameLength: frameLength)
        }

        let duration = Double(frames.count - 1) * frameLength
        let phaseCount = max(8, Int(initialPeriod / (frameLength / 2)))
        var period = initialPeriod
        var bestPhase = 0.0
        var bestScore: Float = -.infinity
        for adjustment in -16...16 {
            let trialPeriod = initialPeriod * (1 + Double(adjustment) * 0.00025)
            for candidate in 0..<phaseCount {
                let phase = Double(candidate) * trialPeriod / Double(phaseCount)
                var total: Float = 0
                var count: Float = 0
                for time in stride(from: phase, through: duration - trialPeriod / 2, by: trialPeriod) {
                    total += onset(at: time) - 0.25 * onset(at: time + trialPeriod / 2)
                    count += 1
                }
                let score = total / max(1, count) - Float(abs(adjustment)) * 0.001
                if score > bestScore {
                    bestPhase = phase
                    bestScore = score
                    period = trialPeriod
                }
            }
        }

        // Choose a four-beat phase that carries stronger attacks and changes in texture.
        let measure = 4 * period
        var firstBeat = bestPhase
        bestScore = -.infinity
        for beat in 0..<4 {
            let phase = bestPhase + Double(beat) * period
            var score: Float = 0
            var count: Float = 0
            for time in stride(from: phase, to: duration - period, by: measure) where time >= period {
                let i = Int((time / frameLength).rounded())
                let before = max(0, i - Int((period * 0.2 / frameLength).rounded()))
                let after = min(frames.count - 1, i + Int((period * 0.2 / frameLength).rounded()))
                score += onset(at: time) + 3 * distance(frames[before].texture, frames[after].texture)
                count += 1
            }
            if count > 0 && score / count > bestScore {
                bestScore = score / count
                firstBeat = phase
            }
        }
        // Multiple mutually consistent markers give a better bar phase than attack accents alone.
        let cuePhases = cueTimes.filter { $0.isFinite && $0 > 0 && $0 < duration }
            .map { $0.truncatingRemainder(dividingBy: measure) }
        let cueTolerance = min(0.12, period * 0.22)
        var consensus = [Double]()
        for phase in cuePhases {
            let cluster = cuePhases.map { cue -> Double in
                let offset = cue - phase
                return phase + offset - (offset / measure).rounded() * measure
            }.filter { abs($0 - phase) <= cueTolerance }
            if cluster.count > consensus.count { consensus = cluster }
        }
        if consensus.count >= 3 {
            let middle = consensus.sorted()[consensus.count / 2]
            firstBeat = (middle + measure).truncatingRemainder(dividingBy: measure)
        } else {
            let attackCorrection = min(0.030, frameLength * 1.25)
            firstBeat = (firstBeat + attackCorrection).truncatingRemainder(dividingBy: measure)
        }
        return Pulse(bpm: 60 / period, period: period, firstBeat: firstBeat)
    }

    private static func diagnoseGrid(
        _ frames: [Frame], frameLength: Double, duration: Double, pulse: Pulse
    ) -> BeatGridDiagnostics {
        let envelope = onsetEnvelope(frames)
        let peak = frames.map(\.rms).max() ?? 0
        let regularWindow = max(9, min(14, pulse.period * 22))
        let count = max(1, min(180, Int((duration / regularWindow).rounded())))
        let width = duration / Double(count)
        let readings = (0..<count).map { index -> BeatGridReading in
            let start = width * Double(index)
            let end = width * Double(index + 1)
            let lower = min(frames.count, Int(start / frameLength))
            let upper = min(frames.count, Int(end / frameLength))
            guard upper > lower, end - start >= pulse.period * 8,
                  frames[lower..<upper].map(\.rms).max() ?? 0 > max(0.000_05, peak * 0.022) else {
                return BeatGridReading(start: start, end: end, observedBeat: nil, observedBPM: nil, confidence: 0)
            }

            let baseline = envelope[lower..<upper].reduce(0, +) / Float(upper - lower)
            let midpoint = (start + end) / 2
            let centerBeat = pulse.firstBeat + ((midpoint - pulse.firstBeat) / pulse.period).rounded() * pulse.period
            let halfSpan = min(14, Int((end - start) / pulse.period / 2))
            let phases = max(26, Int(pulse.period / (frameLength * 0.5)))
            var candidates = [WindowFit]()
            candidates.reserveCapacity(phases * 29)

            // Compare nearby tempos and phases using many recurrent onsets, not individual hits.
            for step in -14...14 {
                let period = pulse.period * (1 + Double(step) * 0.0075)
                for phase in 0..<phases {
                    let offset = (Double(phase) / Double(phases) - 0.5) * pulse.period
                    let center = centerBeat + offset
                    var total: Float = 0
                    var middle: Float = 0
                    var hits: Float = 0
                    var beats: Float = 0
                    for number in -halfSpan...halfSpan {
                        let time = center + Double(number) * period
                        guard time >= start + frameLength, time + period / 2 < end else { continue }
                        let strength = sample(envelope, at: time, frameLength: frameLength)
                        total += strength
                        middle += sample(envelope, at: time + period / 2, frameLength: frameLength)
                        if strength > max(0.12, baseline * 1.22) { hits += 1 }
                        beats += 1
                    }
                    guard beats >= 7 else { continue }
                    let strength = total / beats
                    let coverage = hits / beats
                    let penalty = Float(abs(step)) * 0.008 + Float(abs(offset) / pulse.period) * 0.20
                    let score = strength - 0.24 * (middle / beats) + 0.18 * coverage - penalty
                    candidates.append(WindowFit(center: center, period: period, strength: strength,
                                                coverage: coverage, score: score))
                }
            }

            guard let best = candidates.max(by: { $0.score < $1.score }) else {
                return BeatGridReading(start: start, end: end, observedBeat: nil, observedBPM: nil, confidence: 0)
            }
            let other = candidates.lazy.filter { candidate in
                let gap = abs(best.center - candidate.center)
                return min(gap, pulse.period - gap) >= pulse.period * 0.18
            }.map(\.score).max() ?? 0
            let margin = (best.score - other) / max(0.25, best.score)
            let contrast = (best.strength - baseline) / max(0.20, best.strength)
            let evidence = 0.45 * best.coverage + 0.34 * max(0, contrast) + 0.21 * min(1, max(0, 4 * margin))
            guard best.coverage >= 0.46, contrast >= 0.25, margin >= 0.075 else {
                return BeatGridReading(start: start, end: end, observedBeat: nil, observedBPM: nil,
                                       confidence: Double(min(0.54, evidence)))
            }

            // Keep the observation in original-song seconds so manual grid edits can reuse it.
            let attackCorrection = min(0.030, frameLength * 1.25)
            return BeatGridReading(start: start, end: end, observedBeat: best.center + attackCorrection,
                                   observedBPM: 60 / best.period, confidence: Double(max(0.55, evidence)))
        }
        return BeatGridDiagnostics(detectedBPM: pulse.bpm, readings: readings)
    }

    private static func onsetEnvelope(_ frames: [Frame]) -> [Float] {
        let count = Float(max(1, frames.count))
        let fullScale = max(0.001, frames.map(\.onset).reduce(0, +) / count)
        let bassScale = max(0.001, frames.map(\.bassOnset).reduce(0, +) / count)
        return frames.map { frame in
            min(6, (frame.onset / fullScale + frame.bassOnset / bassScale) / 2)
        }
    }

    private static func sample(_ envelope: [Float], at time: Double, frameLength: Double) -> Float {
        guard time >= 0 else { return 0 }
        let position = time / frameLength
        let index = Int(position)
        guard index + 1 < envelope.count else { return 0 }
        let fraction = Float(position - Double(index))
        return envelope[index] * (1 - fraction) + envelope[index + 1] * fraction
    }

    static func phraseAlignedSections(_ sections: [SectionSuggestion], duration: Double,
                                      bpm: Double?, firstBeat: Double) -> [SectionSuggestion] {
        let sections = sections.map { section in
            section.title == "尾段"
                ? SectionSuggestion(title: "段落", start: section.start, end: section.end) : section
        }
        guard let bpm, bpm.isFinite, (20...400).contains(bpm), duration.isFinite, duration > 0,
              firstBeat.isFinite, firstBeat >= 0, firstBeat < duration else { return sections }

        let barDuration = 240 / bpm
        let precision = 0.000_001
        let phase = firstBeat.truncatingRemainder(dividingBy: barDuration)
        let gridStart = abs(barDuration - phase) < 0.000_000_001 ? 0 : phase
        let firstTitle = sections.first?.title ?? "段落"
        guard let wholeBars = Int(exactly: floor((duration - gridStart) / barDuration + 0.000_000_001)),
              wholeBars > 0 else {
            return [SectionSuggestion(title: firstTitle, start: 0, end: duration)]
        }

        var anchors: [(bar: Int, title: String)] = [(0, firstTitle)]
        for section in sections.dropFirst() where section.start.isFinite {
            let barPosition = ((section.start - gridStart) / barDuration).rounded()
            if let bar = Int(exactly: barPosition), bar > (anchors.last?.bar ?? 0), bar < wholeBars {
                anchors.append((bar, section.title))
            }
        }
        let lastAnchor = anchors.last?.bar ?? 0
        let hasRemainder = duration - (gridStart + Double(wholeBars) * barDuration) > precision
        let lastCompleteBar = hasRemainder && (wholeBars - lastAnchor).isMultiple(of: 2) == false
            ? wholeBars - 1 : wholeBars
        anchors.append((lastCompleteBar, ""))

        // Keep the structural boundaries, then use the fewest permitted phrases between them.
        let phraseLengths = [16, 8, 4, 2, 1] // Bars, each containing four beats.
        var result: [SectionSuggestion] = []
        for (anchor, next) in zip(anchors, anchors.dropFirst()) {
            var bar = anchor.bar
            while let length = phraseLengths.first(where: { $0 <= next.bar - bar }) {
                let start = result.last?.end ?? 0
                bar += length
                let end = min(duration, gridStart + Double(bar) * barDuration)
                result.append(SectionSuggestion(title: anchor.title, start: start, end: end))
            }
        }
        // Keep the audio from the last complete eight-count through the end as its own section.
        guard let last = result.last else {
            return [SectionSuggestion(title: firstTitle, start: 0, end: duration)]
        }
        if duration - last.end > precision {
            result.append(SectionSuggestion(title: "段落", start: last.end, end: duration))
        } else if last.end != duration {
            result[result.count - 1] = SectionSuggestion(title: last.title, start: last.start, end: duration)
        }
        return result
    }

    private static func suggestSections(
        _ frames: [Frame], frameLength: Double, duration: Double,
        pulse: Pulse?, cueTimes: [Double], useCorrectedGrid: Bool
    ) -> [SectionSuggestion] {
        guard duration.isFinite, duration > 0 else { return [] }
        guard duration >= 10, let featureCount = frames.first?.texture.count else {
            return [SectionSuggestion(title: "段落", start: 0, end: duration)]
        }

        let spacing = pulse.map { $0.period * 4 } ?? 2.0
        let head = pulse?.firstBeat ?? 0
        // A later correction can define the same bar phase for the music before its anchor.
        let gridStart = useCorrectedGrid ? head.truncatingRemainder(dividingBy: spacing) : head
        let times = [0.0] + stride(from: gridStart, to: duration, by: spacing).filter { $0 >= spacing * 0.6 }
            + [duration]
        guard times.count >= 4 else {
            return [SectionSuggestion(title: "段落", start: 0, end: duration)]
        }
        let textures = zip(times, times.dropFirst()).map { start, end in
            let lower = min(frames.count - 1, Int(start / frameLength))
            let upper = min(frames.count, max(lower + 1, Int(end / frameLength)))
            return average(frames[lower..<upper].map(\.texture), size: featureCount)
        }

        let globalMean = average(textures, size: featureCount)
        var spread = [Float](repeating: 0, count: featureCount)
        for texture in textures {
            for i in 0..<featureCount { spread[i] += pow(texture[i] - globalMean[i], 2) }
        }
        for i in 0..<featureCount {
            spread[i] = max(0.024, sqrt(spread[i] / Float(textures.count)))
        }
        let descriptors = textures.map { texture in
            (0..<featureCount).map { i in (texture[i] - globalMean[i]) / spread[i] }
        }

        var candidates = [Boundary]()
        for i in 1..<descriptors.count {
            let before = average(Array(descriptors[max(0, i - 2)..<i]), size: featureCount)
            let after = average(Array(descriptors[i..<min(descriptors.count, i + 2)]), size: featureCount)
            let localChange = distance(descriptors[i - 1], descriptors[i])
            let neighborhoodChange = distance(before, after)
            candidates.append(Boundary(time: times[i], strength: 0.67 * neighborhoodChange + 0.33 * localChange))
        }

        let cues = cueTimes.filter { $0.isFinite && $0 > 0 && $0 < duration }.sorted()
        let scores = candidates.map(\.strength).sorted()
        let threshold = max(0.44, scores[scores.count / 2] * 1.32)
        let minimumSpacing = max(5.0, spacing * 3.2)
        let candidateCueTimes = useCorrectedGrid ? Array(times.dropFirst().dropLast()) : times
        let cueTolerance = spacing * (useCorrectedGrid ? 0.25 : 0.12)
        var chosen = [Double]()
        for i in cues.indices {
            let cue = cues[i]
            let previous = i > 0 ? cues[i - 1] : 0
            let next = i + 1 < cues.count ? cues[i + 1] : duration
            let isSparse = cue - previous >= minimumSpacing
                && (next - cue >= minimumSpacing || i == cues.count - 1)
            if isSparse, chosen.count < 15,
               let gridTime = candidateCueTimes.min(by: { abs($0 - cue) < abs($1 - cue) }),
               abs(gridTime - cue) <= cueTolerance {
                // Cues can support a proposed boundary, but do not override a corrected beat grid.
                let time = useCorrectedGrid ? gridTime : cue
                if duration - time >= 2.5 { chosen.append(time) }
            }
        }
        for boundary in candidates.sorted(by: { $0.strength > $1.strength }) {
            guard boundary.strength >= threshold, chosen.count < 15 else { break }
            let cue = useCorrectedGrid ? nil : cues.min { abs($0 - boundary.time) < abs($1 - boundary.time) }
            let time = cue.flatMap { abs($0 - boundary.time) <= spacing * 0.25 ? $0 : nil }
                ?? boundary.time
            if time >= 3.5, duration - time >= 2.5,
               chosen.allSatisfy({ abs(time - $0) >= minimumSpacing }) {
                chosen.append(time)
            }
        }

        let repeats = repeatedPhrases(descriptors, times: times, boundaries: chosen, spacing: spacing)
        for range in repeats {
            chosen.removeAll { $0 > range.lowerBound + spacing * 0.24 && $0 < range.upperBound - spacing * 0.24 }
            for edge in [range.lowerBound, range.upperBound] where edge > 0 && edge < duration {
                if chosen.allSatisfy({ abs(edge - $0) > spacing * 0.24 }) { chosen.append(edge) }
            }
        }

        let sectionTimes = [0.0] + chosen.sorted() + [duration]
        let signatures = zip(sectionTimes, sectionTimes.dropFirst()).map { start, end in
            let lower = min(frames.count - 1, Int(start / frameLength))
            let upper = min(frames.count, max(lower + 1, Int(end / frameLength)))
            let mean = average(frames[lower..<upper].map(\.texture), size: featureCount)
            return (0..<featureCount).map { (mean[$0] - globalMean[$0]) / spread[$0] }
        }

        let count = signatures.count
        let repeating = Set(signatures.indices.filter { i in
            let midpoint = (sectionTimes[i] + sectionTimes[i + 1]) / 2
            return repeats.contains { $0.contains(midpoint) }
        })
        let firstChorus = repeating.min()
        let lastChorus = repeating.max()
        let sectionBars = sectionTimes.dropLast().map { time in
            times.indices.min { abs(times[$0] - time) < abs(times[$1] - time) } ?? 0
        }

        func matchesVerse(_ section: Int) -> Bool {
            guard count >= 3, section > 1, !repeating.contains(1),
                  distance(signatures[section], signatures[1]) < 0.5 else { return false }
            if section < (firstChorus ?? count) { return true }
            let reference = sectionBars[1]
            let candidate = sectionBars[section]
            guard candidate + 4 <= descriptors.count else { return false }
            let changes = (0..<4).map { distance(descriptors[reference + $0], descriptors[candidate + $0]) }
            return changes.reduce(0, +) / 4 < 0.5
        }

        return signatures.indices.map { i in
            let start = sectionTimes[i]
            let end = sectionTimes[i + 1]
            let title: String
            if count == 1 {
                title = "段落"
            } else if i == 0 && end <= 32 {
                title = "前奏"
            } else if repeating.contains(i) {
                title = "副歌"
            } else if i == count - 1 && (end - start <= 24 || signatures[i][0] < -0.7) {
                title = "段落"
            } else if count >= 3 && (i == 1 || matchesVerse(i)) {
                title = "主歌"
            } else if let firstChorus, let lastChorus,
                      i > firstChorus, i < lastChorus,
                      distance(signatures[i], signatures[firstChorus]) > 0.96,
                      end - start < 30 {
                title = "橋段"
            } else {
                title = "段落"
            }
            return SectionSuggestion(title: title, start: start, end: end)
        }
    }

    private static func repeatedPhrases(
        _ bars: [[Float]], times: [Double], boundaries: [Double], spacing: Double
    ) -> [ClosedRange<Double>] {
        let phrase = 4
        guard bars.count >= phrase * 3 else { return [] }
        let possible = phrase...(bars.count - phrase)
        let seeds = possible.filter { i in boundaries.contains { abs($0 - times[i]) < spacing * 0.24 } }

        func difference(_ a: Int, _ b: Int, offset: Int = 0) -> Float {
            var sum: Float = 0
            for measure in offset..<(offset + phrase) {
                sum += distance(bars[a + measure], bars[b + measure])
            }
            return sum / Float(phrase)
        }

        var bestScore: Float = -.infinity
        var reference: Int?
        var returning: [(bar: Int, delta: Float)] = []
        for seed in seeds {
            let contrast = difference(seed, seed - phrase)
            let matches: [(bar: Int, delta: Float)] = possible.compactMap { alternate in
                guard alternate >= seed + phrase * 2 else { return nil }
                let delta = difference(seed, alternate)
                guard delta < 0.56, contrast - delta > 0.28 else { return nil }
                return (alternate, delta)
            }
            guard let closest = matches.min(by: { $0.delta < $1.delta }) else { continue }
            let energy = bars[seed..<(seed + phrase)].map { $0[0] }.reduce(0, +) / Float(phrase)
            let score = -closest.delta + 0.27 * contrast + 0.13 * energy
                + 0.07 * Float(min(matches.count, 3))
            if score > bestScore {
                bestScore = score
                reference = seed
                returning = matches.sorted { $0.bar < $1.bar }
            }
        }
        guard let reference else { return [] }

        // Extend a repeated section by another phrase when its continuation matches too.
        let extended = returning.contains { match in
            match.bar + 2 * phrase <= bars.count
                && difference(reference, match.bar, offset: phrase) < max(0.52, match.delta + 0.22)
        }
        let length = phrase * (extended ? 2 : 1)
        var starts = [reference]
        for match in returning where match.bar >= starts.last! + length {
            if match.bar + length <= bars.count { starts.append(match.bar) }
        }
        return starts.map { times[$0]...times[$0 + length] }
    }

    private static func average(_ vectors: [[Float]], size: Int) -> [Float] {
        var result = [Float](repeating: 0, count: size)
        for vector in vectors {
            for i in 0..<size { result[i] += vector[i] }
        }
        let count = Float(max(1, vectors.count))
        return result.map { $0 / count }
    }

    private static func distance(_ a: [Float], _ b: [Float]) -> Float {
        var sum: Float = 0
        for i in a.indices {
            let difference = a[i] - b[i]
            sum += difference * difference
        }
        return sqrt(sum / Float(max(1, a.count)))
    }
}
