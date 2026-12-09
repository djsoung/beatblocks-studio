import Foundation

@MainActor
func checkLiteStems(in directory: URL) async throws {
    let rate = 48_000.0
    let frames = Int(rate)
    func tone(_ frequency: Double, _ amplitude: Double) -> SongAudio {
        let samples = (0..<frames).map { frame in
            Float(amplitude * sin(2 * .pi * frequency * Double(frame) / rate))
        }
        return SongAudio(sampleRate: rate, channels: [samples, samples.map { $0 * 0.7 }])
    }
    let original = directory.appendingPathComponent("lite-stem-original.wav")
    try AudioIO.writeFloatingMix(tone(220, 0.3), to: original)
    let originalBytes = try Data(contentsOf: original)
    let frequencies: [StemPart: Double] = [.vocals: 300, .drums: 480, .melody: 660, .bass: 80]
    var paths: [String: String] = [:]
    for (part, frequency) in frequencies {
        let url = directory.appendingPathComponent("lite-stem-\(part.rawValue).wav")
        try AudioIO.writeFloatingMix(tone(frequency, 0.1), to: url)
        paths[part.rawValue] = url.path
    }
    let source = SourceMedia(path: original.path, duration: 1, firstBeat: 0, stemPaths: paths,
                             segments: [], waveform: [])
    let legacy = ClipContinuousSettings(preset: .overdrive, enabled: true, strength: 1, wet: 1, route: [.drums])
    let inherited = TimelineClip(source: source.id, title: "Whole song mask", start: 0, end: 1,
                                 outPreset: .echoOut, continuousFX: legacy, outEffectRoute: [.drums])
    let override = TimelineClip(source: source.id, title: "Clip mask", start: 0, end: 1, position: 1)
    let project = MusicSession(sources: [source], tracks: [TrackLane(name: "Lite Stem", clips: [inherited, override])])
    let saved = try SessionPackage.create(project, chosenDocument: directory.appendingPathComponent("Lite Stem.beatblocks"),
                                          mediaStorage: .copyInProject)

    let model = SessionModel()
    defer { model.stop() }
    model.openSession(saved.document)
    try await settled(model)
    let initial = try model.mixInputs()
    try require(initial.allSatisfy { $0.outEffect == nil && $0.continuousEffect == nil },
                "Lite loaded an effect from the legacy PRO clip")
    try require(model.activeStems(for: inherited) == Set(StemPart.allCases),
                "A clip with effects and no selected stems did not keep the original")

    model.setSourceStemParts([.drums], for: source.id)
    try await settled(model)
    model.isolateStem(.bass, on: override.id)
    try await settled(model)
    let tracks = model.session.tracks
    try require(model.activeStems(for: tracks[0].clips[0]) == [.drums]
                && model.activeStems(for: tracks[0].clips[1]) == [.bass],
                "Lite stem selection did not distinguish the whole song from a single clip")
    model.setClipContinuousFX(ClipContinuousSettings(), on: inherited.id)
    try require(model.session.tracks[0].clips[0].continuousFX == legacy,
                "A disabled Lite control changed the stored PRO effect")
    model.save()
    try await settled(model)

    let reopened = SessionModel()
    defer { reopened.stop() }
    reopened.openSession(saved.document)
    try await settled(reopened)
    let clips = reopened.session.tracks[0].clips
    let mix = try reopened.mixInputs()
    try require(clips[0].continuousFX == legacy && clips[0].outPreset == inherited.outPreset
                && clips[0].outEffectRoute == inherited.outEffectRoute
                && reopened.media(source.id)?.wholeSongStemParts == [.drums]
                && clips[1].stemSelection == [StemPart.bass.rawValue]
                && !reopened.dirty && mix.count == 2
                && mix.allSatisfy { $0.continuousEffect == nil && $0.outEffect == nil },
                "Lite reopen discarded stem or PRO effect metadata or applied a PRO effect")

    let options = SessionExportOptions(filename: "lite-stem-mix", directory: directory.path, format: .wav)
    try require(reopened.performExport(options), "Lite WAV export did not start")
    try await settled(reopened)
    guard let outputURL = options.outputURL else { throw CheckFailure(message: "Expected Lite WAV path") }
    let output = try checkWAV(outputURL, duration: 2)
    let start = 6000
    let end = 18000
    for (clipIndex, frequency) in [480.0, 80.0].enumerated() {
        let expected = tone(frequency, 0.1)
        let base = clipIndex * frames
        try require(zip(output.channels[0][base + start..<base + end], expected.channels[0][start..<end])
            .allSatisfy { abs($0 - $1) < 0.0001 },
                    "Lite export did not contain the selected dry stem at clip \(clipIndex)")
    }

    let before = try temporaryWAVs()
    reopened.playAdjustedSource(source.id, at: 0, settings: SourceAuditionSettings(continuousFX: legacy))
    try await settled(reopened, allowingError: true)
    let rendered = try temporaryWAVs().subtracting(before)
    guard rendered.count == 1, let renderedURL = rendered.first else {
        throw CheckFailure(message: "Lite single-song preview did not prepare isolated audio")
    }
    let audition = try checkWAV(renderedURL, duration: 1)
    let drums = tone(480, 0.1)
    try require(zip(audition.channels[0][start..<end], drums.channels[0][start..<end])
        .allSatisfy { abs($0 - $1) < 0.0001 },
                "Lite single-song playback rendered the wrong stem or applied the continuous effect")
    if !reopened.playing {
        try require(reopened.error == "無法開始播放，請確認 Mac 的音訊輸出。",
                    "Lite single-song playback failed after rendering")
        reopened.error = nil
        print("Lite Stem: audio output unavailable, audition WAV verified")
    }
    reopened.stop()
    reopened.restoreOriginalStems(on: inherited.id)
    try require(reopened.activeStems(for: reopened.session.tracks[0].clips[0]) == Set(StemPart.allCases)
                && reopened.selectedSource?.wholeSongStemParts == [.drums],
                "Restoring one clip reset the whole-song stem selection")
    reopened.restoreSourceStems(for: source.id)
    let unchanged = try Data(contentsOf: original)
    try require(reopened.selectedSource?.wholeSongStemParts == nil
                && reopened.activeStems(for: clips[1]) == [.bass] && unchanged == originalBytes,
                "Restoring the song reset a clip's own stem selection or modified original media")
    print("Lite Stem: selection and restore in both workspaces, preview WAV, export, reopen, and dry legacy effects verified")
}

