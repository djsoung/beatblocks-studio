import Darwin
import Foundation
import SQLite3

struct SeratoCrate: Identifiable, Sendable {
    let pathComponents: [String]
    let volumeName: String
    let count: Int
    let available: Bool
    fileprivate let source: SeratoCrateSource

    var path: String { pathComponents.joined(separator: " / ") }
    var id: String {
        switch source {
        case let .database(url, edition): "\(url.path)#\(edition)"
        case let .legacy(file, _): file.path
        }
    }
}

private enum SeratoCrateSource: Sendable {
    case database(URL, Int64)
    case legacy(URL, URL)
}

struct SeratoTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let filename: String
    let bpm: Double?
    let url: URL?
    let isStreaming: Bool
}

// Based on Cue Studio's read-only Serato reader. Never open the music library for writing.
enum SeratoLibrary {
    static let searchResultLimit = 250

    static func crates(from location: URL? = nil) throws -> [SeratoCrate] {
        let source = try librarySource(location)
        guard case let .database(url) = source else {
            return try legacyCrates(source)
        }
        let (editions, locations) = try readLibrary(url) { database in
            (try crateEditions(in: database), try readLocations(in: database))
        }
        try Task.checkCancellation()
        let volumes = resolveVolumes(locations)
        return editions.map { edition in
            let volume = volumes[edition.locationID]
            return SeratoCrate(
                pathComponents: edition.pathComponents,
                volumeName: volume?.name ?? locations[edition.locationID]?.unavailableName ?? "Serato 磁碟",
                count: edition.count,
                available: volume != nil,
                source: .database(url, edition.id)
            )
        }
    }

    static func tracks(in crate: SeratoCrate, matching query: String = "", offset: Int = 0,
                       limit: Int = searchResultLimit) throws -> [SeratoTrack] {
        let start = max(0, offset)
        let count = max(1, min(searchResultLimit, limit))
        let tokens = searchTokens(query)
        guard case let .database(url, editionID) = crate.source else {
            return try legacyTracks(in: crate, tokens: tokens, offset: start, limit: count)
        }
        let (tracks, locations) = try readLibrary(url) { database in
            guard let edition = try crateEditions(in: database, id: editionID).first,
                  edition.pathComponents == crate.pathComponents else { throw LibraryError.crateChanged }
            let columns = try trackColumns(in: database)
            let tracks = try database.rows("""
                SELECT ca.id, \(columns)
                FROM container_asset ca
                LEFT JOIN asset a ON a.id = ca.asset_id
                WHERE ca.location_container_id = ? AND \(matches(tokens))
                ORDER BY ca.list_order, ca.id
                LIMIT \(count) OFFSET \(start)
                """, id: editionID, arguments: tokens, readTrack)
            return (tracks, try readLocations(in: database))
        }
        let volumes = resolveVolumes(locations)
        return try tracks.map {
            try Task.checkCancellation()
            return $0.display(in: volumes, namespace: crate.id)
        }
    }

    static func search(_ query: String, from location: URL? = nil) throws -> [SeratoTrack] {
        let tokens = searchTokens(query)
        guard !tokens.isEmpty else { return [] }
        let source = try librarySource(location)
        guard case let .database(url) = source else { return try searchLegacy(source, tokens: tokens) }
        let (tracks, locations) = try readLibrary(url) { database in
            let columns = try trackColumns(in: database)
            let tracks = try database.rows("""
                SELECT a.id, \(columns)
                FROM space_asset sa
                JOIN space s ON s.id = sa.space_id
                JOIN asset a ON a.id = sa.asset_id
                WHERE s.name = 'Serato Library' AND \(matches(tokens))
                ORDER BY EXISTS(SELECT 1 FROM connection c WHERE c.location_id = a.location_id) DESC,
                         a.is_missing, a.name COLLATE NOCASE, a.id
                LIMIT \(searchResultLimit)
                """, arguments: tokens, readTrack)
            return (tracks, try readLocations(in: database))
        }
        let volumes = resolveVolumes(locations)
        return try tracks.map {
            try Task.checkCancellation()
            return $0.display(in: volumes, namespace: url.path)
        }
    }

