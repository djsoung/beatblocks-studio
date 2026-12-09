import AVFoundation
import Darwin
import Foundation

enum SessionExportFormat: String, CaseIterable, Codable, Sendable {
    case wav
    case mp3
}

enum MP3Export {
    private enum ExportError: LocalizedError {
        case invalidSource
        case invalidDestination
        case encoderUnavailable
        case encodingFailed(String)
        case invalidResult
        case cannotSave(String)

        var errorDescription: String? {
            switch self {
            case .invalidSource: return "找不到可讀取的 WAV 混音檔。"
            case .invalidDestination: return "請選擇不同的檔名和 MP3 儲存位置。"
            case .encoderUnavailable:
                return BuildEdition.isMacAppStore
                    ? "找不到 MP3 編碼器。請從 App Store 重新安裝 BeatBlocks Studio Lite，或選用 WAV 匯出。"
                    : "找不到 MP3 編碼器。請重新解壓縮完整的 BeatBlocks Studio，或選用 WAV 匯出。"
            case .encodingFailed(let details): return "MP3 編碼失敗。\(details)"
            case .invalidResult: return "編碼器輸出的檔案無法讀取，或格式未達 48 kHz 立體聲。"
            case .cannotSave(let details): return "無法儲存 MP3。\(details)"
            }
        }
    }

    private enum Encoder: String, CaseIterable {
        case ffmpeg
        case lame

        func arguments(source: URL, output: URL) -> [String] {
            switch self {
            case .ffmpeg:
                return ["-hide_banner", "-nostdin", "-loglevel", "error", "-nostats", "-y",
                        "-protocol_whitelist", "file", "-f", "wav", "-i", source.path,
                        "-map", "0:a:0", "-codec:a", "libmp3lame", "-b:a", "320k",
                        "-ar", "48000", "-ac", "2", "-f", "mp3", output.path]
            case .lame:
                return ["--silent", "--cbr", "-b", "320", "-m", "s", "--resample", "48", source.path, output.path]
            }
        }
    }

    static func convert(sourceWAV: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        let source = sourceWAV.resolvingSymlinksInPath().standardizedFileURL
        guard source.isFileURL, isRegularFile(source), fileManager.isReadableFile(atPath: source.path) else {
            throw ExportError.invalidSource
        }
        let output = destination.standardizedFileURL
        guard output.isFileURL, output.pathExtension.lowercased() == "mp3",
              output.resolvingSymlinksInPath().path != source.path else {
            throw ExportError.invalidDestination
        }
        let encoders = installedEncoders()
        guard !encoders.isEmpty else { throw ExportError.encoderUnavailable }

        let staging = output.deletingLastPathComponent()
            .appendingPathComponent(".beatblocks-mp3-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw ExportError.cannotSave(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: staging) }

        var lastError: Error = ExportError.encoderUnavailable
        for (index, candidate) in encoders.enumerated() {
            let encoded = staging.appendingPathComponent("mix-\(index).mp3")
            do {
                try encode(using: candidate.url, arguments: candidate.encoder.arguments(source: source, output: encoded))
                guard let result = try? AVAudioFile(forReading: encoded), result.length > 0,
                      result.fileFormat.sampleRate == 48_000, result.fileFormat.channelCount == 2 else {
                    throw ExportError.invalidResult
                }
            } catch {
                lastError = error
                continue
            }
            try replace(output, with: encoded)
            return
        }
        throw lastError
    }

    private static func installedEncoders() -> [(encoder: Encoder, url: URL)] {
        let fileManager = FileManager.default
        if BuildEdition.isMacAppStore {
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/lame")
            return isRegularFile(bundled) && fileManager.isExecutableFile(atPath: bundled.path) ? [(.lame, bundled)] : []
        }
        let local = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        let folders = [local] + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        var seen: Set<String> = []
        var result: [(Encoder, URL)] = []
        let bundledLAME = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/lame")
        if isRegularFile(bundledLAME), fileManager.isExecutableFile(atPath: bundledLAME.path) {
            result.append((.lame, bundledLAME))
            seen.insert(bundledLAME.resolvingSymlinksInPath().path)
        }
        for encoder in Encoder.allCases {
            for folder in folders {
                let url = folder.appendingPathComponent(encoder.rawValue).resolvingSymlinksInPath()
                if isRegularFile(url), fileManager.isExecutableFile(atPath: url.path), seen.insert(url.path).inserted {
                    result.append((encoder, url))
                }
            }
        }
        return result
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    private static func encode(using executable: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderr = Pipe()
        process.standardError = stderr
        do { try process.run() }
        catch { throw ExportError.encodingFailed(error.localizedDescription) }
        try? stderr.fileHandleForWriting.close()
        defer { try? stderr.fileHandleForReading.close() }

        let timeout = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 300, execute: timeout)
        defer { timeout.cancel() }

        var diagnostic = Data()
        do {
            // Drain while the encoder is running so stderr cannot fill a pipe and block it.
            while let bytes = try stderr.fileHandleForReading.read(upToCount: 4_096), !bytes.isEmpty {
                diagnostic.append(bytes)
                if diagnostic.count > 8_192 { diagnostic.removeFirst(diagnostic.count - 8_192) }
            }
        } catch {
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw ExportError.encodingFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let log = String(decoding: diagnostic, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let details = log.isEmpty ? "請確認 WAV 混音檔可正常播放。" : String(log.suffix(600))
            throw ExportError.encodingFailed(details)
        }
    }

    private static func replace(_ destination: URL, with source: URL) throws {
        let errorCode = source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return Darwin.rename(sourcePath, destinationPath) == 0 ? 0 : errno
            }
        }
        guard errorCode == 0 else {
            throw ExportError.cannotSave(String(cString: strerror(errorCode)))
        }
    }
}
