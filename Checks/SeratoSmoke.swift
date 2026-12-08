import Foundation
import SQLite3

private struct SeratoFixture {
    let database: URL
    let crateFolder: URL
    let audio: URL
    let audioData: Data
    let crate: URL
    let crateData: Data
}

@MainActor
func checkSeratoArrangementImport(in directory: URL) async throws {
    let fixture = try makeSeratoFixture(in: directory)
    let databaseBefore = try Data(contentsOf: fixture.database)
    try checkSeratoDatabase(fixture)
    try checkSeratoBPM(fixture.database)
    let databaseAfter = try Data(contentsOf: fixture.database)
    try require(databaseAfter == databaseBefore, "Browsing the SQLite fixture changed the Serato database")

    let crates = try SeratoLibrary.crates(from: fixture.crateFolder)
    let crate = try onlyCrate(named: "Festival / Sampler", in: crates)
    let songs = try SeratoLibrary.tracks(in: crate)
    let originalPath = fixture.audio.resolvingSymlinksInPath().path
    try require(songs.count == 3 && songs[0].url?.path == originalPath && songs[1].url == nil
                && songs[2].url?.path == originalPath && Set(songs.map(\.id)).count == 3
                && songs.allSatisfy { $0.bpm == nil },
                "Legacy crate browsing did not preserve order, duplicate rows, unavailable audio or absent BPM")
    let page = try SeratoLibrary.tracks(in: crate, matching: "cafe soung", offset: 1, limit: 1)
    try require(page.map(\.id) == [songs[2].id], "Legacy crate pagination did not follow filtered order")
    let available = try SeratoLibrary.search("cafe soung", from: fixture.crateFolder)
    try require(available.count == 1 && available[0].url?.path == originalPath,
                "Legacy search did not fold accents or deduplicate playable local files")

    let model = SessionModel()
    try await checkSeratoPreview(model, audio: fixture.audio)
    let urls = available.compactMap(\.url)
    model.importSources(urls, seedTimeline: false)
    try await settled(model)
    model.importSources(urls, seedTimeline: false)
    try await settled(model)
    guard model.session.sources.count == 1, let source = model.session.sources.first else {
        throw CheckFailure(message: "Using the same Serato audio twice did not reuse the imported source")
    }
    try require(model.session.tracks.allSatisfy(\.clips.isEmpty)
                && source.path == originalPath
                && model.assignArrangementPad(0, sourceID: source.id, start: 0, end: 0.5),
                "A library-only Serato import seeded the timeline or could not be assigned to an arrangement pad")
    try require(model.arrangement.pads[0]?.sourceID == source.id,
                "The arrangement pad was not connected to the imported Serato audio")
    let audioAfter = try Data(contentsOf: fixture.audio)
    let crateAfter = try Data(contentsOf: fixture.crate)
    try require(audioAfter == fixture.audioData && crateAfter == fixture.crateData,
                "Importing a Serato track altered the source audio file or crate")
    print("Serato library: BPM, SQLite and legacy ordering/search, unavailable/streaming tracks, read-only sources and arrangement pad import verified")
}

private func onlyCrate(named name: String, in crates: [SeratoCrate]) throws -> SeratoCrate {
    let matches = crates.filter { $0.path == name }
    guard matches.count == 1, let crate = matches.first else {
        throw CheckFailure(message: "Expected one Serato crate at \(name)")
    }
    return crate
}

private func checkSeratoDatabase(_ fixture: SeratoFixture) throws {
    let crates = try SeratoLibrary.crates(from: fixture.database)
    let databaseCrate = try onlyCrate(named: "Festival / Sampler", in: crates)
    try require(crates.count == 1 && databaseCrate.count == 3 && !databaseCrate.available,
                "SQLite crate browsing lost nesting/counts or claimed a disconnected database was available")
    let items = try SeratoLibrary.tracks(in: databaseCrate)
    try require(items.map(\.title) == ["Blue Rain", "Café Afterhours", "Stream Example"]
                && items.allSatisfy { $0.url == nil && $0.bpm == nil } && items.map(\.isStreaming) == [false, false, true],
                "SQLite crate browsing changed list order or made offline and streaming tracks importable")
    let result = try SeratoLibrary.search("café soung", from: fixture.database)
    try require(result.map(\.title) == ["Café Afterhours"] && result[0].artist == "DJ Soung",
                "SQLite global search did not fold accents, combine tokens or exclude other spaces")
    let page = try SeratoLibrary.tracks(in: databaseCrate, offset: 1, limit: 1)
    try require(page.map(\.id) == [items[1].id], "SQLite crate pagination did not preserve track identity")
}

