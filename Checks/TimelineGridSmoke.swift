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
    try require(detailed.isMusical && detailed.minorInterval == 0.125 && detailed.label(at: 0) == "",
                "Detailed musical subdivisions and ruler numbering must both use the selection's anchor")
    let coarse = TimelineTickScale(pointsPerSecond: 12, musicalGrid: grid, division: .beat)
    try require(coarse.label(at: 0.25) == "1" && coarse.label(at: 2.25) == "2",
                "Coarse musical ruler did not show just the bar number")
    try require(coarse.minorInterval == 2 && coarse.majorInterval == 8,
                "At coarse zoom, fine lines and numbered ruler lines must stay proportional")
    let seconds = TimelineTickScale(pointsPerSecond: 200)
    try require(seconds.origin == 0 && !seconds.isMusical && seconds.label(at: 1.5) == "0:01.5",
                "With musical mode off, the ruler must retain the seconds origin and format")

    let dragGrid = TimelineMusicalGrid(bpm: 88, origin: 0.125)!
    for step in 0..<400 {
        let pointer = 10 + Double(step) * 0.006
        let snapped = dragGrid.clipPlacement(at: pointer, beatOffset: 0.25, division: .beat)
        let offset = TimelineZoom.dragPreviewOffset(pointer: pointer, anchor: snapped.position,
                                                    leading: snapped.position - 2, trailing: snapped.position + 3)
        try require(matches(snapped.position + offset, pointer),
                    "The moving waveform must follow the pointer between snap points")
        try require(matches(snapped.beatTime, dragGrid.snap(snapped.beatTime, division: .beat)),
                    "The destination guide must remain on a beat while the waveform follows the pointer")
    }
    try require(matches(TimelineZoom.dragPreviewOffset(pointer: -0.5, anchor: 2.25, leading: 0.25, trailing: 4), -0.25)
                && matches(TimelineZoom.dragPreviewOffset(pointer: 3600, anchor: 3598, leading: 3596, trailing: 3599), 1),
                "A pointer-following group must stay inside timeline bounds")

    try await checkMusicalTimelineEdits(grid, in: directory)
    try await checkSelectedClipGrid(in: directory)
    try await checkClipBeatGridOrigin(in: directory)
    try await checkTrimMagnet(grid, in: directory)
    print("Multitrack musical grid: selected clip tempo and downbeat, 4/4 lines, automation, splits and drop verified")
}

