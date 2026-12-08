import AudioToolbox
import AVFoundation
import Combine
import Darwin
import Foundation

struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(message: message) }
}

func syntheticTrack() -> SongAudio {
    let rate = 44_100.0
    let frames = Int(rate * 24)
    var left = [Float](repeating: 0, count: frames)
    var right = left
    for index in 0..<frames {
        let time = Double(index) / rate
        let phase = time.truncatingRemainder(dividingBy: 0.5)
        let kick = 0.55 * exp(-phase * 65) * sin(phase * 2 * .pi * 62)
        let melodyFrequency = time < 8 || (time >= 16 && time < 20) ? 220.0 : 330.0
        let pad = 0.13 * sin(2 * .pi * melodyFrequency * time)
        left[index] = Float(kick + pad)
        right[index] = Float(kick - pad * 0.8)
    }
    return SongAudio(sampleRate: rate, channels: [left, right])
}

func pulseTrack(secondTempo: Double = 100, secondPhase: Double = 0) -> SongAudio {
    let rate = 12_000.0
    let duration = 60.0
    var samples = [Float](repeating: 0, count: Int(rate * duration))
    var time = 0.21
    var count = 0
    while time < duration {
        let onset = Int((time * rate).rounded())
        let length = min(Int(rate * 0.085), samples.count - onset)
        let accent = count.isMultiple(of: 4) ? 1.0 : 0.75
        for offset in 0..<length {
            let t = Double(offset) / rate
            let low = sin(2 * .pi * (72 * t + 240 * t * t))
            let high = sin(2 * .pi * (1_100 * t + 2_400 * t * t))
            samples[onset + offset] = Float(accent * exp(-85 * t) * (0.63 * low + 0.24 * high))
        }
        count += 1
        time += 60 / (count <= 50 ? 100 : secondTempo)
        if count == 50 { time += secondPhase }
    }
    return SongAudio(sampleRate: rate, channels: [samples])
}

func checkSourceBeatDiagnostics() throws {
    let regular = SongAnalyzer.analyze(pulseTrack())
    guard let regularDiagnostics = regular.beatGridDiagnostics else {
        throw CheckFailure(message: "Regular beat fixture produced no measurement")
    }
    let aligned = regularDiagnostics.check(bpm: 100, firstBeat: 0.21)
    try require(aligned.status == .aligned && aligned.reliableWindowCount >= 3,
                "Regular tempo was flagged against its actual beat grid: \(aligned.status)")
    let shifted = regularDiagnostics.check(bpm: 100, firstBeat: 0.33)
    try require(shifted.status == .shifted,
                "Wrong first-beat offset did not produce a sustained phase warning: \(shifted.status)")

    let tempoChange = SongAnalyzer.analyze(pulseTrack(secondTempo: 106))
    guard let changeDiagnostics = tempoChange.beatGridDiagnostics else {
        throw CheckFailure(message: "Tempo-change fixture produced no measurement")
    }
    let drifting = changeDiagnostics.check(bpm: 100, firstBeat: 0.21)
    try require(drifting.status == .drifting,
                "Sustained tempo change from 100 to 106 BPM was missed: \(drifting.status)")

    let phaseChange = SongAnalyzer.analyze(pulseTrack(secondPhase: 0.12))
    let stepped = phaseChange.beatGridDiagnostics?.check(bpm: 100, firstBeat: 0.21)
    try require(stepped?.status == .drifting, "A persistent 120 ms phase step in the audio was missed")

    let silence = SongAudio(sampleRate: 12_000, channels: [[Float](repeating: 0, count: 12_000 * 15)])
    let unknown = SongAnalyzer.analyze(silence).beatGridDiagnostics?.check(bpm: 100, firstBeat: 0)
    try require(unknown == nil || unknown?.status == .uncertain, "Silence produced a confident beat warning")
    print("Beat analysis: steady pulses, shifted first beat, sustained tempo/phase changes and silence verified")
}

@discardableResult
func verifyAnalysis(_ audio: SongAudio, name: String, cues: [Double] = []) throws -> SongAnalysis {
    let result = SongAnalyzer.analyze(audio, cueTimes: cues)
    try require(!result.sections.isEmpty, "\(name): needs at least one section")
    try require(!result.waveform.isEmpty, "\(name): waveform is missing")
    try require(result.waveform.allSatisfy { $0.isFinite }, "\(name): invalid waveform")
    try require(result.firstBeat.isFinite && result.firstBeat >= 0, "\(name): invalid beat origin")
    if let bpm = result.bpm {
        try require(bpm.isFinite && bpm >= 40 && bpm <= 240, "\(name): invalid tempo \(bpm)")
    }
    for section in result.sections {
        try require(section.start >= 0 && section.start < section.end, "\(name): invalid section")
        try require(section.end <= audio.duration + 0.001, "\(name): section extends past end")
    }
    for (left, right) in zip(result.sections, result.sections.dropFirst()) {
        try require(left.end <= right.start + 0.001, "\(name): overlapping source sections")
    }
    let tempo = result.bpm.map { String(format: "%.2f", $0) } ?? "unknown"
    print("\(name): \(String(format: "%.3f", audio.duration)) s, BPM \(tempo), first beat \(String(format: "%.3f", result.firstBeat))")
    for section in result.sections {
        print("  \(section.title) \(String(format: "%.3f", section.start))–\(String(format: "%.3f", section.end))")
    }
    return result
}

func checkWAV(_ url: URL, duration: Double) throws -> SongAudio {
    let output = try AudioIO.load(url)
    try require(abs(output.duration - duration) < 0.003, "Unexpected WAV duration \(output.duration), expected \(duration)")
    try require(!output.channels.isEmpty, "Missing WAV channels")
    let peak = output.channels.reduce(Float(0)) { overall, channel in
        max(overall, channel.reduce(Float(0)) { max($0, abs($1)) })
    }
    try require(peak.isFinite && peak > 0 && peak <= 1.001, "Invalid WAV peak \(peak)")
    return output
}

func checkRender(_ audio: SongAudio, in directory: URL) throws {
    let destination = directory.appendingPathComponent("sequence.wav")
    let clips = [
        RenderClip(start: 0.5, end: 2.5, fadeIn: 0.08, fadeOut: 0, crossfade: 0),
        RenderClip(start: 5, end: 6.5, fadeIn: 0, fadeOut: 0.1, crossfade: 0.12)
    ]
    let reported = try AudioIO.render(audio, clips: clips, to: destination)
    try require(abs(reported - 3.38) < 0.003, "Unexpected crossfade duration \(reported)")
    let rendered = try checkWAV(destination, duration: reported)
    for channel in rendered.channels {
        try require(abs(channel.first ?? 1) < 0.01, "Missing fade-in")
        try require(abs(channel.last ?? 1) < 0.01, "Missing fade-out")
    }
    print("Sequence: crossfade duration, WAV reload, head and tail fades verified")
}

func checkMix(_ audio: SongAudio, in directory: URL) throws {
    let destination = directory.appendingPathComponent("multitrack.wav")
    let first = MixClip(
        audio: audio,
        clip: RenderClip(start: 0, end: 1, fadeIn: 0.02, fadeOut: 0.02, crossfade: 0),
        position: 0.25, gain: 0.6
    )
    let second = MixClip(
        audio: audio,
        clip: RenderClip(start: 8, end: 9.5, fadeIn: 0.02, fadeOut: 0.02, crossfade: 0),
        position: 0.75, gain: 0.3
    )
    let reported = try AudioIO.mix([first, second], to: destination)
    try require(abs(reported - 2.25) < 0.003, "Unexpected mix duration \(reported)")
    let mixed = try checkWAV(destination, duration: reported)
    guard let firstChannel = mixed.channels.first else { throw CheckFailure(message: "Mix has no channels") }
    let secondsPerFrame = 1 / mixed.sampleRate
    var leadingMax: Float = 0
    var overlapMax: Float = 0
    for (index, sample) in firstChannel.enumerated() {
        let time = Double(index) * secondsPerFrame
        if time < 0.24 { leadingMax = max(leadingMax, abs(sample)) }
        if time > 0.80 && time < 1.20 { overlapMax = max(overlapMax, abs(sample)) }
    }
    try require(leadingMax < 0.0001, "Mix did not preserve clip position")
    try require(overlapMax > 0.02, "Overlapping clips did not produce an audible signal")
    print("Multitrack: clip positions, overlap and WAV duration verified")
}

func checkPlaybackRate(in directory: URL) throws {
    let sampleRate = 48_000.0
    let tone = (0..<144_000).map { index in
        Float(0.35 * sin(2 * .pi * 440 * Double(index) / sampleRate))
    }
    let audio = SongAudio(sampleRate: sampleRate, channels: [tone])
    for (locked, expectedHz) in [(true, 440.0), (false, 660.0)] {
        let clip = RenderClip(start: 0, end: 3, fadeIn: 0.06, fadeOut: 0.06, crossfade: 0,
                              rate: 1.5, preservePitch: locked)
        let file = directory.appendingPathComponent(locked ? "pitch-locked.wav" : "varispeed.wav")
        let duration = try AudioIO.render(audio, clips: [clip], to: file)
        let output = try checkWAV(file, duration: 2)
        try require(abs(duration - 2) < 0.001 && abs(toneFrequency(output) - expectedHz) < 15,
                    "1.5x playback returned an unexpected duration or pitch (pitch lock \(locked))")
    }

    let slow = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0,
                          rate: 0.5, preservePitch: true)
    let mixed = directory.appendingPathComponent("slow-multitrack.wav")
    let duration = try AudioIO.mix([MixClip(audio: audio, clip: slow, position: 0.25, gain: 1)], to: mixed)
    let output = try checkWAV(mixed, duration: 2.25)
    try require(abs(duration - 2.25) < 0.001 && abs(toneFrequency(output) - 440) < 15,
                "0.5x mix did not preserve the pitch and output-time clip length")
    print("Playback rate: 1.5x preserve-pitch vs varispeed, and 0.5x multitrack tempo verified by WAV duration and frequency")
}

