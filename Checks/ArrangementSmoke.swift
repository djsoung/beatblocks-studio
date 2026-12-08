import Combine
import Foundation

@MainActor
func checkArrangement(in directory: URL) async throws {
    try checkArrangementTiming()
    try checkArrangementPadShortcuts()
    let sourceURL = directory.appendingPathComponent("編曲.wav")
    try writeArrangementTone(to: sourceURL, channels: 2)
    let model = SessionModel()
    // The first Finder request starts the queue on Multitrack but cannot load.
    // The second arrives on Arrangement while that worker is still busy.
    model.seedsTimelineOnImport = true
    model.openFromFinder(directory.appendingPathComponent("missing-arrangement-source.wav"))
    model.seedsTimelineOnImport = false
    model.openFromFinder(sourceURL)
    try await settled(model, allowingError: true)
    try require(model.error?.contains("missing-arrangement-source.wav") == true,
                "The mixed-mode import fixture should report the deliberately missing audio")
    model.error = nil
    guard model.session.sources.count == 1, let source = model.session.sources.first else {
        throw CheckFailure(message: "Arrangement fixture import did not supply source audio")
    }
    try require(model.session.tracks.allSatisfy(\.clips.isEmpty),
                "A queued Arrangement Finder import inherited Multitrack's timeline-placement rule")
    model.updateBeatGrid(source.id, bpm: 100, firstBeat: 0)
    try require(model.arrangement.syncTempo, "A new arrangement should have tempo sync on")
    try require(model.assignArrangementPad(0, sourceID: source.id, start: 0, end: 0.6),
                "Could not assign the tone to the first pad")
    try require(model.autoFillArrangementPads(sourceID: source.id, start: 3.61, end: 8.41, beats: 4) == 1,
                "Chopping should fill just one complete four-beat slice in the selected range")
    let chopped = model.arrangement.pads[1]
    try require(abs((chopped?.start ?? 0) - 4.2) < 0.000_001 && abs((chopped?.end ?? 0) - 6.6) < 0.000_001
                && model.arrangement.pads[0]?.end == 0.6, "Chopping used the wrong beat boundary or overwrote a pad")

    guard let scene = model.addArrangementScene(), let longScene = model.addArrangementScene(bars: 8) else {
        throw CheckFailure(message: "Could not make one- and eight-bar scenes")
    }
    try require(model.arrangement.scenes.map(\.autoNamed) == [true, true],
                "Automatically named scenes did not record their name source")
    model.updateArrangementScene(longScene, name: "場景 42")
    try require(model.arrangement.scenes.last?.autoNamed == false,
                "A user-entered name matching the generated name format should still be custom")
    model.toggleArrangementStep(sceneID: scene, pad: 0, step: 0)
    model.toggleArrangementStep(sceneID: scene, pad: 0, step: 8)
    model.toggleArrangementStep(sceneID: longScene, pad: 1, step: 127)
    model.appendArrangementScene(scene)
    model.appendArrangementScene(longScene)

    try await checkArrangementPadAudio(model, in: directory)
    let scenePlayback = ArrangementPlayback.scene(scene)
    let preview = try checkSceneRender(model, playback: scenePlayback, in: directory)
    try checkArrangementTransfer(model, playback: scenePlayback, preview: preview, in: directory)
    try await checkArrangementEditsDuringTimelinePlayback(model, scene: scene)
    try await checkArrangementPlayback(model, playback: scenePlayback, expected: preview)
    try await checkArrangementLegacySave(model, in: directory)
    try await checkSurroundPad(in: directory)
    try checkArrangementMixLimits(in: directory)
    try checkArrangementEnglish()
}

private func checkArrangementPadShortcuts() throws {
    let keycaps = ["1", "2", "3", "4", "Q", "W", "E", "R", "A", "S", "D", "F", "Z", "X", "C", "V"]
    for (index, key) in keycaps.enumerated() {
        try require(ArrangementPadShortcut.index(for: key.lowercased()) == index
                    && ArrangementPadShortcut.index(for: key) == index
                    && ArrangementPadShortcut.key(for: index) == key,
                    "Arrangement pad \(index + 1) did not use keycap \(key) in the expected row")
    }
    for key in ["", "0", "5", "T", "q1", "!", " "] {
        try require(ArrangementPadShortcut.index(for: key) == nil,
                    "An unrelated key was interpreted as an arrangement pad")
    }
    try require(ArrangementPadShortcut.key(for: -1).isEmpty
                && ArrangementPadShortcut.key(for: keycaps.count).isEmpty,
                "An out-of-range arrangement pad returned a shortcut label")
    print("Arrangement pad shortcuts: four rows, casing, unmatched keys, and out-of-range indices verified")
}

