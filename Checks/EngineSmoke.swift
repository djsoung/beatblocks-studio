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

func checkWAV(_ url: URL, duration: Double, allowSilence: Bool = false) throws -> SongAudio {
    let output = try AudioIO.load(url)
    try require(abs(output.duration - duration) < 0.003, "Unexpected WAV duration \(output.duration), expected \(duration)")
    try require(!output.channels.isEmpty, "Missing WAV channels")
    let peak = output.channels.reduce(Float(0)) { overall, channel in
        max(overall, channel.reduce(Float(0)) { max($0, abs($1)) })
    }
    try require(peak.isFinite && (allowSilence || peak > 0) && peak <= 1.001, "Invalid WAV peak \(peak)")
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

@MainActor
func checkFadeCurveEditing(in directory: URL) async throws {
    let sampleRate = 48_000.0
    let sourceLength = 3.0
    let whole = RenderClip(start: 0, end: sourceLength, fadeIn: 0, fadeOut: 0, crossfade: 0)
    let clips = try [Float(0.2), Float(0.6)].enumerated().map { index, amplitude -> SourceMedia in
        let source = SongAudio(sampleRate: sampleRate, channels: [[Float](repeating: amplitude, count: Int(sourceLength * sampleRate))])
        let file = directory.appendingPathComponent("fade-curve-source-\(index).wav")
        _ = try AudioIO.render(source, clips: [whole], to: file)
        return SourceMedia(path: file.path, duration: sourceLength, bpm: 120, firstBeat: 0, segments: [], waveform: [])
    }
    let outgoing = TimelineClip(source: clips[0].id, title: "Outgoing", start: 0, end: 3)
    let incoming = TimelineClip(source: clips[1].id, title: "Incoming", start: 0, end: 3, position: 2)
    let lane = TrackLane(name: "Curves", clips: [outgoing, incoming])
    let document = directory.appendingPathComponent("fade-curves.beatblocks")
    try JSONEncoder().encode(MusicSession(sources: clips, tracks: [lane])).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)
    try require(model.session.tracks[0].clips.allSatisfy {
        $0.fadeInBend == nil && $0.fadeOutBend == nil && $0.crossfadeBend == nil
    }, "A legacy fade without curve keys must load neutral")

    model.adjustClipFade(outgoing.id, leading: true, seconds: 0.8, bend: -1)
    model.adjustClipFade(incoming.id, leading: false, seconds: 0.6, bend: -1)
    let preview = model.crossfadePreview(on: lane.id, incoming: incoming.id, seconds: 0.6, bend: 5)
    try require(abs((preview?.duration ?? 0) - 0.6) < 0.000_001 && preview?.bend == 1,
                "Crossfade preview did not clamp the curve and retain the proposed width")
    model.resizeCrossfade(on: lane.id, incoming: incoming.id, seconds: 0.6, bend: 1)
    model.resizeCrossfade(on: lane.id, incoming: incoming.id, seconds: 0.5)
    try require(model.crossfadeWindows(in: model.session.tracks[0]).first?.bend == 1,
                "Resizing an existing fade must retain its curve")
    model.undo()
    let timeline = model.session.tracks[0].clips
    try require(timeline.map(\.position) == [0, 2] && timeline.map(\.start) == [0, 0]
                && timeline.map(\.end) == [3, 3] && abs((timeline[1].crossfadeWidth ?? 0) - 0.6) < 0.000_001,
                "Fade edits or their undo changed a clip's placement or bounds")
    let mixURL = directory.appendingPathComponent("fade-curves-mix.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: mixURL)
    let mix = try checkWAV(mixURL, duration: 5)
    // A midpoint at bend −1 first warps to 0.25, then smoothstep yields 0.15625.
    let samples: [(Double, Float)] = [(0.4, 0.03125), (2.5, 0.5375), (4.7, 0.09375)]
    for (time, expected) in samples {
        try require(mix.channels.allSatisfy { abs($0[Int(time * sampleRate)] - expected) < 0.002 },
                    "Rendered fade curve differed from the expected amplitude at \(time)s")
    }
    let previewURL = directory.appendingPathComponent("fade-curves-clip.wav")
    if let source = model.sourceAudio(clips[0].id) {
        let clip = RenderClip(start: 0, end: 3, fadeIn: timeline[0].fadeIn, fadeOut: 0, crossfade: 0,
                              fadeInBend: timeline[0].fadeInBend ?? 0)
        _ = try AudioIO.render(source, clips: [clip], to: previewURL)
        let audition = try checkWAV(previewURL, duration: 3)
        try require(abs(audition.channels[0][Int(0.4 * sampleRate)] - samples[0].1) < 0.002,
                    "Clip audition's single-source render ignored the fade curve")
    } else {
        throw CheckFailure(message: "Missing fixture source for fade audition")
    }
    model.save()
    let saved = try JSONDecoder().decode(MusicSession.self, from: Data(contentsOf: document)).tracks[0].clips
    try require(saved[0].fadeInBend == -1 && saved[1].fadeOutBend == -1 && saved[1].crossfadeBend == 1,
                "Edge and crossfade curves did not save together")
    print("Fade editing: fixed clip positions, preview and undo, legacy decode, saved curves and WAV samples verified")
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
private func checkPlaybackClock(in directory: URL) async throws {
    let sourceURL = directory.appendingPathComponent("transport-clock.wav")
    let sampleRate = 48_000.0
    let duration = 3.0
    let tone = (0..<Int(sampleRate * duration)).map { frame in
        Float(0.01 * sin(2 * .pi * 220 * Double(frame) / sampleRate))
    }
    let audio = SongAudio(sampleRate: sampleRate, channels: [tone, tone])
    _ = try AudioIO.render(audio, clips: [
        RenderClip(start: 0, end: duration, fadeIn: 0.01, fadeOut: 0.01, crossfade: 0)
    ], to: sourceURL)
    let source = SourceMedia(path: sourceURL.path, duration: duration, bpm: 120, firstBeat: 0,
                             beatGridCalibrated: true, segments: [], waveform: [])
    let clip = TimelineClip(source: source.id, title: "Transport Clock", start: 0, end: duration)
    let track = TrackLane(name: "Transport Clock", clips: [clip])
    let session = MusicSession(sources: [source], tracks: [track])
    let sessionURL = directory.appendingPathComponent("transport-clock.beatblocks")
    try JSONEncoder().encode(session).write(to: sessionURL)

    let model = SessionModel()
    defer { model.stop() }
    model.openSession(sessionURL)
    try await settled(model)
    model.playhead = 0.25
    try require(model.playhead == 0.25, "Direct playhead placement at rest was not preserved")
    model.play()
    try await settled(model, allowingError: true)
    guard model.playing else {
        try require(model.error != nil, "Playback-clock fixture neither started nor reported an audio-output error")
        print("Playback clock: audio output unavailable, transport cadence unverified")
        return
    }

    let start = model.playhead
    let advanceDeadline = ContinuousClock.now + .seconds(1)
    while model.playhead < start + 0.06, ContinuousClock.now < advanceDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(model.playing && model.playhead >= start + 0.06,
                "Timeline playback position did not advance without a display or meter tick")

    var sessionChanges = 0
    let changes = model.objectWillChange.sink { sessionChanges += 1 }
    for _ in 0..<5 {
        model.tick()
        try await Task.sleep(for: .milliseconds(20))
    }
    changes.cancel()
    try require(sessionChanges == 0,
                "Ordinary playback or meter ticks invalidated the entire Session model")
    try require(model.playbackMeters.tracks[track.id]?.contains(where: { $0 > -60 }) == true,
                "The isolated track meter did not receive the fixture's audio peak")

    model.seek(1.25)
    let beforePause = model.playhead
    try require(abs(beforePause - 1.25) < 0.10, "Seeking while playing did not move the active audio clock")
    model.play()
    let paused = model.playhead
    try require(!model.playing && abs(paused - beforePause) < 0.08,
                "Pausing did not keep the position of the active audio clock")
    try await Task.sleep(for: .milliseconds(50))
    model.tick()
    try require(model.playhead == paused, "The playback clock advanced while paused")

    var resumeStates: [Bool] = []
    let resumeUpdates = model.$playing.dropFirst().sink { resumeStates.append($0) }
    model.play()
    resumeUpdates.cancel()
    try require(model.playing && abs(model.playhead - paused) < 0.10,
                "Resuming did not use the paused playback position")
    try require(resumeStates == [true],
                "Resuming a prepared mix tore down the paused transport before playing")
    model.seek(duration - 0.12)
    let finishDeadline = ContinuousClock.now + .seconds(2)
    while model.playing, ContinuousClock.now < finishDeadline {
        try await Task.sleep(for: .milliseconds(20))
        model.tick()
    }
    try require(!model.playing && !model.previewingSource && model.playhead == 0,
                "Natural timeline completion did not stop and return the playhead to the start")
    print("Playback clock: advances without UI ticks, isolated meter updates, seek, pause, resume and natural end verified")

    try require(model.playOriginalSource(source.id, at: 0.25) && model.isSourceWorkspacePreview,
                "Single-song playback must expose its own source clock")
    let startSource = model.sourcePreviewElapsed ?? 0
    let sourceDeadline = ContinuousClock.now + .seconds(1)
    while (model.sourcePreviewElapsed ?? 0) < startSource + 0.06, ContinuousClock.now < sourceDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try require((model.sourcePreviewElapsed ?? 0) >= startSource + 0.06,
                "The source clock must advance independently of the editor redraw cadence")
    model.seekSourcePreview(1.25)
    try require(abs((model.sourcePreviewElapsed ?? 0) - 1.25) < 0.1,
                "Seeking in the source workspace must update the source audio clock")
    model.toggleSeratoPreview(sourceURL)
    try require(model.playing && model.previewingSource && !model.isSourceWorkspacePreview,
                "Serato audition must not drive the single-song cursor")
    print("Source playback clock: live position, source seek and independent Serato audition verified")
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
    var legacyArrangement = ArrangementProject()
    legacyArrangement.pads[0] = ArrangementSample(sourceID: media.id, start: 0, end: 0.5)
    let finalBarHit = ArrangementHit(pad: 0, step: 127)
    let scene = ArrangementScene(name: "場景 1", bars: 8, hits: [finalBarHit], autoNamed: true)
    legacyArrangement.scenes = [scene]
    legacyArrangement.song = [ArrangementSongEntry(sceneID: scene.id, repeats: 2)]
    priorDocument["arrangement"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyArrangement))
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
    try require(saved.arrangement == legacyArrangement,
                "Saving without the arrangement workspace lost legacy pads, an eight-bar scene, or its song order")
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
    let exact = SongAnalyzer.phraseAlignedSections(
        [SectionSuggestion(title: "尾段", start: 0, end: 18)], duration: 18, bpm: 120, firstBeat: 0)
    let slightlyLonger = SongAnalyzer.phraseAlignedSections(
        [SectionSuggestion(title: "尾段", start: 0, end: 18.015)], duration: 18.015, bpm: 120, firstBeat: 0)
    try require(exact.map(\.end) == [16, 18] && slightlyLonger.map(\.end) == [16, 18.015]
                && slightlyLonger.last?.start == 16 && (exact + slightlyLonger).allSatisfy { $0.title == "段落" },
                "Auto slicing lost a complete four-beat ending or attached the fractional section to a complete phrase")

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

    model.editClip(original.id) { clip in
        clip.end = gridStart + 32 * beat + 0.015
        clip.rate = 1.25
        clip.preservePitch = false
        clip.gainDB = -3
        clip.fadeIn = 0.12
        clip.fadeOut = 0.009
        clip.fadeOutBend = 0.3
    }
    guard let configured = model.selectedClip else { throw CheckFailure(message: "Missing remainder split fixture") }
    let splitBoundary = gridStart + 32 * beat
    model.keepEightCounts([5])
    try require(model.selectedClip == configured, "The fractional section was accepted as a whole eight-count")
    model.splitEightCountRemainder()
    let split = model.session.tracks.first { $0.id == track }?.clips.filter { $0.id != neighbor.id } ?? []
    try require(split.count == 2 && split[0].id == configured.id && split[0].position == configured.position
                && abs(split[0].end - splitBoundary) < 0.000_001 && split[1].start == split[0].end
                && split[1].end == configured.end && split[1].position == split[0].finish
                && split[1].title == "段落" && split[0].splitGroup == split[1].splitGroup
                && split.allSatisfy { $0.rate == configured.rate && $0.preservePitch == configured.preservePitch
                    && $0.gainDB == configured.gainDB }
                && split[0].fadeIn == configured.fadeIn && split[1].fadeOut == configured.fadeOut
                && split[1].fadeOutBend == configured.fadeOutBend,
                "Splitting the short section changed audio coverage, placement, or existing clip settings")
    model.undo()
    try require(model.selectedClip == configured, "Undo did not restore the combined clip after the split")
    model.undo()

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
    model.addTrack()
    guard let joinedTrack = model.selectedTrack?.id else {
        throw CheckFailure(message: "Eight-count fixture needs a track for contiguous clips")
    }
    model.add(segment.id, to: joinedTrack, at: timelineStart)
    guard let firstID = model.selectedClip?.id else { throw CheckFailure(message: "Missing three-count clip") }
    let join = gridStart + 24 * beat
    model.editClip(firstID) { clip in
        clip.start = sourceStart
        clip.end = join
        clip.gainDB = -3
    }
    guard let firstClip = model.selectedClip else { throw CheckFailure(message: "Missing configured three-count clip") }
    model.add(segment.id, to: joinedTrack, at: firstClip.finish)
    guard let shortID = model.selectedClip?.id else { throw CheckFailure(message: "Missing adjacent short clip") }
    model.editClip(shortID) { clip in
        clip.start = join
        clip.end = join + 4 * beat
        clip.gainDB = -6
    }
    guard let shortClip = model.selectedClip else { throw CheckFailure(message: "Missing configured short clip") }
    try require(model.selectedEightCountSlices.isEmpty,
                "A single partial clip changed its previous eight-count options")
    model.add(segment.id, to: joinedTrack, at: neighborPosition)
    guard let unrelated = model.selectedClip else { throw CheckFailure(message: "Missing unrelated clip") }

    model.selectClips([shortID, firstID], primary: shortID)
    let counts = model.selectedEightCountSlices
    try require(counts.map(\.index) == [1, 2, 3, 4] && counts.last?.isPartial == true
                && counts.last?.start == shortClip.start && counts.last?.end == shortClip.end,
                "Three counts and a separately cut short clip did not display as four in timeline order")
    let beforeKeep = model.selectedTrack?.clips
    model.keepEightCounts([1, 2, 3, 4])
    try require(model.selectedTrack?.clips == beforeKeep, "Keeping every count modified the selected clips")
    model.keepEightCounts([3, 4])
    guard let retained = model.selectedTrack?.clips, retained.count == 3 else {
        throw CheckFailure(message: "Keeping counts across a clip boundary lost an unrelated clip")
    }
    try require(retained[0].id == firstID && retained[0].start == counts[2].start && retained[0].end == join
                && retained[0].position == firstClip.position && retained[0].gainDB == -3
                && retained[1].id == shortID && retained[1].start == shortClip.start
                && retained[1].end == shortClip.end && retained[1].position == retained[0].finish
                && retained[1].gainDB == -6 && retained[2] == unrelated,
                "Keeping counts three and four changed their audio boundaries, clip settings, or unrelated placement")
    model.undo()
    try require(model.selectedTrack?.clips == beforeKeep && model.selectedClipIDs == [firstID, shortID],
                "One undo did not restore the complete joined eight-count selection")
    model.keepEightCounts([4])
    try require(model.selectedClip?.id == shortID && model.selectedClip?.position == firstClip.position
                && model.selectedTrack?.clips.map(\.id) == [shortID, unrelated.id],
                "Keeping count four alone did not keep the independently cut clip")
    model.undo()

    model.selectClips([firstID, unrelated.id], primary: firstID)
    try require(model.selectedEightCountSlices.isEmpty, "Eight-count selection skipped an unselected intervening clip")
    model.selectClips([original.id, shortID], primary: shortID)
    try require(model.selectedEightCountSlices.isEmpty, "Eight-count selection combined clips from separate tracks")
    print("Eight counts: separate fractional ending, adjacent 3+1 numbering, selected runs and undo verified")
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
    try require(model.lastImportedAudioSourceID == sources.last?.id,
                "Importing into the library did not report the last new audio source")

    model.importSources([secondURL, aliasURL])
    try await settled(model)
    try require(model.session.sources.map(\.id) == sources.map(\.id)
                    && model.lastImportedAudioSourceID == sources.last?.id,
                "Reimport duplicated, replaced or reported existing songs as new")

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
    try require(drop.lastImportedAudioSourceID == drop.session.sources.last?.id,
                "Dropping new audio into the timeline did not report its source ID")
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
    model.undo()
    model.undo()
    try require(model.session.sources.isEmpty && model.canRedo && model.sourceAudio(media.id) != nil,
                "An import still in redo history lost its cached audio")
    var dirtyPublications = 0
    let observation = model.$dirty.dropFirst().sink { _ in dirtyPublications += 1 }
    defer { observation.cancel() }
    let scene = model.addArrangementScene()
    try require(scene != nil && model.dirty && !model.canRedo && model.sourceAudio(media.id) == nil
                && dirtyPublications == 0,
                "A new arrangement edit should drop abandoned import audio without repeating the dirty status")
    print("Import redo: cached audio retained with source unavailable, render equality and cache release after a new edit verified")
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
func checkAutomaticCrossfadeAnchors(in directory: URL) async throws {
    let rate = 48_000.0
    let audio = SongAudio(sampleRate: rate, channels: [[Float](repeating: 0.1, count: Int(8 * rate))])
    let sourceURL = directory.appendingPathComponent("auto-crossfade-source.wav")
    let whole = RenderClip(start: 0, end: 8, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(audio, clips: [whole], to: sourceURL)
    let section = SourceSegment(title: "Append", start: 4, end: 5)
    let source = SourceMedia(path: sourceURL.path, duration: 8, bpm: nil, firstBeat: 0,
                             segments: [section], waveform: [])
    func clip(_ title: String, at time: Double, duration: Double = 1) -> TimelineClip {
        TimelineClip(source: source.id, title: title, start: 0, end: duration, position: time)
    }
    let fixedLeft = clip("Fixed outgoing", at: 8, duration: 4)
    let fixedRight = clip("Fixed incoming", at: 11, duration: 4)
    let overlapLeft = clip("Overlap outgoing", at: 19, duration: 4)
    let overlapRight = clip("Overlap incoming", at: 22.5, duration: 4)
    let crossLeft = clip("Cross-track outgoing", at: 35, duration: 4)
    let crossRight = clip("Cross-track incoming", at: 38, duration: 4)
    let primary = TrackLane(name: "Same-track fades", clips: [
        clip("First", at: 3), clip("Pack", at: 6), fixedLeft, fixedRight, overlapLeft, overlapRight, clip("Tail", at: 29)
    ])
    let outgoingLane = TrackLane(name: "Cross-track A", clips: [clip("Lead A", at: 4), crossLeft])
    let incomingLane = TrackLane(name: "Cross-track B", clips: [clip("Lead B", at: 5), crossRight])
    let plainLane = TrackLane(name: "No fade", clips: [clip("Plain A", at: 6.25), clip("Plain B", at: 10)])
    let url = directory.appendingPathComponent("automatic-crossfade.beatblocks")
    let session = MusicSession(sources: [source], tracks: [primary, outgoingLane, incomingLane, plainLane])
    try JSONEncoder().encode(session).write(to: url)
    let model = SessionModel()
    model.openSession(url)
    try await settled(model)
    model.resizeCrossfade(on: primary.id, incoming: fixedRight.id, seconds: 0.68, bend: 0.3)
    model.selectClips([crossLeft.id, crossRight.id], primary: crossRight.id)
    model.crossfadeSelection(seconds: 0.6)

    func position(of clip: TimelineClip) -> Double? {
        model.session.tracks.lazy.flatMap(\.clips).first { $0.id == clip.id }?.position
    }
    func positionAndFadeStatus() throws {
        try require([fixedLeft, fixedRight, overlapLeft, overlapRight, crossLeft, crossRight].allSatisfy {
            position(of: $0) == $0.position
        }, "Auto continuation moved a same-track or cross-track crossfade participant")
        let primaryWindows = model.crossfadeWindows(in: model.session.tracks[0])
        let fixed = primaryWindows.first { $0.incomingClipID == fixedRight.id }
        let actual = primaryWindows.first { $0.incomingClipID == overlapRight.id }
        let linked = model.crossfadeWindows(in: model.session.tracks[2]).first { $0.incomingClipID == crossRight.id }
        try require(fixed?.isFixed == true && abs((fixed?.start ?? 0) - 11.16) < 0.000_001
                    && abs((fixed?.end ?? 0) - 11.84) < 0.000_001 && fixed?.bend == 0.3,
                    "Free-to-automatic changed the authored 680 ms fade window or its bend")
        try require(actual?.isFixed == false && actual?.start == 22.5 && actual?.end == 23,
                    "Auto continuation changed the existing visible overlap")
        try require(linked?.isFixed == true && abs((linked?.start ?? 0) - 38.2) < 0.000_001
                    && abs((linked?.end ?? 0) - 38.8) < 0.000_001, "Cross-track crossfade shifted or changed shape")
    }
    model.editTrack(primary.id) { $0.automatic = true }
    try positionAndFadeStatus()
    let packed = model.session.tracks[0].clips
    try require(packed.map(\.position) == [3, 4, 8, 11, 19, 22.5, 26.5]
                && model.session.tracks[3].clips == plainLane.clips,
                "Auto continuation lost the nonzero start, did not pack free clips, or moved another lane")
    model.undo()
    try require(!model.session.tracks[0].automatic && model.session.tracks[0].clips.map(\.position) == primary.clips.map(\.position),
                "Undo did not restore free placement after enabling auto continuation")
    model.redo()
    model.editTrack(outgoingLane.id) { $0.automatic = true }
    model.editTrack(incomingLane.id) { $0.automatic = true }
    model.add(section.id, to: primary.id)
    try positionAndFadeStatus()
    try require(model.session.tracks[0].clips.last?.position == 27.5,
                "Appending a section did not continue after the unconstrained clip")
    model.editTrack(plainLane.id) { $0.automatic = true }
    try require(model.session.tracks[3].clips.map(\.position) == [6.25, 7.25],
                "A plain lane did not retain its original packing behavior")
    print("Auto continuation: preserved 680 ms fixed, actual overlap and cross-track fades, packed free clips, and undo verified")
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
private func checkWholeSongStemEditing(in directory: URL) async throws {
    let rate = 48_000.0
    let full = RenderClip(start: 0, end: 1, fadeIn: 0, fadeOut: 0, crossfade: 0)
    func audio(_ left: Float, _ right: Float) -> SongAudio {
        SongAudio(sampleRate: rate, channels: [[Float](repeating: left, count: Int(rate)),
                                             [Float](repeating: right, count: Int(rate))])
    }
    let original = directory.appendingPathComponent("whole-stem-original.wav")
    try AudioIO.writeFloatingMix(audio(0.30, 0.40), to: original)
    let originalBytes = try Data(contentsOf: original)
    let stemLevels: [StemPart: (Float, Float)] = [.vocals: (0.06, 0), .melody: (0.04, 0),
                                                 .bass: (0, 0.11), .drums: (0, 0.29)]
    var paths: [String: String] = [:]
    for (part, level) in stemLevels {
        let url = directory.appendingPathComponent("whole-song-\(part.rawValue).wav")
        try AudioIO.writeFloatingMix(audio(level.0, level.1), to: url)
        paths[part.rawValue] = url.path
    }
    let source = SourceMedia(path: original.path, duration: 1, firstBeat: 0, stemPaths: paths, segments: [], waveform: [])
    var unused = source
    unused.id = UUID()
    unused.wholeSongStemParts = [.melody]
    let inherited = TimelineClip(source: source.id, title: "Inherits sound", start: 0, end: 1)
    let override = TimelineClip(source: source.id, title: "Clip-specific sound", start: 0, end: 1,
                                position: 1, stemSelection: [StemPart.bass.rawValue])
    let document = directory.appendingPathComponent("whole-song-stem.beatblocks")
    let project = MusicSession(sources: [source, unused], tracks: [TrackLane(name: "Stem", clips: [inherited, override])])
    try JSONEncoder().encode(project).write(to: document)

    let model = SessionModel()
    defer { model.stop() }
    model.openSession(document)
    try await settled(model)
    try require(model.selectedSource?.wholeSongStemParts == nil, "Legacy source did not use its original audio")
    model.setSourceStemParts([.vocals, .melody, .bass], for: source.id)
    try await settled(model)
    let mask: Set<StemPart> = [.vocals, .melody, .bass]
    try require(model.selectedSource?.wholeSongStemParts == mask && model.historyLabels.count == 1
                && model.session.tracks[0].clips == [inherited, override],
                "Whole-song Stem application did not commit in one edit or changed per-clip geometry/overrides")

    func export(_ label: String, model: SessionModel) async throws -> SongAudio {
        let options = SessionExportOptions(filename: label, directory: directory.path, format: .wav)
        try require(model.performExport(options), "Whole-song Stem export did not start")
        try await settled(model)
        guard let url = options.outputURL else { throw CheckFailure(message: "Expected Stem WAV output") }
        return try checkWAV(url, duration: 2)
    }

    let dry = try await export("whole-stem-dry", model: model)
    let first = Int(rate * 0.4)
    let second = Int(rate * 1.4)
    try require(abs(dry.channels[0][first] - 0.1) < 0.0001 && abs(dry.channels[1][first] - 0.11) < 0.0001
                && dry.channels[0][second] == 0 && abs(dry.channels[1][second] - 0.11) < 0.0001,
                "WAV export lost inherited parts or replaced an explicit clip override")

    model.setSourceStemParts([], for: source.id)
    let silent = try await export("whole-stem-muted", model: model)
    try require(model.selectedSource?.wholeSongStemParts == [] && silent.channels[0][first] == 0
                && silent.channels[1][first] == 0 && abs(silent.channels[1][second] - 0.11) < 0.0001,
                "An empty source choice did not keep its duration or wrongly muted the clip override")
    model.undo()
    try require(model.selectedSource?.wholeSongStemParts == mask, "Undo did not restore the previous source mask")
    model.redo()
    try require(model.selectedSource?.wholeSongStemParts == [], "Redo did not restore the explicit silent source")
    model.undo()

    let routed = ClipContinuousSettings(preset: .overdrive, enabled: true, strength: 1, wet: 1, route: [.vocals, .melody])
    model.setClipContinuousFX(routed, on: inherited.id)
    try await settled(model)
    let inputs = try model.mixInputs()
    try require(inputs.filter { $0.continuousEffect != nil }.map { 1 + $0.additionalAudio.count } == [2],
                "Continuous effects did not combine both selected stems in one wet input")
    let expectedURL = directory.appendingPathComponent("whole-stem-route-reference.wav")
    let expectedEffect = ClipContinuousEffect(settings: routed, beatLength: 0.5)
    _ = try AudioIO.mix([MixClip(audio: audio(0.1, 0), clip: full, position: 0, gain: 1, continuousEffect: expectedEffect),
                         MixClip(audio: audio(0, 0.11), clip: full, position: 0, gain: 1)], to: expectedURL)
    let expected = try AudioIO.load(expectedURL)
    let wet = try await export("whole-stem-wet", model: model)
    try require(abs(wet.channels[0][first] - expected.channels[0][first]) < 0.0001
                && wet.channels[1][first] == dry.channels[1][first],
                "The continuous effect changed non-routed audio or failed to process grouped selected stems")

    var analysisSettings = SourceAuditionSettings(continuousFX: routed)
    analysisSettings.mastering.tone = MasteringTone(enabled: true, lowDB: 3)
    analysisSettings.mastering.limiterEnabled = true
    analysisSettings.mastering.ceilingDB = -24
    let projectMastering = model.session.mastering
    let editRevision = model.documentRevision
    model.analyzeSourceMastering(source.id, at: 0, settings: analysisSettings)
    try await settled(model)
    guard let suggestion = model.sourceMasteringSuggestion else {
        throw CheckFailure(message: "The selected song did not produce a mastering suggestion")
    }
    let preMasterPeak = expected.channels.compactMap { channel in channel.lazy.map(abs).max() }.max() ?? 0
    try require(abs(suggestion.peakDB - 20 * log10(Double(preMasterPeak))) < 0.05
                && suggestion.settings.tone == analysisSettings.mastering.tone
                && model.masteringSuggestion == nil && model.session.mastering == projectMastering
                && model.documentRevision == editRevision,
                "Song analysis did not measure its Stem/FX signal before mastering, or it changed the project")
    try require(model.takeSourceMasteringSuggestion(for: unused.id) == nil
                && model.takeSourceMasteringSuggestion(for: source.id) == suggestion.settings
                && model.sourceMasteringSuggestion == nil, "Song analysis suggestion escaped its selected-song scope")
    model.analyzeSourceMastering(source.id, at: 0, settings: analysisSettings)
    model.sourceID = unused.id
    try await Task.sleep(for: .milliseconds(25))
    try require(model.busy == nil && model.sourceMasteringSuggestion == nil && model.masteringSuggestion == nil,
                "A cancelled song analysis published after its source changed")
    model.sourceID = source.id

    model.playOriginalSource(source.id, at: 0.2)
    try await settled(model, allowingError: true)
    if model.playing {
        model.togglePlayback()
        model.seekSourcePreview(0.8)
        let position = model.sourcePreviewElapsed ?? -1
        try require(model.sourceStemPreview == nil && abs(position - 0.8) < 0.01,
                    "Original-mode whole-song Stem did not seek to its full source time (actual \(position))")
        model.stop()
        var audition = SourceAuditionSettings(continuousFX: routed)
        audition.mastering.dynamicsEnabled = true
        audition.mastering.ratio = 1
        audition.mastering.makeupDB = -6
        model.playAdjustedSource(source.id, at: 0.2, settings: audition, captureMasteringMonitor: true)
        try await settled(model)
        guard let frame = model.sourceMasteringMonitor?.frame(at: 0.5) else {
            throw CheckFailure(message: "Whole-song Stem not available in single-song mastering")
        }
        let expectedLeftDB = 20 * log10(Double(expected.channels[0][first]))
        let expectedRightDB = 20 * log10(0.11)
        try require(abs(frame.input.peakDB[0] - expectedLeftDB) < 0.05
                    && abs(frame.input.peakDB[1] - expectedRightDB) < 0.05
                    && abs(frame.output.peakDB[1] - (expectedRightDB - 6)) < 0.05,
                    "Single-song mastering did not receive the same grouped wet and dry stem audio")
        model.stop()
    } else {
        try require(model.error == "無法開始播放，請確認 Mac 的音訊輸出。",
                    "Original-mode whole-song Stem audition had an unexpected render error")
        model.error = nil
        print("Whole-song Stem: native audio output unavailable, live master monitor unverified")
    }

    model.save()
    let reopened = SessionModel()
    defer { reopened.stop() }
    reopened.openSession(document)
    try await settled(reopened)
    try require(reopened.selectedSource?.wholeSongStemParts == mask
                && reopened.media(unused.id)?.wholeSongStemParts == [.melody],
                "Source masks did not round-trip in the project")
    let replay = try await export("whole-stem-reopened", model: reopened)
    let unchangedOriginal = try Data(contentsOf: original)
    try require(replay.channels == wet.channels && unchangedOriginal == originalBytes,
                "Reopen lost route audio or the original audio file was modified")
    reopened.restoreOriginalStems(on: inherited.id)
    try await settled(reopened)
    let clipRestored = try await export("whole-stem-clip-original", model: reopened)
    try require(clipRestored.channels[1][first] > 0.39 && reopened.selectedSource?.wholeSongStemParts == mask,
                "Restoring clip audio did not override the source edit or modified the source choice")
    reopened.restoreSourceStems(for: source.id)
    try require(reopened.selectedSource?.wholeSongStemParts == nil && reopened.activeStems(for: override) == [.bass],
                "Restoring source audio lost a clip's own override")
    print("Whole-song Stem: source editing, stacked FX routing, mastering, export, undo, mute, reopen and original preservation verified")
}

@MainActor
private func checkSourceStemAudition(in directory: URL) async throws {
    let sampleRate = 48_000.0
    let sourceDuration = 3.5
    let range = 0.75...2.75
    let frameCount = Int(sourceDuration * sampleRate)
    let frequencies: [StemPart: Double] = [.vocals: 220, .melody: 330, .bass: 88, .drums: 1_600]
    let full = RenderClip(start: 0, end: sourceDuration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    var paths: [String: String] = [:]
    var original = [Float](repeating: 0, count: frameCount)
    for part in StemPart.allCases {
        let tone = (0..<frameCount).map { index -> Float in
            let time = Double(index) / sampleRate
            guard range.contains(time) else { return 0 }
            return Float(0.125 * sin(2 * .pi * (frequencies[part] ?? 0) * time))
        }
        for index in original.indices { original[index] += tone[index] }
        let path = directory.appendingPathComponent("source-audition-\(part.rawValue).wav")
        _ = try AudioIO.render(SongAudio(sampleRate: sampleRate, channels: [tone, tone]), clips: [full], to: path)
        paths[part.rawValue] = path.path
    }
    let originalPath = directory.appendingPathComponent("source-audition-mix.wav")
    _ = try AudioIO.render(SongAudio(sampleRate: sampleRate, channels: [original, original]),
                           clips: [full], to: originalPath)
    var source = SourceMedia(path: originalPath.path, duration: sourceDuration, bpm: 120, firstBeat: 0,
                             beatGridCalibrated: true, segments: [], waveform: [])
    source.stemPaths = paths
    let clip = TimelineClip(source: source.id, title: "Unaffected timeline clip", start: 0, end: sourceDuration)
    let track = TrackLane(name: "Source-only audition", clips: [clip])
    let sessionURL = directory.appendingPathComponent("source-audition.beatblocks")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(MusicSession(sources: [source], tracks: [track])).write(to: sessionURL)

    let model = SessionModel()
    defer { model.stop() }
    model.openSession(sessionURL)
    try await settled(model)
    model.select(clip.id, track: track.id)
    let projectBefore = try encoder.encode(model.session)
    let historyBefore = model.historyLabels

    func scratchWAVs() throws -> Set<URL> {
        let temporary = FileManager.default.temporaryDirectory
        let contents = try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
        return Set(contents.filter { $0.lastPathComponent.hasPrefix("beatblocks-") && $0.pathExtension == "wav" })
    }

    func loadNewAudition(since before: Set<URL>, duration: Double) throws -> SongAudio {
        let fresh = try scratchWAVs().subtracting(before)
        guard fresh.count == 1, let path = fresh.first else {
            throw CheckFailure(message: "The source audition did not create exactly one completed scratch WAV")
        }
        return try checkWAV(path, duration: duration)
    }

    func earlyPeak(_ audio: SongAudio) -> Float {
        let frames = Int(0.08 * audio.sampleRate)..<Int(0.22 * audio.sampleRate)
        return audio.channels[0][frames].map(abs).max() ?? 0
    }

    var settings = SourceAuditionSettings()
    settings.rate = 1.25
    settings.preservePitch = false
    let outputDuration = (range.upperBound - range.lowerBound) / settings.rate
    let beforeDry = try scratchWAVs()
    model.toggleSourceStemPreview(.drums, sourceID: source.id, range: range, settings: settings)
    try await settled(model, allowingError: true)
    guard model.playing else {
        try require(model.error == "無法開始播放，請確認 Mac 的音訊輸出。",
                    "Source stem audition failed to load or render the stored stem: \(model.error ?? "no error")")
        print("Source stem audition: audio output unavailable, live playback unverified")
        return
    }
    let dry = try loadNewAudition(since: beforeDry, duration: outputDuration)
    try require(dry.channels.count == 2 && abs(toneFrequency(dry) - 2_000) < 10 && earlyPeak(dry) > 0.10,
                "Source audition did not crop the chosen bounds and play just the rate-adjusted drums")
    try require(model.sourceStemPreview?.sourceID == source.id && model.sourceStemPreview?.part == .drums
                    && model.sourceStemPreview?.range == range,
                "The active source preview did not retain its source, stem and selected range")
    let start = model.sourcePreviewElapsed ?? -1
    try require(range.contains(start) && start < range.lowerBound + 0.4,
                "The preview clock did not start in original source coordinates")
    let advanceDeadline = ContinuousClock.now + .seconds(1)
    while (model.sourcePreviewElapsed ?? -1) < start + 0.04, ContinuousClock.now < advanceDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try require((model.sourcePreviewElapsed ?? -1) >= start + 0.04,
                "The selected stem preview clock did not advance")
    model.togglePlayback()
    let paused = model.sourcePreviewElapsed ?? -1
    try await Task.sleep(for: .milliseconds(60))
    try require(!model.playing && range.contains(paused)
                    && abs((model.sourcePreviewElapsed ?? -1) - paused) < 0.01,
                "Pausing the selected stem did not retain its source-time position")
    model.togglePlayback()
    let resumed = model.sourcePreviewElapsed ?? -1
    try require(model.playing && range.contains(resumed) && abs(resumed - paused) < 0.12,
                "Resuming the selected stem restarted outside its paused range")
    model.seekSourcePreview(1.80)
    try require(abs((model.sourcePreviewElapsed ?? -1) - 1.80) < 0.12,
                "Seeking the rate-adjusted stem did not use original source seconds")
    model.seekSourcePreview(range.lowerBound - 0.20)
    let clamped = model.sourcePreviewElapsed ?? -1
    try require(range.contains(clamped) && clamped < range.lowerBound + 0.12,
                "A seek before the selection did not clamp to its first source frame")
    model.seekSourcePreview(range.upperBound - 0.10)
    let finishDeadline = ContinuousClock.now + .seconds(2)
    while model.playing, ContinuousClock.now < finishDeadline {
        try await Task.sleep(for: .milliseconds(20))
        model.tick()
    }
    try require(!model.playing && !model.previewingSource,
                "The selected stem preview did not stop at the range boundary")

    settings.continuousFX = ClipContinuousSettings(preset: .lowPass, enabled: true, strength: 1, wet: 1)
    let beforeWet = try scratchWAVs()
    model.toggleSourceStemPreview(.drums, sourceID: source.id, range: range, settings: settings)
    try await settled(model)
    let wet = try loadNewAudition(since: beforeWet, duration: outputDuration)
    try require(earlyPeak(wet) < 0.35 * earlyPeak(dry) && abs(toneFrequency(wet) - 2_000) < 10,
                "Source-only continuous low-pass did not process the selected stem")
    let projectAfter = try encoder.encode(model.session)
    try require(projectAfter == projectBefore && model.selectedClip?.id == clip.id
                    && model.historyLabels == historyBefore && !model.dirty,
                "Source stem audition or continuous FX changed the saved multitrack project")
    print("Source stem audition: cropped stem DSP, source-time clock, pause, resume, range end and project isolation verified")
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

@MainActor
func checkMasteringSession(in directory: URL) async throws {
    let sampleRate = 48_000.0
    let frameCount = Int(sampleRate / 2)
    let audio = SongAudio(sampleRate: sampleRate, channels: [
        [Float](repeating: 0.9, count: frameCount), [Float](repeating: 0.3, count: frameCount)
    ])
    let sourceURL = directory.appendingPathComponent("mastering-source.wav")
    try AudioIO.writeFloatingMix(audio, to: sourceURL)
    let source = SourceMedia(path: sourceURL.path, duration: audio.duration, bpm: nil, firstBeat: 0, segments: [], waveform: [])
    let lanes = (0..<2).map { index in
        TrackLane(name: "Mastering input \(index)", clips: [
            TimelineClip(source: source.id, title: "Dry", start: 0, end: source.duration)
        ])
    }
    let document = directory.appendingPathComponent("mastering.beatblocks")
    try JSONEncoder().encode(MusicSession(sources: [source], tracks: lanes)).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)
    try require(model.session.mastering == nil, "Legacy sessions must open without mastering enabled")

    var trim = MasteringSettings()
    trim.dynamicsEnabled = true
    trim.ratio = 1
    trim.makeupDB = -12
    model.setMastering(trim)
    model.undo()
    try require(model.session.mastering == nil, "Undo did not remove newly enabled mastering")
    model.redo()
    try require(model.session.mastering == trim, "Redo did not restore mastering values")
    model.save()

    func export(_ name: String, bits: ExportBitDepth = .float32) async throws -> SongAudio {
        let options = SessionExportOptions(filename: name, directory: directory.path, format: .wav, bitDepth: bits)
        try require(model.performExport(options), "Could not start the mastering export")
        try await settled(model)
        return try checkWAV(directory.appendingPathComponent(name + ".wav"), duration: audio.duration)
    }

    model.setMasteringAuditionBypassed(true)
    try require(model.masteringAuditionBypassed && !model.dirty,
                "Preview A/B changed the saved project")
    let trimmed = try await export("mastering-headroom")
    let gain = pow(10.0, -12 / 20.0)
    try require(abs(Double(trimmed.channels[0][1000]) - 1.8 * gain) < 0.001 &&
                abs(Double(trimmed.channels[1][1000]) - 0.6 * gain) < 0.001,
                "Mastering input was clipped before processing, or audition bypass leaked into export")

    guard var effect = MasterAudioUnit.availableEffects().first(where: {
        $0.manufacturer == kAudioUnitManufacturer_Apple && $0.subtype == kAudioUnitSubType_NBandEQ
    }) else { throw CheckFailure(message: "Could not find Apple EQ for the mastering order check") }
    effect.parameterValues[AUParameterAddress(kAUNBandEQParam_GlobalGain)] = -6
    model.setMasterEffect(effect)
    var master = MasteringSettings()
    master.imagerEnabled = true
    master.stereoWidth = 0
    master.limiterEnabled = true
    master.ceilingDB = -6
    model.setMastering(master)
    let limited = try await export("mastering-after-au", bits: .pcm24)
    let ceiling = pow(10.0, -6 / 20.0)
    try require(limited.channels.count == 2 && limited.channels.allSatisfy {
        abs(Double($0[1000]) - ceiling) < 0.002
    }, "Main Out AU did not run before the stereo imager and limiter")
    model.save()
    let reopened = SessionModel()
    reopened.openSession(document)
    try await settled(reopened)
    try require(reopened.session.mastering == master && reopened.session.masterEffect == effect &&
                !reopened.masteringAuditionBypassed, "Project reload lost mastering, its AU, or the preview-only A/B default")

    let historyCount = model.historyLabels.count
    model.analyzeMastering()
    try await settled(model)
    let analyzedPeakDB = 20 * log10(1.8) - 6
    try require(abs((model.masteringSuggestion?.peakDB ?? -90) - analyzedPeakDB) < 0.03
                && model.session.mastering == master && model.historyLabels.count == historyCount && !model.dirty,
                "Analysis must measure the sum after the AU and before mastering, without editing the session")
    model.discardMasteringSuggestion()
    try require(model.masteringSuggestion == nil && model.historyLabels.count == historyCount,
                "Discarding a mastering suggestion changed the project")
    model.analyzeMastering()
    try await settled(model)
    let suggested = model.masteringSuggestion?.settings
    model.applyMasteringSuggestion()
    try require(suggested != nil && model.session.mastering == suggested && model.masteringSuggestion == nil
                && model.historyLabels.count == historyCount + 1, "Applying a suggestion should be one undoable edit")
    model.undo()
    try require(model.session.mastering == master, "Undo did not restore the settings before automatic mastering")
    model.setClipMuted(true, on: Set(lanes.flatMap(\.clips).map(\.id)))
    model.analyzeMastering()
    try await settled(model)
    try require(model.masteringSuggestion == nil, "Analyzing a silent Main Out should not create a suggestion")
    print("Mastering: legacy project, undo and redo, A/B isolation, float headroom, AU order, and saved export verified")
    print("Mastering analysis: after-AU signal, preview/apply/discard, undo, and silence verified")
}

@MainActor
func checkMainOutVolume(in directory: URL) async throws {
    let sampleRate = 48_000.0
    let tone = (0..<24_000).map { Float(sin(Double($0) * 2 * Double.pi / 96)) }
    let audio = SongAudio(sampleRate: sampleRate, channels: [tone.map { $0 * 0.55 }, tone.map { $0 * 0.2 }])
    let sourceURL = directory.appendingPathComponent("main-volume-source.wav")
    try AudioIO.writeFloatingMix(audio, to: sourceURL)
    let source = SourceMedia(path: sourceURL.path, duration: audio.duration, bpm: nil, firstBeat: 0, segments: [], waveform: [])
    let tracks = (0..<2).map { index in
        TrackLane(name: "Main Out \(index)", clips: [
            TimelineClip(source: source.id, title: "Fader test", start: 0, end: source.duration)
        ])
    }
    let document = directory.appendingPathComponent("main-volume.beatblocks")
    try JSONEncoder().encode(MusicSession(sources: [source], tracks: tracks)).write(to: document)
    let model = SessionModel()
    defer { model.stop() }
    model.openSession(document)
    try await settled(model)
    try require(model.session.masterVolume == 1, "An older Session must open with Main Out at unity")

    func export(_ name: String, allowSilence: Bool = false) async throws -> SongAudio {
        let options = SessionExportOptions(filename: name, directory: directory.path, format: .wav, bitDepth: .float32)
        try require(model.performExport(options), "Could not start Main Out fader export")
        try await settled(model)
        return try checkWAV(directory.appendingPathComponent(name + ".wav"), duration: audio.duration,
                            allowSilence: allowSilence)
    }

    model.setMasterVolume(0.5)
    model.undo()
    try require(model.session.masterVolume == 1, "Undo did not restore Main Out volume")
    model.redo()
    try require(model.session.masterVolume == 0.5, "Redo did not restore Main Out volume")
    model.setMasterVolume(.nan)
    try require(model.session.masterVolume == 0.5, "Main Out accepted an invalid fader value")
    let half = try await export("main-volume-half")
    try require(abs(half.channels[0][120] - 0.55) < 0.001 && abs(half.channels[1][120] - 0.2) < 0.001,
                "50% Main Out did not uniformly attenuate the full stereo mix while preserving headroom")

    model.analyzeMastering()
    try await settled(model)
    let halfDB = 20 * log10(0.55)
    try require(abs((model.masteringSuggestion?.peakDB ?? -90) - halfDB) < 0.02,
                "Analysis did not measure the adjusted Main Out before mastering")

    model.play()
    try await settled(model, allowingError: true)
    if model.timelinePlaying {
        try await Task.sleep(for: .milliseconds(60))
        model.tick()
        try require(abs(Double(model.playbackMeters.output[0]) - halfDB) < 0.5,
                    "Playback meter did not see the same Main Out fader gain as export")
    } else {
        try require(model.error != nil, "Could not audition the Main Out fader test")
        model.error = nil
    }
    model.stop()

    model.setMasterVolume(2)
    try require(model.session.masterVolume == 1.5, "Main Out did not clamp to 150%")
    var limiter = MasteringSettings()
    limiter.limiterEnabled = true
    limiter.ceilingDB = -6
    model.setMastering(limiter)
    let limited = try await export("main-volume-limited")
    let ceiling = pow(10.0, -6 / 20.0)
    try require(abs(Double(limited.channels[0][120]) - ceiling) < 0.001
                && limited.channels.allSatisfy { channel in channel.allSatisfy { abs(Double($0)) <= ceiling + 0.001 } },
                "150% Main Out bypassed the configured mastering limiter")

    model.playOriginalSource(source.id, at: 0)
    let audibilityCheck = model.playing
    model.setMasterVolume(0)
    if audibilityCheck {
        try await Task.sleep(for: .milliseconds(60))
        model.tick()
        try require(model.playing && model.previewingSource
                    && abs(Double(model.playbackMeters.output[0]) - halfDB) < 0.5,
                    "Changing Main Out affected single-song preview")
    } else {
        try require(model.error != nil, "Could not start the source audition for the Main Out test")
        model.error = nil
    }
    model.stop()
    let muted = try await export("main-volume-muted", allowSilence: true)
    try require(muted.channels.allSatisfy { $0.allSatisfy { $0 == 0 } }, "0% Main Out did not mute both channels")
    model.save()
    let reopened = try JSONDecoder().decode(MusicSession.self, from: Data(contentsOf: document))
    try require(reopened.masterVolume == 0 && reopened.mastering == limiter,
                "Saved Session lost the Main Out volume or mastering settings")
    let backups = directory.appendingPathComponent("main-volume-backups", isDirectory: true)
    try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
    let backup = try SessionPackage.autoBackup(model.session, document: document, recoveryID: UUID(),
                                                customDirectory: backups)
    let recovered = try SessionPackage.read(at: backup)
    try require(recovered.masterVolume == 0, "Automatic backup lost Main Out volume")
    print("Main Out volume: legacy unity, 0/50/150%, undo/redo, meter/export parity, independent audition and limiter verified")
}

func checkMasteringMonitorDisplay() throws {
    let sampleRate = 48_000.0
    let left = (0..<12_000).map { index -> Float in
        guard index < 6_000 else { return 0 }
        let amplitude = index < 3_000 ? 0.25 : 0.75
        return Float(amplitude * sin(Double(index) * 2 * .pi / 96))
    }
    let right = left.enumerated().map { index, sample in index < 3_000 ? sample : -sample }
    let input = SongAudio(sampleRate: sampleRate, channels: [left, left])
    let output = SongAudio(sampleRate: sampleRate, channels: [left, right])
    let monitor = MasteringAnalyzer.monitor(input: input, output: output)
    let firstCenter = 0.03125
    let secondCenter = 0.09375
    let boundary = 0.0625
    let quarter = 0.046875
    guard let first = monitor.frame(at: firstCenter), let second = monitor.frame(at: secondCenter),
          let middle = monitor.displayFrame(at: boundary), let partial = monitor.displayFrame(at: quarter),
          let blend = monitor.stereoCloudBlend(at: quarter),
          let early = monitor.displayFrame(at: -Double.greatestFiniteMagnitude),
          let late = monitor.displayFrame(at: Double.greatestFiniteMagnitude) else {
        throw CheckFailure(message: "Mastering display did not return frames at valid audio times")
    }

    func matchesBlend<Value: BinaryFloatingPoint>(_ values: [Value], _ before: [Value], _ after: [Value],
                                                  fraction: Value) -> Bool {
        values.count == before.count && values.count == after.count
            && values.indices.allSatisfy {
                let expected = before[$0] + fraction * (after[$0] - before[$0])
                return abs(values[$0] - expected) < Value(0.0001)
            }
    }

    try require(first.input.peakDB != second.input.peakDB && first.inputSpectrum != second.inputSpectrum
                && matchesBlend(partial.inputSpectrum, first.inputSpectrum, second.inputSpectrum, fraction: 0.25)
                && matchesBlend(middle.outputSpectrum, first.outputSpectrum, second.outputSpectrum, fraction: 0.5)
                && matchesBlend(middle.input.peakDB, first.input.peakDB, second.input.peakDB, fraction: 0.5)
                && matchesBlend(middle.output.rmsDB, first.output.rmsDB, second.output.rmsDB, fraction: 0.5),
                "Mastering display jump or misplaced interpolation between measurement centers")
    try require(abs((partial.correlation ?? 9) - 0.5) < 0.0001
                && abs(middle.correlation ?? 9) < 0.0001 && late.correlation == nil
                && monitor.displayFrame(at: 0.125)?.correlation == nil,
                "Mastering phase failed to interpolate between measurements or showed phase for silence")
    try require(blend.fraction == 0.25 && blend.earlier.map(\.mid) == first.stereoPoints.map(\.mid)
                && blend.later.map(\.side) == second.stereoPoints.map(\.side)
                && partial.stereoPoints.map(\.mid) == first.stereoPoints.map(\.mid)
                && middle.stereoPoints.map(\.side) == second.stereoPoints.map(\.side),
                "Mastering stereo cloud contained invented points or wrong snapshots")
    try require(monitor.frame(at: boundary)?.input.peakDB == second.input.peakDB
                && monitor.displayFrame(at: secondCenter)?.input.peakDB == second.input.peakDB
                && early.inputSpectrum == first.inputSpectrum && late.output.peakDB == [-90, -90]
                && monitor.displayFrame(at: .nan) == nil && monitor.stereoCloudBlend(at: .infinity) == nil,
                "Mastering display failed to clamp times or changed the measured frame lookup")

    let empty = SongAudio(sampleRate: sampleRate, channels: [])
    let short = SongAudio(sampleRate: sampleRate, channels: [[0.25]])
    let single = MasteringAnalyzer.monitor(input: short, output: short)
    try require(MasteringAnalyzer.monitor(input: empty, output: empty).displayFrame(at: 0) == nil
                && single.displayFrame(at: 0)?.input.peakDB == single.displayFrame(at: 1)?.input.peakDB
                && single.stereoCloudBlend(at: 1)?.fraction == 0,
                "Mastering display could not handle zero or one measured frame")
    print("Mastering display: continuous spectra, levels and phase; real stereo clouds and bounded audio time verified")
}

@MainActor
func checkSingleSongMasteringMonitor(in directory: URL) async throws {
    let sampleRate = 48_000.0
    let tone = (0..<96_000).map { Float(sin(Double($0) * 2 * Double.pi / 96)) }
    let audio = SongAudio(sampleRate: sampleRate, channels: [tone.map { $0 * 0.5 }, tone.map { $0 * 0.3 }])
    let sourceURL = directory.appendingPathComponent("source-monitor.wav")
    try AudioIO.writeFloatingMix(audio, to: sourceURL)
    let source = SourceMedia(path: sourceURL.path, duration: audio.duration, bpm: nil, firstBeat: 0, segments: [], waveform: [])
    let other = SourceMedia(path: sourceURL.path, duration: audio.duration, bpm: nil, firstBeat: 0, segments: [], waveform: [])
    let document = directory.appendingPathComponent("source-monitor.beatblocks")
    let lane = TrackLane(name: "Scope check", clips: [TimelineClip(source: source.id, title: "First", start: 0, end: audio.duration)])
    let project = MusicSession(sources: [source, other], tracks: [lane], masterVolume: 0)
    try JSONEncoder().encode(project).write(to: document)
    let model = SessionModel()
    defer { model.stop() }
    model.openSession(document)
    try await settled(model)

    func frame() async throws -> MasteringMonitorFrame {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.sourceMasteringMonitor == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let monitor = model.sourceMasteringMonitor,
              let position = model.sourceMasteringMonitorPosition,
              let value = monitor.frame(at: position) else {
            throw CheckFailure(message: "Single-song mastering preview did not publish a frame")
        }
        return value
    }

    model.playAdjustedSource(source.id, at: 0, settings: SourceAuditionSettings(), captureMasteringMonitor: true)
    guard model.playing else {
        try require(model.error != nil, "Dry single-song preview neither played nor reported an output error")
        print("Single-song mastering monitor: audio output unavailable, live scope unverified")
        return
    }
    try require(model.busy == nil, "Dry single-song monitoring blocked immediate preview")
    let dry = try await frame()
    try require(dry.input.peakDB == dry.output.peakDB && (dry.input.peakDB.first ?? -90) > -7,
                "Dry single-song monitor failed to show its own signal before and after")

    var settings = SourceAuditionSettings(rate: 1.5, preservePitch: false)
    settings.mastering.dynamicsEnabled = true
    settings.mastering.ratio = 1
    settings.mastering.makeupDB = -12
    model.playAdjustedSource(source.id, at: 0, settings: settings, captureMasteringMonitor: true)
    try await settled(model)
    try require(model.playing, "Processed single-song mastering audio did not start")
    let wet = try await frame()
    let reduction = (wet.input.peakDB.first ?? -90) - (wet.output.peakDB.first ?? -90)
    try require(abs(reduction - 12) < 0.05 && model.masteringMonitor == nil && !model.dirty,
                "Single-song processing did not show its gain, or it changed Main Out or the project")
    model.togglePlayback()
    model.seekSourcePreview(1.2)
    try require(!model.playing && abs((model.sourceMasteringMonitorPosition ?? -1) - 0.8) < 0.01
                && abs((model.sourcePreviewElapsed ?? -1) - 1.2) < 0.01,
                "Paused monitor did not use rendered time at the adjusted playback rate")
    model.stop()
    try require(model.sourceMasteringMonitor == nil && model.sourceMasteringMonitorPosition == nil,
                "Stopping the single-song preview left stale mastering monitor data")
    model.playAdjustedSource(source.id, at: 0, settings: settings, captureMasteringMonitor: true)
    try require(model.busy == nil && model.sourceMasteringMonitor != nil,
                "Replaying the processed source failed to reuse its matching monitor")
    model.sourceID = other.id
    try require(model.sourceMasteringMonitor == nil, "Selecting a different song kept the old source monitor")

    model.playAdjustedSource(other.id, at: 0, settings: SourceAuditionSettings(), captureMasteringMonitor: true)
    model.toggleSeratoPreview(sourceURL)
    try await Task.sleep(for: .milliseconds(35))
    try require(model.seratoPreviewURL == sourceURL && model.sourceMasteringMonitor == nil,
                "A late single-song monitor was reused by Serato preview")
    model.stop()
    model.setMasteringMonitoring(true)
    model.play()
    try await settled(model)
    try require(model.masteringMonitor != nil && model.sourceMasteringMonitor == nil,
                "Single-song and Main Out monitors were not isolated")
    print("Single-song mastering monitor: dry and processed signal, rendered-time seek, cache, and scope isolation verified")
}

@MainActor
func checkMergeClips(in directory: URL) async throws {
    let rate = 48_000.0
    let samples = (0..<Int(4 * rate)).map { Float(sin(Double($0) / rate * 440 * 2 * .pi) * 0.2) }
    let audio = SongAudio(sampleRate: rate, channels: [samples, samples])
    let file = directory.appendingPathComponent("merge-source.wav")
    _ = try AudioIO.render(audio, clips: [RenderClip(start: 0, end: 4, fadeIn: 0, fadeOut: 0, crossfade: 0)],
                           to: file)
    let model = SessionModel()
    try await importFixtureSources([file], into: model)
    guard let section = model.selectedSource?.segments.first, let track = model.session.tracks.first?.id else {
        throw CheckFailure(message: "Merge fixture was missing its source or track")
    }
    let original = try putFixtureClip(model, segment: section, on: track, at: 0, sourceStart: 0)
    model.editClip(original.id) { clip in
        clip.end = 4
        clip.fadeIn = 0.1
        clip.fadeOut = 0.15
    }
    model.select(original.id, track: track)
    model.seek(1.5)
    model.splitAtPlayhead()
    let clips = model.session.tracks[0].clips
    try require(clips.count == 2, "Merge fixture did not split into two clips")
    let left = clips[0], right = clips[1]
    model.selectClips([left.id, right.id], primary: right.id)
    try require(model.canMergeSelectedClipsDirectly, "Adjacent pieces of the same source could not be merged")

    model.editClip(right.id) { $0.position += 0.25 }
    try require(model.canMergeSelectedClips && !model.canMergeSelectedClipsDirectly,
                "A gap did not route the merge through audio rendering")
    model.mergeSelectedClipsAsAudio()
    try require(model.busy == nil && model.session.tracks[0].clips.count == 2,
                "An unsaved project started rendering a merge")
    model.undo()
    model.selectClips([left.id, right.id], primary: right.id)
    let before = directory.appendingPathComponent("unmerged.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: before)
    model.mergeSelectedClips()
    guard let merged = model.selectedClip else { throw CheckFailure(message: "Merged clip was not selected") }
    try require(model.session.tracks[0].clips.count == 1 && merged.id == left.id && model.selectedClipIDs == [left.id]
                && merged.start == left.start && merged.end == right.end && merged.position == left.position
                && merged.fadeIn == left.fadeIn && merged.fadeOut == right.fadeOut,
                "Merge changed the outer position, source bounds, selection or fades")
    let after = directory.appendingPathComponent("merged.wav")
    _ = try AudioIO.mix(model.mixInputs(), to: after)
    let oldSamples = try checkWAV(before, duration: 4)
    let newSamples = try checkWAV(after, duration: 4)
    try require(oldSamples.channels == newSamples.channels, "Merge changed the rendered samples")
    model.undo()
    try require(model.session.tracks[0].clips == clips, "Undo did not restore both clips")
    model.redo()
    try require(model.session.tracks[0].clips == [merged], "Redo did not restore the merged clip")
    try await checkRenderedMerge(model.session, clips: clips, in: directory)
    try await checkMergeWithUnrelatedClips(model.session, clips: clips, in: directory)
    print("Merge: direct joins, saved WAV fallback, gaps, multitrack routing, reopen, undo and redo verified")
}

@MainActor
private func checkRenderedMerge(_ original: MusicSession, clips: [TimelineClip], in directory: URL) async throws {
    for acrossTracks in [false, true] {
        let name = acrossTracks ? "跨音軌合併" : "保留空白合併"
        var project = original
        var first = clips[0]
        first.position = 0.5
        first.gainDB = 18
        var second = clips[1]
        second.position = acrossTracks ? 1.25 : 2.25
        second.rate = 1.25
        second.preservePitch = false
        second.pan = 0.4
        project.tracks[0].clips = [first]
        project.tracks[0].volume = 0.75
        if acrossTracks {
            project.tracks.append(TrackLane(name: "第二軌", volume: 0.6, clips: [second]))
        } else {
            project.tracks[0].clips.append(second)
        }
        let saved = try SessionPackage.create(project, chosenDocument: directory.appendingPathComponent(name + ".beatblocks"),
                                               mediaStorage: .referenceOriginal)
        let model = SessionModel()
        model.openSession(saved.document)
        try await settled(model)
        model.selectClips([first.id, second.id], primary: second.id)
        try require(model.canMergeSelectedClips && !model.canMergeSelectedClipsDirectly,
                    "A rendered merge was unavailable for edited clips")
        // Deliberately dirty the document so the merge has to save the current edit first.
        model.editClip(second.id) { $0.gainDB = -3 }
        let previous = directory.appendingPathComponent(name + "-before.wav")
        _ = try AudioIO.mix(model.mixInputs(), to: previous, floatingPointOutput: true, preserveHeadroom: true)
        model.saveAndMergeSelectedClipsAsAudio()
        try await settled(model)
        guard let merged = model.selectedClip, let source = model.media(merged.source) else {
            throw CheckFailure(message: "Rendered merge did not select the new source clip")
        }
        let waveURL = URL(fileURLWithPath: source.path)
        let conformed = saved.document.deletingLastPathComponent().appendingPathComponent("Conformed Files")
        let preMergeSaved = try SessionPackage.read(at: saved.document)
        try require(preMergeSaved.tracks.flatMap(\.clips).contains { $0.id == second.id && $0.gainDB == -3 },
                    "Pre-merge save did not retain the original edited clips")
        try require(model.session.tracks.flatMap(\.clips) == [merged] && merged.position == first.position
                    && waveURL.path.hasPrefix(conformed.path + "/") && waveURL.pathExtension == "wav"
                    && FileManager.default.fileExists(atPath: waveURL.path),
                    "Rendered merge did not replace the selection with a WAV in Conformed Files")
        let after = directory.appendingPathComponent(name + "-after.wav")
        _ = try AudioIO.mix(model.mixInputs(), to: after, floatingPointOutput: true, preserveHeadroom: true)
        let beforeAudio = try AudioIO.load(previous)
        let afterAudio = try AudioIO.load(after)
        try require(beforeAudio.channels[0].contains { abs($0) > 1 }, "Merge fixture lacked float headroom")
        try require(beforeAudio.duration == afterAudio.duration, "Rendered merge changed the timeline duration")
        let error = zip(beforeAudio.channels, afterAudio.channels).map { old, new in
            zip(old, new).map { abs($0 - $1) }.max() ?? 0
        }.max() ?? 0
        try require(error < 0.000_01, "Rendered merge changed the mix (maximum sample error \(error))")
        model.undo()
        try require(Set(model.session.tracks.flatMap(\.clips).map(\.id)) == [first.id, second.id],
                    "Rendered merge undo did not restore both originals")
        model.redo()
        try require(model.selectedClip == merged && model.media(merged.source)?.path == source.path,
                    "Rendered merge redo lost its audio")
        model.save()
        let reopened = SessionModel()
        reopened.openSession(saved.document)
        try await settled(reopened)
        try require(reopened.session.tracks.flatMap(\.clips) == [merged]
                    && reopened.media(merged.source)?.path == source.path
                    && reopened.media(merged.source)?.preservesMixHeadroom == true,
                    "Saved rendered merge failed to reopen from its project")
    }
}

@MainActor
private func checkMergeWithUnrelatedClips(_ original: MusicSession, clips: [TimelineClip], in directory: URL) async throws {
    var project = original
    var first = clips[0]
    first.position = 0.5
    var second = clips[1]
    second.position = 3
    var gap = first
    gap.id = UUID()
    gap.position = 2.25
    gap.end = gap.start + 0.5
    var outside = first
    outside.id = UUID()
    outside.position = 5.25
    outside.crossfadeFrom = second.id
    outside.crossfadeWidth = 0.2
    outside.crossfadeBend = 0.7
    outside.manualCrossfade = true
    project.tracks[0].clips = [first, gap, second, outside]
    let saved = try SessionPackage.create(project, chosenDocument: directory.appendingPathComponent("只合併所選.beatblocks"),
                                          mediaStorage: .referenceOriginal)
    let model = SessionModel()
    model.openSession(saved.document)
    try await settled(model)
    model.selectClips([first.id, second.id], primary: second.id)
    model.saveAndMergeSelectedClipsAsAudio()
    try await settled(model)

    guard let merged = model.selectedClip, let source = model.media(merged.source) else {
        throw CheckFailure(message: "Render did not replace the nonadjacent selection")
    }
    try require(model.session.tracks.last?.clips == [merged] && merged.position == first.position,
                "Merge did not keep its position on a new lane beside an unselected clip")
    outside.crossfadeFrom = nil
    outside.crossfadeWidth = nil
    outside.crossfadeBend = nil
    outside.manualCrossfade = nil
    try require(model.session.tracks[0].clips == [gap, outside],
                "Merge moved an unselected clip or retained an obsolete crossfade")
    let rendered = try AudioIO.load(URL(fileURLWithPath: source.path))
    let silentStart = Int((gap.position - first.position) * rendered.sampleRate)
    let silentEnd = silentStart + Int(gap.duration * rendered.sampleRate)
    try require(rendered.channels.allSatisfy { channel in channel[silentStart..<silentEnd].allSatisfy { $0 == 0 } },
                "The merged WAV included unselected audio from its gap")
}

private func checkFirstUseGuide() throws {
    let all = Set(FirstUseTip.allCases)
    let ready = FirstUseGuideContext(visible: all, ready: true)
    let busy = FirstUseGuideContext(visible: all, ready: false)
    let noInspector = FirstUseGuideContext(visible: [.importSong], ready: true)
    var guide = FirstUseGuideState()
    var storage = "futureTip"

    try require(guide.request(.importSong, in: busy, seen: []) == nil && guide.active == nil,
                "A first-use tip appeared while the editor was busy")
    try require(guide.advance(in: ready, seen: []) == .importSong, "Import tip did not appear after loading")
    storage = FirstUseGuideState.record(.importSong, in: storage)
    try require(guide.request(.continuousEffects, in: ready, seen: [.importSong]) == nil,
                "A second first-use tip replaced the visible tip")
    try require(guide.request(.continuousEffects, in: ready, seen: [.importSong]) == nil,
                "A repeated trigger changed the visible tip")
    guide.dismiss(.stem)
    try require(guide.active == .importSong, "A stale close dismissed the wrong tip")
    guide.dismiss(.importSong)
    try require(guide.advance(in: ready, seen: [.importSong]) == .continuousEffects,
                "Queued effects tip did not appear")
    storage = FirstUseGuideState.record(.continuousEffects, in: storage)
    guide.dismiss(.continuousEffects)
    try require(guide.advance(in: ready, seen: [.importSong, .continuousEffects]) == nil,
                "Repeated trigger left a duplicate tip queued")

    try require(guide.request(.eightCounts, in: busy, seen: []) == nil && guide.isTrackingEightCounts,
                "Busy editor did not retain the eight-count tip request")
    try require(guide.advance(in: noInspector, seen: []) == nil && !guide.isTrackingEightCounts,
                "An inspector tip stayed queued after its target disappeared")
    for tip in [FirstUseTip.eightCounts, .stem, .outEffects] {
        let seen = FirstUseGuideState.readSeen(storage)
        try require(!seen.contains(tip) && guide.request(tip, in: ready, seen: seen) == tip,
                    "An unseen inspector tip did not appear")
        storage = FirstUseGuideState.record(tip, in: storage)
        guide.dismiss(tip)
    }

    let restoredSeen = FirstUseGuideState.readSeen(storage)
    try require(restoredSeen == all && storage.split(separator: ",").contains("futureTip"),
                "First-use storage lost known or newer tip keys")
    var reopened = FirstUseGuideState()
    for tip in FirstUseTip.allCases {
        try require(reopened.request(tip, in: ready, seen: restoredSeen) == nil,
                    "A seen tip appeared again after reopening")
    }
}

func checkTargetLengthPlan() throws {
    // 120 BPM: every eight-count lasts four seconds. Long sections come in four-count phrases, as analyzed.
    let layout: [(String, Int)] = [("前奏", 4), ("主歌", 8), ("副歌", 8), ("主歌", 8), ("副歌", 8),
                                   ("橋段", 4), ("副歌", 8), ("尾段", 4)]
    var sections: [TargetLengthSection] = []
    var cursor = 0.0
    for (title, counts) in layout {
        for _ in 0..<(counts / 4) {
            sections.append(TargetLengthSection(title: title, start: cursor, end: cursor + 16))
            cursor += 16
        }
    }
    let bounds = stride(from: 0.0, to: cursor, by: 4).map { (start: $0, end: $0 + 4) }
    let units = TargetLengthEditor.units(bounds: bounds, sections: sections)
    try require(units.count == 52 && units[12].title == "副歌" && units[12].occurrence == 0
                && units[28].occurrence == 1 && units[40].isFinalOccurrence && !units[28].isFinalOccurrence,
                "Target-length units did not merge phrases into sections before counting repeats")
    try require(units[20].boundaryCost == 0 && units[24].boundaryCost == 1 && units[25].boundaryCost == 2,
                "Target-length joins did not rank section, phrase and mid-phrase boundaries")

    guard let nearest = TargetLengthEditor.plan(units: units, target: 150, fit: .nearest),
          let capped = TargetLengthEditor.plan(units: units, target: 150, fit: .atMost),
          let repeatCut = TargetLengthEditor.plan(units: units, target: 144, fit: .nearest),
          let tiny = TargetLengthEditor.plan(units: units, target: 3, fit: .nearest),
          let longer = TargetLengthEditor.plan(units: units, target: 400, fit: .nearest) else {
        throw CheckFailure(message: "Target-length plan was unavailable for a labelled song")
    }
    try require(abs(nearest.duration - 150) <= 2.000_1 && capped.duration <= 150 && capped.duration > 146,
                "Target-length plan missed the requested total by more than half an eight-count")
    for plan in [nearest, capped, repeatCut, tiny] {
        try require(plan.kept.first == true && plan.kept.last == true, "Target-length plan dropped the intro or ending")
        try require(plan.runs.allSatisfy { run in
            [run.start, run.end].allSatisfy { edge in
                abs(edge / 4 - (edge / 4).rounded()) < 0.000_001
            }
        }, "Target-length plan placed a join off the eight-count grid")
    }
    let removed = units.indices.filter { !repeatCut.kept[$0] }
    try require(repeatCut.duration == 144 && removed == Array(20..<36) && repeatCut.joinCount == 1,
                "Target-length plan did not remove the second verse and middle chorus in one cut: \(removed)")
    try require(units.indices.filter { units[$0].title == "副歌" && units[$0].occurrence == 0 }
        .allSatisfy { nearest.kept[$0] && capped.kept[$0] && repeatCut.kept[$0] },
                "Target-length plan cut into the first chorus")
    try require(TargetLengthEditor.plan(units: units, target: 3, fit: .atMost) == nil
                && TargetLengthEditor.plan(units: units, target: 8, fit: .atMost)?.duration == 8,
                "Capped mode allowed a result longer than the target or rejected the exact minimum")
    try require(tiny.duration == 8 && tiny.removedCount == 50 && !longer.removesAudio,
                "Target-length plan did not clamp to the intro and ending, or shortened a song already short enough")
    try require(TargetLengthEditor.parseDuration("2:30") == 150 && TargetLengthEditor.parseDuration("150") == 150
                && TargetLengthEditor.parseDuration("1：05.5") == 65.5 && TargetLengthEditor.parseDuration("2:75") == nil
                && TargetLengthEditor.parseDuration("") == nil && TargetLengthEditor.parseDuration("-3") == nil,
                "Target-length input did not read minutes and seconds")
    print("Target length: repeat-first removal, phrase joins, intro/ending kept, totals and input verified")
}

@MainActor
func checkTargetLengthEdit(in directory: URL) async throws {
    try checkTargetLengthPlan()
    let audio = pulseTrack()
    let file = directory.appendingPathComponent("target-length.wav")
    _ = try AudioIO.render(audio, clips: [RenderClip(start: 0, end: audio.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)],
                           to: file)
    let model = SessionModel()
    model.importSources([file])
    try await settled(model)
    guard let source = model.session.sources.first,
          let laneIndex = model.session.tracks.firstIndex(where: { !$0.clips.isEmpty }),
          let first = model.session.tracks[laneIndex].clips.first else {
        throw CheckFailure(message: "Target-length fixture was not placed on the timeline")
    }
    model.updateBeatGrid(source.id, bpm: 100, firstBeat: 0.21)
    let lane = model.session.tracks[laneIndex]
    let originalIDs = lane.clips.map(\.id)
    model.select(lane.clips.last?.id, track: lane.id)
    guard let preview = model.targetLengthPreview(for: lane.clips.last?.id ?? first.id, target: 30, fit: .nearest) else {
        throw CheckFailure(message: "Target-length preview was unavailable for a whole song")
    }
    let eightCount = 8 * 0.6
    try require(preview.clipCount == originalIDs.count && preview.plan.removesAudio
                && abs(preview.duration - 30) <= eightCount / 2 + 0.000_1,
                "Target-length preview did not cover the whole song or missed the target")

    guard let minimum = model.targetLengthMinimumDuration(for: first.id) else {
        throw CheckFailure(message: "Target-length minimum was unavailable")
    }
    let impossibleTarget = minimum / 2
    try require(model.targetLengthPreview(for: first.id, target: impossibleTarget, fit: .atMost) == nil,
                "Capped preview exceeded the shortest supported version")
    model.applyTargetLength(impossibleTarget, fit: .atMost, to: first.id)
    try require(model.error != nil && model.session.tracks[laneIndex].clips.map(\.id) == originalIDs,
                "An impossible capped target edited the session")
    model.error = nil

    model.applyTargetLength(30, fit: .nearest, to: first.id)
    let edited = model.session.tracks[laneIndex]
    let parts = edited.clips
    try require(parts.count == preview.plan.runs.count && parts.count >= 2
                && Set(model.selectedClipIDs) == Set(parts.map(\.id)),
                "Applying a target length did not replace the song with its kept runs")
    try require(abs(parts[0].position - first.position) < 0.000_001 && parts[0].start == 0
                && abs((parts.last?.end ?? 0) - source.duration) < 0.000_001,
                "Target-length edit moved the song start or lost the ending")
    for (left, right) in zip(parts, parts.dropFirst()) {
        let joinBeats = (right.start - 0.21) / 0.6
        try require(abs(left.finish - right.position) < 0.000_001 && right.crossfadeFrom == left.id
                    && right.crossfadeWidth == 0.030 && abs(joinBeats / 8 - (joinBeats / 8).rounded()) < 0.000_001,
                    "Target-length join was not an on-grid, touching crossfade")
    }
    let windows = model.crossfadeWindows(in: edited).filter(\.usesSourceHandles)
    try require(windows.count == parts.count - 1, "Target-length joins did not use source-handle crossfades")
    let output = directory.appendingPathComponent("target-length-mix.wav")
    let mixed = try AudioIO.mix(model.mixInputs(), to: output)
    let finish = parts.last?.finish ?? 0
    try require(abs(finish - parts[0].position - preview.duration) < 0.000_001 && abs(mixed - finish) < 0.002,
                "Target-length mix length differed from the preview")

    model.undo()
    try require(model.session.tracks[laneIndex].clips.map(\.id) == originalIDs,
                "Undo did not restore the song before the target-length edit")
    print("Target length: whole-song scope, grid joins, source-handle fades, mix length and undo verified")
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
        if !BuildEdition.isPro {
            try await checkStemSelections(in: directory)
            try await checkLiteStems(in: directory)
            if ProcessInfo.processInfo.environment["BEATBLOCKS_LITE_STEM_APP"] != nil {
                try await checkBundledLiteStemEngine(in: directory)
            }
            return
        }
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
        try checkAuditionStretchedClipEOF(in: directory)
        try await checkMergeClips(in: directory)
        try await checkTargetLengthEdit(in: directory)
        print("Checking fixed crossfade rendering")
        try checkAnchoredFadeAudio(in: directory)
        try await checkFadeCurveEditing(in: directory)
        print("Checking Echo Out and Reverb Out WAVs")
        try checkClipOutAudio(in: directory)
        try checkClipGainEnvelope(in: directory)
        try checkClipPanEnvelope(in: directory)
        try await checkTimelineMusicalGrid(in: directory)
        print("Checking first-use onboarding")
        try checkFirstUseGuide()
        try await checkPlaybackClock(in: directory)
        try checkClipOutBeatDivisions(in: directory)
        try checkVinylBrake(in: directory)
        try await checkMagnetPreview(in: directory)
        print("Checking touching crossfade with source handles")
        try await checkTouchingCrossfade(in: directory)
        try await checkAutomaticCrossfadeAnchors(in: directory)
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
        try await checkWholeSongStemEditing(in: directory)
        try await checkSourceStemAudition(in: directory)
        print("Checking per-clip effect stem routing")
        try await checkClipOutEffectRouting(in: directory)
        print("Checking Main Out Audio Unit")
        try await checkMainOutEffect(audio, in: directory)
        try await checkMasteringSession(in: directory)
        try await checkMainOutVolume(in: directory)
        try checkMasteringMonitorDisplay()
        try await checkSingleSongMasteringMonitor(in: directory)
        print("Checking arrangement")
        try await checkArrangement(in: directory)
        print("Checking read-only Serato library")
        try await checkSeratoArrangementImport(in: directory)
        if let location = CommandLine.arguments.dropFirst().first {
            print("Checking full song load and export")
            try checkRealSong(location, in: directory)
        }
    }
}
