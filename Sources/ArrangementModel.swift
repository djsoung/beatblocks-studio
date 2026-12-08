import Foundation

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

    var stepCount: Int { bars * 16 }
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

        var finish: Double { position + sample.duration }
        var edgeFade: Double { min(0.004, sample.duration / 4) }
    }

    let duration: Double
    let hits: [TimedHit]
}

struct ArrangementProject: Codable, Equatable, Sendable {
    static let padCount = 16
    static let bpmRange = 40.0...240.0
    static let barOptions = [1, 2, 4]
    static let repeatRange = 1...8
    static let maximumScenes = 32
    static let maximumSongEntries = 64
    private static let maximumDuration = 600.0
    private static let maximumHits = 19_999

    var bpm = 120.0
    var pads = [ArrangementSample?](repeating: nil, count: padCount)
    var scenes: [ArrangementScene] = []
    var song: [ArrangementSongEntry] = []

    private enum CodingKeys: String, CodingKey { case bpm, pads, scenes, song }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedBPM = try values.decodeIfPresent(Double.self, forKey: .bpm) ?? bpm
        if Self.bpmRange.contains(savedBPM) { bpm = savedBPM }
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

    func plan(for playback: ArrangementPlayback) -> ArrangementPlan? {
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
        var cursor = 0
        for (scene, repeats) in order {
            let hitGroups = Dictionary(grouping: validHits(in: scene), by: \.pad)
            let relative = hitGroups.flatMap { pad, hits -> [ArrangementPlan.TimedHit] in
                guard let sample = pads[pad] else { return [] }
                let steps = hits.map(\.step).sorted()
                return zip(steps, Array(steps.dropFirst()) + [scene.stepCount]).map { start, stop in
                    let gatedEnd = min(sample.end, sample.start + Double(stop - start) * stepDuration)
                    let gated = ArrangementSample(sourceID: sample.sourceID, start: sample.start, end: gatedEnd)
                    return ArrangementPlan.TimedHit(pad: pad, sample: gated, position: Double(start) * stepDuration)
                }
            }
            guard relative.count * repeats <= Self.maximumHits - hits.count else { return nil }
            for _ in 0..<repeats {
                let offset = Double(cursor) * stepDuration
                hits += relative.map { .init(pad: $0.pad, sample: $0.sample, position: offset + $0.position) }
                cursor += scene.stepCount
            }
        }
        hits.sort { $0.position == $1.position ? $0.pad < $1.pad : $0.position < $1.position }
        return ArrangementPlan(duration: duration, hits: hits)
    }
}