func checkAnchoredFadeAudio(in directory: URL) throws {
    let rate = 48_000.0
    let frameCount = Int(4 * rate)
    let left = SongAudio(sampleRate: rate, channels: [[Float](repeating: 0.2, count: frameCount)])
    let right = SongAudio(sampleRate: rate, channels: [[Float](repeating: 0.6, count: frameCount)])
    let whole = RenderClip(start: 0, end: 4, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let output = directory.appendingPathComponent("anchored-crossfade.wav")
    let tracks = [
        MixClip(audio: left, clip: whole, position: 0, gain: 1,
                timelineFades: [TimelineFade(start: 2, end: 3, fadeIn: false)]),
        MixClip(audio: right, clip: whole, position: 1, gain: 1,
                timelineFades: [TimelineFade(start: 2, end: 3, fadeIn: true)])
    ]
    let duration = try AudioIO.mix(tracks, to: output)
    let rendered = try checkWAV(output, duration: 5)
    guard let samples = rendered.channels.first else { throw CheckFailure(message: "No anchored crossfade audio samples") }
    let expected: [(Double, Float)] = [(1.5, 0.2), (2.25, 0.2625), (2.5, 0.4), (2.75, 0.5375), (3.5, 0.6)]
    try require(abs(duration - 5) < 0.001 && expected.allSatisfy { time, amplitude in
        abs(samples[Int(time * rendered.sampleRate)] - amplitude) < 0.002
    }, "Anchored fade did not isolate the intended transition window inside the longer overlap")
    print("Crossfade DSP: fixed window only, smooth sample weights and complete timeline duration verified")
}

func toneFrequency(_ audio: SongAudio) -> Double {
    guard let channel = audio.channels.first else { return 0 }
    let first = Int(0.6 * audio.sampleRate)
    let last = min(channel.count, Int(1.4 * audio.sampleRate))
    guard last > first else { return 0 }
    let crossings = (first..<last).filter { channel[$0 - 1] <= 0 && channel[$0] > 0 }.count
    return Double(crossings) * audio.sampleRate / Double(last - first)
}

func checkRealSong(_ location: String, in directory: URL) throws {
    let url = URL(fileURLWithPath: location)
    let song = try AudioIO.load(url)
    let cues = AudioIO.cueTimes(url)
    let analysis = try verifyAnalysis(song, name: "水哥", cues: cues)
    if let bpm = analysis.bpm, let diagnostics = analysis.beatGridDiagnostics {
        let result = diagnostics.check(bpm: bpm, firstBeat: analysis.firstBeat)
        print("水哥: source beat measurement \(result.status), \(result.reliableWindowCount) reliable windows")
    }
    if !cues.isEmpty {
        try require(analysis.sections.contains { $0.title == "副歌" && abs($0.start - 57.588) < 0.5 },
                    "Expected the first chorus near the embedded cue")
        let corrected = SongAnalyzer.analyze(song, cueTimes: cues,
            beatGridOverride: BeatGridOverride(bpm: 102, firstBeat: 1.09))
        try require(corrected.bpm == 102 && corrected.firstBeat == 1.09
                    && corrected.sections.contains { abs($0.start - 19.913529) < 0.002 },
                    "Water analysis ignored the corrected beat grid near the first verse")
        print("水哥: rerunning at 102 BPM with first beat 1.090 s uses verse cut near 19.914 s")
    }
    try require(abs(song.duration - 211.226) < 0.05, "Unexpected duration for 水哥")
    let clips = [
        RenderClip(start: 0, end: 10.502, fadeIn: 0.012, fadeOut: 0, crossfade: 0),
        RenderClip(start: 19.914, end: 38.417, fadeIn: 0, fadeOut: 0, crossfade: 0.01),
        RenderClip(start: 198.417, end: song.duration, fadeIn: 0, fadeOut: 0.05, crossfade: 0.01)
    ]
    let file = directory.appendingPathComponent("real-song-preview.wav")
    let duration = try AudioIO.render(song, clips: clips, to: file)
    let expected = 10.502 + (38.417 - 19.914) + (song.duration - 198.417) - 0.02
    try require(abs(duration - expected) < 0.003, "Unexpected 水哥 render duration \(duration)")
    _ = try checkWAV(file, duration: duration)
    print("水哥: reopened \(String(format: "%.3f", duration)) s arrangement export")
}


@MainActor
func settled(_ model: SessionModel, allowingError: Bool = false) async throws {
    let deadline = Date().addingTimeInterval(30)
    while model.busy != nil {
        if Date() > deadline { throw CheckFailure(message: "Session operation timed out") }
        try await Task.sleep(for: .milliseconds(25))
    }
    if !allowingError, let error = model.error { throw CheckFailure(message: error) }
}

@MainActor
func importFixtureSources(_ urls: [URL], into model: SessionModel) async throws {
    model.importSources(urls)
    try await settled(model)
    let seeded = Set(model.session.tracks.flatMap(\.clips).map(\.id))
    // Most fixtures arrange their own clips. First-placement behavior has a separate test.
    if !seeded.isEmpty {
        model.selectClips(seeded)
        model.removeClip()
    }
}

@MainActor
func checkSessionModel(_ audio: SongAudio, in directory: URL) async throws {
    let source = directory.appendingPathComponent("source.wav")
    let full = RenderClip(start: 0, end: audio.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(audio, clips: [full], to: source)

    let model = SessionModel()
    try await importFixtureSources([source], into: model)
    try require(model.session.sources.count == 1, "Source did not enter the session")
    try require(model.session.tracks.count >= 2, "Default session does not have two tracks")
    guard let media = model.session.sources.first,
          let first = media.segments.first, let last = media.segments.last else {
        throw CheckFailure(message: "Imported source has no editable segments")
    }

    let main = model.session.tracks[0].id
    let extra = model.session.tracks[1].id
    try require(model.session.tracks.allSatisfy { !$0.automatic }, "New projects should start in free-placement mode")
    model.editTrack(main) { $0.automatic = true }
    model.add(last.id, to: main)
    model.add(first.id, to: main)
    try require(model.session.tracks[0].clips.count == 2, "Section tool did not populate the timeline")
    let left = model.session.tracks[0].clips[0]
    let right = model.session.tracks[0].clips[1]
    try require(model.session.tracks[0].beatLocked && abs(right.position - left.finish) < 0.0001,
                "Automatic beat lock shortened two clips from the same song")
    model.editTrack(main) { $0.clips = [right, left] }
    let reordered = model.session.tracks[0].clips
    try require(reordered.count == 2 && reordered[0].id == right.id
                && abs(reordered[1].position - reordered[0].finish) < 0.0001
                && abs(reordered[1].finish - (left.duration + right.duration)) < 0.0001,
                "Reordering on a beat-locked track shortened or overlapped the music")
    model.undo()
    model.setBeatLock(on: main, enabled: false)
    let unlocked = model.session.tracks[0]
    try require(!unlocked.beatLocked && unlocked.overlap(before: 1) > 0 && unlocked.overlap(before: 1) <= 0.06,
                "Unlocking an automatic lane did not restore its short crossfade")
    model.setBeatLock(on: main, enabled: true)
    model.move(right.id, to: extra, at: 2)
    try require(model.session.tracks[0].clips.count == 1 && model.session.tracks[1].clips.count == 1,
                "Moving a clip did not transfer to the destination track")
    model.editClip(right.id) { clip in
        clip.fadeIn = 0.09
        clip.fadeOut = 0.15
    }

    let path = directory.appendingPathComponent("arrangement.beatblocks")
    let encoded = try JSONEncoder().encode(model.session)
    guard var priorDocument = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
        throw CheckFailure(message: "Could not prepare a v1 project fixture")
    }
    priorDocument["version"] = 1
    priorDocument.removeValue(forKey: "markers")
    guard let priorTracks = priorDocument["tracks"] as? [[String: Any]] else {
        throw CheckFailure(message: "Could not prepare v1 tracks without beat-lock settings")
    }
    priorDocument["tracks"] = priorTracks.map { track in
        var prior = track
        prior.removeValue(forKey: "beatLocked")
        prior.removeValue(forKey: "beatLockSetting")
        return prior
    }
    try JSONSerialization.data(withJSONObject: priorDocument).write(to: path)
    let reopened = SessionModel()
    reopened.openSession(path)
    try await settled(reopened)
    guard let clip = reopened.session.tracks[1].clips.first else {
        throw CheckFailure(message: "Reopened session is missing the moved clip")
    }
    try require(clip.id == right.id && clip.fadeIn == 0.09 && clip.fadeOut == 0.15,
                "Reopened session lost the arrangement or fades")
    reopened.editTrack(extra) { $0.volume = 0.6 }
    reopened.save()
    let saved = try JSONDecoder().decode(MusicSession.self, from: Data(contentsOf: path))
    try require(saved.tracks[1].volume == 0.6 && !reopened.dirty,
                "Saving the reopened project did not persist the track gain")
    try require(reopened.session.tracks.allSatisfy(\.beatLocked), "Older sessions did not get the intended beat-lock default")
    print("Session: same-song auto reordering, lock toggle, moved clip, fades, reopen and save verified")

    try require(reopened.session.markers.isEmpty, "A v1 project without markers did not load empty markers")
    reopened.playhead = 2.75
    reopened.addSessionMarker()
    guard let marker = reopened.session.markers.first else {
        throw CheckFailure(message: "Adding a timeline marker did not create one")
    }
    try require(abs(marker.time - 2.75) < 0.0001, "Marker was placed away from the playhead")
    reopened.save()
    let markerRoundTrip = try JSONDecoder().decode(MusicSession.self, from: Data(contentsOf: path))
    try require(markerRoundTrip.markers.count == 1 && markerRoundTrip.markers.first?.id == marker.id
                && markerRoundTrip.markers.first?.title == marker.title
                && markerRoundTrip.markers.first?.time == marker.time, "Marker did not round-trip in saved JSON")
    reopened.removeMarker(marker.id)
    try require(reopened.session.markers.isEmpty, "Marker removal failed")
    reopened.undo()
    try require(reopened.session.markers.first?.id == marker.id, "Undo did not restore the marker")
    print("Markers: v1 compatibility, placement, round-trip and undo verified")

    try checkEditing(reopened, media: media, clip: clip, main: main, extra: extra)
    try checkEightCountSelection(reopened, media: media, segment: first)
    try await checkSourceMarkersAndOutPreset(source, duration: audio.duration, in: directory)
    try await checkBeatLock(source)
    try await checkReanalysis(source)
    try await checkGroupEditing(source, in: directory)
}

@MainActor
func checkEightCountSelection(_ model: SessionModel, media: SourceMedia, segment: SourceSegment) throws {
    guard let bpm = media.bpm, bpm > 0 else { throw CheckFailure(message: "Eight-count fixture needs a tempo") }
    let beat = 60 / bpm
    let gridStart = media.firstBeat + 4 * beat
    let sourceStart = gridStart - 0.12
    let sourceEnd = gridStart + 32.45 * beat
    let timelineStart = 3.125
    let neighborPosition = 28.75

    model.addTrack()
    guard let track = model.selectedTrack?.id else { throw CheckFailure(message: "Eight-count fixture needs a track") }
    if model.beatSnap { model.toggleSnap() }
    model.add(segment.id, to: track, at: neighborPosition)
    guard let neighbor = model.selectedClip else { throw CheckFailure(message: "Neighboring clip was missing") }
    model.add(segment.id, to: track, at: timelineStart)
    guard let item = model.selectedClip else { throw CheckFailure(message: "Eight-count fixture clip was missing") }
    model.editClip(item.id) { clip in
        clip.start = sourceStart
        clip.end = sourceEnd
    }
    guard let original = model.selectedClip else { throw CheckFailure(message: "Edited eight-count clip was missing") }
    let slices = model.eightCountSlices(for: original)
    try require(slices.map(\.index) == [1, 2, 3, 4, 5], "Eight-count slices are not complete and one-based")
    try require(!slices.dropLast().contains { $0.isPartial } && slices.last?.isPartial == true,
                "Eight-count slices did not distinguish the partial tail")
    try require(abs(slices[0].start - sourceStart) < 0.0001 && abs(slices[0].end - (gridStart + 8 * beat)) < 0.0001
                && abs(slices[4].end - sourceEnd) < 0.0001, "Eight-count boundary lost the pickup or clipped the tail")
    for (first, second) in zip(slices, slices.dropFirst()) {
        try require(abs(first.end - second.start) < 0.0001, "Eight-count boundaries have a gap or overlap")
    }

    let cases: [(indexes: Set<Int>, retained: [ClosedRange<Int>])] = [
        ([1, 2], [1...2]),
        ([3, 4], [3...4]),
        ([4, 1], [1...1, 4...4])
    ]
    for selection in cases {
        model.select(original.id, track: track)
        model.keepEightCounts(selection.indexes)
        let edited = model.session.tracks.first { $0.id == track }?.clips ?? []
        let runs = edited.filter { $0.id != neighbor.id }.sorted { $0.position < $1.position }
        try require(runs.count == selection.retained.count && Set(runs.map(\.id)).count == runs.count,
                    "Keeping \(selection.indexes.sorted()) produced the wrong number of clip runs")
        try require(abs((runs.first?.position ?? -1) - timelineStart) < 0.0001,
                    "Keeping \(selection.indexes.sorted()) moved the original timeline start")
        for (run, range) in zip(runs, selection.retained) {
            try require(run.source == original.source && abs(run.start - slices[range.lowerBound - 1].start) < 0.0001
                        && abs(run.end - slices[range.upperBound - 1].end) < 0.0001,
                        "Kept clip runs did not match the selected source ranges in order")
        }
        if runs.count == 2 {
            let overlap = runs[0].finish - runs[1].position
            try require(abs(overlap) < 0.0001,
                        "Beat-locked selection shortened the separated eight-counts at the join")
        }
        try require(edited.first { $0.id == neighbor.id }?.position == neighborPosition,
                    "Eight-count selection moved an unrelated clip on the same track")
        model.undo()
        let restored = model.session.tracks.first { $0.id == track }?.clips ?? []
        let complete = restored.first { $0.id == original.id }
        try require(restored.count == 2 && complete?.start == original.start && complete?.end == original.end
                    && complete?.position == original.position, "Undo did not restore the entire original clip")
    }
    model.setBeatLock(on: track, enabled: false)
    model.select(original.id, track: track)
    model.keepEightCounts([1, 4])
    let unlocked = model.session.tracks.first { $0.id == track }?.clips.filter { $0.id != neighbor.id } ?? []
    try require(unlocked.count == 2 && unlocked[0].finish - unlocked[1].position > 0
                && unlocked[0].finish - unlocked[1].position <= 0.025,
                "Unlocking a lane did not allow a short crossfade between separated eight-counts")
    print("Eight counts: pickup, partial tail, 1+2, 3+4, 1+4, locked duration, unlocked splice and undo verified")
}

@MainActor
func checkBeatLock(_ source: URL) async throws {
    let model = SessionModel()
    try await importFixtureSources([source], into: model)
    guard let media = model.session.sources.first, let segment = media.segments.first else {
        throw CheckFailure(message: "Beat-lock fixture source was missing")
    }
    let bpm = 120.0
    let firstBeat = 0.12
    model.addTrack()
    guard let track = model.selectedTrack, track.beatLocked else {
        throw CheckFailure(message: "New lane did not default to beat lock")
    }
    model.updateBeatGrid(media.id, bpm: bpm, firstBeat: firstBeat)
    try require(model.media(media.id)?.bpm == bpm && model.media(media.id)?.firstBeat == firstBeat,
                "Manual beat-grid adjustment did not update both BPM and phase")
    model.undo()
    try require(model.media(media.id)?.bpm == media.bpm && model.media(media.id)?.firstBeat == media.firstBeat,
                "Undo did not restore the analyzed beat grid")
    model.updateBeatGrid(media.id, bpm: bpm, firstBeat: firstBeat)

    if model.beatSnap { model.toggleSnap() }
    model.add(segment.id, to: track.id, at: 6)
    guard let incoming = model.selectedClip else { throw CheckFailure(message: "Phase fixture clip was missing") }
    model.editClip(incoming.id) { item in
        item.start = 0.27
        item.end = 3.27
    }
    model.toggleSnap()
    let referenceFree = model.dropPreview(incoming.id, isSource: false, track: track.id, at: 2.1)
    try require(abs((referenceFree?.position ?? -1) - 2.15) < 0.0001,
                "Standalone placement ignored the selected clip's source beat phase")

    model.toggleSnap()
    model.add(segment.id, to: track.id, at: 1)
    guard let anchor = model.selectedClip else { throw CheckFailure(message: "Same-song phase anchor was missing") }
    model.editClip(anchor.id) { item in
        item.start = 0
        item.end = 0.75
    }
    model.toggleSnap()
    let reference = model.dropPreview(incoming.id, isSource: false, track: track.id, at: 2.23)
    try require(abs((reference?.position ?? -1) - 2.27) < 0.0001,
                "Same-song placement did not inherit the previous clip's beat phase")
    model.move(incoming.id, to: track.id, at: 2.23)
    try require(model.selectedClip?.position == reference?.position, "Phase-locked drop and preview disagreed")

    model.addTrack()
    guard let otherLane = model.selectedTrack?.id else { throw CheckFailure(message: "Cross-lane phase fixture was missing") }
    let acrossLanes = model.dropPreview(incoming.id, isSource: false, track: otherLane, at: 2.23)
    try require(acrossLanes?.position == reference?.position, "Phase lock lost the same-song reference on another lane")

    model.editClip(anchor.id) { $0.end = 2 }
    model.resizeCrossfade(on: track.id, incoming: incoming.id, seconds: 0.3)
    guard let forced = model.session.tracks.first(where: { $0.id == track.id }) else {
        throw CheckFailure(message: "Beat-locked crossfade lane was missing")
    }
    let window = model.crossfadeWindows(in: forced).first { $0.incomingClipID == incoming.id }
    try require(forced.beatLocked && abs((window?.duration ?? -1) - 0.3) < 0.0001
                && abs((forced.clips.first { $0.id == incoming.id }?.position ?? -1) - 2.27) < 0.0001,
                "Resizing fixed crossfade moved the incoming beat-locked clip")
    model.undo()
    print("Beat lock: corrected BPM and phase, same-song snap, preview parity and manual overlap verified")
    try await checkJoinTiming(model, source: source, track: track.id, left: anchor.id, right: incoming.id)
}

@MainActor
func checkMagnetPreview(in directory: URL) async throws {
    let rate = 48_000.0
    let audio = SongAudio(sampleRate: rate, channels: [[Float](repeating: 0, count: Int(5 * rate))])
    let render = RenderClip(start: 0, end: 5, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let firstURL = directory.appendingPathComponent("magnet-first.wav")
    let secondURL = directory.appendingPathComponent("magnet-second.wav")
    _ = try AudioIO.render(audio, clips: [render], to: firstURL)
    _ = try AudioIO.render(audio, clips: [render], to: secondURL)
    let sourceA = SourceMedia(path: firstURL.path, duration: 5, bpm: 120, firstBeat: 0.12, segments: [], waveform: [])
    let sourceB = SourceMedia(path: secondURL.path, duration: 5, bpm: 96, firstBeat: 0.32, segments: [], waveform: [])
    let anchor = TimelineClip(source: sourceA.id, title: "Anchor downbeat", start: 0.02, end: 4.02, position: 10)
    var moving = TimelineClip(source: sourceB.id, title: "Incoming downbeat", start: 0.17, end: 3.17, position: 4)
    moving.rate = 1.25
    let mark = SessionMarker(time: 20.36, title: "Cue")
    let fixedLane = TrackLane(name: "Anchor", clips: [anchor])
    let dragLane = TrackLane(name: "Incoming", clips: [moving])
    var project = MusicSession(sources: [sourceA, sourceB], tracks: [fixedLane, dragLane])
    project.markers = [mark]
    let url = directory.appendingPathComponent("magnet.beatblocks")
    try JSONEncoder().encode(project).write(to: url)
    let model = SessionModel()
    model.openSession(url)
    try await settled(model)
    model.select(moving.id, track: dragLane.id)

    func preview(at time: Double, scale: Double = 17) -> (clip: TimelineClip?, guide: TimelineSnapGuide?) {
        let result = model.movePreviewWithSnap(moving.id, to: dragLane.id, at: time, snapTolerance: min(0.45, 14 / scale))
        return (result.placements.first?.clip, result.guide)
    }

    let captured = preview(at: 9.65)
    try require(captured.guide?.target == .firstBeat && abs((captured.guide?.time ?? 0) - 10.1) < 0.000_001
                && abs((captured.clip?.position ?? 0) - 9.98) < 0.000_001,
                "A cross-track first beat within normal zoom range did not outrank the nearby edge")
    model.move(moving.id, to: dragLane.id, at: 9.65, snapTolerance: 0.45)
    try require(model.selectedClip?.position == captured.clip?.position, "Magnet preview and actual drop disagreed")

    let edge = preview(at: 14.26)
    let marker = preview(at: 20.06)
    let beat = preview(at: 2.40)
    try require(edge.guide == TimelineSnapGuide(time: anchor.finish, target: .edge)
                && abs((edge.clip?.position ?? 0) - anchor.finish) < 0.000_001,
                "A cross-track edge was rejected or its guide was misplaced")
    try require(marker.guide == TimelineSnapGuide(time: mark.time, target: .marker)
                && abs((marker.clip?.position ?? 0) - mark.time) < 0.000_001,
                "Marker snapping did not follow the chosen marker")
    try require(beat.guide?.target == .beat && abs((beat.clip?.position ?? 0) - 2.38) < 0.000_001
                && abs((beat.guide?.time ?? 0) - 2.50) < 0.000_001,
                "Unattached beat snapping reported a point outside the clip's beat phase")

    let deepScale = 3_072_000.0
    try require(preview(at: 9.980002, scale: deepScale).guide?.target == .firstBeat
                && preview(at: 9.980012, scale: deepScale).guide == nil,
                "Maximum zoom did not use the visible capture radius")
    model.move(moving.id, to: dragLane.id, at: 9.980012, snapTolerance: 14 / deepScale)
    let micro = preview(at: 9.9800125, scale: deepScale)
    model.move(moving.id, to: dragLane.id, at: 9.9800125, snapTolerance: 14 / deepScale)
    try require(model.selectedClip?.position == micro.clip?.position,
                "A sub-microsecond drag preview failed to commit at sample zoom")
    let gap = preview(at: 14.59)
    try require(gap.guide == nil && abs((gap.clip?.position ?? 0) - 14.59) < 0.000_001,
                "Magnet closed an intentional free gap")
    model.toggleSnap()
    let free = preview(at: 9.65)
    try require(free.guide == nil && abs((free.clip?.position ?? 0) - 9.65) < 0.000_001,
                "The disabled magnet still altered the dragged position")
    print("Magnet: cross-track first beats, edge/marker/beat guides, free gaps, deep zoom and commit verified")
}

@MainActor
func checkJoinTiming(_ model: SessionModel, source: URL, track: UUID, left: UUID, right: UUID) async throws {
    if model.beatSnap { model.toggleSnap() }
    model.editClip(left) { item in item.end = 1 }
    model.editClip(right) { item in
        item.start = 1.5
        item.end = 4.5
        item.position = 2
    }
    guard let aligned = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Same-song timing fixture lane was missing")
    }
    try require(model.timingWarnings(in: aligned).isEmpty, "Aligned same-song join was flagged as off-beat")

    model.move(right, to: track, at: 2.075)
    guard let late = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Late timing fixture lane was missing")
    }
    let warnings = model.timingWarnings(in: late)
    try require(warnings.count == 1 && warnings[0].outgoingClipID == left && warnings[0].incomingClipID == right
                && abs(warnings[0].time - 2.075) < 0.0001 && abs(warnings[0].offsetMilliseconds - 75) < 0.1,
                "Timeline did not attribute a 75 ms late join to the correct clips")
    var negligible = late
    negligible.clips[1].position = 2.02
    try require(model.timingWarnings(in: negligible).isEmpty, "A 20 ms tolerance was incorrectly flagged as off-beat")

    let duplicate = source.deletingLastPathComponent().appendingPathComponent("other-timing-song.wav")
    try FileManager.default.copyItem(at: source, to: duplicate)
    model.importSource(duplicate)
    try await settled(model)
    guard let alternate = model.selectedSource?.id, alternate != late.clips[0].source else {
        throw CheckFailure(message: "Unrelated song fixture did not resolve its own source ID")
    }
    var unrelated = late
    unrelated.clips[1].source = alternate
    try require(model.timingWarnings(in: unrelated).isEmpty, "Unrelated songs produced a same-song timing warning")

    var missing = late
    let unknown = UUID()
    missing.clips[0].source = unknown
    missing.clips[1].source = unknown
    try require(model.timingWarnings(in: missing).isEmpty && model.beatGridCheck(for: unknown) == nil,
                "Missing source metadata produced a confident timing warning")

    model.toggleSnap()
    model.move(right, to: track, at: 2.075)
    guard let corrected = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Corrected timing fixture lane was missing")
    }
    try require(abs((model.selectedClip?.position ?? -1) - 2) < 0.0001 && model.timingWarnings(in: corrected).isEmpty,
                "Aligning the incoming clip did not clear its off-beat warning")
    print("Join timing: clean alignment, +75 ms late detection, corrected placement and excluded unrelated/missing sources verified")
}