private func checkSeratoBPM(_ original: URL) throws {
    let modern = original.deletingLastPathComponent().appendingPathComponent("master-with-bpm.sqlite")
    try FileManager.default.copyItem(at: original, to: modern)
    var handle: OpaquePointer?
    let opened = sqlite3_open_v2(modern.path, &handle, SQLITE_OPEN_READWRITE, nil)
    guard opened == SQLITE_OK, let handle else {
        if let handle { sqlite3_close(handle) }
        throw CheckFailure(message: "Could not open the temporary Serato BPM database")
    }
    let sql = """
        ALTER TABLE asset ADD COLUMN bpm REAL;
        UPDATE asset SET bpm = 0 WHERE id = 11;
        UPDATE asset SET bpm = 123.75 WHERE id = 12;
        UPDATE asset SET bpm = 'invalid' WHERE id = 13;
        """
    let updated = sqlite3_exec(handle, sql, nil, nil, nil)
    sqlite3_close(handle)
    try require(updated == SQLITE_OK, "Could not seed Serato BPM values in the temporary database")
    let before = try Data(contentsOf: modern)
    let crate = try onlyCrate(named: "Festival / Sampler", in: SeratoLibrary.crates(from: modern))
    let items = try SeratoLibrary.tracks(in: crate)
    let result = try SeratoLibrary.search("café soung", from: modern)
    let page = try SeratoLibrary.tracks(in: crate, offset: 1, limit: 1)
    try require(items.map(\.bpm) == [nil, 123.75, nil] && result.map(\.bpm) == [123.75]
                && page.map(\.bpm) == [123.75],
                "Serato BPM did not survive paging/search or accepted a zero/malformed value")
    let after = try Data(contentsOf: modern)
    try require(before == after, "Reading BPM changed the Serato database")
}

@MainActor
private func checkSeratoPreview(_ model: SessionModel, audio: URL) async throws {
    defer { model.stopSeratoPreview() }
    model.toggleSeratoPreview(audio)
    guard model.playing else {
        try require(model.error != nil && model.seratoPreviewURL == nil,
                    "Serato preview neither played nor reported a playback error")
        model.error = nil
        print("Serato preview: audio output unavailable, transport unverified")
        return
    }
    try require(model.previewingSource && model.seratoPreviewURL == audio
                && model.session.sources.isEmpty && model.session.tracks.allSatisfy(\.clips.isEmpty) && !model.dirty,
                "Serato preview imported audio or changed the Session")
    model.seekSourcePreview(0.25)
    model.toggleSeratoPreview(audio)
    guard let paused = model.sourcePreviewElapsed else {
        throw CheckFailure(message: "Serato pause released the current preview")
    }
    try require(!model.playing && model.seratoPreviewURL == audio && paused >= 0.24,
                "Serato pause lost its playback position")
    try await Task.sleep(for: .milliseconds(40))
    try require(abs((model.sourcePreviewElapsed ?? 0) - paused) < 0.01,
                "Serato preview kept moving while paused")
    model.toggleSeratoPreview(audio)
    let deadline = ContinuousClock.now + .seconds(1)
    while model.playing, (model.sourcePreviewElapsed ?? 0) < paused + 0.03, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(model.playing && (model.sourcePreviewElapsed ?? 0) >= paused + 0.03,
                "Serato preview did not resume from its paused position")
    model.stopSeratoPreview()
    try require(!model.playing && !model.previewingSource && model.seratoPreviewURL == nil
                && model.session.sources.isEmpty && !model.dirty,
                "Stopping Serato preview did not reset transport or changed the Session")
    print("Serato preview: real playback, pause/resume, and clean Session verified")
}

