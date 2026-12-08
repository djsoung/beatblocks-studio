import Accelerate
import SwiftUI

struct AudioEnvelope: Sendable {
    struct Peak: Equatable, Sendable {
        var low: Float
        var high: Float

        mutating func include(_ other: Peak) {
            low = min(low, other.low)
            high = max(high, other.high)
        }
    }

    private static let leafSize = 64

    let renderID = UUID()
    private let pcm: [[Float]]
    private let pyramid: [[[Peak]]]

    var channelCount: Int { pcm.count }

    init(_ audio: SongAudio) {
        // The inner Swift arrays share the source buffers until one side is mutated.
        let samples = Array(audio.channels.prefix(2))
        pcm = samples
        pyramid = samples.map { channel in
            let leaves = channel.withUnsafeBufferPointer { buffer in
                stride(from: 0, to: buffer.count, by: Self.leafSize).map { start in
                    Self.measure(buffer, from: start, to: min(start + Self.leafSize, buffer.count))
                }
            }
            var levels = [leaves]
            while let previous = levels.last, previous.count > 1 {
                let next = stride(from: 0, to: previous.count, by: 2).map { index in
                    var peak = previous[index]
                    if index + 1 < previous.count { peak.include(previous[index + 1]) }
                    return peak
                }
                levels.append(next)
            }
            return levels
        }
    }

    func frameCount(for channel: Int) -> Int { pcm[channel].count }

    func frameWindow(for channel: Int, sourceStart: Double, sourceEnd: Double) -> Range<Double>? {
        guard pcm.indices.contains(channel), !pcm[channel].isEmpty,
              sourceStart.isFinite, sourceEnd.isFinite else { return nil }
        let count = Double(pcm[channel].count)
        let start = Self.exactBoundary(min(1, max(0, sourceStart)) * count)
        let end = Self.exactBoundary(min(1, max(0, sourceEnd)) * count)
        return start < end ? start..<end : nil
    }

    func sample(for channel: Int, at frame: Int) -> Float {
        let value = pcm[channel][frame]
        return value.isFinite ? value : 0
    }

    func interpolatedSample(for channel: Int, at position: Double) -> Double {
        let lastFrame = frameCount(for: channel) - 1
        let position = max(0, min(Double(lastFrame), position))
        let frame = Int(position)
        let a = Double(sample(for: channel, at: frame))
        let b = Double(sample(for: channel, at: min(lastFrame, frame + 1)))
        return a + (b - a) * (position - Double(frame))
    }

    func peaks(for channel: Int, span: ClosedRange<Double>, columns: Int) -> [Peak] {
        guard let frames = frameWindow(for: channel, sourceStart: span.lowerBound, sourceEnd: span.upperBound) else {
            return []
        }
        return peaks(for: channel, frames: frames, columns: columns)
    }

    func peaks(for channel: Int, frames: Range<Double>, columns: Int) -> [Peak] {
        guard columns > 0 else { return [] }
        let lower = frames.lowerBound
        let framesPerColumn = (frames.upperBound - lower) / Double(columns)
        let levels = pyramid[channel]
        return pcm[channel].withUnsafeBufferPointer { buffer in
            var first = Int(lower.rounded(.up))
            return (0..<columns).map { column in
                let boundary = Self.exactBoundary(lower + Double(column + 1) * framesPerColumn)
                let stop = min(buffer.count, Int(boundary.rounded(.up)))
                defer { first = stop }
                if first < stop {
                    return Self.measure(buffer, using: levels, from: first, to: stop)
                }
                let value = Float(interpolatedSample(for: channel, at: boundary - framesPerColumn / 2))
                return Peak(low: value, high: value)
            }
        }
    }

    // Normalized crop windows can arrive a few ulps to either side of an exact source frame.
    private static func exactBoundary(_ frame: Double) -> Double {
        let integral = frame.rounded()
        return abs(frame - integral) <= max(1e-9, frame.ulp * 8) ? integral : frame
    }

