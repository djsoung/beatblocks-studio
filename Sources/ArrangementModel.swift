import Foundation

enum ArrangementPadShortcut {
    private static let keys = "1234qwerasdfzxcv".map(String.init)

    static func index(for key: String) -> Int? { keys.firstIndex(of: key.lowercased()) }

    static func key(for index: Int) -> String {
        keys.indices.contains(index) ? keys[index].uppercased() : ""
    }
}

struct ArrangementSample: Codable, Equatable, Sendable {
    let sourceID: UUID
    let start: Double
    let end: Double

    var duration: Double { end - start }

    func fits(in sourceDuration: Double) -> Bool {
        sourceDuration.isFinite && start.isFinite && end.isFinite
            && start >= 0 && end <= sourceDuration && duration >= 0.010
    }
}

struct ArrangementHit: Codable, Hashable, Sendable {
    let pad: Int
    let step: Int
}

struct ArrangementScene: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var bars: Int
    var hits: Set<ArrangementHit> = []
    /// True when the app generated the name. Nil for scenes saved before names had a recorded source.
    var autoNamed: Bool?

    var stepCount: Int { bars * 16 }

    private enum CodingKeys: String, CodingKey {
        case id, name, bars, hits, autoNamed
    }
}

extension ArrangementScene {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        bars = try values.decode(Int.self, forKey: .bars)
        hits = try values.decode(Set<ArrangementHit>.self, forKey: .hits)
        // A damaged naming flag only loses the display hint; it must not drop the whole arrangement.
        autoNamed = try? values.decodeIfPresent(Bool.self, forKey: .autoNamed)
    }
}

struct ArrangementSongEntry: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var sceneID: UUID
    var repeats = 1
}

enum ArrangementPlayback: Equatable, Sendable {
    case scene(UUID)
    case song
}

struct ArrangementPlan: Sendable {
    struct TimedHit: Sendable {
        let pad: Int
        let sample: ArrangementSample
        let position: Double
        /// Playback speed of the source audio; 1 keeps the original tempo.
        let rate: Double

        var length: Double { sample.duration / rate }
        var finish: Double { position + length }
        var edgeFade: Double { min(0.004, length / 4) }
    }

    let duration: Double
    let hits: [TimedHit]
}

struct ArrangementSongLayout: Equatable, Sendable {
    struct Block: Equatable, Sendable {
        let entryID: UUID
        let sceneID: UUID
        let startBar: Int
        let bars: Int
        let repeats: Int
    }

    let blocks: [Block]
    let totalBars: Int
    let duration: Double
}

struct ArrangementProject: Codable, Equatable, Sendable {
    static let padCount = 16
    static let bpmRange = 40.0...240.0
    static let barOptions = [1, 2, 4, 8]
    static let repeatRange = 1...8
    static let maximumScenes = 32
    static let maximumSongEntries = 64
    /// Same speed range as a multitrack clip.
    static let syncRateRange = 0.5...2.0
    private static let maximumDuration = 600.0
    private static let maximumHits = 19_999

    var bpm = 120.0
    /// Stretch each sample from its source BPM to the project BPM while keeping its pitch.
    var syncTempo = true
    var pads = [ArrangementSample?](repeating: nil, count: padCount)
    var scenes: [ArrangementScene] = []
    var song: [ArrangementSongEntry] = []