@MainActor
func checkReanalysis(_ source: URL) async throws {
    let model = SessionModel()
    try await importFixtureSources([source], into: model)
    guard let media = model.selectedSource, let segment = media.segments.first,
          let track = model.session.tracks.first?.id else {
        throw CheckFailure(message: "Reanalysis fixture source was missing")
    }
    if model.beatSnap { model.toggleSnap() }
    let added = try putFixtureClip(model, segment: segment, on: track, at: 3.125, sourceStart: 1)
    model.editClip(added.id) { $0.rate = 1.15 }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let arrangement = try encoder.encode(model.session.tracks)
    let proposedStarts = media.segments.map(\.start)
    let bpm = 100.0
    let firstBeat = 0.37
    model.reanalyzeSource(media.id, bpm: bpm, firstBeat: firstBeat)
    try await settled(model)
    guard let revised = model.media(media.id) else { throw CheckFailure(message: "Rerun removed the source record") }
    let interior = revised.segments.dropFirst().map(\.start)
    try require(revised.bpm == bpm && revised.firstBeat == firstBeat && !interior.isEmpty
                && revised.segments.map(\.start) != proposedStarts && interior.allSatisfy { start in
                    let bars = (start - firstBeat) * bpm / 240
                    return abs(bars - bars.rounded()) < 0.0001
                }, "Re-analysis did not recompute editable section boundaries on the manual bar grid")
    let revisedArrangement = try encoder.encode(model.session.tracks)
    try require(revisedArrangement == arrangement,
                "Re-analysis rewrote existing timeline clip positions, trims or playback rates")
    model.undo()
    let restored = model.media(media.id)
    try require(restored?.bpm == media.bpm && restored?.firstBeat == media.firstBeat
                && restored?.segments.map(\.id) == media.segments.map(\.id),
                "Undo did not restore the original suggestions and beat grid")

    guard let otherTrack = model.session.tracks.dropFirst().first?.id,
          model.dropSongs([source], on: otherTrack, at: 5.25) else {
        throw CheckFailure(message: "Could not place a complete song for testing the clip context actions")
    }
    try await settled(model)
    let split = model.session
    guard let cuts = split.tracks.first(where: { $0.id == otherTrack })?.clips, cuts.count > 1,
          let clicked = cuts.last, let first = cuts.first else {
        throw CheckFailure(message: "The complete song fixture did not create multiple editable sections")
    }
    model.select(added.id, track: track)
    try require(model.recutTarget(for: media.id, at: clicked.id)?.trackID == otherTrack
                && model.recutTarget(for: media.id, at: added.id) == nil
                && model.canRestoreUncut(media.id, at: clicked.id),
                "A right-click did not resolve the clicked full song independently of the selected clip")
    model.restoreUncut(media.id, at: clicked.id)
    let whole = model.session.tracks.first(where: { $0.id == otherTrack })?.clips ?? []
    try require(whole.count == 1 && whole[0].id == first.id && whole[0].start == 0
                && whole[0].end == media.duration && whole[0].position == first.position
                && whole[0].splitGroup == nil && whole[0].analyzedRange == nil
                && model.session.tracks.first?.clips == split.tracks.first?.clips,
                "Restoring a complete song changed another clip or the source range and placement")
    model.undo()
    let undoSplit = try encoder.encode(model.session)
    let originalSplit = try encoder.encode(split)
    try require(undoSplit == originalSplit, "Undo did not restore the original cut arrangement")
    model.redo()
    let calibratedSeam = 21.860
    let recutRate = 1.25
    model.editClip(first.id) { $0.rate = recutRate }
    model.updateBeatGrid(media.id, bpm: bpm, firstBeat: calibratedSeam)
    let beforeRecut = model.session
    model.select(added.id, track: track)
    model.reanalyzeAndRecut(media.id, at: first.id)
    try await settled(model)
    let recut = model.session.tracks.first(where: { $0.id == otherTrack })?.clips ?? []
    try require(recut.count > 1 && recut.first?.position == first.position
                && recut.first?.start == 0 && recut.last?.end == media.duration
                && model.session.tracks.first?.clips == beforeRecut.tracks.first?.clips,
                "Re-cutting via right-click affected the selected clip or shifted the full song")
    guard let seam = recut.firstIndex(where: { $0.start == calibratedSeam }), seam > 0 else {
        throw CheckFailure(message: "Manual re-cut did not create a seam at the exact calibrated first beat")
    }
    let seamTime = first.position + calibratedSeam / recutRate
    try require(recut[seam - 1].end == calibratedSeam
                && abs(recut[seam - 1].finish - seamTime) < 0.000_001
                && abs(recut[seam].position - seamTime) < 0.000_001
                && recut.allSatisfy { $0.rate == recutRate },
                "The calibrated seam dropped audio or missed its rate-adjusted timeline position")
    let firstRecut = try encoder.encode(model.session)
    model.reanalyzeAndRecut(media.id, at: recut[seam].id)
    try await settled(model)
    let repeated = model.session.tracks.first(where: { $0.id == otherTrack })?.clips ?? []
    try require(repeated.map(\.start) == recut.map(\.start) && repeated.map(\.end) == recut.map(\.end),
                "Re-cutting a documented group lost or duplicated its calibrated first-beat seam")
    model.undo()
    let undoRepeated = try encoder.encode(model.session)
    try require(undoRepeated == firstRecut, "Undo did not restore the first calibrated re-cut")
    model.undo()
    let undoRecut = try encoder.encode(model.session)
    let originalWhole = try encoder.encode(beforeRecut)
    try require(undoRecut == originalWhole, "Undo did not restore the uncut song")
    print("Re-analysis: manual BPM/first beat drives new section boundaries, arrangement unchanged and one undo verified")
    print("Clip context: calibrated first-beat seam at non-unit rate, repeat re-cut, unchanged other lane, full audio and undo verified")
}

@MainActor
func checkGroupEditing(_ source: URL, in directory: URL) async throws {
    let model = SessionModel()
    try await importFixtureSources([source], into: model)
    guard let segment = model.session.sources.first?.segments.first, model.session.tracks.count >= 2 else {
        throw CheckFailure(message: "Group-editing fixture did not load the song or initial lanes")
    }
    let main = model.session.tracks[0].id
    let second = model.session.tracks[1].id
    model.addTrack()
    guard let third = model.selectedTrack?.id, model.session.tracks.allSatisfy({ !$0.automatic }) else {
        throw CheckFailure(message: "Adding a new lane enabled automatic arrangement unexpectedly")
    }
    if model.beatSnap { model.toggleSnap() }
    let first = try putFixtureClip(model, segment: segment, on: main, at: 1, sourceStart: 0)
    let next = try putFixtureClip(model, segment: segment, on: main, at: 4, sourceStart: 5)
    try require(first.position == 1 && next.position == 4, "Free edits collapsed the intentional timeline gap")
    let gapMix = directory.appendingPathComponent("intentional-gap.wav")
    let gapDuration = try AudioIO.mix(model.mixInputs(), to: gapMix)
    let rendered = try checkWAV(gapMix, duration: 5)
    let start = Int(rendered.sampleRate * 2)
    let end = Int(rendered.sampleRate * 4)
    try require(abs(gapDuration - 5) < 0.0001 && rendered.channels.allSatisfy {
        $0[start..<end].allSatisfy { abs($0) < 0.0001 }
    }, "WAV export did not retain the entire intended silence between clips")
    print("Free tracks: default placement and intentional gap preserved in WAV")

    let across = try putFixtureClip(model, segment: segment, on: second, at: 2.5, sourceStart: 8)
    let unrelated = try putFixtureClip(model, segment: segment, on: third, at: 9, sourceStart: 12)
    model.select(first.id, track: main, mode: .replace)
    model.select(across.id, track: second, mode: .extend)
    try require(model.selectedClipIDs == [first.id, across.id], "Extend selection discarded the earlier clip")
    model.select(first.id, track: main, mode: .toggle)
    try require(model.selectedClipIDs == [across.id], "Toggle selection did not remove an already selected clip")
    model.selectClips([first.id, next.id], mode: .extend, primary: next.id)
    let group: Set<UUID> = [first.id, next.id, across.id]
    try require(model.selectedClipIDs == group && !model.canCrossfadeSelection,
                "Area selection or two-clip crossfade gating did not follow group size")

    let preview = model.movePreview(next.id, to: second, at: 6)
    let intended: [(UUID, UUID, Double)] = [(first.id, second, 3), (next.id, second, 6), (across.id, third, 4.5)]
    try require(preview.count == intended.count && intended.allSatisfy { id, lane, time in
        preview.contains { $0.clip.id == id && $0.trackID == lane && abs($0.clip.position - time) < 0.0001 }
    }, "Group preview did not preserve relative gaps and lane offsets")
    model.move(next.id, to: second, at: 6)
    for item in preview {
        let actual = model.session.tracks.first { $0.id == item.trackID }?.clips.first { $0.id == item.clip.id }
        try require(actual?.position == item.clip.position, "A grouped clip did not land in its previewed lane and time")
    }
    try require(model.selectedClipIDs == group && model.session.tracks[2].clips.first { $0.id == unrelated.id }?.position == 9,
                "Group move altered selection or displaced an unrelated clip")
    model.undo()
    try require(model.session.tracks[0].clips.map(\.id) == [first.id, next.id]
                && model.session.tracks[0].clips.map(\.position) == [1, 4]
                && model.session.tracks[1].clips.first?.position == 2.5,
                "One undo did not restore the entire group move")

    model.selectClips(group, mode: .replace, primary: next.id)
    let floor = model.movePreview(next.id, to: main, at: -5)
    let ceiling = model.movePreview(first.id, to: third, at: 4_000)
    try require(floor.count == 3 && floor.map(\.clip.position).min() == 0 && floor.map(\.clip.position).max() == 3,
                "Lower time bound did not constrain the group as a unit")
    try require(ceiling.count == 3 && ceiling.map(\.clip.position).max() == 3_600
                && ceiling.first { $0.clip.id == across.id }?.trackID == third,
                "Upper timeline/lane bound did not constrain the group as a unit")
    model.setSelectedFades(fadeIn: 0.12, fadeOut: 0.18)
    let all = model.session.tracks.flatMap(\.clips)
    try require(all.filter { group.contains($0.id) }.allSatisfy { $0.fadeIn == 0.12 && $0.fadeOut == 0.18 }
                && all.first { $0.id == unrelated.id }?.fadeIn == 0,
                "Group fade adjustment did not update only the selected clips")
    model.undo()
    try require(model.session.tracks.flatMap(\.clips).allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 },
                "One undo did not restore the previous group fades")
    print("Group editing: toggle/extend, multi-lane move, bounds, preview, selective fades and undo verified")

    try verifySelectedPairFade(model, earlier: first, later: next, on: main)
    try verifySelectedPairFade(model, earlier: first, later: across, on: second)
    print("Selected fades: fixed same/cross-lane windows, intentional gaps, untouched sources/others and undo verified")

    model.selectClips(group, mode: .replace, primary: next.id)
    model.setSelectedPlayback(rate: 1.5, preservePitch: false)
    let faster = try model.mixInputs()
    try require(faster.filter { $0.clip.rate == 1.5 && !$0.clip.preservePitch }.count == 3
                && faster.first { $0.position == unrelated.position }?.clip.rate == 1,
                "Group playback change was not routed to the selected audio in the mixer")
    model.undo()

    model.editTrack(second) { $0.solo = true }
    let solo = try model.mixInputs()
    try require(solo.filter { $0.gain > 0 }.map(\.position) == [across.position],
                "Solo leaked audio from unrelated tracks")
    let soloFile = directory.appendingPathComponent("solo-mix.wav")
    let soloDuration = try AudioIO.mix(solo, to: soloFile)
    _ = try checkWAV(soloFile, duration: 10)
    try require(abs(soloDuration - 10) < 0.001, "Solo altered the full timeline length")
    model.undo()
    print("Playback controls: selected rate and pitch settings, solo isolation and full timeline duration verified")

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    model.selectClips(group, mode: .replace, primary: next.id)
    let beforeMove = try encoder.encode(model.session.tracks)
    model.move(next.id, to: second, at: 6)
    let afterMove = try encoder.encode(model.session.tracks)
    model.undo()
    let undoneMove = try encoder.encode(model.session.tracks)
    try require(model.canRedo && undoneMove == beforeMove && model.selectedClipIDs == group
                && model.clipID == next.id && model.trackID == main,
                "Undo did not capture the group arrangement and selection for redo")
    model.select(unrelated.id, track: third)
    model.redo()
    let redoneMove = try encoder.encode(model.session.tracks)
    try require(redoneMove == afterMove && !model.canRedo && model.selectedClipIDs == group
                && model.clipID == next.id && model.trackID == second,
                "Redo did not restore the edited arrangement, group, main clip and lane")
    model.undo()
    model.editClip(unrelated.id) { $0.fadeIn = 0.15 }
    try require(!model.canRedo, "A new edit after undo did not clear the previous redo branch")
    print("Redo: exact group arrangement and selection, new-edit invalidation verified")
}

@MainActor
func putFixtureClip(_ model: SessionModel, segment: SourceSegment, on track: UUID,
                    at position: Double, sourceStart: Double) throws -> TimelineClip {
    model.add(segment.id, to: track, at: position)
    guard let clip = model.selectedClip else { throw CheckFailure(message: "Group fixture clip was missing") }
    model.editClip(clip.id) { item in
        item.start = sourceStart
        item.end = sourceStart + 1
    }
    guard let placed = model.selectedClip else { throw CheckFailure(message: "Trimmed group fixture clip was missing") }
    return placed
}