@MainActor
private func checkTrimMagnet(_ grid: TimelineMusicalGrid, in directory: URL) async throws {
    let source = SourceMedia(path: directory.appendingPathComponent("musical-grid-tone.wav").path,
                             duration: 4, bpm: nil, firstBeat: 0, segments: [], waveform: [])
    var trimmed = TimelineClip(source: source.id, title: "Trimmed", start: 0.5, end: 2.5, position: 3)
    trimmed.rate = 1.5
    let preceding = TimelineClip(source: source.id, title: "Preceding", start: 0, end: 1, position: 2.2)
    let following = TimelineClip(source: source.id, title: "Following", start: 0, end: 1, position: 4.49)
    let tooShort = TimelineClip(source: source.id, title: "Below minimum duration", start: 0, end: 0.5, position: 3.005)
    let pastSource = TimelineClip(source: source.id, title: "Beyond source end", start: 0, end: 1, position: 5.36)
    let competitor = TimelineClip(source: source.id, title: "Farther edge", start: 0, end: 1, position: 4.56)
    let editingLane = TrackLane(name: "Editing", clips: [trimmed, competitor])
    let otherLane = TrackLane(name: "Targets", clips: [preceding, tooShort, following, pastSource])
    let fixture = MusicSession(sources: [source], tracks: [editingLane, otherLane])
    let document = directory.appendingPathComponent("trim-magnet.beatblocks")
    try JSONEncoder().encode(fixture).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)
    model.select(trimmed.id, track: editingLane.id)
    if !model.beatSnap { model.toggleSnap() }

    func sourceTime(at time: Double) -> Double {
        trimmed.start + (time - trimmed.position) * trimmed.rate
    }

    let trailing = model.trimPreview(trimmed.id, leading: false, sourceTime: sourceTime(at: 4.52),
                                     musicalGrid: grid, division: .halfBeat)
    try require(trailing?.guide == TimelineSnapGuide(time: following.position, target: .edge)
                && abs((trailing?.sourceTime ?? -1) - sourceTime(at: following.position)) < 1e-8,
                "The trailing edge did not prefer the nearest clip across tracks over a beat grid or farther edge")
    guard let trailing else { throw CheckFailure(message: "No trailing trim preview") }
    model.trimClip(trimmed.id, leading: false, sourceTime: trailing.sourceTime, preservePlacement: true)
    try require(abs((model.selectedClip?.finish ?? -1) - following.position) < 1e-8
                && model.selectedClip?.position == trimmed.position,
                "Committing a snapped trailing trim changed the opposite edge or missed its target")
    model.undo()

    let leading = model.trimPreview(trimmed.id, leading: true, sourceTime: sourceTime(at: 3.23))
    try require(leading?.guide == TimelineSnapGuide(time: preceding.finish, target: .edge)
                && abs((leading?.sourceTime ?? -1) - sourceTime(at: preceding.finish)) < 1e-8,
                "The leading edge did not map the previous clip's end to source time at the playback rate")
    guard let leading else { throw CheckFailure(message: "No leading trim preview") }
    model.trimClip(trimmed.id, leading: true, sourceTime: leading.sourceTime, preservePlacement: true)
    try require(abs((model.selectedClip?.position ?? -1) - preceding.finish) < 1e-8
                && abs((model.selectedClip?.finish ?? -1) - trimmed.finish) < 1e-8,
                "Committing a snapped leading trim changed the opposite edge or missed its target")
    model.undo()

    let outsideRadius = sourceTime(at: 4.36)
    let free = model.trimPreview(trimmed.id, leading: false, sourceTime: outsideRadius, snapTolerance: 0.04)
    try require(free?.sourceTime == outsideRadius && free?.guide == nil,
                "The edge snapped outside the capture radius or to its own previous position")

    let subMinimum = model.trimPreview(trimmed.id, leading: false, sourceTime: sourceTime(at: 3.005))
    let beyondAudio = model.trimPreview(trimmed.id, leading: false, sourceTime: sourceTime(at: 5.36))
    try require(subMinimum?.sourceTime == 0.52 && subMinimum?.guide == nil
                && beyondAudio?.sourceTime == source.duration && beyondAudio?.guide == nil,
                "Snapping to another edge bypassed minimum duration or the source end")

    let gridTrim = model.trimPreview(trimmed.id, leading: false, sourceTime: sourceTime(at: 4.02),
                                     musicalGrid: grid, division: .halfBeat)
    try require(gridTrim?.guide == nil
                && abs((gridTrim?.sourceTime ?? -1) - sourceTime(at: 4)) < 1e-8,
                "The requested musical subdivision did not take over when no clip edge was nearby")

    model.toggleSnap()
    let raw = sourceTime(at: 4.52)
    let disabled = model.trimPreview(trimmed.id, leading: false, sourceTime: raw,
                                     musicalGrid: grid, division: .halfBeat)
    try require(disabled?.sourceTime == raw && disabled?.guide == nil,
                "Turning off the magnet still snapped to a clip edge or beat")
    print("Trim magnet: both edges, cross-track priority, rate and bounds, grid fallback, toggle and commit verified")

    func razor(at time: Double, snap: Bool, grid: TimelineMusicalGrid? = nil) -> TimelineRazorCut? {
        model.razorCut(in: trimmed, at: time, snap: snap, edgeTolerance: 0.080,
                       sourceBeatTolerance: 0.080, musicalGrid: grid, division: .beat)
    }

    let pointer = 3.23
    let freeWithoutMagnet = razor(at: pointer, snap: true)
    try require(freeWithoutMagnet?.snapped == false && abs((freeWithoutMagnet?.time ?? 0) - pointer) < 1e-8,
                "The razor followed a snap point with the magnet off")
    model.toggleSnap()
    let bypassed = razor(at: pointer, snap: false, grid: grid)
    try require(bypassed == freeWithoutMagnet, "Bypassing the magnet did not preserve a free razor cut")
    try require(razor(at: trimmed.position + 0.003, snap: false) == nil
                && razor(at: trimmed.finish - 0.003, snap: false) == nil,
                "The razor offered a cut that leaves less than the minimum material on either side")
    try require(razor(at: 3.70, snap: true, grid: grid)?.time == 3.75,
                "A razor cut without nearby edges did not follow the calibrated beat grid")

    guard let cut = razor(at: pointer, snap: true, grid: grid) else {
        throw CheckFailure(message: "The razor did not propose a cross-track edge cut")
    }
    try require(cut.snapped && abs(cut.time - preceding.finish) < 1e-8,
                "The razor did not prefer the nearby cross-track edge to the beat grid")
    model.seek(4.12)
    model.select(following.id, track: otherLane.id)
    model.splitWithRazor(trimmed.id, at: cut)
    let splitClips = model.session.tracks[0].clips.filter { $0.splitGroup == trimmed.id }
    try require(splitClips.count == 2
                && splitClips[0].end == cut.sourceTime && splitClips[1].start == cut.sourceTime
                && abs(splitClips[1].position - cut.time) < 1e-8
                && abs(splitClips[1].finish - trimmed.finish) < 1e-8,
                "The committed razor cut disagreed with its preview or changed the original placement")
    try require(abs(model.playhead - 4.12) < 1e-8 && model.session.tracks[1].clips == fixture.tracks[1].clips,
                "Using the razor moved the playhead or changed another lane")
    model.undo()
    try require(model.session.tracks[0].clips == fixture.tracks[0].clips && model.selectedClip?.id == following.id,
                "Undo did not restore the original clip and selection after a razor cut")
    print("Razor: free and snapped preview, rate, legal bounds, exact split, playhead and undo verified")
}

