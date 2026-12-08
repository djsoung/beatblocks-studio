import AVFoundation
import Darwin
import Foundation

struct SongAudio: Sendable {
    let sampleRate: Double
    let channels: [[Float]]
    fileprivate let identity = UUID()

    var duration: Double {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        return Double(channels.first?.count ?? 0) / sampleRate
    }
}

struct FadeCurve {
    static func clampedBend(_ bend: Double) -> Double {
        bend.isFinite ? min(1, max(-1, bend)) : 0
    }

    static func progress(_ fraction: Double, bend: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return ramp(min(1, max(0, fraction)), bend: clampedBend(bend))
    }

    fileprivate static func ramp<T: BinaryFloatingPoint>(_ fraction: T, bend: T) -> T {
        let adjusted = fraction + bend * fraction * (1 - fraction)
        return adjusted * adjusted * (3 - 2 * adjusted)
    }
}

struct RenderClip: Sendable {
    let start: Double
    let end: Double
    let fadeIn: Double
    let fadeOut: Double
    let crossfade: Double
    let rate: Double
    let preservePitch: Bool
    let fadeInBend: Double
    let fadeOutBend: Double

    init(start: Double, end: Double, fadeIn: Double, fadeOut: Double, crossfade: Double,
         rate: Double = 1, preservePitch: Bool = true, fadeInBend: Double = 0, fadeOutBend: Double = 0) {
        self.start = start
        self.end = end
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.crossfade = crossfade
        self.rate = rate
        self.preservePitch = preservePitch
        self.fadeInBend = FadeCurve.clampedBend(fadeInBend)
        self.fadeOutBend = FadeCurve.clampedBend(fadeOutBend)
    }
}

struct TimelineFade: Sendable {
    let start: Double
    let end: Double
    let fadeIn: Bool
    let bend: Double

    init(start: Double, end: Double, fadeIn: Bool, bend: Double = 0) {
        self.start = start
        self.end = end
        self.fadeIn = fadeIn
        self.bend = FadeCurve.clampedBend(bend)
    }
}

enum ClipOutPreset: String, Codable, CaseIterable, Sendable {
    case echoOut, reverbOut, vinylBrake
}

enum ClipOutBeatDivision: String, Codable, CaseIterable, Sendable {
    case one, half, quarter, eighth

    var multiplier: Double {
        switch self {
        case .one: return 1
        case .half: return 0.5
        case .quarter: return 0.25
        case .eighth: return 0.125
        }
    }
}

struct ClipOutEffect: Sendable, Equatable {
    let preset: ClipOutPreset
    let cutoff: Double
    let beatLength: Double
    let division: ClipOutBeatDivision?
    let strength: Double

    init(preset: ClipOutPreset, cutoff: Double, beatLength: Double, division: ClipOutBeatDivision? = nil,
         strength: Double = 1) {
        self.preset = preset
        self.cutoff = cutoff
        self.beatLength = beatLength
        self.division = division
        self.strength = strength.isFinite ? min(1, max(0, strength)) : 1
    }

    var interval: Double {
        let beat = beatLength.isFinite && beatLength > 0 ? min(6, max(0.075, beatLength)) : 0.5
        return beat * (division?.multiplier ?? 1)
    }

    var tailDuration: Double {
        guard strength > 0 else { return 0 }
        switch preset {
        case .echoOut: return min(8, 4 * interval)
        case .reverbOut: return division == nil ? 2.5 : interval
        case .vinylBrake: return 0
        }
    }
}

enum ClipContinuousPreset: String, Codable, CaseIterable, Sendable {
    case echo, pingPong, tapeEcho
    case reverb, roomReverb, plateReverb
    case lowPass, highPass, bandPass
    case chorus, flanger, phaser
    case tremolo, gate
    case bitCrusher, overdrive

    var usesBeatDivision: Bool {
        switch self {
        case .echo, .pingPong, .tapeEcho, .tremolo, .gate: return true
        default: return false
        }
    }
}

struct ClipContinuousSettings: Codable, Equatable, Sendable {
    var preset: ClipContinuousPreset = .echo
    var enabled = false
    var division: ClipOutBeatDivision = .half
    var strength = 0.55
    var wet = 0.35
    /// A missing route uses the full mix. An empty route leaves every stem dry.
    var route: Set<StemPart>? = nil

    var audible: Bool { enabled && strength > 0 && wet > 0 && route?.isEmpty != true }

    var normalized: Self {
        var settings = self
        settings.strength = strength.isFinite ? min(1, max(0, strength)) : Self().strength
        settings.wet = wet.isFinite ? min(1, max(0, wet)) : Self().wet
        if route?.count == StemPart.allCases.count { settings.route = nil }
        return settings
    }
}

struct ClipContinuousEffect: Sendable {
    let settings: ClipContinuousSettings
    let beatLength: Double
}

struct ClipGainPoint: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var time: Double
    var decibels: Double
}

struct ClipGainEnvelope: Sendable {
    static let decibelRange = -60.0...18.0
    let points: [ClipGainPoint]

    init(_ points: [ClipGainPoint]) {
        self.points = Self.normalized(points)
    }

    static func normalized(_ points: [ClipGainPoint]) -> [ClipGainPoint] {
        var ids: Set<UUID> = []
        var times: Set<Double> = []
        var result: [ClipGainPoint] = []
        for var point in points.reversed() {
            guard point.time.isFinite, point.time >= 0, point.decibels.isFinite,
                  !ids.contains(point.id), !times.contains(point.time) else { continue }
            ids.insert(point.id)
            times.insert(point.time)
            point.decibels = min(decibelRange.upperBound, max(decibelRange.lowerBound, point.decibels))
            result.append(point)
        }
        return result.sorted { $0.time < $1.time }
    }

    func decibels(at sourceTime: Double) -> Double {
        guard sourceTime.isFinite, let first = points.first, let last = points.last else { return 0 }
        let next = upperBound(for: sourceTime)
        if next == 0 { return first.decibels }
        if next == points.count { return last.decibels }
        return interpolate(from: points[next - 1], to: points[next], at: sourceTime)
    }

