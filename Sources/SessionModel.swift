import AppKit
import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let beatBlocksSession = UTType(exportedAs: "local.djsoung.beatblocks.session", conformingTo: .json)
}

struct SourceAuditionSettings: Equatable, Sendable {
    var mixer = TrackDJMixer()
    var rate = 1.0
    var preservePitch = true
    var volume = 1.0
}

struct SourceMedia: Identifiable, Codable, Sendable {
    var id = UUID()
    var path: String
    var duration: Double
    var bpm: Double?
    var firstBeat: Double
    var beatGridCalibrated: Bool?
    var beatGridDiagnostics: BeatGridDiagnostics?
    var stemPaths: [String: String]?
    var sourceMarkers: [SessionMarker]?
    var djCueTimes: [Double?]?
    var segments: [SourceSegment]
    var waveform: [Float]
    var label: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
}

struct SourceSegment: Identifiable, Codable, Sendable {
    var id = UUID()
    var title: String
    var start: Double
    var end: Double
}

struct AnalyzedClipRange: Codable, Equatable, Sendable {
    let title: String
    let start: Double
    let end: Double

    init(_ section: SourceSegment) {
        title = section.title
        start = section.start
        end = section.end
    }

    func matches(_ clip: TimelineClip) -> Bool {
        clip.title == title && abs(clip.start - start) < 0.000_001 && abs(clip.end - end) < 0.000_001
    }
}

struct TimelineClip: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var source: UUID
    var title: String
    var start: Double
    var end: Double
    var position = 0.0
    var fadeIn = 0.0
    var fadeOut = 0.0
    var transition = 0.024
    var manualCrossfade: Bool?
    var crossfadeFrom: UUID?
    var crossfadeWidth: Double?
    var splitGroup: UUID?
    var clipGroup: UUID?
    var mutedSetting: Bool?
    var analyzedRange: AnalyzedClipRange?
    var rateSetting: Double?
    var pitchLockSetting: Bool?
    var stemSelection: [String]?
    var outPreset: ClipOutPreset?
    var outEffectEnabled: Bool?
    var outBeatDivision: ClipOutBeatDivision?
    var outEffectRoute: Set<StemPart>?
    var outEffectStrengthSetting: Double?
    var gainDBSetting: Double?
    var gainPoints: [ClipGainPoint]?
    var panSetting: Double?
    var panPoints: [ClipPanPoint]?
    var rate: Double {
        get { rateSetting.map { $0.isFinite ? min(2, max(0.5, $0)) : 1 } ?? 1 }
        set { rateSetting = newValue.isFinite ? min(2, max(0.5, newValue)) : 1 }
    }
    var preservePitch: Bool {
        get { pitchLockSetting ?? true }
        set { pitchLockSetting = newValue }
    }
    var gainDB: Double {
        get { gainDBSetting.map { $0.isFinite ? min(18, max(-60, $0)) : 0 } ?? 0 }
        set { gainDBSetting = newValue.isFinite ? min(18, max(-60, newValue)) : nil }
    }
    var gainLinear: Double { pow(10, gainDB / 20) }
    var pan: Double {
        get { ClipPanEnvelope.clampedPan(panSetting ?? 0) }
        set {
            let value = ClipPanEnvelope.clampedPan(newValue)
            panSetting = value == 0 ? nil : value
        }
    }
    var muted: Bool {
        get { mutedSetting ?? false }
        set { mutedSetting = newValue ? true : nil }
    }
    var outEffectStrength: Double {
        get { outEffectStrengthSetting.map { $0.isFinite ? min(1, max(0, $0)) : 1 } ?? 1 }
        set { outEffectStrengthSetting = newValue.isFinite && newValue < 1 ? max(0, newValue) : nil }
    }
    var duration: Double { (end - start) / rate }
    var finish: Double { position + duration }
    var audibleStemParts: Set<StemPart> {
        stemSelection.map { Set($0.compactMap(StemPart.init(rawValue:))) } ?? Set(StemPart.allCases)
    }
    var isOutEffectEnabled: Bool { outPreset != nil && outEffectEnabled != false }
    var hasAudibleOutEffect: Bool { !muted && hasRoutedOutEffect }

    private var hasRoutedOutEffect: Bool {
        let audible = audibleStemParts
        guard isOutEffectEnabled, outEffectStrength > 0, !audible.isEmpty else { return false }
        return outEffectRoute.map { !$0.isDisjoint(with: audible) } ?? true
    }
    var requiredStemParts: Set<StemPart> {
        let audible = audibleStemParts
        return audible.count < StemPart.allCases.count || (outEffectRoute != nil && hasRoutedOutEffect) ? audible : []
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, title, start, end, position, fadeIn, fadeOut, transition
        case manualCrossfade, crossfadeFrom, crossfadeWidth, splitGroup, stemSelection, outPreset
        case clipGroup
        case mutedSetting = "muted"
        case analyzedRange
        case outBeatDivision, outEffectRoute, outEffectEnabled
        case outEffectStrengthSetting = "outEffectStrength"
        case rateSetting = "rate"
        case pitchLockSetting = "preservePitch"
        case gainDBSetting = "gainDB"
        case gainPoints
        case panSetting = "pan"
        case panPoints
    }

    func sharesGainEnvelope(with other: TimelineClip) -> Bool {
        if gainPoints == other.gainPoints { return true }
        let points = ClipGainEnvelope.normalized(gainPoints ?? [])
        let otherPoints = ClipGainEnvelope.normalized(other.gainPoints ?? [])
        return points.elementsEqual(otherPoints) { left, right in
            left.time == right.time && left.decibels == right.decibels
        }
    }

    func sharesPanEnvelope(with other: TimelineClip) -> Bool {
        let points = ClipPanEnvelope.normalized(panPoints ?? [])
        let otherPoints = ClipPanEnvelope.normalized(other.panPoints ?? [])
        if points.isEmpty && otherPoints.isEmpty { return pan == other.pan }
        return points.elementsEqual(otherPoints) { left, right in
            left.time == right.time && left.pan == right.pan
        }
    }

    func rejoins(_ right: TimelineClip) -> Bool {
        guard let splitGroup else { return false }
        return splitGroup == right.splitGroup && source == right.source
            && rate == right.rate && preservePitch == right.preservePitch
            && muted == right.muted
            && stemSelection == right.stemSelection
            && outPreset == nil && right.outPreset == nil
            && gainDB == right.gainDB
            && sharesGainEnvelope(with: right)
            && sharesPanEnvelope(with: right)
            && abs(end - right.start) < 0.000_001 && fadeOut == 0
            && right.fadeIn == 0 && right.transition == 0
    }
}

struct EightCountSlice: Identifiable, Sendable {
    let index: Int
    let start: Double
    let end: Double
    let isPartial: Bool
    var id: Int { index }
}

enum ClipSelectionMode {
    case replace, extend, toggle
}

struct TimelineClipPlacement: Identifiable, Sendable {
    let trackID: UUID
    let clip: TimelineClip
    var id: UUID { clip.id }
}

struct TimelineSnapGuide: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case firstBeat, marker, edge, beat
    }

    let time: Double
    let target: Target
}

struct BeatGridRecutTarget: Equatable, Sendable {
    let trackID: UUID
    let trackName: String
    let position: Double
    let clipCount: Int
}

struct CrossfadeWindow: Identifiable, Sendable {
    let outgoingClipID: UUID
    let incomingClipID: UUID
    let outgoingTrackID: UUID
    let incomingTrackID: UUID
    let overlapStart: Double
    let overlapEnd: Double
    let start: Double
    let end: Double
    let isFixed: Bool
    let touchingJoin: Double?

    var id: UUID { incomingClipID }
    var duration: Double { end - start }
    var availableDuration: Double { overlapEnd - overlapStart }
    var usesSourceHandles: Bool { touchingJoin != nil }
}

struct TrackLane: Identifiable, Codable, Sendable {
    var id = UUID()
    var name: String
    var automatic = false
    var muted = false
    var volume = 1.0
    var clips: [TimelineClip] = []
    var effect: TrackEffect?
    private var beatLockSetting: Bool? = nil
    private var soloSetting: Bool?
    private var djMixerSetting: TrackDJMixer?

    var beatLocked: Bool {
        get { beatLockSetting ?? true }
        set { beatLockSetting = newValue }
    }

    var solo: Bool {
        get { soloSetting ?? false }
        set { soloSetting = newValue }
    }

    var djMixer: TrackDJMixer {
        get { djMixerSetting?.normalized ?? TrackDJMixer() }
        set {
            let value = newValue.normalized
            djMixerSetting = value.isNeutral ? nil : value
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, automatic, muted, volume, clips, effect
        case beatLockSetting = "beatLocked"
        case soloSetting = "solo"
        case djMixerSetting = "djMixer"
    }

    init(id: UUID = UUID(), name: String, automatic: Bool = false, muted: Bool = false,
         volume: Double = 1, clips: [TimelineClip] = [], beatLocked: Bool = true, solo: Bool = false,
         effect: TrackEffect? = nil) {
        self.id = id
        self.name = name
        self.automatic = automatic
        self.muted = muted
        self.volume = volume
        self.clips = clips
        self.effect = effect
        self.beatLocked = beatLocked
        self.solo = solo
    }

    func overlap(before index: Int) -> Double {
        guard index > 0, index < clips.count else { return 0 }
        let left = clips[index - 1]
        let right = clips[index]
        guard left.position < right.position, left.finish < right.finish else { return 0 }
        return max(0, left.finish - right.position)
    }

    func plannedOverlap(before index: Int) -> Double {
        guard automatic else { return overlap(before: index) }
        guard index > 0, index < clips.count else { return 0 }
        let left = clips[index - 1]
        let right = clips[index]
        if right.manualCrossfade != true && left.source == right.source
            && (beatLocked || abs(left.end - right.start) < 0.002) { return 0 }
        var availableLeft = left.duration
        var cursor = index - 1
        while cursor > 0 && clips[cursor - 1].rejoins(clips[cursor]) {
            cursor -= 1
            availableLeft += clips[cursor].duration
        }
        var availableRight = right.duration
        cursor = index
        while cursor + 1 < clips.count && clips[cursor].rejoins(clips[cursor + 1]) {
            cursor += 1
            availableRight += clips[cursor].duration
        }
        return min(right.transition, availableLeft / 3, availableRight / 3)
    }

    mutating func reflow() {
        guard automatic else { return }
        for index in clips.indices {
            let start = index > 0 ? clips[index - 1].finish - plannedOverlap(before: index) : 0
            clips[index].position = start
        }
    }
}

struct SessionMarker: Identifiable, Codable, Sendable {
    var id = UUID()
    var time: Double
    var title: String
}

struct TimingWarning: Identifiable, Sendable {
    let outgoingClipID: UUID
    let incomingClipID: UUID
    let time: Double
    let offsetMilliseconds: Double
    var id: UUID { incomingClipID }
}

struct MusicSession: Codable, Sendable {
    var version = 1
    var sources: [SourceMedia] = []
    var tracks = [TrackLane(name: "編舞音軌"), TrackLane(name: "音軌 2", automatic: false)]
    var markers: [SessionMarker] = []
    var masterEffect: MasterEffect?
    var arrangement: ArrangementProject?
    var duration: Double { tracks.flatMap(\.clips).map(\.finish).max() ?? 0 }

    private enum CodingKeys: String, CodingKey { case version, sources, tracks, markers, masterEffect, arrangement }

    init(version: Int = 1, sources: [SourceMedia] = [],
         tracks: [TrackLane] = [TrackLane(name: "編舞音軌"), TrackLane(name: "音軌 2", automatic: false)],
         markers: [SessionMarker] = [], masterEffect: MasterEffect? = nil, arrangement: ArrangementProject? = nil) {
        self.version = version
        self.sources = sources
        self.tracks = tracks
        self.markers = markers
        self.masterEffect = masterEffect
        self.arrangement = arrangement
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        sources = try values.decode([SourceMedia].self, forKey: .sources)
        tracks = try values.decode([TrackLane].self, forKey: .tracks)
        markers = try values.decodeIfPresent([SessionMarker].self, forKey: .markers) ?? []
        masterEffect = try values.decodeIfPresent(MasterEffect.self, forKey: .masterEffect)
        let sourceDurations = Dictionary(sources.map { ($0.id, $0.duration) }, uniquingKeysWith: min)
        arrangement = (try? values.decode(ArrangementProject.self, forKey: .arrangement))?
            .keepingSamples(in: sourceDurations)
    }
}

struct SessionIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class SessionModel: ObservableObject {
    private struct CrossfadePair {
        let outgoing: TimelineClipPlacement
        let incoming: TimelineClipPlacement

        func window(width: Double?, fixed: Bool, outgoingSourceEnd: Double? = nil) -> CrossfadeWindow? {
            let left = outgoing.clip
            let right = incoming.clip
            let start = max(left.position, right.position)
            let end = min(left.finish, right.finish)
            guard start.isFinite, end.isFinite, start >= 0,
                  left.position <= right.position, left.finish <= right.finish + 0.000_001 else { return nil }
            if let width, !width.isFinite || width < 0 { return nil }

            if end - start > 0.000_001 {
                let overlap = end - start
                let effective = min(width ?? overlap, overlap)
                let centeredStart = start + (overlap - effective) / 2
                return CrossfadeWindow(outgoingClipID: left.id, incomingClipID: right.id,
                                       outgoingTrackID: outgoing.trackID, incomingTrackID: incoming.trackID,
                                       overlapStart: start, overlapEnd: end, start: centeredStart,
                                       end: centeredStart + effective, isFixed: fixed, touchingJoin: nil)
            }

            guard abs(left.finish - right.position) <= 0.000_001,
                  let outgoingSourceEnd, outgoingSourceEnd.isFinite else { return nil }
            let join = right.position
            let before = max(0, min(right.start / right.rate, join - left.position))
            let after = max(0, min((outgoingSourceEnd - left.end) / left.rate, right.duration))
            let capacity = before + after
            guard capacity > 0.000_001 else { return nil }
            let effective = min(width ?? capacity, capacity)
            let beforeUsed = min(before, max(effective / 2, effective - after))
            return CrossfadeWindow(outgoingClipID: left.id, incomingClipID: right.id,
                                   outgoingTrackID: outgoing.trackID, incomingTrackID: incoming.trackID,
                                   overlapStart: join - before, overlapEnd: join + after, start: join - beforeUsed,
                                   end: join + effective - beforeUsed, isFixed: fixed, touchingJoin: join)
        }
    }

    private struct ImportQueue {
        let seedTimeline: Bool
        var files: [URL] = []
        var paths: Set<String> = []
        var next = 0
    }

    private struct ClipboardClip {
        let laneOffset: Int
        let clip: TimelineClip
    }

    private struct HistoryEntry {
        var project: MusicSession
        let affectsAudio: Bool
        let label: String
        let selection: Set<UUID>
        let primary: UUID?
        let track: UUID?
        let source: UUID?
    }

    private struct ClipAudioPart {
        let stem: StemPart?
        let audio: SongAudio
    }

    @Published private(set) var session = MusicSession()
    @Published var sourceID: UUID?
    @Published var trackID: UUID?
    @Published private(set) var clipID: UUID?
    @Published private(set) var selectedClipIDs: Set<UUID> = []
    @Published var beatSnap = true
    @Published private(set) var file: URL?
    @Published private(set) var recentSessions: [URL] =
        (UserDefaults.standard.stringArray(forKey: "beatblocks.recentSessions") ?? []).map { URL(fileURLWithPath: $0) }
    @Published private(set) var dirty = false
    @Published private(set) var busy: String?
    @Published var exportOptionsPresented = false
    @Published private(set) var exportFormatForOptions: SessionExportFormat = .wav
    @Published private(set) var stemProgress: StemPreparationProgress?
    @Published private(set) var status = "匯入一首歌來開始"
    @Published var error: String?
    @Published var playhead = 0.0
    @Published private(set) var playing = false
    @Published private(set) var previewingSource = false
    @Published private(set) var outputLevels: [Float] = [-60, -60]
    @Published private(set) var trackOutputLevels: [UUID: [Float]] = [:]
    @Published private var clipboard: [ClipboardClip] = []
    @Published private var redoHistory: [HistoryEntry] = []

    private var audio: [UUID: SongAudio] = [:]
    private var stemAudio: [String: SongAudio] = [:]
    private var player: AVAudioPlayer?
    private var transportRevision = UInt64(0)
    private var previewURL: URL?
    private var sourceAuditionRate = 1.0
    private var sourceAuditionCache: (sourceID: UUID, path: String, settings: SourceAuditionSettings, url: URL)?
    private var previewTrackLevels: [UUID: TrackLevelEnvelope] = [:]
    private var renderedTimelineDuration: Double?
    private var cacheMatchesSession = false
    private var history: [HistoryEntry] = []
    private var importQueue: ImportQueue?

    var selectedSource: SourceMedia? { session.sources.first { $0.id == sourceID } }
    var selectedTrack: TrackLane? { session.tracks.first { $0.id == trackID } }
    var selectedClip: TimelineClip? { session.tracks.flatMap(\.clips).first { $0.id == clipID } }
    var selectedClips: [TimelineClip] { session.tracks.flatMap(\.clips).filter { selectedClipIDs.contains($0.id) } }
    var sourcePreviewElapsed: Double? { previewingSource ? player.map { $0.currentTime * sourceAuditionRate } : nil }
    var playbackDuration: Double {
        if cacheMatchesSession, let renderedTimelineDuration { return renderedTimelineDuration }
        let hasSolo = session.tracks.contains(where: \.solo)
        var end = session.duration
        for track in session.tracks where !track.muted && track.volume > 0 && (!hasSolo || track.solo) {
            for clip in track.clips where clip.hasAudibleOutEffect {
                if let effect = clipOutEffect(clip, cutoff: clip.finish) {
                    end = max(end, effect.cutoff + effect.tailDuration)
                }
            }
        }
        return end
    }
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }
    var historyLabels: [String] { history.map(\.label) }
    var canPaste: Bool {
        !clipboard.isEmpty && clipboard.allSatisfy { $0.laneOffset < session.tracks.count && media($0.clip.source) != nil }
    }
    var crossfadeSelectionWindow: CrossfadeWindow? {
        selectedFadePair().flatMap { fadeWindow(for: $0, width: nil, fixed: false) }
    }
    var canCrossfadeSelection: Bool { crossfadeSelectionWindow != nil }
    var canFadeSelectedEdges: Bool {
        guard let pair = selectedFadePair() else { return false }
        return pair.outgoing.clip.finish - pair.incoming.clip.position <= 0.000_001
            && fadeWindow(for: pair, width: nil, fixed: false) == nil
    }

    func media(_ id: UUID) -> SourceMedia? { session.sources.first { $0.id == id } }
    func sourceAudio(_ id: UUID) -> SongAudio? { audio[id] }

    func hasStems(for clip: TimelineClip) -> Bool {
        guard let paths = media(clip.source)?.stemPaths else { return false }
        return StemPart.allCases.allSatisfy { part in
            guard let path = paths[part.rawValue], path.hasPrefix("/") else { return false }
            return stemAudio[path] != nil || FileManager.default.isReadableFile(atPath: path)
        }
    }

    func activeStems(for clip: TimelineClip) -> Set<StemPart> {
        clip.audibleStemParts
    }

    func prepareStems(for clipID: UUID) {
        prepareStemAssets(for: clipID, applying: nil)
    }

    func toggleStem(_ part: StemPart, on clipID: UUID) {
        guard busy == nil, let clip = timelineClip(clipID) else { return }
        var selected = activeStems(for: clip)
        if !selected.insert(part).inserted { selected.remove(part) }
        selectStems(selected, on: clip)
    }

    func isolateStem(_ part: StemPart, on clipID: UUID) {
        guard busy == nil, let clip = timelineClip(clipID) else { return }
        selectStems([part], on: clip)
    }

    func restoreOriginalStems(on clipID: UUID) {
        updateStemSelection(nil, on: clipID)
    }

    private func availableStems(_ parts: Set<StemPart>, for sourceID: UUID) -> Bool {
        if parts.isEmpty { return true }
        guard let paths = media(sourceID)?.stemPaths else { return false }
        return parts.allSatisfy { part in paths[part.rawValue].flatMap { stemAudio[$0] } != nil }
    }

