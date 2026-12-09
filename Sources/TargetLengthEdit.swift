import Foundation

/// A named stretch of the song, in source seconds.
struct TargetLengthSection: Equatable, Sendable {
    let title: String
    let start: Double
    let end: Double
}

/// One eight-count of the region being shortened, in source seconds.
struct TargetLengthUnit: Equatable, Sendable {
    let start: Double
    let end: Double
    let title: String
    /// Earlier sections that share this title: 0 for the first verse or chorus.
    let occurrence: Int
    /// Whether no later section shares this title.
    let isFinalOccurrence: Bool
    /// How natural a join at `start` sounds: 0 at a section change, 1 on a four-bar phrase, 2 elsewhere.
    let boundaryCost: Double

    var duration: Double { end - start }
}

enum TargetLengthFit: String, CaseIterable, Sendable {
    /// The total closest to the target, which can run slightly over.
    case nearest
    /// The longest total that does not exceed the target.
    case atMost
}

/// A contiguous stretch of kept eight-counts.
struct TargetLengthRun: Equatable, Sendable {
    let title: String
    let start: Double
    let end: Double
    let units: ClosedRange<Int>
}

struct TargetLengthPlan: Equatable, Sendable {
    let units: [TargetLengthUnit]
    let kept: [Bool]

    /// Kept source seconds.
    var duration: Double {
        zip(units, kept).reduce(0) { $0 + ($1.1 ? $1.0.duration : 0) }
    }

    var removedCount: Int { kept.filter { !$0 }.count }
    var removesAudio: Bool { removedCount > 0 }
    var joinCount: Int { max(0, runs.count - 1) }

    var runs: [TargetLengthRun] {
        var result: [TargetLengthRun] = []
        var first: Int?
        for index in units.indices {
            if kept[index] {
                if first == nil { first = index }
            } else if let lower = first {
                result.append(run(lower...(index - 1)))
                first = nil
            }
        }
        if let lower = first { result.append(run(lower...(units.count - 1))) }
        return result
    }

    private func run(_ range: ClosedRange<Int>) -> TargetLengthRun {
        TargetLengthRun(title: units[range.lowerBound].title, start: units[range.lowerBound].start,
                        end: units[range.upperBound].end, units: range)
    }
}

/// A plan measured on the timeline, where the clip's playback speed applies.
struct TargetLengthPreview: Equatable, Sendable {
    let plan: TargetLengthPlan
    let rate: Double
    /// Timeline clips that the edit replaces.
    let clipCount: Int

    var originalDuration: Double { plan.units.reduce(0) { $0 + $1.duration } / rate }
    var duration: Double { plan.duration / rate }
}

/// Shortens a song to a target length by removing whole eight-counts.
///
/// The first and last eight-counts always stay, so the intro and the ending are kept.
/// Repeated material (a second verse, middle choruses, a bridge) is removed before
/// the first verse and the first chorus. Each cut costs extra, so a few long cuts
/// beat many short ones, and cuts that start or land on a section change or a
/// four-bar phrase beat cuts in the middle of a phrase.
enum TargetLengthEditor {
    static let joinCost = 4.0

    static func units(bounds: [(start: Double, end: Double)],
                      sections: [TargetLengthSection]) -> [TargetLengthUnit] {
        struct Block {
            var title: String
            var start: Double
            var end: Double
            var phraseStarts: [Double]
        }
        // Phrase splitting repeats a title across neighbors; treat those as one section.
        var blocks: [Block] = []
        for section in sections.sorted(by: { $0.start < $1.start })
            where section.start.isFinite && section.end.isFinite && section.end > section.start {
            if let last = blocks.last, last.title == section.title, abs(last.end - section.start) < 0.010 {
                blocks[blocks.count - 1].end = section.end
                blocks[blocks.count - 1].phraseStarts.append(section.start)
            } else {
                blocks.append(Block(title: section.title, start: section.start, end: section.end,
                                    phraseStarts: [section.start]))
            }
        }
        var occurrences: [Int] = []
        var seen: [String: Int] = [:]
        for block in blocks {
            occurrences.append(seen[block.title, default: 0])
            seen[block.title, default: 0] += 1
        }

        var firstUnit: [Int: Int] = [:]
        return bounds.enumerated().map { index, bound in
            let middle = (bound.start + bound.end) / 2
            let blockIndex = blocks.lastIndex { $0.start <= middle } ?? (blocks.isEmpty ? nil : 0)
            let tolerance = min(0.120, max(0, bound.end - bound.start) * 0.1)
            let cost: Double
            if blocks.dropFirst().contains(where: { abs($0.start - bound.start) <= tolerance }) {
                cost = 0
            } else if blocks.contains(where: { $0.phraseStarts.contains { abs($0 - bound.start) <= tolerance } }) {
                cost = 1
            } else if let blockIndex {
                // Eight-counts come in pairs within a four-bar phrase.
                let offset = index - (firstUnit[blockIndex] ?? index)
                cost = offset.isMultiple(of: 2) ? 1 : 2
            } else {
                cost = index.isMultiple(of: 2) ? 1 : 2
            }
            guard let blockIndex else {
                return TargetLengthUnit(start: bound.start, end: bound.end, title: "段落", occurrence: 0,
                                        isFinalOccurrence: true, boundaryCost: cost)
            }
            if firstUnit[blockIndex] == nil { firstUnit[blockIndex] = index }
            let block = blocks[blockIndex]
            return TargetLengthUnit(
                start: bound.start, end: bound.end, title: block.title,
                occurrence: occurrences[blockIndex],
                isFinalOccurrence: occurrences[blockIndex] + 1 == seen[block.title],
                boundaryCost: cost
            )
        }
    }