    private func upperBound(for time: Double) -> Int {
        var low = 0
        var high = points.count
        while low < high {
            let middle = (low + high) / 2
            if points[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func interpolate(from lower: ClipGainPoint, to upper: ClipGainPoint, at time: Double) -> Double {
        let fraction = min(1, max(0, (time - lower.time) / (upper.time - lower.time)))
        return lower.decibels + (upper.decibels - lower.decibels) * fraction
    }

    fileprivate func fillLinearGains(into buffer: inout [Float], start: Double, step: Double, count: Int) {
        var index = 0
        var next = upperBound(for: start)
        while index < count {
            let firstDB: Double
            let stop: Int
            var multiplier = 1.0
            if next == points.count {
                firstDB = points.last?.decibels ?? 0
                stop = count
            } else {
                let upper = points[next]
                stop = Int(min(Double(count), max(Double(index), ceil((upper.time - start) / step))))
                guard stop > index else { next += 1; continue }
                if next == 0 {
                    firstDB = upper.decibels
                } else {
                    let lower = points[next - 1]
                    firstDB = interpolate(from: lower, to: upper, at: start + Double(index) * step)
                    if stop > index + 1 {
                        let increment = (upper.decibels - lower.decibels) * (step / (upper.time - lower.time))
                        multiplier = pow(10, increment / 20)
                    }
                }
            }
            // Linear ramps in dB correspond to a constant ratio in amplitude.
            var gain = pow(10, firstDB / 20)
            for frame in index..<stop {
                buffer[frame] = Float(gain)
                gain *= multiplier
            }
            index = stop
            next += 1
        }
    }
}

struct ClipPanPoint: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var time: Double
    var pan: Double
}

struct ClipPanEnvelope: Sendable {
    static let panRange = -1.0...1.0
    let points: [ClipPanPoint]
    private let basePan: Double

    init(_ points: [ClipPanPoint], basePan: Double = 0) {
        self.points = Self.normalized(points)
        self.basePan = Self.clampedPan(basePan)
    }

    static func clampedPan(_ pan: Double) -> Double {
        guard pan.isFinite else { return 0 }
        return min(panRange.upperBound, max(panRange.lowerBound, pan))
    }

    static func normalized(_ points: [ClipPanPoint]) -> [ClipPanPoint] {
        var ids: Set<UUID> = []
        var times: Set<Double> = []
        var result: [ClipPanPoint] = []
        for var point in points.reversed() {
            guard point.time.isFinite, point.time >= 0, point.pan.isFinite,
                  !ids.contains(point.id), !times.contains(point.time) else { continue }
            ids.insert(point.id)
            times.insert(point.time)
            point.pan = clampedPan(point.pan)
            result.append(point)
        }
        return result.sorted { $0.time < $1.time }
    }

    func pan(at sourceTime: Double) -> Double {
        guard sourceTime.isFinite, !points.isEmpty else { return basePan }
        return pan(at: sourceTime, next: upperBound(for: sourceTime))
    }

    fileprivate var isCentered: Bool {
        points.isEmpty ? basePan == 0 : points.allSatisfy { $0.pan == 0 }
    }

    fileprivate func applyBalance(to input: UnsafePointer<UnsafeMutablePointer<Float>>,
                                  start: Double, step: Double, count: Int) {
        let left = input[0]
        let right = input[1]
        if points.count <= 1 {
            // Stereo balance keeps the louder side at unity and never folds one side into the other.
            let pan = points.first?.pan ?? basePan
            let side = pan > 0 ? left : right
            let gain = Float(1 - abs(pan))
            for frame in 0..<count { side[frame] *= gain }
            return
        }

        var next = upperBound(for: start)
        for frame in 0..<count {
            let time = start + Double(frame) * step
            while next < points.count, time >= points[next].time { next += 1 }
            let pan = pan(at: time, next: next)
            if pan > 0 { left[frame] *= Float(1 - pan) }
            if pan < 0 { right[frame] *= Float(1 + pan) }
        }
    }

    private func upperBound(for time: Double) -> Int {
        var low = 0
        var high = points.count
        while low < high {
            let middle = (low + high) / 2
            if points[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func pan(at time: Double, next: Int) -> Double {
        if next == 0 { return points[0].pan }
        if next == points.count { return points[next - 1].pan }
        let lower = points[next - 1]
        let upper = points[next]
        let fraction = (time - lower.time) / (upper.time - lower.time)
        return lower.pan + (upper.pan - lower.pan) * fraction
    }
}

struct MixClip: Sendable {
    let audio: SongAudio
    let additionalAudio: [SongAudio]
    let clip: RenderClip
    let position: Double
    let gain: Float
    let timelineFades: [TimelineFade]
    let outEffect: ClipOutEffect?
    let continuousEffect: ClipContinuousEffect?
    let trackID: UUID?
    let preserveHeadroom: Bool
    let djMixer: TrackDJMixer
    let gainPoints: [ClipGainPoint]
    let pan: Double
    let panPoints: [ClipPanPoint]

    init(audio: SongAudio, clip: RenderClip, position: Double, gain: Float,
         timelineFades: [TimelineFade] = [], outEffect: ClipOutEffect? = nil, trackID: UUID? = nil,
         preserveHeadroom: Bool = false, djMixer: TrackDJMixer = TrackDJMixer(),
         gainPoints: [ClipGainPoint] = [], pan: Double = 0, panPoints: [ClipPanPoint] = [],
         continuousEffect: ClipContinuousEffect? = nil, additionalAudio: [SongAudio] = []) {
        self.audio = audio
        self.additionalAudio = additionalAudio
        self.clip = clip
        self.position = position
        self.gain = gain
        self.timelineFades = timelineFades
        self.outEffect = outEffect
        self.continuousEffect = continuousEffect
        self.trackID = trackID
        self.preserveHeadroom = preserveHeadroom
        self.djMixer = djMixer.normalized
        self.gainPoints = gainPoints
        self.pan = pan
        self.panPoints = panPoints
    }
}

struct TrackLevelEnvelope: Sendable {
    static let floorDB: Float = -80

    fileprivate struct Peak: Sendable {
        let window: Int
        var left: Float
        var right: Float
    }

    fileprivate let sampleRate: Double
    fileprivate let totalFrames: Int
    fileprivate let framesPerWindow: Int
    fileprivate let peaks: [Peak]

    func levels(at seconds: Double) -> [Float] {
        let silence = [Self.floorDB, Self.floorDB]
        guard seconds.isFinite, seconds >= 0, seconds < Double(totalFrames) / sampleRate else { return silence }
        let index = Int(seconds * sampleRate) / framesPerWindow
        var low = 0
        var high = peaks.count
        while low < high {
            let middle = low + (high - low) / 2
            if peaks[middle].window < index { low = middle + 1 } else { high = middle }
        }
        guard low < peaks.count, peaks[low].window == index else { return silence }
        return [Self.decibels(peaks[low].left), Self.decibels(peaks[low].right)]
    }

    private static func decibels(_ peak: Float) -> Float {
        max(floorDB, 20 * log10(max(peak, 0.0001)))
    }
}

enum AudioIO {
    private static let blockCapacity: AVAudioFrameCount = 8_192
    private static let maximumSamples = 64_000_000
    private static let maximumClips = 20_000
    private static let mixRate: Double = 48_000

    private enum AudioError: LocalizedError {
        case unsupportedFormat
        case emptyAudio
        case fileTooLarge
        case invalidClips
        case invalidDestination
        case cannotPreservePitch
        case cannotWrite(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: return "無法處理這個音檔的取樣率或聲道格式。"
            case .emptyAudio: return "音檔裡沒有可剪輯的聲音。"
            case .fileTooLarge: return "音檔或剪輯結果太長，請縮短後再試。"
            case .invalidClips: return "請確認剪輯範圍和淡化時間。"
            case .invalidDestination: return "請選擇 WAV 的儲存位置。"
            case .cannotPreservePitch: return "無法用音高鎖定處理這個片段。"
            case .cannotWrite(let reason): return "無法儲存 WAV（\(reason)）。"
            }
        }
    }

    private struct ClipFrames {
        let start: Int
        let sourceLength: Int
        let length: Int
        let fadeIn: Int
        let fadeOut: Int
        let fadeInBend: Float
        let fadeOutBend: Float
        let incomingOverlap: Int
        let rate: Double
        let preservePitch: Bool
    }

    private struct MixFrames {
        let item: MixClip
        let source: ClipFrames
        let position: Int
        let length: Int
        let fadeIn: Int
        let fadeOut: Int
        let timelineFades: [FadeFrames]
        let outEffect: OutFrames?

        var dryEnd: Int { position + length }
        var end: Int { max(dryEnd, outEffect.map { $0.cutoff + $0.length } ?? 0) }
    }

    private struct OutFrames {
        let preset: ClipOutPreset
        let cutoff: Int
        let length: Int
        let historyLength: Int
        let intervalFrames: Int?
        let strength: Float
        var historyStart: Int { cutoff - historyLength }
    }

    private struct FadeFrames {
        let start: Double
        let end: Double
        let fadeIn: Bool
        let bend: Float

        func gain(at frame: Int) -> Float {
            let time = Double(frame)
            if time <= start { return fadeIn ? 0 : 1 }
            if time >= end { return fadeIn ? 1 : 0 }
            let progress = Float((time - start) / (end - start))
            let ramp = FadeCurve.ramp(progress, bend: bend)
            return fadeIn ? ramp : 1 - ramp
        }
    }

    static func cueTimes(_ url: URL) -> [Double] {
        (try? readWaveCues(url)) ?? []
    }

    private static func readWaveCues(_ url: URL) throws -> [Double] {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return [] }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()
        try file.seek(toOffset: 0)
        guard let header = try readExactly(12, from: file),
              header[0..<4].elementsEqual("RIFF".utf8), header[8..<12].elementsEqual("WAVE".utf8) else { return [] }
        let riffEnd = UInt64(littleEndian32(header, at: 4)) + 8
        guard riffEnd >= 12, riffEnd <= fileSize else { return [] }

        var sampleRate: Double?
        var pcmBlockSize: UInt64?
        var dataSize: UInt64?
        var offsets: Set<UInt32> = []
        var position: UInt64 = 12
        var chunks = 0
        var cues = 0
        while position < riffEnd {
            chunks += 1
            guard riffEnd - position >= 8, chunks <= 16_384 else { return [] }
            try file.seek(toOffset: position)
            guard let chunk = try readExactly(8, from: file) else { return [] }
            let size = UInt64(littleEndian32(chunk, at: 4))
            let next = position + 8 + size + size % 2
            guard next <= riffEnd else { return [] }
            let kind = chunk[0..<4]

            if kind.elementsEqual("fmt ".utf8) {
                guard sampleRate == nil, size >= 16,
                      let format = try readExactly(Int(min(size, 40)), from: file) else { return [] }
                let rate = Double(littleEndian32(format, at: 4))
                let blockSize = UInt64(format[12]) | UInt64(format[13]) << 8
                guard rate > 0, blockSize > 0 else { return [] }
                sampleRate = rate
                let formatTag = UInt16(format[0]) | UInt16(format[1]) << 8
                let subtype = formatTag == 0xFFFE && format.count == 40
                    ? littleEndian32(format, at: 24) : UInt32(formatTag)
                if subtype == 1 || subtype == 3 { pcmBlockSize = blockSize }
            } else if kind.elementsEqual("data".utf8) {
                guard dataSize == nil else { return [] }
                dataSize = size
            } else if kind.elementsEqual("cue ".utf8) {
                guard size >= 4, let countBytes = try readExactly(4, from: file) else { return [] }
                let count = Int(littleEndian32(countBytes, at: 0))
                cues += count
                guard cues <= 4_096, UInt64(count) * 24 <= size - 4,
                      let points = try readExactly(count * 24, from: file) else { return [] }
                for start in stride(from: 0, to: points.count, by: 24) {
                    guard points[(start + 8)..<(start + 12)].elementsEqual("data".utf8),
                          littleEndian32(points, at: start + 12) == 0,
                          littleEndian32(points, at: start + 16) == 0 else { continue }
                    offsets.insert(littleEndian32(points, at: start + 20))
                }
            }
            position = next
        }

        guard let sampleRate, let dataSize else { return [] }
        let frames = pcmBlockSize.map { dataSize / $0 }
        return offsets.sorted().compactMap { offset in
            if let frames, UInt64(offset) > frames { return nil }
            return Double(offset) / sampleRate
        }
    }

    private static func readExactly(_ count: Int, from file: FileHandle) throws -> Data? {
        guard count > 0 else { return Data() }
        guard let bytes = try file.read(upToCount: count), bytes.count == count else { return nil }
        return bytes
    }

    private static func littleEndian32(_ bytes: Data, at index: Int) -> UInt32 {
        UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
    }

    static func load(_ url: URL) throws -> SongAudio {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard (1...8).contains(channelCount), supportedRate(format.sampleRate),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity),
              let channelData = buffer.floatChannelData else {
            throw AudioError.unsupportedFormat
        }

        let frameLimit = maximumSamples / channelCount
        let reportedLength = file.length
        guard reportedLength <= AVAudioFramePosition(frameLimit) else { throw AudioError.fileTooLarge }
        var channels = Array(repeating: [Float](), count: channelCount)
        for index in channels.indices {
            channels[index].reserveCapacity(Int(max(0, reportedLength)))
        }

        var framesRead = 0
        while AVAudioFramePosition(framesRead) < reportedLength {
            let remaining = reportedLength - AVAudioFramePosition(framesRead)
            let requested = AVAudioFrameCount(min(AVAudioFramePosition(blockCapacity), remaining))
            try file.read(into: buffer, frameCount: requested)
            let count = Int(buffer.frameLength)
            if count == 0 { break }
            guard count <= frameLimit - framesRead else { throw AudioError.fileTooLarge }
            for index in channels.indices {
                channels[index].append(contentsOf: UnsafeBufferPointer(start: channelData[index], count: count))
            }
            framesRead += count
        }

        guard framesRead > 0 else { throw AudioError.emptyAudio }
        return SongAudio(sampleRate: format.sampleRate, channels: channels)
    }

    static func render(_ audio: SongAudio, clips: [RenderClip], to url: URL) throws -> Double {
        let channelCount = audio.channels.count
        guard (1...8).contains(channelCount), supportedRate(audio.sampleRate),
              let frameCount = audio.channels.first?.count,
              audio.channels.allSatisfy({ $0.count == frameCount }) else {
            throw AudioError.unsupportedFormat
        }
        guard frameCount > 0 else { throw AudioError.emptyAudio }
        guard frameCount <= maximumSamples / channelCount else { throw AudioError.fileTooLarge }
        let plan = try makePlan(clips, sampleRate: audio.sampleRate, frameCount: frameCount)
        let length = plan.reduce(0) { $0 + $1.length - $1.incomingOverlap }
        guard length <= maximumSamples / channelCount else { throw AudioError.fileTooLarge }
        try writeAtomically(to: url) { try writeWave(audio, plan: plan, to: $0) }
        return Double(length) / audio.sampleRate
    }

    static func mix(_ clips: [MixClip], to url: URL, floatingPointOutput: Bool = false,
                    preserveHeadroom: Bool = false) throws -> Double {
        try mix(clips, to: url, collectTrackLevels: false, floatingPoint: floatingPointOutput,
                protectPeaks: !floatingPointOutput || !preserveHeadroom).duration
    }

    static func mixWithTrackLevels(_ clips: [MixClip], to url: URL, floatingPointOutput: Bool = false,
                                   preserveHeadroom: Bool = false) throws
        -> (duration: Double, levels: [UUID: TrackLevelEnvelope]) {
        try mix(clips, to: url, collectTrackLevels: true, floatingPoint: floatingPointOutput,
                protectPeaks: !floatingPointOutput || !preserveHeadroom)
    }

    static func writeFloatingMix(_ audio: SongAudio, to url: URL) throws {
        let channels = audio.channels
        guard channels.count == 2, supportedRate(audio.sampleRate),
              let frames = channels.first?.count, channels[1].count == frames else {
            throw AudioError.unsupportedFormat
        }
        guard frames > 0 else { throw AudioError.emptyAudio }
        guard frames <= maximumSamples / 2 else { throw AudioError.fileTooLarge }
        try writeAtomically(to: url) { stage in
            let file = try makeWaveFile(to: stage, sampleRate: audio.sampleRate, channels: 2, floatingPoint: true)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockCapacity),
                  let output = buffer.floatChannelData else { throw AudioError.unsupportedFormat }
            let capacity = Int(blockCapacity)
            try channels[0].withUnsafeBufferPointer { left in
                try channels[1].withUnsafeBufferPointer { right in
                    guard let leftStart = left.baseAddress, let rightStart = right.baseAddress else {
                        throw AudioError.emptyAudio
                    }
                    for offset in stride(from: 0, to: frames, by: capacity) {
                        try Task.checkCancellation()
                        let count = min(capacity, frames - offset)
                        output[0].update(from: leftStart + offset, count: count)
                        output[1].update(from: rightStart + offset, count: count)
                        buffer.frameLength = AVAudioFrameCount(count)
                        try file.write(from: buffer)
                    }
                }
            }
        }
    }

    static func applyMainGain(_ gain: Double, to url: URL, floatingPointOutput: Bool, protectPeaks: Bool) throws {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = input.processingFormat
        let length = input.length
        guard (0...1.5).contains(gain), format.channelCount == 2, supportedRate(format.sampleRate),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity),
              let channels = buffer.floatChannelData else { throw AudioError.unsupportedFormat }
        guard length > 0 else { throw AudioError.emptyAudio }
        guard length <= AVAudioFramePosition(maximumSamples / 2) else { throw AudioError.fileTooLarge }

        let multiplier = Float(gain)
        var peakProtection = StereoPeakProtection(sampleRate: format.sampleRate)
        try writeAtomically(to: url) { stage in
            let output = try makeWaveFile(to: stage, sampleRate: format.sampleRate, channels: 2,
                                          floatingPoint: floatingPointOutput)
            while input.framePosition < length {
                try Task.checkCancellation()
                let remaining = length - input.framePosition
                let requested = AVAudioFrameCount(min(AVAudioFramePosition(blockCapacity), remaining))
                try input.read(into: buffer, frameCount: requested)
                let frames = Int(buffer.frameLength)
                guard frames > 0 else { throw AudioError.emptyAudio }
                for channel in 0..<2 {
                    let samples = channels[channel]
                    for frame in 0..<frames {
                        let value = samples[frame] * multiplier
                        samples[frame] = value.isFinite ? value : 0
                    }
                }
                if protectPeaks { peakProtection.apply(to: channels, frames: frames) }
                try output.write(from: buffer)
            }
        }
    }