    private static func measure(_ buffer: UnsafeBufferPointer<Float>, from start: Int, to end: Int) -> Peak {
        let first = buffer.baseAddress! + start
        let count = vDSP_Length(end - start)
        var low: Float = 0
        var high: Float = 0
        vDSP_minv(first, 1, &low, count)
        vDSP_maxv(first, 1, &high, count)
        if low.isFinite, high.isFinite { return Peak(low: low, high: high) }
        var result = Peak(low: .infinity, high: -.infinity)
        for index in start..<end {
            let sample = buffer[index].isFinite ? buffer[index] : 0
            result.include(Peak(low: sample, high: sample))
        }
        return result
    }

    private static func measure(_ buffer: UnsafeBufferPointer<Float>, using levels: [[Peak]],
                                from start: Int, to end: Int) -> Peak {
        let alignedStart = (start + leafSize - 1) / leafSize * leafSize
        let alignedEnd = end / leafSize * leafSize
        guard alignedEnd > alignedStart else { return measure(buffer, from: start, to: end) }

        var result = Peak(low: .infinity, high: -.infinity)
        if start < alignedStart { result.include(measure(buffer, from: start, to: alignedStart)) }
        if alignedEnd < end { result.include(measure(buffer, from: alignedEnd, to: end)) }

        // Assemble the interior from complete power-of-two bins. Only the crop edges use raw scans.
        var leaf = alignedStart / leafSize
        let endLeaf = alignedEnd / leafSize
        while leaf < endLeaf {
            let fittingPower = Int.bitWidth - 1 - (endLeaf - leaf).leadingZeroBitCount
            let alignedPower = leaf.trailingZeroBitCount
            let level = min(levels.count - 1, fittingPower, alignedPower)
            result.include(levels[level][leaf >> level])
            leaf += 1 << level
        }
        return result
    }
}

struct StereoWaveform: View {
    var envelope: AudioEnvelope
    var sourceStart: Double
    var sourceEnd: Double
    var color: Color
    var gain = 1.0

    @AppStorage("beatblocks.showChannelLines") private var showChannelLines = true

    var body: some View {
        StereoWaveformCanvas(envelope: envelope, sourceStart: sourceStart, sourceEnd: sourceEnd,
                             color: color, gain: gain, showChannelLines: showChannelLines)
            .equatable()
    }
}

private struct StereoWaveformCanvas: View, Equatable {
    let envelope: AudioEnvelope
    let sourceStart: Double
    let sourceEnd: Double
    let color: Color
    let gain: Double
    let showChannelLines: Bool

    private let columnsLimit = 4_096
    private static let peakStrips: NSCache<NSString, PeakStrip> = {
        let cache = NSCache<NSString, PeakStrip>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 1_024
        return cache
    }()

    private final class PeakStrip {
        let peaks: [AudioEnvelope.Peak]
        init(_ peaks: [AudioEnvelope.Peak]) { self.peaks = peaks }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.envelope.renderID == rhs.envelope.renderID && lhs.sourceStart == rhs.sourceStart
            && lhs.sourceEnd == rhs.sourceEnd && lhs.color == rhs.color && lhs.gain == rhs.gain
            && lhs.showChannelLines == rhs.showChannelLines
    }

    var body: some View {
        Canvas { context, size in
            guard size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height >= 3, envelope.channelCount > 0 else { return }
            let lane = size.height / Double(envelope.channelCount)
            let bounds = CGRect(origin: .zero, size: size)
            var context = context
            context.clip(to: Path(bounds))
            var wave = Path()
            var guides = Path()
            var dots = Path()
            for channel in 0..<envelope.channelCount {
                let top = Double(channel) * lane
                let center = top + lane / 2
                if showChannelLines {
                    if channel > 0 {
                        guides.move(to: CGPoint(x: 0, y: top))
                        guides.addLine(to: CGPoint(x: size.width, y: top))
                    }
                    guides.move(to: CGPoint(x: 0, y: center))
                    guides.addLine(to: CGPoint(x: size.width, y: center))
                }
                guard let frames = envelope.frameWindow(for: channel, sourceStart: sourceStart,
                                                        sourceEnd: sourceEnd) else { continue }
                let height = lane * 0.48
                let pointsPerFrame = size.width / (frames.upperBound - frames.lowerBound)
                if pointsPerFrame >= 1.25 && frames.upperBound - frames.lowerBound <= Double(columnsLimit) {
                    appendSamples(channel: channel, frames: frames, width: size.width, center: center,
                                  height: height, pointsPerFrame: pointsPerFrame, wave: &wave, dots: &dots)
                } else {
                    appendPeaks(channel: channel, frames: frames, width: size.width, center: center,
                                height: height, wave: &wave)
                }
            }
            if !guides.isEmpty { context.stroke(guides, with: .color(color.opacity(0.30)), lineWidth: 0.6) }
            context.stroke(wave, with: .color(color), lineWidth: 0.9)
            if !dots.isEmpty { context.fill(dots, with: .color(color)) }
        }
        .accessibilityHidden(true)
    }