@MainActor
private func checkSelectedClipGrid(in directory: URL) async throws {
    let audioURL = directory.appendingPathComponent("musical-grid-tone.wav")
    let first = SourceMedia(path: audioURL.path, duration: 4, bpm: 120, firstBeat: 0.25,
                            segments: [], waveform: [])
    let second = SourceMedia(path: audioURL.path, duration: 4, bpm: 96, firstBeat: 0.75,
                             segments: [], waveform: [])
    let unknown = SourceMedia(path: audioURL.path, duration: 4, bpm: nil, firstBeat: 0,
                              segments: [], waveform: [])
    var a = TimelineClip(source: first.id, title: "Trimmed", start: 1, end: 3, position: 9)
    a.rate = 1.5
    let b = TimelineClip(source: second.id, title: "Lead-in", start: 0.25, end: 4, position: 18)
    let c = TimelineClip(source: unknown.id, title: "Unanalyzed", start: 0, end: 4, position: 25)
    let track = TrackLane(name: "Several songs", clips: [a, b, c])
    let fixture = MusicSession(sources: [first, second, unknown], tracks: [track])
    let document = directory.appendingPathComponent("selected-clip-grid.beatblocks")
    try JSONEncoder().encode(fixture).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)
    let originalClips = model.session.tracks[0].clips

    model.select(a.id, track: track.id)
    try require(model.timelineMusicalGrid == TimelineMusicalGrid(bpm: 180, origin: 8.5),
                "The selected clip's source downbeat must project through trim, placement and playback rate")
    model.select(b.id, track: track.id, mode: .extend)
    try require(model.timelineMusicalGrid == TimelineMusicalGrid(bpm: 96, origin: 18.5),
                "Changing the primary selection on the same track must replace the BPM and anchor together")
    try require(model.session.tracks[0].clips == originalClips,
                "Changing the ruler anchor must leave audio clips in place")
    model.updateBeatGrid(second.id, bpm: 100, firstBeat: 1.25)
    try require(model.timelineMusicalGrid == TimelineMusicalGrid(bpm: 100, origin: 19),
                "Calibration must update the active grid without reselecting a clip")
    model.select(c.id, track: track.id)
    try require(model.timelineMusicalGrid == nil, "An unanalyzed clip must not display another clip's BPM")
    model.select(a.id, track: track.id)
    try require(model.timelineMusicalGrid == TimelineMusicalGrid(bpm: 180, origin: 8.5),
                "Returning to the first clip must recover its grid")
    let origin = model.movePreviewOrigin(a.id)
    try require(origin?.trackID == track.id && origin?.clip.position == 9
                    && abs((origin?.firstBeatOffset ?? 0) - (1.25 / 1.5)) < 1e-8,
                "Pointer placement must reuse the dragged clip's actual lane and downbeat offset")
    let started = ProcessInfo.processInfo.systemUptime
    for tick in 0..<400 {
        let time = 1 + Double(tick) * 0.0125
        let preview = model.movePreview(a.id, to: track.id, at: time, snapTolerance: 0)
        try require(preview.count == 1 && abs(preview[0].clip.position - time) < 1e-8,
                    "Repeated drag previews must follow the requested position precisely")
    }
    let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1_000
    print(String(format: "Drag placement: 400 previews in %.2f ms", milliseconds))
    model.move(a.id, to: track.id, at: 14, snapTolerance: 0)
    let next = model.movePreview(a.id, to: track.id, at: 5, snapTolerance: 0)
    try require(next.first?.clip.position == 5 && model.timelineMusicalGrid?.origin == 13.5
                    && model.movePreviewOrigin(a.id)?.clip.position == 14,
                "Committing a move must update the selected anchor and invalidate the preview plan")
}