    static func mixPluginInput(_ clips: [MixClip], to url: URL) throws -> Double {
        try mix(clips, to: url, collectTrackLevels: false, floatingPoint: true, protectPeaks: false,
                applyDJMixer: false).duration
    }

    /// Checks a mix against the same limits, frame rounding and effect tails as rendering, without writing audio.
    /// Returns the length `mix` would write, in seconds.
    @discardableResult
    static func validateMix(_ clips: [MixClip]) throws -> Double {
        let plan = try mixFrames(clips)
        return Double(plan.map(\.end).max() ?? 0) / mixRate
    }

    private static func mix(_ clips: [MixClip], to url: URL, collectTrackLevels: Bool,
                            floatingPoint: Bool = false, protectPeaks: Bool = true, applyDJMixer: Bool = true) throws
        -> (duration: Double, levels: [UUID: TrackLevelEnvelope]) {
        let plan = try mixFrames(clips)
        let length = plan.map(\.end).max() ?? 0
        let trackIDs = collectTrackLevels ? Set(plan.compactMap { $0.item.trackID }) : []
        let meters = trackIDs.isEmpty ? nil : TrackLevelCollector(trackIDs: trackIDs, totalFrames: length)
        var processors: [UUID: TrackDJProcessor] = [:]
        if applyDJMixer {
            for item in clips where item.gain > 0 && !item.djMixer.isNeutral {
                guard let id = item.trackID, processors[id] == nil else { continue }
                processors[id] = TrackDJProcessor(item.djMixer, sampleRate: mixRate)
            }
        }
        try writeAtomically(to: url) {
            try writeMix(plan, length: length, to: $0, meters: meters, processors: processors,
                         floatingPoint: floatingPoint, protectPeaks: protectPeaks)
        }
        return (Double(length) / mixRate, meters?.envelopes() ?? [:])
    }

