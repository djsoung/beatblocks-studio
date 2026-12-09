import AppKit
import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let beatBlocksSession = UTType(exportedAs: "local.djsoung.beatblocks.session", conformingTo: .json)
    static let beatBlocksAuditionSession = UTType(importedAs: "local.djsoung.beatblocks.audition-session",
                                                 conformingTo: .xml)
    static var auditionSessionTypes: [UTType] {
        guard let registered = UTType(filenameExtension: "sesx"), registered != beatBlocksAuditionSession else {
            return [beatBlocksAuditionSession]
        }
        return [beatBlocksAuditionSession, registered]
    }
}

extension SessionMediaStorage {
    var optionTitle: String {
        switch self {
        case .copyInProject: "複製音檔到 Conformed Files"
        case .referenceOriginal: "保留音檔原位"
        }
    }
}

private extension ClipContinuousSettings {
    var forPlayback: Self {
        var settings = normalized
        // Lite renders the original mix while the project keeps any PRO Stem routing.
        if !BuildEdition.isPro { settings.route = nil }
        return settings
    }
}

struct SourceAuditionSettings: Equatable, Sendable {
    var mixer = TrackDJMixer()
    var rate = 1.0
    var preservePitch = true
    var volume = 1.0
    var continuousFX = ClipContinuousSettings()
    var insertEffect: TrackEffect?
    var mastering = MasteringSettings()

    var activeContinuousFX: ClipContinuousSettings { continuousFX.forPlayback }

    var activeInsertEffect: TrackEffect? { BuildEdition.isPro ? insertEffect : nil }

    var hasEffects: Bool {
        activeInsertEffect?.bypassed == false || activeContinuousFX.audible || (BuildEdition.isPro && mastering.isActive)
    }
}

struct SourceStemAudition: Equatable, Sendable {
    let sourceID: UUID
    let part: StemPart
    let range: ClosedRange<Double>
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
    var wholeSongStemParts: Set<StemPart>?
    var sourceMarkers: [SessionMarker]?
    var djCueTimes: [Double?]?
    var segments: [SourceSegment]
    var waveform: [Float]
    var preservesMixHeadroom: Bool?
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
    var fadeInBend: Double?
    var fadeOutBend: Double?
    var transition = 0.024
    var manualCrossfade: Bool?
    var crossfadeFrom: UUID?
    var crossfadeWidth: Double?
    var crossfadeBend: Double?
    var splitGroup: UUID?
    var clipGroup: UUID?
    var mutedSetting: Bool?
    var analyzedRange: AnalyzedClipRange?
    /// Source-coordinate anchor so the grid follows the clip when it is moved, trimmed, split or stretched.
    var beatGridOriginSourceTime: Double?
    var rateSetting: Double?
    var pitchLockSetting: Bool?
    var stemSelection: [String]?
    var outPreset: ClipOutPreset?
    var continuousFX: ClipContinuousSettings?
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
    fileprivate var manualBeatGridOrigin: Double? {
        guard let beatGridOriginSourceTime, beatGridOriginSourceTime.isFinite else { return nil }
        return beatGridOriginSourceTime
    }
    var audibleStemParts: Set<StemPart> {
        guard BuildEdition.isPro else { return Set(StemPart.allCases) }
        return stemSelection.map { Set($0.compactMap(StemPart.init(rawValue:))) } ?? Set(StemPart.allCases)
    }
    var isOutEffectEnabled: Bool { outPreset != nil && outEffectEnabled != false }
    var hasAudibleOutEffect: Bool { !muted && hasRoutedOutEffect }
    var continuousFXSettings: ClipContinuousSettings { continuousFX?.normalized ?? ClipContinuousSettings() }
    fileprivate var activeContinuousFX: ClipContinuousSettings {
        (continuousFX ?? ClipContinuousSettings()).forPlayback
    }
    var hasAudibleContinuousEffect: Bool {
        let settings = activeContinuousFX
        return !muted && settings.audible && !audibleStemParts.isEmpty
            && (settings.route.map { !$0.isDisjoint(with: audibleStemParts) } ?? true)
    }

    private var hasRoutedOutEffect: Bool {
        let audible = audibleStemParts
        guard BuildEdition.isPro, isOutEffectEnabled, outEffectStrength > 0, !audible.isEmpty else { return false }
        return outEffectRoute.map { !$0.isDisjoint(with: audible) } ?? true
    }
    var requiredStemParts: Set<StemPart> {
        guard BuildEdition.isPro else { return [] }
        let audible = audibleStemParts
        let needsRoutedEffect = (outEffectRoute != nil && hasRoutedOutEffect)
            || (activeContinuousFX.route != nil && hasAudibleContinuousEffect)
        return audible.count < StemPart.allCases.count || needsRoutedEffect ? audible : []
    }

    fileprivate func inheritingStems(from source: SourceMedia?) -> TimelineClip {
        guard BuildEdition.isPro, stemSelection == nil, let parts = source?.wholeSongStemParts else { return self }
        var clip = self
        clip.stemSelection = parts.map(\.rawValue).sorted()
        return clip
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, title, start, end, position, fadeIn, fadeOut, transition
        case manualCrossfade, crossfadeFrom, crossfadeWidth, splitGroup, stemSelection, outPreset
        case fadeInBend, fadeOutBend, crossfadeBend
        case clipGroup
        case mutedSetting = "muted"
        case analyzedRange, beatGridOriginSourceTime
        case outBeatDivision, outEffectRoute, outEffectEnabled, continuousFX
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
        return splitGroup == right.splitGroup && outPreset == nil && right.outPreset == nil
            && isSeamlessContinuation(by: right)
    }

    fileprivate func isSeamlessContinuation(by right: TimelineClip) -> Bool {
        source == right.source
            && rate == right.rate && preservePitch == right.preservePitch
            && muted == right.muted
            && stemSelection == right.stemSelection
            && continuousFXSettings == right.continuousFXSettings
            && gainDB == right.gainDB
            && sharesGainEnvelope(with: right)
            && sharesPanEnvelope(with: right)
            && abs(end - right.start) < 0.000_001 && fadeOut == 0
            && right.fadeIn == 0 && right.transition == 0
    }
}

struct EightCountSlice: Identifiable, Equatable, Sendable {
    let index: Int
    let start: Double
    let end: Double
    let isPartial: Bool
    var id: Int { index }
}

enum ClipSelectionMode {
    case replace, extend, toggle
}

struct TimelineClipPlacement: Identifiable, Equatable, Sendable {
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

struct TimelineRazorCut: Equatable {
    let time: Double
    let sourceTime: Double
    let snapped: Bool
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
    let bend: Double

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

    mutating func reflow(startingAt previousStart: Double? = nil, keepingPositions anchored: Set<UUID>) {
        guard automatic, let first = clips.first else { return }
        let start = previousStart ?? first.position
        for index in clips.indices where !anchored.contains(clips[index].id) {
            clips[index].position = index > 0
                ? clips[index - 1].finish - plannedOverlap(before: index)
                : start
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
    var mastering: MasteringSettings?
    var mediaStorage: SessionMediaStorage?
    private var storedMasterVolume: Double?
    var masterVolume: Double {
        get { storedMasterVolume ?? 1 }
        set {
            let value = Self.normalizedMasterVolume(newValue)
            storedMasterVolume = value == 1 ? nil : value
        }
    }
    var duration: Double { tracks.flatMap(\.clips).map(\.finish).max() ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case version, sources, tracks, markers, masterEffect, arrangement, mastering, mediaStorage
        case storedMasterVolume = "masterVolume"
    }

    init(version: Int = 1, sources: [SourceMedia] = [],
         tracks: [TrackLane] = [TrackLane(name: "編舞音軌"), TrackLane(name: "音軌 2", automatic: false)],
         markers: [SessionMarker] = [], masterEffect: MasterEffect? = nil, arrangement: ArrangementProject? = nil,
         mastering: MasteringSettings? = nil, masterVolume: Double = 1) {
        self.version = version
        self.sources = sources
        self.tracks = tracks
        self.markers = markers
        self.masterEffect = masterEffect
        self.arrangement = arrangement
        self.mastering = mastering
        self.masterVolume = masterVolume
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        sources = try values.decode([SourceMedia].self, forKey: .sources)
        tracks = try values.decode([TrackLane].self, forKey: .tracks)
        markers = try values.decodeIfPresent([SessionMarker].self, forKey: .markers) ?? []
        masterEffect = try values.decodeIfPresent(MasterEffect.self, forKey: .masterEffect)
        mastering = try values.decodeIfPresent(MasteringSettings.self, forKey: .mastering)
        mediaStorage = try? values.decode(SessionMediaStorage.self, forKey: .mediaStorage)
        let sourceDurations = Dictionary(sources.map { ($0.id, $0.duration) }, uniquingKeysWith: min)
        arrangement = (try? values.decode(ArrangementProject.self, forKey: .arrangement))?
            .keepingSamples(in: sourceDurations)
        masterVolume = (try? values.decode(Double.self, forKey: .storedMasterVolume)) ?? 1
    }

    fileprivate static func normalizedMasterVolume(_ value: Double) -> Double {
        value.isFinite ? min(1.5, max(0, value)) : 1
    }
}

struct SessionIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class PlaybackMeters: ObservableObject {
    @Published private(set) var output: [Float] = [-60, -60]
    @Published private(set) var tracks: [UUID: [Float]] = [:]

    func updateOutput(left: Float, right: Float) {
        if output[0] != left || output[1] != right { output = [left, right] }
    }

    func updateTracks(_ values: [UUID: [Float]]) {
        if tracks != values { tracks = values }
    }

    func clear() {
        updateOutput(left: -60, right: -60)
        updateTracks([:])
    }
}

struct SessionHistoryRow: Identifiable {
    enum ID: Hashable {
        case earliest
        case edit(UUID)
    }

    let id: ID
    let label: String
    var isCurrent = false
    var isRedo = false
}

@MainActor
final class SessionModel: ObservableObject {
    private struct CrossfadePair {
        let outgoing: TimelineClipPlacement
        let incoming: TimelineClipPlacement

        func window(width: Double?, fixed: Bool, bend: Double = 0,
                    outgoingSourceEnd: Double? = nil) -> CrossfadeWindow? {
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
                                       end: centeredStart + effective, isFixed: fixed, touchingJoin: nil, bend: bend)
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
                                   end: join + effective - beforeUsed, isFixed: fixed, touchingJoin: join, bend: bend)
        }
    }

    private struct ImportQueue {
        var files: [(url: URL, seedTimeline: Bool, access: SandboxFileAccess.Access)] = []
        var paths: Set<String> = []
        var next = 0
    }

    private enum ArrangementAudition: Equatable {
        case pad(Int)
        case playback(ArrangementPlayback)
    }

    private struct ClipboardClip {
        let laneOffset: Int
        let clip: TimelineClip
    }

    private struct HistorySnapshot {
        var project: MusicSession
        let selection: Set<UUID>
        let primary: UUID?
        let track: UUID?
        let source: UUID?
    }

    private struct HistoryEntry {
        let id = UUID()
        let affectsAudio: Bool
        let label: String
        var snapshot: HistorySnapshot

        var project: MusicSession {
            get { snapshot.project }
            set { snapshot.project = newValue }
        }
    }

    private struct ClipAudioPart {
        let stem: StemPart?
        let audio: SongAudio
    }

    private struct ClipAudioGroup {
        let audio: SongAudio
        var additionalAudio: [SongAudio] = []
        let outEffect: ClipOutEffect?
        let continuousEffect: ClipContinuousEffect?

        func canAdd(_ part: SongAudio, out: ClipOutEffect?, continuous: ClipContinuousEffect?) -> Bool {
            (1...2).contains(audio.channels.count) && audio.channels.count == part.channels.count
                && audio.sampleRate == part.sampleRate && audio.duration == part.duration
                && outEffect == out && continuousEffect?.settings == continuous?.settings
                && continuousEffect?.beatLength == continuous?.beatLength
        }
    }

    private func groupClipAudio(_ parts: [ClipAudioPart], combining: Bool,
                                out: (ClipAudioPart) -> ClipOutEffect? = { _ in nil },
                                continuous: (ClipAudioPart) -> ClipContinuousEffect?) -> [ClipAudioGroup] {
        var groups: [ClipAudioGroup] = []
        for part in parts {
            let partOut = out(part)
            let partContinuous = continuous(part)
            if combining, let index = groups.firstIndex(where: {
                $0.canAdd(part.audio, out: partOut, continuous: partContinuous)
            }) {
                groups[index].additionalAudio.append(part.audio)
            } else {
                groups.append(ClipAudioGroup(audio: part.audio, outEffect: partOut, continuousEffect: partContinuous))
            }
        }
        return groups
    }

    @Published private(set) var session = MusicSession() {
        didSet {
            cachedMovePlan = nil
            cachedTimelinePlacements = nil
            cachedClipEdges = nil
        }
    }
    @Published var sourceID: UUID? {
        didSet {
            if sourceID != oldValue {
                clearSourceMasteringMonitor()
                cancelSourceMasteringAnalysis()
            }
        }
    }
    @Published var trackID: UUID?
    @Published private(set) var clipID: UUID?
    @Published private(set) var selectedClipIDs: Set<UUID> = []
    @Published private(set) var lastImportedAudioSourceID: UUID?
    @Published var beatSnap = true
    @Published private(set) var file: URL?
    private(set) var importedAuditionSessionName: String?
    @Published private(set) var documentRevision = 0
    @Published private(set) var recentSessions: [URL] =
        (UserDefaults.standard.stringArray(forKey: "beatblocks.recentSessions") ?? []).map { URL(fileURLWithPath: $0) }
    @Published private(set) var dirty = false
    @Published private(set) var busy: String?
    @Published var exportOptionsPresented = false
    @Published private(set) var exportFormatForOptions: SessionExportFormat = .wav
    @Published private(set) var stemProgress: StemPreparationProgress?
    @Published private(set) var status = "匯入一首歌來開始"
    @Published var error: String?
    @Published private var restingPlayhead = 0.0
    @Published private(set) var playing = false
    @Published private(set) var loopPlaybackEnabled = false
    @Published private(set) var previewingSource = false
    @Published private(set) var seratoPreviewURL: URL?
    @Published private(set) var sourceStemPreview: SourceStemAudition?
    @Published private(set) var masteringAuditionBypassed = false
    @Published private(set) var masteringMonitor: MasteringMonitor?
    @Published private(set) var sourceMasteringMonitor: MasteringMonitor?
    @Published private(set) var masteringSuggestion: MasteringSuggestion?
    @Published private(set) var sourceMasteringSuggestion: MasteringSuggestion?
    let playbackMeters = PlaybackMeters()
    @Published private var clipboard: [ClipboardClip] = []
    @Published private var redoHistory: [HistoryEntry] = []

    private var audio: [UUID: SongAudio] = [:]
    private var stemAudio: [String: SongAudio] = [:]
    private enum PlayerScope {
        case timeline, singleSong, audition
    }
    private var player: AVAudioPlayer?
    private var playerScope: PlayerScope?
    private var transportRevision = UInt64(0)
    private var previewURL: URL?
    private var arrangementPreview: ArrangementAudition?
    private var previewMasteringInputURL: URL?
    private var sourceAuditionRate = 1.0
    private var sourceAuditionCache: (sourceID: UUID, path: String, bpm: Double?, settings: SourceAuditionSettings,
                                      stem: SourceStemAudition?, parts: Set<StemPart>?, url: URL, monitor: MasteringMonitor?)?
    private var inheritedStemPreviewSourceID: UUID?
    private var sourceMasteringMonitorPreparation: Task<Void, Never>?
    private var sourceMasteringMonitorRevision = UInt64(0)
    private var sourceMasteringAnalysisID: UUID?
    private var sourceMasteringAnalysisTask: Task<Void, Never>?
    private var previewTrackLevels: [UUID: TrackLevelEnvelope] = [:]
    private var renderedTimelineDuration: Double?
    private var cacheMatchesSession = false
    private var masteringMonitoringEnabled = false
    private var masteringMonitorPreparation: Task<Void, Never>?
    private var history: [HistoryEntry] = []
    private var importQueue: ImportQueue?
    private struct BackupStamp: Equatable {
        let change: UInt64
        let retention: Int
        let customDirectory: URL?
    }
    private var changeNumber: UInt64 = 0
    private var cachedMovePlan: MovePreviewPlan?
    private var cachedTimelinePlacements: [UUID: TimelineClipPlacement]?
    private var cachedClipEdges: [(time: Double, clip: UUID)]?
    private var lastBackup: BackupStamp?
    private var backupWriteInProgress = false
    private var recoveryID = UUID()
    /// Whether menu, Finder and sidebar imports may place the first song on an empty multitrack.
    var seedsTimelineOnImport = true
    /// True while the current source audition is an arrangement or pad preview.
    private(set) var arrangementAuditionActive = false

    var selectedSource: SourceMedia? { session.sources.first { $0.id == sourceID } }
    var selectedTrack: TrackLane? { session.tracks.first { $0.id == trackID } }
    var selectedClip: TimelineClip? {
        guard let clipID else { return nil }
        return session.tracks.lazy.flatMap(\.clips).first { $0.id == clipID }
    }
    var timelineMusicalGrid: TimelineMusicalGrid? {
        if let clip = selectedClip { return timelineMusicalGrid(for: clip) }
        return session.tracks.lazy.flatMap(\.clips).compactMap { self.timelineMusicalGrid(for: $0) }.first
            ?? TimelineMusicalGrid(bpm: 120, origin: 0)
    }

    private func timelineMusicalGrid(for clip: TimelineClip) -> TimelineMusicalGrid? {
        guard let source = media(clip.source), let bpm = source.bpm else { return nil }
        let firstBeat = clip.manualBeatGridOrigin ?? source.firstBeat
        guard clip.manualBeatGridOrigin != nil || (firstBeat >= 0 && firstBeat < source.duration) else { return nil }
        return TimelineMusicalGrid(bpm: bpm * clip.rate, origin: clip.position + (firstBeat - clip.start) / clip.rate)
    }

