import Foundation

struct MasteringAnalysisOptions: Sendable {
    enum Target: String, CaseIterable, Sendable {
        case natural, balanced, dance

        var makeupOffset: Double {
            switch self {
            case .natural: -1.5
            case .balanced: 0
            case .dance: 1.5
            }
        }
    }

    var target: Target = .balanced
    var intensity = 1.0
    var seconds = 0
    var adjustDynamics = true
    var adjustLimiter = true
    var ceilingDB: Double?

    func suggestion(for fullMix: SongAudio, at playhead: Double,
                    current: MasteringSettings) -> MasteringSuggestion? {
        let audio: SongAudio
        if seconds == 0 {
            audio = fullMix
        } else {
            let duration = fullMix.duration
            guard duration > 0 else { return nil }
            let start = min(duration, max(0, playhead.isFinite ? playhead : 0))
            let lower = Int((start * fullMix.sampleRate).rounded(.down))
            let upper = min(fullMix.channels.first?.count ?? 0, lower + Int(Double(seconds) * fullMix.sampleRate))
            guard lower < upper else { return nil }
            let slices = fullMix.channels.filter { $0.count >= upper }.map { Array($0[lower..<upper]) }
            audio = SongAudio(sampleRate: fullMix.sampleRate, channels: slices)
        }
        guard let analysis = MasteringAnalyzer.suggest(audio, current: current) else { return nil }
        let amount = intensity.isFinite ? min(1, max(0, intensity)) : 1
        var result = current
        if amount > 0, adjustDynamics {
            let suggested = analysis.settings
            let ratio = 1 + (suggested.ratio - 1) * amount
            let requested = suggested.makeupDB + target.makeupOffset
            let targetCeiling = adjustLimiter ? ceilingDB ?? suggested.ceilingDB : (current.limiterEnabled ? current.ceilingDB : 0)
            let ceiling = targetCeiling.isFinite ? min(0, max(-24, targetCeiling)) : -1
            let gain = min(3, max(-6, min(requested, ceiling - analysis.peakDB))) * amount
            result.dynamicsEnabled = ratio > 1 || abs(gain) >= 0.05
            result.thresholdDB = suggested.thresholdDB
            result.ratio = ratio
            result.attackMS = suggested.attackMS
            result.releaseMS = suggested.releaseMS
            result.makeupDB = gain
        }
        if amount > 0, adjustLimiter {
            result.limiterEnabled = true
            let requested = ceilingDB ?? analysis.settings.ceilingDB
            result.ceilingDB = requested.isFinite ? min(0, max(-24, requested)) : -1
        }
        return MasteringSuggestion(settings: result, peakDB: analysis.peakDB, rmsDB: analysis.rmsDB,
                                   crestDB: analysis.crestDB)
    }
}
