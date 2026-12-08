import Foundation

enum SessionPackage {
    private static let markerName = ".beatblocks-project"
    private static let layoutSignature = Data("BeatBlocks project layout 1\n".utf8)
    private static let backupsName = "Backup"
    private static let importedName = "Imported Files"
    private static let conformedName = "Conformed Files"
    private static let mergedName = "Merged Files"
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
        let folder = document.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        if hasLayoutMarker(in: folder) { return folder }
        if folder.lastPathComponent == backupsName {
            let parent = folder.deletingLastPathComponent()
            if hasLayoutMarker(in: parent) { return parent }
        }
        return nil
    }

    static func isBackup(_ document: URL) -> Bool {
        guard let root = projectDirectory(containing: document) else { return false }
        return document.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL != root
    }

    static func mergedDirectory(for document: URL) -> URL? {
        guard let root = projectDirectory(containing: document) else { return nil }
        let path = root.appendingPathComponent(mergedName, isDirectory: true)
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
        let data = try Data(contentsOf: document)
        var project = try JSONDecoder().decode(MusicSession.self, from: data)
        guard let root = projectDirectory(containing: document) else { return project }
        for index in project.sources.indices {
            var source = project.sources[index]
            source.path = try openedPath(source.path, from: importedName, inside: root)
            if let stems = source.stemPaths {
                source.stemPaths = try stems.mapValues { try openedPath($0, from: conformedName, inside: root) }
            }
            project.sources[index] = source
        }
        return project
    }

    static func create(_ project: MusicSession, chosenDocument: URL) throws -> SaveResult {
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
        let prepared = try prepare(project, storage: staging, published: root, staging: staging, writes: &writes)
        try encode(prepared.stored).write(to: staging.appendingPathComponent(filename), options: .atomic)
        try layoutSignature.write(to: staging.appendingPathComponent(markerName), options: .atomic)
        try manager.moveItem(at: staging, to: root)
        return SaveResult(document: root.appendingPathComponent(filename), project: prepared.opened,
                          relocatedPaths: prepared.paths, missingStemCount: prepared.missingStemCount)
    }

    static func update(_ project: MusicSession, document: URL) throws -> SaveResult {
        guard let root = projectDirectory(containing: document) else {
            try encode(project).write(to: document, options: .atomic)
            return SaveResult(document: document, project: project, relocatedPaths: [:])
        }
        let current = document.resolvingSymlinksInPath().standardizedFileURL
        guard !isBackup(document), !isBackup(current), contains(current, within: root), isRegularFile(current) else {
            throw unsafeProjectPath()
        }
        let manager = FileManager.default
        let staging = root.appendingPathComponent(".beatblocks-save-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }

        var writes = AssetWrites()
        do {
            for name in requiredFolders { try writes.makeFolder(root.appendingPathComponent(name), within: root) }
            let prepared = try prepare(project, storage: root, published: root, staging: staging, writes: &writes)
            let backup = nextBackup(in: root, name: current.deletingPathExtension().lastPathComponent)
            try writes.copy(current, to: backup, stagedIn: staging)
            try encode(prepared.stored).write(to: current, options: .atomic)
            return SaveResult(document: current, project: prepared.opened,
                              relocatedPaths: prepared.paths, missingStemCount: prepared.missingStemCount)
        } catch {
            writes.rollBack()
            throw error
        }
    }

    private static func prepare(_ project: MusicSession, storage: URL, published: URL, staging: URL,
                                writes: inout AssetWrites) throws -> PreparedProject {
        var prepared = PreparedProject(stored: project, opened: project)
        for (index, source) in project.sources.enumerated() {
            let original = try archiveAsset(source.path, category: importedName, sourceID: source.id,
                                            storage: storage, staging: staging, writes: &writes)
            let currentOriginal = published.appendingPathComponent(original).path
            prepared.stored.sources[index].path = original
            prepared.opened.sources[index].path = currentOriginal
            prepared.paths[source.path] = currentOriginal
            guard let stems = source.stemPaths else { continue }
            var storedStems: [String: String] = [:]
            var openedStems: [String: String] = [:]
            for (part, path) in stems.sorted(by: { $0.key < $1.key }) {
                guard readableAsset(at: path) != nil else {
                    prepared.missingStemCount += 1
                    continue
                }
                let relative = try archiveAsset(path, category: conformedName, sourceID: source.id,
                                                storage: storage, staging: staging, writes: &writes)
                let opened = published.appendingPathComponent(relative).path
                storedStems[part] = relative
                openedStems[part] = opened
                prepared.paths[path] = opened
            }
            prepared.stored.sources[index].stemPaths = storedStems.isEmpty ? nil : storedStems
            prepared.opened.sources[index].stemPaths = openedStems.isEmpty ? nil : openedStems
        }
        return prepared
    }

    private static func archiveAsset(_ path: String, category: String, sourceID: UUID, storage: URL,
                                     staging: URL, writes: inout AssetWrites) throws -> String {
        guard let original = readableAsset(at: path) else {
            let name = URL(fileURLWithPath: path).lastPathComponent
            throw SessionIssue(message: "找不到可複製的音檔「\(name)」。請確認原始音檔與分離聲部仍在原位。")
        }
        let categoryFolder = storage.appendingPathComponent(category, isDirectory: true)
        let managedPrefix = categoryFolder.resolvingSymlinksInPath().path + "/"
        if original.path.hasPrefix(managedPrefix), contains(original, within: storage) {
            return category + "/" + String(original.path.dropFirst(managedPrefix.count))
        }

        let folder = categoryFolder.appendingPathComponent(sourceID.uuidString, isDirectory: true)
        try writes.makeFolder(folder, within: storage)
        let fileExtension = original.pathExtension.isEmpty ? nil : safeName(original.pathExtension)
        let target = uniqueURL(in: folder, name: safeName(original.deletingPathExtension().lastPathComponent), extension: fileExtension)
        try writes.copy(original, to: target, stagedIn: staging)
        return category + "/" + sourceID.uuidString + "/" + target.lastPathComponent
    }

    private static func readableAsset(at path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let asset = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard isRegularFile(asset), FileManager.default.isReadableFile(atPath: asset.path) else { return nil }
        return asset
    }

    private static func openedPath(_ path: String, from category: String, inside root: URL) throws -> String {
        if path.hasPrefix("/") { return path }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2, components.first == Substring(category),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw unsafeProjectPath()
        }
        let target = components.reduce(root) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
        guard contains(target, within: root) else { throw unsafeProjectPath() }
        return target.path
    }

    private static func hasLayoutMarker(in folder: URL) -> Bool {
        let marker = folder.appendingPathComponent(markerName)
        guard let attrs = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == layoutSignature.count else {
            return false
        }
        return (try? Data(contentsOf: marker)) == layoutSignature
    }

    private static func encode(_ project: MusicSession) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(project)
    }

    private static func nextBackup(in root: URL, name: String) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let base = safeName(name) + "-" + formatter.string(from: Date())
        return uniqueURL(in: root.appendingPathComponent(backupsName), name: base, extension: "beatblocks")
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

    private static func safeName(_ text: String) -> String {
        let cleaned = text.map { char in
            char.isNewline || char.isASCII && (char.asciiValue ?? 0) < 32 || ["/", "\\", ":"].contains(char)
                ? "_" : char
        }
        var name = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.first == "." { name.removeFirst() }
        while name.utf8.count > 150 { name.removeLast() }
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