@MainActor
func checkBundledLiteStemEngine(in directory: URL) async throws {
    let rate = 48_000.0
    let duration = 3.0
    let samples = (0..<Int(rate * duration)).map { frame in
        let t = Double(frame) / rate
        let beat = t.truncatingRemainder(dividingBy: 0.5)
        let kick = 0.25 * exp(-40 * beat) * sin(2 * .pi * 65 * t)
        let melody = 0.12 * sin(2 * .pi * 250 * t)
        return Float(kick + melody)
    }
    let original = SongAudio(sampleRate: rate, channels: [samples, samples.map { $0 * 0.8 }])
    let audioURL = directory.appendingPathComponent("lite-native-engine.wav")
    try AudioIO.writeFloatingMix(original, to: audioURL)
    let source = SourceMedia(path: audioURL.path, duration: duration, firstBeat: 0, segments: [], waveform: [])
    let clip = TimelineClip(source: source.id, title: "Native separator", start: 0, end: duration)
    let project = MusicSession(sources: [source], tracks: [TrackLane(name: "Native separator", clips: [clip])])
    let saved = try SessionPackage.create(project, chosenDocument: directory.appendingPathComponent("Native Lite Stem.beatblocks"),
                                          mediaStorage: .copyInProject)
    let model = SessionModel()
    defer { model.stop() }
    model.openSession(saved.document)
    try await settled(model)
    model.prepareStems(for: clip.id)
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(240)
    while model.busy != nil {
        if clock.now >= deadline { throw CheckFailure(message: "Bundled Lite Stem engine timed out") }
        try await Task.sleep(for: .milliseconds(100))
    }
    try await settled(model)
    guard let paths = model.media(source.id)?.stemPaths,
          Set(paths.keys) == Set(StemPart.allCases.map(\.rawValue)) else {
        throw CheckFailure(message: "Bundled Lite Stem engine did not produce four files")
    }
    defer {
        let folders = Set(paths.values.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            try? FileManager.default.removeItem(at: folder)
        }
    }
    for (part, path) in paths {
        let result = try checkWAV(URL(fileURLWithPath: path), duration: duration, allowSilence: true)
        try require(result.sampleRate == rate && result.channels.count == 2
                    && result.channels.allSatisfy { $0.count == samples.count && $0.allSatisfy(\.isFinite) },
                    "Stem \(part) did not preserve exact stereo shape")
    }
    model.setSourceStemParts([.drums], for: source.id)
    let inputs = try model.mixInputs()
    try require(inputs.count == 1 && inputs[0].audio.channels != original.channels,
                "Bundled Lite Stem did not replace the original mix")
    model.isolateStem(.melody, on: clip.id)
    let overrideInputs = try model.mixInputs()
    try require(overrideInputs.count == 1 && overrideInputs[0].audio.channels != inputs[0].audio.channels,
                "Bundled Lite Stem clip override did not replace the inherited stem")
    model.save()
    try await settled(model)
    let reopened = SessionModel()
    reopened.openSession(saved.document)
    try await settled(reopened)
    let replay = try reopened.mixInputs()
    try require(replay.map(\.audio.channels) == overrideInputs.map(\.audio.channels),
                "Packaged engine outputs lost alignment after project save/reopen")
    print("Bundled Lite Stem engine: actual four-part 48 kHz stereo separation, original replacement, clip override and save/reopen verified")
}

private func temporaryWAVs() throws -> Set<URL> {
    let files = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                            includingPropertiesForKeys: nil)
    return Set(files.filter { $0.lastPathComponent.hasPrefix("beatblocks-") && $0.pathExtension == "wav" })
}