    private enum CodingKeys: String, CodingKey { case bpm, syncTempo, pads, scenes, song }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedBPM = try values.decodeIfPresent(Double.self, forKey: .bpm) ?? bpm
        if Self.bpmRange.contains(savedBPM) { bpm = savedBPM }
        // Arrangements saved before tempo sync existed, or with an unreadable value, keep original-speed playback
        // without discarding their pads, scenes and song order.
        syncTempo = (try? values.decodeIfPresent(Bool.self, forKey: .syncTempo)) ?? false
        let savedPads = try values.decodeIfPresent([ArrangementSample?].self, forKey: .pads) ?? []
        for (index, pad) in savedPads.prefix(Self.padCount).enumerated() {
            if let pad, pad.fits(in: .greatestFiniteMagnitude) { pads[index] = pad }
        }
        let savedScenes = try values.decodeIfPresent([ArrangementScene].self, forKey: .scenes) ?? []
        var sceneIDs: Set<UUID> = []
        for var scene in savedScenes.prefix(Self.maximumScenes) where sceneIDs.insert(scene.id).inserted {
            scene.bars = Self.barOptions.contains(scene.bars) ? scene.bars : 1
            scene.name = Self.sceneName(scene.name) ?? "場景"
            scene.hits = validHits(in: scene)
            scenes.append(scene)
        }
        let savedSong = try values.decodeIfPresent([ArrangementSongEntry].self, forKey: .song) ?? []
        var entryIDs: Set<UUID> = []
        for var entry in savedSong.prefix(Self.maximumSongEntries)
            where sceneIDs.contains(entry.sceneID) && entryIDs.insert(entry.id).inserted {
            entry.repeats = min(Self.repeatRange.upperBound, max(Self.repeatRange.lowerBound, entry.repeats))
            song.append(entry)
        }
    }

    static func sceneName(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(64))
    }

    func keepingSamples(in sourceDurations: [UUID: Double]) -> Self {
        var result = self
        for (index, sample) in pads.enumerated() {
            if let sample, !sample.fits(in: sourceDurations[sample.sourceID] ?? 0) {
                result.pads[index] = nil
            }
        }
        for (index, scene) in result.scenes.enumerated() {
            result.scenes[index].hits = result.validHits(in: scene)
        }
        return result
    }

    private func validHits(in scene: ArrangementScene) -> Set<ArrangementHit> {
        scene.hits.filter { hit in
            pads.indices.contains(hit.pad) && pads[hit.pad] != nil && (0..<scene.stepCount).contains(hit.step)
        }
    }

    /// Speed that plays a sample recorded at `sourceBPM` on the project tempo, folded by octaves into the clip range.
    static func syncRate(projectBPM: Double, sourceBPM: Double?) -> Double {
        guard let sourceBPM, (20...400).contains(sourceBPM),
              bpmRange.contains(projectBPM) else { return 1 }
        var rate = projectBPM / sourceBPM
        while rate > syncRateRange.upperBound { rate /= 2 }
        while rate < syncRateRange.lowerBound { rate *= 2 }
        return rate
    }

    func playbackRate(for sample: ArrangementSample, sourceBPMs: [UUID: Double]) -> Double {
        syncTempo ? Self.syncRate(projectBPM: bpm, sourceBPM: sourceBPMs[sample.sourceID]) : 1
    }

    func songLayout() -> ArrangementSongLayout {
        var bar = 0
        var blocks: [ArrangementSongLayout.Block] = []
        for entry in song {
            guard let scene = scenes.first(where: { $0.id == entry.sceneID }) else { continue }
            let length = scene.bars * entry.repeats
            blocks.append(.init(entryID: entry.id, sceneID: scene.id, startBar: bar, bars: length,
                                repeats: entry.repeats))
            bar += length
        }
        return ArrangementSongLayout(blocks: blocks, totalBars: bar, duration: Double(bar) * 240 / bpm)
    }

    func plan(for playback: ArrangementPlayback, sourceBPMs: [UUID: Double] = [:]) -> ArrangementPlan? {
        guard Self.bpmRange.contains(bpm) else { return nil }
        let order: [(ArrangementScene, Int)]
        switch playback {
        case .scene(let id):
            guard let scene = scenes.first(where: { $0.id == id }) else { return nil }
            order = [(scene, 1)]
        case .song:
            order = song.compactMap { entry in
                scenes.first(where: { $0.id == entry.sceneID }).map { ($0, entry.repeats) }
            }
            guard order.count == song.count else { return nil }
        }
        guard !order.isEmpty, order.allSatisfy({ Self.barOptions.contains($0.0.bars)
            && Self.repeatRange.contains($0.1) }) else { return nil }

        let stepDuration = 15 / bpm
        let stepCount = order.reduce(0) { $0 + $1.0.stepCount * $1.1 }
        let duration = Double(stepCount) * stepDuration
        guard duration <= Self.maximumDuration else { return nil }
        var hits: [ArrangementPlan.TimedHit] = []
        var hitsByScene: [UUID: [ArrangementPlan.TimedHit]] = [:]
        var cursor = 0
        for (scene, repeats) in order {
            let relative: [ArrangementPlan.TimedHit]
            if let scheduled = hitsByScene[scene.id] {
                relative = scheduled
            } else {
                relative = sceneHits(scene, stepDuration: stepDuration, sourceBPMs: sourceBPMs)
                hitsByScene[scene.id] = relative
            }
            guard relative.count * repeats <= Self.maximumHits - hits.count else { return nil }
            // Ordered scenes cannot overlap, so append the sorted scene hits without sorting the whole song.
            for _ in 0..<repeats {
                let offset = Double(cursor) * stepDuration
                for hit in relative {
                    hits.append(.init(pad: hit.pad, sample: hit.sample,
                                      position: offset + hit.position, rate: hit.rate))
                }
                cursor += scene.stepCount
            }
        }
        return ArrangementPlan(duration: duration, hits: hits)
    }

    private func sceneHits(_ scene: ArrangementScene, stepDuration: Double,
                           sourceBPMs: [UUID: Double]) -> [ArrangementPlan.TimedHit] {
        let hitGroups = Dictionary(grouping: validHits(in: scene), by: \.pad)
        return hitGroups.flatMap { pad, hits -> [ArrangementPlan.TimedHit] in
            guard let sample = pads[pad] else { return [] }
            let rate = playbackRate(for: sample, sourceBPMs: sourceBPMs)
            let steps = hits.map(\.step).sorted()
            return zip(steps, steps.dropFirst() + [scene.stepCount]).map { start, stop in
                // Calculate the gate in source time so a stretched sample still ends at the next step.
                let gatedEnd = min(sample.end, sample.start + Double(stop - start) * stepDuration * rate)
                let gated = ArrangementSample(sourceID: sample.sourceID, start: sample.start, end: gatedEnd)
                return ArrangementPlan.TimedHit(pad: pad, sample: gated,
                                                position: Double(start) * stepDuration, rate: rate)
            }
        }.sorted { $0.position == $1.position ? $0.pad < $1.pad : $0.position < $1.position }
    }
}
