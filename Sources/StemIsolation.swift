import AppKit
import AVFoundation
import Darwin
import Foundation
import Security

enum StemPart: String, CaseIterable, Codable, Hashable, Sendable {
    case vocals, melody, bass, drums

    fileprivate var serverName: String {
        self == .melody ? "other" : rawValue
    }
}

struct StemIsolationProgress: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case reading, loadingCached, startingEngine, submitting, queued, analyzing
        case separating, reconstructing, writing, processing, saving(StemPart), validating
    }

    let stage: Stage
    var fraction: Double? = nil

    var stageText: String {
        switch stage {
        case .reading: return "讀取原始音檔"
        case .loadingCached: return "讀取已分離的音軌"
        case .startingEngine: return "啟動分軌引擎"
        case .submitting: return "將音訊交給本機分軌引擎"
        case .queued: return "等待分軌"
        case .analyzing: return "分析音訊"
        case .separating: return "分離四聲部"
        case .reconstructing: return "重建聲部音訊"
        case .writing: return "輸出分軌"
        case .processing: return "分軌引擎處理中"
        case .saving(let part):
            switch part {
            case .vocals: return "儲存人聲"
            case .melody: return "儲存旋律"
            case .bass: return "儲存低音"
            case .drums: return "儲存鼓"
            }
        case .validating: return "核對四個分軌"
        }
    }
}

struct StemPreparationProgress: Equatable, Sendable {
    let sourceID: UUID
    let sourceName: String
    let update: StemIsolationProgress

    var stageText: String { update.stageText }
    var fraction: Double? { update.fraction }
}

enum StemIsolationService {
    private static let modelRate = 44_100

    private enum Failure: LocalizedError {
        case unavailable, untrusted, missingModel, invalidAudio, tooLong, startup, timeout, failed, invalidResult

        var errorDescription: String? {
            switch self {
            case .unavailable: return "找不到本機分軌引擎。請重新安裝完整的 BeatBlocks Studio。"
            case .untrusted: return "無法驗證 Stemd 分軌引擎的簽章。請重新安裝完整的 BeatBlocks Studio。"
            case .missingModel: return "找不到四聲部分離模型。請重新安裝完整的 BeatBlocks Studio。"
            case .invalidAudio: return "四軌分離支援 8–192 kHz 的單聲道或立體聲音檔。"
            case .tooLong: return "本機分軌支援 10 分鐘以內的音檔。"
            case .startup: return "本機分軌引擎啟動失敗。請重新開啟 BeatBlocks Studio 後再試。"
            case .timeout: return "本機四軌分離逾時，請重試或改用較短的音檔。"
            case .failed: return "本機分軌失敗。請確認磁碟空間與音檔，再重試。"
            case .invalidResult: return "分離結果缺少音軌，或音軌長度無法與原曲對齊。"
            }
        }
    }

    #if !BEATBLOCKS_LITE
    private struct Health: Decodable {
        let model: String
        let max_track_seconds: Double
        let output_sample_rates: [Int]
        let parts: [String]
    }

    private struct Job: Decodable {
        struct Progress: Decodable {
            let stage: String
            let fraction: Double?

            var reported: StemIsolationProgress {
                let progress = fraction.flatMap { (0...1).contains($0) ? $0 : nil }
                switch stage {
                case "queued": return StemIsolationProgress(stage: .queued)
                case "analysing", "analyzing": return StemIsolationProgress(stage: .analyzing, fraction: progress)
                case "separating": return StemIsolationProgress(stage: .separating, fraction: progress)
                case "reconstructing": return StemIsolationProgress(stage: .reconstructing, fraction: progress)
                case "writing": return StemIsolationProgress(stage: .writing, fraction: progress)
                default: return StemIsolationProgress(stage: .processing)
                }
            }
        }
        struct Result: Decodable {
            struct Output: Decodable {
                let format: String
                let sample_rate: Int
                let parts: [String]
            }
            let output: Output
            let frames: Int
            let channels: Int
        }
        let id: String
        let progress: Progress
        let result: Result?
    }

    #endif

    private struct SourceFormat {
        let rate: Int
        let channels: Int
        let frames: Int
    }

    #if !BEATBLOCKS_LITE
    private final class LocalOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    #endif

