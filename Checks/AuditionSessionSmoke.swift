import Foundation

func checkAuditionStretchedClipEOF(in directory: URL) throws {
    let document = directory.appendingPathComponent("audition-eof.sesx")
    let clipName = "Tail at source EOF"
    let timelineIn = 18_123
    let sourceIn = 6_300

    func fixture(sampleRate: Int) throws -> URL {
        let samples = [Float](repeating: 0.1, count: sampleRate)
        let audio = SongAudio(sampleRate: Double(sampleRate), channels: [samples, samples])
        let source = directory.appendingPathComponent("audition-eof-\(sampleRate).wav")
        try AudioIO.writeFloatingMix(audio, to: source)
        return source
    }

    func inspect(source: URL, sessionRate: Int, sourceOut: Int, ratio: Double? = nil) throws -> AuditionSessionImport.Plan {
        let stretch = ratio.map { "<clipStretch stretchMode=\"realTime\" stretchRatio=\"\($0)\" />" } ?? ""
        let timelineOut = timelineIn + sourceOut - sourceIn
        let xml = """
        <sesx>
          <session sampleRate="\(sessionRate)" audioChannelType="stereo">
            <tracks>
              <audioTrack>
                <audioClip fileID="1" name="Unchanged" startPoint="0" endPoint="11025"
                  sourceInPoint="0" sourceOutPoint="11025" />
                <audioClip fileID="1" name="\(clipName)" startPoint="\(timelineIn)" endPoint="\(timelineOut)"
                  sourceInPoint="\(sourceIn)" sourceOutPoint="\(sourceOut)">
                  \(stretch)
                </audioClip>
              </audioTrack>
            </tracks>
          </session>
          <files><file id="1" relativePath="\(source.lastPathComponent)" /></files>
        </sesx>
        """
        try Data(xml.utf8).write(to: document)
        return try AuditionSessionImport.inspect(document)
    }

    let wav44k = try fixture(sampleRate: 44_100)
    let wav48k = try fixture(sampleRate: 48_000)
    let sourceOut = 42_000
    let accepted = [(wav44k, 44_100, 0.466), (wav48k, 48_000, 3.3672916), (wav48k, 48_000, 4.8)]
    for (source, sampleRate, excessFrames) in accepted {
        // Audition stores integer clip coordinates and a fractional stretch ratio.
        let rate = Double(sampleRate)
        let ratio = Double(sourceOut) / (rate + excessFrames)
        let plan = try inspect(source: source, sessionRate: sampleRate, sourceOut: sourceOut, ratio: ratio)
        let planned = plan.tracks.flatMap(\.clips)
        try require(planned.count == 2 && abs((planned[1].end - 1) * rate - excessFrames) < 0.000_001,
                    "Audition fixture did not place its stretched source endpoint just past EOF")
        let loaded = try AuditionSessionImport.load(plan)
        let clips = loaded.project.tracks.flatMap(\.clips)
        try require(clips.count == 2 && clips[0] == planned[0], "Audition EOF correction changed a valid clip")
        let stretched = clips[1]
        let duration = Double(sourceOut - sourceIn) / rate
        let expectedRate = (1 - planned[1].start) / duration
        try require(stretched.end == 1 && stretched.start == planned[1].start
                    && stretched.position == Double(timelineIn) / rate && abs(stretched.duration - duration) < 1e-12
                    && abs(stretched.rate - expectedRate) < 1e-12 && stretched.preservePitch == planned[1].preservePitch,
                    "Audition EOF correction failed to preserve placement, timeline length or pitch lock")
    }

    let stretchedTooShort = try inspect(source: wav48k, sessionRate: 48_000, sourceOut: sourceOut,
                                        ratio: Double(sourceOut) / 48_004.81)
    // A 44.1 kHz session tick is just over one 48 kHz file frame. No stretch applies.
    let originalTooShort = try inspect(source: wav48k, sessionRate: 44_100, sourceOut: 44_101)
    guard let original = originalTooShort.tracks.first?.clips.last else {
        throw CheckFailure(message: "Audition unstretched fixture had no tail clip")
    }
    try require(original.rate == 1 && original.end > 1 + 0.5 / 48_000 && original.end < 1.0001,
                "Audition unstretched fixture did not distinguish the two EOF tolerances")
    let rejected = [(stretchedTooShort, "more than 0.1 ms"), (originalTooShort, "more than half a file frame")]
    for (plan, limit) in rejected {
        do {
            _ = try AuditionSessionImport.load(plan)
            throw CheckFailure(message: "Audition accepted a source ending \(limit) before its clip")
        } catch let issue as SessionIssue {
            try require(issue.localizedDescription.contains(wav48k.lastPathComponent)
                        && issue.localizedDescription.contains(clipName),
                        "Audition short-source error did not identify its file and clip")
        }
    }
    print("Audition SESX: stretched EOF rounding through 0.1 ms and stricter unstretched bounds verified")
}
