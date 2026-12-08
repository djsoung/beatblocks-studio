import Darwin
import Foundation

struct TrackDJMixer: Codable, Equatable, Sendable {
    static let eqRange = -24.0...12.0
    static let filterRange = -1.0...1.0

    var lowDB = 0.0
    var midDB = 0.0
    var highDB = 0.0
    var filter = 0.0

    var hasEQ: Bool { lowDB != 0 || midDB != 0 || highDB != 0 }
    var isNeutral: Bool { !hasEQ && filter == 0 }
    var resettingEQ: Self { Self(filter: filter) }

    var normalized: Self {
        func bound(_ value: Double, to range: ClosedRange<Double>) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 0
        }
        return Self(lowDB: bound(lowDB, to: Self.eqRange), midDB: bound(midDB, to: Self.eqRange),
                    highDB: bound(highDB, to: Self.eqRange), filter: bound(filter, to: Self.filterRange))
    }
}

final class TrackDJProcessor {
    private var sections: [Biquad] = []

    init(_ mixer: TrackDJMixer, sampleRate: Double) {
        if mixer.lowDB != 0 {
            sections.append(Biquad(.shelf(hertz: 210, sampleRate: sampleRate, gain: mixer.lowDB, high: false)))
        }
        if mixer.midDB != 0 {
            sections.append(Biquad(.bell(hertz: 1_050, sampleRate: sampleRate, gain: mixer.midDB)))
        }
        if mixer.highDB != 0 {
            sections.append(Biquad(.shelf(hertz: 4_400, sampleRate: sampleRate, gain: mixer.highDB, high: true)))
        }
        if mixer.filter < 0 {
            let edge = sampleRate * 0.45
            let hertz = edge * pow(100 / edge, -mixer.filter)
            sections.append(Biquad(.pass(hertz: hertz, sampleRate: sampleRate, high: false)))
        } else if mixer.filter > 0 {
            let hertz = 24 * pow(sampleRate * 0.168 / 24, mixer.filter)
            sections.append(Biquad(.pass(hertz: hertz, sampleRate: sampleRate, high: true)))
        }
    }

    var hasTail: Bool { sections.contains(where: \.hasTail) }

    func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        for section in sections.indices {
            sections[section].process(data, frames: frames)
        }
    }

    private struct Biquad {
        private struct State {
            var z1 = 0.0
            var z2 = 0.0

            var hasTail: Bool { max(abs(z1), abs(z2)) > 1e-10 }
        }

        private let coefficients: Coefficients
        private var left = State()
        private var right = State()

        init(_ coefficients: Coefficients) { self.coefficients = coefficients }

        var hasTail: Bool { left.hasTail || right.hasTail }

        mutating func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
            Self.process(data[0], frames: frames, coefficients: coefficients, state: &left)
            Self.process(data[1], frames: frames, coefficients: coefficients, state: &right)
        }

        private static func process(_ data: UnsafeMutablePointer<Float>, frames: Int,
                                    coefficients c: Coefficients, state: inout State) {
            for frame in 0..<frames {
                let input = Double(data[frame])
                let output = c.b0 * input + state.z1
                state.z1 = c.b1 * input - c.a1 * output + state.z2
                state.z2 = c.b2 * input - c.a2 * output
                data[frame] = Float(output)
            }
        }
    }

    private struct Coefficients {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double

        init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
            self.b0 = b0 / a0
            self.b1 = b1 / a0
            self.b2 = b2 / a0
            self.a1 = a1 / a0
            self.a2 = a2 / a0
        }

        static func shelf(hertz: Double, sampleRate: Double, gain: Double, high: Bool) -> Self {
            let amplitude = pow(10, gain / 40)
            let phase = 2 * Double.pi * hertz / sampleRate
            let plus = amplitude + 1
            let minus = amplitude - 1
            let cosine = cos(phase)
            let slope = sqrt(2 * amplitude) * sin(phase)
            if high {
                return Self(b0: amplitude * (plus + minus * cosine + slope),
                            b1: -2 * amplitude * (minus + plus * cosine),
                            b2: amplitude * (plus + minus * cosine - slope),
                            a0: plus - minus * cosine + slope, a1: 2 * (minus - plus * cosine),
                            a2: plus - minus * cosine - slope)
            }
            return Self(b0: amplitude * (plus - minus * cosine + slope),
                        b1: 2 * amplitude * (minus - plus * cosine),
                        b2: amplitude * (plus - minus * cosine - slope),
                        a0: plus + minus * cosine + slope, a1: -2 * (minus + plus * cosine),
                        a2: plus + minus * cosine - slope)
        }

        static func bell(hertz: Double, sampleRate: Double, gain: Double) -> Self {
            let amplitude = pow(10, gain / 40)
            let phase = 2 * Double.pi * hertz / sampleRate
            let alpha = sin(phase) / (2 * 0.85)
            let center = -2 * cos(phase)
            return Self(b0: 1 + alpha * amplitude, b1: center, b2: 1 - alpha * amplitude,
                        a0: 1 + alpha / amplitude, a1: center, a2: 1 - alpha / amplitude)
        }

        static func pass(hertz: Double, sampleRate: Double, high: Bool) -> Self {
            let phase = 2 * Double.pi * hertz / sampleRate
            let cosine = cos(phase)
            let alpha = sin(phase) / sqrt(2.0)
            let outer = high ? (1 + cosine) / 2 : (1 - cosine) / 2
            return Self(b0: outer, b1: high ? -2 * outer : 2 * outer, b2: outer,
                        a0: 1 + alpha, a1: -2 * cosine, a2: 1 - alpha)
        }
    }
}