private func checkArrangementTiming() throws {
    try require(ArrangementProject.syncRate(projectBPM: 120, sourceBPM: 100) == 1.2 &&
                ArrangementProject.syncRate(projectBPM: 150, sourceBPM: 60) == 1.25 &&
                abs(ArrangementProject.syncRate(projectBPM: 60, sourceBPM: 170) - 120.0 / 170) < 0.000_001 &&
                ArrangementProject.syncRate(projectBPM: 120, sourceBPM: nil) == 1,
                "Tempo-sync rate did not fold half/double time or fall back for unknown BPM")
    let sourceID = UUID()
    var project = ArrangementProject()
    project.pads[0] = ArrangementSample(sourceID: sourceID, start: 0, end: 1.2)
    let intro = ArrangementScene(name: "Intro", bars: 1, hits: Set([0, 4, 8, 12].map {
        ArrangementHit(pad: 0, step: $0)
    }))
    let ending = ArrangementScene(name: "Ending", bars: 8)
    project.scenes = [intro, ending]
    project.song = [.init(sceneID: intro.id, repeats: 2), .init(sceneID: ending.id, repeats: 3)]
    let layout = project.songLayout()
    try require(layout.blocks.map(\.startBar) == [0, 2] && layout.blocks.map(\.bars) == [2, 24]
                && layout.totalBars == 26 && layout.duration == 52,
                "Arrangement song layout ignored scene size, repeat count or tempo")
    guard let synced = project.plan(for: .scene(intro.id), sourceBPMs: [sourceID: 100]) else {
        throw CheckFailure(message: "Could not generate tempo-synced step plan")
    }
    try require(synced.hits.map(\.position) == [0, 0.5, 1, 1.5]
                && synced.hits.allSatisfy { $0.rate == 1.2 && $0.sample.end == 0.6 && $0.length == 0.5 },
                "The tempo-synced gate was not calculated in source time")
    let repeated = project.plan(for: .song, sourceBPMs: [sourceID: 100])
    try require(repeated?.hits.map(\.position) == [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5]
                && repeated?.duration == 52,
                "Repeating a scene shifted its scheduled samples or shortened trailing empty bars")

    let edited = ArrangementHit(pad: 0, step: 2)
    for edit in 0..<24 {
        let addingHit = edit.isMultiple(of: 2)
        if addingHit { project.scenes[0].hits.insert(edited) }
        else { project.scenes[0].hits.remove(edited) }
        guard let current = project.plan(for: .song, sourceBPMs: [sourceID: 100]) else {
            throw CheckFailure(message: "A rapid scene edit made its repeated plan unavailable")
        }
        let atNewStep = current.hits.filter { $0.position == 0.25 || $0.position == 2.25 }
        let atStart = current.hits.first
        let expectedGate = addingHit ? 0.25 : 0.5
        try require(current.hits.count == (addingHit ? 10 : 8) && atNewStep.count == (addingHit ? 2 : 0)
                    && atStart?.length == expectedGate,
                    "Repeated scene instances used stale events or note gates after editing")
    }

    project.syncTempo = false
    let original = project.plan(for: .scene(intro.id), sourceBPMs: [sourceID: 100])
    try require(original?.hits.allSatisfy { $0.rate == 1 && $0.sample.end == 0.5 } == true,
                "Sync off changed the legacy pad gate or playback rate")
    print("Arrangement: tempo folding, source-time gates, repeated scene edits, and proportional song layout verified")
}