    private func selectStems(_ parts: Set<StemPart>, on clip: TimelineClip) {
        if parts == Set(StemPart.allCases) {
            restoreOriginalStems(on: clip.id)
        } else if availableStems(parts, for: clip.source) {
            updateStemSelection(parts.map(\.rawValue).sorted(), on: clip.id)
        } else {
            prepareStemAssets(for: clip.id, applying: parts.map(\.rawValue).sorted())
        }
    }

    private func updateStemSelection(_ selection: [String]?, on clipID: UUID) {
        guard busy == nil,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }),
              session.tracks[lane].clips[index].stemSelection != selection else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: selection == nil ? "還原片段原始音軌" : "調整片段分軌") {
            $0.tracks[lane].clips[index].stemSelection = selection
        }
        if prepareRequiredStems(for: clipID) { return }
        if let resumeTime, resumeTime < playbackDuration {
            seek(resumeTime)
            play()
        }
    }

    @discardableResult
    private func prepareRequiredStems(for clipID: UUID, onReady: (() -> Void)? = nil) -> Bool {
        guard let clip = timelineClip(clipID), !availableStems(clip.requiredStemParts, for: clip.source) else { return false }
        prepareStemAssets(for: clipID, applying: nil, recordPreparation: false, onReady: onReady)
        return true
    }

    private func prepareStemAssets(for clipID: UUID, applying selection: [String]?,
                                   recordPreparation: Bool = true, onReady: (() -> Void)? = nil) {
        guard busy == nil, let clip = timelineClip(clipID), let source = media(clip.source),
              let original = audio[source.id] else { return }
        if availableStems(Set(StemPart.allCases), for: clip.source) {
            if let selection { updateStemSelection(selection, on: clipID) }
            status = "「\(source.label)」的分軌已就緒"
            onReady?()
            return
        }

        let sourceName = source.label
        let sourceID = source.id
        let initial = StemIsolationProgress(stage: source.stemPaths == nil ? .reading : .loadingCached)
        stemProgress = StemPreparationProgress(sourceID: sourceID, sourceName: sourceName, update: initial)
        let report: @Sendable (StemIsolationProgress) async -> Void = { [weak self] update in
            await self?.updateStemProgress(sourceID: sourceID, sourceName: sourceName, update: update)
        }
        error = nil
        busy = "正在準備「\(sourceName)」的人聲、旋律、低音與鼓"
        Task {
            var prepared = false
            defer {
                stemProgress = nil
                busy = nil
                if prepared { onReady?() }
            }
            do {
                let all = Set(StemPart.allCases)
                let (paths, decoded) = try await Task.detached(priority: .userInitiated) {
                    if let stored = source.stemPaths,
                       let decoded = try? Self.readStemAssets(stored, parts: all, matching: original) {
                        return (stored, decoded)
                    }
                    let result = try await StemIsolationService.separate(sourceURL: URL(fileURLWithPath: source.path),
                                                                         progress: report)
                    await report(StemIsolationProgress(stage: .validating))
                    let paths = result.reduce(into: [String: String]()) { $0[$1.key.rawValue] = $1.value.path }
                    return (paths, try Self.readStemAssets(paths, parts: all, matching: original))
                }.value

                guard let sourceIndex = session.sources.firstIndex(where: { $0.id == source.id }),
                      let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
                      let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }) else { return }
                stemAudio.merge(decoded) { _, refreshed in refreshed }
                let before = session.tracks[lane].clips[index].stemSelection
                if session.sources[sourceIndex].stemPaths != paths || selection.map({ before != $0 }) == true {
                    let alreadyAudible = session.tracks.flatMap(\.clips).contains {
                        $0.source == source.id && !$0.requiredStemParts.isEmpty
                    }
                    let affectsAudio = selection != nil || alreadyAudible
                    if recordPreparation {
                        remember(selection == nil ? "準備分軌" : "套用片段分軌", project: session, affectsAudio: affectsAudio)
                    }
                    var project = session
                    project.sources[sourceIndex].stemPaths = paths
                    if let selection { project.tracks[lane].clips[index].stemSelection = selection }
                    session = project
                    markChanged(affectsAudio: affectsAudio)
                }
                status = "「\(sourceName)」的四個分軌已就緒"
                prepared = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func updateStemProgress(sourceID: UUID, sourceName: String, update: StemIsolationProgress) {
        guard stemProgress?.sourceID == sourceID else { return }
        let current = StemPreparationProgress(sourceID: sourceID, sourceName: sourceName, update: update)
        if stemProgress != current { stemProgress = current }
    }

    private nonisolated static func readStemAssets(_ paths: [String: String], parts: Set<StemPart>,
                                                  matching original: SongAudio) throws -> [String: SongAudio] {
        var loaded: [String: SongAudio] = [:]
        for part in StemPart.allCases where parts.contains(part) {
            guard let path = paths[part.rawValue], path.hasPrefix("/"), !path.isEmpty,
                  FileManager.default.isReadableFile(atPath: path) else {
                throw SessionIssue(message: "找不到已分離的音軌。請重新準備分軌，或還原原始音軌。")
            }
            let stem = try AudioIO.load(URL(fileURLWithPath: path))
            let tolerance = max(1 / original.sampleRate, 1 / stem.sampleRate)
            guard abs(stem.duration - original.duration) <= tolerance + 0.000_000_001 else {
                throw SessionIssue(message: "分離音軌長度與原始音檔不一致。請重新準備分軌。")
            }
            loaded[path] = stem
        }
        return loaded
    }

    func beatGridCheck(for sourceID: UUID) -> BeatGridCheck? {
        guard let source = media(sourceID), let bpm = source.bpm,
              let diagnostics = source.beatGridDiagnostics else { return nil }
        return diagnostics.check(bpm: bpm, firstBeat: source.firstBeat)
    }

    func timingWarnings(in track: TrackLane) -> [TimingWarning] {
        guard track.clips.count > 1 else { return [] }
        return zip(track.clips, track.clips.dropFirst()).compactMap { left, right in
            guard left.source == right.source, abs(left.rate - right.rate) < 0.000_001,
                  right.position - left.finish <= 0.25,
                  right.position >= left.position, let bpm = media(right.source)?.bpm,
                  bpm.isFinite, bpm > 0 else { return nil }
            let beat = 60 / (bpm * right.rate)
            let difference = (right.position - right.start / right.rate) - (left.position - left.start / left.rate)
            let phaseChange = difference - (difference / beat).rounded() * beat
            guard phaseChange.isFinite, abs(phaseChange) > 0.030 + 0.000_001 else { return nil }
            return TimingWarning(outgoingClipID: left.id, incomingClipID: right.id,
                                 time: right.position, offsetMilliseconds: phaseChange * 1_000)
        }
    }

    @discardableResult
    func dropSongs(_ urls: [URL], on track: UUID, at seconds: Double?, snapTolerance: Double = 0.080) -> Bool {
        guard busy == nil, session.tracks.contains(where: { $0.id == track }),
              seconds?.isFinite != false else { return false }
        var paths: Set<String> = []
        let files = urls.filter(\.isFileURL).map(canonicalAudioURL).filter {
            $0.pathExtension.lowercased() != "beatblocks" && paths.insert($0.path).inserted
        }
        guard !files.isEmpty else { return false }

        busy = "正在讀取音檔"
        error = nil
        stop()
        Task { await processSongDrop(files, on: track, at: seconds, snapTolerance: snapTolerance) }
        return true
    }

    private func processSongDrop(_ files: [URL], on track: UUID, at seconds: Double?, snapTolerance: Double) async {
        defer { busy = nil }
        let startsEmpty = session.tracks.allSatisfy { $0.clips.isEmpty }
        var nextPosition = startsEmpty ? 0 : seconds
        var successful = 0
        var failures: [String] = []
        for (index, url) in files.enumerated() {
            let label = url.deletingPathExtension().lastPathComponent
            let progress = "（\(index + 1)/\(files.count)）"
            busy = "正在讀取 \(label)\(progress)"
            do {
                let known = session.sources.first { canonicalAudioURL(URL(fileURLWithPath: $0.path)) == url }
                let (loaded, source) = try await loadWholeSong(url, known: known)
                let (whole, laneIndex) = try placeWholeSong(source, audio: loaded, on: track, at: nextPosition,
                    snap: successful == 0 && !startsEmpty, isNewSource: known == nil, snapTolerance: snapTolerance)
                nextPosition = whole.finish
                successful += 1
                busy = "正在分析 \(label) 的拍點與段落\(progress)"

                if known == nil {
                    let analyzed = await analyzeWholeSong(source, audio: loaded, url: url)
                    replaceWholeSong(whole, with: analyzed, on: laneIndex)
                } else {
                    await Task.yield()
                    replaceWholeSong(whole, with: phraseAlignedSource(source), on: laneIndex)
                }
            } catch {
                failures.append("\(url.lastPathComponent)（\(error.localizedDescription)）")
            }
        }

        if failures.isEmpty {
            status = "已將 \(successful) 首音樂分段放入音軌"
        } else {
            status = successful == 0 ? "音樂放置失敗" : "已放入 \(successful) 首音樂，\(failures.count) 首失敗"
            var details = failures.prefix(4).joined(separator: "\n")
            if failures.count > 4 { details += "\n另有 \(failures.count - 4) 首無法放入。" }
            error = "以下音檔無法放入。\n\(details)"
        }
    }

    private func wholeSongClip(_ source: SourceMedia) -> TimelineClip {
        TimelineClip(source: source.id, title: source.label, start: 0, end: source.duration)
    }

    private func loadWholeSong(_ url: URL, known: SourceMedia? = nil) async throws -> (SongAudio, SourceMedia) {
        if let known, let cached = audio[known.id] { return (cached, known) }
        let (loaded, overview) = try await Task.detached(priority: .userInitiated) {
            let song = try AudioIO.load(url)
            return (song, known == nil ? Self.quickOverview(song) : [])
        }.value
        let source = known ?? SourceMedia(path: url.path, duration: loaded.duration, bpm: nil,
            firstBeat: 0, segments: [SourceSegment(title: "全曲", start: 0, end: loaded.duration)],
            waveform: overview)
        return (loaded, source)
    }

    private func placeWholeSong(_ source: SourceMedia, audio loaded: SongAudio, on track: UUID,
                                at seconds: Double?, snap: Bool, isNewSource: Bool = true,
                                snapTolerance: Double = 0.080) throws -> (TimelineClip, Int) {
        let clip = wholeSongClip(source)
        guard let laneIndex = session.tracks.firstIndex(where: { $0.id == track }),
              let destination = placement(clip, on: track, at: seconds, snap: snap, snapTolerance: snapTolerance),
              let whole = destination.lane.clips.first(where: { $0.id == clip.id }) else {
            throw SessionIssue(message: "無法將整首音樂放入音軌。")
        }
        var project = session
        if isNewSource { project.sources.append(source) }
        project.tracks[laneIndex] = destination.lane
        remember("放入整首歌・\(source.label)", project: session)
        audio[source.id] = loaded
        session = project
        sourceID = source.id
        select(whole.id, track: track)
        markChanged()
        return (whole, laneIndex)
    }

    private func analyzeWholeSong(_ source: SourceMedia, audio loaded: SongAudio, url: URL) async -> SourceMedia {
        let analysis = await Task.detached(priority: .userInitiated) {
            SongAnalyzer.analyze(loaded, cueTimes: AudioIO.cueTimes(url))
        }.value
        var analyzed = source
        analyzed.bpm = analysis.bpm
        analyzed.firstBeat = analysis.firstBeat
        analyzed.beatGridDiagnostics = analysis.beatGridDiagnostics
        analyzed.segments = analysis.sections.map {
            SourceSegment(title: $0.title, start: $0.start, end: $0.end)
        }
        if !analysis.waveform.isEmpty { analyzed.waveform = analysis.waveform }
        return analyzed
    }

    private func phraseAlignedSource(_ source: SourceMedia) -> SourceMedia {
        let existing = source.segments
        let structural = existing.map { SectionSuggestion(title: $0.title, start: $0.start, end: $0.end) }
        let phrases = SongAnalyzer.phraseAlignedSections(structural, duration: source.duration,
                                                        bpm: source.bpm, firstBeat: source.firstBeat)
        var aligned = source
        aligned.segments = phrases.map { phrase in
            existing.first { $0.title == phrase.title && $0.start == phrase.start && $0.end == phrase.end }
                ?? SourceSegment(title: phrase.title, start: phrase.start, end: phrase.end)
        }
        return aligned
    }

    private nonisolated static func quickOverview(_ song: SongAudio) -> [Float] {
        guard let frames = song.channels.first?.count, frames > 0 else { return [] }
        let bins = min(frames, 720)
        return (0..<bins).map { index in
            let start = index * frames / bins
            let end = (index + 1) * frames / bins
            let strideSize = max(1, (end - start) / 64)
            var peak: Float = 0
            for channel in song.channels {
                for frame in stride(from: start, to: end, by: strideSize) {
                    let value = channel[frame]
                    if value.isFinite { peak = max(peak, abs(value)) }
                }
            }
            return min(1, peak)
        }
    }

    private func replaceWholeSong(_ whole: TimelineClip, with analyzed: SourceMedia, on laneIndex: Int) {
        guard let sourceIndex = session.sources.firstIndex(where: { $0.id == analyzed.id }),
              let clipIndex = session.tracks[laneIndex].clips.firstIndex(where: { $0.id == whole.id }) else { return }
        var source = analyzed
        source.segments = coveringSections(source.segments, duration: whole.end)
        var complete = session
        complete.sources[sourceIndex] = source
        remember("分析並分段・\(source.label)", project: complete)
        let clips = analyzedTimelineClips(from: whole, sections: source.segments)
        complete.tracks[laneIndex].clips.replaceSubrange(clipIndex...clipIndex, with: clips)
        if !complete.tracks[laneIndex].automatic {
            complete.tracks[laneIndex].clips.sort { $0.position < $1.position }
        }
        session = complete
        markChanged()
    }

    private func analyzedTimelineClips(from whole: TimelineClip, sections: [SourceSegment]) -> [TimelineClip] {
        sections.enumerated().map { index, section in
            var part = whole
            if index > 0 {
                part.id = UUID()
                part.fadeIn = 0
                part.transition = 0
                part.manualCrossfade = nil
                part.crossfadeFrom = nil
                part.crossfadeWidth = nil
            }
            if index + 1 < sections.count {
                part.fadeOut = 0
                part.outPreset = nil
                part.outEffectEnabled = nil
                part.outBeatDivision = nil
                part.outEffectRoute = nil
                part.outEffectStrengthSetting = nil
            }
            part.title = section.title
            part.start = section.start
            part.end = section.end
            part.position = whole.position + (section.start - whole.start) / whole.rate
            part.splitGroup = sections.count > 1 ? whole.id : nil
            part.analyzedRange = AnalyzedClipRange(section)
            return part
        }
    }

    private func coveringSections(_ sections: [SourceSegment], duration: Double) -> [SourceSegment] {
        let valid = sections.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var result: [SourceSegment] = []
        var covered = 0.0
        for section in valid {
            let start = max(covered, section.start)
            let end = min(duration, section.end)
            guard end > start else { continue }
            if start - covered > 0.010 {
                result.append(SourceSegment(title: "段落", start: covered, end: start))
                covered = start
            }
            var part = section
            part.start = covered
            part.end = end
            result.append(part)
            covered = end
        }
        if result.isEmpty { return [SourceSegment(title: "全曲", start: 0, end: duration)] }
        if duration - covered > 0.010 {
            result.append(SourceSegment(title: "尾段", start: covered, end: duration))
        } else {
            result[result.count - 1].end = duration
        }
        return result
    }

    func chooseSource() {
        chooseSource(seedTimeline: true)
    }

    func chooseSource(seedTimeline: Bool) {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importSources(panel.urls, seedTimeline: seedTimeline)
    }

    func importSource(_ url: URL) {
        importSources([url])
    }

    func importSources(_ urls: [URL], seedTimeline: Bool = true) {
        guard busy == nil || importQueue != nil else { return }
        var queue = importQueue ?? ImportQueue(seedTimeline: seedTimeline)
        let previousCount = queue.files.count
        let known = session.sources.reduce(into: [String: UUID]()) { result, source in
            let path = canonicalAudioURL(URL(fileURLWithPath: source.path)).path
            result[path] = source.id
        }

        var existing: UUID?
        for url in urls where url.isFileURL {
            let file = canonicalAudioURL(url)
            if let id = known[file.path] {
                existing = existing ?? id
            } else if queue.paths.insert(file.path).inserted {
                queue.files.append(file)
            }
        }

        guard queue.files.count > previousCount else {
            if importQueue == nil, let existing { sourceID = existing }
            return
        }
        let needsWorker = importQueue == nil
        importQueue = queue
        busy = importProgress(queue)
        guard needsWorker else { return }
        error = nil
        stop()
        Task { await processImportQueue() }
    }

    private func canonicalAudioURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func importProgress(_ queue: ImportQueue) -> String {
        let name = queue.files[queue.next].deletingPathExtension().lastPathComponent
        return "正在分析 \(name)（\(queue.next + 1)/\(queue.files.count)）"
    }

    private func processImportQueue() async {
        defer {
            importQueue = nil
            busy = nil
        }
        var successes = 0
        var singleSummary = ""
        var failures: [String] = []
        while let queue = importQueue, queue.next < queue.files.count {
            let url = queue.files[queue.next]
            busy = importProgress(queue)
            do {
                let source: SourceMedia
                if queue.seedTimeline, session.sources.isEmpty, session.tracks.allSatisfy({ $0.clips.isEmpty }),
                   let firstTrack = session.tracks.first {
                    let name = url.deletingPathExtension().lastPathComponent
                    busy = "正在讀取 \(name)（\(queue.next + 1)/\(queue.files.count)）"
                    let (loaded, wholeSource) = try await loadWholeSong(url)
                    let (whole, laneIndex) = try placeWholeSong(wholeSource, audio: loaded, on: firstTrack.id,
                                                               at: nil, snap: false)
                    busy = importProgress(importQueue ?? queue)
                    let analyzed = await analyzeWholeSong(wholeSource, audio: loaded, url: url)
                    replaceWholeSong(whole, with: analyzed, on: laneIndex)
                    source = media(analyzed.id) ?? analyzed
                } else {
                    source = try await importLibrarySong(url)
                    if successes == 0 { sourceID = source.id }
                    trackID = trackID ?? session.tracks.first?.id
                }
                successes += 1
                singleSummary = "已分析 \(source.label)・\(source.segments.count) 段"
            } catch {
                failures.append("\(url.lastPathComponent)（\(error.localizedDescription)）")
            }
            importQueue?.next += 1
        }

        if failures.isEmpty {
            status = successes == 1 ? singleSummary : "已匯入 \(successes) 首音樂"
            return
        }
        status = successes == 0 ? "\(failures.count) 首音樂匯入失敗"
            : "已匯入 \(successes) 首音樂，\(failures.count) 首失敗"
        var details = failures.prefix(4).joined(separator: "\n")
        if failures.count > 4 { details += "\n另有 \(failures.count - 4) 首匯入失敗。" }
        error = "以下音檔無法匯入。\n\(details)"
    }

    private func importLibrarySong(_ url: URL) async throws -> SourceMedia {
        let (loaded, analysis) = try await Task.detached(priority: .userInitiated) {
            let loaded = try AudioIO.load(url)
            return (loaded, SongAnalyzer.analyze(loaded, cueTimes: AudioIO.cueTimes(url)))
        }.value
        let segments = analysis.sections.compactMap { part -> SourceSegment? in
            let start = max(part.start, 0)
            let end = min(part.end, loaded.duration)
            guard end - start > 0.01 else { return nil }
            return SourceSegment(title: part.title, start: start, end: end)
        }
        let source = SourceMedia(path: url.path, duration: loaded.duration, bpm: analysis.bpm,
            firstBeat: analysis.firstBeat, beatGridDiagnostics: analysis.beatGridDiagnostics,
            segments: segments.isEmpty
              ? [SourceSegment(title: "全曲", start: 0, end: loaded.duration)] : segments,
            waveform: analysis.waveform)
        audio[source.id] = loaded
        session.sources.append(source)
        // Library-only imports remain available when undoing timeline edits.
        for index in history.indices { history[index].project.sources.append(source) }
        markChanged(affectsAudio: false)
        return source
    }

    func addTrack() { insertTrack(at: session.tracks.count) }

    func addTrack(below id: UUID) {
        guard let index = session.tracks.firstIndex(where: { $0.id == id }) else { return }
        insertTrack(at: index + 1)
    }

    private func insertTrack(at index: Int) {
        change(label: "新增音軌", affectsAudio: false) { project in
            let names = Set(project.tracks.map(\.name))
            var number = project.tracks.count + 1
            while names.contains("音軌 \(number)") { number += 1 }
            let track = TrackLane(name: "音軌 \(number)", automatic: false)
            project.tracks.insert(track, at: index)
            assignSelection([], primary: nil, track: track.id)
        }
    }

    func canMoveTrack(_ id: UUID, by offset: Int) -> Bool {
        guard offset == -1 || offset == 1,
              let index = session.tracks.firstIndex(where: { $0.id == id }) else { return false }
        return session.tracks.indices.contains(index + offset)
    }

    func moveTrack(_ id: UUID, by offset: Int) {
        guard canMoveTrack(id, by: offset),
              let index = session.tracks.firstIndex(where: { $0.id == id }) else { return }
        change(label: "移動音軌", affectsAudio: false) { project in
            project.tracks.swapAt(index, index + offset)
        }
    }

    func renameTrack(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = session.tracks.firstIndex(where: { $0.id == id }),
              session.tracks[index].name != name else { return }
        change(label: "重新命名音軌", affectsAudio: false) { $0.tracks[index].name = name }
    }

    func selectTrackClips(_ id: UUID) {
        guard busy == nil, let track = session.tracks.first(where: { $0.id == id }) else { return }
        guard let first = track.clips.first else {
            select(nil, track: id)
            return
        }
        selectClips(Set(track.clips.map(\.id)), primary: first.id)
    }

    func removeTrack(_ id: UUID) {
        guard session.tracks.count > 1,
              let index = session.tracks.firstIndex(where: { $0.id == id }) else { return }
        let removing = session.tracks[index]
        let removed = Set(removing.clips.map(\.id))
        let affectedGroups = Set(removing.clips.compactMap(\.clipGroup))
        change(label: "刪除音軌") { project in
            project.tracks.remove(at: index)
            let survivors = project.tracks.flatMap(\.clips)
            let grouped = Dictionary(grouping: survivors.compactMap(\.clipGroup), by: { $0 })
            let danglingGroups = affectedGroups.filter { (grouped[$0]?.count ?? 0) < 2 }
            for lane in project.tracks.indices {
                for clip in project.tracks[lane].clips.indices {
                    if let group = project.tracks[lane].clips[clip].clipGroup, danglingGroups.contains(group) {
                        project.tracks[lane].clips[clip].clipGroup = nil
                    }
                    if let from = project.tracks[lane].clips[clip].crossfadeFrom, removed.contains(from) {
                        project.tracks[lane].clips[clip].crossfadeFrom = nil
                        project.tracks[lane].clips[clip].crossfadeWidth = nil
                        project.tracks[lane].clips[clip].manualCrossfade = nil
                    }
                }
            }
            let keep = selectedClipIDs.subtracting(removed)
            let primary = clipID.flatMap { keep.contains($0) ? $0 : nil } ?? survivors.first { keep.contains($0.id) }?.id
            let primaryTrack = project.tracks.first { lane in lane.clips.contains { $0.id == primary } }?.id
            let fallback = project.tracks[min(index, project.tracks.count - 1)].id
            assignSelection(keep, primary: primary, track: primaryTrack ?? (trackID == id ? fallback : trackID ?? fallback))
        }
    }

    func editTrack(_ id: UUID, _ edit: (inout TrackLane) -> Void) {
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        var auditionChanged = false
        change(label: "調整音軌") { project in
            guard let i = project.tracks.firstIndex(where: { $0.id == id }) else { return }
            let before = project.tracks[i]
            edit(&project.tracks[i])
            if !before.automatic && project.tracks[i].automatic {
                project.tracks[i].clips.sort { $0.position < $1.position }
            }
            let after = project.tracks[i]
            auditionChanged = before.muted != after.muted || before.solo != after.solo
            if before.automatic != after.automatic || before.beatLocked != after.beatLocked || before.clips != after.clips {
                project.tracks[i].reflow()
            }
        }
        if auditionChanged { resumeTimeline(at: resumeTime) }
    }

    func setBeatLock(on trackID: UUID, enabled: Bool) {
        guard let index = session.tracks.firstIndex(where: { $0.id == trackID }),
              session.tracks[index].beatLocked != enabled else { return }
        let affectsAudio = session.tracks[index].automatic
        change(label: enabled ? "啟用拍點鎖定" : "關閉拍點鎖定", affectsAudio: affectsAudio) { project in
            project.tracks[index].beatLocked = enabled
            project.tracks[index].reflow()
        }
    }

    func resizeCrossfade(on trackID: UUID, incoming clipID: UUID, seconds: Double) {
        guard let window = crossfadePreview(on: trackID, incoming: clipID, seconds: seconds) else { return }
        applyCrossfade(window)
    }

    func crossfadePreview(on trackID: UUID, incoming clipID: UUID, seconds: Double) -> CrossfadeWindow? {
        guard let track = session.tracks.first(where: { $0.id == trackID }),
              let index = track.clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let locations = timelinePlacements()
        if let fixed = fixedCrossfade(for: track.clips[index], in: track.id, locations: locations),
           let left = locations[fixed.outgoingClipID], let right = locations[clipID] {
            return fadeWindow(for: CrossfadePair(outgoing: left, incoming: right), width: seconds, fixed: true)
        }
        return adjacentCrossfadePair(in: track, before: index).flatMap { fadeWindow(for: $0, width: seconds, fixed: true) }
    }

    func crossfadeWindows(in track: TrackLane) -> [CrossfadeWindow] {
        let locations = timelinePlacements()
        return track.clips.indices.compactMap { index in
            if let fixed = fixedCrossfade(for: track.clips[index], in: track.id, locations: locations) {
                return fixed.duration > 0.000_001 ? fixed : nil
            }
            return defaultCrossfadePair(in: track, before: index)?.window(width: nil, fixed: false)
        }
    }

    func crossfadeSelection(seconds: Double) {
        guard busy == nil, seconds.isFinite, seconds >= 0 else { return }
        guard let pair = selectedFadePair(), let window = fadeWindow(for: pair, width: seconds, fixed: true) else {
            status = "交叉淡化需要重疊的片段，或貼齊且保有可用原音的片段"
            return
        }
        applyCrossfade(window)
    }

    func fadeSelectedEdges(seconds: Double) {
        guard busy == nil, seconds.isFinite, seconds >= 0, canFadeSelectedEdges,
              let pair = selectedFadePair() else { return }
        let left = pair.outgoing.clip
        let right = pair.incoming.clip
        let fadeOut = min(left.duration, seconds)
        let fadeIn = min(right.duration, seconds)
        guard left.fadeOut != fadeOut || right.fadeIn != fadeIn else { return }
        change(label: "調整選取片段的邊緣淡化") { project in
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices {
                    switch project.tracks[lane].clips[index].id {
                    case left.id: project.tracks[lane].clips[index].fadeOut = fadeOut
                    case right.id: project.tracks[lane].clips[index].fadeIn = fadeIn
                    default: break
                    }
                }
            }
        }
        status = "已套用片段邊緣淡化，保留原本間隔"
    }

    private func applyCrossfade(_ window: CrossfadeWindow) {
        guard busy == nil, let lane = session.tracks.firstIndex(where: { $0.id == window.incomingTrackID }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == window.incomingClipID }) else { return }
        let before = session.tracks[lane].clips[index]
        if before.crossfadeFrom == window.outgoingClipID, let width = before.crossfadeWidth,
           abs(width - window.duration) < 0.000_001 { return }
        change(label: "調整交叉淡化") { project in
            project.tracks[lane].clips[index].crossfadeFrom = window.outgoingClipID
            project.tracks[lane].clips[index].crossfadeWidth = window.duration
        }
        status = "已調整交叉淡化為 \(Int((window.duration * 1_000).rounded())) 毫秒"
    }

    private func timelinePlacements() -> [UUID: TimelineClipPlacement] {
        var locations: [UUID: TimelineClipPlacement] = [:]
        for track in session.tracks {
            for clip in track.clips { locations[clip.id] = TimelineClipPlacement(trackID: track.id, clip: clip) }
        }
        return locations
    }

    private func selectedFadePair() -> CrossfadePair? {
        guard selectedClipIDs.count == 2 else { return nil }
        var placements: [TimelineClipPlacement] = []
        for track in session.tracks {
            let matches = track.clips.indices.filter { selectedClipIDs.contains(track.clips[$0].id) }
            if matches.count == 2, matches[1] != matches[0] + 1 { return nil }
            placements.append(contentsOf: matches.map { TimelineClipPlacement(trackID: track.id, clip: track.clips[$0]) })
        }
        guard placements.count == 2, placements.allSatisfy({ $0.clip.duration > 0.000_001 }) else { return nil }
        placements.sort {
            if $0.clip.position == $1.clip.position { return $0.clip.finish < $1.clip.finish }
            return $0.clip.position < $1.clip.position
        }
        return CrossfadePair(outgoing: placements[0], incoming: placements[1])
    }

    private func defaultCrossfadePair(in track: TrackLane, before index: Int) -> CrossfadePair? {
        guard track.overlap(before: index) > 0.000_001 else { return nil }
        return adjacentCrossfadePair(in: track, before: index)
    }

    private func adjacentCrossfadePair(in track: TrackLane, before index: Int) -> CrossfadePair? {
        guard index > 0, index < track.clips.count else { return nil }
        return CrossfadePair(outgoing: TimelineClipPlacement(trackID: track.id, clip: track.clips[index - 1]),
                             incoming: TimelineClipPlacement(trackID: track.id, clip: track.clips[index]))
    }

    private func fadeWindow(for pair: CrossfadePair, width: Double?, fixed: Bool) -> CrossfadeWindow? {
        let outgoingID = pair.outgoing.clip.source
        let sourceEnd = media(outgoingID).map { source in min(source.duration, audio[outgoingID]?.duration ?? source.duration) }
        return pair.window(width: width, fixed: fixed, outgoingSourceEnd: sourceEnd)
    }

    private func fixedCrossfade(for clip: TimelineClip, in track: UUID,
                                locations: [UUID: TimelineClipPlacement]) -> CrossfadeWindow? {
        guard let width = clip.crossfadeWidth, let from = clip.crossfadeFrom, from != clip.id,
              let outgoing = locations[from] else { return nil }
        let pair = CrossfadePair(outgoing: outgoing, incoming: TimelineClipPlacement(trackID: track, clip: clip))
        return fadeWindow(for: pair, width: width, fixed: true)
    }

    func select(_ clip: UUID?, track: UUID, mode: ClipSelectionMode = .replace) {
        guard let clip else {
            if mode == .replace { assignSelection([], primary: nil, track: track) }
            return
        }
        selectClips([clip], mode: mode, primary: clip)
    }

    func selectClips(_ ids: Set<UUID>, mode: ClipSelectionMode = .replace, primary: UUID? = nil) {
        let placements = session.tracks.flatMap { track in
            track.clips.map { TimelineClipPlacement(trackID: track.id, clip: $0) }
        }
        let requested = expandClipGroups(ids)
        let selected: Set<UUID>
        switch mode {
        case .replace: selected = requested
        case .extend: selected = selectedClipIDs.union(requested)
        case .toggle: selected = selectedClipIDs.symmetricDifference(requested)
        }
        let anchor = [primary, clipID].compactMap { $0 }.first(where: selected.contains)
        let placement = placements.first { $0.id == anchor } ?? placements.first { selected.contains($0.id) }
        assignSelection(selected, primary: placement?.id, track: placement?.trackID ?? trackID)
    }

    func groupedClipIDs(containing id: UUID) -> Set<UUID> { expandClipGroups([id]) }

    func expandClipGroups(_ ids: Set<UUID>) -> Set<UUID> {
        let clips = session.tracks.lazy.flatMap(\.clips)
        let groups = Set(clips.filter { ids.contains($0.id) }.compactMap(\.clipGroup))
        return Set(clips.compactMap { clip in
            if ids.contains(clip.id) || clip.clipGroup.map(groups.contains) == true { return clip.id }
            return nil
        })
    }

    var canGroupSelectedClips: Bool {
        let clips = selectedClips
        guard clips.count > 1 else { return false }
        return clips[0].clipGroup == nil || clips.contains { $0.clipGroup != clips[0].clipGroup }
    }

    var canUngroupSelectedClips: Bool { selectedClips.contains { $0.clipGroup != nil } }

    func groupSelectedClips() {
        guard busy == nil, canGroupSelectedClips else { return }
        let ids = expandClipGroups(selectedClipIDs)
        let group = UUID()
        change(label: "群組片段", affectsAudio: false) { project in
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices where ids.contains(project.tracks[lane].clips[index].id) {
                    project.tracks[lane].clips[index].clipGroup = group
                }
            }
            assignSelection(ids, primary: clipID, track: trackID)
        }
        status = "已群組 \(ids.count) 個片段"
    }

    func ungroupSelectedClips() {
        guard busy == nil else { return }
        let groups = Set(selectedClips.compactMap(\.clipGroup))
        guard !groups.isEmpty else { return }
        change(label: "解除片段群組", affectsAudio: false) { project in
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices {
                    if let group = project.tracks[lane].clips[index].clipGroup, groups.contains(group) {
                        project.tracks[lane].clips[index].clipGroup = nil
                    }
                }
            }
        }
        status = "已解除所選片段的群組"
    }

    private func assignSelection(_ ids: Set<UUID>, primary: UUID?, track: UUID?) {
        selectedClipIDs = ids
        clipID = primary
        trackID = track
    }

    func add(_ segmentID: UUID, to track: UUID? = nil, at seconds: Double? = nil, snapTolerance: Double = 0.080) {
        guard let clip = sourceClip(segmentID),
              let track = track ?? trackID ?? session.tracks.first?.id else { return }
        insert(clip, on: track, at: seconds, snapTolerance: snapTolerance)
    }

    func move(_ id: UUID, to track: UUID, at seconds: Double, snapTolerance: Double = 0.080) {
        let placements = movePreview(id, to: track, at: seconds, snapTolerance: snapTolerance)
        guard let anchor = placements.first(where: { $0.id == id }) else { return }
        let movingIDs = Set(placements.map(\.id))
        let changed = placements.contains { placed in
            !session.tracks.contains { lane in
                lane.id == placed.trackID && lane.clips.contains {
                    $0.id == placed.id && $0.position == placed.clip.position
                }
            }
        }
        guard changed else {
            assignSelection(movingIDs, primary: id, track: anchor.trackID)
            return
        }
        change(label: movingIDs.count == 1 ? "移動片段" : "移動多個片段") { project in
            for index in project.tracks.indices {
                let incoming = placements.filter { $0.trackID == project.tracks[index].id }.map(\.clip)
                let removesClip = project.tracks[index].clips.contains { movingIDs.contains($0.id) }
                guard removesClip || !incoming.isEmpty else { continue }
                project.tracks[index].automatic = false
                project.tracks[index].clips.removeAll { movingIDs.contains($0.id) }
                project.tracks[index].clips.append(contentsOf: incoming)
                project.tracks[index].clips.sort { $0.position < $1.position }
            }
            assignSelection(movingIDs, primary: id, track: anchor.trackID)
        }
    }

    func movePreview(_ id: UUID, to track: UUID, at seconds: Double, snapTolerance: Double = 0.080)
        -> [TimelineClipPlacement] {
        movePreviewWithSnap(id, to: track, at: seconds, snapTolerance: snapTolerance).placements
    }

    func movePreviewWithSnap(_ id: UUID, to track: UUID, at seconds: Double, snapTolerance: Double)
        -> (placements: [TimelineClipPlacement], guide: TimelineSnapGuide?) {
        guard seconds.isFinite, let anchor = timelineClip(id),
              let origin = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let target = session.tracks.firstIndex(where: { $0.id == track }) else { return ([], nil) }
        let ids = expandClipGroups(selectedClipIDs.contains(id) ? selectedClipIDs : [id])
        let group = session.tracks.enumerated().flatMap { index, lane in
            lane.clips.filter { ids.contains($0.id) }.map { (lane: index, clip: $0) }
        }
        guard let firstLane = group.first?.lane, let lastLane = group.last?.lane,
              let earliest = group.map(\.clip.position).min(), let latest = group.map(\.clip.position).max() else { return ([], nil) }
        let laneShift = min(session.tracks.count - 1 - lastLane, max(-firstLane, target - origin))
        let anchorLane = session.tracks[origin + laneShift]
        let snap = snapped(seconds, for: anchor, lane: anchorLane, excluding: ids, moving: group.map(\.clip),
                           tolerance: snapTolerance)
        let requestedShift = snap.position - anchor.position
        let shift = min(3600 - latest, max(-earliest, requestedShift))
        let placements = group.map { instance in
            var clip = instance.clip
            clip.position += shift
            return TimelineClipPlacement(trackID: session.tracks[instance.lane + laneShift].id, clip: clip)
        }
        return (placements, shift == requestedShift ? snap.guide : nil)
    }

    func dropPreview(_ id: UUID, isSource: Bool, track: UUID, at seconds: Double,
                     snapTolerance: Double = 0.080) -> TimelineClip? {
        if !isSource {
            return movePreview(id, to: track, at: seconds, snapTolerance: snapTolerance).first { $0.id == id }?.clip
        }
        return segmentDropPreview(id, track: track, at: seconds, snapTolerance: snapTolerance)?.clip
    }

    func segmentDropPreview(_ id: UUID, track: UUID, at seconds: Double, snapTolerance: Double)
        -> (clip: TimelineClip, guide: TimelineSnapGuide?)? {
        guard let clip = sourceClip(id) else { return nil }
        return insertionPreview(clip, track: track, at: seconds, snap: true, snapTolerance: snapTolerance)
    }

    func songDropPreview(_ sourceID: UUID, track: UUID, at seconds: Double, snapTolerance: Double)
        -> (clip: TimelineClip, guide: TimelineSnapGuide?)? {
        guard let source = media(sourceID) else { return nil }
        let startsEmpty = session.tracks.allSatisfy { $0.clips.isEmpty }
        return insertionPreview(wholeSongClip(source), track: track, at: startsEmpty ? 0 : seconds,
                                snap: !startsEmpty, snapTolerance: snapTolerance)
    }

    private func insertionPreview(_ clip: TimelineClip, track: UUID, at seconds: Double, snap: Bool,
                                  snapTolerance: Double) -> (clip: TimelineClip, guide: TimelineSnapGuide?)? {
        guard let destination = placement(clip, on: track, at: seconds, snap: snap, snapTolerance: snapTolerance),
              let placed = destination.lane.clips.first(where: { $0.id == clip.id }) else { return nil }
        return (placed, destination.guide)
    }

    private func sourceClip(_ id: UUID) -> TimelineClip? {
        for source in session.sources {
            if let segment = source.segments.first(where: { $0.id == id }) {
                return TimelineClip(source: source.id, title: segment.title, start: segment.start, end: segment.end)
            }
        }
        return nil
    }

    private func timelineClip(_ id: UUID) -> TimelineClip? {
        session.tracks.lazy.flatMap(\.clips).first { $0.id == id }
    }

    private func insert(_ item: TimelineClip, on track: UUID, at seconds: Double?, snapTolerance: Double = 0.080) {
        guard let index = session.tracks.firstIndex(where: { $0.id == track }),
              let destination = placement(item, on: track, at: seconds, snap: true, snapTolerance: snapTolerance)
        else { return }
        change(label: "加入片段") { project in
            project.tracks[index] = destination.lane
            assignSelection([item.id], primary: item.id, track: track)
        }
    }

    private func placement(_ item: TimelineClip, on track: UUID, at seconds: Double?, snap: Bool,
                           snapTolerance: Double) -> (lane: TrackLane, guide: TimelineSnapGuide?)? {
        guard var lane = session.tracks.first(where: { $0.id == track }), seconds?.isFinite != false else { return nil }
        var clip = item
        var guide: TimelineSnapGuide?
        if seconds != nil { lane.automatic = false }
        if lane.automatic {
            lane.clips.append(clip)
            lane.reflow()
        } else {
            if snap, let seconds {
                let placement = snapped(seconds, for: item, lane: lane, tolerance: snapTolerance)
                clip.position = placement.position
                guide = placement.guide
            } else {
                clip.position = seconds.map(boundedPosition) ?? lane.clips.map(\.finish).max() ?? 0
            }
            lane.clips.append(clip)
            lane.clips.sort { $0.position < $1.position }
        }
        return (lane, guide)
    }

    private func boundedPosition(_ seconds: Double) -> Double { max(0, min(seconds, 3600)) }

    private func snapped(_ seconds: Double, for item: TimelineClip, lane: TrackLane, excluding: Set<UUID> = [],
                         moving: [TimelineClip] = [], tolerance: Double)
        -> (position: Double, guide: TimelineSnapGuide?) {
        let target = boundedPosition(seconds)
        guard beatSnap, target > 0, tolerance.isFinite, tolerance > 0 else { return (target, nil) }
        let source = media(item.source)
        let bpm = source?.bpm
        let beat = bpm.map { 60 / ($0 * item.rate) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let sameSource: (TimelineClip) -> Bool = {
            $0.id != item.id && !excluding.contains($0.id) && $0.source == item.source
                && abs($0.rate - item.rate) < 0.000_001
        }
        let reference: TimelineClip? = lane.beatLocked
            ? lane.clips.first(where: sameSource) ?? session.tracks.lazy
                .filter { $0.id != lane.id }.flatMap(\.clips).first(where: sameSource)
            : nil
        let calibratedPhase = source.flatMap { media -> Double? in
            guard media.bpm != nil, media.firstBeat.isFinite else { return nil }
            if let reference { return reference.position + (item.start - reference.start) / item.rate }
            return (item.start - media.firstBeat) / item.rate
        }
        let origin = calibratedPhase ?? 0

        func nearestBeat(to time: Double, interval: Double) -> Double {
            origin + ((time - origin) / interval).rounded() * interval
        }

        let threshold = min(0.45, tolerance)
        var best: (position: Double, guide: TimelineSnapGuide)?
        var bestScore = Double.infinity
        func consider(_ time: Double, offset: Double, kind: TimelineSnapGuide.Target) {
            let candidate = time - offset
            let distance = abs(candidate - target)
            guard (0...3600).contains(candidate), distance <= threshold else { return }
            if reference != nil, let beat,
               abs(nearestBeat(to: candidate, interval: beat) - candidate) > min(0.001, threshold) { return }

            let score = kind == .firstBeat ? distance * 0.76 : distance
            guard score < bestScore || (score == bestScore && kind == .firstBeat && best?.guide.target != .firstBeat)
            else { return }
            best = (candidate, TimelineSnapGuide(time: time, target: kind))
            bestScore = score
        }
        let movingClips = moving.isEmpty ? [item] : moving
        let edgeOffsets = movingClips.flatMap { [$0.position - item.position, $0.finish - item.position] }
        let beatOffsets = movingClips.compactMap(firstBeatTime).map { $0 - item.position }
        for marker in session.markers {
            for offset in edgeOffsets { consider(marker.time, offset: offset, kind: .marker) }
        }
        for lane in session.tracks {
            for clip in lane.clips where clip.id != item.id && !excluding.contains(clip.id) {
                for offset in edgeOffsets {
                    consider(clip.position, offset: offset, kind: .edge)
                    consider(clip.finish, offset: offset, kind: .edge)
                }
                if !beatOffsets.isEmpty, let firstBeat = firstBeatTime(in: clip) {
                    for offset in beatOffsets { consider(firstBeat, offset: offset, kind: .firstBeat) }
                }
            }
        }
        if let best { return (best.position, best.guide) }
        guard let beat else { return (target, nil) }
        let analyzed = item.analyzedRange?.matches(item) ?? (source?.segments.contains { segment in
            AnalyzedClipRange(segment).matches(item)
        } == true)
        let interval = lane.beatLocked && analyzed ? beat * 8 : beat
        let position = nearestBeat(to: target, interval: interval)
        guard (0...3600).contains(position), abs(position - target) <= min(threshold, beat * 0.2)
        else { return (target, nil) }
        let alignedBeat = firstBeatTime(in: item).map { position + ($0 - item.position) } ?? position
        return (position, TimelineSnapGuide(time: alignedBeat, target: .beat))
    }

    func toggleSnap() { beatSnap.toggle() }

    func firstBeatTime(in clip: TimelineClip) -> Double? {
        if let downbeat = firstDownbeat(in: clip) {
            return clip.position + (downbeat - clip.start) / clip.rate
        }
        // A short excision can contain a beat without containing a bar's downbeat.
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0,
              source.firstBeat.isFinite, source.firstBeat >= 0, source.firstBeat < source.duration else { return nil }
        let interval = 60 / bpm
        let beat = source.firstBeat + max(0, ceil((clip.start - source.firstBeat - 0.000_000_001) / interval)) * interval
        guard beat < clip.end - 0.000_000_001 else { return nil }
        return clip.position + (max(clip.start, beat) - clip.start) / clip.rate
    }

    func updateBeatGrid(_ sourceID: UUID, bpm: Double, firstBeat: Double) {
        guard busy == nil, let index = session.sources.firstIndex(where: { $0.id == sourceID }) else { return }
        let source = session.sources[index]
        guard validateBeatGrid(bpm: bpm, firstBeat: firstBeat, duration: source.duration) else { return }
        guard source.bpm != bpm || source.firstBeat != firstBeat || source.beatGridCalibrated != true else { return }
        change(label: "校正拍速與第一拍", affectsAudio: false) { project in
            project.sources[index].bpm = bpm
            project.sources[index].firstBeat = firstBeat
            project.sources[index].beatGridCalibrated = true
        }
        status = "已校正 \(source.label) 的拍點"
    }

    func reanalyzeSource(_ sourceID: UUID, bpm: Double, firstBeat: Double) {
        analyzeSource(sourceID, bpm: bpm, firstBeat: firstBeat, recut: nil)
    }

    func recutTarget(for sourceID: UUID, at clipID: UUID? = nil) -> BeatGridRecutTarget? {
        recutPlan(for: sourceID, at: clipID)?.target
    }

    func reanalyzeAndRecut(_ sourceID: UUID, at clipID: UUID? = nil) {
        guard let source = media(sourceID), let bpm = source.bpm else { return }
        reanalyzeAndRecut(sourceID, bpm: bpm, firstBeat: source.firstBeat, at: clipID)
    }

    func reanalyzeAndRecut(_ sourceID: UUID, bpm: Double, firstBeat: Double, at clipID: UUID? = nil) {
        guard busy == nil else { return }
        guard let recut = recutPlan(for: sourceID, at: clipID) else {
            error = "請選取時間軸上的整首歌，或選取仍連續完整的自動分析段落。"
            return
        }
        analyzeSource(sourceID, bpm: bpm, firstBeat: firstBeat, recut: recut)
    }

    func canRestoreUncut(_ sourceID: UUID, at clipID: UUID) -> Bool {
        guard let plan = recutPlan(for: sourceID, at: clipID) else { return false }
        return plan.originalClips.count > 1 && !plan.needsOriginalAnalysis
    }

    func restoreUncut(_ sourceID: UUID, at clipID: UUID) {
        guard busy == nil, let source = media(sourceID), let plan = recutPlan(for: sourceID, at: clipID),
              plan.originalClips.count > 1, !plan.needsOriginalAnalysis else { return }
        var whole = plan.whole
        whole.title = source.label
        whole.splitGroup = nil
        whole.analyzedRange = nil
        var project = session
        do {
            try replaceAnalyzedClips(plan, with: [whole], in: &project)
            change(label: "還原成整首") { $0 = project }
            assignSelection(groupedClipIDs(containing: whole.id), primary: whole.id, track: plan.target.trackID)
            status = "已還原成整首・\(source.label)"
        } catch { self.error = error.localizedDescription }
    }

    private struct BeatGridRecutPlan: Sendable {
        let target: BeatGridRecutTarget
        let originalClips: [TimelineClip]
        let whole: TimelineClip
        let needsOriginalAnalysis: Bool
    }

    private func recutPlan(for sourceID: UUID, at clipID: UUID? = nil) -> BeatGridRecutPlan? {
        guard let source = media(sourceID) else { return nil }
        if let clipID {
            guard let lane = session.tracks.first(where: { $0.clips.contains(where: { $0.id == clipID }) }),
                  let index = lane.clips.firstIndex(where: { $0.id == clipID && $0.source == sourceID }) else { return nil }
            return recutPlan(for: source, in: lane, at: index)
        }
        if let selected = selectedClip, selected.source == sourceID,
           let lane = session.tracks.first(where: { $0.clips.contains(where: { $0.id == selected.id }) }),
           let index = lane.clips.firstIndex(where: { $0.id == selected.id }) {
            guard let plan = recutPlan(for: source, in: lane, at: index) else { return nil }
            let included = Set(plan.originalClips.map(\.id))
            guard selectedClips.filter({ $0.source == sourceID }).allSatisfy({ included.contains($0.id) }) else {
                return nil
            }
            return plan
        }

        let possible = session.tracks.flatMap { lane in
            lane.clips.indices.compactMap { index -> BeatGridRecutPlan? in
                let clip = lane.clips[index]
                guard clip.source == sourceID, abs(clip.start) < 0.000_001 else { return nil }
                return recutPlan(for: source, in: lane, at: index)
            }
        }
        let inCurrentTrack = possible.filter { $0.target.trackID == trackID }
        if inCurrentTrack.count == 1 { return inCurrentTrack.first }
        return possible.count == 1 ? possible.first : nil
    }

    private func recutPlan(for source: SourceMedia, in track: TrackLane, at index: Int) -> BeatGridRecutPlan? {
        let tolerance = 0.000_001
        let group = track.clips[index].splitGroup
        var lower = index
        var upper = index
        if let group {
            while lower > 0, track.clips[lower - 1].splitGroup == group { lower -= 1 }
            while upper + 1 < track.clips.count, track.clips[upper + 1].splitGroup == group { upper += 1 }
        }
        let clips = Array(track.clips[lower...upper])
        guard let first = clips.first, let last = clips.last,
              source.duration.isFinite, source.duration > 0,
              first.source == source.id, abs(first.start) < tolerance,
              abs(last.end - source.duration) < tolerance, first.position >= 0 else { return nil }

        let ids = Set(clips.map(\.id))
        // Same-lane overlaps can depend on the original clip boundary even without a fixed crossfade.
        guard !track.clips.contains(where: {
            !ids.contains($0.id) && $0.position < last.finish - tolerance && $0.finish > first.position + tolerance
        }) else { return nil }
        let allClips = session.tracks.lazy.flatMap(\.clips)
        guard !allClips.contains(where: { clip in
            if let linkedSource = clip.crossfadeFrom, ids.contains(linkedSource) { return true }
            return group != nil && clip.splitGroup == group && !ids.contains(clip.id)
        }) else { return nil }
        for clip in clips {
            let expected = first.position + (clip.start - first.start) / first.rate
            guard clip.source == first.source, clip.end > clip.start,
                  abs(clip.position - expected) < tolerance, clip.rate == first.rate,
                  clip.preservePitch == first.preservePitch, clip.gainDB == first.gainDB,
                  clip.sharesGainEnvelope(with: first),
                  clip.sharesPanEnvelope(with: first),
                  clip.clipGroup == first.clipGroup, clip.muted == first.muted,
                  clip.stemSelection == first.stemSelection, clip.crossfadeFrom == nil,
                  clip.crossfadeWidth == nil, clip.manualCrossfade != true else { return nil }
        }
        for (left, right) in zip(clips, clips.dropFirst()) {
            guard abs(left.end - right.start) < tolerance,
                  left.fadeOut == 0, right.fadeIn == 0, right.transition == 0,
                  left.outPreset == nil, left.outBeatDivision == nil, left.outEffectRoute == nil,
                  left.outEffectStrengthSetting == nil else { return nil }
        }

        let documented = clips.contains { $0.analyzedRange != nil }
        if documented, !clips.allSatisfy({ $0.analyzedRange?.matches($0) == true }) { return nil }
        let previous = coveringSections(source.segments, duration: source.duration)
        let needsOriginalAnalysis = !documented && clips.count > 1 && !recutClips(clips, match: previous)
        var whole = first
        whole.start = 0
        whole.end = source.duration
        whole.fadeOut = last.fadeOut
        whole.outPreset = last.outPreset
        whole.outEffectEnabled = last.outEffectEnabled
        whole.outBeatDivision = last.outBeatDivision
        whole.outEffectRoute = last.outEffectRoute
        whole.outEffectStrengthSetting = last.outEffectStrengthSetting
        let target = BeatGridRecutTarget(trackID: track.id, trackName: track.name,
                                       position: first.position, clipCount: clips.count)
        return BeatGridRecutPlan(target: target, originalClips: clips, whole: whole,
                                needsOriginalAnalysis: needsOriginalAnalysis)
    }

    private func recutClips(_ clips: [TimelineClip], match sections: [SourceSegment]) -> Bool {
        clips.count == sections.count && zip(clips, sections).allSatisfy { clip, section in
            AnalyzedClipRange(section).matches(clip)
        }
    }

    private func analyzeSource(_ sourceID: UUID, bpm: Double, firstBeat: Double, recut: BeatGridRecutPlan?) {
        guard busy == nil, let source = media(sourceID),
              validateBeatGrid(bpm: bpm, firstBeat: firstBeat, duration: source.duration) else { return }
        let cached = audio[sourceID]
        let url = URL(fileURLWithPath: source.path)
        let grid = BeatGridOverride(bpm: bpm, firstBeat: firstBeat)
        error = nil
        busy = recut == nil ? "正在依校正的拍點重新分析 \(source.label)" : "正在重新分析並切割 \(source.label)"
        Task {
            defer { busy = nil }
            do {
                let (decoded, result, originalSections) = try await Task.detached(priority: .userInitiated) {
                    let decoded = try cached ?? AudioIO.load(url)
                    guard firstBeat < decoded.duration, abs(decoded.duration - source.duration) <= 0.002 else {
                        throw SessionIssue(message: "原始音檔長度已變動，請重新匯入後再分析。")
                    }
                    let cues = AudioIO.cueTimes(url)
                    let original = recut?.needsOriginalAnalysis == true
                        ? SongAnalyzer.analyze(decoded, cueTimes: cues, quantizeSectionLengths: false).sections : nil
                    let result = SongAnalyzer.analyze(decoded, cueTimes: cues, beatGridOverride: grid)
                    return (decoded, result, original)
                }.value
                guard let index = session.sources.firstIndex(where: { $0.id == sourceID }) else { return }
                var revised = session.sources[index]
                revised.bpm = grid.bpm
                revised.firstBeat = grid.firstBeat
                revised.beatGridCalibrated = true
                revised.beatGridDiagnostics = result.beatGridDiagnostics
                revised.segments = sectionsForTimeline(result.sections, duration: revised.duration)

                var project = session
                project.sources[index] = revised
                var recutCount = 0
                if let recut {
                    if let originalSections, !recutClips(recut.originalClips, match: sectionsForTimeline(
                        originalSections, duration: revised.duration
                    )) {
                        throw SessionIssue(message: "這組段落和當時的自動分段不同，請保留原有剪輯，或放入一個完整原曲再切割。")
                    }
                    let cuts = sectionsWithFirstBeat(revised.segments, firstBeat: firstBeat,
                                                    sampleRate: decoded.sampleRate)
                    try recutTrack(recut, sections: cuts, in: &project)
                    recutCount = cuts.count
                }
                remember(recut == nil ? "依校正的拍點重新分析" : "重新分析並切割・\(source.label)",
                         project: session, affectsAudio: recut != nil)
                audio[sourceID] = decoded
                session = project
                if let recut {
                    assignSelection(groupedClipIDs(containing: recut.whole.id),
                                    primary: recut.whole.id, track: recut.target.trackID)
                    status = "已在「\(recut.target.trackName)」重新切割 \(source.label)・\(recutCount) 段"
                } else {
                    status = "已依校正的拍點重新分析 \(source.label)・\(revised.segments.count) 段"
                }
                markChanged(affectsAudio: recut != nil)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func sectionsForTimeline(_ sections: [SectionSuggestion], duration: Double) -> [SourceSegment] {
        coveringSections(sections.map { SourceSegment(title: $0.title, start: $0.start, end: $0.end) },
                         duration: duration)
    }

    private func sectionsWithFirstBeat(_ sections: [SourceSegment], firstBeat: Double,
                                       sampleRate: Double) -> [SourceSegment] {
        guard let duration = sections.last?.end else { return sections }
        let beatFrame = (firstBeat * sampleRate).rounded()
        guard beatFrame > 0, beatFrame < (duration * sampleRate).rounded() else { return sections }

        var result = sections
        // Use the entered time without creating a second cut on an existing sample boundary.
        if let boundary = sections.indices.dropFirst().first(where: {
            (sections[$0].start * sampleRate).rounded() == beatFrame
        }) {
            result[boundary - 1].end = firstBeat
            result[boundary].start = firstBeat
        } else if let index = sections.firstIndex(where: { $0.start < firstBeat && firstBeat < $0.end }) {
            let section = sections[index]
            result[index].end = firstBeat
            result.insert(SourceSegment(title: section.title, start: firstBeat, end: section.end), at: index + 1)
        }
        return result
    }

    private func recutTrack(_ plan: BeatGridRecutPlan, sections: [SourceSegment], in project: inout MusicSession) throws {
        let cuts = analyzedTimelineClips(from: plan.whole, sections: sections)
        guard let first = cuts.first, let last = cuts.last,
              first.fadeIn <= first.duration, last.fadeOut <= last.duration else {
            throw SessionIssue(message: "目前的淡入或淡出比新的首段或尾段長，請先調整淡化。")
        }
        try replaceAnalyzedClips(plan, with: cuts, in: &project)
    }

    private func replaceAnalyzedClips(_ plan: BeatGridRecutPlan, with cuts: [TimelineClip],
                                      in project: inout MusicSession) throws {
        guard let laneIndex = project.tracks.firstIndex(where: { $0.id == plan.target.trackID }),
              let lower = project.tracks[laneIndex].clips.firstIndex(where: { $0.id == plan.whole.id }) else {
            throw SessionIssue(message: "找不到要重新切割的時間軸片段。")
        }
        let upper = lower + plan.originalClips.count
        let existing = project.tracks[laneIndex].clips
        guard upper <= existing.count, existing[lower..<upper].elementsEqual(plan.originalClips) else {
            throw SessionIssue(message: "這組時間軸片段已變更，請重新選取片段。")
        }
        project.tracks[laneIndex].clips.replaceSubrange(lower..<upper, with: cuts)
    }

    private func validateBeatGrid(bpm: Double, firstBeat: Double, duration: Double) -> Bool {
        guard bpm.isFinite, (20...400).contains(bpm), firstBeat.isFinite,
              firstBeat >= 0, firstBeat < duration else {
            error = "請輸入 20 到 400 的 BPM，並將第一拍設在音檔長度內。"
            return false
        }
        return true
    }

    func sourceTimeAtPlayhead(for sourceID: UUID) -> Double? {
        let time = currentTimelineTime
        guard time.isFinite else { return nil }
        if let clip = selectedClip, clip.source == sourceID, clip.position <= time, time <= clip.finish {
            return min(clip.end, clip.start + (time - clip.position) * clip.rate)
        }
        let matches = session.tracks.flatMap(\.clips).filter {
            $0.source == sourceID && $0.position <= time && time < $0.finish
        }
        guard matches.count == 1, let clip = matches.first else { return nil }
        return min(clip.end, clip.start + (time - clip.position) * clip.rate)
    }

    func seekShortcutEndpoint(forward: Bool, sourceMode: Bool) -> Double? {
        if sourceMode {
            guard let source = selectedSource, source.duration.isFinite, source.duration > 0 else { return nil }
            return forward ? source.duration : 0
        }
        guard session.duration > 0 || !session.markers.isEmpty else { return nil }
        let lastMarker = session.markers.lazy.map(\.time).filter { $0.isFinite && $0 >= 0 }.max() ?? 0
        let playbackEnd = playbackDuration
        return forward ? boundedPosition(max(playbackEnd.isFinite ? playbackEnd : 0, lastMarker)) : 0
    }

    func seekShortcutBoundary(forward: Bool, markersOnly: Bool, sourceMode: Bool,
                              sourcePosition: Double? = nil) -> Double? {
        guard let end = seekShortcutEndpoint(forward: true, sourceMode: sourceMode) else { return nil }
        let cursor: Double
        var targets: [Double]
        if sourceMode {
            guard let source = selectedSource else { return nil }
            cursor = sourcePosition ?? sourcePreviewElapsed ?? 0
            targets = (source.sourceMarkers ?? []).map(\.time)
            if !markersOnly { targets += source.segments.flatMap { [$0.start, $0.end] } }
        } else {
            cursor = currentTimelineTime
            targets = session.markers.map(\.time)
            for clip in session.tracks.flatMap(\.clips) {
                let sourceMarkers = media(clip.source)?.sourceMarkers ?? []
                targets += sourceMarkers.compactMap { marker in
                    guard marker.time >= clip.start, marker.time < clip.end else { return nil }
                    return clip.position + (marker.time - clip.start) / clip.rate
                }
                if !markersOnly { targets += [clip.position, clip.finish] }
            }
        }
        guard cursor.isFinite else { return nil }
        if !markersOnly { targets += [0, end] }
        let valid = targets.lazy.filter { $0.isFinite && (0...end).contains($0) }
        let tolerance = 0.000_001
        return forward ? valid.filter { $0 > cursor + tolerance }.min()
            : valid.filter { $0 < cursor - tolerance }.max()
    }

    func djCueTime(_ slot: Int, for sourceID: UUID) -> Double? {
        guard (0...4).contains(slot), let source = media(sourceID), source.duration.isFinite,
              let cues = source.djCueTimes, cues.indices.contains(slot),
              let time = cues[slot], time.isFinite, time >= 0, time <= source.duration else { return nil }
        return time
    }

    func setDJCueTime(_ seconds: Double?, slot: Int, for sourceID: UUID) {
        guard busy == nil, (0...4).contains(slot),
              let index = session.sources.firstIndex(where: { $0.id == sourceID }) else { return }
        let source = session.sources[index]
        if let seconds, !source.duration.isFinite || !seconds.isFinite || seconds < 0 || seconds > source.duration { return }
        var cues = Array((source.djCueTimes ?? []).prefix(5))
        cues += Array(repeating: nil, count: 5 - cues.count)
        guard cues[slot] != seconds else { return }
        cues[slot] = seconds
        let savedCues = cues.contains { $0 != nil } ? cues : nil
        change(label: seconds == nil ? "清除 DJ Cue 點" : "設定 DJ Cue 點", affectsAudio: false) {
            $0.sources[index].djCueTimes = savedCues
        }
    }

    func addMarker() {
        guard busy == nil else { return }
        let currentTime = currentTimelineTime
        guard currentTime.isFinite else { return }
        if selectedClipIDs.count == 1, let clip = selectedClip, clip.position <= currentTime, currentTime <= clip.finish {
            let sourceTime = min(clip.end, clip.start + (currentTime - clip.position) * clip.rate)
            addSourceMarker(clip.source, at: sourceTime)
        } else {
            addSessionMarker()
        }
    }

    func addSessionMarker() {
        guard busy == nil else { return }
        let currentTime = currentTimelineTime
        guard currentTime.isFinite else { return }
        let time = boundedPosition(currentTime)
        guard let markers = insertingMarker(at: time, into: session.markers) else { return }
        change(label: "加入 Session 標記", affectsAudio: false) { $0.markers = markers }
    }

    func addSourceMarker(_ sourceID: UUID, at seconds: Double) {
        guard busy == nil, seconds.isFinite,
              let index = session.sources.firstIndex(where: { $0.id == sourceID }) else { return }
        let source = session.sources[index]
        let time = max(0, min(source.duration, seconds))
        guard let markers = insertingMarker(at: time, into: source.sourceMarkers ?? []) else { return }
        change(label: "加入原曲標記", affectsAudio: false) { $0.sources[index].sourceMarkers = markers }
    }

    func removeSourceMarker(_ id: UUID, from sourceID: UUID) {
        guard let index = session.sources.firstIndex(where: { $0.id == sourceID }),
              let before = session.sources[index].sourceMarkers,
              before.contains(where: { $0.id == id }) else { return }
        let markers = before.filter { $0.id != id }
        change(label: "移除原曲標記", affectsAudio: false) {
            $0.sources[index].sourceMarkers = markers.isEmpty ? nil : markers
        }
    }

    private var currentTimelineTime: Double {
        playing && !previewingSource ? player?.currentTime ?? playhead : playhead
    }

    private func insertingMarker(at time: Double, into current: [SessionMarker]) -> [SessionMarker]? {
        guard !current.contains(where: { abs($0.time - time) < 0.001 }) else { return nil }
        let titles = Set(current.map(\.title))
        var number = 1
        while titles.contains("標記 \(number)") { number += 1 }
        return (current + [SessionMarker(time: time, title: "標記 \(number)")]).sorted { $0.time < $1.time }
    }

    func removeMarker(_ id: UUID) {
        guard session.markers.contains(where: { $0.id == id }) else { return }
        change(label: "移除標記", affectsAudio: false) { $0.markers.removeAll { $0.id == id } }
    }

    func copyClip() {
        guard busy == nil, captureSelection() else { return }
        status = "已複製 \(clipboard.count) 個片段"
    }

    func cutClip() {
        guard busy == nil, captureSelection() else { return }
        removeSelectedClip(label: "剪下片段")
        status = "已剪下 \(clipboard.count) 個片段"
    }

    private func captureSelection() -> Bool {
        let selected = expandClipGroups(selectedClipIDs)
        let locations = session.tracks.enumerated().flatMap { index, track in
            track.clips.filter { selected.contains($0.id) }.map { (index, $0) }
        }
        guard let firstLane = locations.first?.0 else { return false }
        clipboard = locations.map { ClipboardClip(laneOffset: $0.0 - firstLane, clip: $0.1) }
        return true
    }

    func pasteClip() {
        guard busy == nil, canPaste, playhead.isFinite,
              let earliest = clipboard.map(\.clip.position).min(), let latest = clipboard.map(\.clip.position).max(),
              let lastOffset = clipboard.map(\.laneOffset).max() else { return }
        let requestedLane = session.tracks.firstIndex { $0.id == trackID } ?? 0
        let firstLane = min(requestedLane, session.tracks.count - 1 - lastOffset)
        let shift = min(3600 - latest, max(-earliest, playhead - earliest))
        var splitGroups: [UUID: UUID] = [:]
        var clipGroups: [UUID: UUID] = [:]
        let copiedIDs = Dictionary(uniqueKeysWithValues: clipboard.map { ($0.clip.id, UUID()) })
        var ids: Set<UUID> = []
        var anchor: UUID?
        change(label: "貼上片段") { project in
            var changed: Set<Int> = []
            for item in clipboard {
                let index = firstLane + item.laneOffset
                var clip = item.clip
                clip.id = copiedIDs[item.clip.id] ?? UUID()
                clip.crossfadeFrom = clip.crossfadeFrom.flatMap { copiedIDs[$0] }
                if clip.crossfadeFrom == nil { clip.crossfadeWidth = nil }
                clip.position += shift
                if let group = clip.splitGroup {
                    let copy = splitGroups[group] ?? UUID()
                    splitGroups[group] = copy
                    clip.splitGroup = copy
                }
                if let group = clip.clipGroup {
                    let copy = clipGroups[group] ?? UUID()
                    clipGroups[group] = copy
                    clip.clipGroup = copy
                }
                anchor = anchor ?? clip.id
                ids.insert(clip.id)
                project.tracks[index].automatic = false
                project.tracks[index].clips.append(clip)
                changed.insert(index)
            }
            for index in changed { project.tracks[index].clips.sort { $0.position < $1.position } }
            assignSelection(ids, primary: anchor, track: project.tracks[firstLane].id)
        }
        status = "已貼上 \(ids.count) 個片段"
    }

    func setSelectedFades(fadeIn: Double? = nil, fadeOut: Double? = nil) {
        guard busy == nil, !selectedClipIDs.isEmpty, fadeIn != nil || fadeOut != nil,
              fadeIn?.isFinite != false, fadeOut?.isFinite != false else { return }
        let ids = selectedClipIDs
        change(label: "調整選取片段淡化") { project in
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices where ids.contains(project.tracks[lane].clips[index].id) {
                    let duration = project.tracks[lane].clips[index].duration
                    if let fadeIn { project.tracks[lane].clips[index].fadeIn = min(duration, max(0, fadeIn)) }
                    if let fadeOut { project.tracks[lane].clips[index].fadeOut = min(duration, max(0, fadeOut)) }
                }
            }
        }
    }

    func setSelectedPlayback(rate: Double? = nil, preservePitch: Bool? = nil) {
        guard busy == nil, !selectedClipIDs.isEmpty, rate != nil || preservePitch != nil,
              rate?.isFinite != false else { return }
        let ids = selectedClipIDs
        change(label: "調整選取片段速度與音高") { project in
            for lane in project.tracks.indices {
                var changesLength = false
                for index in project.tracks[lane].clips.indices where ids.contains(project.tracks[lane].clips[index].id) {
                    var clip = project.tracks[lane].clips[index]
                    let before = clip.rate
                    if let rate { clip.rate = rate }
                    if let preservePitch { clip.preservePitch = preservePitch }
                    changesLength = changesLength || before != clip.rate
                    clip.fadeIn = min(clip.fadeIn, clip.duration)
                    clip.fadeOut = min(clip.fadeOut, clip.duration)
                    project.tracks[lane].clips[index] = clip
                }
                if changesLength { project.tracks[lane].reflow() }
            }
        }
    }

    func effectiveBPM(for clip: TimelineClip) -> Double? {
        guard let bpm = media(clip.source)?.bpm else { return nil }
        let effective = bpm * clip.rate
        return effective.isFinite && effective > 0 ? effective : nil
    }

    func setClipBPM(_ bpm: Double, on id: UUID) {
        guard bpm.isFinite, let clip = timelineClip(id), let base = media(clip.source)?.bpm,
              base.isFinite, base > 0, (base * 0.5...base * 2).contains(bpm) else { return }
        let rate = bpm / base
        guard abs(clip.rate - rate) > 0.000_001 else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        editClip(id, label: "調整片段 BPM") { $0.rate = rate }
        resumeTimeline(at: resumeTime)
    }

    func setClipOutPreset(_ preset: ClipOutPreset?, on clipID: UUID, enable: Bool = true) {
        editClipOut(clipID, label: preset == nil ? "移除片段收尾效果" : "設定片段收尾效果") { clip in
            if preset != clip.outPreset, preset != nil && clip.outBeatDivision == nil { clip.outBeatDivision = .one }
            clip.outPreset = preset
            clip.outEffectEnabled = preset != nil && !enable ? false : nil
        }
    }

    func setClipOutEnabled(_ enabled: Bool, on clipID: UUID) {
        editClipOut(clipID, label: enabled ? "開啟片尾效果" : "停用片尾效果") { clip in
            guard clip.isOutEffectEnabled != enabled else { return }
            if enabled && clip.outPreset == nil {
                clip.outPreset = .echoOut
                if clip.outBeatDivision == nil { clip.outBeatDivision = .one }
            }
            clip.outEffectEnabled = enabled ? nil : false
        }
    }

    func setClipOutBeatDivision(_ division: ClipOutBeatDivision?, on clipID: UUID) {
        editClipOut(clipID, label: "調整收尾效果拍值") { $0.outBeatDivision = division }
    }

    func setClipOutStrength(_ strength: Double, on clipID: UUID) {
        guard strength.isFinite else { return }
        editClipOut(clipID, label: "調整收尾效果強度") { $0.outEffectStrength = strength }
    }

    func setClipOutEffectRoute(_ route: Set<StemPart>?, on clipID: UUID) {
        let normalized = route == Set(StemPart.allCases) ? nil : route
        editClipOut(clipID, label: "調整收尾效果使用的聲部") { $0.outEffectRoute = normalized }
    }

    private func editClipOut(_ clipID: UUID, label: String, _ edit: (inout TimelineClip) -> Void) {
        guard busy == nil,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }) else { return }
        let before = session.tracks[lane].clips[index]
        var updated = before
        edit(&updated)
        let affectsAudio = before != updated && (before.hasAudibleOutEffect || updated.hasAudibleOutEffect)
        let resumeTime = affectsAudio && playing && !previewingSource ? player?.currentTime : nil
        if before != updated {
            change(label: label, affectsAudio: affectsAudio) { $0.tracks[lane].clips[index] = updated }
        }
        let revision = transportRevision
        if updated.outEffectRoute != nil, updated.hasAudibleOutEffect,
           prepareRequiredStems(for: clipID, onReady: { [weak self] in
               guard let self, self.transportRevision == revision else { return }
               self.resumeTimeline(at: resumeTime)
           }) {
            return
        }
        resumeTimeline(at: resumeTime)
    }

    func setClipGainDB(_ db: Double, on id: UUID) {
        guard busy == nil, db.isFinite,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { return }
        let gain = min(18, max(-60, db))
        guard session.tracks[lane].clips[index].gainDB != gain else { return }
        change(label: "調整片段音量") { $0.tracks[lane].clips[index].gainDB = gain }
    }

    @discardableResult
    func addClipGainPoint(to clipID: UUID, at sourceTime: Double, decibels: Double) -> UUID? {
        guard busy == nil, let clip = timelineClip(clipID),
              let time = boundedEnvelopePointTime(sourceTime, in: clip), decibels.isFinite else { return nil }
        var points = ClipGainEnvelope.normalized(clip.gainPoints ?? [])
        let point: ClipGainPoint
        if let index = points.firstIndex(where: { $0.time == time }) {
            point = ClipGainPoint(id: points[index].id, time: time, decibels: decibels)
            points[index] = point
        } else {
            point = ClipGainPoint(time: time, decibels: decibels)
            points.append(point)
        }
        setClipGainPoints(points, on: clipID, label: "新增音量控制點")
        return point.id
    }

    func moveClipGainPoint(_ pointID: UUID, in clipID: UUID, to sourceTime: Double, decibels: Double) {
        guard busy == nil, let clip = timelineClip(clipID), let time = boundedEnvelopePointTime(sourceTime, in: clip),
              decibels.isFinite else { return }
        var points = ClipGainEnvelope.normalized(clip.gainPoints ?? [])
        guard let index = points.firstIndex(where: { $0.id == pointID }),
              !points.contains(where: { $0.id != pointID && $0.time == time }) else { return }
        points[index] = ClipGainPoint(id: pointID, time: time, decibels: decibels)
        setClipGainPoints(points, on: clipID, label: "調整音量控制點")
    }

    func removeClipGainPoint(_ pointID: UUID, from clipID: UUID) {
        guard busy == nil, let clip = timelineClip(clipID), let points = clip.gainPoints,
              points.contains(where: { $0.id == pointID }) else { return }
        setClipGainPoints(points.filter { $0.id != pointID }, on: clipID, label: "移除音量控制點")
    }

    private func boundedEnvelopePointTime(_ sourceTime: Double, in clip: TimelineClip) -> Double? {
        guard sourceTime.isFinite, clip.start.isFinite, clip.end.isFinite, clip.end > clip.start else { return nil }
        return min(clip.end, max(clip.start, sourceTime))
    }

    private func setClipGainPoints(_ points: [ClipGainPoint], on clipID: UUID, label: String) {
        let normalized = ClipGainEnvelope.normalized(points)
        let stored = normalized.isEmpty ? nil : normalized
        guard busy == nil,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }),
              session.tracks[lane].clips[index].gainPoints != stored else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: label) { $0.tracks[lane].clips[index].gainPoints = stored }
        resumeTimeline(at: resumeTime)
    }

    func setClipPan(_ value: Double, on clipID: UUID) {
        guard value.isFinite else { return }
        editClipPan(clipID, label: "調整片段左右定位") { $0.pan = value }
    }

    @discardableResult
    func addClipPanPoint(to clipID: UUID, at sourceTime: Double, pan: Double) -> UUID? {
        guard busy == nil, let clip = timelineClip(clipID),
              let time = boundedEnvelopePointTime(sourceTime, in: clip), pan.isFinite else { return nil }
        var points = ClipPanEnvelope.normalized(clip.panPoints ?? [])
        let point: ClipPanPoint
        if let index = points.firstIndex(where: { $0.time == time }) {
            point = ClipPanPoint(id: points[index].id, time: time, pan: pan)
            points[index] = point
        } else {
            point = ClipPanPoint(time: time, pan: pan)
            points.append(point)
        }
        setClipPanPoints(points, on: clipID, label: "新增左右定位點")
        return point.id
    }

    func moveClipPanPoint(_ pointID: UUID, in clipID: UUID, to sourceTime: Double, pan: Double) {
        guard busy == nil, let clip = timelineClip(clipID),
              let time = boundedEnvelopePointTime(sourceTime, in: clip), pan.isFinite else { return }
        var points = ClipPanEnvelope.normalized(clip.panPoints ?? [])
        guard let index = points.firstIndex(where: { $0.id == pointID }),
              !points.contains(where: { $0.id != pointID && $0.time == time }) else { return }
        points[index] = ClipPanPoint(id: pointID, time: time, pan: pan)
        setClipPanPoints(points, on: clipID, label: "調整左右定位點")
    }

    func removeClipPanPoint(_ pointID: UUID, from clipID: UUID) {
        guard busy == nil, let clip = timelineClip(clipID), let points = clip.panPoints,
              points.contains(where: { $0.id == pointID }) else { return }
        setClipPanPoints(points.filter { $0.id != pointID }, on: clipID, label: "移除左右定位點")
    }

    private func setClipPanPoints(_ points: [ClipPanPoint], on clipID: UUID, label: String) {
        let normalized = ClipPanEnvelope.normalized(points)
        editClipPan(clipID, label: label) { $0.panPoints = normalized.isEmpty ? nil : normalized }
    }

    private func editClipPan(_ clipID: UUID, label: String, _ edit: (inout TimelineClip) -> Void) {
        guard busy == nil,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }) else { return }
        let before = session.tracks[lane].clips[index]
        var updated = before
        edit(&updated)
        guard updated != before else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: label) { $0.tracks[lane].clips[index] = updated }
        resumeTimeline(at: resumeTime)
    }

    private func clipOutEffect(_ clip: TimelineClip, cutoff: Double) -> ClipOutEffect? {
        guard clip.hasAudibleOutEffect, let preset = clip.outPreset else { return nil }
        let beat = effectiveBPM(for: clip).map { 60 / $0 } ?? 0.5
        return ClipOutEffect(preset: preset, cutoff: cutoff, beatLength: beat.isFinite && beat > 0 ? beat : 0.5,
                             division: clip.outBeatDivision, strength: clip.outEffectStrength)
    }

    private func clipOutEffect(_ clip: TimelineClip, for part: ClipAudioPart, cutoff: Double) -> ClipOutEffect? {
        if let route = clip.outEffectRoute {
            guard let stem = part.stem, route.contains(stem) else { return nil }
        }
        return clipOutEffect(clip, cutoff: cutoff)
    }

    func syncSelectedTempo(to referenceClipID: UUID, alignFirstBeat: Bool = false) {
        guard busy == nil, selectedClipIDs.count >= 2, selectedClipIDs.contains(referenceClipID),
              let reference = timelineClip(referenceClipID) else { return }
        let others = selectedClips.filter { $0.id != referenceClipID }
        if alignFirstBeat, others.count != 1 || others.first?.source == reference.source {
            error = "請選取兩個來自不同歌曲的片段，再對齊第一拍。"
            return
        }
        guard let target = effectiveBPM(for: reference) else {
            error = "「\(reference.title)」沒有可用的 BPM，請先校正拍點。"
            return
        }

        var rates: [UUID: Double] = [:]
        for clip in others {
            guard let original = media(clip.source)?.bpm, original.isFinite, original > 0 else {
                error = "「\(clip.title)」沒有可用的 BPM，請先校正拍點。"
                return
            }
            let rate = target / original
            guard rate.isFinite, rate >= 0.5 - 0.000_000_001, rate <= 2 + 0.000_000_001 else {
                error = "「\(clip.title)」需要超過 0.5–2 倍的變速才能同步。"
                return
            }
            if abs(clip.rate - rate) > 0.000_000_001 { rates[clip.id] = min(2, max(0.5, rate)) }
        }

        var alignment: (clipID: UUID, position: Double, beat: Double)?
        if alignFirstBeat, let other = others.first {
            guard let referenceBeat = firstDownbeat(in: reference) else {
                error = "「\(reference.title)」的裁切範圍內沒有可對齊的第一拍。請延長片段或校正原曲拍點。"
                return
            }
            guard let otherBeat = firstDownbeat(in: other) else {
                error = "「\(other.title)」的裁切範圍內沒有可對齊的第一拍。請延長片段或校正原曲拍點。"
                return
            }
            let time = reference.position + (referenceBeat - reference.start) / reference.rate
            let rate = rates[other.id] ?? other.rate
            let position = time - (otherBeat - other.start) / rate
            guard position.isFinite, position >= -0.000_000_001, position <= 3600 + 0.000_000_001 else {
                error = "對齊後，「\(other.title)」會超出時間軸可放置的範圍。請先調整參考片段的位置。"
                return
            }
            alignment = (other.id, boundedPosition(position), time)
        }

        let movesClip = alignment.flatMap { aligned in
            others.first { $0.id == aligned.clipID }.map { abs($0.position - aligned.position) > 0.000_000_001 }
        } ?? false
        if !rates.isEmpty || movesClip {
            change(label: alignFirstBeat ? "同步速度與第一拍" : "同步選取片段速度") { project in
                for lane in project.tracks.indices {
                    var moved = false
                    for index in project.tracks[lane].clips.indices {
                        var clip = project.tracks[lane].clips[index]
                        let rate = rates[clip.id]
                        let destination = alignment.flatMap { $0.clipID == clip.id && movesClip ? $0.position : nil }
                        guard rate != nil || destination != nil else { continue }
                        if let rate {
                            clip.rate = rate
                            clip.fadeIn = min(clip.fadeIn, clip.duration)
                            clip.fadeOut = min(clip.fadeOut, clip.duration)
                        }
                        if let destination {
                            clip.position = destination
                            moved = true
                        }
                        project.tracks[lane].clips[index] = clip
                    }
                    if moved {
                        project.tracks[lane].automatic = false
                        project.tracks[lane].clips.sort { $0.position < $1.position }
                    }
                }
            }
        }
        let tempo = String(format: "%.2f", target)
        if let alignment {
            status = "第一拍已於 \(formatTime(alignment.beat, precise: true)) 對齊・\(tempo) BPM"
        } else {
            status = "選取片段已同步到 \(tempo) BPM"
        }
    }

    private func firstDownbeat(in clip: TimelineClip) -> Double? {
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0,
              source.firstBeat.isFinite, source.firstBeat >= 0, source.firstBeat < source.duration else { return nil }
        let tolerance = 0.000_000_001
        let first = source.firstBeat
        if first >= clip.start - tolerance, first < clip.end - tolerance { return max(clip.start, first) }

        let bar = 240 / bpm
        guard bar.isFinite, bar > 0 else { return nil }
        let measure = ceil((clip.start - first - tolerance) / bar)
        let downbeat = first + measure * bar
        guard downbeat.isFinite, downbeat >= clip.start - tolerance, downbeat < clip.end - tolerance else { return nil }
        return max(clip.start, downbeat)
    }

    func stretchClip(_ id: UUID, rate: Double, position: Double) {
        guard busy == nil, rate.isFinite, position.isFinite,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { return }
        let before = session.tracks[lane].clips[index]
        var clip = before
        clip.rate = rate
        clip.position = boundedPosition(position)
        guard before.rate != clip.rate || before.position != clip.position else { return }
        clip.fadeIn = min(clip.fadeIn, clip.duration)
        clip.fadeOut = min(clip.fadeOut, clip.duration)
        change(label: "拉伸片段速度") { project in
            project.tracks[lane].automatic = false
            project.tracks[lane].clips[index] = clip
            project.tracks[lane].clips.sort { $0.position < $1.position }
        }
    }

    func editClip(_ id: UUID, label: String = "調整片段與淡化", _ edit: (inout TimelineClip) -> Void) {
        change(label: label) { project in
            for lane in project.tracks.indices {
                guard let index = project.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { continue }
                let before = project.tracks[lane].clips[index]
                var clip = before
                edit(&clip)
                guard let media = project.sources.first(where: { $0.id == clip.source }) else { return }
                let minimum = min(media.duration, 0.020)
                clip.start = max(0, min(clip.start, media.duration - minimum))
                clip.end = min(media.duration, max(clip.start + minimum, clip.end))
                clip.position = max(0, min(clip.position, 3600))
                clip.fadeIn = min(clip.duration, max(0, clip.fadeIn))
                clip.fadeOut = min(clip.duration, max(0, clip.fadeOut))
                if clip.transition != before.transition && clip.manualCrossfade == before.manualCrossfade {
                    clip.manualCrossfade = clip.transition > 0 ? true : nil
                }
                project.tracks[lane].clips[index] = clip
                if before.position != clip.position { project.tracks[lane].automatic = false }
                if before.start != clip.start || before.end != clip.end || before.position != clip.position || before.rate != clip.rate
                    || before.transition != clip.transition || before.manualCrossfade != clip.manualCrossfade {
                    if !project.tracks[lane].automatic {
                        project.tracks[lane].clips.sort { $0.position < $1.position }
                    }
                    project.tracks[lane].reflow()
                }
                return
            }
        }
    }

    func keepCounts(_ count: Int, clip: TimelineClip) {
        let (beats, overflow) = count.multipliedReportingOverflow(by: 8)
        guard !overflow, let current = timelineClip(clip.id) else { return }
        trimToBeats(beats, clip: current)
    }

    func trimClip(_ id: UUID, leading: Bool, sourceTime: Double, preservePlacement: Bool = false) {
        guard busy == nil, sourceTime.isFinite,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { return }
        let before = session.tracks[lane].clips[index]
        let fixed = preservePlacement || !session.tracks[lane].automatic
        guard let bounds = trimBounds(for: before, leading: leading, fixed: fixed) else { return }
        let time = min(bounds.upperBound, max(bounds.lowerBound, sourceTime))
        var clip = before
        if leading {
            clip.start = time
            if fixed { clip.position += (time - before.start) / before.rate }
        } else {
            clip.end = time
        }
        guard abs(clip.start - before.start) > 0.000_001 || abs(clip.end - before.end) > 0.000_001 else { return }
        clip.fadeIn = min(clip.fadeIn, clip.duration)
        clip.fadeOut = min(clip.fadeOut, clip.duration)
        change(label: "裁切片段") { project in
            project.tracks[lane].clips[index] = clip
            if fixed {
                project.tracks[lane].automatic = false
                project.tracks[lane].clips.sort { $0.position < $1.position }
            } else {
                project.tracks[lane].reflow()
            }
        }
    }

    func snappedTrimTime(_ id: UUID, leading: Bool, sourceTime: Double, snapTolerance: Double = 0.080) -> Double? {
        guard sourceTime.isFinite, let clip = timelineClip(id),
              let bounds = trimBounds(for: clip, leading: leading, fixed: true) else { return nil }
        let clamped = min(bounds.upperBound, max(bounds.lowerBound, sourceTime))
        guard beatSnap, let source = media(clip.source), let bpm = source.bpm,
              bpm.isFinite, bpm > 0, source.firstBeat.isFinite else { return clamped }
        let interval = 60 / bpm
        let beat = source.firstBeat + ((clamped - source.firstBeat) / interval).rounded() * interval
        guard beat >= source.firstBeat, bounds.contains(beat),
              abs(beat - clamped) / clip.rate <= min(0.080, snapTolerance) else { return clamped }
        return beat
    }

    private func trimBounds(for clip: TimelineClip, leading: Bool, fixed: Bool) -> ClosedRange<Double>? {
        guard let source = media(clip.source), source.duration.isFinite, source.duration > 0 else { return nil }
        let minimum = min(source.duration, 0.020)
        if leading {
            let earliest = fixed ? max(0, clip.start - clip.position * clip.rate) : 0
            let latest = fixed ? min(clip.end - minimum, clip.start + (3600 - clip.position) * clip.rate) : clip.end - minimum
            return earliest <= latest ? earliest...latest : nil
        }
        let earliest = clip.start + minimum
        return earliest <= source.duration ? earliest...source.duration : nil
    }

    func trimSelection(toBeats beats: Int) {
        guard let clip = selectedClip, [4, 8, 16].contains(beats) else { return }
        trimToBeats(beats, clip: clip)
    }

    func eightCountSlices(for clip: TimelineClip) -> [EightCountSlice] {
        guard clip.start.isFinite, clip.end.isFinite, clip.end > clip.start,
              let grid = beatGrid(for: clip) else { return [] }
        var slices: [EightCountSlice] = []
        var start = clip.start
        let tolerance = 0.070
        for index in 1...512 {
            let boundary = grid.first + Double(index * 8) * grid.interval
            guard boundary.isFinite, boundary > start else { return [] }
            if boundary >= clip.end - tolerance {
                slices.append(EightCountSlice(index: index, start: start, end: clip.end,
                                              isPartial: boundary - clip.end > tolerance))
                return slices
            }
            slices.append(EightCountSlice(index: index, start: start, end: boundary, isPartial: false))
            start = boundary
        }
        return []
    }

    func keepEightCounts(_ indexes: Set<Int>) {
        guard busy == nil, let clip = selectedClip, !indexes.isEmpty,
              let laneIndex = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }),
              let clipIndex = session.tracks[laneIndex].clips.firstIndex(where: { $0.id == clip.id }) else { return }
        let slices = eightCountSlices(for: clip)
        guard indexes.count < slices.count, indexes.isSubset(of: Set(slices.map(\.index))) else { return }
        let lane = session.tracks[laneIndex]

        var runs: [Range<Double>] = []
        var previousIndex: Int?
        for slice in slices where indexes.contains(slice.index) {
            if previousIndex == slice.index - 1, let last = runs.last {
                runs[runs.count - 1] = last.lowerBound..<slice.end
            } else {
                runs.append(slice.start..<slice.end)
            }
            previousIndex = slice.index
        }

        var replacements: [TimelineClip] = []
        for run in runs {
            var part = clip
            part.start = run.lowerBound
            part.end = run.upperBound
            part.outPreset = nil
            part.outEffectEnabled = nil
            part.outBeatDivision = nil
            part.outEffectRoute = nil
            part.outEffectStrengthSetting = nil
            let keepsStart = part.start == clip.start
            let keepsEnd = part.end == clip.end
            part.fadeIn = keepsStart ? min(clip.fadeIn, part.duration) : 0
            part.fadeOut = keepsEnd ? min(clip.fadeOut, part.duration) : 0
            if !keepsStart && !keepsEnd { part.splitGroup = nil }

            if let previous = replacements.last {
                let overlap = lane.beatLocked ? 0 : min(0.024, previous.duration / 3, part.duration / 3)
                part.id = UUID()
                part.position = previous.finish - overlap
                part.transition = overlap
                part.manualCrossfade = nil
                part.crossfadeFrom = overlap > 0 ? previous.id : nil
                part.crossfadeWidth = nil
                part.fadeIn = overlap > 0 ? overlap : min(0.004, part.duration / 3)
                replacements[replacements.count - 1].fadeOut = overlap > 0 ? overlap : min(0.004, previous.duration / 3)
            } else if !keepsStart, clipIndex > 0 {
                let previous = lane.clips[clipIndex - 1]
                if lane.automatic, previous.source == clip.source, abs(previous.end - clip.start) < 0.002 {
                    part.transition = 0
                }
            }
            replacements.append(part)
        }
        if let last = replacements.indices.last {
            replacements[last].outPreset = clip.outPreset
            replacements[last].outEffectEnabled = clip.outEffectEnabled
            replacements[last].outBeatDivision = clip.outBeatDivision
            replacements[last].outEffectRoute = clip.outEffectRoute
            replacements[last].outEffectStrengthSetting = clip.outEffectStrengthSetting
        }

        let selection = clip.clipGroup == nil ? [clip.id]
            : groupedClipIDs(containing: clip.id).union(replacements.map(\.id))
        change(label: "保留八拍區間") { project in
            var track = project.tracks[laneIndex]
            track.clips.replaceSubrange(clipIndex...clipIndex, with: replacements)
            if !track.automatic { track.clips.sort { $0.position < $1.position } }
            track.reflow()
            project.tracks[laneIndex] = track
            assignSelection(selection, primary: clip.id, track: track.id)
        }
        status = "已保留 \(indexes.count) 個八拍"
    }

    private func trimToBeats(_ beats: Int, clip: TimelineClip) {
        guard busy == nil, let end = beatBoundary(for: clip, after: beats),
              end - clip.start >= 0.020 else { return }
        guard end < clip.end - 0.000_001 else {
            status = "此片段已不超過 \(beats) 拍"
            return
        }
        trimClip(clip.id, leading: false, sourceTime: end)
        status = "已保留 \(beats) 拍"
    }

    func splitSelection(afterBeats beats: Int) {
        guard let clip = selectedClip, [4, 8, 16].contains(beats),
              let boundary = beatBoundary(for: clip, after: beats) else { return }
        split(clip, at: boundary)
    }

    func splitAtPlayhead() {
        guard playhead.isFinite,
              let clip = selectedClip ?? selectedTrack?.clips.last(where: { $0.position < playhead && playhead < $0.finish }) else { return }
        split(clip, at: clip.start + (playhead - clip.position) * clip.rate)
    }

    private func beatBoundary(for clip: TimelineClip, after beats: Int) -> Double? {
        guard beats > 0, let grid = beatGrid(for: clip) else {
            status = "此片段沒有可用的拍點"
            return nil
        }
        return grid.first + Double(beats) * grid.interval
    }

    private func beatGrid(for clip: TimelineClip) -> (first: Double, interval: Double)? {
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0,
              source.firstBeat.isFinite else { return nil }
        let interval = 60 / bpm
        guard interval.isFinite, interval > 0 else { return nil }
        let tolerance = min(0.070, interval / 4)
        let phase = max(0, ceil((clip.start - source.firstBeat - tolerance) / interval))
        return (source.firstBeat + phase * interval, interval)
    }

    private func split(_ clip: TimelineClip, at sourceTime: Double) {
        guard busy == nil, sourceTime.isFinite else { return }
        guard sourceTime - clip.start >= 0.020, clip.end - sourceTime >= 0.020 else {
            status = "切點需要落在片段內"
            return
        }
        let group = clip.splitGroup ?? clip.id
        var left = clip
        left.end = sourceTime
        left.fadeOut = 0
        left.outPreset = nil
        left.outEffectEnabled = nil
        left.outBeatDivision = nil
        left.outEffectRoute = nil
        left.outEffectStrengthSetting = nil
        left.splitGroup = group
        var right = clip
        right.id = UUID()
        right.start = sourceTime
        right.position = left.finish
        right.fadeIn = 0
        right.transition = 0
        right.crossfadeFrom = nil
        right.crossfadeWidth = nil
        right.splitGroup = group
        guard let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clip.id }) else { return }

        let selection = clip.clipGroup == nil ? [right.id] : groupedClipIDs(containing: clip.id).union([right.id])
        change(label: "分割片段") { project in
            var track = project.tracks[lane]
            track.clips.replaceSubrange(index...index, with: [left, right])
            if !track.automatic { track.clips.sort { $0.position < $1.position } }
            project.tracks[lane] = track
            assignSelection(selection, primary: right.id, track: track.id)
        }
        status = "已分割「\(clip.title)」"
    }

    func removeClip() {
        removeSelectedClip(label: "刪除片段")
    }

    func setClipMuted(_ muted: Bool, on id: UUID) { setClipMuted(muted, on: [id]) }

    func setClipMuted(_ muted: Bool, on ids: Set<UUID>) {
        guard busy == nil,
              session.tracks.lazy.flatMap(\.clips).contains(where: { ids.contains($0.id) && $0.muted != muted }) else {
            return
        }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: muted ? "靜音片段" : "取消片段靜音") { project in
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices where ids.contains(project.tracks[lane].clips[index].id) {
                    project.tracks[lane].clips[index].muted = muted
                }
            }
        }
        resumeTimeline(at: resumeTime)
    }

    private func removeSelectedClip(label: String) {
        guard busy == nil, !selectedClipIDs.isEmpty else { return }
        let ids = expandClipGroups(selectedClipIDs)
        change(label: label) { project in
            for i in project.tracks.indices {
                guard project.tracks[i].clips.contains(where: { ids.contains($0.id) }) else { continue }
                project.tracks[i].clips.removeAll { ids.contains($0.id) }
                project.tracks[i].reflow()
            }
        }
        assignSelection([], primary: nil, track: trackID)
    }

    private func remember(_ label: String, project: MusicSession, affectsAudio: Bool = true) {
        redoHistory.removeAll()
        history.append(historySnapshot(label, project: project, affectsAudio: affectsAudio))
        if history.count > 50 { history.removeFirst() }
    }

    private func historySnapshot(_ label: String, project: MusicSession, affectsAudio: Bool) -> HistoryEntry {
        HistoryEntry(project: project, affectsAudio: affectsAudio, label: label,
                     selection: selectedClipIDs, primary: clipID, track: trackID, source: sourceID)
    }

    private func change(label: String, affectsAudio: Bool = true, _ edit: (inout MusicSession) -> Void) {
        guard busy == nil else { return }
        remember(label, project: session, affectsAudio: affectsAudio)
        var project = session
        edit(&project)
        session = project
        markChanged(affectsAudio: affectsAudio)
    }

    func undo() {
        guard busy == nil, let restored = history.popLast() else { return }
        redoHistory.append(historySnapshot(restored.label, project: session, affectsAudio: restored.affectsAudio))
        restoreHistory(restored)
        status = "已復原「\(restored.label)」"
    }

    func redo() {
        guard busy == nil, let restored = redoHistory.popLast() else { return }
        history.append(historySnapshot(restored.label, project: session, affectsAudio: restored.affectsAudio))
        if history.count > 50 { history.removeFirst() }
        restoreHistory(restored)
        status = "已重做「\(restored.label)」"
    }

    private func restoreHistory(_ restored: HistoryEntry) {
        session = restored.project
        sourceID = session.sources.first(where: { $0.id == restored.source })?.id ?? session.sources.first?.id
        let knownIDs = Set(session.tracks.flatMap(\.clips).map(\.id))
        let selection = restored.selection.intersection(knownIDs)
        let track = session.tracks.first(where: { $0.id == restored.track })?.id ?? session.tracks.first?.id
        let primary = restored.primary.flatMap { selection.contains($0) ? $0 : nil }
        assignSelection(selection, primary: primary, track: track)
        markChanged(affectsAudio: restored.affectsAudio, discardRedo: false)
    }

    private func markChanged(affectsAudio: Bool = true, discardRedo: Bool = true) {
        if discardRedo, !redoHistory.isEmpty { redoHistory.removeAll() }
        pruneAudioCaches()
        dirty = true
        guard affectsAudio else { return }
        cacheMatchesSession = false
        if !previewingSource { stopPlayer() }
    }

    private func pruneAudioCaches() {
        let projects = [session] + history.map(\.project) + redoHistory.map(\.project)
        let media = projects.flatMap(\.sources)
        let sources = Set(media.map(\.id))
        if !audio.keys.allSatisfy(sources.contains) { audio = audio.filter { sources.contains($0.key) } }
        if !stemAudio.isEmpty {
            let paths = Set(media.flatMap { $0.stemPaths.map { Array($0.values) } ?? [] })
            if !stemAudio.keys.allSatisfy(paths.contains) { stemAudio = stemAudio.filter { paths.contains($0.key) } }
        }
    }

    var projectDirectory: URL? { file.flatMap(SessionPackage.projectDirectory(containing:)) }

    func save(saveAs: Bool = false) {
        guard busy == nil else { return }
        let createsProject = saveAs || file == nil
        let destination: URL
        if createsProject {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.beatBlocksSession]
            panel.nameFieldStringValue = (file?.deletingPathExtension().lastPathComponent
                                          ?? selectedSource?.label ?? "未命名") + ".beatblocks"
            panel.directoryURL = projectDirectory?.deletingLastPathComponent() ?? file?.deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        } else if let file {
            destination = file
        } else {
            return
        }
        guard canWrite(destination) else { return }
        do {
            let saved = try createsProject ? SessionPackage.create(session, chosenDocument: destination)
                                           : SessionPackage.update(session, document: destination)
            adoptSavedProject(saved)
            recordRecentSession(saved.document)
            dirty = false
            status = "已儲存 \(saved.document.lastPathComponent)"
            if saved.missingStemCount > 0 {
                status += "・\(saved.missingStemCount) 個聲部檔案缺失，可重新分離"
            }
        } catch { self.error = error.localizedDescription }
    }

    private func adoptSavedProject(_ saved: SessionPackage.SaveResult) {
        let moved = saved.relocatedPaths.filter { $0.key != $0.value }
        if !moved.isEmpty {
            for (old, current) in moved {
                if let samples = stemAudio[old] { stemAudio[current] = samples }
            }
            func updatePaths(in project: inout MusicSession) {
                for index in project.sources.indices {
                    let path = project.sources[index].path
                    project.sources[index].path = moved[path] ?? path
                    project.sources[index].stemPaths = project.sources[index].stemPaths?.mapValues { moved[$0] ?? $0 }
                }
            }
            for index in history.indices { updatePaths(in: &history[index].project) }
            for index in redoHistory.indices { updatePaths(in: &redoHistory[index].project) }
        }
        session = saved.project
        file = saved.document
        pruneAudioCaches()
    }

    func open() {
        guard busy == nil, confirmSwitch() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.beatBlocksSession]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openSession(url)
    }

    func openRecentSession(_ url: URL) {
        guard busy == nil, url.resolvingSymlinksInPath() != file?.resolvingSymlinksInPath() else { return }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            error = "找不到 Session「\(url.lastPathComponent)」。請確認原本的專案資料夾或外接磁碟。"
            return
        }
        if confirmSwitch() { openSession(url) }
    }

    private func recordRecentSession(_ url: URL) {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        recentSessions = Array(([canonical] + recentSessions.filter { $0 != canonical }).prefix(12))
        UserDefaults.standard.set(recentSessions.map(\.path), forKey: "beatblocks.recentSessions")
    }

    func openSession(_ url: URL) {
        guard busy == nil else { return }
        busy = "正在讀取 Session 與拍點資料"
        stop()
        Task {
            defer { busy = nil }
            do {
                let (loaded, sources, stems, missingStems) = try await Task.detached(priority: .userInitiated) {
                    var loaded = try SessionPackage.read(at: url)
                    guard loaded.version == 1, !loaded.tracks.isEmpty else {
                        throw SessionIssue(message: "這個 Session 的格式版本不支援。")
                    }
                    var sources: [UUID: SongAudio] = [:]
                    var stems: [String: SongAudio] = [:]
                    var missingStems: [String] = []
                    var requiredParts: [UUID: Set<StemPart>] = [:]
                    for clip in loaded.tracks.flatMap(\.clips) {
                        let parts = clip.requiredStemParts
                        if !parts.isEmpty { requiredParts[clip.source, default: []].formUnion(parts) }
                    }
                    for index in loaded.sources.indices {
                        let source = loaded.sources[index]
                        guard FileManager.default.isReadableFile(atPath: source.path) else {
                            throw SessionIssue(message: "找不到原始音檔「\(source.label)」。請放回原位置後重新開啟。")
                        }
                        let sourceURL = URL(fileURLWithPath: source.path)
                        let decoded = try AudioIO.load(sourceURL)
                        sources[source.id] = decoded
                        if let parts = requiredParts[source.id], !parts.isEmpty {
                            do {
                                let cached = try Self.readStemAssets(source.stemPaths ?? [:], parts: parts, matching: decoded)
                                stems.merge(cached) { existing, _ in existing }
                            } catch { missingStems.append(source.label) }
                        }
                        if source.beatGridDiagnostics == nil, source.bpm != nil {
                            loaded.sources[index].beatGridDiagnostics = SongAnalyzer.analyze(
                                decoded, cueTimes: AudioIO.cueTimes(sourceURL)
                            ).beatGridDiagnostics
                        }
                    }
                    loaded.arrangement = loaded.arrangement?.keepingSamples(in: sources.mapValues(\.duration))
                    return (loaded, sources, stems, missingStems)
                }.value
                session = loaded
                audio = sources
                stemAudio = stems
                sourceID = session.sources.first?.id
                assignSelection([], primary: nil, track: session.tracks.first?.id)
                let isBackup = SessionPackage.isBackup(url)
                file = isBackup ? nil : url
                recordRecentSession(url)
                dirty = false
                cacheMatchesSession = false
                history.removeAll()
                redoHistory.removeAll()
                playhead = 0
                status = isBackup ? "已開啟備份 \(url.lastPathComponent)" : "已開啟 \(url.lastPathComponent)"
                if !missingStems.isEmpty {
                    error = "「\(missingStems.prefix(3).joined(separator: "、"))」有分離音軌無法讀取。請按「分離四聲部」重新準備。若要改用原音播放，請還原原始音軌並將收尾效果聲部設回全曲。"
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func openFromFinder(_ url: URL) {
        guard url.isFileURL else { return }
        if url.pathExtension.lowercased() == "beatblocks" {
            guard busy == nil, url != file, confirmSwitch() else { return }
            openSession(url)
        } else {
            importSource(url)
        }
    }

    func newSession() {
        guard busy == nil, confirmSwitch() else { return }
        stop()
        session = MusicSession()
        audio = [:]
        stemAudio = [:]
        history = []
        redoHistory = []
        sourceID = nil
        assignSelection([], primary: nil, track: session.tracks.first?.id)
        file = nil
        dirty = false
        cacheMatchesSession = false
        playhead = 0
        status = "匯入一首歌來開始"
    }

    private func confirmSwitch() -> Bool {
        guard dirty else { return true }
        let prompt = NSAlert()
        prompt.messageText = "要儲存目前的 Session 嗎？"
        prompt.addButton(withTitle: "儲存")
        prompt.addButton(withTitle: "取消")
        prompt.addButton(withTitle: "捨棄變更")
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !dirty
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    private func canWrite(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let isManagedAsset = file.map { SessionPackage.isManagedAsset(url, for: $0) } ?? false
        if isManagedAsset || session.sources.contains(where: { source in
            source.path == path || source.stemPaths?.values.contains(path) == true
        }) {
            error = "請另取檔名，避免蓋掉原始音檔或分離音軌。"
            return false
        }
        return true
    }

    func mixInputs() throws -> [MixClip] {
        var inputs: [MixClip] = []
        let locations = timelinePlacements()
        var fixedByIncoming: [UUID: CrossfadeWindow] = [:]
        var timelineFades: [UUID: [TimelineFade]] = [:]
        var fixedParticipants: Set<UUID> = []
        var preRollStarts: [UUID: Double] = [:]
        var postRollEnds: [UUID: Double] = [:]
        for track in session.tracks {
            for clip in track.clips {
                guard !clip.muted, let window = fixedCrossfade(for: clip, in: track.id, locations: locations),
                      locations[window.outgoingClipID]?.clip.muted == false else { continue }
                fixedByIncoming[clip.id] = window
                fixedParticipants.insert(window.outgoingClipID)
                fixedParticipants.insert(window.incomingClipID)
                if window.duration > 0.000_001 {
                    timelineFades[window.outgoingClipID, default: []].append(
                        TimelineFade(start: window.start, end: window.end, fadeIn: false)
                    )
                    timelineFades[window.incomingClipID, default: []].append(
                        TimelineFade(start: window.start, end: window.end, fadeIn: true)
                    )
                    if window.usesSourceHandles {
                        let incoming = window.incomingClipID
                        let outgoing = window.outgoingClipID
                        preRollStarts[incoming] = min(preRollStarts[incoming] ?? window.start, window.start)
                        postRollEnds[outgoing] = max(postRollEnds[outgoing] ?? window.end, window.end)
                    }
                }
            }
        }
        let hasSolo = session.tracks.contains(where: \.solo)
        for lane in session.tracks where !lane.muted && lane.volume > 0 && (!hasSolo || lane.solo) {
            var audibleLane = lane
            audibleLane.clips.removeAll(where: \.muted)
            let track = playbackTrack(audibleLane, fixedParticipants: fixedParticipants)
            for index in track.clips.indices {
                let clip = track.clips[index]
                guard let source = audio[clip.source] else {
                    throw SessionIssue(message: "音軌「\(track.name)」缺少原始音檔。")
                }
                let audibleParts = try clipAudioParts(clip, original: source)
                guard !audibleParts.isEmpty else { continue }
                let fixedLeft = index > 0 && fixedByIncoming[clip.id]?.outgoingClipID == track.clips[index - 1].id
                let fixedRight = index + 1 < track.clips.count && fixedByIncoming[track.clips[index + 1].id]?.outgoingClipID == clip.id
                let leftOverlap = fixedLeft ? 0 : track.overlap(before: index)
                let rightOverlap = fixedRight ? 0 : track.overlap(before: index + 1)
                let needsIn = !fixedLeft && index > 0
                    && (track.automatic || abs(track.clips[index - 1].finish - clip.position) < 0.002)
                    && needsShortJoinFade(track.clips[index - 1], clip)
                let needsOut = !fixedRight && index + 1 < track.clips.count
                    && (track.automatic || abs(clip.finish - track.clips[index + 1].position) < 0.002)
                    && needsShortJoinFade(clip, track.clips[index + 1])
                let preRoll = max(0, clip.position - (preRollStarts[clip.id] ?? clip.position))
                let postRoll = max(0, (postRollEnds[clip.id] ?? clip.finish) - clip.finish)
                let sourceStart = preRoll > 0 ? max(0, clip.start - preRoll * clip.rate) : clip.start
                let sourceEnd = postRoll > 0 ? min(source.duration, clip.end + postRoll * clip.rate) : clip.end
                let renderPosition = preRoll > 0 ? max(0, clip.position - (clip.start - sourceStart) / clip.rate) : clip.position
                for part in audibleParts {
                    let end = part.stem == nil ? sourceEnd : min(sourceEnd, part.audio.duration)
                    let render = RenderClip(start: sourceStart, end: end,
                        fadeIn: max(clip.fadeIn, leftOverlap, needsIn ? 0.004 : 0),
                        fadeOut: max(clip.fadeOut, rightOverlap, needsOut ? 0.004 : 0), crossfade: 0,
                        rate: clip.rate, preservePitch: clip.preservePitch)
                    inputs.append(MixClip(audio: part.audio, clip: render, position: renderPosition, gain: Float(track.volume * clip.gainLinear),
                                          timelineFades: timelineFades[clip.id] ?? [],
                                          outEffect: clipOutEffect(clip, for: part, cutoff: clip.finish),
                                          trackID: track.id, djMixer: track.djMixer,
                                          gainPoints: clip.gainPoints ?? [],
                                          pan: clip.pan, panPoints: clip.panPoints ?? []))
                }
            }
        }
        let duration = session.duration
        guard duration > 0 else { throw SessionIssue(message: "目前沒有可播放的片段。") }
        let audibleEnd = inputs.map { $0.position + ($0.clip.end - $0.clip.start) / $0.clip.rate }.max() ?? 0
        if audibleEnd < duration - 0.000_001 {
            let frame = 1.0 / 48_000
            let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
            let clip = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
            inputs.append(MixClip(audio: silence, clip: clip, position: max(0, duration - frame), gain: 0))
        }
        return inputs
    }

    private func needsShortJoinFade(_ left: TimelineClip, _ right: TimelineClip) -> Bool {
        guard left.source == right.source, abs(left.end - right.start) < 0.002,
              left.rate == right.rate, left.preservePitch == right.preservePitch,
              left.stemSelection == right.stemSelection else { return true }
        let outgoingGain = left.gainDB + ClipGainEnvelope(left.gainPoints ?? []).decibels(at: left.end)
        let incomingGain = right.gainDB + ClipGainEnvelope(right.gainPoints ?? []).decibels(at: right.start)
        let outgoingPan = ClipPanEnvelope(left.panPoints ?? [], basePan: left.pan).pan(at: left.end)
        let incomingPan = ClipPanEnvelope(right.panPoints ?? [], basePan: right.pan).pan(at: right.start)
        return abs(outgoingGain - incomingGain) > 0.000_001 || abs(outgoingPan - incomingPan) > 0.000_001
    }

    private func clipAudioParts(_ clip: TimelineClip, original: SongAudio) throws -> [ClipAudioPart] {
        let media = media(clip.source)
        let audible = clip.audibleStemParts
        if let stored = clip.stemSelection, Set(stored).count != audible.count {
            throw missingStemIssue(for: clip, media: media)
        }
        guard !audible.isEmpty else { return [] }
        let required = clip.requiredStemParts
        guard !required.isEmpty else { return [ClipAudioPart(stem: nil, audio: original)] }
        guard let paths = media?.stemPaths else {
            throw missingStemIssue(for: clip, media: media)
        }
        return try StemPart.allCases.filter(required.contains).map { part in
            guard let path = paths[part.rawValue], let stem = stemAudio[path] else {
                throw missingStemIssue(for: clip, media: media)
            }
            return ClipAudioPart(stem: part, audio: stem)
        }
    }

    private func missingStemIssue(for clip: TimelineClip, media: SourceMedia?) -> SessionIssue {
        let title = media?.label ?? clip.title
        if clip.outEffectRoute != nil, clip.hasAudibleOutEffect {
            return SessionIssue(message: "「\(title)」的收尾效果需要分離音軌。請按「分離四聲部」重新準備，或將收尾效果聲部設回全曲。")
        }
        return SessionIssue(message: "「\(title)」的部分分離音軌尚未就緒。請按「分離四聲部」重新準備，或還原原始音軌。")
    }

    private func playbackTrack(_ track: TrackLane, fixedParticipants: Set<UUID>) -> TrackLane {
        // Untouched split pieces share one envelope so the splice stays inaudible, even inside a fade.
        var result = track
        result.clips.removeAll(keepingCapacity: true)
        var recent: [UUID: Int] = [:]
        for clip in track.clips {
            if let group = clip.splitGroup {
                if let index = recent[group], !fixedParticipants.contains(clip.id),
                   !fixedParticipants.contains(result.clips[index].id), result.clips[index].rejoins(clip),
                   abs(result.clips[index].finish - clip.position) < 0.000_001 {
                    result.clips[index].end = clip.end
                    result.clips[index].fadeOut = clip.fadeOut
                    continue
                }
                recent[group] = result.clips.count
            }
            result.clips.append(clip)
        }
        return result
    }

    func setMasterEffect(_ effect: MasterEffect?) {
        guard busy == nil, effect != session.masterEffect else { return }
        change(label: "調整主輸出效果") { $0.masterEffect = effect }
        if let effect {
            status = effect.bypassed ? "已旁通主輸出效果" : "主輸出效果 · \(effect.name)"
        } else {
            status = "已清除主輸出效果"
        }
    }

    var trackEffectsForRender: [UUID: TrackEffect] {
        Dictionary(session.tracks.compactMap { track in track.effect.map { (track.id, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    func setTrackEffect(_ effect: TrackEffect?, on trackID: UUID) {
        guard busy == nil, let index = session.tracks.firstIndex(where: { $0.id == trackID }),
              session.tracks[index].effect != effect else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: "調整音軌效果") { $0.tracks[index].effect = effect }
        resumeTimeline(at: resumeTime)
    }

    func setTrackDJMixer(_ mixer: TrackDJMixer, on trackID: UUID) {
        let value = mixer.normalized
        guard busy == nil, let index = session.tracks.firstIndex(where: { $0.id == trackID }),
              session.tracks[index].djMixer != value else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: "調整音軌 EQ／濾波") { $0.tracks[index].djMixer = value }
        resumeTimeline(at: resumeTime)
    }

    func setTrackDJVolume(_ volume: Double, on trackID: UUID) {
        guard volume.isFinite else { return }
        let value = min(1.5, max(0, volume))
        guard busy == nil, let index = session.tracks.firstIndex(where: { $0.id == trackID }),
              session.tracks[index].volume != value else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: "調整音軌音量") { $0.tracks[index].volume = value }
        resumeTimeline(at: resumeTime)
    }

    private nonisolated static func renderMix(_ inputs: [MixClip], to url: URL, effect: MasterEffect?,
                                               trackEffects: [UUID: TrackEffect] = [:], meter: Bool = false,
                                               floatingPointOutput: Bool = false)
        async throws -> (duration: Double, levels: [UUID: TrackLevelEnvelope]) {
        let prepared = try await TrackEffectRender.inputs(inputs, effects: trackEffects)
        let active = effect.flatMap { $0.bypassed ? nil : $0 }
        let dry = active == nil ? url : FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBlocks-MainOut-\(UUID().uuidString).wav")
        defer { if active != nil { try? FileManager.default.removeItem(at: dry) } }
        let result = meter ? try AudioIO.mixWithTrackLevels(prepared, to: dry)
                           : (duration: try AudioIO.mix(prepared, to: dry, floatingPointOutput: floatingPointOutput), levels: [:])
        if let active {
            let length = try await MasterAudioUnit.render(source: dry, to: url, effect: active,
                                                          floatingPointOutput: floatingPointOutput)
            return (length, result.levels)
        }
        return result
    }

    func export() {
        let raw = UserDefaults.standard.string(forKey: "beatblocks.exportFormat") ?? ""
        export(format: SessionExportFormat(rawValue: raw) ?? .wav)
    }

    func export(format: SessionExportFormat) {
        guard busy == nil, session.duration > 0 else { return }
        exportFormatForOptions = format
        exportOptionsPresented = true
    }

    func makeExportOptions() -> SessionExportOptions {
        let manager = FileManager.default
        let directory = file.flatMap(SessionPackage.mergedDirectory(for:))
            ?? file?.deletingLastPathComponent()
            ?? manager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser
        let name = file?.deletingPathExtension().lastPathComponent ?? selectedSource?.label ?? "BeatBlocks Studio"
        return SessionExportOptions(filename: name + "-混音", directory: directory.path, format: exportFormatForOptions)
    }

    var exportSelectionRange: Range<Double>? {
        let clips = selectedClips
        guard let start = clips.map(\.position).min(), let end = clips.map(\.finish).max(),
              start.isFinite, end.isFinite, end > start else { return nil }
        return start..<end
    }

    @discardableResult
    func performExport(_ options: SessionExportOptions) -> Bool {
        guard busy == nil, session.duration > 0, let url = options.outputURL, canWrite(url) else { return false }
        var isDirectory: ObjCBool = false
        let folder = url.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            error = "請選擇已存在的匯出資料夾。"
            return false
        }
        let range: Range<Double>?
        if options.timeRange == .selection {
            guard let selection = exportSelectionRange else { return false }
            range = selection
        } else {
            range = nil
        }
        do {
            let inputs = try mixInputs()
            let effect = session.masterEffect
            let trackEffects = trackEffectsForRender
            let markers = options.includeMarkers ? exportMarkers() : []
            let replaceExisting = FileManager.default.fileExists(atPath: url.path)
            if replaceExisting {
                let prompt = NSAlert()
                prompt.messageText = "要取代「\(url.lastPathComponent)」嗎？"
                prompt.informativeText = "成功匯出後會取代既有檔案。"
                prompt.addButton(withTitle: "取代")
                prompt.addButton(withTitle: "取消")
                guard prompt.runModal() == .alertFirstButtonReturn else { return false }
            }
            exportOptionsPresented = false
            busy = "正在輸出混音"
            Task {
                defer { busy = nil }
                do {
                    let duration = try await Task.detached(priority: .userInitiated) {
                        let wave = FileManager.default.temporaryDirectory.appendingPathComponent("BeatBlocks-Export-\(UUID()).wav")
                        defer { try? FileManager.default.removeItem(at: wave) }
                        let useFloat = options.format == .wav && options.bitDepth == .float32
                        _ = try await Self.renderMix(inputs, to: wave, effect: effect, trackEffects: trackEffects,
                                                     floatingPointOutput: useFloat)
                        return try SessionExport.write(mix: wave, to: url, options: options, range: range, markers: markers,
                                                       replaceExisting: replaceExisting)
                    }.value
                    status = "已輸出 \(url.lastPathComponent)・\(formatTime(duration))"
                    switch options.completionAction {
                    case .none: break
                    case .reveal: NSWorkspace.shared.activateFileViewerSelecting([url])
                    case .open: NSWorkspace.shared.open(url)
                    }
                } catch { self.error = error.localizedDescription }
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func exportMarkers() -> [ExportMarker] {
        var markers = session.markers.map { ExportMarker(time: $0.time, title: $0.title) }
        for clip in session.tracks.flatMap(\.clips) {
            let sourceMarkers = media(clip.source)?.sourceMarkers ?? []
            for marker in sourceMarkers where marker.time >= clip.start && marker.time < clip.end {
                markers.append(ExportMarker(time: clip.position + (marker.time - clip.start) / clip.rate, title: marker.title))
            }
        }
        return markers
    }

    func play() {
        guard busy == nil else { return }
        if playing && !previewingSource { pause(); return }
        playTimeline(at: playhead)
    }

    private func resumeTimeline(at time: Double?) {
        guard busy == nil, let time,
              time < playbackDuration || trackEffectsForRender.values.contains(where: { !$0.bypassed }) else { return }
        seek(time)
        playTimeline(at: time, restartAtEnd: false)
    }

    private func playTimeline(at time: Double, restartAtEnd: Bool = true) {
        if cacheMatchesSession, let previewURL {
            startPlayer(previewURL, at: time, restartAtEnd: restartAtEnd)
            return
        }
        do {
            let inputs = try mixInputs()
            let effect = session.masterEffect
            let trackEffects = trackEffectsForRender
            let target = tempAudioURL()
            busy = "正在準備時間軸試聽"
            stop()
            let revision = transportRevision
            Task {
                defer { busy = nil }
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try await Self.renderMix(inputs, to: target, effect: effect, trackEffects: trackEffects, meter: true)
                    }.value
                    guard transportRevision == revision else {
                        try? FileManager.default.removeItem(at: target)
                        return
                    }
                    replacePreview(with: target)
                    previewTrackLevels = result.levels
                    renderedTimelineDuration = result.duration
                    cacheMatchesSession = true
                    startPlayer(target, at: time, restartAtEnd: restartAtEnd)
                } catch {
                    if transportRevision == revision { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func togglePlayback() {
        guard busy == nil else { return }
        guard previewingSource, let player else {
            play()
            return
        }
        if playing {
            pause()
        } else {
            playing = player.play()
            if !playing { error = "無法繼續播放，請確認 Mac 的音訊輸出。" }
        }
    }

    func preview(_ segment: SourceSegment) {
        guard busy == nil, let source = selectedSource, let song = audio[source.id] else { return }
        let clip = RenderClip(start: segment.start, end: segment.end, fadeIn: 0.012, fadeOut: 0.020, crossfade: 0)
        previewAudio(clip, from: song)
    }

    func previewClip(_ id: UUID) {
        guard busy == nil, let clip = timelineClip(id), let song = audio[clip.source] else { return }
        if !clip.muted && clip.stemSelection == nil && !clip.hasAudibleOutEffect && clip.gainDB == 0
            && (clip.gainPoints ?? []).isEmpty && clip.pan == 0 && (clip.panPoints ?? []).isEmpty {
            let render = RenderClip(start: clip.start, end: clip.end, fadeIn: clip.fadeIn, fadeOut: clip.fadeOut,
                                    crossfade: 0, rate: clip.rate, preservePitch: clip.preservePitch)
            previewAudio(render, from: song)
            return
        }

        do {
            let isolated = clip.muted ? [] : try clipAudioParts(clip, original: song)
            let inputs = clipAuditionInputs(clip, parts: isolated)
            prepareAudition { url in _ = try AudioIO.mix(inputs, to: url) }
        } catch { self.error = error.localizedDescription }
    }

    private func previewAudio(_ clip: RenderClip, from song: SongAudio) {
        prepareAudition { url in _ = try AudioIO.render(song, clips: [clip], to: url) }
    }

    private func clipAuditionInputs(_ clip: TimelineClip, parts: [ClipAudioPart]) -> [MixClip] {
        var inputs = parts.map { part -> MixClip in
            let render = RenderClip(start: clip.start, end: min(clip.end, part.audio.duration),
                                    fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, crossfade: 0,
                                    rate: clip.rate, preservePitch: clip.preservePitch)
            return MixClip(audio: part.audio, clip: render, position: 0, gain: Float(clip.gainLinear),
                           outEffect: clipOutEffect(clip, for: part, cutoff: clip.duration),
                           gainPoints: clip.gainPoints ?? [], pan: clip.pan, panPoints: clip.panPoints ?? [])
        }
        let audibleEnd = inputs.map { ($0.clip.end - $0.clip.start) / $0.clip.rate }.max() ?? 0
        if audibleEnd < clip.duration - 0.000_001 {
            let frame = 1.0 / 48_000
            let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
            let tail = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
            inputs.append(MixClip(audio: silence, clip: tail, position: max(0, clip.duration - frame), gain: 0))
        }
        return inputs
    }

    private func prepareAudition(label: String = "正在準備段落試聽",
                                 _ render: @escaping @Sendable (URL) throws -> Void) {
        stop()
        let revision = transportRevision
        let target = tempAudioURL()
        busy = label
        Task {
            defer { busy = nil }
            do {
                try await Task.detached(priority: .userInitiated) { try render(target) }.value
                guard revision == transportRevision else {
                    try? FileManager.default.removeItem(at: target)
                    return
                }
                replacePreview(with: target)
                cacheMatchesSession = false
                startPlayer(target, at: 0, source: true)
            } catch {
                try? FileManager.default.removeItem(at: target)
                if revision == transportRevision { self.error = error.localizedDescription }
            }
        }
    }

    func seek(_ time: Double) {
        guard time.isFinite else { return }
        playhead = boundedPosition(time)
        if !previewingSource, let player {
            player.currentTime = min(playhead, player.duration)
        }
    }

    func playOriginalSource(_ sourceID: UUID, at seconds: Double) {
        guard busy == nil, seconds.isFinite, let source = media(sourceID) else { return }
        let position = min(max(0, seconds), max(0, source.duration - 0.001))
        startPlayer(URL(fileURLWithPath: source.path), at: position, source: true)
    }

    func playAdjustedSource(_ sourceID: UUID, at seconds: Double, settings: SourceAuditionSettings) {
        guard busy == nil, seconds.isFinite, (0.5...2).contains(settings.rate),
              (0...1.5).contains(settings.volume), let source = media(sourceID), let song = audio[sourceID] else { return }
        if settings.rate == 1, settings.volume == 1, settings.mixer == TrackDJMixer() {
            playOriginalSource(sourceID, at: seconds)
            return
        }

        let position = min(max(0, seconds), max(0, source.duration - 0.001)) / settings.rate
        if let cached = sourceAuditionCache, cached.sourceID == sourceID, cached.path == source.path,
           cached.settings == settings, FileManager.default.fileExists(atPath: cached.url.path) {
            startPlayer(cached.url, at: position, source: true, sourceRate: settings.rate)
            return
        }

        let clip = RenderClip(start: 0, end: song.duration, fadeIn: 0, fadeOut: 0, crossfade: 0,
                              rate: settings.rate, preservePitch: settings.preservePitch)
        let input = MixClip(audio: song, clip: clip, position: 0, gain: Float(settings.volume),
                            trackID: sourceID, djMixer: settings.mixer)
        stop()
        let revision = transportRevision
        let url = tempAudioURL()
        busy = "正在準備單曲 DJ 試聽"
        Task {
            defer { busy = nil }
            do {
                _ = try await Task.detached(priority: .userInitiated) { try AudioIO.mix([input], to: url) }.value
                guard revision == transportRevision else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                if let previous = sourceAuditionCache?.url { try? FileManager.default.removeItem(at: previous) }
                sourceAuditionCache = (sourceID, source.path, settings, url)
                startPlayer(url, at: position, source: true, sourceRate: settings.rate)
            } catch {
                try? FileManager.default.removeItem(at: url)
                if revision == transportRevision { self.error = error.localizedDescription }
            }
        }
    }

    func seekSourcePreview(_ time: Double) {
        guard previewingSource, time.isFinite, let player else { return }
        player.currentTime = min(max(time / sourceAuditionRate, 0), max(0, player.duration - 0.001))
    }

    func tick() {
        guard playing, let player else { return }
        if !player.isPlaying {
            if !previewingSource { playhead = 0 }
            stop()
        } else {
            if !previewingSource {
                playhead = player.currentTime
                let next = previewTrackLevels.mapValues { $0.levels(at: playhead) }
                if next != trackOutputLevels { trackOutputLevels = next }
            }
            player.updateMeters()
            let left = max(-60, min(0, player.peakPower(forChannel: 0)))
            let right = player.numberOfChannels > 1 ? max(-60, min(0, player.peakPower(forChannel: 1))) : left
            outputLevels = [left, right]
        }
    }

    func stop() {
        transportRevision &+= 1
        stopPlayer()
    }

    private func stopPlayer() {
        player?.stop()
        player = nil
        playing = false
        previewingSource = false
        outputLevels = [-60, -60]
        trackOutputLevels = [:]
    }

    private func pause() {
        player?.pause()
        playing = false
        outputLevels = [-60, -60]
        trackOutputLevels = [:]
    }

    private func startPlayer(_ url: URL, at time: Double, source: Bool = false, restartAtEnd: Bool = true,
                             sourceRate: Double = 1) {
        do {
            let candidate = try AVAudioPlayer(contentsOf: url)
            if !restartAtEnd && time >= candidate.duration { return }
            candidate.currentTime = time < candidate.duration ? time : 0
            candidate.isMeteringEnabled = true
            stop()
            player = candidate
            previewingSource = source
            sourceAuditionRate = sourceRate
            playing = candidate.play()
            if !playing { error = "無法開始播放，請確認 Mac 的音訊輸出。" }
        } catch { self.error = error.localizedDescription }
    }

    private func tempAudioURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("beatblocks-\(UUID()).wav")
    }

    private func replacePreview(with url: URL) {
        if let previewURL { try? FileManager.default.removeItem(at: previewURL) }
        previewURL = url
    }
}

extension SessionModel {
    var arrangement: ArrangementProject { session.arrangement ?? ArrangementProject() }

    private func editArrangement(_ label: String, _ edit: (inout ArrangementProject) -> Void) {
        guard busy == nil else { return }
        let before = arrangement
        var result = before
        edit(&result)
        guard result != before else { return }
        change(label: label, affectsAudio: false) {
            $0.arrangement = result == ArrangementProject() ? nil : result
        }
    }

    func setArrangementBPM(_ bpm: Double) {
        guard ArrangementProject.bpmRange.contains(bpm) else { return }
        editArrangement("調整編排 BPM") { $0.bpm = bpm }
    }

    @discardableResult
    func assignArrangementPad(_ index: Int, sourceID: UUID, start: Double, end: Double) -> Bool {
        let sample = ArrangementSample(sourceID: sourceID, start: start, end: end)
        guard busy == nil, arrangement.pads.indices.contains(index), let source = media(sourceID),
              sample.fits(in: min(source.duration, audio[sourceID]?.duration ?? source.duration)) else {
            status = "請選取音檔內至少 10 毫秒的取樣範圍。"
            return false
        }
        editArrangement("設定取樣墊") { $0.pads[index] = sample }
        status = "已指派取樣墊 \(index + 1)・\(source.label)"
        return true
    }

    @discardableResult
    func assignSelectedArrangementPad(_ index: Int) -> Bool {
        guard let clip = selectedClip else {
            status = "請先在多軌選取片段，或指定原音範圍。"
            return false
        }
        return assignArrangementPad(index, sourceID: clip.source, start: clip.start, end: clip.end)
    }

    @discardableResult
    func autoFillSelectedArrangementPads() -> Int {
        guard let clip = selectedClip else {
            status = "請先在多軌選取片段，或指定原音範圍。"
            return 0
        }
        return autoFillArrangementPads(sourceID: clip.source, start: clip.start, end: clip.end)
    }

    @discardableResult
    func autoFillArrangementPads(sourceID: UUID, start: Double, end: Double) -> Int {
        guard busy == nil, let source = media(sourceID),
              let bpm = source.bpm, (20...400).contains(bpm),
              source.firstBeat.isFinite, source.firstBeat >= 0, source.firstBeat < source.duration else {
            status = "請先分析或校正原音的 BPM 與第一拍。"
            return 0
        }
        let range = ArrangementSample(sourceID: sourceID, start: start, end: end)
        guard range.fits(in: min(source.duration, audio[sourceID]?.duration ?? source.duration)) else {
            status = "請指定原音內的有效取樣範圍。"
            return 0
        }
        let openPads = arrangement.pads.indices.filter { arrangement.pads[$0] == nil }.prefix(8)
        guard !openPads.isEmpty else {
            status = "取樣墊已滿，請先清除一個取樣墊。"
            return 0
        }
        let beat = 60 / bpm
        let first = source.firstBeat + ceil((start - source.firstBeat) / beat - 0.000_000_001) * beat
        let chops = openPads.enumerated().compactMap { offset, pad -> (Int, ArrangementSample)? in
            let begin = first + Double(offset) * beat
            guard begin + beat <= end + 0.000_000_001 else { return nil }
            return (pad, ArrangementSample(sourceID: sourceID, start: max(start, begin),
                                           end: min(end, begin + beat)))
        }
        guard !chops.isEmpty else {
            status = "選取範圍裡沒有完整的一拍。"
            return 0
        }
        editArrangement("按拍點切分取樣") { project in
            for (pad, sample) in chops { project.pads[pad] = sample }
        }
        status = "已填入 \(chops.count) 個取樣墊"
        return chops.count
    }

    func clearArrangementPad(_ index: Int) {
        guard arrangement.pads.indices.contains(index) else { return }
        editArrangement("清除取樣墊") { project in
            project.pads[index] = nil
            for i in project.scenes.indices {
                project.scenes[i].hits = project.scenes[i].hits.filter { $0.pad != index }
            }
        }
    }

    @discardableResult
    func addArrangementScene(name: String? = nil, bars: Int = 1) -> UUID? {
        guard busy == nil, ArrangementProject.barOptions.contains(bars),
              arrangement.scenes.count < ArrangementProject.maximumScenes else { return nil }
        let names = Set(arrangement.scenes.map(\.name))
        var number = 1
        while names.contains("場景 \(number)") { number += 1 }
        let scene = ArrangementScene(name: name.flatMap(ArrangementProject.sceneName) ?? "場景 \(number)", bars: bars)
        editArrangement("加入編排場景") { $0.scenes.append(scene) }
        return scene.id
    }

    func updateArrangementScene(_ id: UUID, name: String? = nil, bars: Int? = nil) {
        editArrangement("調整編排場景") { project in
            guard let index = project.scenes.firstIndex(where: { $0.id == id }) else { return }
            var scene = project.scenes[index]
            if let name = name.flatMap(ArrangementProject.sceneName) { scene.name = name }
            if let bars, ArrangementProject.barOptions.contains(bars), bars != scene.bars {
                scene.bars = bars
                scene.hits = scene.hits.filter { $0.step < scene.stepCount }
            }
            project.scenes[index] = scene
        }
    }

    func removeArrangementScene(_ id: UUID) {
        editArrangement("刪除編排場景") {
            $0.scenes.removeAll { $0.id == id }
            $0.song.removeAll { $0.sceneID == id }
        }
    }

    func toggleArrangementStep(sceneID: UUID, pad: Int, step: Int) {
        editArrangement("切換編排節拍") { project in
            guard project.pads.indices.contains(pad), project.pads[pad] != nil,
                  let index = project.scenes.firstIndex(where: { $0.id == sceneID }),
                  (0..<project.scenes[index].stepCount).contains(step) else { return }
            let hit = ArrangementHit(pad: pad, step: step)
            if project.scenes[index].hits.remove(hit) == nil { project.scenes[index].hits.insert(hit) }
        }
    }

    func appendArrangementScene(_ id: UUID) {
        editArrangement("把場景加入歌曲順序") { project in
            guard project.song.count < ArrangementProject.maximumSongEntries,
                  project.scenes.contains(where: { $0.id == id }) else { return }
            project.song.append(ArrangementSongEntry(sceneID: id))
        }
    }

    func setArrangementRepeat(_ id: UUID, count: Int) {
        guard ArrangementProject.repeatRange.contains(count) else { return }
        editArrangement("調整場景重複次數") { project in
            guard let index = project.song.firstIndex(where: { $0.id == id }) else { return }
            project.song[index].repeats = count
        }
    }

    func moveArrangementSongEntry(_ id: UUID, offset: Int) {
        guard offset == -1 || offset == 1 else { return }
        editArrangement("移動歌曲順序") { project in
            guard let index = project.song.firstIndex(where: { $0.id == id }),
                  project.song.indices.contains(index + offset) else { return }
            project.song.swapAt(index, index + offset)
        }
    }

    func removeArrangementSongEntry(_ id: UUID) {
        editArrangement("移除歌曲順序項目") { $0.song.removeAll { $0.id == id } }
    }

    func previewArrangementPad(_ index: Int) {
        guard busy == nil, arrangement.pads.indices.contains(index),
              let sample = arrangement.pads[index], let song = audio[sample.sourceID],
              sample.fits(in: song.duration) else {
            status = "這個取樣墊還沒有可播放的音訊。"
            return
        }
        let clip = RenderClip(start: sample.start, end: sample.end, fadeIn: 0, fadeOut: 0, crossfade: 0)
        prepareAudition(label: "正在準備取樣試聽") { url in
            _ = try AudioIO.render(song, clips: [clip], to: url)
        }
    }

    func previewArrangement(_ playback: ArrangementPlayback) {
        guard let plan = playableArrangement(playback) else { return }
        var inputs = plan.hits.compactMap { hit -> MixClip? in
            guard let song = audio[hit.sample.sourceID] else { return nil }
            let range = RenderClip(start: hit.sample.start, end: hit.sample.end,
                                   fadeIn: hit.edgeFade, fadeOut: hit.edgeFade, crossfade: 0)
            return MixClip(audio: song, clip: range, position: hit.position, gain: 1)
        }
        let frame = 1.0 / 48_000
        let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
        let tail = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
        inputs.append(MixClip(audio: silence, clip: tail, position: plan.duration - frame, gain: 0))
        let mix = inputs
        prepareAudition(label: "正在準備編排試聽") { url in _ = try AudioIO.mix(mix, to: url) }
    }

    @discardableResult
    func insertArrangement(_ playback: ArrangementPlayback, at position: Double? = nil) -> Bool {
        guard let plan = playableArrangement(playback) else { return false }
        let start = position ?? currentTimelineTime
        let end = start + plan.duration
        guard start.isFinite, start >= 0, end <= 3600 else {
            status = "編排超出時間軸範圍，請先移動播放頭。"
            return false
        }

        let byPad = Dictionary(grouping: plan.hits, by: \.pad)
        var trackNames = Set(session.tracks.map(\.name))
        let lanes = byPad.keys.sorted().compactMap { pad -> TrackLane? in
            guard let hits = byPad[pad], let first = hits.first, let source = media(first.sample.sourceID) else { return nil }
            let base = "Pad \(pad + 1)・\(source.label)"
            var name = base
            var number = 2
            while trackNames.contains(name) {
                name = "\(base) \(number)"
                number += 1
            }
            trackNames.insert(name)
            let clips = hits.map { hit in
                TimelineClip(source: hit.sample.sourceID, title: source.label, start: hit.sample.start,
                             end: hit.sample.end, position: start + hit.position,
                             fadeIn: hit.edgeFade, fadeOut: hit.edgeFade, transition: 0)
            }
            return TrackLane(name: name, clips: clips, beatLocked: false)
        }
        guard let firstLane = lanes.first, let firstClip = firstLane.clips.first else { return false }
        let clipIDs = Set(lanes.flatMap(\.clips).map(\.id))
        let lastHit = plan.hits.lazy.map(\.finish).max() ?? 0
        change(label: "將編排加入多軌") { project in
            project.tracks.append(contentsOf: lanes)
            if lastHit < plan.duration - 0.000_001,
               !project.markers.contains(where: { abs($0.time - end) < 0.001 }) {
                project.markers.append(SessionMarker(time: end, title: "編排結尾"))
                project.markers.sort { $0.time < $1.time }
            }
            sourceID = firstClip.source
            assignSelection(clipIDs, primary: firstClip.id, track: firstLane.id)
        }
        status = "已將 \(clipIDs.count) 個取樣片段加入多軌"
        return true
    }

    private func playableArrangement(_ playback: ArrangementPlayback) -> ArrangementPlan? {
        guard busy == nil else { return nil }
        guard let plan = arrangement.plan(for: playback) else {
            status = "請先加入有效場景。編排試聽最長 10 分鐘。"
            return nil
        }
        guard !plan.hits.isEmpty else {
            status = "請先加入取樣，並在場景設定至少一個節拍。"
            return nil
        }
        guard plan.hits.allSatisfy({ hit in
            audio[hit.sample.sourceID].map { hit.sample.fits(in: $0.duration) } ?? false
        }) else {
            status = "編排中有取樣的原始音檔或音訊範圍已失效。"
            return nil
        }
        return plan
    }
}

func formatTime(_ seconds: Double, precise: Bool = false) -> String {
    let value = max(0, seconds)
    let minutes = Int(value) / 60
    let remainder = value - Double(minutes * 60)
    return precise
        ? String(format: "%d:%06.3f", minutes, remainder)
        : String(format: "%d:%04.1f", minutes, remainder)
}