    /// The penalty for removing one eight-count; lower values go first.
    static func removalCost(_ unit: TargetLengthUnit) -> Double {
        let title = unit.title
        if title.contains("前奏") || title.contains("尾") { return 6 }
        if title.contains("副歌") { return unit.occurrence == 0 ? 5 : (unit.isFinalOccurrence ? 2.5 : 1) }
        if title.contains("主歌") { return unit.occurrence == 0 ? 3 : 1 }
        if title.contains("橋段") { return 1.5 }
        return 2
    }

    /// The number of middle eight-counts to keep for `target` source seconds.
    static func keptMiddleCount(units: [TargetLengthUnit], target: Double, fit: TargetLengthFit) -> Int? {
        guard units.count >= 3, target.isFinite, target > 0 else { return nil }
        let middle = units[1..<(units.count - 1)].map(\.duration).sorted()
        let step = middle[middle.count / 2]
        guard step.isFinite, step > 0 else { return nil }
        let fixed = units[0].duration + units[units.count - 1].duration
        if fit == .atMost, target + 0.000_001 < fixed { return nil }
        let exact = min(Double(middle.count), max(0, (target - fixed) / step))
        let count = fit == .atMost ? Int(floor(exact + 0.000_001)) : Int(exact.rounded())
        return min(middle.count, max(0, count))
    }

    static func plan(units: [TargetLengthUnit], target: Double, fit: TargetLengthFit) -> TargetLengthPlan? {
        guard units.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }),
              let keep = keptMiddleCount(units: units, target: target, fit: fit) else { return nil }
        let count = units.count
        let middleCount = count - 2
        if keep == middleCount {
            let plan = TargetLengthPlan(units: units, kept: Array(repeating: true, count: count))
            return fit == .atMost && plan.duration > target + 0.000_001 ? nil : plan
        }

        let total = units.reduce(0) { $0 + $1.duration }
        let preferredCut = units[0].start + (units[count - 1].end - units[0].start) * 0.6
        let removal = units.map { unit in
            // Break ties toward cutting a little after the middle, keeping the opening intact.
            let distance = abs((unit.start + unit.end) / 2 - preferredCut) / max(total, 1)
            return removalCost(unit) + 0.01 * distance
        }

        // cost[k * 2 + s]: k middle units kept so far; s = 0 when the previous unit was kept.
        let width = (keep + 1) * 2
        var cost = [Double](repeating: .infinity, count: width)
        cost[0] = 0
        var parents = [Int8](repeating: -1, count: count * width)
        for index in 1..<(count - 1) {
            var next = [Double](repeating: .infinity, count: width)
            for kept in 0...keep {
                for state in 0...1 {
                    let current = cost[kept * 2 + state]
                    guard current.isFinite else { continue }
                    if kept < keep {
                        let value = current + (state == 1 ? units[index].boundaryCost : 0)
                        let slot = (kept + 1) * 2
                        if value < next[slot] {
                            next[slot] = value
                            parents[index * width + slot] = Int8(state)
                        }
                    }
                    let value = current + removal[index]
                        + (state == 0 ? joinCost + units[index].boundaryCost : 0)
                    let slot = kept * 2 + 1
                    if value < next[slot] {
                        next[slot] = value
                        parents[index * width + slot] = Int8(state)
                    }
                }
            }
            cost = next
        }

        let landing = units[count - 1].boundaryCost
        let endKept = cost[keep * 2]
        let endRemoved = cost[keep * 2 + 1] + landing
        guard endKept.isFinite || endRemoved.isFinite else { return nil }
        var state = endKept <= endRemoved ? 0 : 1
        var kept = keep
        var flags = [Bool](repeating: true, count: count)
        for index in stride(from: count - 2, through: 1, by: -1) {
            let parent = Int(parents[index * width + kept * 2 + state])
            guard parent >= 0 else { return nil }
            flags[index] = state == 0
            if state == 0 { kept -= 1 }
            state = parent
        }
        guard kept == 0 else { return nil }
        let plan = TargetLengthPlan(units: units, kept: flags)
        return fit == .atMost && plan.duration > target + 0.000_001 ? nil : plan
    }

    /// Reads "2:30", "2:30.5" or "150" as seconds.
    static func parseDuration(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "：", with: ":")
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return nil }
        let numbers = parts.map { Double($0) }
        guard numbers.allSatisfy({ $0 != nil && $0!.isFinite && $0! >= 0 }) else { return nil }
        let seconds = parts.count == 2 ? numbers[0]! * 60 + numbers[1]! : numbers[0]!
        if parts.count == 2, numbers[1]! >= 60 { return nil }
        guard seconds > 0, seconds <= 3_600 else { return nil }
        return seconds
    }

    static func formatDuration(_ seconds: Double) -> String {
        let value = max(0, seconds.rounded())
        return String(format: "%d:%02d", Int(value) / 60, Int(value) % 60)
    }
}