    private func y(_ sample: Double, center: Double, height: Double) -> Double {
        let scaled = sample * (gain.isFinite ? max(0, gain) : 1)
        return center - min(1, max(-1, scaled)) * height
    }

    private func appendSamples(channel: Int, frames: Range<Double>, width: Double, center: Double,
                               height: Double, pointsPerFrame: Double, wave: inout Path, dots: inout Path) {
        let start = frames.lowerBound
        let end = frames.upperBound
        wave.move(to: CGPoint(x: 0, y: y(envelope.interpolatedSample(for: channel, at: start),
                                         center: center, height: height)))
        let first = Int(start.rounded(.down)) + 1
        let stop = Int(end.rounded(.up))
        for frame in first..<stop {
            let x = (Double(frame) - start) * pointsPerFrame
            let value = Double(envelope.sample(for: channel, at: frame))
            wave.addLine(to: CGPoint(x: x, y: y(value, center: center, height: height)))
        }
        wave.addLine(to: CGPoint(x: width, y: y(envelope.interpolatedSample(for: channel, at: end),
                                                center: center, height: height)))

        // Include a dot's visible sliver on either side of a tile edge.
        guard pointsPerFrame >= 6 else { return }
        let radius = min(2.25, pointsPerFrame * 0.23)
        let margin = radius / pointsPerFrame
        let firstDot = max(0, Int((start - margin).rounded(.up)))
        let lastDot = min(envelope.frameCount(for: channel) - 1, Int((end + margin).rounded(.down)))
        guard firstDot <= lastDot else { return }
        for frame in firstDot...lastDot {
            let x = (Double(frame) - start) * pointsPerFrame
            let value = Double(envelope.sample(for: channel, at: frame))
            let sampleY = y(value, center: center, height: height)
            dots.addEllipse(in: CGRect(x: x - radius, y: sampleY - radius, width: 2 * radius, height: 2 * radius))
        }
    }

    private func appendPeaks(channel: Int, frames: Range<Double>, width: Double, center: Double,
                             height: Double, wave: inout Path) {
        let columns = max(1, Int(min(width.rounded(.up), Double(columnsLimit))))
        let key = "\(envelope.renderID):\(channel):\(frames.lowerBound.bitPattern):\(frames.upperBound.bitPattern):\(columns)" as NSString
        let peaks: [AudioEnvelope.Peak]
        if let cached = Self.peakStrips.object(forKey: key) {
            peaks = cached.peaks
        } else {
            peaks = envelope.peaks(for: channel, frames: frames, columns: columns)
            Self.peakStrips.setObject(PeakStrip(peaks), forKey: key,
                                      cost: MemoryLayout<AudioEnvelope.Peak>.stride * peaks.count)
        }
        let pitch = width / Double(columns)
        for (index, peak) in peaks.enumerated() {
            let x = (Double(index) + 0.5) * pitch
            let top = y(Double(peak.high), center: center, height: height)
            let bottom = y(Double(peak.low), center: center, height: height)
            let midpoint = (top + bottom) / 2
            let halfHeight = max(0.35, (bottom - top) / 2)
            wave.move(to: CGPoint(x: x, y: midpoint - halfHeight))
            wave.addLine(to: CGPoint(x: x, y: midpoint + halfHeight))
        }
    }
}