    private static func mixFrames(_ clips: [MixClip]) throws -> [MixFrames] {
        guard !clips.isEmpty, clips.count <= maximumClips else { throw AudioError.invalidClips }
        let frameLimit = maximumSamples / 2
        let durationLimit = Double(frameLimit) / mixRate
        return try clips.map { item in
            let channels = item.audio.channels
            guard (1...8).contains(channels.count), supportedRate(item.audio.sampleRate),
                  let frames = channels.first?.count,
                  channels.allSatisfy({ $0.count == frames }) else { throw AudioError.unsupportedFormat }
            guard frames > 0 else { throw AudioError.emptyAudio }
            guard frames <= maximumSamples / channels.count else { throw AudioError.fileTooLarge }
            guard item.additionalAudio.count < StemPart.allCases.count else { throw AudioError.invalidClips }
            var availableFrames = frames
            for additional in item.additionalAudio {
                guard channels.count <= 2, additional.channels.count == channels.count,
                      additional.sampleRate == item.audio.sampleRate,
                      let count = additional.channels.first?.count,
                      additional.channels.allSatisfy({ $0.count == count }) else {
                    throw AudioError.unsupportedFormat
                }
                guard count > 0 else { throw AudioError.emptyAudio }
                guard count <= maximumSamples / channels.count else { throw AudioError.fileTooLarge }
                availableFrames = min(availableFrames, count)
            }
            guard item.position.isFinite, item.position >= 0, item.position <= durationLimit,
                  item.gain.isFinite, (0...64).contains(item.gain) else { throw AudioError.invalidClips }

            let range = RenderClip(
                start: item.clip.start, end: item.clip.end,
                fadeIn: item.clip.fadeIn, fadeOut: item.clip.fadeOut, crossfade: 0,
                rate: item.clip.rate, preservePitch: item.clip.preservePitch,
                fadeInBend: item.clip.fadeInBend, fadeOutBend: item.clip.fadeOutBend
            )
            let source = try makePlan([range], sampleRate: item.audio.sampleRate, frameCount: availableFrames)[0]
            let length = max(1, Int((Double(source.sourceLength) * mixRate
                                     / (item.audio.sampleRate * source.rate)).rounded()))
            let position = Int((item.position * mixRate).rounded())
            guard length <= frameLimit - position else { throw AudioError.fileTooLarge }
            let timelineFades = try item.timelineFades.map { fade in
                guard fade.start.isFinite, fade.end.isFinite, fade.start >= 0,
                      fade.end > fade.start, fade.end <= durationLimit + 0.5 / mixRate else {
                    throw AudioError.invalidClips
                }
                // Keep fractional frame boundaries so both halves evaluate the same curve.
                return FadeFrames(start: fade.start * mixRate, end: fade.end * mixRate, fadeIn: fade.fadeIn,
                                  bend: Float(fade.bend))
            }
            let outEffect: OutFrames?
            if let effect = item.outEffect, effect.strength > 0, item.gain > 0 {
                guard effect.cutoff.isFinite, effect.cutoff >= item.position,
                      effect.cutoff <= durationLimit else { throw AudioError.invalidClips }
                let requestedCutoff = Int((effect.cutoff * mixRate).rounded())
                // Source and timeline clocks can round the same dry boundary to adjacent frames.
                let cutoff = effect.preset == .vinylBrake ? position + length
                    : max(position + 1, min(position + length, requestedCutoff))
                let tail = Int((effect.tailDuration * mixRate).rounded())
                guard tail <= frameLimit - cutoff else { throw AudioError.fileTooLarge }
                let historyLength: Int
                switch effect.preset {
                case .echoOut:
                    historyLength = Int((effect.interval * mixRate).rounded())
                case .reverbOut:
                    historyLength = Int(0.5 * mixRate)
                case .vinylBrake:
                    let requested = max(1, Int((effect.interval * mixRate).rounded()))
                    historyLength = min(length, requested)
                }
                outEffect = OutFrames(preset: effect.preset, cutoff: cutoff, length: tail,
                                      historyLength: historyLength,
                                      intervalFrames: effect.division.map { _ in Int((effect.interval * mixRate).rounded()) },
                                      strength: Float(effect.strength))
            } else {
                outEffect = nil
            }
            return MixFrames(
                item: item,
                source: source,
                position: position,
                length: length,
                fadeIn: limitedFrames(of: range.fadeIn, sampleRate: mixRate, maximum: length),
                fadeOut: limitedFrames(of: range.fadeOut, sampleRate: mixRate, maximum: length),
                timelineFades: timelineFades,
                outEffect: outEffect
            )
        }.sorted { $0.position < $1.position }
    }

