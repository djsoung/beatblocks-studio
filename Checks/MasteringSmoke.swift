import Foundation

@main
struct MasteringSmoke {
    static func main() {
        let rate = 48_000.0
        func near(_ observed: Float, _ expected: Double, within tolerance: Double = 0.000_005) -> Bool {
            abs(Double(observed) - expected) <= tolerance
        }

        let stereo = SongAudio(sampleRate: rate, channels: [[0.6, -0.3, 0.4], [0.2, 0.3, 0.4]])
        var settings = MasteringSettings()
        precondition(!settings.isActive && MasteringDSP.process(stereo, settings: settings).channels == stereo.channels)
        settings.imagerEnabled = true
        precondition(MasteringDSP.process(stereo, settings: settings).channels == stereo.channels)
        settings.stereoWidth = 0
        let collapsed = MasteringDSP.process(stereo, settings: settings)
        precondition(collapsed.channels[0] == collapsed.channels[1] && near(collapsed.channels[0][0], 0.4))
        settings.stereoWidth = 200
        let widened = MasteringDSP.process(stereo, settings: settings)
        precondition(near(widened.channels[0][0], 0.8) && near(widened.channels[1][0], 0))
        precondition(widened.channels.map { $0[2] } == [0.4, 0.4])
        let mono = SongAudio(sampleRate: rate, channels: [stereo.channels[0]])
        precondition(MasteringDSP.process(mono, settings: settings).channels == mono.channels)

        settings = MasteringSettings()
        settings.dynamicsEnabled = true
        let loudDuration = Int(rate * 0.25)
        let quietDuration = Int(rate * 0.60)
        let loud = Array(repeating: Float(0.8), count: loudDuration)
        let quiet = Array(repeating: Float(0.05), count: quietDuration)
        let switching = loud + quiet
        let levels = SongAudio(sampleRate: rate, channels: [switching, switching.map { $0 / 4 }])
        let compressed = MasteringDSP.process(levels, settings: settings)
        let steadyLevel = pow(10, (-18 + (20 * log10(0.8) + 18) / 2) / 20)
        precondition(near(compressed.channels[0][loudDuration - 1], steadyLevel, within: 0.0001))
        precondition(compressed.channels[0][0] > 0.78 && compressed.channels[0][loudDuration] < 0.03)
        precondition(compressed.channels[0].last! > 0.049)
        precondition(zip(compressed.channels[0], compressed.channels[1]).allSatisfy { $0 * 0.25 == $1 })
        settings.ratio = 1
        precondition(MasteringDSP.process(levels, settings: settings).channels == levels.channels)
        settings.makeupDB = 6
        let makeup = MasteringDSP.process(mono, settings: settings)
        precondition(near(makeup.channels[0][0], 0.6 * pow(10, 6.0 / 20)))

        settings = MasteringSettings()
        settings.limiterEnabled = true
        let cappedAt = pow(10, -1.0 / 20)
        let transients = SongAudio(sampleRate: rate, channels: [
            [1.5, 0.5, -2, -0.5], [0.75, 0.25, -1, -0.25]
        ])
        let limited = MasteringDSP.process(transients, settings: settings)
        precondition(near(limited.channels[0][0], cappedAt) && near(limited.channels[0][2], -cappedAt))
        precondition(limited.channels[0][1] < 0.31 && abs(limited.channels[0][3]) < 0.23)
        precondition(zip(limited.channels[0], limited.channels[1]).allSatisfy { $0 / 2 == $1 })
        precondition(limited.channels.flatMap { $0 }.allSatisfy { abs($0) <= Float(cappedAt) })

        settings.imagerEnabled = true
        settings.stereoWidth = 180
        settings.dynamicsEnabled = true
        settings.ratio = 3
        settings.makeupDB = 12
        let chain = MasteringDSP.process(transients, settings: settings)
        precondition(chain.channels.flatMap { $0 }.allSatisfy { abs($0) <= Float(cappedAt) })
        precondition(chain.sampleRate == rate && chain.channels.map(\.count) == transients.channels.map(\.count))

        settings = MasteringSettings()
        let tone = MasteringTone(enabled: true, midDB: 6)
        settings.tone = tone
        let kernel = (0..<4_800).map { Float(0.1 * sin(Double($0) * 2 * .pi * 1_000 / rate)) }
        let toneAudio = SongAudio(sampleRate: rate, channels: [kernel, kernel])
        let equalized = MasteringDSP.process(toneAudio, settings: settings)
        let tonePeak = equalized.channels[0].suffix(960).map(abs).max() ?? 0
        precondition(near(tonePeak, 0.1 * pow(10, 6.0 / 20), within: 0.000_05))
        precondition(abs(MasteringDSP.toneResponse(at: 1_000, sampleRate: rate, tone: tone) - 6) < 0.000_01)
        precondition(equalized.channels[0] == equalized.channels[1])
        let legacy = try! JSONDecoder().decode(MasteringSettings.self, from: JSONEncoder().encode(MasteringSettings()))
        precondition(legacy.tone == nil)

        var options = MasteringAnalysisOptions()
        let audio = SongAudio(sampleRate: rate, channels: [Array(repeating: 0, count: Int(rate)) + kernel])
        guard let whole = options.suggestion(for: audio, at: 0, current: settings) else {
            preconditionFailure("The complete mix contains a tone.")
        }
        options.seconds = 8
        guard let sample = options.suggestion(for: audio, at: 1, current: settings) else {
            preconditionFailure("The selected window contains a tone.")
        }
        precondition(abs(sample.peakDB - whole.peakDB) < 0.000_01 && sample.rmsDB > whole.rmsDB)
        precondition(options.suggestion(for: audio, at: audio.duration, current: settings) == nil)
        options.target = .natural
        let natural = options.suggestion(for: audio, at: 1, current: settings)
        options.target = .dance
        let dance = options.suggestion(for: audio, at: 1, current: settings)
        precondition((natural?.settings.makeupDB ?? 0) < (dance?.settings.makeupDB ?? 0))
        options.intensity = 0
        precondition(options.suggestion(for: audio, at: 1, current: settings)?.settings == settings)
        print("Mastering: bypass, channel width, dynamics, sample ceiling, EQ response, and analysis target and range verified.")
    }
}