    static func separate(sourceURL: URL,
                         progress: @escaping @Sendable (StemIsolationProgress) async -> Void = { _ in }) async throws
        -> [StemPart: URL] {
        guard sourceURL.isFileURL else { throw Failure.invalidAudio }
        do {
            return try await runSeparation(sourceURL, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut { throw Failure.timeout }
            throw Failure.failed
        }
    }

    private static func runSeparation(_ sourceURL: URL,
                                      progress: @Sendable (StemIsolationProgress) async -> Void) async throws
        -> [StemPart: URL] {
        let files = FileManager.default
        let appSupport = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
        #if !BEATBLOCKS_LITE
        let package = try installedEngine()
        let model = try availableModel(appSupport: appSupport)
        #endif

        let scratch = files.temporaryDirectory.appendingPathComponent("BeatBlocks-stems-\(UUID())", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }

        await progress(StemIsolationProgress(stage: .reading))
        let input = scratch.appendingPathComponent("source.pcm")
        let original = try AVAudioFile(forReading: sourceURL, commonFormat: .pcmFormatFloat32, interleaved: false)
        let originalRate = original.processingFormat.sampleRate
        guard (8_000...192_000).contains(originalRate), originalRate.rounded() == originalRate,
              (1...2).contains(original.processingFormat.channelCount), original.length > 0 else {
            throw Failure.invalidAudio
        }
        guard Double(original.length) / originalRate <= 600 else { throw Failure.tooLong }

        let source: SourceFormat
        let originalFrames: Int
        if Int(originalRate) == modelRate {
            source = try writeSourcePCM(from: original, to: input)
            originalFrames = source.frames
        } else {
            // Keep the engine at its native rate and use Core Audio for both rate conversions.
            let converted = scratch.appendingPathComponent("source-\(modelRate).wav")
            originalFrames = try resampleWAV(from: original, to: converted, rate: Double(modelRate))
            let prepared = try AVAudioFile(forReading: converted, commonFormat: .pcmFormatFloat32, interleaved: false)
            source = try writeSourcePCM(from: prepared, to: input)
        }
        #if BEATBLOCKS_LITE
        let rawOutput = try await runOpenUnmix(input: input, scratch: scratch, progress: progress)
        #else
        let log = scratch.appendingPathComponent("stemd.log")
        guard files.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.startup
        }
        let logHandle = try FileHandle(forWritingTo: log)
        defer { try? logHandle.close() }
        let modelLinkFolder = scratch.appendingPathComponent("models", isDirectory: true)
        try files.createDirectory(at: modelLinkFolder, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: modelLinkFolder.appendingPathComponent("\(model.name).safetensors"),
                                     withDestinationURL: model.weights)

        await progress(StemIsolationProgress(stage: .startingEngine))
        let server = Process()
        server.executableURL = package
        server.currentDirectoryURL = package.deletingLastPathComponent()
        server.arguments = [
            "--headless", "--offline", "--no-mdns", "--bind", "127.0.0.1:0",
            "--models", modelLinkFolder.path, "--demucs-model", model.name,
            "--cache-dir", scratch.appendingPathComponent("cache").path,
            "--settings", scratch.appendingPathComponent("settings.json").path,
            "--max-sessions", "1", "--queue-depth", "1"
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["RUST_LOG"] = "stemd_server=info"
        environment["RUST_LOG_STYLE"] = "never"
        server.environment = environment
        server.standardOutput = logHandle
        server.standardError = logHandle
        do { try server.run() } catch { throw Failure.startup }
        defer { stop(server) }

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        let client = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }

        let base = try await waitForServer(server, log: log)
        let health = try await get(Health.self, from: endpoint(base, "health"), client: client)
        let partNames = StemPart.allCases.map(\.serverName)
        guard health.model == model.name, health.output_sample_rates.contains(modelRate),
              Set(partNames).isSubset(of: Set(health.parts)) else { throw Failure.startup }
        guard Double(source.frames) / Double(source.rate) <= health.max_track_seconds else {
            throw Failure.tooLong
        }

        guard var query = URLComponents(url: endpoint(base, "jobs"), resolvingAgainstBaseURL: false) else {
            throw Failure.startup
        }
        let options = [
            "sample_rate": "\(source.rate)", "channels": "2", "format": "f32le",
            "output_format": "pcm32", "output_sample_rate": "\(modelRate)", "parts": partNames.joined(separator: ",")
        ]
        query.queryItems = options.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = query.url else { throw Failure.startup }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        await progress(StemIsolationProgress(stage: .submitting))
        let (body, response) = try await client.upload(for: request, fromFile: input)
        try check(response, codes: [200, 202])
        let handle = try JSONDecoder().decode(Job.self, from: body)
        guard !handle.id.isEmpty, handle.id.count <= 31,
              handle.id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw Failure.invalidResult
        }

