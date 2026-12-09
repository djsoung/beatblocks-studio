import CryptoKit
import Foundation

enum SessionMediaStorage: String, Codable, CaseIterable, Sendable {
    case copyInProject
    case referenceOriginal

    static let preferenceKey = "sessionMediaStorage"

    static var current: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .copyInProject
    }
}

enum SessionPackage {
    private static let markerName = ".beatblocks-project"
    private static let layoutSignature = Data("BeatBlocks project layout 1\n".utf8)
    private static let backupsName = "Backup"
    private static let automaticBackupTag = "-自動備份-BB1-"
    private static let standaloneBackupTag = "-儲存備份-BB1-"
    private static let importedName = "Imported Files"
    private static let conformedName = "Conformed Files"
    private static let mergedName = "Merged Files"
    private static let sourceFolders = [importedName, conformedName]
    private static let requiredFolders = [backupsName, conformedName, importedName, mergedName]

    struct SaveResult {
        let document: URL
        let project: MusicSession
        let relocatedPaths: [String: String]
        var missingStemCount = 0
    }

    private struct PreparedProject {
        var stored: MusicSession
        var opened: MusicSession
        var paths: [String: String] = [:]
        var missingStemCount = 0
    }

    private struct AutomaticBackupMarker: Codable {
        let projectKey: String
        let date: Date
        let timestamp: String
        let id: UUID

        var filenameSuffix: String { timestamp + "_" + projectKey + "_" + id.uuidString }
    }

    private struct AutomaticBackupSnapshot: Encodable {
        let project: MusicSession
        let beatBlocksAutomaticBackup: AutomaticBackupMarker

        func encode(to encoder: Encoder) throws {
            // Keep the normal Session keys at the top level for older versions.
            try project.encode(to: encoder)
            var metadata = encoder.container(keyedBy: BackupMarkerContainer.CodingKeys.self)
            try metadata.encode(beatBlocksAutomaticBackup, forKey: .beatBlocksAutomaticBackup)
        }
    }

    private struct BackupMarkerContainer: Decodable {
        enum CodingKeys: String, CodingKey { case beatBlocksAutomaticBackup }
        let beatBlocksAutomaticBackup: AutomaticBackupMarker
    }

    private struct MediaStorageSetting: Decodable {
        let mediaStorage: SessionMediaStorage?
    }

    private struct AssetWrites {
        var files: [URL] = []
        var folders: [URL] = []

        mutating func makeFolder(_ url: URL, within root: URL) throws {
            guard SessionPackage.contains(url, within: root) else {
                throw SessionPackage.unsafeProjectPath()
            }
            if SessionPackage.itemExists(url) {
                let flags = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard flags.isDirectory == true, flags.isSymbolicLink != true else {
                    throw SessionPackage.unsafeProjectPath()
                }
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                folders.append(url)
            }
        }

        mutating func copy(_ source: URL, to target: URL, stagedIn staging: URL) throws {
            let incoming = staging.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: source, to: incoming)
            try FileManager.default.moveItem(at: incoming, to: target)
            files.append(target)
        }

