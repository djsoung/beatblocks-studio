import Foundation

@MainActor
func checkLiteContinuousFX(in directory: URL) async throws {
    try require(!BuildEdition.isPro, "Lite continuous FX check requires a Lite build")
    let sampleRate = 48_000.0
    let duration = 1.0
    let tone = (0..<Int(sampleRate * duration)).map { frame in
        Float(0.025 * sin(2 * .pi * 200 * Double(frame) / sampleRate))
    }
    let original = SongAudio(sampleRate: sampleRate, channels: [tone, tone.map { $0 * 0.7 }])
    let audioURL = directory.appendingPathComponent("lite-continuous-fx.wav")
    try AudioIO.writeFloatingMix(original, to: audioURL)
    var source = SourceMedia(path: audioURL.path, duration: duration, bpm: 120, firstBeat: 0,
                             segments: [], waveform: [])
    source.wholeSongStemParts = [.drums]
    var clip = TimelineClip(source: source.id, title: "Legacy PRO clip", start: 0, end: duration)
    let legacy = ClipContinuousSettings(preset: .overdrive, enabled: true, strength: 1, wet: 1, route: [.vocals])
    clip.continuousFX = legacy
    clip.stemSelection = [StemPart.bass.rawValue]
    clip.outPreset = .echoOut
    clip.outEffectRoute = [.drums]
    func storedClip(in model: SessionModel) -> TimelineClip? {
        model.session.tracks.lazy.flatMap(\.clips).first { $0.id == clip.id }
    }
    let project = MusicSession(sources: [source], tracks: [TrackLane(name: "Lite FX", clips: [clip])])
    let saved = try SessionPackage.create(project, chosenDocument: directory.appendingPathComponent("Lite FX.beatblocks"),
                                          mediaStorage: .referenceOriginal)
    let model = SessionModel()
    model.openSession(saved.document)
    try await settled(model)
    let loaded = storedClip(in: model)
    try require(loaded?.continuousFX == legacy && loaded?.stemSelection == clip.stemSelection
                && model.media(source.id)?.wholeSongStemParts == source.wholeSongStemParts
                && loaded?.requiredStemParts.isEmpty == true && !model.dirty,
                "Opening a PRO project in Lite changed or required its Stem routing")

    let input = try model.mixInputs()
    try require(input.count == 1 && input[0].audio.channels == original.channels && input[0].additionalAudio.isEmpty
                && input[0].continuousEffect?.settings.route == nil && input[0].continuousEffect?.settings.audible == true
                && input[0].outEffect == nil,
                "Lite did not apply continuous FX to the original full mix, or enabled the PRO tail effect")

    var off = legacy
    off.enabled = false
    off.route = nil
    model.setClipContinuousFX(off, on: clip.id)
    let dry = try model.mixInputs()
    let bypassed = storedClip(in: model)?.continuousFX
    try require(bypassed?.enabled == false && bypassed?.route == legacy.route
                && dry.first?.continuousEffect == nil,
                "Bypassing continuous FX did not retain the legacy PRO route")
    model.setClipContinuousFX(legacy, on: clip.id)
    model.editClip(clip.id) { $0.title = "Renamed in Lite" }
    model.save()
    try await settled(model)

    let reopened = SessionModel()
    defer { reopened.stop() }
    reopened.openSession(saved.document)
    try await settled(reopened)
    let edited = storedClip(in: reopened)
    try require(edited?.title == "Renamed in Lite" && edited?.continuousFX == legacy
                && edited?.outPreset == clip.outPreset && edited?.outEffectRoute == clip.outEffectRoute
                && edited?.stemSelection == clip.stemSelection,
                "Lite did not preserve the effect, Stem or tail metadata when saving and reopening")

    var fullMix = legacy
    fullMix.route = nil
    let render = RenderClip(start: 0, end: duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let effect = ClipContinuousEffect(settings: fullMix, beatLength: 0.5)
    let referenceURL = directory.appendingPathComponent("lite-fx-reference.wav")
    _ = try AudioIO.mix([MixClip(audio: original, clip: render, position: 0, gain: 1, continuousEffect: effect)], to: referenceURL)
    let expected = try checkWAV(referenceURL, duration: duration)
    try require(expected.channels != original.channels, "Continuous FX fixture did not produce a wet signal")
    let options = SessionExportOptions(filename: "lite-fx-export", directory: directory.path, format: .wav)
    guard let exportedURL = options.outputURL, reopened.performExport(options) else {
        throw CheckFailure(message: "Lite WAV export did not start")
    }
    try await settled(reopened)
    let exported = try checkWAV(exportedURL, duration: duration)
    try require(exported.channels == expected.channels, "Lite WAV export lacked the continuous effect")

    func scratchWAVs() throws -> Set<URL> {
        let files = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                includingPropertiesForKeys: nil)
        return Set(files.filter { $0.lastPathComponent.hasPrefix("beatblocks-") && $0.pathExtension == "wav" })
    }
    let before = try scratchWAVs()
    let audition = SourceAuditionSettings(continuousFX: legacy)
    reopened.playAdjustedSource(source.id, at: 0, settings: audition)
    try await settled(reopened, allowingError: true)
    let generated = try scratchWAVs().subtracting(before)
    guard generated.count == 1, let auditionURL = generated.first else {
        throw CheckFailure(message: "Lite single-song continuous FX did not render an audition WAV")
    }
    let wet = try checkWAV(auditionURL, duration: duration)
    try require(wet.channels == expected.channels && audition.continuousFX == legacy && !reopened.dirty,
                "Lite single-song audition altered the project or used something other than the full wet mix")
    print("Lite continuous FX: single-song preview, timeline WAV export, legacy routing, and save/reopen verified")
}