    var selectedClips: [TimelineClip] { session.tracks.flatMap(\.clips).filter { selectedClipIDs.contains($0.id) } }
    var isSourceWorkspacePreview: Bool { playerScope == .singleSong || sourceStemPreview != nil }
    var sourcePreviewElapsed: Double? {
        guard previewingSource, let player else { return nil }
        let elapsed = player.currentTime * sourceAuditionRate
        guard let range = sourceStemPreview?.range else { return elapsed }
        return min(range.upperBound, range.lowerBound + elapsed)
    }
    var sourceMasteringMonitorPosition: Double? {
        guard sourceMasteringMonitor != nil, previewingSource else { return nil }
        return player?.currentTime
    }
    var timelinePlaying: Bool { playing && !previewingSource }
    var playhead: Double {
        get { timelinePlaying ? player?.currentTime ?? restingPlayhead : restingPlayhead }
        set { if newValue != restingPlayhead { restingPlayhead = newValue } }
    }
    var playbackDuration: Double {
        if cacheMatchesSession, let renderedTimelineDuration { return renderedTimelineDuration }
        let hasSolo = session.tracks.contains(where: \.solo)
        var end = session.duration
        for track in session.tracks where !track.muted && track.volume > 0 && (!hasSolo || track.solo) {
            for stored in track.clips {
                let clip = stored.inheritingStems(from: media(stored.source))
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
    var historyRows: [SessionHistoryRow] {
        guard canUndo || canRedo else { return [] }
        let current = history.last?.id
        var rows = [SessionHistoryRow(id: .earliest, label: "最早的狀態", isCurrent: current == nil)]
        rows += history.map { SessionHistoryRow(id: .edit($0.id), label: $0.label, isCurrent: $0.id == current) }
        rows += redoHistory.reversed().map { SessionHistoryRow(id: .edit($0.id), label: $0.label, isRedo: true) }
        return rows
    }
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
        guard BuildEdition.isPro, let paths = media(clip.source)?.stemPaths else { return false }
        return StemPart.allCases.allSatisfy { part in
            guard let path = paths[part.rawValue], path.hasPrefix("/") else { return false }
            return stemAudio[path] != nil || FileManager.default.isReadableFile(atPath: path)
        }
    }

    func activeStems(for clip: TimelineClip) -> Set<StemPart> {
        clip.inheritingStems(from: media(clip.source)).audibleStemParts
    }

    func setSourceStemParts(_ parts: Set<StemPart>, for sourceID: UUID) {
        guard busy == nil, media(sourceID) != nil else { return }
        if parts == Set(StemPart.allCases) {
            restoreSourceStems(for: sourceID)
        } else if availableStems(parts, for: sourceID) {
            updateSourceStemParts(parts, for: sourceID)
        } else {
            prepareStemAssets(forSource: sourceID, sourceSelection: parts)
        }
    }

    func restoreSourceStems(for sourceID: UUID) {
        updateSourceStemParts(nil, for: sourceID)
    }

    private func updateSourceStemParts(_ parts: Set<StemPart>?, for sourceID: UUID) {
        guard BuildEdition.isPro, busy == nil, let index = session.sources.firstIndex(where: { $0.id == sourceID }),
              session.sources[index].wholeSongStemParts != parts else { return }
        if self.sourceID == sourceID { cancelSourceMasteringAnalysis() }
        let resumeTime = timelinePlaying ? player?.currentTime : nil
        discardSourceStemAudition(for: sourceID)
        change(label: sourceStemEditLabel(parts)) { $0.sources[index].wholeSongStemParts = parts }
        resumeTimeline(at: resumeTime)
    }

    private func sourceStemEditLabel(_ parts: Set<StemPart>?) -> String {
        parts == nil ? "還原整首歌曲原音" : "套用整首歌曲 Stem"
    }

    private func discardSourceStemAudition(for sourceID: UUID) {
        if inheritedStemPreviewSourceID == sourceID { stop() }
        if let cache = sourceAuditionCache, cache.sourceID == sourceID, cache.stem == nil {
            try? FileManager.default.removeItem(at: cache.url)
            sourceAuditionCache = nil
        }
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
        guard let clip = timelineClip(clipID) else { return }
        let overridesSource = media(clip.source)?.wholeSongStemParts != nil
        updateStemSelection(overridesSource ? StemPart.allCases.map(\.rawValue).sorted() : nil, on: clipID)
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
        guard BuildEdition.isPro, busy == nil,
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
        guard let clip = timelineClip(clipID) else { return false }
        let resolved = clip.inheritingStems(from: media(clip.source))
        guard !availableStems(resolved.requiredStemParts, for: clip.source) else { return false }
        prepareStemAssets(for: clipID, applying: nil, recordPreparation: false, onReady: onReady)
        return true
    }

    private func prepareStemAssets(for clipID: UUID, applying selection: [String]?,
                                   recordPreparation: Bool = true, onReady: (() -> Void)? = nil) {
        guard let clip = timelineClip(clipID) else { return }
        prepareStemAssets(forSource: clip.source, clipID: clipID, applying: selection,
                          recordPreparation: recordPreparation, onReady: onReady)
    }

    private func prepareStemAssets(forSource sourceID: UUID, clipID: UUID? = nil, applying selection: [String]? = nil,
                                   sourceSelection: Set<StemPart>? = nil,
                                   recordPreparation: Bool = true, onReady: (() -> Void)? = nil) {
        guard BuildEdition.isPro, busy == nil, let source = media(sourceID) else { return }
        guard let original = audio[sourceID] else {
            error = AppText.format("找不到原始音檔「%@」。請放回原位置後重新開啟。", source.label)
            return
        }
        if availableStems(Set(StemPart.allCases), for: sourceID) {
            if let selection, let clipID { updateStemSelection(selection, on: clipID) }
            if let sourceSelection { updateSourceStemParts(sourceSelection, for: sourceID) }
            status = "「\(source.label)」的分軌已就緒"
            onReady?()
            return
        }

        let sourceName = source.label
        let initial = StemIsolationProgress(stage: source.stemPaths == nil ? .reading : .loadingCached)
        stemProgress = StemPreparationProgress(sourceID: sourceID, sourceName: sourceName, update: initial)
        let report: @Sendable (StemIsolationProgress) async -> Void = { [weak self] update in
            await self?.updateStemProgress(sourceID: sourceID, sourceName: sourceName, update: update)
        }
        error = nil
        busy = "正在準備「\(sourceName)」的人聲、旋律、低音與鼓"
        Task {
            var prepared = false
            var resumeTime: Double?
            defer {
                stemProgress = nil
                busy = nil
                if prepared {
                    onReady?()
                    resumeTimeline(at: resumeTime)
                }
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

                guard let sourceIndex = session.sources.firstIndex(where: { $0.id == sourceID }) else { return }
                let lane = clipID.flatMap { id in session.tracks.firstIndex { $0.clips.contains { $0.id == id } } }
                let index = lane.flatMap { lane in session.tracks[lane].clips.firstIndex { $0.id == clipID } }
                if clipID != nil, index == nil { return }
                stemAudio.merge(decoded) { _, refreshed in refreshed }
                let before = clipID.flatMap(timelineClip)?.stemSelection
                let changedSource = sourceSelection.map { source.wholeSongStemParts != $0 } ?? false
                if session.sources[sourceIndex].stemPaths != paths || selection.map({ before != $0 }) == true || changedSource {
                    let alreadyAudible = session.tracks.flatMap(\.clips).contains {
                        $0.source == source.id && !$0.inheritingStems(from: source).requiredStemParts.isEmpty
                    }
                    let affectsAudio = selection != nil || changedSource || alreadyAudible
                    if recordPreparation {
                        let label = sourceSelection != nil ? sourceStemEditLabel(sourceSelection)
                            : (selection == nil ? "準備分軌" : "套用片段分軌")
                        remember(label, project: session, affectsAudio: affectsAudio)
                    }
                    if sourceSelection != nil && timelinePlaying { resumeTime = player?.currentTime }
                    if changedSource || source.wholeSongStemParts != nil { discardSourceStemAudition(for: sourceID) }
                    var project = session
                    project.sources[sourceIndex].stemPaths = paths
                    if let sourceSelection { project.sources[sourceIndex].wholeSongStemParts = sourceSelection }
                    if let selection, let lane, let index { project.tracks[lane].clips[index].stemSelection = selection }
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
    func dropSongs(_ urls: [URL], on track: UUID, at seconds: Double?, snapTolerance: Double = 0.080,
                   musicalGrid: TimelineMusicalGrid? = nil, division: MusicalSnapDivision = .beat) -> Bool {
        if handleAuditionSessionSelection(urls) { return true }
        guard busy == nil, session.tracks.contains(where: { $0.id == track }),
              seconds?.isFinite != false else { return false }
        var paths: Set<String> = []
        let access = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() != "beatblocks" }
            .map { SandboxFileAccess.selected($0) }
        let files = access.map { canonicalAudioURL($0.url) }.filter {
            paths.insert($0.path).inserted
        }
        guard !files.isEmpty else { return false }

        busy = "正在讀取音檔"
        error = nil
        stop()
        Task {
            defer { withExtendedLifetime(access) {} }
            await processSongDrop(files, on: track, at: seconds, snapTolerance: snapTolerance,
                                  musicalGrid: musicalGrid, division: division)
        }
        return true
    }

    private func processSongDrop(_ files: [URL], on track: UUID, at seconds: Double?, snapTolerance: Double,
                                 musicalGrid: TimelineMusicalGrid?, division: MusicalSnapDivision) async {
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
                let shouldSnap = successful == 0 && !startsEmpty
                let position: Double?
                if let musicalGrid, let nextPosition, shouldSnap {
                    position = musicalGrid.clipPlacement(at: nextPosition, beatOffset: known?.firstBeat ?? 0,
                                                         division: division).position
                } else {
                    position = nextPosition
                }
                let (whole, laneIndex) = try placeWholeSong(source, audio: loaded, on: track, at: position,
                    snap: shouldSnap && musicalGrid == nil, isNewSource: known == nil, snapTolerance: snapTolerance)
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
        if isNewSource { lastImportedAudioSourceID = source.id }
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
                part.fadeInBend = nil
                part.transition = 0
                part.manualCrossfade = nil
                part.crossfadeFrom = nil
                part.crossfadeWidth = nil
                part.crossfadeBend = nil
            }
            if index + 1 < sections.count {
                part.fadeOut = 0
                part.fadeOutBend = nil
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
            result.append(SourceSegment(title: "段落", start: covered, end: duration))
        } else {
            result[result.count - 1].end = duration
        }
        return result
    }

    func chooseSource() {
        chooseSource(seedTimeline: seedsTimelineOnImport)
    }

    func chooseSource(seedTimeline: Bool) {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio] + UTType.auditionSessionTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importSources(panel.urls, seedTimeline: seedTimeline)
    }

    func importSource(_ url: URL) {
        importSources([url], seedTimeline: seedsTimelineOnImport)
    }

    func importSources(_ urls: [URL], seedTimeline: Bool = true) {
        if handleAuditionSessionSelection(urls) { return }
        guard busy == nil || importQueue != nil else { return }
        var queue = importQueue ?? ImportQueue()
        let previousCount = queue.files.count
        let known = session.sources.reduce(into: [String: UUID]()) { result, source in
            let path = canonicalAudioURL(URL(fileURLWithPath: source.path)).path
            result[path] = source.id
        }

        var existing: UUID?
        for url in urls where url.isFileURL {
            let access = SandboxFileAccess.selected(url)
            let file = canonicalAudioURL(access.url)
            if let id = known[file.path] {
                existing = existing ?? id
            } else if queue.paths.insert(file.path).inserted {
                queue.files.append((file, seedTimeline, access))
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
        let name = queue.files[queue.next].url.deletingPathExtension().lastPathComponent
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
            let (url, seedTimeline, access) = queue.files[queue.next]
            defer { withExtendedLifetime(access) {} }
            busy = importProgress(queue)
            do {
                let source: SourceMedia
                if seedTimeline, session.sources.isEmpty, session.tracks.allSatisfy({ $0.clips.isEmpty }),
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
            guard end > start else { return nil }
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
        lastImportedAudioSourceID = source.id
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
                        project.tracks[lane].clips[clip].crossfadeBend = nil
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
            if after.automatic && (!before.automatic || before.beatLocked != after.beatLocked || before.clips != after.clips) {
                let removed = Set(before.clips.map(\.id)).subtracting(after.clips.map(\.id))
                project.tracks[i].reflow(startingAt: before.clips.lazy.map(\.position).min(),
                                         keepingPositions: crossfadePositionAnchors(excluding: removed))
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
            if project.tracks[index].automatic {
                project.tracks[index].reflow(keepingPositions: crossfadePositionAnchors())
            }
        }
    }

    func resizeCrossfade(on trackID: UUID, incoming clipID: UUID, seconds: Double, bend: Double? = nil) {
        guard let window = crossfadePreview(on: trackID, incoming: clipID, seconds: seconds, bend: bend) else { return }
        applyCrossfade(window)
    }

    func crossfadePreview(on trackID: UUID, incoming clipID: UUID, seconds: Double,
                          bend: Double? = nil) -> CrossfadeWindow? {
        guard let track = session.tracks.first(where: { $0.id == trackID }),
              let index = track.clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let locations = timelinePlacements()
        if let fixed = fixedCrossfade(for: track.clips[index], in: track.id, locations: locations),
           let left = locations[fixed.outgoingClipID], let right = locations[clipID] {
            return fadeWindow(for: CrossfadePair(outgoing: left, incoming: right),
                              width: seconds, fixed: true, bend: bend)
        }
        return adjacentCrossfadePair(in: track, before: index).flatMap { fadeWindow(for: $0, width: seconds, fixed: true, bend: bend) }
    }

    func crossfadeWindows(in track: TrackLane) -> [CrossfadeWindow] {
        let hasFixedFade = track.clips.contains { $0.crossfadeFrom != nil && $0.crossfadeWidth != nil }
        return crossfadeWindows(in: track, locations: hasFixedFade ? timelinePlacements() : [:])
    }

    private func crossfadeWindows(in track: TrackLane, locations: [UUID: TimelineClipPlacement]) -> [CrossfadeWindow] {
        return track.clips.indices.compactMap { index in
            if let fixed = fixedCrossfade(for: track.clips[index], in: track.id, locations: locations) {
                return fixed.duration > 0.000_001 ? fixed : nil
            }
            return defaultCrossfadePair(in: track, before: index)?.window(width: nil, fixed: false)
        }
    }

    private func crossfadePositionAnchors(excluding removed: Set<UUID> = []) -> Set<UUID> {
        let locations = timelinePlacements()
        var anchors: Set<UUID> = []
        for track in session.tracks {
            for window in crossfadeWindows(in: track, locations: locations)
                where !removed.contains(window.outgoingClipID) && !removed.contains(window.incomingClipID) {
                anchors.insert(window.outgoingClipID)
                anchors.insert(window.incomingClipID)
            }
        }
        return anchors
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
           abs(width - window.duration) < 0.000_001,
           FadeCurve.clampedBend(before.crossfadeBend ?? 0) == window.bend { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: "調整交叉淡化") { project in
            project.tracks[lane].clips[index].crossfadeFrom = window.outgoingClipID
            project.tracks[lane].clips[index].crossfadeWidth = window.duration
            project.tracks[lane].clips[index].crossfadeBend = window.bend == 0 ? nil : window.bend
        }
        status = "已調整交叉淡化為 \(Int((window.duration * 1_000).rounded())) 毫秒"
        resumeTimeline(at: resumeTime)
    }

    private func timelinePlacements(_ tracks: [TrackLane]? = nil) -> [UUID: TimelineClipPlacement] {
        if tracks == nil, let cachedTimelinePlacements { return cachedTimelinePlacements }
        var locations: [UUID: TimelineClipPlacement] = [:]
        for track in tracks ?? session.tracks {
            for clip in track.clips { locations[clip.id] = TimelineClipPlacement(trackID: track.id, clip: clip) }
        }
        if tracks == nil { cachedTimelinePlacements = locations }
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

    private func fadeWindow(for pair: CrossfadePair, width: Double?, fixed: Bool,
                            bend: Double? = nil) -> CrossfadeWindow? {
        let outgoingID = pair.outgoing.clip.source
        let sourceEnd = media(outgoingID).map { source in min(source.duration, audio[outgoingID]?.duration ?? source.duration) }
        let incoming = pair.incoming.clip
        let storedBend = incoming.crossfadeFrom == pair.outgoing.id ? incoming.crossfadeBend : nil
        return pair.window(width: width, fixed: fixed, bend: FadeCurve.clampedBend(bend ?? storedBend ?? 0),
                           outgoingSourceEnd: sourceEnd)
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

    var canMergeSelectedClips: Bool { busy == nil && selectedClipIDs.count == 2 }
    var canMergeSelectedClipsDirectly: Bool { mergeSelection() != nil }

    private func mergeSelection() -> (lane: Int, index: Int)? {
        guard busy == nil, selectedClipIDs.count == 2, let trackID,
              let lane = session.tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let clips = session.tracks[lane].clips
        guard let index = clips.firstIndex(where: { selectedClipIDs.contains($0.id) }),
              index + 1 < clips.count, selectedClipIDs.contains(clips[index + 1].id) else { return nil }
        let left = clips[index]
        let right = clips[index + 1]
        guard left.isSeamlessContinuation(by: right), !left.hasAudibleContinuousEffect,
              left.rate == 1 || left.rejoins(right), abs(left.finish - right.position) < 0.000_001,
              left.manualBeatGridOrigin == right.manualBeatGridOrigin, left.clipGroup == right.clipGroup,
              !left.hasAudibleOutEffect, left.crossfadeFrom != right.id,
              right.crossfadeFrom == nil, right.crossfadeWidth == nil, right.manualCrossfade != true,
              !session.tracks.lazy.flatMap(\.clips).contains(where: { $0.crossfadeFrom == left.id }) else { return nil }
        return (lane, index)
    }

    func mergeSelectedClips() {
        guard let selection = mergeSelection() else { return }
        let track = session.tracks[selection.lane]
        var merged = track.clips[selection.index]
        let right = track.clips[selection.index + 1]
        merged.end = right.end
        merged.fadeOut = right.fadeOut
        merged.fadeOutBend = right.fadeOutBend
        merged.outPreset = right.outPreset
        merged.outEffectEnabled = right.outEffectEnabled
        merged.outBeatDivision = right.outBeatDivision
        merged.outEffectRoute = right.outEffectRoute
        merged.outEffectStrengthSetting = right.outEffectStrengthSetting
        merged.analyzedRange = nil
        if merged.splitGroup != right.splitGroup { merged.splitGroup = nil }

        change(label: "合併方塊") { project in
            project.tracks[selection.lane].clips.replaceSubrange(
                selection.index...selection.index + 1, with: [merged]
            )
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices
                    where project.tracks[lane].clips[index].crossfadeFrom == right.id {
                    project.tracks[lane].clips[index].crossfadeFrom = merged.id
                }
            }
            assignSelection([merged.id], primary: merged.id, track: track.id)
        }
        status = "已合併為一個方塊"
    }

    func saveAndMergeSelectedClipsAsAudio() {
        guard canMergeSelectedClips else { return }
        let saveAs = file.map {
            SessionPackage.isBackup($0) || SessionPackage.projectDirectory(containing: $0) == nil
        } ?? true
        if saveAs || dirty { save(saveAs: saveAs) }
        mergeSelectedClipsAsAudio()
    }

    func mergeSelectedClipsAsAudio() {
        guard canMergeSelectedClips, !dirty, let file, !SessionPackage.isBackup(file),
              let selection = exportSelectionRange else { return }

        #if BEATBLOCKS_MAC_APP_STORE
        guard let folderAccess = requestProjectFolder(for: file) else { return }
        #else
        let folderAccess = SandboxFileAccess.access(to: projectParent(for: file), writable: true)
        #endif
        guard let directory = SessionPackage.conformedDirectory(for: file) else { return }

        let start = selection.lowerBound
        let ids = selectedClipIDs
        let selectedLanes = session.tracks.filter { $0.clips.contains { ids.contains($0.id) } }
        let selectedLane = selectedLanes.count == 1 ? selectedLanes.first : nil
        let insertionIndex = selectedLane.flatMap { lane -> Int? in
            let indices = lane.clips.indices.filter { ids.contains(lane.clips[$0].id) }
            // A gap or overlap can contain other clips. Keep their ordering and placement.
            guard indices.count == 2, indices[1] == indices[0] + 1,
                  !lane.clips.contains(where: {
                      !ids.contains($0.id) && $0.position < selection.upperBound && $0.finish > start
                  }) else { return nil }
            return indices[0]
        }
        let destinationLane = insertionIndex == nil ? nil : selectedLane
        let newLane = TrackLane(name: "合併音軌", solo: selectedLanes.contains(where: \.solo))
        let targetID = destinationLane?.id ?? newLane.id

        var isolated = session
        isolated.tracks = selectedLanes.map { lane in
            var lane = lane
            // A bounce inserted back on its track will pass through that track's controls once.
            if destinationLane != nil {
                lane.muted = false
                lane.solo = false
                lane.volume = 1
                lane.djMixer = TrackDJMixer()
                lane.effect = nil
            }
            lane.clips = lane.clips.filter { ids.contains($0.id) }.map { original in
                var clip = original
                clip.position -= start
                if let predecessor = clip.crossfadeFrom, !ids.contains(predecessor) {
                    clip.crossfadeFrom = nil
                    clip.crossfadeWidth = nil
                    clip.crossfadeBend = nil
                    clip.manualCrossfade = nil
                }
                return clip
            }
            return lane
        }
        let sourceID = UUID()
        let assetFolder = directory.appendingPathComponent(sourceID.uuidString, isDirectory: true)
        let url = assetFolder.appendingPathComponent("合併方塊.wav")

        do {
            let inputs = try mixInputs(of: isolated)
            let effects = Self.trackEffects(of: isolated.tracks)
            try FileManager.default.createDirectory(at: assetFolder, withIntermediateDirectories: false)
            stop()
            busy = "正在另存合併音檔"
            Task {
                defer { withExtendedLifetime(folderAccess) {} }
                do {
                    let (rendered, analysis) = try await Task.detached(priority: .userInitiated) {
                        _ = try await Self.renderPreMaster(inputs, to: url, effect: nil, trackEffects: effects,
                                                           floatingPointOutput: true, preserveHeadroom: true,
                                                           masterVolume: 1)
                        let rendered = try AudioIO.load(url)
                        return (rendered, SongAnalyzer.analyze(rendered))
                    }.value

                    let source = SourceMedia(id: sourceID, path: url.path, duration: rendered.duration,
                        bpm: analysis.bpm, firstBeat: analysis.firstBeat, beatGridDiagnostics: analysis.beatGridDiagnostics,
                        segments: [SourceSegment(title: "合併方塊", start: 0, end: rendered.duration)],
                        waveform: analysis.waveform, preservesMixHeadroom: true)
                    let merged = TimelineClip(source: source.id, title: "合併方塊", start: 0, end: source.duration,
                                              position: start, transition: 0)
                    audio[source.id] = rendered
                    busy = nil
                    change(label: "合併方塊") { project in
                        project.sources.append(source)
                        for index in project.tracks.indices {
                            project.tracks[index].clips.removeAll { ids.contains($0.id) }
                            for clipIndex in project.tracks[index].clips.indices {
                                let clip = project.tracks[index].clips[clipIndex]
                                if let predecessor = clip.crossfadeFrom, ids.contains(predecessor) {
                                    project.tracks[index].clips[clipIndex].crossfadeFrom = nil
                                    project.tracks[index].clips[clipIndex].crossfadeWidth = nil
                                    project.tracks[index].clips[clipIndex].crossfadeBend = nil
                                    project.tracks[index].clips[clipIndex].manualCrossfade = nil
                                }
                            }
                        }
                        if let insertionIndex, let lane = project.tracks.firstIndex(where: { $0.id == targetID }) {
                            project.tracks[lane].clips.insert(merged, at: insertionIndex)
                        } else {
                            var lane = newLane
                            lane.clips = [merged]
                            project.tracks.append(lane)
                        }
                        assignSelection([merged.id], primary: merged.id, track: targetID)
                    }
                    status = "已合併為一個方塊，音檔已存入 Conformed Files"
                } catch {
                    busy = nil
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(at: assetFolder)
                    self.error = error.localizedDescription
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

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

    func movePreviewOrigin(_ id: UUID) -> (trackID: UUID, clip: TimelineClip, firstBeatOffset: Double)? {
        guard let plan = movePlan(for: id) else { return nil }
        return (session.tracks[plan.originLane].id, plan.anchor, plan.firstBeatOffset)
    }

    func movePreviewWithSnap(_ id: UUID, to track: UUID, at seconds: Double, snapTolerance: Double)
        -> (placements: [TimelineClipPlacement], guide: TimelineSnapGuide?) {
        guard seconds.isFinite, let plan = movePlan(for: id), let target = plan.trackIndices[track],
              let firstLane = plan.group.first?.lane, let lastLane = plan.group.last?.lane else { return ([], nil) }
        let laneShift = min(session.tracks.count - 1 - lastLane, max(-firstLane, target - plan.originLane))
        let anchorLane = session.tracks[plan.originLane + laneShift]
        let snap = snapped(seconds, for: plan.anchor, lane: anchorLane, excluding: plan.ids,
                           moving: plan.movingClips, tolerance: snapTolerance)
        let requestedShift = snap.position - plan.anchor.position
        let shift = min(3600 - plan.latest, max(-plan.earliest, requestedShift))
        let placements = plan.group.map { instance in
            var clip = instance.clip
            clip.position += shift
            return TimelineClipPlacement(trackID: session.tracks[instance.lane + laneShift].id, clip: clip)
        }
        return (placements, shift == requestedShift ? snap.guide : nil)
    }

    private struct MovePreviewPlan {
        let anchor: TimelineClip
        let originLane: Int
        let firstBeatOffset: Double
        let selection: Set<UUID>
        let ids: Set<UUID>
        let group: [(lane: Int, clip: TimelineClip)]
        let movingClips: [TimelineClip]
        let trackIndices: [UUID: Int]
        let earliest: Double
        let latest: Double
    }

    private func movePlan(for id: UUID) -> MovePreviewPlan? {
        let selection: Set<UUID> = selectedClipIDs.contains(id) ? selectedClipIDs : [id]
        if let cachedMovePlan, cachedMovePlan.anchor.id == id, cachedMovePlan.selection == selection {
            return cachedMovePlan
        }
        let ids = expandClipGroups(selection)
        let group = session.tracks.enumerated().flatMap { index, lane in
            lane.clips.filter { ids.contains($0.id) }.map { (lane: index, clip: $0) }
        }
        let clips = group.map(\.clip)
        guard let anchor = group.first(where: { $0.clip.id == id }),
              let earliest = clips.map(\.position).min(), let latest = clips.map(\.position).max() else { return nil }
        let tracks = Dictionary(session.tracks.enumerated().map { ($0.element.id, $0.offset) },
                                uniquingKeysWith: { first, _ in first })
        let firstBeatOffset = firstBeatTime(in: anchor.clip).map { $0 - anchor.clip.position } ?? 0
        let plan = MovePreviewPlan(anchor: anchor.clip, originLane: anchor.lane, firstBeatOffset: firstBeatOffset,
                                   selection: selection, ids: ids, group: group, movingClips: clips,
                                   trackIndices: tracks, earliest: earliest, latest: latest)
        cachedMovePlan = plan
        return plan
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
            lane.reflow(keepingPositions: crossfadePositionAnchors())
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
            let itemOrigin = item.manualBeatGridOrigin ?? media.firstBeat
            guard media.bpm != nil, itemOrigin.isFinite else { return nil }
            if let reference {
                let referenceOrigin = reference.manualBeatGridOrigin ?? media.firstBeat
                guard referenceOrigin.isFinite else { return nil }
                return reference.position + (item.start - reference.start + (referenceOrigin - itemOrigin)) / item.rate
            }
            return (item.start - itemOrigin) / item.rate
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
        let earliestBeatOffset = beatOffsets.min()
        let latestBeatOffset = beatOffsets.max()
        for marker in session.markers {
            for offset in edgeOffsets { consider(marker.time, offset: offset, kind: .marker) }
        }
        for lane in session.tracks {
            for clip in lane.clips where clip.id != item.id && !excluding.contains(clip.id) {
                for offset in edgeOffsets {
                    consider(clip.position, offset: offset, kind: .edge)
                    consider(clip.finish, offset: offset, kind: .edge)
                }
                // Any resolved first beat is inside this clip. Use the same subtraction order
                // as consider() to rule out distant clips without moving the tolerance boundary.
                if let earliestBeatOffset, let latestBeatOffset,
                   !((clip.finish - earliestBeatOffset) - target < -threshold),
                   !((clip.position - latestBeatOffset) - target > threshold),
                   let firstBeat = firstBeatTime(in: clip) {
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
        if let manual = clip.manualBeatGridOrigin,
           manual >= clip.start - 1e-9, manual <= clip.end + 1e-9 {
            return clip.position + (min(clip.end, max(clip.start, manual)) - clip.start) / clip.rate
        }
        if let downbeat = firstDownbeat(in: clip) {
            return clip.position + (downbeat - clip.start) / clip.rate
        }
        // A short excision can contain a beat without containing a bar's downbeat.
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0 else { return nil }
        let manual = clip.manualBeatGridOrigin
        let origin = manual ?? source.firstBeat
        guard manual != nil || (origin.isFinite && origin >= 0 && origin < source.duration) else { return nil }
        let interval = 60 / bpm
        let index = ceil((clip.start - origin - 1e-9) / interval)
        let beat = origin + (manual == nil ? max(0, index) : index) * interval
        guard beat.isFinite, beat < clip.end - 1e-9 else { return nil }
        return clip.position + (max(clip.start, beat) - clip.start) / clip.rate
    }

    func setSelectedClipBeatGridOrigin() {
        let time = currentTimelineTime
        guard busy == nil, time.isFinite, let id = clipID,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { return }
        let clip = session.tracks[lane].clips[index]
        // A playhead at a join or before the clip still defines the grid's phase.
        let anchor = clip.start + (time - clip.position) * clip.rate
        guard anchor.isFinite else { return }
        if clip.beatGridOriginSourceTime != anchor {
            change(label: "設定拍格起點", affectsAudio: false) { project in
                project.tracks[lane].clips[index].beatGridOriginSourceTime = anchor
            }
        }
        status = "已設定所選方塊的拍格起點"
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
                  clip.continuousFXSettings == first.continuousFXSettings,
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
        whole.fadeOutBend = last.fadeOutBend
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
            let range = AnalyzedClipRange(section)
            if range.matches(clip) { return true }
            guard clip.title == "尾段", section.title == "段落" else { return false }
            var legacy = clip
            legacy.title = section.title
            return range.matches(legacy)
        }
    }

    private func analyzeSource(_ sourceID: UUID, bpm: Double, firstBeat: Double, recut: BeatGridRecutPlan?) {
        guard busy == nil, let source = media(sourceID),
              validateBeatGrid(bpm: bpm, firstBeat: firstBeat, duration: source.duration) else { return }
        let cached = audio[sourceID]
        let access = SandboxFileAccess.access(to: URL(fileURLWithPath: source.path))
        let url = access.url
        let grid = BeatGridOverride(bpm: bpm, firstBeat: firstBeat)
        error = nil
        busy = recut == nil ? "正在依校正的拍點重新分析 \(source.label)" : "正在重新分析並切割 \(source.label)"
        Task {
            defer {
                withExtendedLifetime(access) {}
                busy = nil
            }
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
        playhead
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
                if clip.crossfadeFrom == nil {
                    clip.crossfadeWidth = nil
                    clip.crossfadeBend = nil
                }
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
            let anchors = rate == nil ? [] : crossfadePositionAnchors()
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
                if changesLength { project.tracks[lane].reflow(keepingPositions: anchors) }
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

    func setClipContinuousFX(_ settings: ClipContinuousSettings, on clipID: UUID) {
        guard busy == nil,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipID }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clipID }) else { return }
        let before = session.tracks[lane].clips[index]
        var updated = settings.normalized
        if !BuildEdition.isPro { updated.route = before.continuousFX?.route }
        guard before.continuousFXSettings != updated.normalized else { return }
        let source = media(before.source)
        var after = before.inheritingStems(from: source)
        let wasAudible = after.hasAudibleContinuousEffect
        after.continuousFX = updated
        if BuildEdition.isPro, after.hasAudibleContinuousEffect, updated.route != nil,
           !availableStems(after.requiredStemParts, for: after.source) {
            prepareStemAssets(forSource: after.source, recordPreparation: false) { [weak self, updated] in
                self?.setClipContinuousFX(updated, on: clipID)
            }
            return
        }
        let affectsAudio = wasAudible || after.hasAudibleContinuousEffect
        let resumeTime = affectsAudio && playing && !previewingSource ? player?.currentTime : nil
        let stored = updated == ClipContinuousSettings() ? nil : updated
        change(label: "調整片段持續效果", affectsAudio: affectsAudio) { $0.tracks[lane].clips[index].continuousFX = stored }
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
        let source = media(before.source)
        let resolvedUpdated = updated.inheritingStems(from: source)
        let affectsAudio = before != updated
            && (before.inheritingStems(from: source).hasAudibleOutEffect || resolvedUpdated.hasAudibleOutEffect)
        let resumeTime = affectsAudio && playing && !previewingSource ? player?.currentTime : nil
        if before != updated {
            change(label: label, affectsAudio: affectsAudio) { $0.tracks[lane].clips[index] = updated }
        }
        let revision = transportRevision
        if resolvedUpdated.outEffectRoute != nil, resolvedUpdated.hasAudibleOutEffect,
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

    private func clipContinuousEffect(_ clip: TimelineClip, for part: ClipAudioPart) -> ClipContinuousEffect? {
        guard clip.hasAudibleContinuousEffect else { return nil }
        let settings = clip.activeContinuousFX
        if let route = settings.route {
            guard let stem = part.stem, route.contains(stem) else { return nil }
        }
        let beatLength = effectiveBPM(for: clip).map { 60 / $0 } ?? 0.5
        return ClipContinuousEffect(settings: settings, beatLength: beatLength)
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
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0 else { return nil }
        let manual = clip.manualBeatGridOrigin
        let first = manual ?? source.firstBeat
        guard manual != nil || (first.isFinite && first >= 0 && first < source.duration) else { return nil }
        let tolerance = 0.000_000_001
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

    func adjustClipFade(_ id: UUID, leading: Bool, seconds: Double, bend: Double) {
        guard busy == nil, seconds.isFinite, bend.isFinite,
              let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == id }) else { return }
        let original = session.tracks[lane].clips[index]
        let duration = min(original.duration, max(0, seconds))
        let clamped = FadeCurve.clampedBend(bend)
        let storedBend: Double? = clamped == 0 ? nil : clamped
        var clip = original
        if leading {
            clip.fadeIn = duration
            clip.fadeInBend = storedBend
        } else {
            clip.fadeOut = duration
            clip.fadeOutBend = storedBend
        }
        guard clip != original else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        change(label: leading ? "調整淡入" : "調整淡出") { $0.tracks[lane].clips[index] = clip }
        resumeTimeline(at: resumeTime)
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
                    } else {
                        project.tracks[lane].reflow(keepingPositions: crossfadePositionAnchors())
                    }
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
                project.tracks[lane].reflow(keepingPositions: crossfadePositionAnchors())
            }
        }
    }

    func trimPreview(_ id: UUID, leading: Bool, sourceTime: Double, snapTolerance: Double = 0.080,
                     musicalGrid: TimelineMusicalGrid? = nil, division: MusicalSnapDivision = .beat,
                     sourceBeatTolerance: Double? = nil)
        -> (sourceTime: Double, guide: TimelineSnapGuide?)? {
        guard sourceTime.isFinite, let clip = timelinePlacements()[id]?.clip, clip.rate.isFinite, clip.rate > 0,
              let bounds = trimBounds(for: clip, leading: leading, fixed: true) else { return nil }
        let clamped = min(bounds.upperBound, max(bounds.lowerBound, sourceTime))
        guard beatSnap else { return (clamped, nil) }

        let pointerTime = clip.position + (sourceTime - clip.start) / clip.rate
        if let edge = nearestClipEdge(to: pointerTime, excluding: clip, within: bounds, tolerance: snapTolerance) {
            let candidate = clip.start + (edge - clip.position) * clip.rate
            return (min(bounds.upperBound, max(bounds.lowerBound, candidate)), TimelineSnapGuide(time: edge, target: .edge))
        }

        if let musicalGrid {
            let time = musicalGrid.sourceTime(sourceTime, clipStart: clip.start, clipPosition: clip.position,
                                              rate: clip.rate, division: division, within: bounds)
            return (min(bounds.upperBound, max(bounds.lowerBound, time)), nil)
        }
        let beat = nearbySourceBeat(at: clamped, in: clip, within: bounds,
                                    tolerance: sourceBeatTolerance ?? snapTolerance)
        return (beat ?? clamped, nil)
    }

    private func nearestClipEdge(to time: Double, excluding clip: TimelineClip, within bounds: ClosedRange<Double>,
                                 tolerance: Double) -> Double? {
        guard time.isFinite, tolerance.isFinite, tolerance > 0 else { return nil }
        let radius = min(0.45, tolerance)
        let lower = max(time - radius, clip.position + (bounds.lowerBound - clip.start - 1e-9) / clip.rate)
        let upper = min(time + radius, clip.position + (bounds.upperBound - clip.start + 1e-9) / clip.rate)
        guard lower <= upper else { return nil }
        let edges = timelineClipEdges()
        var first = 0
        var end = edges.count
        while first < end {
            let middle = first + (end - first) / 2
            if edges[middle].time < lower { first = middle + 1 }
            else { end = middle }
        }
        var nearest: Double?
        var nearestDistance = Double.infinity
        for edge in edges[first...] {
            if edge.time > upper { break }
            let distance = abs(edge.time - time)
            guard edge.clip != clip.id, distance < nearestDistance else { continue }
            nearest = edge.time
            nearestDistance = distance
        }
        return nearest
    }

    private func timelineClipEdges() -> [(time: Double, clip: UUID)] {
        if let cachedClipEdges { return cachedClipEdges }
        var edges: [(time: Double, clip: UUID)] = []
        for track in session.tracks {
            for clip in track.clips {
                if clip.position.isFinite { edges.append((clip.position, clip.id)) }
                if clip.finish.isFinite { edges.append((clip.finish, clip.id)) }
            }
        }
        edges.sort { $0.time < $1.time }
        cachedClipEdges = edges
        return edges
    }

    private func nearbySourceBeat(at time: Double, in clip: TimelineClip, within bounds: ClosedRange<Double>,
                                  tolerance: Double) -> Double? {
        guard tolerance.isFinite, tolerance > 0, let source = media(clip.source), let bpm = source.bpm,
              bpm.isFinite, bpm > 0 else { return nil }
        let manual = clip.manualBeatGridOrigin
        let origin = manual ?? source.firstBeat
        guard origin.isFinite else { return nil }
        let interval = 60 / bpm
        let beat = origin + ((time - origin) / interval).rounded() * interval
        guard manual != nil || beat >= origin, bounds.contains(beat),
              abs(beat - time) / clip.rate <= min(0.080, tolerance) else { return nil }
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
        let precision = 0.000_001
        for index in 1...512 {
            let boundary = grid.first + Double(index * 8) * grid.interval
            guard boundary.isFinite, boundary > start else { return [] }
            if boundary >= clip.end - precision {
                slices.append(EightCountSlice(index: index, start: start, end: clip.end,
                                              isPartial: boundary - clip.end > precision))
                return slices
            }
            slices.append(EightCountSlice(index: index, start: start, end: boundary, isPartial: false))
            start = boundary
        }
        return []
    }

    func eightCountRemainderBoundary(for clip: TimelineClip, slices: [EightCountSlice]) -> Double? {
        guard slices.count > 1, let last = slices.last, last.isPartial else { return nil }
        let sampleRate = audio[clip.source]?.sampleRate ?? 48_000
        let boundary = (last.start * sampleRate).rounded()
        guard boundary > (clip.start * sampleRate).rounded(), boundary < (clip.end * sampleRate).rounded() else {
            return nil
        }
        return last.start
    }

    func splitEightCountRemainder() {
        guard let clip = selectedClip,
              let boundary = eightCountRemainderBoundary(for: clip, slices: eightCountSlices(for: clip)) else { return }
        split(clip, at: boundary, minimumSourceLength: 0.000_001, rightTitle: "段落")
    }

    var selectedEightCountSlices: [EightCountSlice] {
        eightCountSelection()?.parts.flatMap { $0 } ?? []
    }

    private func eightCountSelection()
        -> (laneIndex: Int, clipRange: ClosedRange<Int>, parts: [[EightCountSlice]], hasHiddenRemainder: Bool)? {
        guard !selectedClipIDs.isEmpty, let trackID,
              let laneIndex = session.tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let lane = session.tracks[laneIndex]
        let indexes = lane.clips.indices.filter { selectedClipIDs.contains(lane.clips[$0].id) }
        guard let first = indexes.first, let last = indexes.last,
              indexes.count == selectedClipIDs.count, last - first + 1 == indexes.count else { return nil }
        let clipRange = first...last
        let clips = lane.clips[clipRange]
        for (left, right) in zip(clips, clips.dropFirst()) {
            guard left.source == right.source, abs(left.finish - right.position) <= 0.002 else { return nil }
        }

        var parts: [[EightCountSlice]] = []
        var nextNumber = 1
        var hasHiddenRemainder = false
        for clip in clips {
            let slices = eightCountSlices(for: clip)
            guard !slices.isEmpty else { return nil }
            // An already separated short clip can be kept as one item in a joint selection.
            let standaloneRemainder = clips.count > 1 && slices.count == 1
            let visible = slices.filter { !$0.isPartial || standaloneRemainder }
            hasHiddenRemainder = hasHiddenRemainder || visible.count < slices.count
            parts.append(visible.map { slice in
                defer { nextNumber += 1 }
                return EightCountSlice(index: nextNumber, start: slice.start, end: slice.end,
                                       isPartial: slice.isPartial)
            })
        }
        return (laneIndex, clipRange, parts, hasHiddenRemainder)
    }

    func keepEightCounts(_ indexes: Set<Int>) {
        guard busy == nil, !indexes.isEmpty, let plan = eightCountSelection() else { return }
        let visible = Set(plan.parts.flatMap { $0.map(\.index) })
        guard indexes.isSubset(of: visible), indexes != visible || plan.hasHiddenRemainder else { return }
        let lane = session.tracks[plan.laneIndex]
        var replacements: [TimelineClip] = []
        for (clipIndex, slices) in zip(plan.clipRange, plan.parts) {
            let selected = slices.filter { indexes.contains($0.index) }
            let position = replacements.last?.finish ?? lane.clips[plan.clipRange.lowerBound].position
            replacements.append(contentsOf: eightCountReplacements(selected, in: lane, clipIndex: clipIndex,
                                                                   position: position))
        }
        guard let first = replacements.first else { return }
        let singleClip = plan.clipRange.lowerBound == plan.clipRange.upperBound
        let selection = singleClip
            ? (first.clipGroup == nil ? [first.id] : groupedClipIDs(containing: first.id).union(replacements.map(\.id)))
            : Set(replacements.map(\.id))
        change(label: "保留八拍區間") { project in
            var track = project.tracks[plan.laneIndex]
            track.clips.replaceSubrange(plan.clipRange, with: replacements)
            if track.automatic && singleClip {
                track.reflow(keepingPositions: crossfadePositionAnchors())
            } else if !track.automatic {
                track.clips.sort { $0.position < $1.position }
            }
            project.tracks[plan.laneIndex] = track
            assignSelection(selection, primary: first.id, track: track.id)
        }
        status = "已保留 \(indexes.count) 個八拍"
    }

    private func eightCountReplacements(_ slices: [EightCountSlice], in lane: TrackLane,
                                        clipIndex: Int, position: Double) -> [TimelineClip] {
        let clip = lane.clips[clipIndex]
        var runs: [Range<Double>] = []
        var previousIndex: Int?
        for slice in slices {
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
            part.position = position
            part.outPreset = nil
            part.outEffectEnabled = nil
            part.outBeatDivision = nil
            part.outEffectRoute = nil
            part.outEffectStrengthSetting = nil
            let keepsStart = part.start == clip.start
            let keepsEnd = part.end == clip.end
            part.fadeIn = keepsStart ? min(clip.fadeIn, part.duration) : 0
            part.fadeOut = keepsEnd ? min(clip.fadeOut, part.duration) : 0
            if !keepsStart { part.fadeInBend = nil }
            if !keepsEnd { part.fadeOutBend = nil }
            if !keepsStart && !keepsEnd { part.splitGroup = nil }

            if let previous = replacements.last {
                let overlap = lane.beatLocked ? 0 : min(0.024, previous.duration / 3, part.duration / 3)
                part.id = UUID()
                part.position = previous.finish - overlap
                part.transition = overlap
                part.manualCrossfade = nil
                part.crossfadeFrom = overlap > 0 ? previous.id : nil
                part.crossfadeWidth = nil
                part.crossfadeBend = nil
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

        return replacements
    }

    private struct TargetLengthScope {
        let laneIndex: Int
        let lower: Int
        let originals: [TimelineClip]
        let base: TimelineClip
    }

    private func targetLengthScope(for clipID: UUID) -> TargetLengthScope? {
        guard let laneIndex = session.tracks.firstIndex(where: { $0.clips.contains { $0.id == clipID } }),
              let index = session.tracks[laneIndex].clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let lane = session.tracks[laneIndex]
        let clip = lane.clips[index]
        guard let source = media(clip.source) else { return nil }
        // Prefer the whole song: an uncut clip, or its automatic sections while still complete.
        if let plan = recutPlan(for: source, in: lane, at: index),
           let lower = lane.clips.firstIndex(where: { $0.id == plan.originalClips.first?.id }) {
            var base = plan.whole
            if plan.originalClips.count > 1 { base.title = source.label }
            return TargetLengthScope(laneIndex: laneIndex, lower: lower, originals: plan.originalClips, base: base)
        }
        return TargetLengthScope(laneIndex: laneIndex, lower: index, originals: [clip], base: clip)
    }

    func targetLengthPreview(for clipID: UUID, target: Double, fit: TargetLengthFit) -> TargetLengthPreview? {
        guard target.isFinite, target > 0, let scope = targetLengthScope(for: clipID),
              let source = media(scope.base.source) else { return nil }
        let slices = eightCountSlices(for: scope.base)
        let sections = source.segments.map { TargetLengthSection(title: $0.title, start: $0.start, end: $0.end) }
        let units = TargetLengthEditor.units(bounds: slices.map { ($0.start, $0.end) }, sections: sections)
        guard let plan = TargetLengthEditor.plan(units: units, target: target * scope.base.rate, fit: fit) else {
            return nil
        }
        return TargetLengthPreview(plan: plan, rate: scope.base.rate, clipCount: scope.originals.count)
    }

    func targetLengthMinimumDuration(for clipID: UUID) -> Double? {
        guard let scope = targetLengthScope(for: clipID) else { return nil }
        let slices = eightCountSlices(for: scope.base)
        guard slices.count >= 3, let first = slices.first, let last = slices.last else { return nil }
        return ((first.end - first.start) + (last.end - last.start)) / scope.base.rate
    }

    func applyTargetLength(_ target: Double, fit: TargetLengthFit, to clipID: UUID) {
        guard busy == nil else { return }
        guard let scope = targetLengthScope(for: clipID),
              let preview = targetLengthPreview(for: clipID, target: target, fit: fit) else {
            if fit == .atMost, let minimum = targetLengthMinimumDuration(for: clipID),
               target + 0.000_001 < minimum {
                error = AppText.format("目標太短，保留開頭和結尾至少需要 %.1f 秒。", minimum)
            } else {
                error = "指定長度需要這首歌的拍格，且片段至少有三個八拍。"
            }
            return
        }
        guard preview.plan.removesAudio else {
            status = "目前長度已符合目標"
            return
        }
        let parts = targetLengthClips(from: scope.base, runs: preview.plan.runs)
        guard let first = parts.first, let last = parts.last else { return }
        let originalIDs = Set(scope.originals.map(\.id))
        let partIDs = Set(parts.map(\.id))
        let anchors = crossfadePositionAnchors(excluding: originalIDs)
        let laneID = session.tracks[scope.laneIndex].id
        change(label: "指定長度自動剪") { project in
            var track = project.tracks[scope.laneIndex]
            track.clips.replaceSubrange(scope.lower..<(scope.lower + scope.originals.count), with: parts)
            if track.automatic {
                track.reflow(keepingPositions: anchors)
            } else {
                track.clips.sort { $0.position < $1.position }
            }
            project.tracks[scope.laneIndex] = track
            // A fade that followed the old ending now follows the new last part.
            for lane in project.tracks.indices {
                for index in project.tracks[lane].clips.indices {
                    let clip = project.tracks[lane].clips[index]
                    if let from = clip.crossfadeFrom, originalIDs.contains(from), !partIDs.contains(clip.id) {
                        project.tracks[lane].clips[index].crossfadeFrom = last.id
                    }
                }
            }
        }
        assignSelection(partIDs, primary: first.id, track: laneID)
        status = "已剪成 \(TargetLengthEditor.formatDuration(preview.duration))・刪除 \(preview.plan.removedCount) 個八拍"
    }

    /// Short source-handle crossfades keep each join on the beat grid without a click.
    private func targetLengthClips(from base: TimelineClip, runs: [TargetLengthRun]) -> [TimelineClip] {
        var parts: [TimelineClip] = []
        for (index, run) in runs.enumerated() {
            var part = base
            let isLast = index == runs.count - 1
            if let previous = parts.last {
                part.id = UUID()
                part.fadeIn = 0
                part.fadeInBend = nil
                part.transition = 0
                part.manualCrossfade = nil
                part.crossfadeFrom = previous.id
                part.crossfadeWidth = 0.030
                part.crossfadeBend = nil
            }
            if !isLast {
                part.fadeOut = 0
                part.fadeOutBend = nil
                part.outPreset = nil
                part.outEffectEnabled = nil
                part.outBeatDivision = nil
                part.outEffectRoute = nil
                part.outEffectStrengthSetting = nil
            }
            part.title = runs.count > 1 ? run.title : base.title
            part.start = run.start
            part.end = run.end
            part.position = parts.last?.finish ?? base.position
            part.splitGroup = nil
            part.analyzedRange = nil
            part.fadeIn = min(part.fadeIn, part.duration)
            part.fadeOut = min(part.fadeOut, part.duration)
            parts.append(part)
        }
        return parts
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

    func splitAtPlayhead() { splitAtPlayhead(musicalGrid: nil, division: .beat) }

    func splitAtPlayhead(musicalGrid: TimelineMusicalGrid?, division: MusicalSnapDivision) {
        let position = playhead
        guard position.isFinite,
              let clip = selectedClip ?? selectedTrack?.clips.last(where: { $0.position < position && position < $0.finish })
        else { return }
        let time = musicalGrid?.splitTime(position, in: clip, division: division) ?? position
        if time != position { seek(time) }
        split(clip, at: clip.start + (time - clip.position) * clip.rate)
    }

    func razorCut(in clip: TimelineClip, at time: Double, snap: Bool, edgeTolerance: Double,
                  sourceBeatTolerance: Double, musicalGrid: TimelineMusicalGrid?, division: MusicalSnapDivision)
        -> TimelineRazorCut? {
        let lower = clip.start + 0.020
        let upper = clip.end - 0.020
        guard busy == nil, clip.rate.isFinite, clip.rate > 0, lower <= upper,
              time > clip.position, time < clip.finish else { return nil }
        let bounds = lower...upper
        let raw = clip.start + (time - clip.position) * clip.rate

        func cut(at sourceTime: Double, snapped: Bool = false) -> TimelineRazorCut? {
            guard sourceTime >= lower - 1e-9, sourceTime <= upper + 1e-9 else { return nil }
            let safeTime = min(upper, max(lower, sourceTime))
            return TimelineRazorCut(time: clip.position + (safeTime - clip.start) / clip.rate,
                                    sourceTime: safeTime, snapped: snapped)
        }

        guard beatSnap, snap else { return cut(at: raw) }
        if let edge = nearestClipEdge(to: time, excluding: clip, within: bounds, tolerance: edgeTolerance),
           let result = cut(at: clip.start + (edge - clip.position) * clip.rate, snapped: true) {
            return result
        }
        if let musicalGrid {
            let snapped = musicalGrid.splitTime(time, in: clip, division: division)
            // The grid can have no legal point in a short clip. Keep a free cut in that case.
            let atGridLine = abs(musicalGrid.snap(snapped, division: division) - snapped) < 1e-9
            if atGridLine { return cut(at: clip.start + (snapped - clip.position) * clip.rate, snapped: true) }
        } else if let beat = nearbySourceBeat(at: raw, in: clip, within: bounds, tolerance: sourceBeatTolerance) {
            return cut(at: beat, snapped: true)
        }
        return cut(at: raw)
    }

    func splitWithRazor(_ id: UUID, at cut: TimelineRazorCut) {
        guard let clip = timelineClip(id) else { return }
        let resumeTime = timelinePlaying ? player?.currentTime : nil
        if split(clip, at: cut.sourceTime) { resumeTimeline(at: resumeTime) }
    }

    private func beatBoundary(for clip: TimelineClip, after beats: Int) -> Double? {
        guard beats > 0, let grid = beatGrid(for: clip) else {
            status = "此片段沒有可用的拍點"
            return nil
        }
        return grid.first + Double(beats) * grid.interval
    }

    private func beatGrid(for clip: TimelineClip) -> (first: Double, interval: Double)? {
        guard let source = media(clip.source), let bpm = source.bpm, bpm.isFinite, bpm > 0 else { return nil }
        let manual = clip.manualBeatGridOrigin
        let origin = manual ?? source.firstBeat
        let interval = 60 / bpm
        guard origin.isFinite, interval.isFinite, interval > 0 else { return nil }
        if let manual, manual >= clip.start, manual < clip.end { return (manual, interval) }
        let tolerance = min(0.070, interval / 4)
        let index = ceil((clip.start - origin - tolerance) / interval)
        return (origin + (manual == nil ? max(0, index) : index) * interval, interval)
    }

    @discardableResult
    private func split(_ clip: TimelineClip, at sourceTime: Double, minimumSourceLength: Double = 0.020,
                       rightTitle: String? = nil) -> Bool {
        guard busy == nil, sourceTime.isFinite else { return false }
        guard sourceTime >= clip.start + minimumSourceLength, sourceTime <= clip.end - minimumSourceLength else {
            status = "切點需要落在片段內"
            return false
        }
        let group = clip.splitGroup ?? clip.id
        var left = clip
        left.end = sourceTime
        left.fadeOut = 0
        left.fadeOutBend = nil
        left.outPreset = nil
        left.outEffectEnabled = nil
        left.outBeatDivision = nil
        left.outEffectRoute = nil
        left.outEffectStrengthSetting = nil
        left.splitGroup = group
        var right = clip
        right.id = UUID()
        if let rightTitle { right.title = rightTitle }
        right.start = sourceTime
        right.position = left.finish
        right.fadeIn = 0
        right.fadeInBend = nil
        right.transition = 0
        right.crossfadeFrom = nil
        right.crossfadeWidth = nil
        right.crossfadeBend = nil
        right.splitGroup = group
        guard let lane = session.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }),
              let index = session.tracks[lane].clips.firstIndex(where: { $0.id == clip.id }) else { return false }

        let selection = clip.clipGroup == nil ? [right.id] : groupedClipIDs(containing: clip.id).union([right.id])
        change(label: "分割片段") { project in
            var track = project.tracks[lane]
            track.clips.replaceSubrange(index...index, with: [left, right])
            if !track.automatic { track.clips.sort { $0.position < $1.position } }
            project.tracks[lane] = track
            assignSelection(selection, primary: right.id, track: track.id)
        }
        status = "已分割「\(clip.title)」"
        return true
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
            let anchors = crossfadePositionAnchors(excluding: ids)
            for i in project.tracks.indices {
                guard project.tracks[i].clips.contains(where: { ids.contains($0.id) }) else { continue }
                project.tracks[i].clips.removeAll { ids.contains($0.id) }
                project.tracks[i].reflow(keepingPositions: anchors)
            }
        }
        assignSelection([], primary: nil, track: trackID)
    }

    private func remember(_ label: String, project: MusicSession, affectsAudio: Bool = true) {
        if !redoHistory.isEmpty { redoHistory.removeAll() }
        history.append(HistoryEntry(affectsAudio: affectsAudio, label: label, snapshot: historySnapshot(project)))
        if history.count > 50 { history.removeFirst() }
    }

    private func historySnapshot(_ project: MusicSession) -> HistorySnapshot {
        HistorySnapshot(project: project, selection: selectedClipIDs, primary: clipID, track: trackID, source: sourceID)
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
        guard let label = history.last?.label, moveHistory(to: history.count - 1) else { return }
        status = "已復原「\(label)」"
    }

    func redo() {
        guard let label = redoHistory.last?.label, moveHistory(to: history.count + 1) else { return }
        status = "已重做「\(label)」"
    }

    func jumpToHistory(_ id: SessionHistoryRow.ID) {
        let rows = historyRows
        guard let index = rows.firstIndex(where: { $0.id == id }), moveHistory(to: index) else { return }
        status = AppText.format("已跳到剪輯紀錄「%@」", AppText.label(rows[index].label))
    }

    private func moveHistory(to index: Int) -> Bool {
        guard busy == nil, index != history.count, (0...(history.count + redoHistory.count)).contains(index) else { return false }
        var past = history
        var future = redoHistory
        var restored = historySnapshot(session)
        var affectsAudio = false

        // A row represents the result of its edit. On each stack the operation
        // keeps its identity while its snapshot changes to the other side of that edit.
        while past.count > index {
            var edit = past.removeLast()
            swap(&edit.snapshot, &restored)
            affectsAudio = affectsAudio || edit.affectsAudio
            future.append(edit)
        }
        while past.count < index {
            var edit = future.removeLast()
            swap(&edit.snapshot, &restored)
            affectsAudio = affectsAudio || edit.affectsAudio
            past.append(edit)
        }

        history = past
        redoHistory = future
        restoreHistory(restored, affectsAudio: affectsAudio)
        return true
    }

    private func restoreHistory(_ restored: HistorySnapshot, affectsAudio: Bool) {
        let auditionIDs = Set([inheritedStemPreviewSourceID, sourceAuditionCache?.sourceID].compactMap { $0 })
        for id in auditionIDs {
            let before = media(id)
            let after = restored.project.sources.first { $0.id == id }
            if before?.wholeSongStemParts != after?.wholeSongStemParts || before?.stemPaths != after?.stemPaths {
                discardSourceStemAudition(for: id)
            }
        }
        session = restored.project
        if session.mastering?.isActive != true { masteringAuditionBypassed = false }
        sourceID = session.sources.first(where: { $0.id == restored.source })?.id ?? session.sources.first?.id
        let knownIDs = Set(session.tracks.flatMap(\.clips).map(\.id))
        let selection = restored.selection.intersection(knownIDs)
        let track = session.tracks.first(where: { $0.id == restored.track })?.id ?? session.tracks.first?.id
        let primary = restored.primary.flatMap { selection.contains($0) ? $0 : nil }
        assignSelection(selection, primary: primary, track: track)
        markChanged(affectsAudio: affectsAudio, discardRedo: false)
    }

    private func markChanged(affectsAudio: Bool = true, discardRedo: Bool = true) {
        changeNumber &+= 1
        // An arrangement preview is a fixed render, so any project change makes it stale.
        if arrangementAuditionActive { stop() }
        arrangementPreview = nil
        if discardRedo, !redoHistory.isEmpty { redoHistory.removeAll() }
        pruneAudioCaches()
        if !dirty { dirty = true }
        guard affectsAudio else { return }
        masteringSuggestion = nil
        invalidateTimelineCache()
        if !previewingSource { stopPlayer() }
    }

    private func pruneAudioCaches() {
        var unusedAudio = Set(audio.keys)
        var unusedStems = Set(stemAudio.keys)

        func retainAssets(in sources: [SourceMedia]) {
            for source in sources {
                if unusedAudio.isEmpty, unusedStems.isEmpty { return }
                unusedAudio.remove(source.id)
                if !unusedStems.isEmpty, let paths = source.stemPaths {
                    unusedStems.subtract(paths.values)
                }
            }
        }

        // Most edits keep all cached audio in the current project. Consult undo
        // and redo only for assets that might otherwise be released.
        retainAssets(in: session.sources)
        guard !unusedAudio.isEmpty || !unusedStems.isEmpty else { return }
        for entries in [history, redoHistory] {
            for entry in entries {
                retainAssets(in: entry.project.sources)
                if unusedAudio.isEmpty, unusedStems.isEmpty { return }
            }
        }
        for id in unusedAudio { audio.removeValue(forKey: id) }
        for path in unusedStems { stemAudio.removeValue(forKey: path) }
    }

    var projectDirectory: URL? { file.flatMap(SessionPackage.projectDirectory(containing:)) }

    private var automaticBackupDirectory: URL? {
        guard let path = UserDefaults.standard.string(forKey: "beatblocks.autoBackupPath"), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func autoBackup() async {
        let retention = UserDefaults.standard.object(forKey: "beatblocks.autoBackupCount") as? Int ?? 10
        let stamp = BackupStamp(change: changeNumber, retention: retention, customDirectory: automaticBackupDirectory)
        guard dirty, !backupWriteInProgress, lastBackup != stamp else { return }
        let project = session
        let document = file
        let projectAccess = document.map { SandboxFileAccess.access(to: projectParent(for: $0), writable: true) }
        let customAccess = stamp.customDirectory.map { SandboxFileAccess.access(to: $0, writable: true) }
        #if BEATBLOCKS_MAC_APP_STORE
        // An automatic operation cannot request access. Keep recovery snapshots in the container
        // until the user grants the project folder during an explicit save.
        let backupDocument = projectAccess.flatMap {
            FileManager.default.isWritableFile(atPath: $0.url.path) ? document : nil
        }
        #else
        let backupDocument = document
        #endif
        let id = recoveryID
        backupWriteInProgress = true
        defer {
            withExtendedLifetime((projectAccess, customAccess)) {}
            backupWriteInProgress = false
        }
        do {
            _ = try await Task.detached(priority: .utility) {
                try SessionPackage.autoBackup(project, document: backupDocument, recoveryID: id,
                                              retaining: stamp.retention, customDirectory: customAccess?.url)
            }.value
            if recoveryID == id { lastBackup = stamp }
        } catch {
            if recoveryID == id, dirty { status = AppText.label("自動備份失敗，請確認備份資料夾可寫入。") }
        }
    }

    func openAutomaticBackup() {
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.beatBlocksSession]
        panel.directoryURL = SessionPackage.autoBackupDirectory(for: file, customDirectory: automaticBackupDirectory)
        guard panel.runModal() == .OK, let url = panel.url, confirmSwitch() else { return }
        openSession(url, selection: SandboxFileAccess.selected(url, writable: true))
    }

    func confirmClose() -> Bool { confirmSwitch() }

    func save(saveAs: Bool = false) {
        guard busy == nil else { return }
        let createsProject = saveAs || file == nil
        let destination: URL
        let mediaStorage: SessionMediaStorage
        let scope: SandboxFileAccess.Access?
        if createsProject {
            let options = SessionMediaStorage.allCases
            let defaultStorage = SessionMediaStorage.current
            let title = AppText.label("這次儲存的音檔")
            let defaultName = file?.deletingPathExtension().lastPathComponent
                ?? importedAuditionSessionName ?? selectedSource?.label ?? "未命名"
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.addItems(withTitles: options.map { AppText.label($0.optionTitle) })
            popup.selectItem(at: options.firstIndex(of: defaultStorage) ?? 0)
            popup.setAccessibilityLabel(title)
            let accessory = NSStackView(views: [NSTextField(labelWithString: title), popup])
            accessory.orientation = .horizontal
            accessory.alignment = .firstBaseline
            accessory.spacing = 10
            accessory.edgeInsets = NSEdgeInsets(top: 6, left: 4, bottom: 8, right: 4)
            accessory.setFrameSize(accessory.fittingSize)
            #if BEATBLOCKS_MAC_APP_STORE
            // SessionPackage creates a directory and its managed files next to the chosen name.
            // NSSavePanel grants a single file, so ask for the destination directory instead.
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = AppText.label("儲存")
            panel.title = AppText.label("選擇專案資料夾")
            let name = NSTextField(string: defaultName)
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
            name.setAccessibilityLabel(AppText.label("專案名稱"))
            let nameRow = NSStackView(views: [NSTextField(labelWithString: AppText.label("專案名稱")), name])
            nameRow.orientation = .horizontal
            nameRow.alignment = .firstBaseline
            let fields = NSStackView(views: [nameRow, accessory])
            fields.orientation = .vertical
            fields.alignment = .leading
            fields.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
            fields.setFrameSize(fields.fittingSize)
            panel.accessoryView = fields
            panel.isAccessoryViewDisclosed = true
            #else
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.beatBlocksSession]
            panel.nameFieldStringValue = defaultName + ".beatblocks"
            panel.accessoryView = accessory
            #endif
            panel.directoryURL = projectDirectory?.deletingLastPathComponent() ?? file?.deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            #if BEATBLOCKS_MAC_APP_STORE
            let proposed = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !proposed.isEmpty, proposed != ".", proposed != "..",
                  proposed.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\u{0000}")) == nil else {
                error = AppText.label("請填寫有效的專案名稱。")
                return
            }
            let folderAccess = SandboxFileAccess.selected(url, writable: true)
            scope = folderAccess
            let suffix = proposed.lowercased().hasSuffix(".beatblocks") ? "" : ".beatblocks"
            destination = folderAccess.url.appendingPathComponent(proposed + suffix)
            #else
            destination = url
            scope = nil
            #endif
            let index = popup.indexOfSelectedItem
            mediaStorage = options.indices.contains(index) ? options[index] : defaultStorage
        } else if let file {
            #if BEATBLOCKS_MAC_APP_STORE
            guard let folderAccess = requestProjectFolder(for: file) else { return }
            scope = folderAccess
            #else
            scope = nil
            #endif
            let documentAccess = SandboxFileAccess.access(to: file, writable: true)
            destination = documentAccess.url
            mediaStorage = withExtendedLifetime(documentAccess) {
                SessionPackage.mediaStorage(for: destination.resolvingSymlinksInPath().standardizedFileURL) ?? .current
            }
        } else {
            return
        }
        defer { withExtendedLifetime(scope) {} }
        guard canWrite(destination) else { return }
        do {
            let saved = try createsProject
                ? SessionPackage.create(session, chosenDocument: destination, mediaStorage: mediaStorage)
                : SessionPackage.update(session, document: destination, mediaStorage: mediaStorage)
            adoptSavedProject(saved)
            recordRecentSession(saved.document)
            dirty = false
            status = "已儲存 \(saved.document.lastPathComponent)"
            if saved.missingStemCount > 0 {
                status += "・\(saved.missingStemCount) 個聲部檔案缺失，可重新分離"
            }
        } catch { self.error = error.localizedDescription }
    }

    private func projectParent(for document: URL) -> URL {
        let folder = document.deletingLastPathComponent()
        guard folder.lastPathComponent == "Backup" else { return folder }
        return SessionPackage.projectDirectory(containing: document) ?? folder.deletingLastPathComponent()
    }

    #if BEATBLOCKS_MAC_APP_STORE
    private func requestProjectFolder(for document: URL, force: Bool = false) -> SandboxFileAccess.Access? {
        let expected = projectParent(for: document).resolvingSymlinksInPath().standardizedFileURL
        let existing = SandboxFileAccess.access(to: expected, writable: true)
        if !force, FileManager.default.isWritableFile(atPath: existing.url.path) { return existing }
        let panel = NSOpenPanel()
        panel.title = AppText.label("選擇專案資料夾")
        panel.message = AppText.format("請選擇包含「%@」的專案資料夾。", document.lastPathComponent)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = expected
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path == expected.path else {
            error = AppText.format("請選擇包含「%@」的專案資料夾。", document.lastPathComponent)
            return nil
        }
        return SandboxFileAccess.selected(folder, writable: true)
    }
    #endif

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
        guard busy == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.beatBlocksSession] + UTType.auditionSessionTypes
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFromFinder(url)
    }

    func openRecentSession(_ url: URL) {
        guard busy == nil, url.resolvingSymlinksInPath() != file?.resolvingSymlinksInPath() else { return }
        let access = SandboxFileAccess.access(to: url)
        guard FileManager.default.isReadableFile(atPath: access.url.path) else {
            error = "找不到 Session「\(url.lastPathComponent)」。請確認原本的專案資料夾或外接磁碟。"
            return
        }
        if confirmSwitch() { openSession(access.url, selection: access) }
    }

    private func recordRecentSession(_ url: URL) {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        recentSessions = Array(([canonical] + recentSessions.filter { $0 != canonical }).prefix(12))
        UserDefaults.standard.set(recentSessions.map(\.path), forKey: "beatblocks.recentSessions")
    }

    func openSession(_ requested: URL, selection: SandboxFileAccess.Access? = nil) {
        if handleAuditionSessionSelection([requested]) { return }
        guard busy == nil else { return }
        let documentAccess = selection ?? SandboxFileAccess.access(to: requested)
        let url = documentAccess.url
        busy = "正在讀取 Session 與拍點資料"
        stop()
        Task {
            let existingFolder = SandboxFileAccess.access(to: projectParent(for: url))
            defer {
                withExtendedLifetime((documentAccess, existingFolder)) {}
                busy = nil
            }
            do {
                let projectOnDisk = try await Task.detached(priority: .userInitiated) {
                    try SessionPackage.read(at: url)
                }.value
                #if BEATBLOCKS_MAC_APP_STORE
                var project = projectOnDisk
                var chosenFolder: SandboxFileAccess.Access?
                defer { withExtendedLifetime(chosenFolder) {} }
                if project.sources.contains(where: {
                    !$0.path.hasPrefix("/") || ($0.stemPaths?.values.contains { !$0.hasPrefix("/") } ?? false)
                }) {
                    guard let access = requestProjectFolder(for: url, force: true) else { return }
                    chosenFolder = access
                    project = try await Task.detached(priority: .userInitiated) {
                        try SessionPackage.read(at: url)
                    }.value
                }
                let originalPaths = project.sources.map(\.path)
                var selectedAssets: [SandboxFileAccess.Access] = []
                defer { withExtendedLifetime(selectedAssets) {} }
                for index in project.sources.indices {
                    let source = project.sources[index]
                    guard source.path.hasPrefix("/") else {
                        throw SessionIssue(message: AppText.format("無法讀取「%@」的專案音檔。", source.label))
                    }
                    let original = URL(fileURLWithPath: source.path)
                    let existing = SandboxFileAccess.access(to: original)
                    let access: SandboxFileAccess.Access
                    if FileManager.default.isReadableFile(atPath: existing.url.path) {
                        access = existing
                    } else if let granted = requestMissingSource(source, near: original.deletingLastPathComponent()) {
                        access = granted
                    } else {
                        return
                    }
                    selectedAssets.append(access)
                    project.sources[index].path = canonicalAudioURL(access.url).path
                }
                let didRelink = project.sources.map(\.path) != originalPaths
                let projectToOpen = project
                #else
                let projectToOpen = projectOnDisk
                let didRelink = false
                #endif
                let (loaded, sources, stems, missingStems) = try await Task.detached(priority: .userInitiated) {
                    var loaded = projectToOpen
                    guard loaded.version == 1, !loaded.tracks.isEmpty else {
                        throw SessionIssue(message: "這個 Session 的格式版本不支援。")
                    }
                    var sources: [UUID: SongAudio] = [:]
                    var stems: [String: SongAudio] = [:]
                    var missingStems: [String] = []
                    var requiredParts: [UUID: Set<StemPart>] = [:]
                    if BuildEdition.isPro {
                        let storedSources = Dictionary(loaded.sources.map { ($0.id, $0) },
                                                       uniquingKeysWith: { first, _ in first })
                        requiredParts = storedSources.mapValues { $0.wholeSongStemParts ?? [] }
                        for stored in loaded.tracks.flatMap(\.clips) {
                            let clip = stored.inheritingStems(from: storedSources[stored.source])
                            let parts = clip.requiredStemParts
                            if !parts.isEmpty { requiredParts[clip.source, default: []].formUnion(parts) }
                        }
                    }
                    for index in loaded.sources.indices {
                        let source = loaded.sources[index]
                        guard FileManager.default.isReadableFile(atPath: source.path) else {
                            throw SessionIssue(message: "找不到原始音檔「\(source.label)」。請放回原位置後重新開啟。")
                        }
                        let sourceURL = URL(fileURLWithPath: source.path)
                        let decoded = try AudioIO.load(sourceURL)
                        sources[source.id] = decoded
                        var missing = false
                        for part in requiredParts[source.id] ?? [] {
                            do {
                                let cached = try Self.readStemAssets(source.stemPaths ?? [:], parts: [part], matching: decoded)
                                stems.merge(cached) { existing, _ in existing }
                            } catch { missing = true }
                        }
                        if missing { missingStems.append(source.label) }
                        if source.beatGridDiagnostics == nil, source.bpm != nil {
                            loaded.sources[index].beatGridDiagnostics = SongAnalyzer.analyze(
                                decoded, cueTimes: AudioIO.cueTimes(sourceURL)
                            ).beatGridDiagnostics
                        }
                    }
                    loaded.arrangement = loaded.arrangement?.keepingSamples(in: sources.mapValues(\.duration))
                    return (loaded, sources, stems, missingStems)
                }.value
                if let cache = sourceAuditionCache { try? FileManager.default.removeItem(at: cache.url) }
                sourceAuditionCache = nil
                session = loaded
                masteringAuditionBypassed = false
                masteringSuggestion = nil
                audio = sources
                stemAudio = stems
                sourceID = session.sources.first?.id
                assignSelection([], primary: nil, track: session.tracks.first?.id)
                let isBackup = SessionPackage.isBackup(url)
                file = isBackup ? nil : url
                importedAuditionSessionName = nil
                documentRevision += 1
                recoveryID = UUID()
                lastBackup = nil
                recordRecentSession(url)
                dirty = didRelink
                invalidateTimelineCache()
                history.removeAll()
                redoHistory.removeAll()
                playhead = 0
                status = isBackup ? "已開啟備份 \(url.lastPathComponent)" : "已開啟 \(url.lastPathComponent)"
                if !missingStems.isEmpty {
                    error = AppText.format("「%@」有分離音軌無法讀取。請重新準備 Stem，或還原原音並將效果路由設回全曲。",
                                           missingStems.prefix(3).joined(separator: "、"))
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func openFromFinder(_ url: URL) {
        guard url.isFileURL else { return }
        if handleAuditionSessionSelection([url]) { return }
        if url.pathExtension.lowercased() == "beatblocks" {
            guard busy == nil, url != file, confirmSwitch() else { return }
            openSession(url, selection: SandboxFileAccess.selected(url, writable: true))
        } else {
            importSource(url)
        }
    }

    #if BEATBLOCKS_MAC_APP_STORE
    private func requestMissingSource(_ source: SourceMedia, near folder: URL) -> SandboxFileAccess.Access? {
        let panel = NSOpenPanel()
        panel.title = AppText.label("連結原始音檔")
        panel.message = AppText.format("請選擇「%@」的原始音檔。", source.label)
        panel.directoryURL = folder
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return SandboxFileAccess.selected(url)
    }
    #endif

    @discardableResult
    func handleAuditionSessionSelection(_ urls: [URL]) -> Bool {
        guard let selected = urls.first(where: AuditionSessionImport.isDocument) else { return false }
        guard busy == nil else { return true }
        guard urls.count == 1 else {
            error = AppText.label("一次只能轉換一個 Audition Session，請單獨開啟 .sesx 檔。")
            return true
        }
        let documentAccess = SandboxFileAccess.selected(selected)
        let project = documentAccess.url
        error = nil
        busy = "正在檢查 Audition 專案"
        Task {
            let folderAccess = SandboxFileAccess.access(to: project.deletingLastPathComponent())
            defer { withExtendedLifetime((documentAccess, folderAccess)) {} }
            do {
                let plan = try await Task.detached(priority: .userInitiated) {
                    try AuditionSessionImport.inspect(project)
                }.value
                busy = nil
                guard confirmAuditionImport(project, plan: plan), let relinked = relinkAuditionMedia(plan, project: project),
                      busy == nil else { return }
                defer { withExtendedLifetime(relinked) {} }
                let linkedURLs = relinked.mapValues(\.url)
                busy = "正在轉換 Audition 專案"
                let converted = try await Task.detached(priority: .userInitiated) {
                    try AuditionSessionImport.load(plan, relinked: linkedURLs)
                }.value
                busy = nil
                guard confirmSwitch() else { return }
                adoptAuditionSession(converted, importedFrom: project)
            } catch {
                busy = nil
                self.error = error.localizedDescription
            }
        }
        return true
    }

    private func confirmAuditionImport(_ url: URL, plan: AuditionSessionImport.Plan) -> Bool {
        let alert = NSAlert()
        alert.messageText = AppText.format("要轉換 Audition 專案「%@」嗎？", url.deletingPathExtension().lastPathComponent)
        var explanation = [AppText.label("將以新 BeatBlocks 專案開啟。原有 .sesx 和音檔會保留。")]
        if plan.media.contains(where: { $0.resolvedURL == nil }) {
            explanation.append(AppText.label("有原始音檔需要重新連結。"))
        }
        if !plan.warnings.isEmpty {
            explanation.append(AppText.label("轉換時需確認的項目") + "\n" + plan.warnings.map { "• \($0)" }.joined(separator: "\n"))
        }
        alert.informativeText = explanation.joined(separator: "\n\n")
        alert.addButton(withTitle: AppText.label("轉檔匯入"))
        alert.addButton(withTitle: AppText.label("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func relinkAuditionMedia(_ plan: AuditionSessionImport.Plan, project: URL) -> [String: SandboxFileAccess.Access]? {
        var resolved: [String: SandboxFileAccess.Access] = [:]
        for media in plan.media where media.resolvedURL == nil {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.audio]
            panel.title = AppText.label("連結 Audition 原始音檔")
            panel.message = AppText.format("請選擇「%@」的原始音檔。", media.name)
            panel.directoryURL = project.deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            resolved[media.id] = SandboxFileAccess.selected(url)
        }
        return resolved
    }

    private func adoptAuditionSession(_ converted: AuditionSessionImport.Result, importedFrom url: URL) {
        stop()
        if let cache = sourceAuditionCache { try? FileManager.default.removeItem(at: cache.url) }
        sourceAuditionCache = nil
        session = converted.project
        masteringAuditionBypassed = false
        masteringSuggestion = nil
        audio = converted.audio
        stemAudio = [:]
        history.removeAll()
        redoHistory.removeAll()
        sourceID = session.sources.first?.id
        assignSelection([], primary: nil, track: session.tracks.first?.id)
        file = nil
        importedAuditionSessionName = url.deletingPathExtension().lastPathComponent
        documentRevision += 1
        recoveryID = UUID()
        lastBackup = nil
        dirty = true
        invalidateTimelineCache()
        playhead = 0
        status = AppText.format("已轉換 Audition 專案「%@」，請儲存為 BeatBlocks Session。", url.deletingPathExtension().lastPathComponent)
    }

    func newSession() {
        guard busy == nil, confirmSwitch() else { return }
        stop()
        session = MusicSession()
        masteringAuditionBypassed = false
        masteringSuggestion = nil
        audio = [:]
        stemAudio = [:]
        history = []
        redoHistory = []
        sourceID = nil
        assignSelection([], primary: nil, track: session.tracks.first?.id)
        file = nil
        importedAuditionSessionName = nil
        documentRevision += 1
        recoveryID = UUID()
        lastBackup = nil
        dirty = false
        invalidateTimelineCache()
        playhead = 0
        status = "匯入一首歌來開始"
    }

    private func confirmSwitch() -> Bool {
        guard dirty else { return true }
        let prompt = NSAlert()
        prompt.messageText = AppText.label("要儲存目前的 Session 嗎？")
        if busy != nil { prompt.informativeText = AppText.label("目前有音訊作業正在執行。請等作業完成後儲存。") }
        prompt.addButton(withTitle: AppText.label("儲存"))
        prompt.addButton(withTitle: AppText.label("取消"))
        prompt.addButton(withTitle: AppText.label("捨棄變更"))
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
        try mixInputs(of: session)
    }

    /// Mix inputs of `project`, which must share the current session's sources (source lookups still read `session`).
    private func mixInputs(of project: MusicSession) throws -> [MixClip] {
        var inputs: [MixClip] = []
        let floatingBounces = Set(project.sources.lazy.filter { $0.preservesMixHeadroom == true }.map(\.id))
        let locations = timelinePlacements(project.tracks)
        var fixedByIncoming: [UUID: CrossfadeWindow] = [:]
        var timelineFades: [UUID: [TimelineFade]] = [:]
        var fixedParticipants: Set<UUID> = []
        var preRollStarts: [UUID: Double] = [:]
        var postRollEnds: [UUID: Double] = [:]
        for track in project.tracks {
            for clip in track.clips {
                guard !clip.muted, let window = fixedCrossfade(for: clip, in: track.id, locations: locations),
                      locations[window.outgoingClipID]?.clip.muted == false else { continue }
                fixedByIncoming[clip.id] = window
                fixedParticipants.insert(window.outgoingClipID)
                fixedParticipants.insert(window.incomingClipID)
                if window.duration > 0.000_001 {
                    timelineFades[window.outgoingClipID, default: []].append(
                        TimelineFade(start: window.start, end: window.end, fadeIn: false, bend: window.bend)
                    )
                    timelineFades[window.incomingClipID, default: []].append(
                        TimelineFade(start: window.start, end: window.end, fadeIn: true, bend: window.bend)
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
        let hasSolo = project.tracks.contains(where: \.solo)
        for lane in project.tracks where !lane.muted && lane.volume > 0 && (!hasSolo || lane.solo) {
            var audibleLane = lane
            audibleLane.clips = lane.clips.filter { !$0.muted }.map { $0.inheritingStems(from: media($0.source)) }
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
                let groups = groupClipAudio(audibleParts, combining: clip.hasAudibleContinuousEffect,
                                            out: { clipOutEffect(clip, for: $0, cutoff: clip.finish) },
                                            continuous: { clipContinuousEffect(clip, for: $0) })
                for group in groups {
                    let end = min(sourceEnd, group.audio.duration)
                    let render = RenderClip(start: sourceStart, end: end,
                        fadeIn: max(clip.fadeIn, leftOverlap, needsIn ? 0.004 : 0),
                        fadeOut: max(clip.fadeOut, rightOverlap, needsOut ? 0.004 : 0), crossfade: 0,
                        rate: clip.rate, preservePitch: clip.preservePitch,
                        fadeInBend: clip.fadeIn > 0 ? clip.fadeInBend ?? 0 : 0,
                        fadeOutBend: clip.fadeOut > 0 ? clip.fadeOutBend ?? 0 : 0)
                    inputs.append(MixClip(audio: group.audio, clip: render, position: renderPosition,
                                          gain: Float(track.volume * clip.gainLinear),
                                          timelineFades: timelineFades[clip.id] ?? [],
                                          outEffect: group.outEffect,
                                          trackID: track.id, preserveHeadroom: floatingBounces.contains(clip.source),
                                          djMixer: track.djMixer, gainPoints: clip.gainPoints ?? [],
                                          pan: clip.pan, panPoints: clip.panPoints ?? [],
                                          continuousEffect: group.continuousEffect, additionalAudio: group.additionalAudio))
                }
            }
        }
        let duration = project.duration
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
              (!BuildEdition.isPro || left.stemSelection == right.stemSelection),
              !left.hasAudibleContinuousEffect, !right.hasAudibleContinuousEffect else { return true }
        let outgoingGain = left.gainDB + ClipGainEnvelope(left.gainPoints ?? []).decibels(at: left.end)
        let incomingGain = right.gainDB + ClipGainEnvelope(right.gainPoints ?? []).decibels(at: right.start)
        let outgoingPan = ClipPanEnvelope(left.panPoints ?? [], basePan: left.pan).pan(at: left.end)
        let incomingPan = ClipPanEnvelope(right.panPoints ?? [], basePan: right.pan).pan(at: right.start)
        return abs(outgoingGain - incomingGain) > 0.000_001 || abs(outgoingPan - incomingPan) > 0.000_001
    }

    private func clipAudioParts(_ clip: TimelineClip, original: SongAudio) throws -> [ClipAudioPart] {
        guard BuildEdition.isPro else { return [ClipAudioPart(stem: nil, audio: original)] }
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
        if clip.continuousFXSettings.route != nil, clip.hasAudibleContinuousEffect {
            return SessionIssue(message: AppText.format(
                "「%@」的持續效果路由需要 Stem。請重新準備 Stem，或將路由設回全曲。", title
            ))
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
                    result.clips[index].fadeOutBend = clip.fadeOutBend
                    continue
                }
                recent[group] = result.clips.count
            }
            result.clips.append(clip)
        }
        return result
    }

    func setMasterEffect(_ effect: MasterEffect?) {
        guard BuildEdition.isPro, busy == nil, effect != session.masterEffect else { return }
        change(label: "調整主輸出效果") { $0.masterEffect = effect }
        if let effect {
            status = effect.bypassed ? "已旁通主輸出效果" : "主輸出效果 · \(effect.name)"
        } else {
            status = "已清除主輸出效果"
        }
    }

    func setMastering(_ settings: MasteringSettings?) {
        guard busy == nil, settings != session.mastering else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        let updatePausedMonitor = masteringMonitoringEnabled && cacheMatchesSession && !previewingSource
        change(label: "調整母帶效果") { $0.mastering = settings }
        if settings?.isActive != true { masteringAuditionBypassed = false }
        if let resumeTime { resumeTimeline(at: resumeTime) }
        else if updatePausedMonitor { playTimeline(at: playhead, shouldPlay: false) }
    }

    func setMasterVolume(_ gain: Double) {
        guard busy == nil, gain.isFinite else { return }
        let value = MusicSession.normalizedMasterVolume(gain)
        guard value != session.masterVolume else { return }
        let resumeTime = timelinePlaying ? player?.currentTime : nil
        let updatePausedMonitor = masteringMonitoringEnabled && cacheMatchesSession && !previewingSource
        change(label: "調整主輸出音量") { $0.masterVolume = value }
        if let resumeTime { resumeTimeline(at: resumeTime) }
        else if updatePausedMonitor { playTimeline(at: playhead, shouldPlay: false) }
    }

    func setMasteringAuditionBypassed(_ value: Bool) {
        guard busy == nil, masteringAuditionBypassed != value,
              !value || session.mastering?.isActive == true else { return }
        let resumeTime = playing && !previewingSource ? player?.currentTime : nil
        let updatePausedMonitor = masteringMonitoringEnabled && cacheMatchesSession && !previewingSource
        masteringAuditionBypassed = value
        invalidateTimelineCache()
        if let resumeTime { resumeTimeline(at: resumeTime) }
        else if updatePausedMonitor { playTimeline(at: playhead, shouldPlay: false) }
    }

    func setMasteringMonitoring(_ enabled: Bool) {
        masteringMonitoringEnabled = enabled
        if enabled { primeMasteringMonitor() }
        else { cancelMasteringMonitorPreparation() }
    }

    func analyzeMastering(options: MasteringAnalysisOptions = MasteringAnalysisOptions()) {
        guard busy == nil else { return }
        do {
            let inputs = try mixInputs()
            let effect = session.masterEffect
            let trackEffects = trackEffectsForRender
            let settings = session.mastering ?? MasteringSettings()
            let masterVolume = session.masterVolume
            let analysisStart = playhead
            masteringSuggestion = nil
            error = nil
            busy = "正在分析主輸出"
            Task {
                defer { busy = nil }
                do {
                    let suggestion = try await Task.detached(priority: .userInitiated) {
                        let audio = try await Self.readMasteringInput(inputs, effect: effect, trackEffects: trackEffects,
                                                                      masterVolume: masterVolume)
                        return options.suggestion(for: audio, at: analysisStart, current: settings)
                    }.value
                    masteringSuggestion = suggestion
                    status = suggestion == nil ? "主輸出沒有可分析的聲音" : "已完成主輸出分析，可檢視並套用建議"
                } catch {
                    self.error = error.localizedDescription
                }
            }
        } catch {
            masteringSuggestion = nil
            self.error = error.localizedDescription
        }
    }

    func applyMasteringSuggestion() {
        guard busy == nil, let suggestion = masteringSuggestion else { return }
        masteringSuggestion = nil
        setMastering(suggestion.settings)
        status = "已套用主輸出分析建議"
    }

    func discardMasteringSuggestion() {
        guard masteringSuggestion != nil else { return }
        masteringSuggestion = nil
        status = "已略過主輸出分析建議"
    }

    func analyzeSourceMastering(_ sourceID: UUID, at seconds: Double, settings: SourceAuditionSettings,
                                 options: MasteringAnalysisOptions = MasteringAnalysisOptions()) {
        guard busy == nil, self.sourceID == sourceID, seconds.isFinite,
              (0.5...2).contains(settings.rate), (0...1.5).contains(settings.volume),
              let source = media(sourceID), let song = audio[sourceID] else { return }
        cancelSourceMasteringAnalysis()
        error = nil

        let request = UUID()
        sourceMasteringAnalysisID = request
        let required = requiredSourceAuditionStems(for: source, settings: settings)
        if let required, !availableStems(required, for: sourceID) {
            if source.wholeSongStemParts != nil {
                cancelSourceMasteringAnalysis()
                error = AppText.format("「%@」的整首歌曲 Stem 尚未就緒。請重新套用 Stem，或還原原音。", source.label)
            } else {
                prepareStemAssets(forSource: sourceID, recordPreparation: false) { [weak self] in
                    guard let self, self.sourceMasteringAnalysisID == request, self.sourceID == sourceID else { return }
                    self.analyzeSourceMastering(sourceID, at: seconds, settings: settings, options: options)
                }
            }
            return
        }
        var inputSettings = settings
        inputSettings.mastering = MasteringSettings()
        let useOriginal = required == nil && sourceAuditionUsesOriginal(inputSettings)
        let parts = required.map { cachedStemParts($0, source: source) } ?? [ClipAudioPart(stem: nil, audio: song)]
        let mix = useOriginal ? nil : sourceAuditionMix(source, parts: parts, start: 0,
                                                       end: song.duration, settings: inputSettings, isExcerpt: false)
        let analysisStart = seconds / settings.rate
        busy = "正在分析單曲"
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let signal: SongAudio
            if let mix {
                signal = try await Self.readMasteringInput(mix.inputs, effect: nil, trackEffects: mix.inserts, masterVolume: 1)
            } else {
                signal = song
            }
            try Task.checkCancellation()
            return options.suggestion(for: signal, at: analysisStart, current: settings.mastering)
        }
        sourceMasteringAnalysisTask = Task { [weak self] in
            defer {
                if let self, self.sourceMasteringAnalysisID == request {
                    self.sourceMasteringAnalysisID = nil
                    self.sourceMasteringAnalysisTask = nil
                    self.busy = nil
                }
            }
            do {
                let proposal = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled, self.sourceMasteringAnalysisID == request,
                      self.sourceID == sourceID else { return }
                self.sourceMasteringSuggestion = proposal
                self.status = proposal == nil ? "單曲沒有可分析的聲音" : "已完成單曲分析，可檢視並套用建議"
            } catch {
                if let self, !Task.isCancelled, self.sourceMasteringAnalysisID == request {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func takeSourceMasteringSuggestion(for sourceID: UUID) -> MasteringSettings? {
        guard busy == nil, self.sourceID == sourceID, let proposal = sourceMasteringSuggestion else { return nil }
        sourceMasteringSuggestion = nil
        status = "已套用單曲分析建議"
        return proposal.settings
    }

    func discardSourceMasteringSuggestion() {
        guard sourceMasteringSuggestion != nil else { return }
        sourceMasteringSuggestion = nil
        status = "已略過單曲分析建議"
    }

    func cancelSourceMasteringAnalysis() {
        sourceMasteringAnalysisID = nil
        if let sourceMasteringAnalysisTask {
            sourceMasteringAnalysisTask.cancel()
            self.sourceMasteringAnalysisTask = nil
            busy = nil
        }
        if sourceMasteringSuggestion != nil { sourceMasteringSuggestion = nil }
    }

    var trackEffectsForRender: [UUID: TrackEffect] { Self.trackEffects(of: session.tracks) }

    static func trackEffects(of tracks: [TrackLane]) -> [UUID: TrackEffect] {
        guard BuildEdition.isPro else { return [:] }
        return Dictionary(tracks.compactMap { track in track.effect.map { (track.id, $0) } },
                          uniquingKeysWith: { first, _ in first })
    }

    func setTrackEffect(_ effect: TrackEffect?, on trackID: UUID) {
        guard BuildEdition.isPro, busy == nil, let index = session.tracks.firstIndex(where: { $0.id == trackID }),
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
                                               floatingPointOutput: Bool = false, mastering: MasteringSettings? = nil,
                                               masterVolume: Double = 1,
                                               bypassMastering: Bool = false, captureMasteringMonitor: Bool = false,
                                               retainMasteringInputAt: URL? = nil)
        async throws -> (duration: Double, levels: [UUID: TrackLevelEnvelope], monitor: MasteringMonitor?) {
        let useMasteringChain = BuildEdition.isPro && mastering?.isActive == true
        let appliedMastering = useMasteringChain && !bypassMastering ? mastering : nil
        let preMaster = appliedMastering == nil ? url : (retainMasteringInputAt ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBlocks-PreMastering-\(UUID().uuidString).wav"))
        defer {
            if preMaster != url && preMaster != retainMasteringInputAt {
                try? FileManager.default.removeItem(at: preMaster)
            }
        }

        let result = try await renderPreMaster(inputs, to: preMaster, effect: effect, trackEffects: trackEffects,
                                               meter: meter, floatingPointOutput: floatingPointOutput || useMasteringChain,
                                               preserveHeadroom: useMasteringChain, masterVolume: masterVolume)
        if let appliedMastering {
            let audio = try AudioIO.load(preMaster)
            let processed = MasteringDSP.process(audio, settings: appliedMastering)
            try AudioIO.writeFloatingMix(processed, to: url)
            let monitor = captureMasteringMonitor ? MasteringAnalyzer.monitor(input: audio, output: processed) : nil
            return (processed.duration, result.levels, monitor)
        }
        let monitor = captureMasteringMonitor ? (try? AudioIO.load(url)).map {
            MasteringAnalyzer.monitor(input: $0, output: $0)
        } : nil
        return (result.duration, result.levels, monitor)
    }

    private nonisolated static func renderPreMaster(_ inputs: [MixClip], to url: URL, effect: MasterEffect?,
                                                    trackEffects: [UUID: TrackEffect], meter: Bool = false,
                                                    floatingPointOutput: Bool, preserveHeadroom: Bool,
                                                    masterVolume: Double)
        async throws -> (duration: Double, levels: [UUID: TrackLevelEnvelope]) {
        let prepared = BuildEdition.isPro ? try await TrackEffectRender.inputs(inputs, effects: trackEffects) : inputs
        let active = BuildEdition.isPro ? effect.flatMap { $0.bypassed ? nil : $0 } : nil
        let mixOutput = active == nil ? url : FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBlocks-MainOut-\(UUID().uuidString).wav")
        defer { if mixOutput != url { try? FileManager.default.removeItem(at: mixOutput) } }
        let changeVolume = masterVolume != 1
        let floatingMix = floatingPointOutput || changeVolume
        var result = meter
            ? try AudioIO.mixWithTrackLevels(prepared, to: mixOutput, floatingPointOutput: floatingMix,
                                            preserveHeadroom: preserveHeadroom || changeVolume)
            : (duration: try AudioIO.mix(prepared, to: mixOutput, floatingPointOutput: floatingMix,
                                         preserveHeadroom: preserveHeadroom || changeVolume), levels: [:])
        if let active {
            result.duration = try await MasterAudioUnit.render(source: mixOutput, to: url, effect: active,
                                                               floatingPointOutput: floatingMix)
        }
        if changeVolume {
            try AudioIO.applyMainGain(masterVolume, to: url, floatingPointOutput: floatingPointOutput,
                                     protectPeaks: !floatingPointOutput || !preserveHeadroom)
        }
        return result
    }

    private nonisolated static func readMasteringInput(_ inputs: [MixClip], effect: MasterEffect?,
                                                        trackEffects: [UUID: TrackEffect], masterVolume: Double)
        async throws -> SongAudio {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBlocks-AnalyzeMastering-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await renderPreMaster(inputs, to: url, effect: effect, trackEffects: trackEffects,
                                      floatingPointOutput: true, preserveHeadroom: true, masterVolume: masterVolume)
        try Task.checkCancellation()
        return try AudioIO.load(url)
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
    func performExport(_ options: SessionExportOptions, folderSelection: SandboxFileAccess.Access? = nil) -> Bool {
        guard busy == nil, session.duration > 0, let requested = options.outputURL else { return false }
        let requestedFolder = requested.deletingLastPathComponent()
        let access: SandboxFileAccess.Access
        if let folderSelection, folderSelection.url.standardizedFileURL.path == requestedFolder.standardizedFileURL.path {
            access = folderSelection
        } else {
            let existing = SandboxFileAccess.access(to: requestedFolder, writable: true)
            #if BEATBLOCKS_MAC_APP_STORE
            if FileManager.default.isWritableFile(atPath: existing.url.path) {
                access = existing
            } else {
                let panel = NSOpenPanel()
                panel.title = AppText.label("選擇匯出資料夾")
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = requestedFolder
                guard panel.runModal() == .OK, let selected = panel.url else { return false }
                access = SandboxFileAccess.selected(selected, writable: true)
            }
            #else
            access = existing
            #endif
        }
        var isDirectory: ObjCBool = false
        let url = access.url.appendingPathComponent(requested.lastPathComponent)
        guard canWrite(url) else { return false }
        guard FileManager.default.fileExists(atPath: access.url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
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
            let mastering = session.mastering
            let masterVolume = session.masterVolume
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
                defer {
                    withExtendedLifetime(access) {}
                    busy = nil
                }
                do {
                    let duration = try await Task.detached(priority: .userInitiated) {
                        let wave = FileManager.default.temporaryDirectory.appendingPathComponent("BeatBlocks-Export-\(UUID()).wav")
                        defer { try? FileManager.default.removeItem(at: wave) }
                        let useFloat = options.format == .wav && options.bitDepth == .float32
                        _ = try await Self.renderMix(inputs, to: wave, effect: effect, trackEffects: trackEffects,
                                                     floatingPointOutput: useFloat, mastering: mastering,
                                                     masterVolume: masterVolume)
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
        if cacheMatchesSession, playerScope == .timeline, let player {
            let position = playhead < player.duration ? playhead : 0
            if player.currentTime != position { player.currentTime = position }
            applyAudioOutputSelection()
            if player.play() {
                playing = true
                primeMasteringMonitor()
                return
            }
        }
        playTimeline(at: playhead)
    }

    private func resumeTimeline(at time: Double?) {
        guard busy == nil, let time,
              time < playbackDuration || trackEffectsForRender.values.contains(where: { !$0.bypassed }) else { return }
        seek(time)
        playTimeline(at: time, restartAtEnd: false)
    }

    private func playTimeline(at time: Double, restartAtEnd: Bool = true, shouldPlay: Bool = true) {
        if cacheMatchesSession, let previewURL {
            if shouldPlay { startPlayer(previewURL, at: time, restartAtEnd: restartAtEnd) }
            primeMasteringMonitor()
            return
        }
        do {
            let inputs = try mixInputs()
            let effect = session.masterEffect
            let trackEffects = trackEffectsForRender
            let mastering = session.mastering
            let masterVolume = session.masterVolume
            let bypassMastering = masteringAuditionBypassed
            let captureMonitor = masteringMonitoringEnabled
            let preMasteringInput = !captureMonitor && !bypassMastering && mastering?.isActive == true
                ? tempAudioURL() : nil
            let target = tempAudioURL()
            busy = "正在準備時間軸試聽"
            stop()
            let revision = transportRevision
            Task {
                defer {
                    busy = nil
                    primeMasteringMonitor()
                }
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try await Self.renderMix(inputs, to: target, effect: effect, trackEffects: trackEffects, meter: true,
                                                 mastering: mastering, masterVolume: masterVolume,
                                                 bypassMastering: bypassMastering,
                                                 captureMasteringMonitor: captureMonitor,
                                                 retainMasteringInputAt: preMasteringInput)
                    }.value
                    guard transportRevision == revision else {
                        try? FileManager.default.removeItem(at: target)
                        if let preMasteringInput { try? FileManager.default.removeItem(at: preMasteringInput) }
                        return
                    }
                    replacePreview(with: target, masteringInput: preMasteringInput)
                    previewTrackLevels = result.levels
                    renderedTimelineDuration = result.duration
                    masteringMonitor = result.monitor
                    cacheMatchesSession = true
                    if shouldPlay { startPlayer(target, at: time, restartAtEnd: restartAtEnd) }
                } catch {
                    try? FileManager.default.removeItem(at: target)
                    if let preMasteringInput { try? FileManager.default.removeItem(at: preMasteringInput) }
                    if transportRevision == revision { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func primeMasteringMonitor() {
        guard masteringMonitoringEnabled, cacheMatchesSession, masteringMonitor == nil,
              masteringMonitorPreparation == nil, let previewURL else { return }
        // A bypassed preview can reuse its output. A wet preview has a snapshot of its exact input.
        let inputURL = previewMasteringInputURL
        let worker = Task.detached(priority: .utility) { () -> MasteringMonitor? in
            do {
                try Task.checkCancellation()
                let output = try AudioIO.load(previewURL)
                let input = try inputURL.map(AudioIO.load) ?? output
                try Task.checkCancellation()
                return MasteringAnalyzer.monitor(input: input, output: output)
            } catch { return nil }
        }
        masteringMonitorPreparation = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.masteringMonitorPreparation = nil
            guard self.cacheMatchesSession, self.previewURL == previewURL else { return }
            self.masteringMonitor = result
            if result != nil { self.discardPreviewMasteringInput() }
        }
    }

    func toggleLoopPlayback() {
        loopPlaybackEnabled.toggle()
        if let playerScope, playerScope != .audition {
            player?.numberOfLoops = loopPlaybackEnabled ? -1 : 0
        }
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
        let clip = TimelineClip(source: source.id, title: segment.title, start: segment.start, end: segment.end,
                                fadeIn: 0.012, fadeOut: 0.020)
        previewClip(clip, song: song)
    }

    func previewClip(_ id: UUID) {
        guard busy == nil, let clip = timelineClip(id), let song = audio[clip.source] else { return }
        previewClip(clip, song: song)
    }

    private func previewClip(_ stored: TimelineClip, song: SongAudio) {
        let inheritedFrom = stored.stemSelection == nil ? stored.source : nil
        let clip = stored.inheritingStems(from: media(stored.source))
        if !clip.muted && (!BuildEdition.isPro || clip.stemSelection == nil) && !clip.hasAudibleOutEffect
            && !clip.hasAudibleContinuousEffect && clip.gainDB == 0
            && (clip.gainPoints ?? []).isEmpty && clip.pan == 0 && (clip.panPoints ?? []).isEmpty {
            let render = RenderClip(start: clip.start, end: clip.end, fadeIn: clip.fadeIn, fadeOut: clip.fadeOut,
                                    crossfade: 0, rate: clip.rate, preservePitch: clip.preservePitch,
                                    fadeInBend: clip.fadeInBend ?? 0, fadeOutBend: clip.fadeOutBend ?? 0)
            prepareAudition(inheritingStemsFrom: inheritedFrom) { url in
                _ = try AudioIO.render(song, clips: [render], to: url)
            }
            return
        }

        do {
            let isolated = clip.muted ? [] : try clipAudioParts(clip, original: song)
            let inputs = clipAuditionInputs(clip, parts: isolated)
            prepareAudition(inheritingStemsFrom: inheritedFrom) { url in _ = try AudioIO.mix(inputs, to: url) }
        } catch { self.error = error.localizedDescription }
    }

    private func clipAuditionInputs(_ clip: TimelineClip, parts: [ClipAudioPart]) -> [MixClip] {
        let groups = groupClipAudio(parts, combining: clip.hasAudibleContinuousEffect,
                                    out: { clipOutEffect(clip, for: $0, cutoff: clip.duration) },
                                    continuous: { clipContinuousEffect(clip, for: $0) })
        var inputs = groups.map { group -> MixClip in
            let render = RenderClip(start: clip.start, end: min(clip.end, group.audio.duration),
                                    fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, crossfade: 0,
                                    rate: clip.rate, preservePitch: clip.preservePitch,
                                    fadeInBend: clip.fadeInBend ?? 0, fadeOutBend: clip.fadeOutBend ?? 0)
            return MixClip(audio: group.audio, clip: render, position: 0, gain: Float(clip.gainLinear),
                           outEffect: group.outEffect,
                           gainPoints: clip.gainPoints ?? [], pan: clip.pan, panPoints: clip.panPoints ?? [],
                           continuousEffect: group.continuousEffect, additionalAudio: group.additionalAudio)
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

    private func prepareAudition(label: String = "正在準備段落試聽", arrangement: ArrangementAudition? = nil,
                                 inheritingStemsFrom: UUID? = nil,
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
                guard startPlayer(target, at: 0, scope: .audition) else {
                    try? FileManager.default.removeItem(at: target)
                    return
                }
                inheritedStemPreviewSourceID = inheritingStemsFrom
                replacePreview(with: target)
                invalidateTimelineCache()
                arrangementPreview = arrangement
                arrangementAuditionActive = arrangement != nil
            } catch {
                try? FileManager.default.removeItem(at: target)
                if revision == transportRevision { self.error = error.localizedDescription }
            }
        }
    }

    func seek(_ time: Double) {
        guard time.isFinite else { return }
        let position = boundedPosition(time)
        if !previewingSource, let player {
            player.currentTime = min(position, player.duration)
        }
        playhead = position
    }

    @discardableResult
    func playOriginalSource(_ sourceID: UUID, at seconds: Double) -> Bool {
        startSourceAudition(sourceID, at: seconds, settings: SourceAuditionSettings(), captureMasteringMonitor: false)
    }

    func toggleSeratoPreview(_ file: URL) {
        guard busy == nil, file.isFileURL else { return }
        if seratoPreviewURL == file, previewingSource {
            togglePlayback()
        } else if startPlayer(file, at: 0, scope: .audition) {
            seratoPreviewURL = file
        }
    }

    func stopSeratoPreview() {
        if seratoPreviewURL != nil { stop() }
    }

    func playAdjustedSource(_ sourceID: UUID, at seconds: Double, settings: SourceAuditionSettings,
                            captureMasteringMonitor: Bool = false) {
        _ = startSourceAudition(sourceID, at: seconds, settings: settings,
                                captureMasteringMonitor: captureMasteringMonitor)
    }

    private func startSourceAudition(_ sourceID: UUID, at seconds: Double, settings: SourceAuditionSettings,
                                     captureMasteringMonitor: Bool) -> Bool {
        guard busy == nil, seconds.isFinite, (0.5...2).contains(settings.rate),
              (0...1.5).contains(settings.volume), let source = media(sourceID), let song = audio[sourceID] else { return false }
        let capture = captureMasteringMonitor && self.sourceID == sourceID
        let selection = BuildEdition.isPro ? source.wholeSongStemParts : nil
        if selection == nil, sourceAuditionUsesOriginal(settings) {
            let position = min(max(0, seconds), max(0, source.duration - 0.001))
            if startPlayer(URL(fileURLWithPath: source.path), at: position, scope: .singleSong) {
                inheritedStemPreviewSourceID = sourceID
                if capture { prepareDrySourceMasteringMonitor { song } }
                return true
            }
            return false
        }
        let required = requiredSourceAuditionStems(for: source, settings: settings)
        if let required, !availableStems(required, for: sourceID) {
            if selection != nil {
                error = AppText.format("「%@」的整首歌曲 Stem 尚未就緒。請重新套用 Stem，或還原原音。", source.label)
            } else {
                stop()
                let revision = transportRevision
                prepareStemAssets(forSource: sourceID, recordPreparation: false) { [weak self] in
                    guard let self, self.transportRevision == revision else { return }
                    _ = self.startSourceAudition(sourceID, at: seconds, settings: settings,
                                                captureMasteringMonitor: captureMasteringMonitor)
                }
            }
            return false
        }
        let parts = required.map { self.cachedStemParts($0, source: source) }
            ?? [ClipAudioPart(stem: nil, audio: song)]
        return renderSourceAudition(source, song: song, parts: parts, at: seconds, settings: settings, stem: nil,
                                    captureMasteringMonitor: capture)
    }

    private func sourceAuditionUsesOriginal(_ settings: SourceAuditionSettings) -> Bool {
        settings.rate == 1 && settings.volume == 1 && settings.mixer == TrackDJMixer() && !settings.hasEffects
    }

    private func requiredSourceAuditionStems(for source: SourceMedia, settings: SourceAuditionSettings) -> Set<StemPart>? {
        guard BuildEdition.isPro else { return nil }
        let continuous = settings.activeContinuousFX
        let routesStems = continuous.audible && continuous.route != nil
        return source.wholeSongStemParts ?? (routesStems ? Set(StemPart.allCases) : nil)
    }

    func toggleSourceStemPreview(_ part: StemPart, sourceID: UUID, range: ClosedRange<Double>,
                                 settings: SourceAuditionSettings) {
        guard BuildEdition.isPro, busy == nil, let source = media(sourceID),
              range.lowerBound.isFinite, range.upperBound.isFinite else { return }
        let start = min(source.duration, max(0, range.lowerBound))
        let end = min(source.duration, range.upperBound)
        guard end - start >= 0.020 else { return }
        let stem = SourceStemAudition(sourceID: sourceID, part: part, range: start...end)
        if sourceStemPreview == stem, sourceAuditionCache?.settings == settings {
            togglePlayback()
        } else {
            playSourceStem(stem, at: start, settings: settings)
        }
    }

    func playSourceStem(_ stem: SourceStemAudition, at seconds: Double, settings: SourceAuditionSettings) {
        guard BuildEdition.isPro, busy == nil, let source = media(stem.sourceID), seconds.isFinite,
              (0.5...2).contains(settings.rate), (0...1.5).contains(settings.volume) else { return }
        if let path = source.stemPaths?[stem.part.rawValue], let song = stemAudio[path] {
            renderSourceAudition(source, song: song, parts: [ClipAudioPart(stem: stem.part, audio: song)],
                                 at: seconds, settings: settings, stem: stem)
            return
        }
        stop()
        let revision = transportRevision
        prepareStemAssets(forSource: source.id) { [weak self] in
            guard let self, self.transportRevision == revision,
                  let path = self.media(stem.sourceID)?.stemPaths?[stem.part.rawValue],
                  let song = self.stemAudio[path] else { return }
            self.renderSourceAudition(source, song: song, parts: [ClipAudioPart(stem: stem.part, audio: song)],
                                      at: seconds, settings: settings, stem: stem)
        }
    }

    private func cachedStemParts(_ parts: Set<StemPart>, source: SourceMedia) -> [ClipAudioPart] {
        StemPart.allCases.filter(parts.contains).compactMap { part in
            guard let path = source.stemPaths?[part.rawValue], let audio = stemAudio[path] else { return nil }
            return ClipAudioPart(stem: part, audio: audio)
        }
    }

    private func sourceAuditionMix(_ source: SourceMedia, parts: [ClipAudioPart], start: Double, end: Double,
                                  settings: SourceAuditionSettings, isExcerpt: Bool)
        -> (inputs: [MixClip], inserts: [UUID: TrackEffect]) {
        let edge = isExcerpt ? min(0.005, (end - start) / 4) : 0
        let bpm = source.bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 120
        let continuous = settings.activeContinuousFX
        let effect = continuous.audible
            ? ClipContinuousEffect(settings: continuous, beatLength: 60 / (bpm * settings.rate)) : nil
        let groups = groupClipAudio(parts, combining: true) { part in
            let wet = continuous.route.map { route in part.stem.map(route.contains) ?? false } ?? true
            return wet ? effect : nil
        }
        var inputs: [MixClip] = groups.map { group in
            let clip = RenderClip(start: start, end: min(end, group.audio.duration),
                                  fadeIn: edge, fadeOut: edge, crossfade: 0,
                                  rate: settings.rate, preservePitch: settings.preservePitch)
            return MixClip(audio: group.audio, clip: clip, position: 0, gain: Float(settings.volume),
                           trackID: source.id, djMixer: settings.mixer, continuousEffect: group.continuousEffect,
                           additionalAudio: group.additionalAudio)
        }
        let duration = (end - start) / settings.rate
        let audibleEnd = inputs.map { ($0.clip.end - $0.clip.start) / $0.clip.rate }.max() ?? 0
        if audibleEnd < duration - 0.000_001 {
            let frame = 1.0 / 48_000
            let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
            let tail = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
            inputs.append(MixClip(audio: silence, clip: tail, position: max(0, duration - frame), gain: 0))
        }
        let inserts = parts.isEmpty ? [:] : settings.activeInsertEffect.map { [source.id: $0] } ?? [:]
        return (inputs, inserts)
    }

    @discardableResult
    private func renderSourceAudition(_ source: SourceMedia, song: SongAudio, parts: [ClipAudioPart], at seconds: Double,
                                      settings: SourceAuditionSettings, stem: SourceStemAudition?,
                                      captureMasteringMonitor: Bool = false) -> Bool {
        let start = stem?.range.lowerBound ?? 0
        let end = min(song.duration, stem?.range.upperBound ?? song.duration)
        guard end > start else { return false }
        let scope: PlayerScope = stem == nil ? .singleSong : .audition
        let position = min(max(0, seconds - start), max(0, end - start - 0.001)) / settings.rate
        if let cached = sourceAuditionCache, cached.sourceID == source.id, cached.path == source.path,
           cached.bpm == source.bpm,
           cached.settings == settings, cached.stem == stem, cached.parts == source.wholeSongStemParts,
           FileManager.default.fileExists(atPath: cached.url.path),
           !captureMasteringMonitor || cached.monitor != nil || !settings.mastering.isActive {
            if startPlayer(cached.url, at: position, scope: scope, sourceRate: settings.rate) {
                sourceStemPreview = stem
                if stem == nil { inheritedStemPreviewSourceID = source.id }
                if captureMasteringMonitor {
                    if let monitor = cached.monitor {
                        sourceMasteringMonitor = monitor
                    } else {
                        prepareDrySourceMasteringMonitor(cachedURL: cached.url) { try AudioIO.load(cached.url) }
                    }
                }
                return true
            }
            return false
        }

        let mix = sourceAuditionMix(source, parts: parts, start: start, end: end,
                                    settings: settings, isExcerpt: stem != nil)
        stop()
        let revision = transportRevision
        let monitorRevision = sourceMasteringMonitorRevision
        let url = tempAudioURL()
        busy = stem == nil ? "正在準備單曲 DJ 試聽" : "正在準備 Stem 試聽"
        Task {
            defer { busy = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try await Self.renderMix(mix.inputs, to: url, effect: nil, trackEffects: mix.inserts,
                                             mastering: settings.mastering,
                                             captureMasteringMonitor: captureMasteringMonitor)
                }.value
                guard revision == transportRevision else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                if let previous = sourceAuditionCache?.url { try? FileManager.default.removeItem(at: previous) }
                sourceAuditionCache = (source.id, source.path, source.bpm, settings, stem,
                                       source.wholeSongStemParts, url, result.monitor)
                let publishMonitor = captureMasteringMonitor && monitorRevision == sourceMasteringMonitorRevision
                if startPlayer(url, at: position, scope: scope, sourceRate: settings.rate) {
                    sourceStemPreview = stem
                    if stem == nil { inheritedStemPreviewSourceID = source.id }
                    if publishMonitor { sourceMasteringMonitor = result.monitor }
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                if revision == transportRevision { self.error = error.localizedDescription }
            }
        }
        return false
    }

    private func prepareDrySourceMasteringMonitor(cachedURL: URL? = nil,
                                                   read: @escaping @Sendable () throws -> SongAudio) {
        let revision = sourceMasteringMonitorRevision
        let worker = Task.detached(priority: .utility) { () -> MasteringMonitor? in
            guard !Task.isCancelled, let audio = try? read(), !Task.isCancelled else { return nil }
            return MasteringAnalyzer.monitor(input: audio, output: audio)
        }
        sourceMasteringMonitorPreparation = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.sourceMasteringMonitorRevision == revision else { return }
            self.sourceMasteringMonitorPreparation = nil
            if let cachedURL, self.sourceAuditionCache?.url == cachedURL { self.sourceAuditionCache?.monitor = result }
            self.sourceMasteringMonitor = result
        }
    }

    private func clearSourceMasteringMonitor() {
        sourceMasteringMonitorRevision &+= 1
        sourceMasteringMonitorPreparation?.cancel()
        sourceMasteringMonitorPreparation = nil
        if sourceMasteringMonitor != nil { sourceMasteringMonitor = nil }
    }

    func seekSourcePreview(_ time: Double) {
        guard previewingSource, time.isFinite, let player else { return }
        let start = sourceStemPreview?.range.lowerBound ?? 0
        let upper = sourceStemPreview.map { ($0.range.upperBound - start) / sourceAuditionRate } ?? player.duration
        player.currentTime = min(max((time - start) / sourceAuditionRate, 0), max(0, min(upper, player.duration) - 0.001))
    }

    func tick() {
        guard playing, let player else { return }
        if !player.isPlaying {
            let finishedTimeline = !previewingSource
            stop()
            if finishedTimeline { playhead = 0 }
            return
        }
        if !previewingSource {
            let position = player.currentTime
            playbackMeters.updateTracks(previewTrackLevels.mapValues { $0.levels(at: position) })
        }
        player.updateMeters()
        let left = max(-60, min(0, player.peakPower(forChannel: 0)))
        let right = player.numberOfChannels > 1 ? max(-60, min(0, player.peakPower(forChannel: 1))) : left
        playbackMeters.updateOutput(left: left, right: right)
    }

    func stop() {
        transportRevision &+= 1
        arrangementAuditionActive = false
        stopPlayer()
    }

    private func stopPlayer() {
        if timelinePlaying, let player { playhead = player.currentTime }
        player?.stop()
        player = nil
        playerScope = nil
        playing = false
        previewingSource = false
        if seratoPreviewURL != nil { seratoPreviewURL = nil }
        if sourceStemPreview != nil { sourceStemPreview = nil }
        inheritedStemPreviewSourceID = nil
        clearSourceMasteringMonitor()
        playbackMeters.clear()
    }

    private func pause() {
        player?.pause()
        if timelinePlaying, let player { playhead = player.currentTime }
        playing = false
        playbackMeters.clear()
    }

    func applyAudioOutputSelection() {
        if let player {
            let selected = AudioOutputDevice.selectedUID
            if player.currentDevice != selected { player.currentDevice = selected }
        }
    }

    @discardableResult
    private func startPlayer(_ url: URL, at time: Double, scope: PlayerScope = .timeline, restartAtEnd: Bool = true,
                             sourceRate: Double = 1) -> Bool {
        do {
            let candidate = try AVAudioPlayer(contentsOf: url)
            if let device = AudioOutputDevice.selectedUID { candidate.currentDevice = device }
            if !restartAtEnd && time >= candidate.duration { return false }
            candidate.currentTime = time < candidate.duration ? time : 0
            candidate.isMeteringEnabled = true
            candidate.numberOfLoops = loopPlaybackEnabled && scope != .audition ? -1 : 0
            stop()
            guard candidate.play() else {
                error = "無法開始播放，請確認 Mac 的音訊輸出。"
                return false
            }
            player = candidate
            playerScope = scope
            sourceAuditionRate = sourceRate
            playing = true
            previewingSource = scope != .timeline
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func tempAudioURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("beatblocks-\(UUID()).wav")
    }

    private func replacePreview(with url: URL, masteringInput: URL? = nil) {
        if let previewURL { try? FileManager.default.removeItem(at: previewURL) }
        discardPreviewMasteringInput()
        previewURL = url
        previewMasteringInputURL = masteringInput
        arrangementPreview = nil
    }

    private func invalidateTimelineCache() {
        cacheMatchesSession = false
        arrangementPreview = nil
        masteringMonitor = nil
        cancelMasteringMonitorPreparation()
        discardPreviewMasteringInput()
    }

    private func cancelMasteringMonitorPreparation() {
        masteringMonitorPreparation?.cancel()
        masteringMonitorPreparation = nil
    }

    private func discardPreviewMasteringInput() {
        if let previewMasteringInputURL { try? FileManager.default.removeItem(at: previewMasteringInputURL) }
        previewMasteringInputURL = nil
    }
}

extension SessionModel {
    static let arrangementSliceBeatOptions = [1, 4, 8, 16, 32, 64]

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

    func setArrangementSync(_ enabled: Bool) {
        editArrangement("切換編曲 BPM 同步") { $0.syncTempo = enabled }
    }

    /// Analyzed or calibrated tempo of every source, used to stretch samples to the project BPM.
    var arrangementSourceBPMs: [UUID: Double] {
        session.sources.reduce(into: [:]) { result, source in
            if let bpm = source.bpm { result[source.id] = bpm }
        }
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
    func autoFillSelectedArrangementPads(beats: Int = 1) -> Int {
        guard let clip = selectedClip else {
            status = "請先在多軌選取片段，或指定原音範圍。"
            return 0
        }
        return autoFillArrangementPads(sourceID: clip.source, start: clip.start, end: clip.end, beats: beats)
    }

    @discardableResult
    func autoFillArrangementPads(sourceID: UUID, start: Double, end: Double, beats: Int = 1) -> Int {
        guard Self.arrangementSliceBeatOptions.contains(beats) else { return 0 }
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
        let pads = arrangement.pads
        let openPads = pads.indices.filter { pads[$0] == nil }.prefix(8)
        guard !openPads.isEmpty else {
            status = "取樣墊已滿，請先清除一個取樣墊。"
            return 0
        }
        let beat = 60 / bpm
        let firstIndex = max(0, ceil((start - source.firstBeat) / beat - 0.000_000_001))
        let sliceDuration = Double(beats) * beat
        let first = source.firstBeat + firstIndex * beat
        var chops: [(Int, ArrangementSample)] = []
        for (offset, pad) in openPads.enumerated() {
            let begin = first + Double(offset) * sliceDuration
            let finish = first + Double(offset + 1) * sliceDuration
            guard finish <= end + 0.000_000_001 else { break }
            let sample = ArrangementSample(sourceID: sourceID, start: max(start, begin), end: min(end, finish))
            chops.append((pad, sample))
        }
        guard !chops.isEmpty else {
            status = "選取範圍裡沒有完整的 \(beats) 拍。"
            return 0
        }
        editArrangement("按拍點切分取樣") { project in
            for (pad, sample) in chops { project.pads[pad] = sample }
        }
        status = "已填入 \(chops.count) 個取樣墊，每片 \(beats) 拍"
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
        let custom = name.flatMap(ArrangementProject.sceneName)
        var scene = ArrangementScene(name: custom ?? "場景 \(number)", bars: bars)
        scene.autoNamed = custom == nil
        editArrangement("加入編排場景") { $0.scenes.append(scene) }
        return scene.id
    }

    func updateArrangementScene(_ id: UUID, name: String? = nil, bars: Int? = nil) {
        editArrangement("調整編排場景") { project in
            guard let index = project.scenes.firstIndex(where: { $0.id == id }) else { return }
            var scene = project.scenes[index]
            if let name = name.flatMap(ArrangementProject.sceneName), name != scene.name {
                scene.name = name
                scene.autoNamed = false
            }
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

    /// How one pad is auditioned at the speed the arrangement plays it.
    /// Original-speed pads keep the single-source render; stretched pads use the stereo mixer.
    func arrangementPadPreview(_ index: Int) -> ArrangementPadPreview? {
        guard arrangement.pads.indices.contains(index),
              let sample = arrangement.pads[index], let song = audio[sample.sourceID],
              sample.fits(in: song.duration) else { return nil }
        let rate = arrangement.playbackRate(for: sample, sourceBPMs: arrangementSourceBPMs)
        guard rate != 1 else {
            return .render(song, RenderClip(start: sample.start, end: sample.end, fadeIn: 0, fadeOut: 0, crossfade: 0))
        }
        let clip = RenderClip(start: sample.start, end: sample.end, fadeIn: 0, fadeOut: 0, crossfade: 0,
                              rate: rate, preservePitch: true)
        return .mix([MixClip(audio: song, clip: clip, position: 0, gain: 1)])
    }

    /// Mix inputs for an arrangement audition; a silent final frame keeps trailing rests in the render.
    func arrangementPreviewInputs(_ playback: ArrangementPlayback) -> [MixClip]? {
        guard let plan = playableArrangement(playback) else { return nil }
        var inputs = plan.hits.compactMap { hit -> MixClip? in
            guard let song = audio[hit.sample.sourceID] else { return nil }
            let range = RenderClip(start: hit.sample.start, end: hit.sample.end,
                                   fadeIn: hit.edgeFade, fadeOut: hit.edgeFade, crossfade: 0,
                                   rate: hit.rate, preservePitch: true)
            return MixClip(audio: song, clip: range, position: hit.position, gain: 1)
        }
        let frame = 1.0 / 48_000
        let silence = SongAudio(sampleRate: 48_000, channels: [[0], [0]])
        let tail = RenderClip(start: 0, end: frame, fadeIn: 0, fadeOut: 0, crossfade: 0)
        inputs.append(MixClip(audio: silence, clip: tail, position: plan.duration - frame, gain: 0))
        return inputs
    }

    func previewArrangementPad(_ index: Int) {
        let audition = ArrangementAudition.pad(index)
        if busy == nil, replayArrangementPreview(audition) { return }
        guard busy == nil, let preview = arrangementPadPreview(index) else {
            status = "這個取樣墊還沒有可播放的音訊。"
            return
        }
        switch preview {
        case .render(let song, let clip):
            prepareAudition(label: "正在準備取樣試聽", arrangement: audition) { url in
                _ = try AudioIO.render(song, clips: [clip], to: url)
            }
        case .mix(let inputs):
            guard (try? AudioIO.validateMix(inputs)) != nil else {
                status = "這個取樣太長，無法用同步速度試聽。關閉 SYNC 可用原速試聽。"
                return
            }
            prepareAudition(label: "正在準備取樣試聽", arrangement: audition) { url in _ = try AudioIO.mix(inputs, to: url) }
        }
    }

    func previewArrangement(_ playback: ArrangementPlayback) {
        let audition = ArrangementAudition.playback(playback)
        if busy == nil, replayArrangementPreview(audition) { return }
        guard let inputs = arrangementPreviewInputs(playback) else { return }
        prepareAudition(label: "正在準備編排試聽", arrangement: audition) { url in _ = try AudioIO.mix(inputs, to: url) }
    }

    private func replayArrangementPreview(_ audition: ArrangementAudition) -> Bool {
        guard arrangementPreview == audition, let previewURL,
              FileManager.default.fileExists(atPath: previewURL.path) else { return false }
        stop()
        arrangementAuditionActive = startPlayer(previewURL, at: 0, scope: .audition)
        if !arrangementAuditionActive { arrangementPreview = nil }
        return true
    }

    @discardableResult
    func insertArrangement(_ playback: ArrangementPlayback, at position: Double? = nil) -> Bool {
        guard let plan = playableArrangement(playback) else { return false }
        let start = position ?? currentTimelineTime
        let end = start + plan.duration
        guard start.isFinite, start >= 0, end.isFinite else {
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
                var clip = TimelineClip(source: hit.sample.sourceID, title: source.label, start: hit.sample.start,
                                        end: hit.sample.end, position: start + hit.position,
                                        fadeIn: hit.edgeFade, fadeOut: hit.edgeFade, transition: 0)
                if hit.rate != 1 { clip.rate = hit.rate }
                return clip
            }
            return TrackLane(name: name, clips: clips, beatLocked: false)
        }
        guard let firstLane = lanes.first, let firstClip = firstLane.clips.first else { return false }
        let clipIDs = Set(lanes.flatMap(\.clips).map(\.id))
        let lastHit = plan.hits.lazy.map(\.finish).max() ?? 0
        var candidate = session
        candidate.tracks.append(contentsOf: lanes)
        if lastHit < plan.duration - 0.000_001,
           !candidate.markers.contains(where: { abs($0.time - end) < 0.001 }) {
            candidate.markers.append(SessionMarker(time: end, title: "編排結尾"))
            candidate.markers.sort { $0.time < $1.time }
        }
        if let issue = mixLimitIssue(candidate) {
            status = issue
            return false
        }
        change(label: "將編排加入多軌") { project in
            project = candidate
            sourceID = firstClip.source
            assignSelection(clipIDs, primary: firstClip.id, track: firstLane.id)
        }
        status = "已將 \(clipIDs.count) 個取樣片段加入多軌"
        return true
    }

    /// Why `candidate` could not be played or exported, checked with the same inputs, plug-in routing and
    /// mixer plan as a real render. `session` is never assigned, so nothing is published. Nil when it fits.
    func mixLimitIssue(_ candidate: MusicSession) -> String? {
        let inputs: [MixClip]
        do {
            inputs = try mixInputs(of: candidate)
        } catch let issue as SessionIssue {
            return issue.message
        } catch {
            return error.localizedDescription
        }
        do {
            try TrackEffectRender.validate(inputs, effects: Self.trackEffects(of: candidate.tracks))
            return nil
        } catch {
            return "加入後會超過混音上限（最多 20,000 個片段、約 11 分鐘），請縮短歌曲順序或先移除部分片段。"
        }
    }

    private func playableArrangement(_ playback: ArrangementPlayback) -> ArrangementPlan? {
        guard busy == nil else { return nil }
        guard let plan = arrangement.plan(for: playback, sourceBPMs: arrangementSourceBPMs) else {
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

/// How one arrangement pad is auditioned: original-speed pads keep the single-source render,
/// tempo-synced pads go through the stereo mixer.
enum ArrangementPadPreview {
    case render(SongAudio, RenderClip)
    case mix([MixClip])
}

func formatTime(_ seconds: Double, precise: Bool = false) -> String {
    let value = max(0, seconds)
    let minutes = Int(value) / 60
    let remainder = value - Double(minutes * 60)
    return precise
        ? String(format: "%d:%06.3f", minutes, remainder)
        : String(format: "%d:%04.1f", minutes, remainder)
}