@MainActor
func verifySelectedPairFade(_ model: SessionModel, earlier: TimelineClip, later: TimelineClip, on laterTrack: UUID) throws {
    let pair: Set<UUID> = [earlier.id, later.id]
    model.selectClips(pair, mode: .replace, primary: later.id)
    let previousOperations = model.historyLabels.count
    try require(!model.canCrossfadeSelection && model.canFadeSelectedEdges,
                "Separated clips offered a moving crossfade instead of position-preserving edge fades")
    model.crossfadeSelection(seconds: 0.25)
    try require(model.historyLabels.count == previousOperations,
                "Crossfade unexpectedly edited the project despite a gap")
    model.fadeSelectedEdges(seconds: 0.25)
    let edgeFades = model.session.tracks.flatMap(\.clips)
    try require(edgeFades.first { $0.id == earlier.id }?.position == earlier.position
                && edgeFades.first { $0.id == earlier.id }?.fadeOut == 0.25
                && edgeFades.first { $0.id == later.id }?.position == later.position
                && edgeFades.first { $0.id == later.id }?.fadeIn == 0.25,
                "Separate edge fades did not preserve the intended gap")
    model.undo()

    let incomingPosition = earlier.finish - 0.5
    model.editClip(earlier.id) { $0.fadeOut = 0.04 }
    model.editClip(later.id) { item in
        item.position = incomingPosition
        item.fadeIn = 0.06
    }
    try require(model.canCrossfadeSelection, "An actually overlapping selected pair was not accepted for crossfade")
    let otherClips = model.session.tracks.flatMap(\.clips).filter { !pair.contains($0.id) }
    model.crossfadeSelection(seconds: 0.25)
    let current = model.session.tracks.flatMap(\.clips)
    guard let anchoredTrack = model.session.tracks.first(where: { $0.id == laterTrack }) else {
        throw CheckFailure(message: "Selected crossfade removed the destination track")
    }
    guard let left = current.first(where: { $0.id == earlier.id }),
          let right = anchoredTrack.clips.first(where: { $0.id == later.id }),
          let window = model.crossfadeWindows(in: anchoredTrack).first(where: { $0.incomingClipID == right.id }) else {
        throw CheckFailure(message: "Selected crossfade removed a clip or moved it to another track")
    }
    try require(left.position == earlier.position && right.position == incomingPosition
                && left.fadeOut == 0.04 && right.fadeIn == 0.06
                && right.crossfadeFrom == left.id && window.outgoingClipID == left.id
                && abs(window.start - (incomingPosition + 0.125)) < 0.0001
                && abs(window.end - (left.finish - 0.125)) < 0.0001
                && left.start == earlier.start && left.end == earlier.end
                && right.start == later.start && right.end == later.end,
                "Fixed quarter-second crossfade moved, trimmed, or altered either clip's existing edge fades")
    try require(otherClips.allSatisfy { before in current.contains {
        $0.id == before.id && $0.position == before.position && $0.fadeIn == before.fadeIn && $0.fadeOut == before.fadeOut
    } }, "Selected crossfade changed an unselected clip")
    let mixed = try model.mixInputs()
    let outgoing = mixed.first { $0.position == left.position && $0.clip.start == left.start }?.timelineFades ?? []
    let incoming = mixed.first { $0.position == right.position && $0.clip.start == right.start }?.timelineFades ?? []
    try require(outgoing.contains { !$0.fadeIn && $0.start == window.start && $0.end == window.end }
                && incoming.contains { $0.fadeIn && $0.start == window.start && $0.end == window.end },
                "Selected pair's overlap was not applied by the mixer")
    model.undo()
    let afterUndo = model.session.tracks.flatMap(\.clips)
    try require(afterUndo.first { $0.id == later.id }?.crossfadeFrom == later.crossfadeFrom
                && afterUndo.first { $0.id == later.id }?.position == incomingPosition,
                "One undo did not remove the anchored window without moving either clip")
    model.undo()
    model.undo()
    let restored = model.session.tracks.flatMap(\.clips)
    try require(restored.first { $0.id == earlier.id }?.fadeOut == earlier.fadeOut
                && restored.first { $0.id == later.id }?.position == later.position
                && restored.first { $0.id == later.id }?.fadeIn == later.fadeIn,
                "Undoing the test adjustments did not restore the original edit")
}