    private static func writeAtomically(to url: URL, write: (URL) throws -> Void) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "wav" else { throw AudioError.invalidDestination }
        let temporaryURL = url.deletingLastPathComponent().appendingPathComponent(".song-blocks-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try write(temporaryURL)
        let status = temporaryURL.withUnsafeFileSystemRepresentation { source in
            url.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return Int32(-1) }
                return Darwin.rename(source, destination)
            }
        }
        guard status == 0 else {
            throw AudioError.cannotWrite(String(cString: strerror(errno)))
        }
    }

    private static func supportedRate(_ rate: Double) -> Bool {
        rate.isFinite && (8_000...192_000).contains(rate)
    }

    private static func makePlan(_ clips: [RenderClip], sampleRate: Double, frameCount: Int) throws -> [ClipFrames] {
        guard !clips.isEmpty, clips.count <= maximumClips else { throw AudioError.invalidClips }
        let maximumTime = Double(frameCount) / sampleRate
        var result: [ClipFrames] = []
        result.reserveCapacity(clips.count)

        for clip in clips {
            guard clip.start.isFinite, clip.end.isFinite,
                  clip.start >= 0, clip.end > clip.start, clip.end <= maximumTime + 0.5 / sampleRate,
                  clip.fadeIn.isFinite, clip.fadeOut.isFinite, clip.crossfade.isFinite,
                  clip.fadeIn >= 0, clip.fadeOut >= 0, clip.crossfade >= 0,
                  clip.rate.isFinite, (0.5...2.0).contains(clip.rate) else {
                throw AudioError.invalidClips
            }
            let start = Int((clip.start * sampleRate).rounded())
            let end = min(frameCount, Int((clip.end * sampleRate).rounded()))
            let sourceLength = end - start
            guard sourceLength > 0 else { throw AudioError.invalidClips }
            let length = max(1, Int((Double(sourceLength) / clip.rate).rounded()))

            let previousAvailable = result.last.map { $0.length - $0.incomingOverlap } ?? 0
            let maximumOverlap = min(previousAvailable, length)
            let overlap = limitedFrames(of: clip.crossfade, sampleRate: sampleRate, maximum: maximumOverlap)
            result.append(ClipFrames(
                start: start,
                sourceLength: sourceLength,
                length: length,
                fadeIn: limitedFrames(of: clip.fadeIn, sampleRate: sampleRate, maximum: length),
                fadeOut: limitedFrames(of: clip.fadeOut, sampleRate: sampleRate, maximum: length),
                fadeInBend: clip.fadeIn > 0 ? Float(clip.fadeInBend) : 0,
                fadeOutBend: clip.fadeOut > 0 ? Float(clip.fadeOutBend) : 0,
                incomingOverlap: overlap,
                rate: clip.rate,
                preservePitch: clip.preservePitch
            ))
        }
        return result
    }

    private static func limitedFrames(of seconds: Double, sampleRate: Double, maximum: Int) -> Int {
        Int(min(Double(maximum), seconds * sampleRate).rounded())
    }

    private static func makeWaveFile(to url: URL, sampleRate: Double, channels: Int,
                                     floatingPoint: Bool = false) throws -> AVAudioFile {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: floatingPoint ? 32 : 24,
            AVLinearPCMIsFloatKey: floatingPoint,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        return try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    private static func writeWave(_ audio: SongAudio, plan: [ClipFrames], to url: URL) throws {
        let file = try makeWaveFile(to: url, sampleRate: audio.sampleRate, channels: audio.channels.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockCapacity),
              let output = buffer.floatChannelData else { throw AudioError.unsupportedFormat }

        let defaultFade = max(2, Int((audio.sampleRate * 0.004).rounded()))
        let capacity = Int(blockCapacity)
        var incomingReader: ClipReader?
        for index in plan.indices {
            let clip = plan[index]
            let reader = try incomingReader ?? ClipReader(audio, clip: clip, format: file.processingFormat)
            incomingReader = nil
            let hasNext = index + 1 < plan.count
            let outgoingOverlap = hasNext ? plan[index + 1].incomingOverlap : 0
            let soloStart = clip.incomingOverlap
            let soloEnd = clip.length - outgoingOverlap
            let soloLength = soloEnd - soloStart
            let fadeIn = boundaryFade(
                requested: clip.fadeIn,
                overlap: clip.incomingOverlap,
                automatic: index > 0 ? defaultFade : 0,
                soloLength: soloLength
            )
            let fadeOut = boundaryFade(
                requested: clip.fadeOut,
                overlap: outgoingOverlap,
                automatic: hasNext ? defaultFade : 0,
                soloLength: soloLength
            )

            for first in stride(from: soloStart, to: soloEnd, by: capacity) {
                let count = min(capacity, soloEnd - first)
                let input = try reader.read(count)
                for channel in audio.channels.indices {
                    for frame in 0..<count {
                        let position = first + frame
                        let inGain = edgeGain(distance: position - soloStart, frames: fadeIn, bend: clip.fadeInBend)
                        let outGain = edgeGain(distance: soloEnd - 1 - position, frames: fadeOut, bend: clip.fadeOutBend)
                        output[channel][frame] = sample(input[channel][frame]) * min(inGain, outGain)
                    }
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
            }

            guard outgoingOverlap > 0 else { continue }
            let next = try ClipReader(audio, clip: plan[index + 1], format: file.processingFormat)
            incomingReader = next
            for first in stride(from: 0, to: outgoingOverlap, by: capacity) {
                let count = min(capacity, outgoingOverlap - first)
                let left = try reader.read(count)
                let right = try next.read(count)
                for channel in audio.channels.indices {
                    for frame in 0..<count {
                        let position = first + frame
                        let progress = outgoingOverlap == 1 ? 0.5 : Float(position) / Float(outgoingOverlap - 1)
                        let outgoing = sample(left[channel][frame])
                        let incoming = sample(right[channel][frame])
                        output[channel][frame] = outgoing * (1 - progress) + incoming * progress
                    }
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
            }
        }
    }

    private static func writeMix(_ plan: [MixFrames], length: Int, to url: URL,
                                 meters: TrackLevelCollector?, processors: [UUID: TrackDJProcessor],
                                 floatingPoint: Bool, protectPeaks: Bool) throws {
        let file = try makeWaveFile(to: url, sampleRate: mixRate, channels: 2, floatingPoint: floatingPoint)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity),
              let output = buffer.floatChannelData else { throw AudioError.unsupportedFormat }
        let needsTrackBuffer = meters != nil || !processors.isEmpty
        let trackBuffer = needsTrackBuffer ? AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity) : nil
        let trackOutput = trackBuffer?.floatChannelData
        if needsTrackBuffer, trackOutput == nil { throw AudioError.unsupportedFormat }
        defer { withExtendedLifetime(trackBuffer) {} }

        let processorOrder = processors.keys.sorted { $0.uuidString < $1.uuidString }
        var pitchCache = PitchRenderCache(plan)
        var voices: [MixVoice] = []
        var nextVoice = 0
        var peakProtection = StereoPeakProtection(sampleRate: mixRate)
        let capacity = Int(blockCapacity)
        for first in stride(from: 0, to: length, by: capacity) {
            let end = min(length, first + capacity)
            let count = end - first
            for index in 0..<count {
                output[0][index] = 0
                output[1][index] = 0
            }

            voices.removeAll { $0.plan.end <= first }
            while nextVoice < plan.count, plan[nextVoice].position < end {
                let next = plan[nextVoice]
                nextVoice += 1
                if next.item.gain > 0 {
                    let pitched = try pitchCache.audio(for: next, format: format)
                    voices.append(try MixVoice(next, outputFormat: format, pitched: pitched))
                }
            }
            if let trackOutput {
                try mixStrips(voices, into: output, using: trackOutput, first: first, end: end,
                              meters: meters, processors: processors, processorOrder: processorOrder)
            } else {
                for voice in voices { try voice.accumulate(into: output, first: first, end: end) }
            }

            if protectPeaks { peakProtection.apply(to: output, frames: count) }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
    }

    private struct StereoPeakProtection {
        private let release: Float
        private var gain: Float = 1

        init(sampleRate: Double) {
            release = Float(1 - exp(-1 / (sampleRate * 0.05)))
        }

        mutating func apply(to output: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
            for index in 0..<frames {
                let left = output[0][index]
                let right = output[1][index]
                let peak = max(abs(left), abs(right))
                let allowed: Float = peak > 1 ? 1 / peak : 1
                gain = min(allowed, gain + (1 - gain) * release)
                output[0][index] = AudioIO.sample(left * gain)
                output[1][index] = AudioIO.sample(right * gain)
            }
        }
    }

    private static func mixStrips(_ voices: [MixVoice], into master: UnsafePointer<UnsafeMutablePointer<Float>>,
                                  using strip: UnsafePointer<UnsafeMutablePointer<Float>>, first: Int, end: Int,
                                  meters: TrackLevelCollector?, processors: [UUID: TrackDJProcessor],
                                  processorOrder: [UUID]) throws {
        var byTrack: [UUID: [MixVoice]] = [:]
        var order: [UUID] = []
        for voice in voices {
            if let trackID = voice.plan.item.trackID {
                if byTrack[trackID] == nil { order.append(trackID) }
                byTrack[trackID, default: []].append(voice)
            } else {
                try voice.accumulate(into: master, first: first, end: end)
            }
        }

        for trackID in processorOrder where byTrack[trackID] == nil && processors[trackID]?.hasTail == true {
            order.append(trackID)
        }
        let count = end - first
        for trackID in order {
            strip[0].update(repeating: 0, count: count)
            strip[1].update(repeating: 0, count: count)
            for voice in byTrack[trackID] ?? [] {
                try voice.accumulate(into: strip, first: first, end: end)
            }
            processors[trackID]?.process(strip, frames: count)
            if let meters {
                meters.addStrip(strip, to: master, trackID: trackID, first: first, end: end)
            } else {
                for index in 0..<count {
                    master[0][index] += strip[0][index]
                    master[1][index] += strip[1][index]
                }
            }
        }
    }

    private final class TrackLevelCollector {
        private let trackIDs: Set<UUID>
        private let totalFrames: Int
        private let framesPerWindow: Int
        private var history: [UUID: [TrackLevelEnvelope.Peak]] = [:]

        init(trackIDs: Set<UUID>, totalFrames: Int) {
            self.trackIDs = trackIDs
            self.totalFrames = totalFrames
            let windowBudget = 1_000_000
            let boundedWindow = (totalFrames * trackIDs.count + windowBudget - 1) / windowBudget
            framesPerWindow = max(Int(mixRate * 0.032), boundedWindow)
        }

        func envelopes() -> [UUID: TrackLevelEnvelope] {
            Dictionary(uniqueKeysWithValues: trackIDs.map { trackID in
                (trackID, TrackLevelEnvelope(sampleRate: mixRate, totalFrames: totalFrames,
                    framesPerWindow: framesPerWindow, peaks: history[trackID] ?? []))
            })
        }

        func addStrip(_ strip: UnsafePointer<UnsafeMutablePointer<Float>>,
                      to master: UnsafePointer<UnsafeMutablePointer<Float>>,
                      trackID: UUID, first: Int, end: Int) {
            var frame = first
            while frame < end {
                let window = frame / framesPerWindow
                let stop = min(end, (window + 1) * framesPerWindow)
                var leftPeak: Float = 0
                var rightPeak: Float = 0
                for index in (frame - first)..<(stop - first) {
                    let left = strip[0][index]
                    let right = strip[1][index]
                    leftPeak = max(leftPeak, abs(left))
                    rightPeak = max(rightPeak, abs(right))
                    master[0][index] += left
                    master[1][index] += right
                }
                if max(leftPeak, rightPeak) > 0.0001 {
                    Self.merge(.init(window: window, left: leftPeak, right: rightPeak),
                               into: &history[trackID, default: []])
                }
                frame = stop
            }
        }

        private static func merge(_ peak: TrackLevelEnvelope.Peak, into previous: inout [TrackLevelEnvelope.Peak]) {
            if let index = previous.indices.last, previous[index].window == peak.window {
                previous[index].left = max(previous[index].left, peak.left)
                previous[index].right = max(previous[index].right, peak.right)
            } else {
                previous.append(peak)
            }
        }
    }

    private struct ContinuousDelayLine {
        private var samples: [Float]
        private var index = 0

        init(frames: Int) {
            samples = Array(repeating: 0, count: max(1, frames))
        }

        var oldest: Float { samples[index] }

        func delayed(by frames: Float) -> Float {
            let bounded = min(Float(samples.count - 1), max(1, frames))
            let whole = Int(bounded)
            let fraction = bounded - Float(whole)
            let recent = (index + samples.count - whole) % samples.count
            let previous = recent > 0 ? recent - 1 : samples.count - 1
            return samples[recent] + fraction * (samples[previous] - samples[recent])
        }

        mutating func comb(_ input: Float, feedback: Float) -> Float {
            let delayed = oldest
            push(input + delayed * feedback)
            return delayed
        }

        mutating func allPass(_ input: Float) -> Float {
            let output = oldest - 0.5 * input
            push(input + 0.5 * output)
            return output
        }

        mutating func push(_ sample: Float) {
            samples[index] = sample
            index += 1
            if index == samples.count { index = 0 }
        }
    }

    private struct ContinuousFXParameters {
        let preset: ClipContinuousPreset
        let strength: Float
        let delayFrames: Int
        let feedback: Float
        let filterAlpha: Float
        let extraFilterAlpha: Float
        let phaseStep: Double
        let crushResolution: Float
        let crushHold: Int
        let drive: Float
        let driveOutputGain: Float

        init(settings: ClipContinuousSettings, beatLength: Double) {
            preset = settings.preset
            strength = Float(settings.strength)
            let beat = beatLength.isFinite && beatLength > 0 ? beatLength : 0.5
            let period = min(4, max(0.010, beat * settings.division.multiplier))
            delayFrames = Int((period * mixRate).rounded())

            switch preset {
            case .reverb: feedback = 0.36 + 0.48 * strength
            case .roomReverb: feedback = 0.29 + 0.32 * strength
            case .plateReverb: feedback = 0.47 + 0.46 * strength
            case .tapeEcho: feedback = 0.80 * strength
            default: feedback = 0.74 * strength
            }

            let cutoff: Double
            switch preset {
            case .highPass: cutoff = 42 * pow(125, settings.strength)
            case .bandPass: cutoff = 420 * pow(16, settings.strength)
            default: cutoff = 18_000 * pow(0.018, settings.strength)
            }
            filterAlpha = Self.alpha(cutoff)
            extraFilterAlpha = Self.alpha(cutoff * 0.39)

            let frequency: Double
            switch preset {
            case .tapeEcho: frequency = 0.53
            case .chorus: frequency = 0.79
            case .flanger: frequency = 0.27
            case .phaser: frequency = 0.43
            case .tremolo, .gate: frequency = 1 / period
            default: frequency = 0
            }
            phaseStep = frequency / mixRate
            crushResolution = pow(2, Float(15 - Int((strength * 13).rounded())))
            crushHold = 1 + Int((22 * strength * strength).rounded())
            drive = 1 + 15 * strength
            driveOutputGain = 1 / tanh(drive)
        }

        private static func alpha(_ cutoff: Double) -> Float {
            Float(1 - exp(-2 * Double.pi * cutoff / mixRate))
        }
    }

    private struct ContinuousFXChannel {
        private var delay: ContinuousDelayLine?
        private var reverb: [ContinuousDelayLine] = []
        private var diffusion: [ContinuousDelayLine] = []
        private var phaseStages: [Float] = []
        private var low: Float = 0
        private var extraLow: Float = 0
        private var lastPhaseOutput: Float = 0
        private var heldSample: Float = 0
        private var holdRemaining = 0

        init(_ parameters: ContinuousFXParameters, right: Bool) {
            switch parameters.preset {
            case .echo, .pingPong:
                delay = ContinuousDelayLine(frames: parameters.delayFrames)
            case .tapeEcho:
                delay = ContinuousDelayLine(frames: parameters.delayFrames + 40)
            case .chorus:
                delay = ContinuousDelayLine(frames: Int(0.028 * mixRate))
            case .flanger:
                delay = ContinuousDelayLine(frames: Int(0.009 * mixRate))
            case .phaser:
                phaseStages = Array(repeating: 0, count: 4)
            case .reverb, .roomReverb, .plateReverb:
                let spread = right ? 0.0011 : 0
                let combs: [Double]
                let allPasses: [Double]
                switch parameters.preset {
                case .roomReverb:
                    combs = [0.0107, 0.0149, 0.0197, 0.0241]
                    allPasses = [0.0021, 0.0011]
                case .plateReverb:
                    combs = [0.0323, 0.0379, 0.0463, 0.0577, 0.0613, 0.0691]
                    allPasses = [0.0083, 0.0043, 0.0013]
                default:
                    combs = [0.0297, 0.0371, 0.0411, 0.0437]
                    allPasses = [0.005, 0.0017]
                }
                reverb = combs.map { ContinuousDelayLine(frames: Int((($0 + spread) * mixRate).rounded())) }
                diffusion = allPasses.map { ContinuousDelayLine(frames: Int((($0 + 0.3 * spread) * mixRate).rounded())) }
            case .lowPass, .highPass, .bandPass, .tremolo, .gate, .bitCrusher, .overdrive:
                break
            }
        }

        var bounce: Float { delay?.oldest ?? 0 }

        mutating func writeBounce(_ input: Float) {
            delay?.push(input)
        }

        mutating func wetSample(_ input: Float, parameters p: ContinuousFXParameters, phase: Float) -> Float {
            switch p.preset {
            case .echo:
                return delay?.comb(input, feedback: p.feedback) ?? 0
            case .pingPong:
                return input // Cross-channel feedback is processed by the stereo voice.
            case .tapeEcho:
                let delayOffset = Float(p.delayFrames) + 16 * p.strength * sin(2 * .pi * phase)
                let delayed = delay?.delayed(by: delayOffset) ?? 0
                low += 0.42 * (delayed - low)
                let feedback = low * p.feedback
                delay?.push(input + feedback / (1 + 0.7 * abs(feedback)))
                return low
            case .reverb, .roomReverb, .plateReverb:
                var sample: Float = 0
                for index in reverb.indices { sample += reverb[index].comb(input, feedback: p.feedback) }
                sample /= Float(reverb.count)
                for index in diffusion.indices { sample = diffusion[index].allPass(sample) }
                return sample
            case .lowPass, .highPass, .bandPass:
                low += p.filterAlpha * (input - low)
                if p.preset == .bandPass {
                    extraLow += p.extraFilterAlpha * (low - extraLow)
                    return low - extraLow
                }
                return p.preset == .lowPass ? low : input - low
            case .chorus, .flanger:
                let wave = 0.5 + 0.5 * sin(2 * .pi * phase)
                let chorus = p.preset == .chorus
                let seconds = chorus ? 0.010 + 0.012 * p.strength * wave
                    : 0.00055 + 0.005 * p.strength * wave
                let delayed = delay?.delayed(by: Float(mixRate) * seconds) ?? 0
                delay?.push(input + (chorus ? 0 : delayed * 0.45 * p.strength))
                return chorus ? 0.32 * input + 0.68 * delayed : (input + delayed) * 0.5
            case .phaser:
                let coefficient = 0.49 + 0.34 * p.strength * sin(2 * .pi * phase)
                var sample = input + lastPhaseOutput * 0.31 * p.strength
                for index in phaseStages.indices {
                    let output = phaseStages[index] - coefficient * sample
                    phaseStages[index] = sample + coefficient * output
                    sample = output
                }
                lastPhaseOutput = sample
                return (input + sample) * 0.5
            case .tremolo:
                let modulation = 0.5 - 0.5 * cos(2 * .pi * phase)
                return input * (1 - p.strength * modulation)
            case .gate:
                // A short ramp at each gate edge prevents clicks on sustained material.
                let edge = min(phase, 0.52 - phase)
                let openness = min(1, max(0, edge * 28))
                return input * (1 - p.strength * (1 - openness))
            case .bitCrusher:
                if holdRemaining == 0 {
                    heldSample = (input * p.crushResolution).rounded() / p.crushResolution
                    holdRemaining = p.crushHold
                }
                holdRemaining -= 1
                return heldSample
            case .overdrive:
                return tanh(input * p.drive) * p.driveOutputGain
            }
        }
    }

    private final class ContinuousFXVoice {
        private let parameters: ContinuousFXParameters
        private let wet: Float
        private var phase = 0.0
        private var left: ContinuousFXChannel
        private var right: ContinuousFXChannel

        init?(_ effect: ClipContinuousEffect?) {
            guard let effect else { return nil }
            let settings = effect.settings.normalized
            guard settings.audible else { return nil }

            parameters = ContinuousFXParameters(settings: settings, beatLength: effect.beatLength)
            wet = Float(settings.wet)
            left = ContinuousFXChannel(parameters, right: false)
            right = ContinuousFXChannel(parameters, right: true)
        }

        func process(_ input: UnsafePointer<UnsafeMutablePointer<Float>>, count: Int) {
            let p = parameters
            let stereoSweep = p.preset == .tapeEcho || p.preset == .chorus || p.preset == .flanger || p.preset == .phaser
            for index in 0..<count {
                let dryLeft = input[0][index]
                let dryRight = input[1][index]
                let wetLeft: Float
                let wetRight: Float
                if p.preset == .pingPong {
                    wetLeft = right.bounce
                    wetRight = left.bounce
                    left.writeBounce((dryLeft + dryRight) * 0.5 + wetLeft * p.feedback)
                    right.writeBounce(wetRight * p.feedback)
                } else {
                    let currentPhase = Float(phase)
                    let rightPhase = stereoSweep ? currentPhase + 0.25 : currentPhase
                    wetLeft = left.wetSample(dryLeft, parameters: p, phase: currentPhase)
                    wetRight = right.wetSample(dryRight, parameters: p, phase: rightPhase)
                    phase += p.phaseStep
                    if phase >= 1 { phase -= 1 }
                }
                input[0][index] = dryLeft + wet * (wetLeft - dryLeft)
                input[1][index] = dryRight + wet * (wetRight - dryRight)
            }
        }
    }

    /// Stores only short repeated pitch renders. Voices still own their fades, processing and position.
    private struct PitchRenderCache {
        private static let maximumClipFrames = 192_000
        private var remainingFrames = 1_048_576  // Eight MiB of stereo Float samples.
        private var repeated: Set<Key> = []
        private var rendered: [Key: [[Float]]] = [:]

        private struct Key: Hashable {
            let audioID: UUID
            let additionalAudioIDs: [UUID]
            let start: Int
            let sourceLength: Int
            let rate: Double
            let headroom: Bool
            let firstBlockFrames: Int

            init?(_ clip: MixFrames) {
                guard clip.source.rate != 1, clip.source.preservePitch, clip.item.gain > 0,
                      clip.length <= PitchRenderCache.maximumClipFrames else { return nil }
                audioID = clip.item.audio.identity
                additionalAudioIDs = clip.item.additionalAudio.map(\.identity)
                start = clip.source.start
                sourceLength = clip.source.sourceLength
                rate = clip.source.rate
                headroom = clip.item.preserveHeadroom
                // Match the streaming block shape: the AU can emit different samples at other block boundaries.
                let capacity = Int(blockCapacity)
                firstBlockFrames = min(clip.length, capacity - clip.position % capacity)
            }
        }

        init(_ plan: [MixFrames]) {
            var seen: Set<Key> = []
            for clip in plan {
                if let key = Key(clip), !seen.insert(key).inserted { repeated.insert(key) }
            }
        }

        mutating func audio(for clip: MixFrames, format: AVAudioFormat) throws -> [[Float]]? {
            guard !repeated.isEmpty, let key = Key(clip), repeated.contains(key) else { return nil }
            if let cached = rendered[key] { return cached }
            guard remainingFrames >= clip.length else {
                repeated.remove(key)
                return nil
            }
            let reader = try ClipReader(clip.item.audio, clip: clip.source, format: format,
                                        preserveHeadroom: clip.item.preserveHeadroom,
                                        additionalAudio: clip.item.additionalAudio)
            var left = [Float](repeating: 0, count: clip.length)
            var right = [Float](repeating: 0, count: clip.length)
            var start = 0
            while start < clip.length {
                let capacity = start == 0 ? key.firstBlockFrames : Int(blockCapacity)
                let count = min(capacity, clip.length - start)
                let input = try reader.read(count)
                left.withUnsafeMutableBufferPointer { $0.baseAddress?.advanced(by: start).update(from: input[0], count: count) }
                right.withUnsafeMutableBufferPointer { $0.baseAddress?.advanced(by: start).update(from: input[1], count: count) }
                start += count
            }
            let audio = [left, right]
            rendered[key] = audio
            remainingFrames -= clip.length
            return audio
        }
    }

    private final class MixVoice {
        let plan: MixFrames
        private let reader: ClipReader
        private let gainEnvelope: ClipGainEnvelope?
        private let panEnvelope: ClipPanEnvelope?
        private let continuousFX: ContinuousFXVoice?
        private var envelopeBuffer: [Float] = []
        private var rendered = 0
        private var outVoice: OutVoice?

        init(_ plan: MixFrames, outputFormat: AVAudioFormat, pitched: [[Float]]?) throws {
            self.plan = plan
            self.reader = try ClipReader(plan.item.audio, clip: plan.source, format: outputFormat,
                                         preserveHeadroom: plan.item.preserveHeadroom, pitched: pitched,
                                         additionalAudio: plan.item.additionalAudio)
            let envelope = ClipGainEnvelope(plan.item.gainPoints)
            self.gainEnvelope = envelope.points.contains(where: { $0.decibels != 0 }) ? envelope : nil
            let balance = ClipPanEnvelope(plan.item.panPoints, basePan: plan.item.pan)
            self.panEnvelope = balance.isCentered ? nil : balance
            self.continuousFX = plan.item.gain > 0 ? ContinuousFXVoice(plan.item.continuousEffect) : nil
            if gainEnvelope != nil {
                envelopeBuffer = [Float](repeating: 1, count: Int(blockCapacity))
            }
        }

        func accumulate(into destination: UnsafePointer<UnsafeMutablePointer<Float>>, first: Int, end: Int) throws {
            let start = max(first, plan.position)
            let offset = start - first
            let count = min(end, plan.end) - start
            let dryCount = max(0, min(count, plan.length - rendered))
            if dryCount > 0 {
                let input = try reader.read(dryCount)
                continuousFX?.process(input, count: dryCount)
                accumulateDry(input, into: destination, offset: offset, count: dryCount)
            }
            if let out = plan.outEffect {
                let pieceStart = plan.position + rendered
                let tailStart = max(pieceStart, out.cutoff)
                let tailEnd = min(pieceStart + count, out.cutoff + out.length)
                if tailEnd > tailStart {
                    let voice = self.outVoice ?? OutVoice(out)
                    self.outVoice = voice
                    try voice.accumulate(into: destination, offset: offset + tailStart - pieceStart,
                                         start: tailStart - out.cutoff, count: tailEnd - tailStart,
                                         bridgeDryCut: out.cutoff == plan.dryEnd)
                }
            }
            rendered += count
        }

        private func accumulateDry(_ input: UnsafePointer<UnsafeMutablePointer<Float>>,
                                   into destination: UnsafePointer<UnsafeMutablePointer<Float>>,
                                   offset: Int, count: Int) {
            if gainEnvelope != nil || panEnvelope != nil {
                let step = plan.source.rate / mixRate
                let start = plan.item.clip.start + Double(rendered) * step
                gainEnvelope?.fillLinearGains(into: &envelopeBuffer, start: start, step: step, count: count)
                panEnvelope?.applyBalance(to: input, start: start, step: step, count: count)
            }
            let first = plan.position + rendered
            if let out = plan.outEffect, out.preset == .vinylBrake {
                let start = min(count, max(0, out.historyStart - first))
                addDry(input, into: destination, offset: offset, indices: 0..<start)
                if start < count {
                    addVinylBrake(input, into: destination, offset: offset, indices: start..<count, out: out)
                }
                return
            }

            addDry(input, into: destination, offset: offset, indices: 0..<count)
            guard let out = plan.outEffect else { return }
            let start = max(first, out.historyStart)
            let stop = min(first + count, out.cutoff)
            guard stop > start else { return }
            let voice = self.outVoice ?? OutVoice(out)
            self.outVoice = voice
            for frame in start..<stop {
                let index = frame - first
                let gain = plan.item.gain * timelineEnvelope(at: rendered + index)
                    * (gainEnvelope == nil ? 1 : envelopeBuffer[index])
                voice.capture(left: input[0][index] * gain, right: input[1][index] * gain,
                              at: frame - out.historyStart)
            }
        }

        private func addDry(_ input: UnsafePointer<UnsafeMutablePointer<Float>>,
                            into destination: UnsafePointer<UnsafeMutablePointer<Float>>,
                            offset: Int, indices: Range<Int>) {
            if gainEnvelope != nil {
                for index in indices {
                    let gain = plan.item.gain * timelineEnvelope(at: rendered + index) * envelopeBuffer[index]
                    destination[0][offset + index] += input[0][index] * gain
                    destination[1][offset + index] += input[1][index] * gain
                }
            } else if plan.timelineFades.isEmpty {
                for index in indices {
                    let gain = plan.item.gain * edgeEnvelope(at: rendered + index)
                    destination[0][offset + index] += input[0][index] * gain
                    destination[1][offset + index] += input[1][index] * gain
                }
            } else {
                for index in indices {
                    let gain = plan.item.gain * timelineEnvelope(at: rendered + index)
                    destination[0][offset + index] += input[0][index] * gain
                    destination[1][offset + index] += input[1][index] * gain
                }
            }
        }

        private func addVinylBrake(_ input: UnsafePointer<UnsafeMutablePointer<Float>>,
                                   into destination: UnsafePointer<UnsafeMutablePointer<Float>>,
                                   offset: Int, indices: Range<Int>, out: OutFrames) {
            let voice = self.outVoice ?? OutVoice(out)
            self.outVoice = voice
            let first = plan.position + rendered
            let dry = 1 - out.strength
            for index in indices {
                let left = input[0][index]
                let right = input[1][index]
                let wet = voice.brake(left: left, right: right, at: first + index - out.historyStart)
                let gain = plan.item.gain * timelineEnvelope(at: rendered + index)
                    * (gainEnvelope == nil ? 1 : envelopeBuffer[index])
                destination[0][offset + index] += (left * dry + wet.left * out.strength) * gain
                destination[1][offset + index] += (right * dry + wet.right * out.strength) * gain
            }
        }

        private func timelineEnvelope(at position: Int) -> Float {
            let frame = plan.position + position
            return plan.timelineFades.reduce(edgeEnvelope(at: position)) { gain, fade in
                min(gain, fade.gain(at: frame))
            }
        }

        private func edgeEnvelope(at position: Int) -> Float {
            let fadeIn = edgeGain(distance: position, frames: plan.fadeIn, bend: plan.source.fadeInBend)
            let fadeOut = edgeGain(distance: plan.length - 1 - position, frames: plan.fadeOut, bend: plan.source.fadeOutBend)
            return min(fadeIn, fadeOut)
        }
    }

    private final class OutVoice {
        private let plan: OutFrames
        private var left: [Float]
        private var right: [Float]
        private var remainingReverb: OfflineReverb?
        private let switchFrames: Int
        private let releaseFrames: Int

        init(_ plan: OutFrames) {
            self.plan = plan
            left = [Float](repeating: 0, count: plan.historyLength)
            right = left
            if let interval = plan.intervalFrames {
                let quarterInterval = max(2, interval / 4)
                switchFrames = min(240, quarterInterval)
                // Keep the final echo distinct, then taper the last few milliseconds to zero.
                // Reverb follows the selected length across its entire wet response.
                releaseFrames = plan.preset == .echoOut ? switchFrames : plan.length
            } else {
                switchFrames = 240
                releaseFrames = 6_000
            }
        }

        func capture(left: Float, right: Float, at offset: Int) {
            self.left[offset] = left
            self.right[offset] = right
        }

        func brake(left: Float, right: Float, at frame: Int) -> (left: Float, right: Float) {
            guard plan.historyLength > 1 else { return (0, 0) }
            capture(left: left, right: right, at: frame)
            let progress = Double(frame) / Double(plan.historyLength - 1)
            // Integrate playback speed (1 - progress) so position and pitch both slow continuously.
            let readFrame = Double(frame) * (1 - 0.5 * progress)
            let base = Int(readFrame)
            let next = min(base + 1, frame)
            let fraction = Float(readFrame - Double(base))
            let remaining = Float(min(1, (1 - progress) * 4))
            let gain = remaining * remaining * (3 - 2 * remaining)
            return ((self.left[base] + (self.left[next] - self.left[base]) * fraction) * gain,
                    (self.right[base] + (self.right[next] - self.right[base]) * fraction) * gain)
        }

        func accumulate(into destination: UnsafePointer<UnsafeMutablePointer<Float>>, offset: Int,
                        start: Int, count: Int, bridgeDryCut: Bool) throws {
            switch plan.preset {
            case .echoOut:
                for index in 0..<count {
                    let frame = start + index
                    let repeatIndex = frame / plan.historyLength
                    let sourceIndex = frame % plan.historyLength
                    let feedback = pow(Float(0.52), Float(repeatIndex + 1))
                    add(left[sourceIndex] * feedback, right[sourceIndex] * feedback,
                        into: destination, index: offset + index, frame: frame, bridgeDryCut: bridgeDryCut)
                }
            case .reverbOut:
                let reverb = try remainingReverb ?? OfflineReverb(left: left, right: right)
                remainingReverb = reverb
                let wet = try reverb.read(count)
                for index in 0..<count {
                    add(wet[0][index] * 0.75, wet[1][index] * 0.75,
                        into: destination, index: offset + index, frame: start + index, bridgeDryCut: bridgeDryCut)
                }
            case .vinylBrake:
                break
            }
        }

        private func add(_ wetLeft: Float, _ wetRight: Float,
                         into destination: UnsafePointer<UnsafeMutablePointer<Float>>, index: Int,
                         frame: Int, bridgeDryCut: Bool) {
            let attack = edgeGain(distance: frame, frames: switchFrames)
            let release = edgeGain(distance: plan.length - 1 - frame, frames: releaseFrames)
            let wet = attack * release
            // Bridge the discontinuity after a dry cut without changing pre-cutoff samples.
            let bridge = bridgeDryCut ? 1 - attack : 0
            destination[0][index] += (wetLeft * wet + left[plan.historyLength - 1] * bridge) * plan.strength
            destination[1][index] += (wetRight * wet + right[plan.historyLength - 1] * bridge) * plan.strength
        }
    }

    private final class OfflineReverb {
        private let engine = AVAudioEngine()
        private let buffer: AVAudioPCMBuffer

        init(left: [Float], right: [Float]) throws {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity) else {
                throw AudioError.unsupportedFormat
            }
            self.buffer = buffer
            let history = [left, right]
            var position = 0
            let source = AVAudioSourceNode(format: format) { isSilence, _, frames, list in
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                for (channel, audio) in buffers.enumerated() {
                    guard let destination = audio.mData?.assumingMemoryBound(to: Float.self) else { return -50 }
                    for index in 0..<Int(frames) {
                        let frame = position + index
                        destination[index] = frame < left.count ? history[channel][frame] : 0
                    }
                }
                isSilence.pointee = ObjCBool(position >= left.count)
                position += Int(frames)
                return noErr
            }
            let reverb = AVAudioUnitReverb()
            reverb.loadFactoryPreset(.mediumHall)
            reverb.wetDryMix = 100
            engine.attach(source)
            engine.attach(reverb)
            engine.connect(source, to: reverb, format: format)
            engine.connect(reverb, to: engine.mainMixerNode, format: format)
            do {
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: blockCapacity)
                try engine.start()
                // The end of this preroll lands exactly on the dry clip's cutoff.
                var pending = left.count
                while pending > 0 {
                    let count = min(pending, Int(blockCapacity))
                    _ = try read(count)
                    pending -= count
                }
            } catch {
                engine.stop()
                throw error
            }
        }

        deinit { engine.stop() }

        func read(_ count: Int) throws -> UnsafePointer<UnsafeMutablePointer<Float>> {
            let frames = AVAudioFrameCount(count)
            for _ in 0..<6 {
                let status = try engine.renderOffline(frames, to: buffer)
                if status == .success, buffer.frameLength == frames, let samples = buffer.floatChannelData {
                    return samples
                }
                if status != .cannotDoInCurrentContext { break }
            }
            throw AudioError.cannotWrite("無法離線運算 Reverb Out 尾音")
        }
    }

    private struct ClipSamples: Sendable {
        let channels: [[Float]]
        let additionalChannels: [[[Float]]]
        let targetChannels: Int
        let start: Int
        let length: Int
        let preserveHeadroom: Bool

        func value(channel: Int, offset: Int) -> Float {
            guard offset < length else { return 0 }
            let frame = start + offset
            let channelIndex = min(channel, channels.count - 1)
            let input = channels[channelIndex][frame]
            if !additionalChannels.isEmpty {
                // Sum a shared FX input at read time without copying whole stem files.
                var mixed = input.isFinite ? input : 0
                for stem in additionalChannels {
                    let sample = stem[channelIndex][frame]
                    if sample.isFinite { mixed += sample }
                }
                return preserveHeadroom ? (mixed.isFinite ? mixed : 0) : sample(mixed)
            }
            let value = preserveHeadroom ? (input.isFinite ? input : 0) : sample(input)
            guard targetChannels == 2, channels.count > 2 else { return value }
            var surround: Float = 0
            for extra in channels.dropFirst(2) { surround += sample(extra[frame]) }
            surround *= 0.7 / Float(channels.count - 2)
            return value + surround
        }

        func fill(_ destination: UnsafePointer<UnsafeMutablePointer<Float>>, at start: Int, count: Int) {
            for channel in 0..<targetChannels {
                for index in 0..<count { destination[channel][index] = value(channel: channel, offset: start + index) }
            }
        }
    }

    // Each reader owns at most a few audio blocks and advances through the clip in timeline order.
    private final class ClipReader {
        private let samples: ClipSamples
        private let buffer: AVAudioPCMBuffer
        private var inputPosition = 0
        private var convertedPosition = 0
        private var converter: AVAudioConverter?
        private var converterInput: AVAudioPCMBuffer?
        private var converterOutput: AVAudioPCMBuffer?
        private var offlinePitch: OfflinePitch?
        private let pitched: [[Float]]?

        init(_ audio: SongAudio, clip: ClipFrames, format: AVAudioFormat, preserveHeadroom: Bool = false,
             pitched: [[Float]]? = nil, additionalAudio: [SongAudio] = []) throws {
            let channelCount = Int(format.channelCount)
            samples = ClipSamples(channels: audio.channels, additionalChannels: additionalAudio.map(\.channels),
                                  targetChannels: channelCount,
                                  start: clip.start, length: clip.sourceLength, preserveHeadroom: preserveHeadroom)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockCapacity) else {
                throw AudioError.unsupportedFormat
            }
            self.buffer = buffer
            self.pitched = pitched
            if pitched != nil { return }
            if clip.rate != 1, clip.preservePitch {
                offlinePitch = try OfflinePitch(samples: samples, sampleRate: audio.sampleRate,
                                                format: format, rate: clip.rate)
                return
            }

            // Changing the input clock before sample-rate conversion produces varispeed pitch.
            let inputRate = audio.sampleRate * clip.rate
            guard inputRate != format.sampleRate else { return }
            guard let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: format.channelCount),
                  let converter = AVAudioConverter(from: sourceFormat, to: format),
                  let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 2_048),
                  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024) else {
                throw AudioError.unsupportedFormat
            }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            self.converter = converter
            converterInput = input
            converterOutput = output
        }

        func read(_ count: Int) throws -> UnsafePointer<UnsafeMutablePointer<Float>> {
            guard count > 0, count <= Int(buffer.frameCapacity), let output = buffer.floatChannelData else {
                throw AudioError.unsupportedFormat
            }
            if let pitched {
                for channel in pitched.indices {
                    pitched[channel].withUnsafeBufferPointer {
                        if let start = $0.baseAddress {
                            output[channel].update(from: start + inputPosition, count: count)
                        }
                    }
                }
                inputPosition += count
            } else if let offlinePitch {
                try offlinePitch.render(count, into: buffer)
            } else if let converter, let input = converterInput, let converted = converterOutput,
                      let convertedData = converted.floatChannelData {
                var filled = 0
                while filled < count {
                    if convertedPosition >= Int(converted.frameLength) {
                        let status = try convertChunk(converter, input: input, output: converted)
                        convertedPosition = 0
                        if status == .endOfStream, converted.frameLength == 0 { break }
                        guard converted.frameLength > 0 else { throw AudioError.unsupportedFormat }
                    }
                    let take = min(count - filled, Int(converted.frameLength) - convertedPosition)
                    for channel in 0..<samples.targetChannels {
                        for index in 0..<take {
                            output[channel][filled + index] = sample(convertedData[channel][convertedPosition + index])
                        }
                    }
                    filled += take
                    convertedPosition += take
                }
                // The planned duration can round one sample beyond the converted stream.
                for channel in 0..<samples.targetChannels {
                    for index in filled..<count { output[channel][index] = 0 }
                }
            } else {
                samples.fill(output, at: inputPosition, count: count)
                inputPosition += count
            }
            buffer.frameLength = AVAudioFrameCount(count)
            return output
        }

        private func convertChunk(_ converter: AVAudioConverter, input: AVAudioPCMBuffer,
                                  output: AVAudioPCMBuffer) throws -> AVAudioConverterOutputStatus {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { packets, inputStatus in
                let count = min(Int(packets), Int(input.frameCapacity), self.samples.length - self.inputPosition)
                guard count > 0, let inputAudio = input.floatChannelData else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                self.samples.fill(inputAudio, at: self.inputPosition, count: count)
                input.frameLength = AVAudioFrameCount(count)
                self.inputPosition += count
                inputStatus.pointee = .haveData
                return input
            }
            if let error { throw error }
            if status == .error { throw AudioError.unsupportedFormat }
            return status
        }
    }

    private final class OfflinePitch {
        private let engine = AVAudioEngine()

        init(samples: ClipSamples, sampleRate: Double, format: AVAudioFormat, rate: Double) throws {
            guard (1...2).contains(format.channelCount),
                  let native = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: format.channelCount) else {
                throw AudioError.cannotPreservePitch
            }
            var position = 0
            let source = AVAudioSourceNode(format: native) { isSilence, _, frames, list in
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                for (channel, buffer) in buffers.enumerated() {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return -50 }
                    for index in 0..<Int(frames) { data[index] = samples.value(channel: channel, offset: position + index) }
                }
                position += Int(frames)
                isSilence.pointee = false
                return noErr
            }
            let pitch = AVAudioUnitTimePitch()
            pitch.rate = Float(rate)
            pitch.pitch = 0
            pitch.overlap = 12
            engine.attach(source)
            engine.attach(pitch)
            engine.connect(source, to: pitch, format: native)
            engine.connect(pitch, to: engine.mainMixerNode, format: native)
            do {
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: blockCapacity)
                try engine.start()
            } catch {
                throw AudioError.cannotPreservePitch
            }
        }

        deinit { engine.stop() }

        func render(_ count: Int, into buffer: AVAudioPCMBuffer) throws {
            // Source samples beyond the clip are zero so the unit can finish the last analysis block.
            for _ in 0..<6 {
                let status = try engine.renderOffline(AVAudioFrameCount(count), to: buffer)
                if status == .success, buffer.frameLength == AVAudioFrameCount(count) { return }
                if status != .cannotDoInCurrentContext { break }
            }
            throw AudioError.cannotPreservePitch
        }
    }

    private static func boundaryFade(requested: Int, overlap: Int, automatic: Int, soloLength: Int) -> Int {
        // The overlap already fades these two edges. A second envelope would lower the splice twice.
        guard overlap == 0 else { return 0 }
        return min(soloLength, requested == 0 ? min(automatic, soloLength / 2) : requested)
    }

    private static func edgeGain(distance: Int, frames: Int, bend: Float = 0) -> Float {
        guard distance < frames else { return 1 }
        guard frames > 1 else { return 0 }
        let progress = Float(distance) / Float(frames - 1)
        return FadeCurve.ramp(progress, bend: bend)
    }

    private static func sample(_ value: Float) -> Float {
        value.isFinite ? min(1, max(-1, value)) : 0
    }
}