    private static func searchTokens(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).prefix(8).map { normalized(String($0.prefix(256))) }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func matches(_ tokens: [String]) -> String {
        guard !tokens.isEmpty else { return "1" }
        return Array(repeating: """
            instr(lower(coalesce(a.name_norm, a.name, '') || ' ' ||
                        coalesce(a.artist_norm, a.artist, '') || ' ' ||
                        coalesce(a.file_name_norm, a.file_name, a.portable_id, '')), ?) > 0
            """, count: tokens.count).joined(separator: " AND ")
    }

    private static func trackColumns(in database: Database) throws -> String {
        let hasBPM = try database.rows("SELECT 1 FROM pragma_table_info('asset') WHERE name = 'bpm' COLLATE NOCASE",
                                      { sqlite3_column_int($0, 0) }).first == 1
        let bpmColumn = hasBPM ? "a.bpm" : "NULL"
        return """
            a.location_id, a.portable_id, coalesce(a.third_party_type, 0), a.name, a.artist, a.file_name, \(bpmColumn)
            """
    }

    private struct TrackRecord {
        let id: Int64
        let locationID: Int64
        let path: String?
        let isStreaming: Bool
        let title: String?
        let artist: String?
        let filename: String?
        let bpm: Double?

        func display(in volumes: [Int64: Volume], namespace: String) -> SeratoTrack {
            let file = path.flatMap { path -> URL? in
                guard !isStreaming, let volume = volumes[locationID] else { return nil }
                return SeratoLibrary.existingFile(for: path, volume: volume)
            }
            let name = filename.flatMap { $0.isEmpty ? nil : $0 }
                ?? path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? ""
            let title = title.flatMap { $0.isEmpty ? nil : $0 } ?? (name as NSString).deletingPathExtension
            return SeratoTrack(id: "\(namespace)#\(id)", title: title.isEmpty ? name : title,
                               artist: artist ?? "", filename: name, bpm: bpm, url: file, isStreaming: isStreaming)
        }
    }