        let jobURL = endpoint(base, "jobs").appendingPathComponent(handle.id)
        let result = try await waitForResult(handle, from: jobURL, client: client, server: server, progress: progress)
        guard result.channels == 2, result.output.format == "pcm32", result.output.sample_rate == modelRate,
              Set(result.output.parts) == Set(partNames), result.frames == source.frames else {
            throw Failure.invalidResult
        }

        #endif

        let stemRoot = appSupport.appendingPathComponent("BeatBlocks/Stems", isDirectory: true)
        try files.createDirectory(at: stemRoot, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let output = stemRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? files.removeItem(at: output) } }
        var stems: [StemPart: URL] = [:]
        for part in StemPart.allCases {
            try Task.checkCancellation()
            await progress(StemIsolationProgress(stage: .saving(part)))
            #if BEATBLOCKS_LITE
            let temporary = rawOutput.appendingPathComponent("\(part.serverName).pcm")
            #else
            let download = jobURL.appendingPathComponent("stems").appendingPathComponent(part.serverName)
            let (temporary, response) = try await client.download(for: URLRequest(url: download))
            defer { try? files.removeItem(at: temporary) }
            try check(response, codes: [200])
            #endif
            let destination = output.appendingPathComponent("\(part.rawValue).wav")
            if Int(originalRate) == modelRate {
                try saveStem(from: temporary, to: destination, channels: source.channels, frames: source.frames)
            } else {
                let native = scratch.appendingPathComponent("\(part.rawValue)-native.wav")
                defer { try? files.removeItem(at: native) }
                try saveStem(from: temporary, to: native, channels: source.channels, frames: source.frames)
                let prepared = try AVAudioFile(forReading: native, commonFormat: .pcmFormatFloat32, interleaved: false)
                _ = try resampleWAV(from: prepared, to: destination, rate: originalRate, targetFrames: originalFrames)
            }
            stems[part] = destination
        }
        complete = true
        return stems
    }

    #if BEATBLOCKS_LITE
    private static func runOpenUnmix(input: URL, scratch: URL,
                                     progress: @Sendable (StemIsolationProgress) async -> Void) async throws -> URL {
        let files = FileManager.default
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/BeatBlocksStem")
        guard files.isExecutableFile(atPath: executable.path) else { throw Failure.unavailable }
        guard let resources = Bundle.main.resourceURL else { throw Failure.missingModel }
        let models = resources.appendingPathComponent("StemModels", isDirectory: true)
        for part in StemPart.allCases {
            let model = models.appendingPathComponent("umxhq_\(part.serverName).onnx")
            guard let size = try? model.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size == 35_625_585 else { throw Failure.missingModel }
        }
        let output = scratch.appendingPathComponent("parts", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        let log = scratch.appendingPathComponent("openunmix.log")
        guard files.createFile(atPath: log.path, contents: nil) else { throw Failure.startup }
        let logHandle = try FileHandle(forWritingTo: log)
        defer { try? logHandle.close() }

        await progress(StemIsolationProgress(stage: .startingEngine))
        try Task.checkCancellation()
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = [models.path, input.path, output.path]
        helper.environment = [:]
        helper.standardOutput = logHandle
        helper.standardError = logHandle
        do { try helper.run() } catch { throw Failure.startup }
        defer { stop(helper) }

        var lastProgress: Double?
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(900))
        while helper.isRunning {
            guard clock.now < deadline else { throw Failure.timeout }
            if let text = try? String(contentsOf: log, encoding: .utf8),
               let lastLine = text.split(separator: "\n").last,
               let fraction = Double(lastLine), (0...1).contains(fraction), fraction != lastProgress {
                lastProgress = fraction
                await progress(StemIsolationProgress(stage: .separating, fraction: fraction))
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard helper.terminationReason == .exit, helper.terminationStatus == 0 else { throw Failure.failed }
        return output
    }
    #else
    private static func installedEngine() throws -> URL {
        let files = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Stemd.app", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Stemd.app", isDirectory: true),
            files.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Stemd.app", isDirectory: true),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.nasper.stemd")
        ]
        var requirement: SecRequirement?
        let signature = #"anchor apple generic and identifier "io.nasper.stemd" and certificate leaf[subject.OU] = "3QUDHQZFS7""#
        let flags = SecCSFlags()
        guard SecRequirementCreateWithString(signature as CFString, flags, &requirement) == errSecSuccess,
              let requirement else {
            throw Failure.untrusted
        }

        var inspected = Set<URL>()
        var foundUntrustedEngine = false
        for candidate in candidates.compactMap({ $0 }) {
            let app = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard inspected.insert(app).inserted, let binary = Bundle(url: app)?.executableURL,
                  files.isExecutableFile(atPath: binary.path) else { continue }
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(app as CFURL, flags, &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
                foundUntrustedEngine = true
                continue
            }
            return binary
        }
        throw foundUntrustedEngine ? Failure.untrusted : Failure.unavailable
    }

    private static func availableModel(appSupport: URL) throws -> (name: String, weights: URL) {
        let bundledModels = Bundle.main.resourceURL?.appendingPathComponent("StemModels", isDirectory: true)
        let installedModels = appSupport.appendingPathComponent("stemd/models", isDirectory: true)
        // Stemd verifies the preset digest on startup. Check the bundled file's size so an
        // incomplete copy can fall back to existing models without attempting to start it.
        let candidates: [(name: String, folder: URL?, expectedSize: Int?)] = [
            ("stemd_roformer", bundledModels, 250_585_752),
            ("htdemucs_ft", installedModels, nil),
            ("htdemucs", installedModels, nil)
        ]
        for model in candidates {
            guard let folder = model.folder else { continue }
            let weights = folder.appendingPathComponent("\(model.name).safetensors").resolvingSymlinksInPath()
            guard FileManager.default.isReadableFile(atPath: weights.path),
                  let values = try? weights.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, size > 0 else { continue }
            if model.expectedSize == nil || model.expectedSize == size {
                return (model.name, weights)
            }
        }
        throw Failure.missingModel
    }

    private static func waitForServer(_ server: Process, log: URL) async throws -> URL {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        let addressPrefix = "listening on http://127.0.0.1:"
        while clock.now < deadline, server.isRunning {
            if let text = try? String(contentsOf: log, encoding: .utf8),
               let match = text.range(of: addressPrefix) {
                let digits = text[match.upperBound...].prefix(while: { $0.isASCII && $0.isNumber })
                if let port = UInt16(digits), port > 0,
                   let base = URL(string: "http://127.0.0.1:\(port)/v2/") { return base }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw Failure.startup
    }

    private static func endpoint(_ base: URL, _ path: String) -> URL {
        base.appendingPathComponent(path)
    }

    private static func get<T: Decodable>(_ type: T.Type, from url: URL, client: URLSession) async throws -> T {
        let (data, response) = try await client.data(from: url)
        try check(response, codes: [200])
        return try JSONDecoder().decode(type, from: data)
    }

    private static func check(_ response: URLResponse, codes: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse, http.url?.host == "127.0.0.1" else {
            throw Failure.failed
        }
        if http.statusCode == 413 { throw Failure.tooLong }
        guard codes.contains(http.statusCode) else { throw Failure.failed }
    }

    private static func waitForResult(_ handle: Job, from url: URL, client: URLSession,
                                      server: Process,
                                      progress: @Sendable (StemIsolationProgress) async -> Void) async throws -> Job.Result {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(900))
        var job = handle
        var lastReport: StemIsolationProgress?
        while clock.now < deadline {
            switch job.progress.stage {
            case "done":
                guard let result = job.result else { throw Failure.invalidResult }
                return result
            case "failed", "cancelled": throw Failure.failed
            default: break
            }
            let report = job.progress.reported
            if report != lastReport {
                await progress(report)
                lastReport = report
            }
            guard server.isRunning else { throw Failure.failed }
            try await Task.sleep(for: .milliseconds(500))
            job = try await get(Job.self, from: url, client: client)
        }
        throw Failure.timeout
    }

    #endif

    private static func stop(_ server: Process) {
        guard server.isRunning else { return }
        server.terminate()
        for _ in 0..<20 {
            if !server.isRunning { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if server.isRunning { kill(server.processIdentifier, SIGKILL) }
        server.waitUntilExit()
    }

    private static func writeSourcePCM(from file: AVAudioFile, to destination: URL) throws -> SourceFormat {
        let format = file.processingFormat
        let chunk: AVAudioFrameCount = 8192
        guard (8_000...96_000).contains(format.sampleRate), format.sampleRate.rounded() == format.sampleRate,
              (1...2).contains(format.channelCount), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let pcm = buffer.floatChannelData else { throw Failure.invalidAudio }
        guard Double(file.length) / format.sampleRate <= 600 else { throw Failure.tooLong }
        let channels = Int(format.channelCount)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.failed }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var frames = 0
        var interleaved = [Float](repeating: 0, count: Int(chunk) * 2)
        while AVAudioFramePosition(frames) < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(file.length - AVAudioFramePosition(frames))))
            let count = Int(buffer.frameLength)
            guard count > 0 else { break }
            for index in 0..<count {
                let left = pcm[0][index]
                let right = pcm[channels - 1][index]
                interleaved[index * 2] = left.isFinite ? left : 0
                interleaved[index * 2 + 1] = right.isFinite ? right : 0
            }
            try interleaved.withUnsafeBytes { samples in
                try output.write(contentsOf: Data(samples.prefix(count * 8)))
            }
            frames += count
        }
        guard frames > 0 else { throw Failure.invalidAudio }
        return SourceFormat(rate: Int(format.sampleRate), channels: channels, frames: frames)
    }

    private static func saveStem(from url: URL, to destination: URL, channels: Int, frames: Int) throws {
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard bytes == frames * 8,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(modelRate),
                                         channels: AVAudioChannelCount(channels), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let output = buffer.floatChannelData else { throw Failure.invalidResult }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let wave = try floatWAV(to: destination, format: format)
        var position = 0
        while position < frames {
            try Task.checkCancellation()
            let count = min(Int(buffer.frameCapacity), frames - position)
            guard let data = try input.read(upToCount: count * 8), data.count == count * 8 else {
                throw Failure.invalidResult
            }
            try data.withUnsafeBytes { pcm in
                for frame in 0..<count {
                    let left = pcm.loadUnaligned(fromByteOffset: frame * 8, as: Float.self)
                    let right = pcm.loadUnaligned(fromByteOffset: frame * 8 + 4, as: Float.self)
                    guard left.isFinite, right.isFinite else { throw Failure.invalidResult }
                    output[0][frame] = channels == 1 ? (left + right) * 0.5 : left
                    if channels == 2 { output[1][frame] = right }
                }
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try wave.write(from: buffer)
            position += count
        }
    }

    private static func floatWAV(to url: URL, format: AVAudioFormat) throws -> AVAudioFile {
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        return try AVAudioFile(forWriting: url, settings: settings,
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    private static func resampleWAV(from file: AVAudioFile, to destination: URL, rate: Double,
                                    targetFrames: Int? = nil) throws -> Int {
        let source = file.processingFormat
        guard let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: source.channelCount),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8192),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192),
              let samples = output.floatChannelData else { throw Failure.invalidAudio }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let wave = try floatWAV(to: destination, format: target)
        var sourceFrames = 0
        var convertedFrames = 0
        var writtenFrames = 0

        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            var readError: Error?
            let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                let remaining = file.length - file.framePosition
                if remaining > 0, readError == nil {
                    do {
                        let count = min(requested, input.frameCapacity, AVAudioFrameCount(remaining))
                        try file.read(into: input, frameCount: count)
                        if input.frameLength > 0 {
                            sourceFrames += Int(input.frameLength)
                            inputStatus.pointee = .haveData
                            return input
                        }
                    } catch { readError = error }
                }
                inputStatus.pointee = .endOfStream
                return nil
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            convertedFrames += Int(output.frameLength)
            let written = min(Int(output.frameLength), (targetFrames ?? Int.max) - writtenFrames)
            if written > 0 {
                output.frameLength = AVAudioFrameCount(written)
                try wave.write(from: output)
                writtenFrames += written
            }
            if status == .endOfStream { break }
            guard status == .haveData, output.frameLength > 0 else { throw Failure.invalidResult }
        }
        if let targetFrames {
            let tolerance = max(2, Int((rate * 0.0001).rounded()))
            guard abs(convertedFrames - targetFrames) <= tolerance else { throw Failure.invalidResult }
            let missing = targetFrames - writtenFrames
            if missing > 0 {
                for channel in 0..<Int(target.channelCount) {
                    for index in 0..<missing { samples[channel][index] = 0 }
                }
                output.frameLength = AVAudioFrameCount(missing)
                try wave.write(from: output)
            }
        }
        guard sourceFrames > 0, convertedFrames > 0 else { throw Failure.invalidAudio }
        return sourceFrames
    }
}