private func writeArrangementTone(to url: URL, channels: Int) throws {
    let rate = 48_000.0
    let frames = (0..<Int(20 * rate)).map { frame in
        Float(0.20 * sin(2 * .pi * 440 * Double(frame) / rate))
    }
    let tone = SongAudio(sampleRate: rate, channels: Array(repeating: frames, count: channels))
    let full = RenderClip(start: 0, end: tone.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(tone, clips: [full], to: url)
}

private func checkArrangementSignal(_ audio: SongAudio, in range: Range<Double>, shouldBeAudible: Bool) throws {
    try require(audio.channels.count == 2, "Expected a stereo arrangement render")
    let frames = Int(range.lowerBound * audio.sampleRate)..<Int(range.upperBound * audio.sampleRate)
    guard frames.lowerBound > 0, frames.upperBound <= audio.channels[0].count else {
        throw CheckFailure(message: "Arrangement signal landed outside the requested readback window")
    }
    let samples = audio.channels[0]
    let peak = samples[frames].map { abs($0) }.max() ?? 0
    if shouldBeAudible {
        let crossings = frames.filter { samples[$0 - 1] <= 0 && samples[$0] > 0 }.count
        let frequency = Double(crossings) * audio.sampleRate / Double(frames.count)
        try require(peak > 0.08 && abs(frequency - 440) < 15, "Expected an audible pitch-preserved 440 Hz sample")
    } else {
        try require(peak < 0.000_001, "Expected silence between programmed steps")
    }
}

@MainActor
private func checkArrangementPadAudio(_ model: SessionModel, in directory: URL) async throws {
    let sync = directory.appendingPathComponent("arrangement-pad-sync.wav")
    guard case .mix(let inputs)? = model.arrangementPadPreview(0) else {
        throw CheckFailure(message: "A tempo-synced pad should take the multichannel-safe mixer path")
    }
    try require(inputs.count == 1 && inputs[0].clip.rate == 1.2 && inputs[0].clip.preservePitch,
                "The pad preview dropped the sync ratio or pitch lock")
    _ = try AudioIO.mix(inputs, to: sync)
    let syncedSample = try checkWAV(sync, duration: 0.5)
    try checkArrangementSignal(syncedSample, in: 0.12..<0.38, shouldBeAudible: true)
    guard let firstPad = ArrangementPadShortcut.index(for: "1") else {
        throw CheckFailure(message: "Could not resolve the first sample from its pad shortcut")
    }
    let before = try generatedAuditionWAVs()
    model.previewArrangementPad(firstPad)
    try await settled(model, allowingError: true)
    let rendered = try generatedAuditionWAVs()
    if model.playing {
        let fresh = rendered.subtracting(before)
        guard fresh.count == 1, let padWAV = fresh.first else {
            throw CheckFailure(message: "Playing the pad did not generate a new audition WAV")
        }
        let audition = try checkWAV(padWAV, duration: syncedSample.duration)
        try require(audition.channels == syncedSample.channels && model.arrangementAuditionActive,
                    "The keyed pad's actual audition differed from its sample")
        model.seekSourcePreview(0.35)
        try require(model.sourcePreviewElapsed.map { $0 > 0.3 } == true,
                    "The original pad audition did not seek away from its start")
        model.previewArrangementPad(firstPad)
        let repeated = try generatedAuditionWAVs()
        try require(model.busy == nil && model.playing && model.arrangementAuditionActive
                    && model.sourcePreviewElapsed.map { $0 < 0.2 } == true && repeated == rendered,
                    "Playing the same pad again did not immediately restart its current WAV")
        model.stop()
        print("Arrangement pad audition: keyed sample matches the rendered WAV and repeats from the start")
    } else {
        try require(model.error != nil && !model.arrangementAuditionActive
                    && rendered.subtracting(before).isEmpty,
                    "A failed pad playback still published an active audition or left a preview")
        print("Arrangement pad audition: audio output unavailable, repeat playback unverified")
        model.error = nil
    }
    model.setArrangementSync(false)
    guard case .render(let source, let clip)? = model.arrangementPadPreview(0) else {
        throw CheckFailure(message: "A pad at original speed should take the single-source preview path")
    }
    let original = directory.appendingPathComponent("arrangement-pad-original.wav")
    _ = try AudioIO.render(source, clips: [clip], to: original)
    try checkArrangementSignal(checkWAV(original, duration: 0.6), in: 0.12..<0.38, shouldBeAudible: true)
    model.setArrangementSync(true)
}

@MainActor
private func checkSceneRender(_ model: SessionModel, playback: ArrangementPlayback, in directory: URL) throws -> SongAudio {
    guard let inputs = model.arrangementPreviewInputs(playback) else {
        throw CheckFailure(message: "Could not prepare the arrangement preview mix")
    }
    let url = directory.appendingPathComponent("arrangement-scene.wav")
    _ = try AudioIO.mix(inputs, to: url)
    let preview = try checkWAV(url, duration: 2)
    try checkArrangementSignal(preview, in: 0.12..<0.38, shouldBeAudible: true)
    try checkArrangementSignal(preview, in: 0.60..<0.90, shouldBeAudible: false)
    try checkArrangementSignal(preview, in: 1.12..<1.38, shouldBeAudible: true)
    try checkArrangementSignal(preview, in: 1.60..<1.95, shouldBeAudible: false)
    return preview
}

@MainActor
private func checkArrangementTransfer(_ model: SessionModel, playback: ArrangementPlayback, preview: SongAudio,
                                      in directory: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let before = try encoder.encode(model.session)
    let history = model.historyLabels
    var publications = 0
    let observation = model.$session.dropFirst().sink { _ in publications += 1 }
    defer { observation.cancel() }

    let wasDirty = model.dirty
    try require(!model.insertArrangement(playback, at: 665.5), "A clip extending to 667 seconds passed preflight")
    let rejected = try encoder.encode(model.session)
    try require(rejected == before && model.historyLabels == history && model.dirty == wasDirty
                && publications == 0 && model.status.contains("混音上限"),
                "Rejected insertion changed or published the session, or misreported the limit")

    var missing = model.session
    let originalSource = missing.sources[0]
    let missingClip = TimelineClip(source: UUID(), title: "missing", start: 0, end: 0.5)
    let missingTrackName = "編曲「保留原名」"
    missing.tracks.append(TrackLane(name: missingTrackName, clips: [missingClip]))
    let originalIssue = model.mixLimitIssue(missing)
    try require(originalIssue == "音軌「\(missingTrackName)」缺少原始音檔。",
                "Preflight replaced the specific missing-source error with a mix limit error")
    var stemClip = TimelineClip(source: originalSource.id, title: originalSource.label, start: 0, end: 0.5)
    stemClip.stemSelection = [StemPart.vocals.rawValue]
    missing.tracks[missing.tracks.count - 1].clips = [stemClip]
    let stemIssue = model.mixLimitIssue(missing)
    try require(stemIssue?.contains("部分分離音軌尚未就緒") == true && stemIssue?.contains(originalSource.label) == true,
                "Preflight missed the selected source's missing stem")
    stemClip.stemSelection = nil
    stemClip.outPreset = .echoOut
    stemClip.outEffectRoute = [.vocals]
    missing.tracks[missing.tracks.count - 1].clips = [stemClip]
    let effectIssue = model.mixLimitIssue(missing)
    try require(effectIssue?.contains("收尾效果需要分離音軌") == true && effectIssue?.contains(originalSource.label) == true
                && publications == 0, "Preflight missed the routed tail's missing stem or published a candidate")
    guard let originalIssue, let stemIssue, let effectIssue else {
        throw CheckFailure(message: "Arrangement preflight did not report all missing audio reasons")
    }
    try checkArrangementEnglishIssues(lane: originalIssue, partial: stemIssue, endingEffect: effectIssue,
                                      trackName: missingTrackName, sourceName: originalSource.label)

    try require(model.insertArrangement(playback, at: 665), "A final clip ending at 666.5 seconds failed preflight")
    try require(model.session.duration == 666.5 && model.session.markers.contains(where: { $0.time == 667 })
                && publications == 1 && model.historyLabels.count == history.count + 1,
                "Preflight should ignore trailing marker times and publish one undoable insertion")
    model.undo()
    let afterUndo = try encoder.encode(model.session)
    try require(afterUndo == before, "Undo did not restore the arrangement and blank timeline")

    try require(model.insertArrangement(playback, at: 0), "First arrangement transfer onto an empty timeline failed")
    let clips = model.session.tracks.flatMap(\.clips)
    try require(clips.map(\.position) == [0, 1] && clips.allSatisfy { $0.rateSetting == 1.2 && $0.preservePitch }
                && model.selectedClipIDs == Set(clips.map(\.id)),
                "The transfer changed scene placement, tempo, pitch, or selection")
    let transferred = directory.appendingPathComponent("arrangement-transferred.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: transferred)
    let render = try checkWAV(transferred, duration: 1.5)
    for (inserted, audition) in zip(render.channels, preview.channels) {
        try require(inserted.elementsEqual(audition.prefix(inserted.count)),
                    "Transferred audio did not match the audition before its trailing silence")
    }
    print("Arrangement transfer: 665/665.5 boundaries, no rejected publications, missing assets, placement, WAV and undo verified")
}

@MainActor
private func checkArrangementEditsDuringTimelinePlayback(_ model: SessionModel, scene: UUID) async throws {
    let programmedStep = ArrangementHit(pad: 0, step: 4)
    let originalArrangement = model.arrangement
    let originalClips = model.session.tracks.flatMap(\.clips)
    let originalSelection = model.selectedClipIDs
    guard let clip = originalClips.first else {
        throw CheckFailure(message: "The timeline edit fixture has no clip")
    }
    model.seek(0)
    let before = try generatedAuditionWAVs()
    model.play()
    try await settled(model, allowingError: true)
    let initialFiles = try generatedAuditionWAVs()
    let fresh = initialFiles.subtracting(before)
    guard fresh.count == 1, let originalURL = fresh.first else {
        throw CheckFailure(message: "Preparing the timeline did not produce one new mix WAV")
    }
    let originalMix = try checkWAV(originalURL, duration: 1.5)
    guard model.playing else {
        try require(model.error != nil, "Timeline playback did not begin or explain why")
        model.error = nil
        print("Timeline playback during arrangement edits: audio output unavailable, playback continuity unverified")
        return
    }

    model.tick()
    try require(model.playing && !model.previewingSource, "The real timeline player did not start")
    let history = model.historyLabels
    var playbackPublications: [Bool] = []
    let observation = model.$playing.dropFirst().sink { playbackPublications.append($0) }
    model.toggleArrangementStep(sceneID: scene, pad: programmedStep.pad, step: programmedStep.step)
    let editedArrangement = model.arrangement
    try require(editedArrangement.scenes.first(where: { $0.id == scene })?.hits.contains(programmedStep) == true
                && model.historyLabels.count == history.count + 1 && !model.canRedo,
                "Editing a step did not create one undoable arrangement change")
    model.undo()
    try require(model.arrangement == originalArrangement && model.historyLabels == history && model.canRedo,
                "Undoing an arrangement edit did not restore its pattern or redo history")
    model.redo()
    try require(model.arrangement == editedArrangement && model.historyLabels.count == history.count + 1 && !model.canRedo,
                "Redoing an arrangement edit lost the pattern change")
    model.undo()
    observation.cancel()
    let afterPatternEdits = try generatedAuditionWAVs()
    try require(model.playing && !model.previewingSource && playbackPublications.isEmpty
                && model.selectedClipIDs == originalSelection && model.session.tracks.flatMap(\.clips) == originalClips
                && afterPatternEdits == initialFiles,
                "Pattern edit or history replay interrupted the timeline or changed its rendered WAV or selected clips")

    model.stop()
    model.seek(0)
    model.play()
    let restartedFiles = try generatedAuditionWAVs()
    try require(model.busy == nil && model.playing && restartedFiles == initialFiles,
                "Timeline restart after an arrangement edit did not reuse its existing mix")

    model.setClipGainDB(-6, on: clip.id)
    try require(!model.playing && !model.canRedo && model.arrangement == originalArrangement,
                "An actual clip gain edit should invalidate playback and start a new history branch")
    model.seek(0)
    model.play()
    try await settled(model)
    let editedFiles = try generatedAuditionWAVs().subtracting(initialFiles)
    guard editedFiles.count == 1, let editedURL = editedFiles.first else {
        throw CheckFailure(message: "Restarting after a timeline audio change did not render a fresh mix")
    }
    let editedMix = try checkWAV(editedURL, duration: originalMix.duration)
    let split = Int(0.75 * originalMix.sampleRate)
    let beforeGain = originalMix.channels[0][..<split].map { abs($0) }.max() ?? 0
    let afterGain = editedMix.channels[0][..<split].map { abs($0) }.max() ?? 0
    try require(afterGain > 0 && afterGain < beforeGain * 0.6
                && originalMix.channels[0][split...] == editedMix.channels[0][split...],
                "The new timeline mix did not apply gain to just the edited clip")
    model.stop()
    model.undo()
    try require(model.session.tracks.flatMap(\.clips) == originalClips,
                "Undoing a timeline audio edit did not restore the original clips")
    print("Timeline playback during arrangement edits: continuous transport, undo/redo, WAV reuse and mix invalidation verified")
}

@MainActor
private func checkArrangementPlayback(_ model: SessionModel, playback: ArrangementPlayback,
                                      expected: SongAudio) async throws {
    let before = try generatedAuditionWAVs()
    var previewPublications: [Bool] = []
    let observation = model.$previewingSource.dropFirst().filter { $0 }.sink { _ in
        previewPublications.append(model.playing)
    }
    defer { observation.cancel() }
    model.previewArrangement(playback)
    try await settled(model, allowingError: true)
    let fresh = try generatedAuditionWAVs().subtracting(before)
    if model.playing {
        guard fresh.count == 1, let auditionURL = fresh.first else {
            throw CheckFailure(message: "The arrangement preview did not produce exactly one fresh audition WAV")
        }
        let audition = try checkWAV(auditionURL, duration: 2)
        try require(audition.channels == expected.channels, "The actual preview file differed from the scene mix")
        model.tick()
        try require(model.playing && model.arrangementAuditionActive && model.previewingSource
                    && model.error == nil && previewPublications == [true],
                    "Arrangement audition should be active only with the preview playing")
        let cachedFiles = try generatedAuditionWAVs()
        model.stop()
        model.previewArrangement(playback)
        let replayedFiles = try generatedAuditionWAVs()
        try require(model.busy == nil && model.playing && model.arrangementAuditionActive
                    && previewPublications == [true, true] && replayedFiles == cachedFiles,
                    "An unchanged scene should replay immediately from the latest preview WAV")

        model.setArrangementSync(false)
        try require(!model.arrangementAuditionActive && !model.playing && !model.previewingSource,
                    "Changing arrangement sync did not stop the playing audition")
        model.previewArrangement(playback)
        try await settled(model)
        let renderedAfterEdit = try generatedAuditionWAVs().subtracting(cachedFiles)
        guard let updatedURL = renderedAfterEdit.first, renderedAfterEdit.count == 1 else {
            throw CheckFailure(message: "Changing SYNC should render a different audition WAV on the next play")
        }
        let updated = try checkWAV(updatedURL, duration: 2)
        try require(updated.channels != expected.channels, "The edited scene replayed the old synced audio")
        print("Arrangement audition: real WAV and playback verified, unchanged scene reused, SYNC edit stopped and rerendered")
    } else {
        try require(!model.arrangementAuditionActive && !model.previewingSource && model.error != nil
                    && previewPublications.isEmpty && fresh.isEmpty,
                    "A failed player start published an active audition or left a new preview file")
        print("Arrangement audition: audio output unavailable. Failed start stayed inactive and cleaned up the preview.")
        model.error = nil
    }
    model.setArrangementSync(true)
}

private func generatedAuditionWAVs() throws -> Set<URL> {
    let files = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                             includingPropertiesForKeys: nil)
    return Set(files.filter { $0.lastPathComponent.hasPrefix("beatblocks-") && $0.pathExtension == "wav" })
}

@MainActor
private func checkArrangementLegacySave(_ model: SessionModel, in directory: URL) async throws {
    let encoder = JSONEncoder()
    guard var session = try JSONSerialization.jsonObject(with: encoder.encode(model.session)) as? [String: Any],
          var arrangement = session["arrangement"] as? [String: Any],
          var scenes = arrangement["scenes"] as? [[String: Any]],
          scenes.count == 2 else {
        throw CheckFailure(message: "Arrangement fixture did not save both programmed scenes")
    }
    scenes[0].removeValue(forKey: "autoNamed")
    scenes[1]["autoNamed"] = "false"
    arrangement["scenes"] = scenes
    session["arrangement"] = arrangement
    let damaged = try JSONSerialization.data(withJSONObject: session)
    let loaded = try JSONDecoder().decode(MusicSession.self, from: damaged)
    var expected = model.arrangement
    expected.scenes[0].autoNamed = nil
    expected.scenes[1].autoNamed = nil
    try require(loaded.arrangement == expected && expected.scenes.last?.bars == 8,
                "Missing or malformed generated-name metadata discarded valid arrangement data")
    arrangement.removeValue(forKey: "syncTempo")
    let legacy = try JSONDecoder().decode(ArrangementProject.self, from: JSONSerialization.data(withJSONObject: arrangement))
    try require(!legacy.syncTempo && legacy.pads == expected.pads && legacy.scenes == expected.scenes && legacy.song == expected.song,
                "Legacy arrangements did not keep their original-speed playback and saved scene data")

    let document = directory.appendingPathComponent("arrangement-legacy.beatblocks")
    try damaged.write(to: document)
    let reopened = SessionModel()
    reopened.openSession(document)
    try await settled(reopened)
    reopened.save()
    try await settled(reopened)
    let saved = try JSONDecoder().decode(MusicSession.self, from: Data(contentsOf: document))
    try require(!reopened.dirty && saved.arrangement == expected, "Opening and saving lost pads, scenes, order, or sync")
    let roundTrip = SessionModel()
    roundTrip.openSession(document)
    try await settled(roundTrip)
    try require(roundTrip.arrangement == expected, "A second open did not restore the same arrangement")
    print("Arrangement storage: missing and malformed name metadata, legacy sync, 8 bars and round-trip verified")
}

@MainActor
private func checkSurroundPad(in directory: URL) async throws {
    let url = directory.appendingPathComponent("arrangement-six-channel.wav")
    try writeArrangementTone(to: url, channels: 6)
    let readBack = try AudioIO.load(url)
    try require(readBack.channels.count == 6, "Expected the surround test to start with six actual channels")
    let model = SessionModel()
    model.importSources([url], seedTimeline: false)
    try await settled(model)
    guard let source = model.session.sources.first else { throw CheckFailure(message: "Could not import surround audio") }
    model.updateBeatGrid(source.id, bpm: 100, firstBeat: 0)
    try require(model.assignArrangementPad(0, sourceID: source.id, start: 0, end: 0.6), "Could not assign surround pad")
    guard case .mix(let inputs)? = model.arrangementPadPreview(0), inputs.first?.audio.channels.count == 6 else {
        throw CheckFailure(message: "Stretched surround pad bypassed the downmix path")
    }
    let preview = directory.appendingPathComponent("arrangement-surround-preview.wav")
    _ = try AudioIO.mix(inputs, to: preview)
    try checkArrangementSignal(checkWAV(preview, duration: 0.5), in: 0.12..<0.38, shouldBeAudible: true)
    print("Arrangement pads: pitch-preserved stereo and surround sync renders verified")
}

private func checkArrangementMixLimits(in directory: URL) throws {
    func isRejected(_ check: () throws -> Void) -> Bool {
        do {
            try check()
            return false
        } catch {
            return true
        }
    }

    let frame = 1.0 / 48_000
    let audio = SongAudio(sampleRate: 48_000, channels: [[0.05], [0.05]])
    let impulse = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let dry = MixClip(audio: audio, clip: impulse, position: 0, gain: 1)
    let trackID = UUID()
    let withFX = MixClip(audio: audio, clip: impulse, position: 0, gain: 1, trackID: trackID)
    var effect = TrackEffect.audioUnit(MasterEffect(type: 0, subtype: 0, manufacturer: 0, name: "Fixture"))
    let justWithin = Array(repeating: dry, count: 19_999) + [withFX]
    let exceeding = justWithin + [withFX]
    let duration = try AudioIO.validateMix(justWithin)
    try require(duration == frame && isRejected { try AudioIO.validateMix(exceeding) },
                "The mixer accepted more than 20,000 inputs or rejected exactly 20,000")
    let routed = TrackEffectRender.routing(exceeding, effects: [trackID: effect])
    try require(routed.master.count == 19_999 && routed.groups.count == 1
                && routed.groups.first?.trackID == trackID && routed.groups.first?.clips.count == 2,
                "The plug-in track should enter the main mix as one group")
    try TrackEffectRender.validate(exceeding, effects: [trackID: effect])
    let beyondLimit = MixClip(audio: audio, clip: impulse, position: 667, gain: 1, trackID: trackID)
    try require(isRejected { try TrackEffectRender.validate([beyondLimit], effects: [trackID: effect]) },
                "Validation did not apply the timeline limit to the individual plug-in mix")
    effect.bypassed = true
    try require(isRejected { try TrackEffectRender.validate(exceeding, effects: [trackID: effect]) },
                "A bypassed effect incorrectly grouped its inputs for the main mix limit")

    let unusual = SongAudio(sampleRate: 11_025, channels: [[0.05]])
    let short = RenderClip(start: 0, end: unusual.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let boundary = Double(32_000_000 - 4)
    let within = MixClip(audio: unusual, clip: short, position: (boundary + 0.49) * frame, gain: 1)
    let outside = MixClip(audio: unusual, clip: short, position: (boundary + 0.51) * frame, gain: 1)
    let destination = directory.appendingPathComponent("arrangement-max-frames.wav")
    let expected = try AudioIO.validateMix([within])
    let rendered = try AudioIO.mix([within], to: destination)
    try require(expected == 32_000_000 * frame && rendered == expected,
                "Preflight and render disagreed about output frames at a fractional-rate boundary")
    try require(isRejected { try AudioIO.validateMix([outside]) }
                && isRejected { _ = try AudioIO.mix([outside], to: destination) },
                "Preflight and actual render should both reject a rounded frame past the limit")
    print("Arrangement preflight: track FX grouping and audio renderer frame/count boundaries verified")
}

private func withArrangementEnglish(_ run: () throws -> Void) rethrows {
    let defaults = UserDefaults.standard
    let domainName = UserDefaults.argumentDomain
    let original = defaults.volatileDomain(forName: domainName)
    var english = original
    english["beatblocks.language"] = "en"
    defaults.setVolatileDomain(english, forName: domainName)
    defer { defaults.setVolatileDomain(original, forName: domainName) }
    try run()
}

private func checkArrangementEnglishIssues(lane: String, partial: String, endingEffect: String,
                                           trackName: String, sourceName: String) throws {
    try withArrangementEnglish {
        try require(AppText.status(lane) == "Track “\(trackName)” is missing its source audio.",
                    "English missing-source status did not preserve the track name")
        try require(AppText.status(partial) == "Some stems for “\(sourceName)” are unavailable. Separate the four stems again or restore the original audio.",
                    "English missing-stem status did not preserve the source name")
        try require(AppText.status(endingEffect) == "The ending effect on “\(sourceName)” needs separated stems. Separate the four stems again or route the effect to the full mix.",
                    "English missing-tail-stem status did not preserve the source name")
    }
}

private func checkArrangementEnglish() throws {
    try withArrangementEnglish {
        try require(AppText.label("編曲") == "Arrangement", "Checks did not load the application's English resources")
        try require(AppText.status("已指派取樣墊 1・編曲") == "Pad 1 assigned · 編曲"
                    && AppText.status("已指派取樣墊 2・編\n曲") == "Pad 2 assigned · 編\n曲",
                    "English pad assignment translated or dropped a user's file name")
        try require(AppText.status("已填入 2 個取樣墊，每片 4 拍") == "Filled 2 sample pads at 4 beats per slice"
                    && AppText.status("選取範圍裡沒有完整的 64 拍。") == "The selected range does not contain 64 complete beats."
                    && AppText.status("已將 2 個取樣片段加入多軌") == "Inserted 2 sample clips into multitrack",
                    "English status did not format pad slicing, insufficient range, or transfer")
        try require(AppText.status("已復原「切換編曲 BPM 同步」") == "Undid “Toggle Arrangement BPM Sync”"
                    && AppText.status("已重做「切換編曲 BPM 同步」") == "Redid “Toggle Arrangement BPM Sync”",
                    "English undo/redo did not translate its nested operation name")
    }
    print("Arrangement localization: real English resources, missing source/stems, file names, and undo/redo verified")
}