    private static func readTrack(_ row: OpaquePointer) -> TrackRecord {
        let bpm = text(row, 7).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return TrackRecord(id: sqlite3_column_int64(row, 0), locationID: sqlite3_column_int64(row, 1),
                           path: text(row, 2), isStreaming: sqlite3_column_int64(row, 3) != 0,
                           title: text(row, 4), artist: text(row, 5), filename: text(row, 6),
                           bpm: bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }

    private static let libraryDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Serato/Library", isDirectory: true)
    private static let internalDatabase = libraryDirectory.appendingPathComponent("root.sqlite")
    private static let volumeDatabasePath = "_Serato_/Library/location.sqlite"
    private static let supportedExtensions: Set<String> = ["mp3", "m4a", "mp4", "aac", "wav", "aif", "aiff", "flac", "caf", "alac"]

    private enum LibrarySource {
        case database(URL)
        case legacy([URL])
    }

    private static func librarySource(_ selection: URL?) throws -> LibrarySource {
        let files = FileManager.default
        if let selection {
            if selection.pathExtension.lowercased() == "sqlite", files.fileExists(atPath: selection.path) {
                return .database(selection)
            }
            if selection.pathExtension.lowercased() == "crate", files.fileExists(atPath: selection.path) {
                return .legacy([selection])
            }
            let masters = [selection.appendingPathComponent("master.sqlite"),
                           selection.appendingPathComponent("Library/master.sqlite")]
            if let url = masters.first(where: { files.fileExists(atPath: $0.path) }) { return .database(url) }
            let crates = legacyFiles(in: selection)
            if !crates.isEmpty { return .legacy(crates) }
            throw LibraryError.missing
        }
        let master = libraryDirectory.appendingPathComponent("master.sqlite")
        if files.fileExists(atPath: master.path) { return .database(master) }
        let locations = [files.homeDirectoryForCurrentUser.appendingPathComponent("Music/_Serato_")]
            + localVolumeRoots().map { $0.appendingPathComponent("_Serato_") }
        let crates = locations.flatMap { legacyFiles(in: $0) }
        guard !crates.isEmpty else { throw LibraryError.missing }
        return .legacy(crates)
    }

    private static func legacyFiles(in folder: URL) -> [URL] {
        let directories = [folder, folder.appendingPathComponent("Subcrates"),
                           folder.appendingPathComponent("_Serato_/Subcrates")]
        return directories.flatMap { directory in
            ((try? FileManager.default.contentsOfDirectory(at: directory,
                                                          includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: .skipsHiddenFiles)) ?? [])
                .filter { $0.pathExtension.lowercased() == "crate" }
        }.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    private static func legacyCrates(_ source: LibrarySource) throws -> [SeratoCrate] {
        guard case let .legacy(urls) = source else { return [] }
        return try urls.compactMap { file in
            try Task.checkCancellation()
            let paths: [String]
            if urls.count == 1 {
                paths = try legacyPaths(file)
            } else {
                guard let loaded = try? legacyPaths(file) else { return nil }
                paths = loaded
            }
            let root = legacyRoot(for: file)
            return SeratoCrate(pathComponents: file.deletingPathExtension().lastPathComponent.components(separatedBy: "%%"),
                               volumeName: root.path == "/" ? "本機" : root.lastPathComponent,
                               count: paths.count, available: true, source: .legacy(file, root))
        }
    }

    private static func legacyRoot(for file: URL) -> URL {
        let components = file.standardizedFileURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            return URL(fileURLWithPath: "/Volumes", isDirectory: true)
                .appendingPathComponent(components[2], isDirectory: true)
        }
        return internalVolume.root
    }

    private static func legacyTracks(in crate: SeratoCrate, tokens: [String], offset: Int,
                                     limit: Int) throws -> [SeratoTrack] {
        guard case let .legacy(file, root) = crate.source else { return [] }
        let paths = try legacyPaths(file)
        return paths.enumerated().lazy.filter { legacyMatches($0.element, tokens: tokens) }
            .dropFirst(offset).prefix(limit).map {
                legacyTrack($0.element, id: "\(file.path)#\($0.offset)", root: root)
            }
    }

    private static func searchLegacy(_ source: LibrarySource, tokens: [String]) throws -> [SeratoTrack] {
        guard case let .legacy(urls) = source else { return [] }
        var tracks: [SeratoTrack] = []
        var seen = Set<URL>()
        for file in urls {
            try Task.checkCancellation()
            guard let paths = try? legacyPaths(file) else { continue }
            let root = legacyRoot(for: file)
            for (index, path) in paths.enumerated() where legacyMatches(path, tokens: tokens) {
                try Task.checkCancellation()
                let track = legacyTrack(path, id: "\(file.path)#\(index)", root: root)
                if let url = track.url, seen.insert(url).inserted { tracks.append(track) }
                if tracks.count >= searchResultLimit { return tracks }
            }
        }
        return tracks
    }

    private static func legacyMatches(_ path: String, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let name = normalized((path as NSString).lastPathComponent)
        return tokens.allSatisfy { name.contains($0) }
    }

    private static func legacyTrack(_ path: String, id: String, root: URL) -> SeratoTrack {
        let filename = (path as NSString).lastPathComponent
        let absolute = path.hasPrefix("/")
        let relative = absolute ? String(path.dropFirst()) : path
        let file = existingFile(for: relative, volume: Volume(root: absolute ? internalVolume.root : root, name: ""))
        return SeratoTrack(id: id, title: (filename as NSString).deletingPathExtension, artist: "",
                           filename: filename, bpm: nil, url: file, isStreaming: false)
    }

    private static func legacyPaths(_ file: URL) throws -> [String] {
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= 32 * 1024 * 1024 else {
            throw LibraryError.invalidCrate
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        var paths: [String] = []
        try readLegacyRecords(in: data, range: data.startIndex..<data.endIndex) { tag, record in
            guard tag == "otrk" else { return }
            try readLegacyRecords(in: data, range: record) { tag, payload in
                guard tag == "ptrk", let path = String(data: data[payload], encoding: .utf16BigEndian),
                      !path.isEmpty, !path.utf8.contains(0) else { return }
                paths.append(path)
            }
        }
        return paths
    }

    private static func readLegacyRecords(in data: Data, range: Range<Int>,
                                          _ visit: (String, Range<Int>) throws -> Void) throws {
        var index = range.lowerBound
        while index < range.upperBound {
            try Task.checkCancellation()
            guard range.upperBound - index >= 8 else { throw LibraryError.invalidCrate }
            let tag = String(decoding: data[index..<(index + 4)], as: UTF8.self)
            let size = data[(index + 4)..<(index + 8)].reduce(0) { ($0 << 8) | Int($1) }
            index += 8
            guard size <= range.upperBound - index else { throw LibraryError.invalidCrate }
            try visit(tag, index..<(index + size))
            index += size
        }
    }

    private struct Edition {
        let id: Int64
        let pathComponents: [String]
        let locationID: Int64
        let count: Int
    }

    private struct Location {
        let uuid: String?
        let connection: URL?
        let pathHint: URL?

        var unavailableName: String {
            guard let uuid else { return "Serato 磁碟" }
            return "磁碟 \(uuid.prefix(8))"
        }
    }

    private struct Volume {
        let root: URL
        let name: String
    }

    enum LibraryError: LocalizedError {
        case missing
        case database(String, Int32)
        case changingSnapshot
        case crateChanged
        case invalidCrate

        var errorDescription: String? {
            switch self {
            case .missing: "找不到 Serato 曲庫，請先開啟 Serato DJ Pro 的音樂庫。"
            case .database(let message, _): "讀取 Serato 曲庫失敗（\(message)）。"
            case .changingSnapshot: "Serato 曲庫在複製期間有更新，請重新整理 crate。"
            case .crateChanged: "這個 crate 的位置已改變，請重新選取。"
            case .invalidCrate: "無法讀取這個 Serato 歌單。"
            }
        }
    }

    private static func readLibrary<T>(_ url: URL, _ work: (Database) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missing }
        do {
            return try readTransaction(in: Database(url), work)
        } catch let error as LibraryError {
            guard case .database(_, let code) = error, (code & 0xFF) == SQLITE_CANTOPEN,
                  let revision = try closedWALRevision(at: url) else { throw error }
            let snapshot = try snapshots.read(of: url, revision: revision)
            let result = try readTransaction(in: Database(snapshot.url, immutable: true), work)
            withExtendedLifetime(snapshot) {}
            return result
        }
    }

    private static func readTransaction<T>(in database: Database, _ work: (Database) throws -> T) throws -> T {
        try database.execute("BEGIN")
        defer { try? database.execute("ROLLBACK") }
        return try work(database)
    }

    private static let snapshots: SnapshotCache = {
        let cache = SnapshotCache()
        atexit { SeratoLibrary.snapshots.clear() }
        return cache
    }()

    private final class ClosedSnapshot {
        let source: URL
        let revision: FileRevision
        let folder: URL
        var url: URL { folder.appendingPathComponent(source.lastPathComponent) }

        init(source: URL, revision: FileRevision, folder: URL) {
            self.source = source
            self.revision = revision
            self.folder = folder
        }

        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    private final class SnapshotCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: ClosedSnapshot?

        func read(of source: URL, revision: FileRevision) throws -> ClosedSnapshot {
            try lock.withLock {
                try Task.checkCancellation()
                if let current, current.source == source, current.revision == revision { return current }
                let newSnapshot = try SeratoLibrary.makeClosedSnapshot(of: source, revision: revision)
                current = newSnapshot
                return newSnapshot
            }
        }

        func clear() {
            guard lock.try() else { return }
            current = nil
            lock.unlock()
        }
    }

    private static func makeClosedSnapshot(of source: URL, revision: FileRevision) throws -> ClosedSnapshot {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("BeatBlocks-Serato-\(UUID().uuidString)",
                                                                   isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let snapshot = ClosedSnapshot(source: source, revision: revision, folder: folder)
        try files.copyItem(at: source, to: snapshot.url)
        try Task.checkCancellation()
        guard try closedWALRevision(at: source) == revision,
              files.contentsEqual(atPath: source.path, andPath: snapshot.url.path),
              try closedWALRevision(at: source) == revision else {
            throw LibraryError.changingSnapshot
        }
        return snapshot
    }

    private static func closedWALRevision(at url: URL) throws -> FileRevision? {
        let version = try FileRevision(at: url)
        for suffix in ["-wal", "-shm", "-journal"] {
            var info = stat()
            let path = url.path + suffix
            let code = path.withCString { lstat($0, &info) }
            // Only a confirmed absent sidecar is evidence of a closed checkpoint.
            guard code != 0, errno == ENOENT else { return nil }
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 100), header.count == 100,
              header.starts(with: "SQLite format 3\0".utf8),
              header[18] == 2, header[19] == 2,
              try FileRevision(at: url) == version else { return nil }
        return version
    }

    private struct FileRevision: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: off_t
        let modification: [Int]
        let change: [Int]

        init(at url: URL) throws {
            var info = stat()
            let code = url.withUnsafeFileSystemRepresentation { lstat($0, &info) }
            guard code == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                throw LibraryError.changingSnapshot
            }
            device = info.st_dev
            inode = info.st_ino
            bytes = info.st_size
            modification = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            change = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
    }

    private static func crateEditions(in database: Database, id: Int64? = nil) throws -> [Edition] {
        let restriction = id == nil ? "" : "AND lc.id = ?"
        return try database.rows("""
            WITH RECURSIVE crate_tree(id, type, space_id, crate_path, crate_order) AS (
                SELECT c.id, c.type, c.space_id, '[]', ''
                FROM container c JOIN space s ON s.id = c.space_id
                WHERE s.name = 'Serato Library' AND c.parent_id = 0 AND c.type = 0
                UNION ALL
                SELECT c.id, c.type, c.space_id,
                       json_insert(t.crate_path, '$[#]', coalesce(c.name, '')),
                       t.crate_order || printf('%020lld/', c.list_order)
                FROM container c JOIN crate_tree t ON c.parent_id = t.id AND c.space_id = t.space_id
            )
            SELECT lc.id, t.crate_path, lc.location_id,
                   (SELECT count(*) FROM container_asset ca WHERE ca.location_container_id = lc.id)
            FROM crate_tree t JOIN location_container lc ON lc.container_id = t.id
            WHERE t.type = 1 \(restriction)
            ORDER BY t.crate_order, lc.id
            """, id: id) { row in
            let path = text(row, 1).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
            return Edition(id: sqlite3_column_int64(row, 0), pathComponents: path,
                           locationID: sqlite3_column_int64(row, 2), count: Int(sqlite3_column_int64(row, 3)))
        }
    }

    private static func readLocations(in database: Database) throws -> [Int64: Location] {
        let rows = try database.rows("""
            SELECT l.id, lower(hex(l.uuid)), c.database_uri, l.path
            FROM location l LEFT JOIN connection c ON c.location_id = l.id
            """) { row in
            let identifier = text(row, 1)
            return (sqlite3_column_int64(row, 0),
                    Location(uuid: identifier?.count == 32 ? identifier : nil,
                             connection: fileURL(text(row, 2)), pathHint: fileURL(text(row, 3))))
        }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    private static func fileURL(_ path: String?) -> URL? {
        guard let path, !path.utf8.contains(0) else { return nil }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        guard let url = URL(string: path), url.isFileURL else { return nil }
        return url.standardizedFileURL
    }

    private static func resolveVolumes(_ locations: [Int64: Location]) -> [Int64: Volume] {
        var volumes: [Int64: Volume] = [:]
        var unresolved: [Int64: String] = [:]
        for (id, location) in locations {
            guard let uuid = location.uuid else { continue }
            if let connection = location.connection {
                // A copied library can carry the same UUID. Prefer the actual connection
                // Serato chose and never substitute a mirror for a broken connection.
                if let volume = connectedVolume(for: connection), databaseUUID(connection) == uuid {
                    volumes[id] = volume
                }
            } else if let hint = location.pathHint, hint.pathComponents.count == 3,
                      hint.pathComponents[1] == "Volumes",
                      databaseUUID(hint.appendingPathComponent(volumeDatabasePath)) == uuid {
                volumes[id] = Volume(root: hint, name: hint.lastPathComponent)
            } else {
                unresolved[id] = uuid
            }
        }
        guard !unresolved.isEmpty else { return volumes }

        let needed = Set(unresolved.values)
        var mounted: [String: [Volume]] = [:]
        if let uuid = databaseUUID(internalDatabase), needed.contains(uuid) {
            mounted[uuid, default: []].append(internalVolume)
        }
        // A disconnected library in master.sqlite can be a mirrored network copy.
        // Probe local mounts only. Network paths must come from Serato's own connection.
        for root in localVolumeRoots() {
            let components = root.pathComponents
            guard components.count == 3, components[1] == "Volumes",
                  let uuid = databaseUUID(root.appendingPathComponent(volumeDatabasePath)),
                  needed.contains(uuid) else { continue }
            if mounted[uuid, default: []].contains(where: { $0.root == root }) { continue }
            mounted[uuid, default: []].append(Volume(root: root, name: root.lastPathComponent))
        }
        for (id, uuid) in unresolved {
            if let matches = mounted[uuid], matches.count == 1 { volumes[id] = matches.first }
        }
        return volumes
    }

    private static func localVolumeRoots() -> [URL] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&buffer, MNT_NOWAIT))
        guard count > 0, let buffer else { return [] }
        return (0..<count).compactMap { index in
            var mount = buffer[index]
            guard mount.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
            let path = withUnsafeBytes(of: &mount.f_mntonname) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard path.hasPrefix("/Volumes/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
    }

    private static var internalVolume: Volume {
        Volume(root: URL(fileURLWithPath: "/", isDirectory: true), name: "本機")
    }

    private static func connectedVolume(for database: URL) -> Volume? {
        if database.path == internalDatabase.path { return internalVolume }
        let parts = database.pathComponents
        guard parts.count == 6, parts[1] == "Volumes",
              parts.suffix(3).joined(separator: "/") == volumeDatabasePath else { return nil }
        let root = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(parts[2], isDirectory: true)
        return Volume(root: root, name: parts[2])
    }

    private static func databaseUUID(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path),
              let database = try? Database(url),
              let values = try? database.rows("SELECT lower(hex(uuid)) FROM serato_db WHERE role = 1 AND length(uuid) = 16 LIMIT 2",
                                              { text($0, 0) }),
              values.count == 1 else { return nil }
        return values[0]
    }

