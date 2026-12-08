import Foundation

@MainActor
func checkTimelineMusicalGrid(in directory: URL) async throws {
    guard let grid = TimelineMusicalGrid(bpm: 120, origin: 0.25) else {
        throw CheckFailure(message: "Could not build a timeline musical grid with a valid BPM and origin")
    }
    try require(TimelineMusicalGrid(bpm: 0, origin: 0) == nil
                && TimelineMusicalGrid(bpm: .infinity, origin: 0) == nil
                && TimelineMusicalGrid(bpm: 120, origin: .nan) == nil,
                "Invalid BPM or beat anchor created a musical grid")

    func matches(_ actual: Double, _ expected: Double) -> Bool {
        abs(actual - expected) < 0.000_001
    }
    try require(matches(grid.snap(1.80, division: .bar), 2.25)
                && matches(grid.snap(1.38, division: .beat), 1.25)
                && matches(grid.snap(1.39, division: .halfBeat), 1.50)
                && matches(grid.snap(1.39, division: .quarterBeat), 1.375),
                "Timeline snapping did not use the calibrated origin and requested musical subdivision")
    try require(matches(grid.snap(1.56, division: .beat, in: 1.05...1.57), 1.25),
                "Snap chose a beat outside the selected clip's legal range")
    try require(matches(grid.snap(0.965, division: .beat, in: 0.91...0.99), 0.965)
                && matches(grid.snap(1.00, division: .beat, in: 0.91...0.99), 0.99),
                "A range that contains no grid line should preserve a free edit clamped to the clip")

    let detailed = TimelineTickScale(pointsPerSecond: 1_000, musicalGrid: grid, division: .quarterBeat)
    let labels = (0...4).map { detailed.label(at: 0.25 + Double($0) * 0.5) }
    try require(matches(detailed.origin, 0.25) && labels == ["1.1", "1.2", "1.3", "1.4", "2.1"],
                "Detailed musical ruler did not honor the first beat and group four beats into each bar")
    let coarse = TimelineTickScale(pointsPerSecond: 12, musicalGrid: grid, division: .beat)
    try require(coarse.label(at: 0.25) == "1" && coarse.label(at: 2.25) == "2",
                "Coarse musical ruler did not show just the bar number")
    let seconds = TimelineTickScale(pointsPerSecond: 200)
    try require(seconds.origin == 0 && seconds.label(at: 1.5) == "0:01.5",
                "With musical mode off, the ruler must retain the seconds origin and format")

    try await checkMusicalTimelineEdits(grid, in: directory)
    print("Multitrack musical grid: 4/4 labels, subdivisions, automation, splits and known-source drop verified")
}

@MainActor
private func checkMusicalTimelineEdits(_ grid: TimelineMusicalGrid, in directory: URL) async throws {
    let rate = 12_000.0
    let frames = [Float](repeating: 0.1, count: Int(rate * 4))
    let audio = SongAudio(sampleRate: rate, channels: [frames, frames])
    let sourceURL = directory.appendingPathComponent("musical-grid-tone.wav")
    let full = RenderClip(start: 0, end: audio.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(audio, clips: [full], to: sourceURL)
    let source = SourceMedia(path: sourceURL.path, duration: audio.duration, bpm: 120, firstBeat: 0.25,
                             segments: [], waveform: [])
    var clip = TimelineClip(source: source.id, title: "Musical automation", start: 0.5, end: 2.5, position: 3)
    clip.rate = 1.5
    let fixture = MusicSession(sources: [source], tracks: [TrackLane(name: "Musical automation", clips: [clip])])
    let document = directory.appendingPathComponent("musical-automation.beatblocks")
    try JSONEncoder().encode(fixture).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)

    let timelineTime = 3.36
    let freeTime = clip.start + (timelineTime - clip.position) * clip.rate
    let clipRange = clip.start...clip.end
    let snapped = grid.sourceTime(freeTime, clipStart: clip.start, clipPosition: clip.position, rate: clip.rate,
                                  division: .beat, within: clipRange)
    try require(abs(snapped - 0.875) < 0.000_001
                && abs(clip.position + (snapped - clip.start) / clip.rate - 3.25) < 0.000_001,
                "An automation point on a rate-adjusted clip should round-trip to the snapped timeline beat")
    let rightEdge = grid.sourceTime(20, clipStart: clip.start, clipPosition: clip.position, rate: clip.rate,
                                    division: .beat, within: clipRange)
    try require(abs(rightEdge - 2.375) < 0.000_001,
                "Timeline-to-source automation mapping did not keep the snapped point inside the trimmed clip")

    guard let gain = model.addClipGainPoint(to: clip.id, at: freeTime, decibels: -6),
          let pan = model.addClipPanPoint(to: clip.id, at: snapped, pan: 0.4) else {
        throw CheckFailure(message: "Could not add gain or pan control points to the test clip")
    }
    let stored = model.session.tracks[0].clips[0]
    try require(stored.gainPoints?.first?.time == freeTime && stored.panPoints?.first?.time == snapped,
                "Gain or pan storage changed the requested source-relative automation time")

    model.moveClipGainPoint(gain, in: clip.id, to: clip.start - 1, decibels: 50)
    model.moveClipPanPoint(pan, in: clip.id, to: clip.end + 1, pan: 8)
    let clamped = model.session.tracks[0].clips[0]
    try require(clamped.gainPoints?.first?.time == clip.start && clamped.gainPoints?.first?.decibels == 18
                && clamped.panPoints?.first?.time == clip.end && clamped.panPoints?.first?.pan == 1,
                "Moving gain or pan outside a trimmed clip did not clamp time and automation value")
    model.undo()
    model.undo()
    try require(model.session.tracks[0].clips[0] == stored,
                "Undo did not restore both the snapped and free automation positions")

    let track = model.session.tracks[0].id
    for (selectedGrid, expected) in [(grid as TimelineMusicalGrid?, 3.25), (nil, timelineTime)] {
        model.select(clip.id, track: track)
        model.seek(timelineTime)
        model.splitAtPlayhead(musicalGrid: selectedGrid, division: .beat)
        let split = model.session.tracks[0].clips
        let sourceTime = clip.start + (expected - clip.position) * clip.rate
        try require(split.count == 2 && abs(split[0].end - sourceTime) < 0.000_001
                    && abs(split[1].start - sourceTime) < 0.000_001
                    && abs(split[1].position - expected) < 0.000_001,
                    "Splitting a rate-adjusted clip did not respect the active grid or the original click with snapping off")
        model.undo()
    }

    try require(model.dropSongs([sourceURL], on: track, at: 6.13, musicalGrid: grid, division: .beat),
                "Could not place already-known audio on the musical grid")
    try await settled(model)
    let dropped = model.session.tracks[0].clips.filter { $0.id != clip.id }
    let firstBeat = dropped.compactMap { model.firstBeatTime(in: $0) }.min()
    try require(model.session.sources.count == 1 && dropped.allSatisfy { $0.source == source.id }
                && dropped.map(\.position).min() == 6 && firstBeat == 6.25,
                "Known audio should retain its 0.25-second lead-in and set the actual first beat on the grid")
}