private func makeSeratoFixture(in directory: URL) throws -> SeratoFixture {
    let folder = directory.appendingPathComponent("serato-fixture", isDirectory: true)
    let crates = folder.appendingPathComponent("Subcrates", isDirectory: true)
    try FileManager.default.createDirectory(at: crates, withIntermediateDirectories: true)
    let audio = folder.appendingPathComponent("Café DJ Soung.wav")
    let rate = 48_000.0
    let frames = (0..<Int(rate)).map { Float(0.2 * sin(2 * Double.pi * 440 * Double($0) / rate)) }
    let song = SongAudio(sampleRate: rate, channels: [frames, frames])
    let slice = RenderClip(start: 0, end: song.duration, fadeIn: 0, fadeOut: 0, crossfade: 0)
    _ = try AudioIO.render(song, clips: [slice], to: audio)
    let missing = folder.appendingPathComponent("Missing Track.wav")
    let crate = crates.appendingPathComponent("Festival%%Sampler.crate")
    let crateData = [audio, missing, audio].reduce(into: Data()) { output, url in
        let path = Data(url.path.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] })
        output.append(seratoRecord("otrk", payload: seratoRecord("ptrk", payload: path)))
    }
    try crateData.write(to: crate)

    let database = folder.appendingPathComponent("master.sqlite")
    var handle: OpaquePointer?
    let opened = sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
    guard opened == SQLITE_OK, let handle else {
        if let handle { sqlite3_close(handle) }
        throw CheckFailure(message: "Could not create a temporary Serato database")
    }
    defer { sqlite3_close(handle) }
    let sql = """
        CREATE TABLE space (id INTEGER, name TEXT);
        CREATE TABLE container (id INTEGER, type INTEGER, space_id INTEGER, parent_id INTEGER, name TEXT, list_order INTEGER);
        CREATE TABLE location (id INTEGER, uuid BLOB, path TEXT);
        CREATE TABLE connection (location_id INTEGER, database_uri TEXT);
        CREATE TABLE location_container (id INTEGER, container_id INTEGER, location_id INTEGER);
        CREATE TABLE asset (
            id INTEGER, location_id INTEGER, portable_id TEXT, third_party_type INTEGER, name TEXT,
            artist TEXT, file_name TEXT, name_norm TEXT, artist_norm TEXT, file_name_norm TEXT, is_missing INTEGER
        );
        CREATE TABLE container_asset (id INTEGER, location_container_id INTEGER, asset_id INTEGER, list_order INTEGER);
        CREATE TABLE space_asset (space_id INTEGER, asset_id INTEGER);
        INSERT INTO space VALUES (1, 'Serato Library'), (2, 'Other Library');
        INSERT INTO container VALUES
            (1, 0, 1, 0, 'Root', 0), (2, 2, 1, 1, 'Festival', 1), (3, 1, 1, 2, 'Sampler', 2);
        INSERT INTO location VALUES (1, X'0123456789abcdef0123456789abcdef', NULL);
        INSERT INTO connection VALUES (1, 'file:///nonexistent-fixture-mount/location.sqlite');
        INSERT INTO location_container VALUES (1, 3, 1);
        INSERT INTO asset VALUES
            (11, 1, 'Music/blue.wav', 0, 'Blue Rain', '', 'blue.wav', 'blue rain', '', 'blue.wav', 1),
            (12, 1, 'Music/afterhours.wav', 0, 'Café Afterhours', 'DJ Soung', 'afterhours.wav', 'cafe afterhours', 'dj soung', 'afterhours.wav', 1),
            (13, 1, 'stream-example', 1, 'Stream Example', '', NULL, 'stream example', '', NULL, 0),
            (14, 1, 'excluded.wav', 0, 'Café Excluded', 'DJ Soung', 'excluded.wav', 'cafe excluded', 'dj soung', 'excluded.wav', 1);
        INSERT INTO container_asset VALUES (21, 1, 12, 5), (22, 1, 11, 1), (23, 1, 13, 10);
        INSERT INTO space_asset VALUES (1, 11), (1, 12), (1, 13), (2, 14);
        """
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
        throw CheckFailure(message: "Could not seed Serato schema: \(String(cString: sqlite3_errmsg(handle)))")
    }
    return SeratoFixture(database: database, crateFolder: crates, audio: audio,
                         audioData: try Data(contentsOf: audio), crate: crate, crateData: crateData)
}

private func seratoRecord(_ tag: String, payload: Data) -> Data {
    var record = Data(tag.utf8)
    withUnsafeBytes(of: UInt32(payload.count).bigEndian) { record.append(contentsOf: $0) }
    record.append(payload)
    return record
}