struct VST3Effect: Codable, Hashable, Sendable {
    fileprivate static let bundledPrefix = "bundled:"

    let bundlePath: String
    let name: String
    var classID: String? = nil
    var parameterValues: [UInt32: Double] = [:]
    var bypassed = false

    var isBundled: Bool { bundlePath.hasPrefix(Self.bundledPrefix) }
}

enum TrackEffect: Codable, Hashable, Sendable, Identifiable {
    case audioUnit(MasterEffect)
    case vst3(VST3Effect)

    var id: String {
        switch self {
        case .audioUnit(let unit): return "au:\(unit.id)"
        case .vst3(let unit): return "vst3:\(unit.bundlePath)#\(unit.classID ?? "-")"
        }
    }

    var name: String {
        switch self {
        case .audioUnit(let unit): return unit.name
        case .vst3(let unit): return unit.name
        }
    }

    var formatName: String {
        switch self {
        case .audioUnit: return "Audio Unit"
        case .vst3: return "VST3"
        }
    }

    var isBundled: Bool {
        if case .vst3(let unit) = self { return unit.isBundled }
        return false
    }

    var bypassed: Bool {
        get {
            switch self {
            case .audioUnit(let unit): return unit.bypassed
            case .vst3(let unit): return unit.bypassed
            }
        }
        set {
            switch self {
            case .audioUnit(var unit):
                unit.bypassed = newValue
                self = .audioUnit(unit)
            case .vst3(var unit):
                unit.bypassed = newValue
                self = .vst3(unit)
            }
        }
    }

    mutating func setParameters(_ values: [UInt64: Double]) {
        switch self {
        case .audioUnit(var unit):
            for (address, value) in values { unit.parameterValues[address] = value }
            self = .audioUnit(unit)
        case .vst3(var unit):
            for (address, value) in values {
                if let id = UInt32(exactly: address) { unit.parameterValues[id] = value }
            }
            self = .vst3(unit)
        }
    }

    func parameters() async throws -> [MasterEffectParameter] {
        switch self {
        case .audioUnit(let unit): return try await MasterAudioUnit.parameters(for: unit)
        case .vst3(let unit): return try await VST3Host.parameters(for: unit)
        }
    }

    static func availableEffects() -> [TrackEffect] {
        MasterAudioUnit.availableEffects().map(Self.audioUnit) + VST3Host.availableEffects().map(Self.vst3)
    }
}

enum VST3Host {
    private struct Manifest: Decodable {
        struct Unit: Decodable {
            let id: String
            let category: String
            let name: String
            let categories: [String]?

            private enum CodingKeys: String, CodingKey {
                case id = "CID", category = "Category", name = "Name", categories = "Sub Categories"
            }
        }
        let classes: [Unit]
        private enum CodingKeys: String, CodingKey { case classes = "Classes" }
    }

    private struct Parameter: Decodable {
        let id: UInt32
        let name: String
        let units: String
        let value: Double
    }