@MainActor
private func checkClipBeatGridOrigin(in directory: URL) async throws {
    let source = SourceMedia(path: directory.appendingPathComponent("musical-grid-tone.wav").path,
                             duration: 4, bpm: 120, firstBeat: 0.25, segments: [], waveform: [])
    var a = TimelineClip(source: source.id, title: "Selected", start: 1, end: 3, position: 9)
    a.rate = 1.5
    let b = TimelineClip(source: source.id, title: "Same source", start: 0, end: 4, position: 17)
    let track = TrackLane(name: "Clip grid", automatic: false, clips: [a, b])
    let document = directory.appendingPathComponent("clip-grid-origin.beatblocks")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(MusicSession(sources: [source], tracks: [track])).write(to: document)
    let model = SessionModel()
    model.openSession(document)
    try await settled(model)
    try require(model.lastImportedAudioSourceID == nil && model.session.tracks[0].clips == [a, b],
                "Opening an old project must neither invent manual clip origins nor report a new audio import")
    let originalSource = try encoder.encode(model.session.sources[0])
    model.seek(9.375)
    model.setSelectedClipBeatGridOrigin()
    try require(model.session.tracks[0].clips == [a, b], "No selection must leave the project unchanged")

    model.select(b.id, track: track.id)
    model.select(a.id, track: track.id, mode: .extend)
    model.setSelectedClipBeatGridOrigin()
    var expected = a
    expected.beatGridOriginSourceTime = 1.5625
    try require(model.timelineMusicalGrid == TimelineMusicalGrid(bpm: 180, origin: 9.375)
                    && model.firstBeatTime(in: expected) == 9.375 && model.playhead == 9.375,
                "Setting the clip origin must use the exact timeline playhead and keep the current BPM")
    let savedSource = try encoder.encode(model.session.sources[0])
    try require(model.session.tracks[0].clips == [expected, b]
                    && originalSource == savedSource,
                "Setting an origin must change only the primary clip's grid metadata")

    model.select(b.id, track: track.id)
    try require(model.timelineMusicalGrid?.origin == 17.25,
                "A second clip from the same source inherited the first clip's grid change")
    model.select(a.id, track: track.id)
    try require(model.timelineMusicalGrid?.origin == 9.375, "Reselecting the clip lost its origin")
    model.undo()
    try require(model.selectedClip?.beatGridOriginSourceTime == nil && model.timelineMusicalGrid?.origin == 8.5,
                "Undo did not recover the original source grid")
    model.redo()
    try require(model.timelineMusicalGrid?.origin == 9.375, "Redo did not recover the manual origin")

    model.move(a.id, to: track.id, at: 12, snapTolerance: 0)
    try require(model.timelineMusicalGrid?.origin == 12.375, "Moving the clip left its grid behind")
    model.trimClip(a.id, leading: true, sourceTime: 1.75, preservePlacement: true)
    guard let trimmed = model.selectedClip, let visibleBeat = model.firstBeatTime(in: trimmed),
          let keptOrigin = model.timelineMusicalGrid?.origin else {
        throw CheckFailure(message: "Trimming past the origin lost the selected clip's usable grid")
    }
    try require(trimmed.beatGridOriginSourceTime == 1.5625 && abs(keptOrigin - 12.375) < 1e-9
                    && (trimmed.position...trimmed.finish).contains(visibleBeat),
                "Trimming past the manual origin must keep the phase and expose a beat still inside the clip")

    model.seek(trimmed.finish)
    model.setSelectedClipBeatGridOrigin()
    try require(abs((model.timelineMusicalGrid?.origin ?? 0) - trimmed.finish) < 1e-9
                    && abs((model.selectedClip?.beatGridOriginSourceTime ?? 0) - trimmed.end) < 1e-9,
                "Setting the grid at a clip join did not keep the exact playhead")
    model.save()
    guard let saved = model.file, model.error == nil else {
        throw CheckFailure(message: "Could not save the manual clip grid")
    }
    let reopened = SessionModel()
    reopened.openSession(saved)
    try await settled(reopened)
    reopened.select(a.id, track: track.id)
    try require(reopened.lastImportedAudioSourceID == nil && reopened.timelineMusicalGrid?.bpm == 180
                    && abs((reopened.timelineMusicalGrid?.origin ?? 0) - trimmed.finish) < 1e-9
                    && reopened.session.tracks[0].clips[1].beatGridOriginSourceTime == nil,
                "The manual origin did not round-trip in the saved Session independently of other clips")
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
