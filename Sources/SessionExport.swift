import AVFoundation
import Darwin
import Foundation

enum ExportSampleRate: Int, CaseIterable, Identifiable, Sendable {
    case hz44100 = 44_100
    case hz48000 = 48_000
    case hz96000 = 96_000

    var id: Int { rawValue }
    var label: String { self == .hz44100 ? "44.1 kHz" : "\(rawValue / 1000) kHz" }
}

enum ExportBitDepth: Int, CaseIterable, Identifiable, Sendable {
    case pcm16 = 16
    case pcm24 = 24
    case float32 = 32

    var id: Int { rawValue }
    var label: String { self == .float32 ? "32-bit float" : "\(rawValue)-bit PCM" }
}

enum ExportChannels: Int, CaseIterable, Identifiable, Sendable {
    case mono = 1
    case stereo = 2

    var id: Int { rawValue }
}

enum ExportTimeRange: String, CaseIterable, Identifiable, Sendable {
    case session, selection
    var id: String { rawValue }
}

enum ExportCompletionAction: String, CaseIterable, Identifiable, Sendable {
    case none, reveal, open
    var id: String { rawValue }
}

struct SessionExportOptions: Sendable {
    var filename: String
    var directory: String
    var format: SessionExportFormat
    var sampleRate: ExportSampleRate = .hz48000
    var bitDepth: ExportBitDepth = .pcm24
    var channels: ExportChannels = .stereo
    var timeRange: ExportTimeRange = .session
    var includeMarkers = false
    var includeMetadata = false
    var completionAction: ExportCompletionAction = .none

    var outputURL: URL? {
        let folder = (directory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        var name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (name as NSString).pathExtension.lowercased()
        if SessionExportFormat(rawValue: ext) != nil { name = (name as NSString).deletingPathExtension }
        guard folder.hasPrefix("/"), !folder.contains("\0"), !name.isEmpty, name != ".", name != "..",
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil,
              (name + "." + format.rawValue).utf8.count <= 255 else { return nil }
        return URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
            .appendingPathComponent(name + "." + format.rawValue)
    }
}

struct ExportMarker: Sendable {
    let time: Double
    let title: String
}

enum SessionExport {
    private static let blockSize: AVAudioFrameCount = 8192

    private enum ExportError: LocalizedError {
        case invalidAudio
        case emptyRange
        case failedConversion
        case invalidMetadata
        case destinationExists
        case publishing(String)

        var errorDescription: String? {
            switch self {
            case .invalidAudio: return "無法讀取匯出用的混音檔。"
            case .emptyRange: return "所選匯出範圍沒有可寫入的音訊。"
            case .failedConversion: return "無法依指定的取樣率與聲道完成匯出。"
            case .invalidMetadata: return "無法寫入音檔標記或描述資料。"
            case .destinationExists: return "匯出期間出現同名檔案。請另取檔名，或再匯出並確認取代。"
            case .publishing(let detail): return "無法儲存匯出檔。\(detail)"
            }
        }
    }