@MainActor
func checkBatchImport(_ audio: SongAudio, in directory: URL) async throws {
    let firstURL = directory.appendingPathComponent("batch-first.wav")
    let secondURL = directory.appendingPathComponent("batch-second.wav")
    let aliasURL = directory.appendingPathComponent("batch-first-alias.wav")
    let firstClip = RenderClip(start: 0, end: 8, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let secondClip = RenderClip(start: 8, end: 17, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(audio, clips: [firstClip], to: firstURL)
    _ = try AudioIO.render(audio, clips: [secondClip], to: secondURL)
    try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: firstURL)

    let model = SessionModel()
    try await importFixtureSources([firstURL, secondURL, firstURL, aliasURL], into: model)
    let sources = model.session.sources
    let expectedPaths = Set([firstURL, secondURL].map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
    try require(sources.count == 2 && Set(sources.map(\.path)) == expectedPaths,
                "Batch import did not load both songs or imported a repeated path")
    try require(Set(sources.map(\.id)).count == 2 && Set(sources.map(\.duration)) == Set([8, 9]),
                "The imported songs did not retain their own identities and audio lengths")

    model.importSources([secondURL, aliasURL])
    try await settled(model)
    try require(model.session.sources.map(\.id) == sources.map(\.id), "Reimport duplicated or replaced existing songs")

    guard let firstTrack = model.session.tracks.first?.id, let otherTrack = model.session.tracks.dropFirst().first?.id,
          let firstSection = sources[0].segments.first, let secondSection = sources[1].segments.first else {
        throw CheckFailure(message: "Batch import did not provide two editable sources")
    }
    model.add(firstSection.id, to: firstTrack)
    model.add(secondSection.id, to: otherTrack, at: 0)
    try require(model.session.tracks[0].clips.first?.source == sources[0].id
                && model.session.tracks[1].clips.first?.source == sources[1].id,
                "Clips from two imported songs could not coexist in one project")
    let path = directory.appendingPathComponent("mixed-sources.beatblocks")
    try JSONEncoder().encode(model.session).write(to: path)
    let reopened = SessionModel()
    reopened.openSession(path)
    try await settled(reopened)
    try require(Set(reopened.session.sources.map(\.id)) == Set(sources.map(\.id))
                && Set(reopened.session.tracks.flatMap(\.clips).map(\.source)) == Set(sources.map(\.id)),
                "Reopen did not resolve both sources and their clips")
    print("Batch import: distinct songs, canonical duplicate prevention, multitrack use and reopen verified")
    try checkBPMMatching(reopened)
}

@MainActor
func checkBPMMatching(_ model: SessionModel) throws {
    guard let first = model.session.tracks.first?.clips.first,
          let second = model.session.tracks.dropFirst().first?.clips.first else {
        throw CheckFailure(message: "BPM matching needs clips from two songs")
    }
    model.updateBeatGrid(first.source, bpm: 120, firstBeat: 0.12)
    model.updateBeatGrid(second.source, bpm: 100, firstBeat: 0.21)
    model.editClip(first.id) { $0.rate = 1.1 }
    model.editClip(second.id) { $0.preservePitch = false }
    model.selectClips([first.id, second.id], mode: .replace, primary: first.id)
    model.syncSelectedTempo(to: first.id)
    let selected = model.selectedClips
    guard let reference = selected.first(where: { $0.id == first.id }),
          let matched = selected.first(where: { $0.id == second.id }) else {
        throw CheckFailure(message: "BPM matching lost the selected clips")
    }
    try require(abs((model.effectiveBPM(for: reference) ?? 0) - 132) < 0.0001
                && abs((model.effectiveBPM(for: matched) ?? 0) - 132) < 0.0001
                && abs(matched.rate - 1.32) < 0.0001 && reference.rate == 1.1,
                "Tempo matching did not use the selected reference's effective 132 BPM")
    try require(!matched.preservePitch && reference.preservePitch
                && matched.position == second.position && matched.start == second.start && matched.end == second.end
                && reference.position == first.position && reference.start == first.start && reference.end == first.end,
                "Matching BPM affected clip positions, source bounds or pitch modes")
    model.undo()
    try require(model.selectedClips.first { $0.id == second.id }?.rate == second.rate
                && model.selectedClips.first { $0.id == first.id }?.rate == 1.1,
                "One undo did not restore the previous group playback rates")

    model.updateBeatGrid(first.source, bpm: 300, firstBeat: 0.12)
    let previousOperations = model.historyLabels.count
    model.syncSelectedTempo(to: first.id)
    try require(model.error != nil && model.historyLabels.count == previousOperations
                && model.selectedClips.first { $0.id == second.id }?.rate == second.rate,
                "Out-of-range tempo matching partially changed the selection")
    model.error = nil
    print("BPM matching: 120 × 1.1 reference, 100 × 1.32 target, fixed positions and pitch modes, undo and atomic rejection verified")
}

@MainActor
func checkFirstAudioPlacement(_ audio: SongAudio, in directory: URL) async throws {
    let firstURL = directory.appendingPathComponent("placement-first.wav")
    let secondURL = directory.appendingPathComponent("placement-second.wav")
    let laterURL = directory.appendingPathComponent("placement-later.wav")
    let missing = directory.appendingPathComponent("missing-first.wav")
    for (url, end) in [(firstURL, audio.duration), (secondURL, 9.0), (laterURL, 6.0)] {
        let clip = RenderClip(start: 0, end: end, fadeIn: 0, fadeOut: 0, crossfade: 0)
        _ = try AudioIO.render(audio, clips: [clip], to: url)
    }

    let library = SessionModel()
    library.seek(6.25)
    library.importSources([missing, firstURL, secondURL])
    try await settled(library, allowingError: true)
    guard let first = library.session.sources.first, let main = library.session.tracks.first else {
        throw CheckFailure(message: "The first valid library import did not create a source and lane")
    }
    try require(first.label == "placement-first" && library.session.sources.count == 2
                && library.error?.contains(missing.lastPathComponent) == true,
                "Failed leading file prevented valid batch imports or lost its error message")
    try verifySongDrop(library, source: first, track: main.id, at: 0)
    try require(library.session.tracks.flatMap(\.clips).allSatisfy { $0.source == first.id },
                "Later entries in the initial library batch altered the timeline")
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let before = try encoder.encode(library.session.tracks)
    library.error = nil
    library.importSources([laterURL])
    try await settled(library)
    let after = try encoder.encode(library.session.tracks)
    try require(library.session.sources.count == 3 && before == after,
                "A later library import moved existing clips or auto-inserted another song")

    let drop = SessionModel()
    guard drop.session.tracks.count >= 2 else { throw CheckFailure(message: "Finder fixture needs two lanes") }
    let target = drop.session.tracks[1].id
    try require(drop.dropSongs([missing, firstURL, secondURL], on: target, at: 6.25),
                "Initial Finder batch was rejected before reading its files")
    try await settled(drop, allowingError: true)
    guard let song = drop.session.sources.first, drop.session.sources.count == 2 else {
        throw CheckFailure(message: "Finder batch lost a valid file after its leading error")
    }
    let seed = drop.session.tracks[1].clips.filter { $0.source == song.id }.sorted { $0.position < $1.position }
    let appended = drop.session.tracks[1].clips.filter { $0.source == drop.session.sources[1].id }
    try require(song.label == "placement-first" && seed.first?.position == 0
                && abs((seed.last?.finish ?? -1) - song.duration) < 0.0001
                && abs((appended.first?.position ?? -1) - song.duration) < 0.0001
                && drop.session.tracks[0].clips.isEmpty && drop.error?.contains(missing.lastPathComponent) == true,
                "Blank-session Finder placement did not start the first valid song at zero and append the next")
    drop.error = nil
    if drop.beatSnap { drop.toggleSnap() }
    let laterOffset = 3.625
    let other = drop.session.tracks[0].id
    try require(drop.dropSongs([laterURL], on: other, at: laterOffset), "Later Finder drop was rejected")
    try await settled(drop)
    try require(drop.session.tracks[0].clips.first?.position == laterOffset && drop.session.tracks[1].clips.first?.position == 0,
                "A later Finder drop ignored the requested position or shifted the initial song")
    print("First audio: zero for library and Finder, failed-first batch recovery, sequential Finder files and later placement verified")
    try await checkImportRedo(firstURL, in: directory)
}

@MainActor
func checkImportRedo(_ source: URL, in directory: URL) async throws {
    let original = directory.appendingPathComponent("redo-import.wav")
    let parked = directory.appendingPathComponent("parked-redo-import.wav")
    try FileManager.default.copyItem(at: source, to: original)
    let model = SessionModel()
    model.importSource(original)
    try await settled(model)
    guard let media = model.session.sources.first, let lane = model.session.tracks.first else {
        throw CheckFailure(message: "Import-redo fixture did not contain audio")
    }
    let ids = lane.clips.map(\.id)
    let selection = model.selectedClipIDs
    try require(ids.count >= 2, "Import-redo fixture needed a split song")
    let initial = directory.appendingPathComponent("before-import-redo.wav")
    let restored = directory.appendingPathComponent("after-import-redo.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: initial)

    model.undo()
    try require(model.canRedo && model.session.tracks.first?.clips.count == 1,
                "First undo did not restore the full imported song")
    model.undo()
    try require(model.canRedo && model.session.sources.isEmpty
                && model.session.tracks.allSatisfy { $0.clips.isEmpty },
                "Second undo did not clear the first import")
    try FileManager.default.moveItem(at: original, to: parked)
    defer { try? FileManager.default.moveItem(at: parked, to: original) }
    model.redo()
    try require(model.canRedo && model.session.tracks.first?.clips.count == 1 && model.session.sources.first?.id == media.id,
                "First redo did not restore the original source and whole clip")
    model.redo()
    try require(!model.canRedo && model.session.tracks.first?.clips.map(\.id) == ids
                && model.selectedClipIDs == selection, "Second redo did not restore segmentation and selection")
    _ = try AudioIO.mix(model.mixInputs(), to: restored)
    let before = try checkWAV(initial, duration: media.duration)
    let after = try checkWAV(restored, duration: media.duration)
    try require(before.channels == after.channels,
                "Undo and redo changed the imported song's samples or lost its cached audio")
    print("Import redo: two undo/redo steps, cached audio with source unavailable, waveform/render equality verified")
}

@MainActor
func checkSongDrop(_ audio: SongAudio, in directory: URL) async throws {
    let anchorURL = directory.appendingPathComponent("drop-anchor.wav")
    let songURL = directory.appendingPathComponent("drop-song.wav")
    let anchorRange = RenderClip(start: 0, end: 6, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let fullRange = RenderClip(start: 0, end: audio.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(audio, clips: [anchorRange], to: anchorURL)
    _ = try AudioIO.render(audio, clips: [fullRange], to: songURL)
    let originalBytes = try Data(contentsOf: songURL)

    let model = SessionModel()
    try await importFixtureSources([anchorURL], into: model)
    guard let main = model.session.tracks.first?.id,
          let free = model.session.tracks.dropFirst().first?.id,
          let anchor = model.session.sources.first?.segments.first else {
        throw CheckFailure(message: "Song-drop fixture did not supply two lanes and an existing source")
    }
    model.add(anchor.id, to: main)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let originalLane = try encoder.encode(model.session.tracks[0])
    if model.beatSnap { model.toggleSnap() }

    let offset = 3.125
    var sawWholeClip = false
    let observation = model.$session.sink { update in
        if let lane = update.tracks.first(where: { $0.id == free }), lane.clips.count == 1,
           let whole = lane.clips.first, abs(whole.position - offset) < 0.0001,
           whole.start == 0, abs(whole.end - audio.duration) < 0.0001 {
            sawWholeClip = true
        }
    }
    defer { observation.cancel() }
    try require(model.dropSongs([songURL], on: free, at: offset), "File drop request was rejected")
    try await settled(model)
    try require(sawWholeClip, "Drop did not publish a playable full-length clip before splitting")
    guard let song = model.session.sources.first(where: {
        $0.path == songURL.resolvingSymlinksInPath().standardizedFileURL.path
    }) else { throw CheckFailure(message: "Dropped song was missing from the library") }
    try require(model.session.sources.count == 2, "New drop interfered with the existing song library")
    try verifySongDrop(model, source: song, track: free, at: offset)
    let untouchedLane = try encoder.encode(model.session.tracks[0])
    try require(originalLane == untouchedLane, "Song drop modified an unrelated lane")

    model.undo()
    let restored = model.session.tracks.first { $0.id == free }?.clips ?? []
    try require(restored.count == 1 && restored.first?.source == song.id && restored.first?.position == offset
                && restored.first?.start == 0 && restored.first?.end == song.duration,
                "Undo did not restore the entire unsplit song")

    model.addTrack()
    guard let reuseTrack = model.selectedTrack?.id else { throw CheckFailure(message: "Reuse destination lane was missing") }
    let reuseOffset = 1.375
    try require(model.dropSongs([songURL], on: reuseTrack, at: reuseOffset), "Dropping a known song failed")
    try await settled(model)
    try require(model.session.sources.count == 2, "Dropping a known song duplicated the source")
    try verifySongDrop(model, source: song, track: reuseTrack, at: reuseOffset)
    let sourceAfter = try Data(contentsOf: songURL)
    try require(sourceAfter == originalBytes, "Drop analysis altered the original audio file")
    print("Song drop: whole clip published, sections packed at drop time, source reused, other lane and file unchanged, undo verified")
    try checkManualCrossfade(model, song: song)
}

@MainActor
func verifySongDrop(_ model: SessionModel, source: SourceMedia, track: UUID, at offset: Double) throws {
    guard let lane = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Destination lane was missing after song drop")
    }
    let clips = lane.clips.sorted { $0.position < $1.position }
    try require(clips.count >= 2, "Synthetic song was not split into multiple editable clips")
    try require(abs((clips.first?.position ?? -1) - offset) < 0.0001
                && clips.first?.start == 0 && abs((clips.last?.end ?? -1) - source.duration) < 0.0001,
                "Placed song did not cover the complete source from the requested position")
    for clip in clips {
        try require(clip.source == source.id && clip.duration > 0 && abs(clip.position - offset - clip.start) < 0.0001,
                    "Analysed segment did not preserve its source and relative timeline position")
    }
    for (left, right) in zip(clips, clips.dropFirst()) {
        try require(abs(left.end - right.start) < 0.0001 && abs(left.finish - right.position) < 0.0001,
                    "Automatically divided sections contain a gap or overlap")
    }
}

@MainActor
func checkManualCrossfade(_ model: SessionModel, song: SourceMedia) throws {
    guard let section = song.segments.first else { throw CheckFailure(message: "Crossfade fixture needs an audio section") }
    let unaffected = model.session.tracks[0].clips.map(\.position)
    model.addTrack()
    guard let track = model.selectedTrack?.id else { throw CheckFailure(message: "Crossfade lane was missing") }
    model.setBeatLock(on: track, enabled: false)
    model.add(section.id, to: track, at: 1.25)
    guard let left = model.selectedClip else { throw CheckFailure(message: "First crossfade clip was missing") }
    model.editClip(left.id) { clip in
        clip.start = 0
        clip.end = 4
    }
    model.add(section.id, to: track, at: 4.75)
    guard let right = model.selectedClip else { throw CheckFailure(message: "Second crossfade clip was missing") }
    model.editClip(right.id) { clip in
        clip.start = 8
        clip.end = 12
    }
    try require(abs((model.selectedTrack?.overlap(before: 1) ?? -1) - 0.5) < 0.0001,
                "Free lane did not detect actual overlapping audio as a crossfade")
    if let lane = model.selectedTrack {
        let legacy = model.crossfadeWindows(in: lane).first { $0.incomingClipID == right.id }
        let inputs = try model.mixInputs()
        try require(abs((legacy?.duration ?? -1) - 0.5) < 0.0001 && legacy?.usesSourceHandles == false
                    && inputs.first { $0.position == 1.25 && $0.clip.start == 0 }?.clip.fadeOut == 0.5
                    && inputs.first { $0.position == 4.75 && $0.clip.start == 8 }?.clip.fadeIn == 0.5,
                    "A legacy overlapping pair changed when source handles were added")
    }

    model.resizeCrossfade(on: track, incoming: right.id, seconds: 0.25)
    guard let changed = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Crossfade resize removed its track")
    }
    let anchored = model.crossfadeWindows(in: changed).first { $0.incomingClipID == right.id }
    try require(changed.clips.count == 2 && changed.clips[0].position == 1.25
                && changed.clips[1].position == 4.75 && abs(changed.overlap(before: 1) - 0.5) < 0.0001
                && abs((anchored?.start ?? -1) - 4.875) < 0.0001 && abs((anchored?.end ?? -1) - 5.125) < 0.0001,
                "Resizing the crossfade changed the overlap geometry instead of its anchored window")
    try require(changed.clips[0].start == 0 && changed.clips[0].end == 4
                && changed.clips[1].start == 8 && changed.clips[1].end == 12,
                "Resizing a crossfade changed the source ranges")
    try require(model.session.tracks[0].clips.map(\.position) == unaffected,
                "Crossfade editing moved an unrelated audio lane")
    model.resizeCrossfade(on: track, incoming: right.id, seconds: 0.75)
    guard let maximumLane = model.session.tracks.first(where: { $0.id == track }) else {
        throw CheckFailure(message: "Clamped crossfade lane was missing")
    }
    let capped = model.crossfadeWindows(in: maximumLane).first { $0.incomingClipID == right.id }
    try require(abs((capped?.duration ?? -1) - 0.5) < 0.0001 && maximumLane.clips[1].position == 4.75,
                "A requested crossfade larger than physical overlap was not clamped in place")
    model.undo()
    model.undo()
    try require(model.session.tracks.last?.clips.last?.crossfadeWidth == nil
                && abs((model.session.tracks.last?.overlap(before: 1) ?? -1) - 0.5) < 0.0001,
                "Undo did not remove the authored crossfade window while retaining the original overlap")
    print("Crossfade: actual overlap, anchored width/clamp, both fixed clip positions, unaffected lane and undo verified")
}

@MainActor
func checkTouchingCrossfade(in directory: URL) async throws {
    let rate = 48_000.0
    let samples = (0..<Int(8 * rate)).map { index -> Float in index < Int(3 * rate) ? 0.2 : 0.6 }
    let source = SongAudio(sampleRate: rate, channels: [samples, samples])
    let file = directory.appendingPathComponent("touching-source.wav")
    let full = RenderClip(start: 0, end: 8, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(source, clips: [full], to: file)
    let model = SessionModel()
    try await importFixtureSources([file], into: model)
    guard let section = model.selectedSource?.segments.first, let track = model.session.tracks.first?.id else {
        throw CheckFailure(message: "Source-handle fixture was missing the audio or lane")
    }
    if model.beatSnap { model.toggleSnap() }
    let left = try putFixtureClip(model, segment: section, on: track, at: 0, sourceStart: 0)
    let right = try putFixtureClip(model, segment: section, on: track, at: 2, sourceStart: 4)
    model.editClip(left.id) { $0.end = 2 }
    model.editClip(right.id) { $0.end = 6 }
    model.selectClips([left.id, right.id], primary: right.id)
    try require(model.canCrossfadeSelection, "Touching pair with available source handles did not permit a crossfade")
    model.crossfadeSelection(seconds: 0.4)

    let visible = model.session.tracks[0].clips
    let window = model.crossfadeWindows(in: model.session.tracks[0]).first { $0.incomingClipID == right.id }
    try require(visible.count == 2 && visible[0].position == 0 && visible[0].start == 0 && visible[0].end == 2
                && visible[1].position == 2 && visible[1].start == 4 && visible[1].end == 6
                && window?.usesSourceHandles == true && abs((window?.start ?? -1) - 1.8) < 0.0001
                && abs((window?.end ?? -1) - 2.2) < 0.0001,
                "A touching-pair fade moved either clip or cropped the visible source ranges")
    let inputs = try model.mixInputs()
    guard let outgoing = inputs.first(where: { $0.position == 0 }),
          let incoming = inputs.first(where: { $0.position > 0 }) else {
        throw CheckFailure(message: "Source-handle fade did not reach the mixer")
    }
    try require(abs(outgoing.clip.end - 2.2) < 0.0001 && abs(incoming.clip.start - 3.8) < 0.0001
                && abs(incoming.position - 1.8) < 0.0001,
                "Mixer did not extend just the render-time source handles")
    let output = directory.appendingPathComponent("touching-fade.wav")
    let duration = try AudioIO.mix(inputs, to: output)
    let actual = try checkWAV(output, duration: 4)
    let points: [(Double, Float)] = [(1.7, 0.2), (1.9, 0.2625), (2.0, 0.4), (2.1, 0.5375), (2.3, 0.6)]
    try require(abs(duration - 4) < 0.0001
                && actual.channels.first?.count == 192_000 && points.allSatisfy { time, level in
                    guard let sample = actual.channels.first?[Int((time * rate).rounded())] else { return false }
                    return abs(sample - level) < 0.002
                }, "Touching crossfade WAV did not preserve total frames or expected transition samples")

    model.undo()
    let undone = try model.mixInputs()
    try require(model.session.tracks[0].clips[1].crossfadeWidth == nil
                && undone.first { $0.position == 0 }?.clip.end == 2
                && undone.first { $0.position == 2 }?.clip.start == 4,
                "Undo did not remove the render-only source handles")

    model.editClip(right.id) { $0.position = 2.35 }
    model.selectClips([left.id, right.id], primary: right.id)
    try require(!model.canCrossfadeSelection && model.canFadeSelectedEdges, "A true gap was treated as a touching join")
    model.fadeSelectedEdges(seconds: 0.2)
    let gapFile = directory.appendingPathComponent("preserved-crossfade-gap.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: gapFile)
    let gapped = try checkWAV(gapFile, duration: 4.35)
    try require(abs(gapped.channels[0][Int(2.15 * rate)]) < 0.0001,
                "Applying fallback edge fades filled audio into a true gap")
    model.undo()

    model.editClip(left.id) { item in
        item.start = 6
        item.end = 8
    }
    model.editClip(right.id) { item in
        item.start = 0
        item.end = 2
        item.position = 2
    }
    model.selectClips([left.id, right.id], primary: right.id)
    try require(!model.canCrossfadeSelection && model.canFadeSelectedEdges,
                "A touching pair at both source limits offered unavailable handles")
    model.fadeSelectedEdges(seconds: 0.25)
    try require(model.session.tracks[0].clips[0].fadeOut == 0.25
                && model.session.tracks[0].clips[1].fadeIn == 0.25
                && model.session.tracks[0].clips[1].position == 2,
                "No-handle fallback failed to fade separate edges without repositioning the clips")
    print("Touching crossfade: render-only handles, 192000 frames, sample levels, true silence gap, fallback edges and undo verified")
}

@MainActor
func checkEditing(_ model: SessionModel, media: SourceMedia, clip: TimelineClip, main: UUID, extra: UUID) throws {
    guard let tempo = media.bpm, tempo > 0 else { throw CheckFailure(message: "Synthetic tempo was not detected") }
    let beat = 60 / tempo
    model.addTrack()
    guard let destination = model.session.tracks.last?.id else { throw CheckFailure(message: "New track was missing") }

    model.select(clip.id, track: extra)
    model.copyClip()
    try require(model.canPaste, "Copy did not populate the clip clipboard")
    model.select(nil, track: destination)
    model.playhead = 5.21
    model.pasteClip()
    guard let pasted = model.selectedClip else { throw CheckFailure(message: "Pasted clip was not selected") }
    try require(model.session.tracks.last?.clips.first?.id == pasted.id && pasted.id != clip.id,
                "Paste did not create a new clip on the selected lane")
    try require(pasted.source == clip.source && pasted.start == clip.start && pasted.end == clip.end
                && pasted.fadeIn == clip.fadeIn && pasted.fadeOut == clip.fadeOut && abs(pasted.position - 5.21) < 0.0001,
                "Paste lost clip properties or did not start at the playhead")
    model.cutClip()
    try require(model.canPaste && model.session.tracks.last?.clips.isEmpty == true,
                "Cut did not remove the clip while keeping it available for paste")
    model.undo()
    try require(model.session.tracks.last?.clips.first?.id == pasted.id, "Undo did not restore a cut clip")

    let gridStart = media.firstBeat + 8 * beat
    model.editClip(pasted.id) { item in
        item.start = gridStart
        item.end = gridStart + 12 * beat
    }
    model.select(pasted.id, track: destination)
    model.trimSelection(toBeats: 8)
    guard let trimmed = model.selectedClip else { throw CheckFailure(message: "Trim lost the selected clip") }
    try require(abs(trimmed.duration - 8 * beat) < 0.002, "Beat trim did not preserve the requested count")
    model.splitSelection(afterBeats: 4)
    let halves = model.session.tracks.last?.clips.sorted { $0.position < $1.position } ?? []
    try require(halves.count == 2, "Beat split did not produce two clips")
    let left = halves[0]
    let right = halves[1]
    try require(abs(left.duration - 4 * beat) < 0.002 && abs(left.end - right.start) < 0.0001
                && abs(left.finish - right.position) < 0.0001 && right.end == trimmed.end,
                "Beat split lost, duplicated or moved audio at the join")
    try require(left.fadeIn == trimmed.fadeIn && right.fadeOut == trimmed.fadeOut
                && left.fadeOut == 0 && right.fadeIn == 0, "Beat split altered the original outer fades")
    model.undo()
    try require(model.session.tracks.last?.clips.first?.id == trimmed.id
                && model.session.tracks.last?.clips.count == 1, "Undo did not restore the unsplit clip")

    if model.beatSnap { model.toggleSnap() }
    try require(!model.beatSnap, "Snap toggle did not turn off snapping")
    model.select(trimmed.id, track: destination)
    let playheadOffset = 0.311
    model.playhead = trimmed.position + playheadOffset
    model.splitAtPlayhead()
    let cursorSplit = model.session.tracks.last?.clips.sorted { $0.position < $1.position } ?? []
    try require(cursorSplit.count == 2 && abs(cursorSplit[0].end - (trimmed.start + playheadOffset)) < 0.002,
                "Split at playhead did not use the selected timeline position")
    model.undo()

    let trimmedStart = trimmed.start + 0.14
    model.trimClip(trimmed.id, leading: true, sourceTime: trimmedStart)
    guard let edgeTrimmed = model.session.tracks.last?.clips.first else {
        throw CheckFailure(message: "Edge trim removed the clip")
    }
    try require(abs(edgeTrimmed.start - trimmedStart) < 0.002 && abs(edgeTrimmed.finish - trimmed.finish) < 0.002,
                "Leading-edge trim did not preserve the remaining audio's timeline alignment")
    model.undo()
    try require(model.session.tracks.last?.clips.first?.start == trimmed.start,
                "Undo did not restore the original trim boundaries")
    print("Editing: copy, cut, paste, beat trim, both split commands, edge trim and undo verified")

    guard let segment = media.segments.first,
          let insertPreview = model.dropPreview(segment.id, isSource: true, track: destination, at: 12.319) else {
        throw CheckFailure(message: "Source drag preview was missing")
    }
    model.add(segment.id, to: destination, at: 12.319)
    try require(model.selectedClip?.position == insertPreview.position && abs(insertPreview.position - 12.319) < 0.0001,
                "Drag preview and actual drop disagreed with snapping off")

    model.toggleSnap()
    model.setBeatLock(on: destination, enabled: false)
    let nearEdge = model.dropPreview(segment.id, isSource: true, track: destination, at: 12.351)
    try require(model.beatSnap && abs((nearEdge?.position ?? -1) - 12.319) < 0.0001,
                "Turning snap back on did not align the preview to the nearby clip edge: \(String(describing: nearEdge?.position))")
    model.playhead = 14.123
    model.addSessionMarker()
    let nearMarker = model.dropPreview(segment.id, isSource: true, track: destination, at: 14.150)
    try require(abs((nearMarker?.position ?? -1) - 14.123) < 0.0001, "Drag preview did not snap to the nearby marker")
    model.add(segment.id, to: destination, at: 14.150)
    try require(model.selectedClip?.position == nearMarker?.position, "Dropped clip did not land on the previewed marker")
    model.editTrack(main) { $0.automatic = true }
    let prior = model.session.tracks[0].clips
    guard let movePreview = model.dropPreview(trimmed.id, isSource: false, track: main, at: 1.75) else {
        throw CheckFailure(message: "Existing clip drag preview was missing")
    }
    model.move(trimmed.id, to: main, at: 1.75)
    let destinationLane = model.session.tracks[0]
    try require(model.selectedClip?.position == movePreview.position && !destinationLane.automatic
                && prior.allSatisfy { clip in destinationLane.clips.first { $0.id == clip.id }?.position == clip.position },
                "Explicit drag optimized away a free placement or disturbed other clips")
    print("Drag: snap toggle, source insertion and cross-track move match placement preview")
}

@MainActor
func checkStemSelections(in directory: URL) async throws {
    let rate = 48_000.0
    let original = directory.appendingPathComponent("stem-selection-original.wav")
    let values: [StemPart: Float] = [.vocals: 0.07, .melody: 0.11, .bass: 0.04, .drums: 0.02]
    let full = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    func write(_ level: Float, to url: URL) throws {
        let samples = [Float](repeating: level, count: Int(rate))
        let audio = SongAudio(sampleRate: rate, channels: [samples, samples])
        _ = try AudioIO.render(audio, clips: [full], to: url)
    }
    try write(0.3, to: original)
    var paths: [String: String] = [:]
    for (part, level) in values {
        let url = directory.appendingPathComponent("stem-selection-\(part.rawValue).wav")
        try write(level, to: url)
        paths[part.rawValue] = url.path
    }

    let first = SourceMedia(path: original.path, duration: 1, firstBeat: 0, segments: [], waveform: [])
    let chosen = TimelineClip(source: first.id, title: "Stem fixture", start: 0, end: 1)
    let untouched = TimelineClip(source: first.id, title: "Original fixture", start: 0, end: 1, position: 1)
    let track = TrackLane(name: "Stems fixture", clips: [chosen, untouched])
    let legacy = MusicSession(sources: [first], tracks: [track])
    let sessionURL = directory.appendingPathComponent("stem-selection.beatblocks")
    let encode = JSONEncoder()
    try encode.encode(legacy).write(to: sessionURL)
    let model = SessionModel()
    model.openSession(sessionURL)
    try await settled(model)
    let output = directory.appendingPathComponent("stem-selection-mix.wav")
    func checkMixSelection(in model: SessionModel, firstLevel: Float) throws {
        let length = try AudioIO.mix(model.mixInputs(), to: output)
        let decoded = try checkWAV(output, duration: 2)
        try require(length == 2 && decoded.channels[0].count == Int(2 * rate)
                    && abs(decoded.channels[0][Int(rate / 2)] - firstLevel) < 0.0001
                    && abs(decoded.channels[0][Int(rate * 1.5)] - 0.3) < 0.0001,
                    "Stem selection did not render just the selected channels of one clip")
    }
    try require(model.activeStems(for: chosen) == Set(StemPart.allCases) && !model.hasStems(for: chosen),
                "An old clip without stem keys did not default to the original mix")
    try checkMixSelection(in: model, firstLevel: 0.3)

    var prepared = legacy
    prepared.sources[0].stemPaths = paths
    try encode.encode(prepared).write(to: sessionURL)
    model.openSession(sessionURL)
    try await settled(model)
    try require(model.hasStems(for: chosen), "Existing compatible stem WAV assets were not recognized")
    model.toggleStem(.drums, on: chosen.id)
    try await settled(model)
    let clips = model.session.tracks[0].clips
    try require(model.activeStems(for: clips[0]) == [.vocals, .melody, .bass]
                && clips[0].start == chosen.start && clips[0].end == chosen.end
                && clips[0].position == chosen.position && clips[1] == untouched,
                "Changing stems modified the clip geometry or another clip")
    try checkMixSelection(in: model, firstLevel: 0.22)

    model.isolateStem(.vocals, on: chosen.id)
    try checkMixSelection(in: model, firstLevel: 0.07)
    model.toggleStem(.vocals, on: chosen.id)
    try require(model.session.tracks[0].clips[0].stemSelection == [],
                "Turning off the last isolated stem did not persist an explicit silent selection")
    try checkMixSelection(in: model, firstLevel: 0)
    model.undo()
    try checkMixSelection(in: model, firstLevel: 0.07)
    model.redo()
    try checkMixSelection(in: model, firstLevel: 0)
    model.undo()
    model.save()
    let reopened = SessionModel()
    reopened.openSession(sessionURL)
    try await settled(reopened)
    try require(reopened.session.tracks[0].clips[0].stemSelection == [StemPart.vocals.rawValue],
                "The selected stem mask did not round-trip in saved JSON")
    try checkMixSelection(in: reopened, firstLevel: 0.07)
    reopened.restoreOriginalStems(on: chosen.id)
    try require(reopened.session.tracks[0].clips[0].stemSelection == nil,
                "Restoring original stems did not return to the original mix state")
    try checkMixSelection(in: reopened, firstLevel: 0.3)
    print("Stems: legacy defaults, prepared asset restore, per-clip mix, explicit silence, undo/redo and saved mask verified")
}

@MainActor
func checkSourceMarkersAndOutPreset(_ sourceURL: URL, duration: Double, in directory: URL) async throws {
    let source = SourceMedia(path: sourceURL.path, duration: duration, bpm: 100, firstBeat: 0,
                             segments: [], waveform: [])
    var clip = TimelineClip(source: source.id, title: "Source marker fixture", start: 4, end: 7, position: 1)
    clip.rate = 1.5
    let lane = TrackLane(name: "Source markers", clips: [clip])
    let doc = MusicSession(sources: [source], tracks: [lane])
    let path = directory.appendingPathComponent("source-marker-out.beatblocks")
    try JSONEncoder().encode(doc).write(to: path)
    let model = SessionModel()
    model.openSession(path)
    try await settled(model)
    try require(model.media(source.id)?.sourceMarkers == nil && model.session.tracks[0].clips.first?.outPreset == nil,
                "Old document's missing fields did not default to no markers and no effect")

    model.select(clip.id, track: lane.id)
    model.playhead = 2
    model.addMarker()
    guard let marker = model.media(source.id)?.sourceMarkers?.first else {
        throw CheckFailure(message: "M within the selected clip did not add a source marker")
    }
    try require(marker.time == 5.5 && model.session.markers.isEmpty,
                "Marker did not translate the 1.5x clip timeline back to the original audio time")
    model.addMarker()
    try require(model.media(source.id)?.sourceMarkers?.count == 1, "Repeated marker duplicated a location")
    model.addSessionMarker()
    try require(model.session.markers.first?.time == 2, "Explicit session marker did not keep the timeline time")
    model.removeSourceMarker(marker.id, from: source.id)
    try require(model.media(source.id)?.sourceMarkers == nil && model.session.markers.count == 1,
                "Removing the source marker disturbed the independent session marker")
    model.undo()
    try require(model.media(source.id)?.sourceMarkers?.first?.id == marker.id, "Undo lost the source marker")
    model.redo()
    try require(model.media(source.id)?.sourceMarkers == nil, "Redo did not remove the same source marker")
    model.undo()

    model.setClipBPM(125, on: clip.id)
    try require(model.selectedClip?.rate == 1.25 && model.selectedClip?.position == clip.position,
                "Typed target BPM did not use the source tempo or preserve the clip start")
    model.setClipBPM(210, on: clip.id)
    try require(model.selectedClip?.rate == 1.25, "Out-of-range target BPM changed the clip")
    model.undo()
    model.setClipOutPreset(.echoOut, on: clip.id)
    guard let updated = model.selectedClip, let effect = try model.mixInputs().first?.outEffect else {
        throw CheckFailure(message: "Stored Echo Out did not reach the multitrack renderer")
    }
    try require(updated.start == clip.start && updated.end == clip.end && updated.position == clip.position
                && effect.cutoff == 3 && effect.beatLength == 0.4 && abs(model.playbackDuration - 4.6) < 0.000_001,
                "Clip Out moved source geometry or ignored the clip's effective tempo")
    model.editTrack(lane.id) { $0.muted = true }
    let muted = try model.mixInputs()
    try require(model.playbackDuration == clip.finish && muted.allSatisfy { $0.outEffect == nil },
                "A muted clip produced an effect on Main Out")
    model.undo()

    model.setClipOutBeatDivision(.half, on: clip.id)
    model.setClipOutStrength(0.35, on: clip.id)
    model.setClipOutEnabled(false, on: clip.id)
    try require(model.selectedClip?.outPreset == .echoOut && model.selectedClip?.outBeatDivision == .half,
                "Disabling Clip Out lost the selected effect or beat setting")
    let bypassed = try model.mixInputs()
    try require(bypassed.allSatisfy { $0.outEffect == nil } && model.playbackDuration == clip.finish,
                "A disabled effect still rendered a tail")
    model.setClipOutPreset(.vinylBrake, on: clip.id, enable: false)
    model.save()
    let restored = SessionModel()
    restored.openSession(path)
    try await settled(restored)
    try require(restored.media(source.id)?.sourceMarkers?.first?.id == marker.id
                && restored.session.markers.first?.time == 2
                && restored.session.tracks[0].clips.first?.outPreset == .vinylBrake
                && restored.session.tracks[0].clips.first?.isOutEffectEnabled == false,
                "Saved session lost a source marker, timeline marker, or disabled clip effect")
    restored.setClipOutEnabled(true, on: clip.id)
    let enabled = try restored.mixInputs().first?.outEffect
    try require(enabled?.preset == .vinylBrake && enabled?.division == .half && enabled?.strength == 0.35,
                "Re-enabling the saved effect lost its wet level or beat setting")
    print("Source markers and Clip Out: typed BPM, marker translation, mute, bypass, saved selection and settings verified")
}

func checkClipGainEnvelope(in directory: URL) throws {
    let first = ClipGainPoint(time: 0.65, decibels: -12)
    let second = ClipGainPoint(time: 1.18, decibels: 4)
    let last = ClipGainPoint(time: 2.05, decibels: -6)
    let points = [last, ClipGainPoint(time: 1.18, decibels: -2), first, second]
    let curve = ClipGainEnvelope(points + [ClipGainPoint(time: -.infinity, decibels: 12)])
    try require(curve.points == [first, second, last], "Clip gain points were not validated and sorted")
    try require(curve.decibels(at: 0.05) == -12 && curve.decibels(at: 2.5) == -6
                && abs(curve.decibels(at: 0.915) + 4) < 0.000_001,
                "Clip gain must interpolate in dB and hold its boundary points")

    let sampleRate = 48_000.0
    let samples = (0..<Int(sampleRate * 3)).map { frame -> Float in
        let time = Double(frame) / sampleRate
        return Float(0.1 * sin(2 * .pi * time * 413) + 0.06 * sin(2 * .pi * time * 521))
    }
    let song = SongAudio(sampleRate: sampleRate, channels: [samples, samples.map { -0.72 * $0 }])
    let position = 0.375
    let sourceStart = 0.4
    let sourceEnd = 2.5
    let rate = 1.4
    let track = UUID()
    let timelineFade = TimelineFade(start: position + 1.20, end: position + 1.5, fadeIn: false)
    func render(_ suffix: String, points: [ClipGainPoint], rate: Double, preservePitch: Bool,
                effect: ClipOutEffect? = nil, meters: Bool = false) throws -> SongAudio {
        let path = directory.appendingPathComponent("automation-\(suffix).wav")
        let clip = RenderClip(start: sourceStart, end: sourceEnd, fadeIn: 0.04, fadeOut: 0.06,
                              crossfade: 0, rate: rate, preservePitch: preservePitch)
        let mix = MixClip(audio: song, clip: clip, position: position, gain: 0.65,
                          timelineFades: effect == nil ? [timelineFade] : [], outEffect: effect,
                          trackID: track, gainPoints: points)
        if meters {
            _ = try AudioIO.mixWithTrackLevels([mix], to: path)
        } else {
            _ = try AudioIO.mix([mix], to: path)
        }
        return try AudioIO.load(path)
    }

    let startFrame = Int(position * sampleRate)
    for preservePitch in [false, true] {
        let baseline = try render("base-\(preservePitch)", points: [], rate: rate, preservePitch: preservePitch)
        let automated = try render("wet-\(preservePitch)", points: points, rate: rate, preservePitch: preservePitch)
        let metered = try render("meters-\(preservePitch)", points: points, rate: rate, preservePitch: preservePitch, meters: true)
        try require(automated.channels == metered.channels && automated.duration == baseline.duration,
                    "Clip gain changed duration or differed between export and playback mix")
        var worst = Float(0)
        for channel in automated.channels.indices {
            for frame in startFrame..<automated.channels[channel].count {
                let time = sourceStart + Double(frame - startFrame) * rate / sampleRate
                let gain = Float(pow(10, curve.decibels(at: time) / 20))
                worst = max(worst, abs(automated.channels[channel][frame] - baseline.channels[channel][frame] * gain))
            }
        }
        try require(worst < 0.000_002, "Variable speed source-time gain missed stereo output by \(worst)")
    }

    let cutoff = position + sourceEnd - sourceStart
    let quiet = [ClipGainPoint(time: 0.83, decibels: -12)]
    let attenuation = Float(pow(10, -12.0 / 20))
    for preset in [ClipOutPreset.echoOut, .vinylBrake] {
        let effect = ClipOutEffect(preset: preset, cutoff: cutoff, beatLength: 0.5, division: .one)
        let baseline = try render("base-\(preset)", points: [], rate: 1, preservePitch: false, effect: effect)
        let automated = try render("quiet-\(preset)", points: quiet, rate: 1, preservePitch: false, effect: effect)
        try require(automated.duration == baseline.duration, "Clip gain altered \(preset)'s length")
        let effectStart = preset == .echoOut ? cutoff : cutoff - 0.5
        let effectFrames = Int((effectStart * sampleRate).rounded())..<baseline.channels[0].count
        try require(baseline.channels[0][effectFrames].contains { abs($0) > 0.003 },
                    "Clip gain fixture did not produce audible samples during \(preset)")
        for (dry, wet) in zip(baseline.channels, automated.channels) {
            try require(zip(dry, wet).allSatisfy { abs($0.0 * attenuation - $0.1) < 0.000_002 },
                        "Clip gain did not propagate through \(preset)")
        }
    }
    let baseline = try render("dry", points: [], rate: rate, preservePitch: false)
    let unity = try render("unity", points: [ClipGainPoint(time: 1, decibels: 0)], rate: rate, preservePitch: false)
    try require(baseline.channels == unity.channels, "A neutral clip gain point changed the original mix")
    print("Clip gain: stereo dB interpolation, source-time rate and pitch modes, fades, effect tails, and playback/export verified")
}

func checkClipPanEnvelope(in directory: URL) throws {
    let first = ClipPanPoint(time: 0.65, pan: -1)
    let last = ClipPanPoint(time: 1.6, pan: 1)
    let curve = ClipPanEnvelope([ClipPanPoint(time: 1.6, pan: -0.5),
                                 ClipPanPoint(id: last.id, time: 1.8, pan: 0), last, first,
                                 ClipPanPoint(time: .nan, pan: 0)])
    try require(curve.points == [first, last] && curve.pan(at: 0.2) == -1 && curve.pan(at: 1.8) == 1,
                "Clip pan failed to hold endpoints or normalize duplicate and invalid points")
    try require(abs(curve.pan(at: 1.125)) < 0.000_001 && ClipPanEnvelope([], basePan: 2).pan(at: 0.8) == 1,
                "Clip pan failed to interpolate or constrain out-of-range balance")

    let sampleRate = 48_000.0
    let samples = (0..<Int(sampleRate * 2)).map { frame in Float(0.25 * sin(2 * .pi * Double(frame) * 413 / sampleRate)) }
    let stereo = SongAudio(sampleRate: sampleRate, channels: [samples, samples.map { -0.5 * $0 }])
    let position = 0.25
    let sourceStart = 0.4
    let startFrame = Int(position * sampleRate)
    let rate = 1.4
    for preservePitch in [true, false] {
        let clip = RenderClip(start: sourceStart, end: 1.8, fadeIn: 0.05, fadeOut: 0.05,
                              crossfade: 0, rate: rate, preservePitch: preservePitch)
        func render(_ suffix: String, points: [ClipPanPoint]) throws -> SongAudio {
            let url = directory.appendingPathComponent("clip-pan-\(preservePitch)-\(suffix).wav")
            let mix = MixClip(audio: stereo, clip: clip, position: position, gain: 0.8, panPoints: points)
            _ = try AudioIO.mix([mix], to: url)
            return try AudioIO.load(url)
        }
        let baseline = try render("baseline", points: [])
        let centered = try render("centered", points: [ClipPanPoint(time: 1, pan: 0)])
        let panned = try render("panned", points: curve.points)
        try require(baseline.channels == centered.channels && baseline.duration == panned.duration,
                    "Neutral pan changed channel levels or pan changed clip length")
        var worst = Float(0)
        for frame in startFrame..<panned.channels[0].count {
            let pan = curve.pan(at: sourceStart + Double(frame - startFrame) * rate / sampleRate)
            let expectedLeft = baseline.channels[0][frame] * Float(1 - max(0, pan))
            let expectedRight = baseline.channels[1][frame] * Float(1 + min(0, pan))
            worst = max(worst, abs(panned.channels[0][frame] - expectedLeft), abs(panned.channels[1][frame] - expectedRight))
        }
        try require(worst < 0.000_002, "Clip pan lost source-time alignment at variable speed (\(worst))")
    }

    let trackID = UUID()
    let clip = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let echo = ClipOutEffect(preset: .echoOut, cutoff: 1, beatLength: 0.25)
    let mono = SongAudio(sampleRate: sampleRate, channels: [samples])
    let hardRight = MixClip(audio: mono, clip: clip, position: 0, gain: 1, outEffect: echo, trackID: trackID, pan: 1)
    let meterURL = directory.appendingPathComponent("clip-pan-echo-meter.wav")
    let mix = try AudioIO.mixWithTrackLevels([hardRight], to: meterURL)
    let output = try AudioIO.load(meterURL)
    let tail = Int(sampleRate)..<output.channels[1].count
    let levels = mix.levels[trackID]?.levels(at: 1.15)
    try require(output.channels[0].allSatisfy { $0 == 0 } && output.channels[1][tail].contains { abs($0) > 0.01 }
                && levels.map { $0[0] == TrackLevelEnvelope.floorDB && $0[1] > TrackLevelEnvelope.floorDB } == true,
                "Mono clip pan leaked into the opposite output, Echo Out tail, or track meter")

    let pluginURL = directory.appendingPathComponent("clip-pan-echo-plugin-input.wav")
    _ = try AudioIO.mixPluginInput([hardRight], to: pluginURL)
    let pluginInput = try AudioIO.load(pluginURL)
    try require(zip(output.channels, pluginInput.channels).allSatisfy { output, input in
        output.count == input.count && zip(output, input).allSatisfy { abs($0 - $1) < 0.000_002 }
    }, "Clip pan changed when sent to a track plug-in")
    print("Clip pan: neutral stereo, source-time trim and speed, mono, Echo Out, meters, and plug-in input verified")
}

func checkClipOutAudio(in directory: URL) throws {
    let rate = 48_000.0
    let beat = 0.4
    let position = 0.25
    let cutoff = 1.25
    let samples: [Float] = (0..<Int(rate)).map { frame in
        let t = Double(frame) / rate - 0.83
        guard t >= 0, t < 0.04 else { return 0 }
        return Float(0.4 * sin(2 * .pi * t * 750) * exp(-t * 90))
    }
    let song = SongAudio(sampleRate: rate, channels: [samples])
    let range = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    func render(_ preset: ClipOutPreset?, duration: Double) throws -> SongAudio {
        let path = directory.appendingPathComponent("out-\(preset?.rawValue ?? "dry").wav")
        let effect = preset.map { ClipOutEffect(preset: $0, cutoff: cutoff, beatLength: beat) }
        let input = MixClip(audio: song, clip: range, position: position, gain: 1, outEffect: effect)
        let outputDuration = try AudioIO.mix([input], to: path)
        try require(abs(outputDuration - duration) < 0.000_001, "Incorrect rendered duration for clip tail effect")
        return try checkWAV(path, duration: duration)
    }
    func peak(_ audio: SongAudio, start: Double, end: Double) -> Float {
        let frames = Int((start * rate).rounded())..<Int((end * rate).rounded())
        return audio.channels[0][frames].map(abs).max() ?? 0
    }
    let dry = try render(nil, duration: cutoff)
    let echo = try render(.echoOut, duration: cutoff + 4 * beat)
    let reverb = try render(.reverbOut, duration: cutoff + 2.5)
    try require(dry.channels.indices.allSatisfy { channel in
        dry.channels[channel].elementsEqual(echo.channels[channel].prefix(Int(cutoff * rate)))
            && dry.channels[channel].elementsEqual(reverb.channels[channel].prefix(Int(cutoff * rate)))
    }, "Adding a Deck Out effect changed the pre-cutoff samples")
    let onset = position + 0.83
    let originalPeak = peak(dry, start: onset, end: onset + 0.04)
    for repeatNumber in 1...4 {
        let time = onset + Double(repeatNumber) * beat
        let actual = peak(echo, start: time, end: time + 0.04)
        try require(abs(actual / originalPeak - pow(Float(0.52), Float(repeatNumber))) < 0.001,
                    "Echo repeat \(repeatNumber) was early, late, or failed to decay")
    }
    try require(peak(echo, start: cutoff + 0.025, end: onset + beat - 0.02) == 0,
                "Echo was audible before the first expected beat")
    let early = peak(reverb, start: cutoff + 0.015, end: cutoff + 0.45)
    let late = peak(reverb, start: cutoff + 1, end: cutoff + 1.5)
    try require(early > 0.0001 && late < early && reverb.channels[0].last == 0
                && !reverb.channels[0].suffix(100_000).elementsEqual(reverb.channels[1].suffix(100_000)),
                "The native Hall reverb failed to decay with distinct stereo channels")
    print("Clip Out DSP: unchanged dry samples, four exact beat repeats and decaying stereo Hall verified")
}

func checkClipOutBeatDivisions(in directory: URL) throws {
    let rate = 48_000.0
    let beat = 0.48
    let position = 0.25
    let cutoff = position + 1
    let onset = cutoff - 0.020
    let burstLength = 0.006
    let divisions: [(ClipOutBeatDivision, Double)] = [(.one, 1), (.half, 0.5), (.quarter, 0.25), (.eighth, 0.125)]
    let frames = 0..<Int(rate)
    let pulse = frames.map { frame -> Float in
        let t = position + Double(frame) / rate - onset
        guard t >= 0, t < burstLength else { return 0 }
        return Float(0.35 * sin(2 * .pi * 800 * t))
    }
    let hallInput = frames.map { frame -> Float in
        let t = Double(frame) / rate
        guard (0.52..<0.98).contains(t) else { return 0 }
        return Float(0.13 * sin(2 * .pi * 437 * t) + 0.09 * sin(2 * .pi * 1397 * t))
    }
    let echoSource = SongAudio(sampleRate: rate, channels: [pulse])
    let reverbSource = SongAudio(sampleRate: rate, channels: [hallInput])
    let clip = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)

    func render(_ audio: SongAudio, effect: ClipOutEffect?, name: String, ending: Double) throws -> SongAudio {
        let url = directory.appendingPathComponent("out-beat-\(name).wav")
        let input = MixClip(audio: audio, clip: clip, position: position, gain: 1, outEffect: effect)
        let length = try AudioIO.mix([input], to: url)
        let decoded = try checkWAV(url, duration: ending)
        try require(abs(length - ending) < 0.5 / rate
                    && decoded.channels[0].count == Int((ending * rate).rounded()),
                    "\(name): output did not end at the intended sample")
        return decoded
    }

    let dryPulse = try render(echoSource, effect: nil, name: "dry-pulse", ending: cutoff)
    let dryHall = try render(reverbSource, effect: nil, name: "dry-hall", ending: cutoff)
    for (division, multiplier) in divisions {
        let interval = beat * multiplier
        let echo = ClipOutEffect(preset: .echoOut, cutoff: cutoff, beatLength: beat, division: division)
        let hall = ClipOutEffect(preset: .reverbOut, cutoff: cutoff, beatLength: beat, division: division)
        try require(abs(echo.interval - interval) < 0.000_001 && abs(hall.tailDuration - interval) < 0.000_001,
                    "\(division.rawValue): wrong fraction of effective beat")
        let echoed = try render(echoSource, effect: echo, name: "echo-\(division.rawValue)", ending: cutoff + 4 * interval)
        let reverberated = try render(reverbSource, effect: hall, name: "hall-\(division.rawValue)", ending: cutoff + interval)
        try require(dryPulse.channels[0].elementsEqual(echoed.channels[0].prefix(Int(cutoff * rate)))
                    && dryHall.channels[0].elementsEqual(reverberated.channels[0].prefix(Int(cutoff * rate))),
                    "\(division.rawValue): the effect altered clip audio before the cutoff")

        let firstRepeat = onset + interval
        try require(clipOutPeak(echoed, channel: 0, from: cutoff + 0.008, to: firstRepeat - 0.002) == 0,
                    "\(division.rawValue): Echo Out leaked before the selected delay")
        var priorPeak: Float = 1
        for repeatNumber in 1...4 {
            let time = onset + Double(repeatNumber) * interval
            let peak = clipOutPeak(echoed, channel: 0, from: time + 0.0005, to: time + burstLength)
            try require(peak > 0.001 && peak < priorPeak,
                        "\(division.rawValue): missing, misaligned or non-decaying echo repeat \(repeatNumber)")
            priorPeak = peak
        }
        let wetPeak = clipOutPeak(reverberated, channel: 0, from: cutoff + 0.005, to: cutoff + interval - 0.002)
        try require(wetPeak > 0.0001 && reverberated.channels.allSatisfy { $0.last == 0 },
                    "\(division.rawValue): Reverb Out tail was silent or did not taper to its exact end")
    }
    print("Clip Out beat values: full through eighth-beat Echo offsets, four repeats and exact single-division Reverb tails verified")
}

func clipOutPeak(_ audio: SongAudio, channel: Int, from start: Double, to end: Double) -> Float {
    let samples = audio.channels[channel]
    let first = max(0, Int((start * audio.sampleRate).rounded()))
    let last = min(samples.count, Int((end * audio.sampleRate).rounded()))
    return first < last ? samples[first..<last].reduce(0) { max($0, abs($1)) } : 0
}

func checkVinylBrake(in directory: URL) throws {
    let rate = 48_000.0
    let beat = 0.48
    let position = 0.235
    let sourceLength = 1.25
    let end = position + sourceLength
    let endFrame = Int((end * rate).rounded())
    let frequencies = [720.0, 1_220.0]
    let channels = frequencies.map { frequency in
        (0..<Int(sourceLength * rate)).map { frame in
            Float(0.24 * sin(2 * Double.pi * frequency * Double(frame) / rate))
        }
    }
    let audio = SongAudio(sampleRate: rate, channels: channels)
    let clip = RenderClip(start: 0, end: sourceLength, fadeIn: 0, fadeOut: 0, crossfade: 0)

    func render(_ effect: ClipOutEffect?, suffix: String) throws -> SongAudio {
        let output = directory.appendingPathComponent("brake-\(suffix).wav")
        let input = MixClip(audio: audio, clip: clip, position: position, gain: 1, outEffect: effect)
        let duration = try AudioIO.mix([input], to: output, floatingPointOutput: true)
        try require(abs(duration - end) < 0.5 / rate, "Vinyl Brake changed the clip's finish time")
        return try checkWAV(output, duration: end)
    }

    func pitch(of samples: [Float], in frames: Range<Int>) -> Double {
        let crossings = frames.reduce(0) { total, index in
            total + (samples[index - 1] < 0 && samples[index] >= 0 ? 1 : 0)
        }
        return Double(crossings) * rate / Double(frames.count)
    }

    let dry = try render(nil, suffix: "dry")
    for division in ClipOutBeatDivision.allCases {
        let effect = ClipOutEffect(preset: .vinylBrake, cutoff: end, beatLength: beat, division: division)
        let wet = try render(effect, suffix: division.rawValue)
        let frames = Int((effect.interval * rate).rounded())
        let start = endFrame - frames
        let early = (start + frames / 10)..<(start + 3 * frames / 10)
        let late = (start + 5 * frames / 10)..<(start + 7 * frames / 10)
        for channel in channels.indices {
            let actual = wet.channels[channel]
            let original = dry.channels[channel]
            try require(actual.count == endFrame && original.prefix(start + 1).elementsEqual(actual.prefix(start + 1)),
                        "\(division.rawValue) brake altered audio before its onset")
            try require(abs(pitch(of: actual, in: early) / frequencies[channel] - 0.8) < 0.14
                        && abs(pitch(of: actual, in: late) / frequencies[channel] - 0.4) < 0.14
                        && actual.last == 0, "\(division.rawValue) brake did not slow to a silent stop in both channels")
        }
    }

    let off = ClipOutEffect(preset: .vinylBrake, cutoff: end, beatLength: beat, division: .one, strength: 0)
    let full = ClipOutEffect(preset: .vinylBrake, cutoff: end, beatLength: beat, division: .one)
    let blended = ClipOutEffect(preset: .vinylBrake, cutoff: end, beatLength: beat, division: .one, strength: 0.35)
    let bypassed = try render(off, suffix: "bypass")
    let wet = try render(full, suffix: "full")
    let mix = try render(blended, suffix: "blended")
    try require(bypassed.channels == dry.channels, "0% Vinyl Brake changed the dry mix")
    for channel in channels.indices {
        try require((0..<endFrame).allSatisfy { frame in
            let desired = 0.65 * dry.channels[channel][frame] + 0.35 * wet.channels[channel][frame]
            return abs(mix.channels[channel][frame] - desired) < 0.000_002
        }, "Vinyl Brake dry/wet ratio did not match the effect strength")
    }

    let fractional = RenderClip(start: 0.49 / rate, end: 28_799.51 / rate, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let roundedStop = position + 28_800 / rate
    let effect = ClipOutEffect(preset: .vinylBrake, cutoff: position + fractional.end - fractional.start, beatLength: beat)
    let output = directory.appendingPathComponent("brake-fractional.wav")
    _ = try AudioIO.mix([MixClip(audio: audio, clip: fractional, position: position, gain: 1, outEffect: effect)],
                        to: output, floatingPointOutput: true)
    let rounded = try checkWAV(output, duration: roundedStop)
    try require(rounded.channels[0].count == Int((roundedStop * rate).rounded())
                && rounded.channels.allSatisfy { $0.last == 0 }, "Rounding leaked a dry frame after the Vinyl Brake stop")
    print("Vinyl Brake: sample-accurate onset and unchanged finish, stereo pitch deceleration, and dry/wet verified")
}

@MainActor
func checkClipOutEffectRouting(in directory: URL) async throws {
    let rate = 48_000.0
    let original = directory.appendingPathComponent("stem-out-original.wav")
    let full = RenderClip(start: 0, end: 2, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let frames = 0..<Int(2 * rate)
    let stems: [(StemPart, [Float], [Float])] = StemPart.allCases.map { part in
        let levels = frames.map { frame -> (Float, Float) in
            let time = Double(frame) / rate
            let pulse = (1.475..<1.483).contains(time)
            let sustain = (0.55..<1.4).contains(time)
            switch part {
            case .vocals: return (pulse ? 0.375 : 0, 0)
            case .drums: return (0, pulse ? 0.25 : 0)
            case .melody: return sustain ? (0.0625, 0.125) : (0, 0)
            case .bass: return sustain ? (0.125, 0.0625) : (0, 0)
            }
        }
        return (part, levels.map(\.0), levels.map(\.1))
    }
    var mix = Array(repeating: [Float](repeating: 0, count: frames.count), count: 2)
    var paths: [String: String] = [:]
    for (part, left, right) in stems {
        let url = directory.appendingPathComponent("stem-out-\(part.rawValue).wav")
        _ = try AudioIO.render(SongAudio(sampleRate: rate, channels: [left, right]), clips: [full], to: url)
        paths[part.rawValue] = url.path
        for frame in frames {
            mix[0][frame] += left[frame]
            mix[1][frame] += right[frame]
        }
    }
    _ = try AudioIO.render(SongAudio(sampleRate: rate, channels: mix), clips: [full], to: original)

    var source = SourceMedia(path: original.path, duration: 2, bpm: 96, firstBeat: 0, segments: [], waveform: [])
    source.stemPaths = paths
    var clip = TimelineClip(source: source.id, title: "FX route fixture", start: 0.25, end: 1.5, position: 0.25)
    clip.rate = 1.25
    clip.preservePitch = false
    clip.outPreset = .reverbOut
    let lane = TrackLane(name: "FX routing", clips: [clip])
    let sessionURL = directory.appendingPathComponent("stem-out.beatblocks")
    try JSONEncoder().encode(MusicSession(sources: [source], tracks: [lane])).write(to: sessionURL)
    let model = SessionModel()
    model.openSession(sessionURL)
    try await settled(model)
    model.select(clip.id, track: lane.id)
    let legacy = try model.mixInputs().first?.outEffect
    try require(model.selectedClip?.outBeatDivision == nil && model.selectedClip?.outEffectRoute == nil
                && legacy?.tailDuration == 2.5, "Legacy Reverb Out did not retain its original tail and whole-clip route")

    func render(_ model: SessionModel, name: String, ending: Double) throws -> SongAudio {
        let destination = directory.appendingPathComponent("stem-out-mix-\(name).wav")
        let duration = try AudioIO.mix(model.mixInputs(), to: destination)
        try require(abs(model.playbackDuration - ending) < 0.000_001 && abs(duration - ending) < 0.5 / rate,
                    "\(name): session playback and rendered FX ending differed")
        return try checkWAV(destination, duration: ending)
    }
    model.setClipOutPreset(nil, on: clip.id)
    let dry = try render(model, name: "dry", ending: clip.finish)
    model.setClipOutPreset(.echoOut, on: clip.id)
    try require(model.selectedClip?.outBeatDivision == .one, "A newly enabled Out effect did not default to one beat")
    model.setClipOutBeatDivision(.quarter, on: clip.id)
    model.setClipOutEffectRoute([.vocals], on: clip.id)
    try await settled(model)
    let wetInputs = try model.mixInputs()
    guard let updated = model.selectedClip, let effect = wetInputs.compactMap(\.outEffect).first else {
        throw CheckFailure(message: "The selected vocals route did not reach timeline playback")
    }
    try require(updated.outEffectRoute == [.vocals] && model.activeStems(for: updated) == Set(StemPart.allCases)
                && updated.start == clip.start && updated.end == clip.end && updated.position == clip.position
                && wetInputs.count == 4 && wetInputs.compactMap(\.outEffect).count == 1
                && effect.cutoff == clip.finish && effect.beatLength == 0.5 && effect.interval == 0.125,
                "Selecting a wet stem altered dry audibility, geometry or the clip's adjusted tempo")
    let ending = clip.finish + 0.5
    let rendered = try render(model, name: "vocals", ending: ending)
    // Varispeed interpolation and separate 24-bit WAV rounding can differ by a few quantization steps.
    let dryDifference = zip(dry.channels, rendered.channels).reduce(Float(0)) { previous, pair in
        zip(pair.0, pair.1).reduce(previous) { max($0, abs($1.0 - $1.1)) }
    }
    try require(dryDifference < 0.000_001, "Non-target audible stems changed before the dry cutoff (peak difference \(dryDifference))")
    try require(clipOutPeak(rendered, channel: 0, from: clip.finish + 0.106, to: clip.finish + 0.113) > 0.05
                && clipOutPeak(rendered, channel: 1, from: clip.finish, to: ending) == 0,
                "The vocals were not echoed on time, or the unselected stems leaked into the effect")

    model.setClipOutEffectRoute([.vocals, .drums], on: clip.id)
    try await settled(model)
    let layered = try render(model, name: "vocals-and-drums", ending: ending)
    try require(clipOutPeak(layered, channel: 1, from: clip.finish + 0.106, to: clip.finish + 0.113) > 0.05,
                "Adding drums to the FX route did not produce their own echo")
    model.undo()
    model.toggleStem(.vocals, on: clip.id)
    try await settled(model)
    let mutedTarget = try render(model, name: "muted-wet-target", ending: clip.finish)
    try require(clipOutPeak(mutedTarget, channel: 1, from: clip.finish - 0.020, to: clip.finish - 0.013) > 0.2,
                "Muting the target FX stem also muted the audible dry drums")
    model.undo()
    model.setClipOutEffectRoute([], on: clip.id)
    try await settled(model)
    let emptyRoute = try render(model, name: "empty-route", ending: clip.finish)
    try require(emptyRoute.channels == dry.channels, "An explicit empty FX route did not preserve the dry arrangement")
    model.undo()
    try require(model.selectedClip?.outEffectRoute == [.vocals], "Undo did not restore the prior FX stem route")
    model.save()

    let reopened = SessionModel()
    reopened.openSession(sessionURL)
    try await settled(reopened)
    let stored = reopened.session.tracks[0].clips[0]
    try require(stored.outEffectRoute == [.vocals] && stored.outBeatDivision == .quarter,
                "Session round-trip did not restore FX beat division and stem route")
    let playbackURL = directory.appendingPathComponent("stem-out-metered-playback.wav")
    let playback = try AudioIO.mixWithTrackLevels(reopened.mixInputs(), to: playbackURL)
    let readback = try checkWAV(playbackURL, duration: ending)
    let tailLevels = playback.levels[lane.id]?.levels(at: clip.finish + 0.108)
    try require(playback.duration == ending && readback.channels == rendered.channels
                && tailLevels.map { $0[0] > -40 && $0[1] == TrackLevelEnvelope.floorDB } == true,
                "The reopened metered playback render did not match offline export and its selected wet channel")

    guard let vocalsPath = paths[StemPart.vocals.rawValue] else {
        throw CheckFailure(message: "The routing fixture lost its vocals stem path")
    }
    let vocalsURL = URL(fileURLWithPath: vocalsPath)
    let parked = vocalsURL.appendingPathExtension("moved")
    try FileManager.default.moveItem(at: vocalsURL, to: parked)
    defer { try? FileManager.default.moveItem(at: parked, to: vocalsURL) }
    let unavailable = SessionModel()
    unavailable.openSession(sessionURL)
    try await settled(unavailable, allowingError: true)
    let fallback = try? unavailable.mixInputs()
    try require(unavailable.error != nil && fallback == nil,
                "A missing routed stem silently fell back to processing the whole mix")
    print("Clip Out stem routing: wet subsets, dry unselected stems, empty and missing routes, legacy/default settings, undo and export/playback parity verified")
}

@MainActor
func checkTrackDJMixer(in directory: URL) throws {
    let rate = 48_000.0
    let range = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let frequencies = [50.0, 1_050.0, 11_500.0]
    let tones = (0..<Int(rate)).map { frame in
        let time = Double(frame) / rate
        return Float(frequencies.reduce(0.0) { $0 + 0.08 * sin(2 * .pi * $1 * time) })
    }
    let audio = SongAudio(sampleRate: rate, channels: [tones, tones.map { $0 * -0.5 }])
    let model = SessionModel()
    let track = model.session.tracks[0]
    let trackID = track.id
    let encoded = try JSONEncoder().encode(track)
    let restored = try JSONDecoder().decode(TrackLane.self, from: encoded)
    try require(restored.djMixer.isNeutral && !String(decoding: encoded, as: UTF8.self).contains("djMixer"),
                "A pre-EQ session must restore an unchanged track")

    func input(_ settings: TrackDJMixer) -> MixClip {
        MixClip(audio: audio, clip: range, position: 0, gain: 1, trackID: trackID, djMixer: settings)
    }
    func render(_ name: String, settings: TrackDJMixer) throws -> SongAudio {
        let path = directory.appendingPathComponent("dj-mixer-\(name).wav")
        _ = try AudioIO.mix([input(settings)], to: path)
        return try checkWAV(path, duration: 1)
    }
    func dbChange(_ output: SongAudio, relativeTo original: SongAudio, hertz: Double) -> Double {
        func amplitude(_ audio: SongAudio) -> Double {
            (24_000..<48_000).reduce(0.0) { sum, frame in
                sum + Double(audio.channels[0][frame]) * sin(2 * .pi * hertz * Double(frame) / rate)
            }
        }
        // Project onto both quadratures so the biquad's phase is independent of measured gain.
        func magnitude(_ audio: SongAudio) -> Double {
            let real = (24_000..<48_000).reduce(0.0) { sum, frame in
                sum + Double(audio.channels[0][frame]) * cos(2 * .pi * hertz * Double(frame) / rate)
            }
            return hypot(real, amplitude(audio))
        }
        return 20 * log10(magnitude(output) / magnitude(original))
    }

    let dry = try render("neutral", settings: track.djMixer)
    let eq = TrackDJMixer(lowDB: 6, midDB: -6, highDB: 6)
    let equalized = try render("eq", settings: eq)
    try require(dbChange(equalized, relativeTo: dry, hertz: 50) > 5 &&
                dbChange(equalized, relativeTo: dry, hertz: 1_050) < -5 &&
                dbChange(equalized, relativeTo: dry, hertz: 11_500) > 5,
                "Three-band DJ EQ did not boost shelves and cut the mid band")
    let lowPass = try render("low-pass", settings: TrackDJMixer(filter: -1))
    let highPass = try render("high-pass", settings: TrackDJMixer(filter: 1))
    try require(dbChange(lowPass, relativeTo: dry, hertz: 11_500) < -40 &&
                dbChange(lowPass, relativeTo: dry, hertz: 50) > -1 &&
                dbChange(highPass, relativeTo: dry, hertz: 50) < -40 &&
                dbChange(highPass, relativeTo: dry, hertz: 11_500) > -2,
                "Filter directions removed the wrong frequency bands")

    model.setTrackDJMixer(eq, on: trackID)
    let stored = try JSONEncoder().encode(model.session)
    let reopened = try JSONDecoder().decode(MusicSession.self, from: stored)
    try require(reopened.tracks[0].djMixer == eq, "Session lost its DJ mixer settings")
    model.undo()
    try require(model.session.tracks[0].djMixer.isNeutral, "Undo did not restore a neutral track mixer")
    model.redo()
    try require(model.session.tracks[0].djMixer == eq, "Redo did not restore the DJ mixer")

    var filteredEQ = eq
    filteredEQ.filter = 0.4
    model.setTrackDJMixer(filteredEQ, on: trackID)
    model.setTrackDJMixer(filteredEQ.resettingEQ, on: trackID)
    let reset = model.session.tracks[0].djMixer
    try require(!reset.hasEQ && reset.filter == 0.4, "Reset EQ did not preserve the filter")
    model.undo()
    try require(model.session.tracks[0].djMixer == filteredEQ, "Reset EQ was not one undoable change")

    let meterPath = directory.appendingPathComponent("dj-mixer-metered.wav")
    let metered = try AudioIO.mixWithTrackLevels([input(eq)], to: meterPath)
    let playback = try checkWAV(meterPath, duration: 1)
    let levels = metered.levels[trackID]?.levels(at: 0.75)
    try require(playback.channels == equalized.channels &&
                levels.map { $0[1] < $0[0] && $0[1] > TrackLevelEnvelope.floorDB } == true,
                "Metered playback diverged from export or lost independent stereo level measurements")
    let pluginInput = directory.appendingPathComponent("dj-mixer-plugin-input.wav")
    _ = try AudioIO.mixPluginInput([input(eq)], to: pluginInput)
    let beforePlugin = try checkWAV(pluginInput, duration: 1)
    try require(abs(dbChange(beforePlugin, relativeTo: dry, hertz: 1_050)) < 0.000_1,
                "DJ EQ affected the plugin input and would be applied twice")
    print("DJ mixer: EQ bands, EQ reset, low/high-pass, session undo/redo, plugin routing and stereo playback/export parity verified")
}

func checkTrackLevels(in directory: URL) throws {
    let rate = 48_000.0
    let firstID = UUID()
    let secondID = UUID()
    let mutedID = UUID()
    let silence: [Float] = [TrackLevelEnvelope.floorDB, TrackLevelEnvelope.floorDB]
    func voice(left: Float, right: Float, position: Double, duration: Double, gain: Float = 1,
               trackID: UUID? = nil, out: ClipOutEffect? = nil) -> MixClip {
        let audio = SongAudio(sampleRate: rate, channels: [
            [Float](repeating: left, count: Int(rate * duration)),
            [Float](repeating: right, count: Int(rate * duration))
        ])
        let clip = RenderClip(start: 0, end: duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
        return MixClip(audio: audio, clip: clip, position: position, gain: gain, outEffect: out, trackID: trackID)
    }
    let echo = ClipOutEffect(preset: .echoOut, cutoff: 1, beatLength: 0.25)
    let input = [
        voice(left: 0.5, right: 0.25, position: 0, duration: 1, gain: 0.5, trackID: firstID, out: echo),
        voice(left: -0.25, right: -0.125, position: 0.4, duration: 0.2, trackID: firstID),
        voice(left: 0.125, right: 0.5, position: 1.5, duration: 0.5, trackID: secondID),
        voice(left: 0.9, right: 0.9, position: 0, duration: 1, gain: 0, trackID: mutedID),
        voice(left: 0.01, right: 0.01, position: 2.25, duration: 0.25)
    ]
    let file = directory.appendingPathComponent("track-levels.wav")
    let standard = directory.appendingPathComponent("track-levels-standard.wav")
    let measured = try AudioIO.mixWithTrackLevels(input, to: file)
    let standardDuration = try AudioIO.mix(input, to: standard)
    let standardAudio = try AudioIO.load(standard)
    let meteredAudio = try AudioIO.load(file)
    try require(measured.duration == 2.5 && standardDuration == measured.duration
                && standardAudio.channels == meteredAudio.channels,
                "Collecting a strip meter changed the rendered project or its samples")
    guard let first = measured.levels[firstID], let second = measured.levels[secondID],
          let muted = measured.levels[mutedID], measured.levels.count == 3 else {
        throw CheckFailure(message: "Per-track meters omitted a strip or included unmapped audio")
    }
    func meets(_ values: [Float], left: Float, right: Float) -> Bool {
        abs(values[0] - 20 * log10(left)) < 0.02 && abs(values[1] - 20 * log10(right)) < 0.02
    }
    try require(meets(first.levels(at: 0.25), left: 0.25, right: 0.125)
                && second.levels(at: 0.25) == silence && muted.levels(at: 0.25) == silence,
                "Meter did not show distinct left/right fader-adjusted levels independently per strip")
    try require(first.levels(at: 0.5) == silence,
                "Two opposite waveforms on the same strip did not cancel before measurement")
    try require(meets(first.levels(at: 1.125), left: 0.25 * 0.52, right: 0.125 * 0.52)
                && second.levels(at: 1.125) == silence && meets(second.levels(at: 1.75), left: 0.125, right: 0.5),
                "Out effect tail or overlapping track level was not assigned to its own strip")
    try require(first.levels(at: 2.375) == silence && second.levels(at: 2.375) == silence
                && first.levels(at: 2.5) == silence && second.levels(at: .nan) == silence,
                "Unmapped audio, timeline end, or invalid times produced a meter signal")
    print("Track meters: independent stereo fader peaks, same-strip cancellation, mute, gaps, unmapped audio and Echo Out verified")
}

func checkMainOutEffect(_ audio: SongAudio, in directory: URL) async throws {
    guard var effect = MasterAudioUnit.availableEffects().first(where: {
        $0.manufacturer == kAudioUnitManufacturer_Apple && $0.subtype == kAudioUnitSubType_NBandEQ
    }) else { throw CheckFailure(message: "System Apple AUNBandEQ did not appear in the effect list") }
    let gainAddress = AUParameterAddress(kAUNBandEQParam_GlobalGain)
    let originalParameters = try await MasterAudioUnit.parameters(for: effect)
    try require(originalParameters.contains { $0.address == gainAddress }, "Apple EQ global gain was not exposed")
    effect.parameterValues[gainAddress] = -6
    let stored = try JSONEncoder().encode(effect)
    effect = try JSONDecoder().decode(MasterEffect.self, from: stored)

    let render = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let mix = [MixClip(audio: audio, clip: render, position: 0, gain: 0.5),
               MixClip(audio: audio, clip: render, position: 0.25, gain: 0.2)]
    let source = directory.appendingPathComponent("master-dry.wav")
    let wet = directory.appendingPathComponent("master-wet.wav")
    let bypassed = directory.appendingPathComponent("master-bypassed.wav")
    let dryDuration = try AudioIO.mix(mix, to: source)
    let dryBytes = try Data(contentsOf: source)
    let outputDuration = try await MasterAudioUnit.render(source: source, to: wet, effect: effect)
    var bypass = effect
    bypass.bypassed = true
    let bypassedDuration = try await MasterAudioUnit.render(source: source, to: bypassed, effect: bypass)
    let dryMix = try checkWAV(source, duration: dryDuration)
    let wetMix = try checkWAV(wet, duration: dryDuration)
    let bypassMix = try checkWAV(bypassed, duration: dryDuration)
    let wetFile = try AVAudioFile(forReading: wet)
    func rms(_ samples: [Float]) -> Double {
        sqrt(samples.reduce(0.0) { sum, sample in sum + Double(sample) * Double(sample) } / Double(samples.count))
    }
    let attenuation = 20 * log10(rms(wetMix.channels[0]) / rms(dryMix.channels[0]))
    try require(dryDuration == 1.25 && outputDuration == dryDuration && bypassedDuration == dryDuration
                && wetMix.channels.count == 2 && wetMix.sampleRate == 48_000 && wetMix.channels[0].count == 60_000
                && wetFile.fileFormat.streamDescription.pointee.mBitsPerChannel == 24
                && abs(attenuation + 6) < 0.05
                && abs(rms(bypassMix.channels[0]) - rms(dryMix.channels[0])) < 0.000_001,
                "Master EQ did not apply −6 dB to the complete stereo 48 kHz 24-bit mix or bypass cleanly")

    let validOutputBytes = try Data(contentsOf: wet)
    let missing = MasterEffect(type: effect.type, subtype: 0x7a7a7a7a,
                               manufacturer: kAudioUnitManufacturer_Apple, name: "Missing test AU")
    var rejected = false
    do { _ = try await MasterAudioUnit.render(source: source, to: wet, effect: missing) }
    catch { rejected = true }
    let afterFailure = try Data(contentsOf: wet)
    let dryAfterRender = try Data(contentsOf: source)
    try require(rejected && afterFailure == validOutputBytes && dryAfterRender == dryBytes,
                "An unavailable AU changed an existing destination or dry source")
    print("Main Out AU: built-in Apple EQ, persisted −6 dB over both tracks, bypass, exact WAV format and failure safety verified")
}

@main
struct EngineSmoke {
    @MainActor
    static func main() async {
        do {
            try await run()
        } catch {
            let failure = error as NSError
            fputs("Check failed: \(failure.domain) (\(failure.code)) \(failure.localizedDescription) \(failure.userInfo)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    static func run() async throws {
        setbuf(stdout, nil)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBlocks-Checks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = syntheticTrack()
        try verifyAnalysis(audio, name: "Synthetic stereo")
        print("Checking audio beat diagnostics")
        try checkSourceBeatDiagnostics()
        print("Checking sequence render")
        try checkRender(audio, in: directory)
        print("Checking multitrack render")
        try checkMix(audio, in: directory)
        print("Checking stereo track strip meters")
        try checkTrackLevels(in: directory)
        try checkTrackDJMixer(in: directory)
        print("Checking speed and pitch rendering")
        try checkPlaybackRate(in: directory)
        print("Checking fixed crossfade rendering")
        try checkAnchoredFadeAudio(in: directory)
        print("Checking Echo Out and Reverb Out WAVs")
        try checkClipOutAudio(in: directory)
        try checkClipGainEnvelope(in: directory)
        try checkClipPanEnvelope(in: directory)
        try checkClipOutBeatDivisions(in: directory)
        try checkVinylBrake(in: directory)
        try await checkMagnetPreview(in: directory)
        print("Checking touching crossfade with source handles")
        try await checkTouchingCrossfade(in: directory)
        print("Checking session model")
        try await checkSessionModel(audio, in: directory)
        print("Checking multi-song import")
        try await checkBatchImport(audio, in: directory)
        print("Checking first audio placement")
        try await checkFirstAudioPlacement(audio, in: directory)
        print("Checking timeline song drop")
        try await checkSongDrop(audio, in: directory)
        print("Checking per-clip stem selection")
        try await checkStemSelections(in: directory)
        print("Checking per-clip effect stem routing")
        try await checkClipOutEffectRouting(in: directory)
        print("Checking Main Out Audio Unit")
        try await checkMainOutEffect(audio, in: directory)
        if let location = CommandLine.arguments.dropFirst().first {
            print("Checking full song load and export")
            try checkRealSong(location, in: directory)
        }
    }
}
