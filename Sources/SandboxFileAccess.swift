import Foundation

/// App-scoped bookmarks belong to this installation, not to portable Session files.
enum SandboxFileAccess {
    final class Access: @unchecked Sendable {
        let url: URL
        private let scopeURL: URL
        fileprivate let started: Bool

        fileprivate init(url: URL, scopeURL: URL? = nil) {
            self.url = url
            self.scopeURL = scopeURL ?? url
            #if BEATBLOCKS_MAC_APP_STORE
            started = self.scopeURL.startAccessingSecurityScopedResource()
            #else
            started = false
            #endif
        }

        deinit {
            #if BEATBLOCKS_MAC_APP_STORE
            if started { scopeURL.stopAccessingSecurityScopedResource() }
            #endif
        }
    }

    #if BEATBLOCKS_MAC_APP_STORE
    private static let bookmarksKey = "beatblocks.scopedFileBookmarks"
    private static let lock = NSLock()

    private static func bookmarks() -> [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        return UserDefaults.standard.dictionary(forKey: bookmarksKey) as? [String: Data] ?? [:]
    }

    private static func store(_ data: Data, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        var saved = UserDefaults.standard.dictionary(forKey: bookmarksKey) as? [String: Data] ?? [:]
        saved[key] = data
        UserDefaults.standard.set(saved, forKey: bookmarksKey)
    }

    private static func key(_ url: URL, writable: Bool) -> String {
        (writable ? "write:" : "read:") + url.standardizedFileURL.path
    }

    private static func makeBookmark(for url: URL, writable: Bool) -> Data? {
        var options: URL.BookmarkCreationOptions = [.withSecurityScope]
        if !writable { options.insert(.securityScopeAllowOnlyReadAccess) }
        return try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func storedAccess(to url: URL, writable: Bool) -> Access? {
        guard url.isFileURL else { return nil }
        let stored = bookmarks()
        let components = url.standardizedFileURL.pathComponents
        guard !stored.isEmpty, components.first == "/" else { return nil }
        for length in stride(from: components.count, through: 1, by: -1) {
            let path = "/" + components[1..<length].joined(separator: "/")
            let ancestor = URL(fileURLWithPath: path)
            let candidates = writable ? [key(ancestor, writable: true)]
                : [key(ancestor, writable: false), key(ancestor, writable: true)]
            for candidate in candidates {
                guard let data = stored[candidate] else { continue }
                var stale = false
                guard let resolved = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                              relativeTo: nil, bookmarkDataIsStale: &stale),
                      resolved.isFileURL else { continue }
                let target = components.dropFirst(length).reduce(resolved) { $0.appendingPathComponent($1) }
                let access = Access(url: target, scopeURL: resolved)
                guard access.started else { continue }
                if stale, let renewed = makeBookmark(for: resolved, writable: candidate.hasPrefix("write:")) {
                    store(renewed, for: candidate)
                    store(renewed, for: key(resolved, writable: candidate.hasPrefix("write:")))
                }
                return access
            }
        }
        return nil
    }
    #endif

    static func selected(_ url: URL, writable: Bool = false) -> Access {
        let access = Access(url: url)
        #if BEATBLOCKS_MAC_APP_STORE
        if url.isFileURL, let data = makeBookmark(for: url, writable: writable) {
            store(data, for: key(url, writable: writable))
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL
            if canonical.path != url.standardizedFileURL.path {
                store(data, for: key(canonical, writable: writable))
            }
        }
        #endif
        return access
    }

    static func access(to url: URL, writable: Bool = false) -> Access {
        #if BEATBLOCKS_MAC_APP_STORE
        if let access = storedAccess(to: url, writable: writable) { return access }
        #endif
        return Access(url: url)
    }
}