        func rollBack() {
            let manager = FileManager.default
            for file in files.reversed() { try? manager.removeItem(at: file) }
            for folder in folders.reversed() {
                if (try? manager.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                    try? manager.removeItem(at: folder)
                }
            }
        }
    }

    static func projectDirectory(containing document: URL) -> URL? {
        guard document.isFileURL else { return nil }
        let access = SandboxFileAccess.access(to: document.deletingLastPathComponent())
        defer { withExtendedLifetime(access) {} }
        let folder = access.url.resolvingSymlinksInPath().standardizedFileURL
        if hasLayoutMarker(in: folder) { return folder }
        if folder.lastPathComponent == backupsName {
            let parent = folder.deletingLastPathComponent()
            if hasLayoutMarker(in: parent) { return parent }
        }
        return nil
    }

    static func isBackup(_ document: URL) -> Bool {
        guard document.isFileURL else { return false }
        let parent = document.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        if let root = projectDirectory(containing: document), parent != root { return true }
        guard document.pathExtension.lowercased() == "beatblocks" else { return false }
        return parent == recoveryDirectory.resolvingSymlinksInPath().standardizedFileURL
            || (parent.lastPathComponent == backupsName
                && document.deletingPathExtension().lastPathComponent.components(separatedBy: standaloneBackupTag).last
                    .flatMap(UUID.init(uuidString:)) != nil
                && document.lastPathComponent.contains(standaloneBackupTag))
            || automaticBackupMarker(at: document) != nil
    }

    static func autoBackupDirectory(for document: URL?, customDirectory: URL? = nil) -> URL {
        if let customDirectory, customDirectory.isFileURL {
            let folder = customDirectory.resolvingSymlinksInPath().standardizedFileURL
            return folder.lastPathComponent.caseInsensitiveCompare(backupsName) == .orderedSame
                ? folder : folder.appendingPathComponent(backupsName, isDirectory: true)
        }
        if let document, !isBackup(document) {
            let parent = projectDirectory(containing: document) ?? document.deletingLastPathComponent()
            return parent.appendingPathComponent(backupsName, isDirectory: true)
        }
        return recoveryDirectory
    }

    static func autoBackup(_ project: MusicSession, document: URL?, recoveryID: UUID,
                           retaining limit: Int = 10, customDirectory: URL? = nil) throws -> URL {
        if let document, !document.isFileURL { throw unsafeProjectPath() }
        if let customDirectory, !customDirectory.isFileURL { throw unsafeProjectPath() }
        let activeDocument = document.flatMap { isBackup($0) ? nil : $0.resolvingSymlinksInPath().standardizedFileURL }
        let root = activeDocument.flatMap(projectDirectory(containing:))
        let assetRoot = document.flatMap(projectDirectory(containing:))
        let manager = FileManager.default
        let directory = autoBackupDirectory(for: activeDocument, customDirectory: customDirectory)
        var writes = AssetWrites()
        if let customDirectory {
            let folder = customDirectory.resolvingSymlinksInPath().standardizedFileURL
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw unsafeProjectPath()
            }
            if folder != directory { try writes.makeFolder(directory, within: folder) }
        } else if let activeDocument {
            try writes.makeFolder(directory, within: root ?? activeDocument.deletingLastPathComponent())
        } else {
            let requestedSupport = applicationSupportDirectory
            try manager.createDirectory(at: requestedSupport, withIntermediateDirectories: true)
            let support = requestedSupport.resolvingSymlinksInPath().standardizedFileURL
            let recoveryRoot = recoveryRoot(in: support)
            try writes.makeFolder(recoveryRoot, within: support)
            try writes.makeFolder(directory, within: recoveryRoot)
        }
        var snapshot = project
        let relativeToProject = customDirectory == nil && root != nil
        for index in snapshot.sources.indices {
            var source = snapshot.sources[index]
            source.path = try backupPath(source.path, categories: sourceFolders, root: assetRoot,
                                         relativeToProject: relativeToProject)
            source.stemPaths = try source.stemPaths?.mapValues {
                try backupPath($0, categories: [conformedName], root: assetRoot, relativeToProject: relativeToProject)
            }
            snapshot.sources[index] = source
        }

        let identity = activeDocument.map { "file:" + $0.path } ?? "recovery:" + recoveryID.uuidString
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", Int($0)) }.joined()
        let date = Date()
        let marker = AutomaticBackupMarker(projectKey: key, date: date, timestamp: backupTimestamp(date), id: UUID())
        let title = safeName(document?.deletingPathExtension().lastPathComponent ?? "未命名", byteLimit: 96)
        let target = directory.appendingPathComponent(title + automaticBackupTag + marker.filenameSuffix + ".beatblocks")
        let staging = directory.appendingPathComponent(".beatblocks-backup-\(marker.id.uuidString).tmp")
        guard contains(target, within: directory), contains(staging, within: directory) else { throw unsafeProjectPath() }
        let payload = AutomaticBackupSnapshot(project: snapshot, beatBlocksAutomaticBackup: marker)
        try encode(payload).write(to: staging, options: .withoutOverwriting)
        defer { try? manager.removeItem(at: staging) }
        try manager.moveItem(at: staging, to: target)
        pruneAutomaticBackups(in: directory, for: key, retaining: min(30, max(1, limit)))
        return target
    }

    private static func automaticBackupMarker(at url: URL, for projectKey: String? = nil) -> AutomaticBackupMarker? {
        guard url.pathExtension.lowercased() == "beatblocks" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        guard let tag = name.range(of: automaticBackupTag, options: .backwards) else { return nil }
        let suffix = name[tag.upperBound...]
        let components = suffix.split(separator: "_")
        guard components.count == 3, components[1].utf8.count == 64,
              projectKey.map({ components[1] == $0 }) ?? true,
              let flags = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              flags.isRegularFile == true, flags.isSymbolicLink != true,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let marker = try? JSONDecoder().decode(BackupMarkerContainer.self, from: data).beatBlocksAutomaticBackup,
              marker.filenameSuffix == suffix, marker.date.timeIntervalSince1970.isFinite else { return nil }
        return marker
    }

    private static func pruneAutomaticBackups(in directory: URL, for projectKey: String, retaining limit: Int) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]),
              entries.count > limit else { return }
        let backups = entries.compactMap { url in
            automaticBackupMarker(at: url, for: projectKey).map { (url: url, marker: $0) }
        }.sorted { lhs, rhs in
            if lhs.marker.date != rhs.marker.date { return lhs.marker.date > rhs.marker.date }
            return lhs.marker.id.uuidString > rhs.marker.id.uuidString
        }
        for item in backups.dropFirst(limit) where contains(item.url, within: directory) {
            try? manager.removeItem(at: item.url)
        }
    }

    static func mergedDirectory(for document: URL) -> URL? {
        assetDirectory(mergedName, for: document)
    }

    static func conformedDirectory(for document: URL) -> URL? {
        guard !isBackup(document) else { return nil }
        return assetDirectory(conformedName, for: document)
    }

    private static func assetDirectory(_ name: String, for document: URL) -> URL? {
        guard let root = projectDirectory(containing: document) else { return nil }
        let access = SandboxFileAccess.access(to: root)
        defer { withExtendedLifetime(access) {} }
        let path = root.appendingPathComponent(name, isDirectory: true)
        guard contains(path, within: root),
              let flags = try? path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              flags.isDirectory == true, flags.isSymbolicLink != true else { return nil }
        return path
    }

    static func isManagedAsset(_ url: URL, for document: URL) -> Bool {
        guard let root = projectDirectory(containing: document) else { return false }
        return [importedName, conformedName].contains { contains(url, within: root.appendingPathComponent($0)) }
    }

    static func read(at document: URL) throws -> MusicSession {
        let access = SandboxFileAccess.access(to: document)
        defer { withExtendedLifetime(access) {} }
        let data = try Data(contentsOf: access.url)
        var project = try JSONDecoder().decode(MusicSession.self, from: data)
        guard let root = projectDirectory(containing: access.url) else { return project }
        for index in project.sources.indices {
            var source = project.sources[index]
            source.path = try openedPath(source.path, from: sourceFolders, inside: root)
            if let stems = source.stemPaths {
                source.stemPaths = try stems.mapValues { try openedPath($0, from: [conformedName], inside: root) }
            }
            project.sources[index] = source
        }
        return project
    }

    static func mediaStorage(for document: URL) -> SessionMediaStorage? {
        guard document.isFileURL, isRegularFile(document) else { return nil }
        if let data = try? Data(contentsOf: document, options: .mappedIfSafe),
           let value = try? JSONDecoder().decode(MediaStorageSetting.self, from: data).mediaStorage {
            return value
        }
        return projectDirectory(containing: document) == nil ? .referenceOriginal : .copyInProject
    }

    static func create(_ project: MusicSession, chosenDocument: URL,
                       mediaStorage: SessionMediaStorage = .copyInProject) throws -> SaveResult {
        guard chosenDocument.isFileURL else { throw unsafeProjectPath() }
        let manager = FileManager.default
        let parent = chosenDocument.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let title = safeName(chosenDocument.deletingPathExtension().lastPathComponent)
        let root = uniqueURL(in: parent, name: title, extension: nil, isDirectory: true)
        let filename = root.lastPathComponent + ".beatblocks"
        let staging = parent.appendingPathComponent(".beatblocks-new-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }

        var writes = AssetWrites()
        for name in requiredFolders { try writes.makeFolder(staging.appendingPathComponent(name), within: staging) }
        let prepared = try prepare(project, mediaStorage: mediaStorage, storage: staging, published: root,
                                   staging: staging, writes: &writes)
        try encode(prepared.stored).write(to: staging.appendingPathComponent(filename), options: .atomic)
        try layoutSignature.write(to: staging.appendingPathComponent(markerName), options: .atomic)
        try manager.moveItem(at: staging, to: root)
        return SaveResult(document: root.appendingPathComponent(filename), project: prepared.opened,
                          relocatedPaths: prepared.paths, missingStemCount: prepared.missingStemCount)
    }

    static func update(_ project: MusicSession, document: URL, mediaStorage: SessionMediaStorage? = nil) throws -> SaveResult {
        let current = document.resolvingSymlinksInPath().standardizedFileURL
        guard document.isFileURL, !isBackup(document), !isBackup(current), isRegularFile(current) else {
            throw unsafeProjectPath()
        }
        let managedRoot = projectDirectory(containing: document)
        let root = managedRoot ?? current.deletingLastPathComponent()
        guard contains(current, within: root), isRegularFile(current) else {
            throw unsafeProjectPath()
        }
        let manager = FileManager.default
        let staging = root.appendingPathComponent(".beatblocks-save-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }

        var writes = AssetWrites()
        do {
            let folders = managedRoot == nil ? [backupsName] : requiredFolders
            for name in folders { try writes.makeFolder(root.appendingPathComponent(name), within: root) }
            let prepared: PreparedProject
            let name = current.deletingPathExtension().lastPathComponent
            let backup: URL
            if managedRoot == nil {
                // Keep standalone Sessions portable via the existing Save As path.
                var standalone = project
                standalone.mediaStorage = .referenceOriginal
                prepared = PreparedProject(stored: standalone, opened: standalone)
                let backupName = safeName(name) + "-" + backupTimestamp(Date()) + standaloneBackupTag + UUID().uuidString
                backup = root.appendingPathComponent(backupsName).appendingPathComponent(backupName + ".beatblocks")
            } else {
                let policy = mediaStorage ?? Self.mediaStorage(for: current) ?? .copyInProject
                prepared = try prepare(project, mediaStorage: policy, storage: root, published: root,
                                       staging: staging, writes: &writes)
                backup = nextBackup(in: root, name: name)
            }
            try writes.copy(current, to: backup, stagedIn: staging)
            try encode(prepared.stored).write(to: current, options: .atomic)
            return SaveResult(document: current, project: prepared.opened,
                              relocatedPaths: prepared.paths, missingStemCount: prepared.missingStemCount)
        } catch {
            writes.rollBack()
            throw error
        }
    }

    private static func prepare(_ project: MusicSession, mediaStorage: SessionMediaStorage, storage: URL,
                                published: URL, staging: URL, writes: inout AssetWrites) throws -> PreparedProject {
        var prepared = PreparedProject(stored: project, opened: project)
        prepared.stored.mediaStorage = mediaStorage
        prepared.opened.mediaStorage = mediaStorage
        for (index, source) in project.sources.enumerated() {
            let original = try storedAsset(source.path, categories: sourceFolders, sourceID: source.id,
                                           mediaStorage: mediaStorage, storage: storage, staging: staging,
                                           writes: &writes)
            let currentOriginal = original.hasPrefix("/") ? original : published.appendingPathComponent(original).path
            prepared.stored.sources[index].path = original
            prepared.opened.sources[index].path = currentOriginal
            prepared.paths[source.path] = currentOriginal
            guard let stems = source.stemPaths else { continue }
            var storedStems: [String: String] = [:]
            var openedStems: [String: String] = [:]
            for (part, path) in stems.sorted(by: { $0.key < $1.key }) {
                let access = path.hasPrefix("/") && !path.contains("\0")
                    ? SandboxFileAccess.access(to: URL(fileURLWithPath: path)) : nil
                defer { withExtendedLifetime(access) {} }
                if mediaStorage == .copyInProject && readableAsset(at: access?.url.path ?? path) == nil {
                    #if BEATBLOCKS_MAC_APP_STORE
                    // A Lite save cannot silently drop a Pro project's ungranted stem references.
                    if path.hasPrefix("/"), !path.contains("\0") {
                        storedStems[part] = path
                        openedStems[part] = path
                    }
                    #else
                    prepared.missingStemCount += 1
                    #endif
                    continue
                }
                let stored = try storedAsset(path, categories: [conformedName], sourceID: source.id,
                                             mediaStorage: mediaStorage, storage: storage, staging: staging,
                                             writes: &writes)
                let opened = stored.hasPrefix("/") ? stored : published.appendingPathComponent(stored).path
                storedStems[part] = stored
                openedStems[part] = opened
                prepared.paths[path] = opened
            }
            prepared.stored.sources[index].stemPaths = storedStems.isEmpty ? nil : storedStems
            prepared.opened.sources[index].stemPaths = openedStems.isEmpty ? nil : openedStems
        }
        return prepared
    }

    private static func storedAsset(_ path: String, categories: [String], sourceID: UUID, mediaStorage: SessionMediaStorage,
                                    storage: URL, staging: URL, writes: inout AssetWrites) throws -> String {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw unsafeProjectPath() }
        let access = SandboxFileAccess.access(to: URL(fileURLWithPath: path))
        defer { withExtendedLifetime(access) {} }
        let asset = access.url.resolvingSymlinksInPath().standardizedFileURL
        let managed = managedPath(for: asset, categories: categories, root: storage)
        if mediaStorage == .referenceOriginal {
            #if BEATBLOCKS_MAC_APP_STORE
            return managed ?? access.url.path
            #else
            return managed ?? path
            #endif
        }
        guard let original = readableAsset(at: asset.path) else {
            let name = URL(fileURLWithPath: path).lastPathComponent
            throw SessionIssue(message: "找不到可複製的音檔「\(name)」。請確認原始音檔與分離聲部仍在原位。")
        }
        if let managed { return managed }
        let categoryFolder = storage.appendingPathComponent(conformedName, isDirectory: true)
        let folder = categoryFolder.appendingPathComponent(sourceID.uuidString, isDirectory: true)
        try writes.makeFolder(folder, within: storage)
        let fileExtension = original.pathExtension.isEmpty ? nil : safeName(original.pathExtension)
        let target = uniqueURL(in: folder, name: safeName(original.deletingPathExtension().lastPathComponent), extension: fileExtension)
        try writes.copy(original, to: target, stagedIn: staging)
        return conformedName + "/" + sourceID.uuidString + "/" + target.lastPathComponent
    }

    private static func readableAsset(at path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let asset = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard isRegularFile(asset), FileManager.default.isReadableFile(atPath: asset.path) else { return nil }
        return asset
    }

    private static func openedPath(_ path: String, from categories: [String], inside root: URL) throws -> String {
        guard !path.contains("\0") else { throw unsafeProjectPath() }
        if path.hasPrefix("/") { return path }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2, categories.contains(String(components[0])),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw unsafeProjectPath()
        }
        let target = components.reduce(root) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
        guard contains(target, within: root) else { throw unsafeProjectPath() }
        return target.path
    }

    private static func backupPath(_ path: String, categories: [String], root: URL?,
                                   relativeToProject: Bool) throws -> String {
        guard !path.isEmpty, !path.contains("\0") else { throw unsafeProjectPath() }
        guard let root else {
            guard path.hasPrefix("/") else { throw unsafeProjectPath() }
            return path
        }
        let absolute = try openedPath(path, from: categories, inside: root)
        guard relativeToProject else { return absolute }
        let asset = URL(fileURLWithPath: absolute).resolvingSymlinksInPath().standardizedFileURL
        return managedPath(for: asset, categories: categories, root: root) ?? absolute
    }

    private static func managedPath(for asset: URL, categories: [String], root: URL) -> String? {
        for category in categories {
            let folder = root.appendingPathComponent(category, isDirectory: true)
            guard contains(folder, within: root), contains(asset, within: folder) else { continue }
            let prefix = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            return category + "/" + asset.path.dropFirst(prefix.count)
        }
        return nil
    }

    private static var applicationSupportDirectory: URL {
        let manager = FileManager.default
        let folder = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return folder.resolvingSymlinksInPath().standardizedFileURL
    }

    private static var recoveryDirectory: URL {
        recoveryRoot(in: applicationSupportDirectory).appendingPathComponent(backupsName, isDirectory: true)
    }

    private static func recoveryRoot(in support: URL) -> URL {
        support.appendingPathComponent(BuildEdition.isPro ? "BeatBlocks Studio" : BuildEdition.productName, isDirectory: true)
    }

    private static func hasLayoutMarker(in folder: URL) -> Bool {
        let marker = folder.appendingPathComponent(markerName)
        guard let attrs = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == layoutSignature.count else {
            return false
        }
        return (try? Data(contentsOf: marker)) == layoutSignature
    }

    private static func encode(_ project: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(project)
    }

    private static func nextBackup(in root: URL, name: String) -> URL {
        let base = safeName(name) + "-" + backupTimestamp(Date())
        return uniqueURL(in: root.appendingPathComponent(backupsName), name: base, extension: "beatblocks")
    }

    private static func backupTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }

    private static func uniqueURL(in parent: URL, name: String, extension ext: String?, isDirectory: Bool = false) -> URL {
        var candidate = name
        var suffix = 2
        while true {
            let basename = ext.map { candidate + "." + $0 } ?? candidate
            let target = parent.appendingPathComponent(basename, isDirectory: isDirectory)
            if !itemExists(target) { return target }
            candidate = name + " (\(suffix))"
            suffix += 1
        }
    }

    private static func safeName(_ text: String, byteLimit: Int = 150) -> String {
        let cleaned = text.map { char in
            char.isNewline || char.isASCII && (char.asciiValue ?? 0) < 32 || ["/", "\\", ":"].contains(char)
                ? "_" : char
        }
        var name = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.first == "." { name.removeFirst() }
        while name.utf8.count > byteLimit { name.removeLast() }
        return name.isEmpty ? "未命名" : name
    }

    private static func contains(_ item: URL, within root: URL) -> Bool {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let path = item.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(base + "/")
    }

    private static func itemExists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    private static func unsafeProjectPath() -> SessionIssue {
        SessionIssue(message: "專案資料夾或相對音檔路徑無法安全使用。請確認專案仍保有原本的資料夾結構。")
    }
}