    /// Finalizes a complete mix without running track or master effects again.
    static func write(mix: URL, to destination: URL, options: SessionExportOptions,
                      range: Range<Double>?, markers: [ExportMarker], replaceExisting: Bool = false) throws -> Double {
        let manager = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".beatblocks-export-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let mediaStaging: URL
        #if BEATBLOCKS_MAC_APP_STORE
        if options.format == .mp3 {
            // The bundled LAME process inherits the static sandbox, not the selected-folder grant.
            mediaStaging = manager.temporaryDirectory.appendingPathComponent("BeatBlocks-Encode-\(UUID().uuidString)")
            try manager.createDirectory(at: mediaStaging, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        } else {
            mediaStaging = staging
        }
        #else
        mediaStaging = staging
        #endif
        defer { if mediaStaging != staging { try? manager.removeItem(at: mediaStaging) } }

        let sampleRate = options.format == .wav ? options.sampleRate : .hz48000
        let bits = options.format == .wav ? options.bitDepth : .pcm24
        let channels = options.format == .wav ? options.channels : .stereo
        let wave = mediaStaging.appendingPathComponent("mix.wav")
        let length = try encodeWave(from: mix, to: wave, range: range,
                                    sampleRate: sampleRate, bits: bits, channels: channels)
        let start = range?.lowerBound ?? 0
        let relative = options.includeMarkers ? markers.compactMap { marker -> ExportMarker? in
            let time = marker.time - start
            guard time.isFinite, time >= -0.000_000_001, time < length else { return nil }
            return ExportMarker(time: max(0, time), title: marker.title)
        }.sorted { $0.time < $1.time } : []
        let title = options.includeMetadata ? destination.deletingPathExtension().lastPathComponent : nil

        let final: URL
        switch options.format {
        case .wav:
            if !relative.isEmpty || title != nil {
                try addWaveMetadata(wave, markers: relative, sampleRate: sampleRate.rawValue,
                                    frameCount: Int((length * Double(sampleRate.rawValue)).rounded()), title: title)
            }
            final = wave
        case .mp3:
            let encoded = mediaStaging.appendingPathComponent("mix.mp3")
            try MP3Export.convert(sourceWAV: wave, to: encoded)
            if !relative.isEmpty || title != nil {
                let tagged = mediaStaging.appendingPathComponent("tagged.mp3")
                try writeMP3Metadata(from: encoded, to: tagged, markers: relative, duration: length, title: title)
                final = tagged
            } else {
                final = encoded
            }
        }
        if mediaStaging != staging {
            let outgoing = staging.appendingPathComponent(final.lastPathComponent)
            try manager.copyItem(at: final, to: outgoing)
            try publish(outgoing, to: destination, replacing: replaceExisting)
        } else {
            try publish(final, to: destination, replacing: replaceExisting)
        }
        return length
    }

    private static func encodeWave(from source: URL, to destination: URL, range: Range<Double>?,
                                   sampleRate: ExportSampleRate, bits: ExportBitDepth,
                                   channels: ExportChannels) throws -> Double {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let inputRate = input.processingFormat.sampleRate
        let inputLength = input.length
        guard inputRate.isFinite, inputRate > 0, inputLength > 0,
              (1...2).contains(input.processingFormat.channelCount) else { throw ExportError.invalidAudio }
        let duration = Double(inputLength) / inputRate
        let start = range?.lowerBound ?? 0
        let end = min(range?.upperBound ?? duration, duration)
        guard start.isFinite, end.isFinite, start >= 0, end > start else { throw ExportError.emptyRange }
        let firstFrame = min(inputLength, AVAudioFramePosition((start * inputRate).rounded()))
        let lastFrame = min(inputLength, AVAudioFramePosition((end * inputRate).rounded()))
        let inputFrames = lastFrame - firstFrame
        let outputRate = Double(sampleRate.rawValue)
        let frames = AVAudioFramePosition((Double(inputFrames) * outputRate / inputRate).rounded())
        guard frames > 0 else { throw ExportError.emptyRange }
        let inputStream = input.fileFormat.streamDescription.pointee
        let inputIsFloat = inputStream.mFormatFlags & kLinearPCMFormatFlagIsFloat != 0
        if range == nil, source.pathExtension.lowercased() == "wav", input.fileFormat.sampleRate == outputRate,
           input.fileFormat.channelCount == AVAudioChannelCount(channels.rawValue),
           inputStream.mBitsPerChannel == UInt32(bits.rawValue), inputIsFloat == (bits == .float32),
           inputStream.mFormatID == kAudioFormatLinearPCM {
            try FileManager.default.copyItem(at: source, to: destination)
            return duration
        }

        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: outputRate,
                                      AVNumberOfChannelsKey: channels.rawValue, AVLinearPCMBitDepthKey: bits.rawValue,
                                      AVLinearPCMIsFloatKey: bits == .float32, AVLinearPCMIsBigEndianKey: false,
                                      AVLinearPCMIsNonInterleaved: false]
        let output = try AVAudioFile(forWriting: destination, settings: settings,
                                      commonFormat: .pcmFormatFloat32, interleaved: false)
        input.framePosition = firstFrame
        let reader = try WaveReader(file: input, channels: AVAudioChannelCount(channels.rawValue), frames: inputFrames)
        if inputRate == outputRate {
            while reader.remaining > 0 {
                guard let buffer = try reader.read(blockSize) else { throw ExportError.failedConversion }
                try output.write(from: buffer)
            }
        } else {
            try resample(reader, to: output, frames: frames)
        }
        return Double(frames) / outputRate
    }

    private final class WaveReader {
        let file: AVAudioFile
        let format: AVAudioFormat
        private let input: AVAudioPCMBuffer
        private let work: AVAudioPCMBuffer
        private(set) var remaining: AVAudioFramePosition