    private static var bundledFolder: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns", isDirectory: true)
    }

    private static var externalPluginFolders: [URL] {
        let path = "Library/Audio/Plug-Ins/VST3"
        return [URL(fileURLWithPath: "/", isDirectory: true).appendingPathComponent(path),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(path)]
    }

    static func availableEffects() -> [VST3Effect] {
        var effects: [String: VST3Effect] = [:]
        for root in [bundledFolder] + externalPluginFolders {
            guard let contents = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in contents {
                guard url.pathExtension.lowercased() == "vst3" else { continue }
                contents.skipDescendants()
                guard let bundle = trustedBundle(url, in: root) else { continue }
                let location: String
                if root == bundledFolder {
                    let parent = bundle.deletingLastPathComponent().path
                    guard parent == root.resolvingSymlinksInPath().standardizedFileURL.path else {
                        continue
                    }
                    location = VST3Effect.bundledPrefix + url.lastPathComponent
                } else {
                    location = bundle.path
                }
                for effect in Self.effects(in: bundle, location: location) {
                    effects["\(effect.bundlePath)#\(effect.classID ?? "-")"] = effect
                }
            }
        }
        return effects.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func effects(in bundle: URL, location: String) -> [VST3Effect] {
        let metadata = bundle.appendingPathComponent("Contents/Resources/moduleinfo.json")
        let size = (try? metadata.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        if size > 0, size <= 4_000_000, let data = try? Data(contentsOf: metadata),
           let manifest = try? decoder.decode(Manifest.self, from: data) {
            return manifest.classes.compactMap { unit in
                guard unit.category == "Audio Module Class", !(unit.categories ?? []).contains("Instrument"),
                      unit.id.utf8.count == 32, unit.id.allSatisfy(\.isHexDigit) else { return nil }
                return VST3Effect(bundlePath: location, name: unit.name, classID: unit.id.uppercased())
            }
        }
        return [VST3Effect(bundlePath: location, name: bundle.deletingPathExtension().lastPathComponent)]
    }

    static func parameters(for effect: VST3Effect) async throws -> [MasterEffectParameter] {
        let data = try await run(effect, command: "parameters", arguments: [], limit: 15)
        guard let values = try? JSONDecoder().decode([Parameter].self, from: data) else {
            throw SessionIssue(message: "VST3「\(effect.name)」傳回的參數無法讀取。")
        }
        return values.compactMap { parameter in
            guard parameter.value.isFinite else { return nil }
            return MasterEffectParameter(address: UInt64(parameter.id), name: parameter.name,
                                         minValue: 0, maxValue: 1, value: min(1, max(0, parameter.value)),
                                         unitName: nil)
        }
    }

    static func render(source: URL, to destination: URL, effect: VST3Effect) async throws {
        _ = try await run(effect, command: "render", arguments: [source.path, destination.path], limit: 180)
    }

    private static func trustedBundle(_ url: URL, in root: URL) -> URL? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let trustedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard url.isFileURL, canonical.pathExtension.lowercased() == "vst3",
              canonical.path.hasPrefix(trustedRoot + "/"),
              (try? canonical.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return canonical
    }

    private static func resolveBundle(for effect: VST3Effect) -> URL? {
        if effect.isBundled {
            let name = String(effect.bundlePath.dropFirst(VST3Effect.bundledPrefix.count))
            guard !name.contains("/"), (name as NSString).pathExtension.lowercased() == "vst3" else { return nil }
            return trustedBundle(bundledFolder.appendingPathComponent(name, isDirectory: true), in: bundledFolder)
        }
        guard effect.bundlePath.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: effect.bundlePath)
        return externalPluginFolders.lazy.compactMap { trustedBundle(url, in: $0) }.first
    }

    private static func run(_ effect: VST3Effect, command: String, arguments: [String], limit: TimeInterval) async throws -> Data {
        guard let bundle = resolveBundle(for: effect) else {
            if effect.isBundled {
                throw SessionIssue(message: "找不到內建 VST3「\(effect.name)」。請重新解壓縮完整 App。")
            }
            throw SessionIssue(message: "找不到 VST3「\(effect.name)」。請確認仍安裝在 Mac 的 VST3 外掛資料夾。")
        }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/BeatBlocksVST3Host")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw SessionIssue(message: "找不到 BeatBlocks 的 VST3 處理程式。請重新安裝完整 App。")
        }
        let overrides = effect.parameterValues.sorted { $0.key < $1.key }.prefix(2048).compactMap { id, value -> String? in
            guard value.isFinite else { return nil }
            return "\(id)=\(min(1, max(0, value)))"
        }
        let worker = Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            let work = files.temporaryDirectory.appendingPathComponent("BeatBlocks-VST3-\(UUID())", isDirectory: true)
            try files.createDirectory(at: work, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: work) }
            let response = work.appendingPathComponent("result.json")
            let process = Process()
            process.executableURL = helper
            process.arguments = [command, bundle.path, effect.classID ?? "-", response.path] + arguments + overrides
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let deadline = ProcessInfo.processInfo.systemUptime + limit
            while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
            }
            if process.isRunning {
                process.terminate()
                try? await Task.sleep(for: .milliseconds(150))
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
                try Task.checkCancellation()
                throw SessionIssue(message: "VST3「\(effect.name)」處理逾時。可先旁通這個外掛。")
            }
            try Task.checkCancellation()
            if process.terminationReason == .uncaughtSignal {
                let message = command == "parameters"
                    ? "VST3「%@」在讀取參數時當機。可先旁通此外掛。"
                    : "VST3「%@」在處理音訊時當機。可先旁通此外掛。"
                throw SessionIssue(message: AppText.format(message, effect.name))
            }
            let size = (try? response.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let data = size > 0 && size <= 1_000_000 ? (try? Data(contentsOf: response)) ?? Data() : Data()
            guard process.terminationStatus == 0 else {
                let detail = String(data: data, encoding: .utf8) ?? ""
                let suffix = detail.isEmpty ? "" : " \(String(detail.prefix(180)))"
                throw SessionIssue(message: "VST3「\(effect.name)」無法離線處理。可先旁通這個外掛。\(suffix)")
            }
            return data
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

enum TrackEffectRender {
    struct Group {
        let trackID: UUID
        let effect: TrackEffect
        let clips: [MixClip]
    }

    /// Splits mix inputs the way a render does: clips on a track with an active plug-in are pre-mixed per track,
    /// everything else goes straight to the main mix.
    static func routing(_ clips: [MixClip], effects: [UUID: TrackEffect]) -> (master: [MixClip], groups: [Group]) {
        let active = effects.filter { !$0.value.bypassed }
        guard !active.isEmpty else { return (clips, []) }
        let routed = Dictionary(grouping: clips.compactMap { clip -> (UUID, MixClip)? in
            guard let track = clip.trackID, active[track] != nil else { return nil }
            return (track, clip)
        }, by: { $0.0 })
        guard !routed.isEmpty else { return (clips, []) }
        let master = clips.filter { clip in clip.trackID.map { routed[$0] == nil } ?? true }
        let groups = routed.keys.sorted(by: { $0.uuidString < $1.uuidString }).compactMap { trackID -> Group? in
            guard let effect = active[trackID], let track = routed[trackID]?.map(\.1) else { return nil }
            return Group(trackID: trackID, effect: effect, clips: track)
        }
        return (master, groups)
    }

    /// Checks every mix a render would run against the mixer's limits, without running plug-ins.
    /// A plug-in's tail is unknown until it runs, so each group enters the main mix at its dry length.
    static func validate(_ clips: [MixClip], effects: [UUID: TrackEffect]) throws {
        let routed = routing(clips, effects: effects)
        var master = routed.master
        let frame = 1.0 / 48_000
        let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
        let tail = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
        for group in routed.groups {
            let duration = try AudioIO.validateMix(group.clips)
            master.append(MixClip(audio: silence, clip: tail, position: max(0, duration - frame), gain: 0))
        }
        try AudioIO.validateMix(master)
    }

    static func inputs(_ clips: [MixClip], effects: [UUID: TrackEffect]) async throws -> [MixClip] {
        let routed = routing(clips, effects: effects)
        guard !routed.groups.isEmpty else { return clips }
        var master = routed.master
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BeatBlocks-TrackFX-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        for group in routed.groups {
            try Task.checkCancellation()
            let trackID = group.trackID, plugin = group.effect, track = group.clips
            let source = directory.appendingPathComponent("\(trackID)-in.wav")
            let destination = directory.appendingPathComponent("\(trackID)-out.wav")
            let duration = try AudioIO.mixPluginInput(track, to: source)
            do {
                switch plugin {
                case .audioUnit(let unit):
                    _ = try await MasterAudioUnit.render(source: source, to: destination, effect: unit,
                                                         floatingPointOutput: true, includeTail: true)
                case .vst3(let unit):
                    try await VST3Host.render(source: source, to: destination, effect: unit)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SessionIssue(message: AppText.format("音軌外掛「%@」處理失敗。%@", plugin.name, error.localizedDescription))
            }
            let wet = try AudioIO.load(destination)
            guard wet.sampleRate == 48_000, wet.channels.count == 2,
                  wet.duration >= duration - 0.5 / 48_000, wet.duration <= duration + 10 + 0.5 / 48_000 else {
                throw SessionIssue(message: "外掛「\(plugin.name)」的回傳格式或長度不符。")
            }
            let full = RenderClip(start: 0, end: wet.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
            master.append(MixClip(audio: wet, clip: full, position: 0, gain: 1,
                                  trackID: trackID, preserveHeadroom: true,
                                  djMixer: track.first?.djMixer ?? TrackDJMixer()))
        }
        return master
    }
}