    private static func existingFile(for path: String, volume: Volume) -> URL? {
        let elements = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.utf8.contains(0), !elements.isEmpty,
              elements.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let file = elements.reduce(volume.root) { $0.appendingPathComponent(String($1)) }
            .standardizedFileURL.resolvingSymlinksInPath()
        let root = volume.root.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/"),
              supportedExtensions.contains(file.pathExtension.lowercased()),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    private static func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard let characters = sqlite3_column_text(statement, index) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: characters, count: Int(sqlite3_column_bytes(statement, index))),
                      encoding: .utf8)
    }

    private final class Database {
        private let handle: OpaquePointer

        init(_ url: URL, immutable: Bool = false) throws {
            var opened: OpaquePointer?
            let address = immutable ? url.absoluteString + "?immutable=1" : url.path
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE | (immutable ? SQLITE_OPEN_URI : 0)
            let result = sqlite3_open_v2(address, &opened, flags, nil)
            guard result == SQLITE_OK, let opened else {
                if let opened { sqlite3_close(opened) }
                throw LibraryError.database("無法以唯讀方式開啟資料庫", result)
            }
            handle = opened
            sqlite3_busy_timeout(handle, 1_500)
            sqlite3_progress_handler(handle, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        }

        deinit { sqlite3_close(handle) }

        private var failure: LibraryError {
            .database(String(cString: sqlite3_errmsg(handle)), sqlite3_extended_errcode(handle))
        }

        func execute(_ statement: String) throws {
            guard sqlite3_exec(handle, statement, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        func rows<T>(_ sql: String, id: Int64? = nil, arguments: [String] = [],
                     _ decode: (OpaquePointer) -> T) throws -> [T] {
            try Task.checkCancellation()
            var parsed: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &parsed, nil) == SQLITE_OK, let parsed else { throw failure }
            defer { sqlite3_finalize(parsed) }
            if let id, sqlite3_bind_int64(parsed, 1, id) != SQLITE_OK { throw failure }
            let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (index, argument) in arguments.enumerated() {
                let position = Int32(index + (id == nil ? 1 : 2))
                guard sqlite3_bind_text(parsed, position, argument, -1, copyText) == SQLITE_OK else {
                    throw failure
                }
            }
            var result: [T] = []
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(parsed) {
                case SQLITE_ROW: result.append(decode(parsed))
                case SQLITE_DONE: return result
                case SQLITE_INTERRUPT: throw CancellationError()
                default: throw failure
                }
            }
        }
    }
}