        init(file: AVAudioFile, channels: AVAudioChannelCount, frames: AVAudioFramePosition) throws {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: channels),
                  let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockSize),
                  let work = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockSize) else {
                throw ExportError.failedConversion
            }
            self.file = file
            self.format = format
            self.input = input
            self.work = work
            self.remaining = frames
        }

        func read(_ capacity: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
            let count = AVAudioFrameCount(min(AVAudioFramePosition(min(capacity, blockSize)), remaining))
            if count == 0 { return nil }
            try file.read(into: input, frameCount: count)
            guard input.frameLength == count else { throw ExportError.failedConversion }
            remaining -= AVAudioFramePosition(count)
            if input.format.channelCount == format.channelCount { return input }
            guard let src = input.floatChannelData, let dst = work.floatChannelData else {
                throw ExportError.failedConversion
            }
            for index in 0..<Int(count) {
                if format.channelCount == 1 {
                    dst[0][index] = (src[0][index] + src[1][index]) * 0.5
                } else {
                    dst[0][index] = src[0][index]
                    dst[1][index] = src[0][index]
                }
            }
            work.frameLength = count
            return work
        }
    }

    private static func resample(_ reader: WaveReader, to output: AVAudioFile,
                                 frames: AVAudioFramePosition) throws {
        guard let converter = AVAudioConverter(from: reader.format, to: output.processingFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: blockSize) else {
            throw ExportError.failedConversion
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        var written: AVAudioFramePosition = 0
        var readError: Error?
        while written < frames {
            buffer.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { requested, inputStatus in
                do {
                    if let input = try reader.read(requested) {
                        inputStatus.pointee = .haveData
                        return input
                    }
                } catch { readError = error }
                inputStatus.pointee = .endOfStream
                return nil
            }
            if let failure = readError { throw failure }
            if let failure = error { throw failure }
            guard status != .error else { throw ExportError.failedConversion }
            if buffer.frameLength > 0 {
                buffer.frameLength = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameLength), frames - written))
                try output.write(from: buffer)
                written += AVAudioFramePosition(buffer.frameLength)
            } else if status == .endOfStream {
                break
            } else {
                throw ExportError.failedConversion
            }
        }
        // Independent frame clocks can round a window one output sample differently.
        if written + 1 == frames, let samples = buffer.floatChannelData {
            for channel in 0..<Int(output.processingFormat.channelCount) { samples[channel][0] = 0 }
            buffer.frameLength = 1
            try output.write(from: buffer)
        } else if written != frames {
            throw ExportError.failedConversion
        }
    }

    private static func addWaveMetadata(_ wave: URL, markers: [ExportMarker], sampleRate: Int,
                                        frameCount: Int, title: String?) throws {
        let handle = try FileHandle(forUpdating: wave)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header.prefix(4).elementsEqual("RIFF".utf8), header.suffix(4).elementsEqual("WAVE".utf8) else {
            throw ExportError.invalidMetadata
        }
        var cuePoints = Data()
        var labels = Data("adtl".utf8)
        var count: UInt32 = 0
        for marker in markers {
            let frame = Int((marker.time * Double(sampleRate)).rounded())
            guard (0..<frameCount).contains(frame) else { continue }
            count += 1
            appendLE(count, to: &cuePoints)
            appendLE(UInt32(frame), to: &cuePoints)
            cuePoints.append(contentsOf: "data".utf8)
            appendLE(0, to: &cuePoints)
            appendLE(0, to: &cuePoints)
            appendLE(UInt32(frame), to: &cuePoints)
            var label = Data()
            appendLE(count, to: &label)
            label.append(terminatedUTF8(marker.title))
            labels.append(riffChunk("labl", label))
        }
        var added = Data()
        if count > 0 {
            var cue = Data()
            appendLE(count, to: &cue)
            cue.append(cuePoints)
            added.append(riffChunk("cue ", cue))
            added.append(riffChunk("LIST", labels))
        }
        if let title {
            var info = Data("INFO".utf8)
            info.append(riffChunk("INAM", terminatedUTF8(title)))
            info.append(riffChunk("ISFT", terminatedUTF8("BeatBlocks Studio")))
            added.append(riffChunk("LIST", info))
        }
        if added.isEmpty { return }
        let size = try handle.seekToEnd()
        if size % 2 != 0 { added.insert(0, at: 0) }
        guard size + UInt64(added.count) - 8 <= UInt64(UInt32.max) else { throw ExportError.invalidMetadata }
        try handle.write(contentsOf: added)
        var riffSize = Data()
        appendLE(UInt32(size + UInt64(added.count) - 8), to: &riffSize)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: riffSize)
    }

    private static func terminatedUTF8(_ text: String) -> Data {
        Data(text.replacingOccurrences(of: "\0", with: "").utf8) + Data([0])
    }

    private static func riffChunk(_ tag: String, _ body: Data) -> Data {
        var chunk = Data(tag.utf8)
        appendLE(UInt32(body.count), to: &chunk)
        chunk.append(body)
        if body.count % 2 != 0 { chunk.append(0) }
        return chunk
    }

    private static func appendLE(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        data.append(Data(bytes: &little, count: 4))
    }

    private static func appendBE(_ value: UInt32, to data: inout Data) {
        var big = value.bigEndian
        data.append(Data(bytes: &big, count: 4))
    }

    private static func writeMP3Metadata(from source: URL, to destination: URL, markers: [ExportMarker],
                                         duration: Double, title: String?) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let original = try input.read(upToCount: 10) ?? Data()
        var audioStart: UInt64 = 0
        if original.count == 10, original.prefix(3).elementsEqual("ID3".utf8) {
            let tagSize = original[6...9].reduce(UInt64(0)) { ($0 << 7) | UInt64($1 & 0x7f) }
            audioStart = 10 + tagSize + (original[3] == 4 && original[5] & 0x10 != 0 ? 10 : 0)
        }
        guard audioStart < size else { throw ExportError.invalidMetadata }

        var metadata = Data()
        if let title {
            metadata.append(id3Text("TIT2", title))
            metadata.append(id3Text("TSSE", "BeatBlocks Studio"))
        }
        var chapters: [(time: UInt32, title: String)] = []
        let end = UInt32(min(Double(UInt32.max), (duration * 1000).rounded()))
        for marker in markers {
            let time = UInt32(min(Double(UInt32.max), (marker.time * 1000).rounded()))
            guard time < end else { continue }
            if chapters.last?.time == time {
                chapters[chapters.count - 1].title += " / " + marker.title
            } else {
                chapters.append((time, marker.title))
            }
        }
        for index in chapters.indices {
            var body = terminatedUTF8("bb-\(index)")
            appendBE(chapters[index].time, to: &body)
            appendBE(index + 1 < chapters.count ? chapters[index + 1].time : end, to: &body)
            appendBE(.max, to: &body)
            appendBE(.max, to: &body)
            body.append(id3Text("TIT2", chapters[index].title))
            metadata.append(id3Frame("CHAP", body))
        }
        if (1...255).contains(chapters.count) {
            var toc = terminatedUTF8("bb-toc")
            toc.append(contentsOf: [0x03, UInt8(chapters.count)])
            for index in chapters.indices { toc.append(terminatedUTF8("bb-\(index)")) }
            metadata.append(id3Frame("CTOC", toc))
        }
        guard metadata.count < 1 << 28 else { throw ExportError.invalidMetadata }
        var header = Data([0x49, 0x44, 0x33, 3, 0, 0])
        for shift in [21, 14, 7, 0] { header.append(UInt8((metadata.count >> shift) & 0x7f)) }
        header.append(metadata)
        try header.write(to: destination)

        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        _ = try output.seekToEnd()
        try input.seek(toOffset: audioStart)
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty { try output.write(contentsOf: chunk) }
    }

    private static func id3Text(_ tag: String, _ text: String) -> Data {
        id3Frame(tag, Data([1]) + (text.replacingOccurrences(of: "\0", with: "").data(using: .utf16) ?? Data()))
    }

    private static func id3Frame(_ tag: String, _ body: Data) -> Data {
        var frame = Data(tag.utf8)
        appendBE(UInt32(body.count), to: &frame)
        frame.append(contentsOf: [0, 0])
        frame.append(body)
        return frame
    }

    private static func publish(_ source: URL, to destination: URL, replacing: Bool) throws {
        let code = source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return EINVAL }
                let result = replacing ? Darwin.rename(from, to) : Darwin.renamex_np(from, to, UInt32(RENAME_EXCL))
                return result == 0 ? 0 : errno
            }
        }
        if code == EEXIST { throw ExportError.destinationExists }
        if code != 0 { throw ExportError.publishing(String(cString: strerror(code))) }
    }
}
