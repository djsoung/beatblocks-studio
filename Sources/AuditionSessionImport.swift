import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum AuditionSessionImport {
    struct Media: Sendable {
        let id: String
        let sourceID: UUID
        let name: String
        let resolvedURL: URL?
    }

    struct Plan: Sendable {
        let tracks: [TrackLane]
        let media: [Media]
        let markers: [SessionMarker]
        let volume: Double
        let warnings: [String]
    }

    struct Result: Sendable {
        let project: MusicSession
        let audio: [UUID: SongAudio]
    }

    private enum Warning: String, CaseIterable {
        case effects = "Audition 或第三方效果器"
        case automation = "音量或其他參數的自動化"
        case routing = "Bus、Send 或特殊聲道配置"
        case pan = "音軌或總輸出的聲像"
        case fades = "Audition 淡化曲線，保留時長並套用 BeatBlocks 曲線"
        case overlap = "交叉淡化的連結與混合方式"
        case stretch = "Audition 專屬伸縮與音高處理，保留時間軸位置"
        case video = "視訊軌與 Audition 專屬素材"
        case markers = "標記範圍或無法辨識的標記格式"
        case groups = "Audition 的群組設定"
        case level = "超過 BeatBlocks 可用範圍的音量"
    }

    static func isDocument(_ url: URL) -> Bool { url.isFileURL && url.pathExtension.lowercased() == "sesx" }

    static func inspect(_ document: URL) throws -> Plan {
        let root = try XMLTree.read(Data(contentsOf: document))
        guard root.name == "sesx", let session = root.child("session"),
              let sampleRate = session.number("sampleRate"), sampleRate > 0,
              let trackList = session.child("tracks") else { throw invalidSession() }

        var warnings: Set<Warning> = []
        var relinks: [String] = []
        let master = trackList.child("masterTrack")
        let masterID = master?.attributes["id"]
        let supportedTracks = trackList.children.filter { $0.name == "audioTrack" }
        guard !supportedTracks.isEmpty else { throw invalidSession() }
        for track in trackList.children where track.name != "audioTrack" && track.name != "masterTrack" {
            if !track.descendants("audioClip").isEmpty {
                throw issue("Audition 專案含有無法轉換的音訊軌類型「%@」。", track.name)
            }
            if track.name != "videoTrack" {
                warnings.insert(.routing)
            } else if !track.children.filter({ $0.name.lowercased().contains("clip") }).isEmpty {
                warnings.insert(.video)
            }
        }
        if let type = session.attributes["audioChannelType"], type != "stereo" { warnings.insert(.routing) }
        if let groups = session.child("clipGroups"), !groups.children.isEmpty { warnings.insert(.groups) }
        var fileElements: [String: XMLTree.Node] = [:]
        for file in root.child("files")?.children ?? [] where file.name == "file" {
            guard let id = file.attributes["id"], fileElements.updateValue(file, forKey: id) == nil else {
                throw invalidSession()
            }
        }

        let folder = document.deletingLastPathComponent()
        var mediaByID: [String: Media] = [:]
        var media: [Media] = []
        var tracks: [TrackLane] = []
        for node in supportedTracks {
            let name = node.child("trackParameters")?.value("name")
                ?? AppText.format("Audition 音軌 %lld", tracks.count + 1)
            let mixer = node.child("trackAudioParameters")
            var track = TrackLane(name: name)
            track.volume = gain(in: mixer, maximum: 1.5, warnings: &warnings)
            track.muted = mute(in: mixer)
            track.solo = mixer?.flag("solo") == true
            inspectMixer(mixer, warnings: &warnings)
            if let output = mixer?.child("trackOutput"),
               output.attributes["type"] != "trackID" || output.attributes["outputID"] != masterID {
                warnings.insert(.routing)
            }
            if hasAudiblePan(in: mixer) { warnings.insert(.pan) }
            for clipElement in node.children where clipElement.name == "audioClip" {
                guard let id = clipElement.attributes["fileID"], let original = fileElements[id] else {
                    throw issue("Audition 片段「%@」找不到原始音檔的索引。", clipElement.attributes["name"] ?? name)
                }
                let reference: Media
                if let existing = mediaByID[id] {
                    reference = existing
                } else {
                    let located = locate(original, relativeTo: folder)
                    if let replacement = located.suggestedRelink, let url = located.url {
                        relinks.append(AppText.format("重新對應「%@」→「%@」", replacement, url.lastPathComponent))
                    }
                    reference = Media(id: id, sourceID: UUID(), name: located.name, resolvedURL: located.url)
                    mediaByID[id] = reference
                    media.append(reference)
                }
                track.clips.append(try convert(clipElement, reference: reference, rate: sampleRate, warnings: &warnings))
            }
            track.clips.sort { $0.position < $1.position }
            if zip(track.clips, track.clips.dropFirst()).contains(where: { $0.finish > $1.position + 0.000_001 }) {
                warnings.insert(.overlap)
            }
            tracks.append(track)
        }

        let masterMixer = master?.child("trackAudioParameters")
        inspectMixer(masterMixer, warnings: &warnings)
        if hasAudiblePan(in: masterMixer) { warnings.insert(.pan) }
        let volume = mute(in: masterMixer) ? 0 : gain(in: masterMixer, maximum: 1.5, warnings: &warnings)
        let markers = markers(in: session, sampleRate: sampleRate, warnings: &warnings)
        return Plan(tracks: tracks, media: media, markers: markers, volume: volume,
                    warnings: relinks + Warning.allCases.filter(warnings.contains).map { AppText.label($0.rawValue) })
    }

    static func load(_ plan: Plan, relinked: [String: URL] = [:]) throws -> Result {
        var sources: [SourceMedia] = []
        var audio: [UUID: SongAudio] = [:]
        var analyzedFiles: [URL: (audio: SongAudio, analysis: SongAnalysis)] = [:]
        var tracks = plan.tracks
        let clipLocations = tracks.indices.flatMap { track in
            tracks[track].clips.indices.map { (track: track, clip: $0) }
        }
        let clipsBySource = Dictionary(grouping: clipLocations) {
            tracks[$0.track].clips[$0.clip].source
        }
        for media in plan.media {
            guard let path = relinked[media.id] ?? media.resolvedURL else {
                throw issue("找不到 Audition 專案使用的音檔「%@」。", media.name)
            }
            let access = SandboxFileAccess.access(to: path)
            defer { withExtendedLifetime(access) {} }
            guard let url = readableFile(access.url) else {
                throw issue("找不到 Audition 專案使用的音檔「%@」。", media.name)
            }
            let cached = analyzedFiles[url]
            let decoded: SongAudio
            if let cached {
                decoded = cached.audio
            } else {
                do { decoded = try AudioIO.load(url) }
                catch { throw issue("無法讀取 Audition 專案的音檔「%@」。", url.lastPathComponent) }
            }
            guard decoded.duration > 0 else { throw issue("無法讀取 Audition 專案的音檔「%@」。", url.lastPathComponent) }
            let halfFrame = 0.5 / decoded.sampleRate
            for location in clipsBySource[media.sourceID] ?? [] {
                var clip = tracks[location.track].clips[location.clip]
                guard clip.end > decoded.duration else { continue }
                // Audition's stretch ratio and rounded clip coordinates can disagree by a few
                // samples at EOF. Keep the same tight half-frame check for unstretched clips.
                let tailTolerance = clip.rate == 1 ? halfFrame : max(halfFrame, 0.000_1)
                guard clip.end <= decoded.duration + tailTolerance,
                      clip.start < decoded.duration - halfFrame else {
                    throw issue("音檔「%@」的長度不足以涵蓋片段「%@」。", url.lastPathComponent, clip.title)
                }
                let timelineDuration = clip.duration
                clip.end = decoded.duration
                clip.rate = (clip.end - clip.start) / timelineDuration
                tracks[location.track].clips[location.clip] = clip
            }
            let analysis: SongAnalysis
            if let cached {
                analysis = cached.analysis
            } else {
                analysis = SongAnalyzer.analyze(decoded, cueTimes: AudioIO.cueTimes(url))
                analyzedFiles[url] = (decoded, analysis)
            }
            let segments = analysis.sections.map {
                SourceSegment(title: $0.title, start: $0.start, end: $0.end)
            }
            sources.append(SourceMedia(id: media.sourceID, path: url.path, duration: decoded.duration,
                        bpm: analysis.bpm, firstBeat: analysis.firstBeat, beatGridDiagnostics: analysis.beatGridDiagnostics,
                        segments: segments.isEmpty
                            ? [SourceSegment(title: "全曲", start: 0, end: decoded.duration)] : segments,
                        waveform: analysis.waveform))
            audio[media.sourceID] = decoded
        }
        return Result(project: MusicSession(sources: sources, tracks: tracks, markers: plan.markers,
                                             masterVolume: plan.volume), audio: audio)
    }

    private static func convert(_ element: XMLTree.Node, reference: Media, rate: Double, warnings: inout Set<Warning>)
        throws -> TimelineClip {
        let title = element.attributes["name"] ?? reference.name
        guard !element.flag("looped"), let begin = element.sample("startPoint"), let end = element.sample("endPoint"),
              let sourceIn = element.sample("sourceInPoint"), let sourceOut = element.sample("sourceOutPoint"),
              end > begin, sourceOut > sourceIn else {
            throw issue("無法保留 Audition 片段「%@」的時間或循環設定。請先在 Audition 轉成普通音檔片段。", title)
        }
        let duration = end - begin
        let sourceCount = sourceOut - sourceIn
        var divisor = 1.0
        if let stretch = element.child("clipStretch"), stretch.attributes["stretchMode"] != "off" {
            warnings.insert(.stretch)
            if duration == sourceCount, let ratio = stretch.number("stretchRatio"), ratio > 0 { divisor = ratio }
        } else if duration != sourceCount {
            throw issue("無法保留 Audition 片段「%@」的時間或循環設定。請先在 Audition 轉成普通音檔片段。", title)
        }
        let playbackRate = sourceCount / divisor / duration
        guard (0.5...2).contains(playbackRate) else {
            throw issue("Audition 片段「%@」的變速超出 BeatBlocks 支援範圍。", title)
        }
        var clip = TimelineClip(source: reference.sourceID, title: title, start: sourceIn / divisor / rate,
                                end: sourceOut / divisor / rate, position: begin / rate, transition: 0)
        if abs(playbackRate - 1) > 1e-12 {
            clip.rate = playbackRate
            clip.preservePitch = true
        }
        let clipGain = gain(in: element, maximum: pow(10, 18.0 / 20), warnings: &warnings)
        clip.muted = mute(in: element) || clipGain == 0
        if clipGain > 0 {
            let decibels = 20 * log10(clipGain)
            if decibels < -60 { warnings.insert(.level) }
            if decibels != 0 { clip.gainDB = decibels }
        }
        if let pan = componentParameter(in: element, id: "Audition.StereoPanner", name: "Pan") {
            clip.pan = pan / 100
        }
        let fadeIn = fadeLength(element.child("fadeIn"), atStart: true, length: duration, warnings: &warnings)
        let fadeOut = fadeLength(element.child("fadeOut"), atStart: false, length: duration, warnings: &warnings)
        clip.fadeIn = fadeIn / rate
        clip.fadeOut = fadeOut / rate
        inspectMixer(element, warnings: &warnings)
        if let channels = element.child("channelMap"), channels.children.contains(where: {
            $0.attributes["index"] != $0.attributes["sourceIndex"]
        }) { warnings.insert(.routing) }
        return clip
    }

    private static func fadeLength(_ node: XMLTree.Node?, atStart: Bool, length: Double,
                                   warnings: inout Set<Warning>) -> Double {
        guard let node, let from = node.sample("startPoint"), let to = node.sample("endPoint"), to > from else { return 0 }
        warnings.insert(.fades)
        return min(length, atStart ? to : max(0, length - from))
    }

    private static func gain(in node: XMLTree.Node?, maximum: Double, warnings: inout Set<Warning>) -> Double {
        let level = componentParameter(in: node, id: "Audition.Fader", name: "volume") ?? 1
        let staticGain = componentParameter(in: node, id: "Audition.Fader", name: "static gain") ?? 1
        let value = level * staticGain
        if value < 0 || value > maximum { warnings.insert(.level) }
        return max(0, min(maximum, value))
    }

    private static func mute(in node: XMLTree.Node?) -> Bool {
        componentParameter(in: node, id: "Audition.Mute", name: "mute").map { $0 > 0 } ?? false
    }

    private static func hasAudiblePan(in node: XMLTree.Node?) -> Bool {
        componentParameter(in: node, id: "Audition.StereoPanner", name: "Pan").map { $0 != 0 } ?? false
    }

    private static func componentParameter(in node: XMLTree.Node?, id: String, name: String) -> Double? {
        node?.children.first(where: { $0.name == "component" && $0.attributes["componentID"] == id
            && $0.attributes["powered"] != "false" })?.children.first(where: {
            $0.name == "parameter" && $0.attributes["name"]?.caseInsensitiveCompare(name) == .orderedSame
        })?.number("parameterValue")
    }

    private static func inspectMixer(_ node: XMLTree.Node?, warnings: inout Set<Warning>) {
        guard let node else { return }
        if !node.descendants("parameterKeyframe").isEmpty { warnings.insert(.automation) }
        for component in node.descendants("component") where component.attributes["powered"] != "false" {
            guard let id = component.attributes["componentID"], !id.isEmpty,
                  !["Audition.Fader", "Audition.Mute", "Audition.StereoPanner"].contains(id)
            else { continue }
            if id.lowercased().contains("send") { warnings.insert(.routing) }
            else { warnings.insert(.effects) }
        }
    }

    private static func markers(in session: XMLTree.Node, sampleRate: Double, warnings: inout Set<Warning>) -> [SessionMarker] {
        guard let metadata = session.child("xmpMetadata"), !metadata.text.isEmpty else { return [] }
        let root: XMLTree.Node
        do { root = try XMLTree.read(Data(metadata.text.utf8)) }
        catch { warnings.insert(.markers); return [] }
        var markers: [SessionMarker] = []
        for group in root.descendants("Tracks").flatMap({ $0.child("Bag")?.children ?? [] }) {
            guard let entries = group.child("markers")?.child("Seq") else { continue }
            let frameRate = group.value("frameRate")
            let rate = frameRate.flatMap { $0.hasPrefix("f") ? Double($0.dropFirst()) : nil } ?? sampleRate
            guard rate > 0, rate.isFinite else { warnings.insert(.markers); continue }
            if let frameRate, !frameRate.hasPrefix("f") || Double(frameRate.dropFirst()) == nil {
                warnings.insert(.markers)
                continue
            }
            for node in entries.children {
                guard let raw = node.value("startTime"), let time = Double(raw), time.isFinite, time >= 0
                else { warnings.insert(.markers); continue }
                if let duration = node.value("duration"), duration != "0" { warnings.insert(.markers) }
                markers.append(SessionMarker(time: time / rate, title: node.value("name") ?? AppText.label("標記")))
            }
        }
        return markers.sorted { $0.time < $1.time }
    }

    private static func locate(_ entry: XMLTree.Node, relativeTo folder: URL)
        -> (name: String, url: URL?, suggestedRelink: String?) {
        let relative = entry.attributes["relativePath"]?.replacingOccurrences(of: "\\", with: "/")
        let absolute = entry.attributes["absolutePath"]
        let relativeName = relative?.split(separator: "/").last.map(String.init)
        let normalizedAbsolute = absolute?.replacingOccurrences(of: "\\", with: "/")
        let absoluteName = normalizedAbsolute?.split(separator: "/").last.map(String.init)
        let name = relativeName ?? absoluteName ?? entry.attributes["id"] ?? "?"
        if let relative, !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains(":"),
           let url = readableFile(folder.appendingPathComponent(relative)) {
            return (name, url, nil)
        }
        if let absolute, absolute.hasPrefix("/"), let url = readableFile(URL(fileURLWithPath: absolute)) {
            return (name, url, nil)
        }
        let names = Set([name, name.replacingOccurrences(of: "'", with: "_")]).subtracting([".", ".."])
        let directories = ["", "Conformed Files", "Imported Files", "已匯入檔案", "已导入文件"]
        let candidates = Set(directories.flatMap { directory -> [URL] in
            let base = directory.isEmpty ? folder : folder.appendingPathComponent(directory, isDirectory: true)
            return names.compactMap { readableFile(base.appendingPathComponent($0)) }
        })
        if candidates.count == 1, let url = candidates.first { return (name, url, name) }
        return (name, nil, nil)
    }

    private static func readableFile(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let access = SandboxFileAccess.access(to: url)
        defer { withExtendedLifetime(access) {} }
        let canonical = access.url.resolvingSymlinksInPath().standardizedFileURL
        guard (try? canonical.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: canonical.path) else { return nil }
        return canonical
    }

    private static func invalidSession() -> SessionIssue {
        SessionIssue(message: AppText.label("無法讀取這個 Audition 專案的 XML 或時間軸資料。"))
    }

    private static func issue(_ key: String, _ arguments: CVarArg...) -> SessionIssue {
        SessionIssue(message: String(format: AppText.label(key), locale: AppLanguage.current.locale, arguments: arguments))
    }

    private final class XMLTree: NSObject, XMLParserDelegate {
        final class Node {
            let name: String
            let attributes: [String: String]
            var children: [Node] = []
            var text = ""

            init(_ name: String, attributes: [String: String]) {
                self.name = name
                self.attributes = attributes
            }

            func child(_ name: String) -> Node? { children.first { $0.name == name } }
            func descendants(_ name: String) -> [Node] {
                children.flatMap { $0.name == name ? [$0] + $0.descendants(name) : $0.descendants(name) }
            }
            func value(_ name: String) -> String? {
                child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? attributes.first(where: { $0.key.split(separator: ":").last == Substring(name) })?.value
            }
            func flag(_ name: String) -> Bool { attributes[name] == "true" || attributes[name] == "1" }
            func number(_ name: String) -> Double? {
                attributes[name].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
            }
            func sample(_ name: String) -> Double? {
                attributes[name].flatMap(Int64.init).flatMap { (0...9_007_199_254_740_991).contains($0) ? Double($0) : nil }
            }
        }

        private var root: Node?
        private var stack: [Node] = []

        static func read(_ data: Data) throws -> Node {
            let parser = XMLParser(data: data)
            let tree = XMLTree()
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = tree
            guard parser.parse(), let root = tree.root, tree.stack.isEmpty else { throw invalidSession() }
            return root
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attributeDict: [String: String]) {
            guard stack.count < 64 else { parser.abortParsing(); return }
            let node = Node(elementName, attributes: attributeDict)
            if let parent = stack.last { parent.children.append(node) }
            else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text.append(string) }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let text = String(data: CDATABlock, encoding: .utf8) { stack.last?.text.append(text) }
        }
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            parser.abortParsing()
        }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?,
                    systemID: String?) {
            parser.abortParsing()
        }
    }
}
