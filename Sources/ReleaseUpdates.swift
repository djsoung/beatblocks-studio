import Foundation
import SwiftUI

extension Notification.Name {
    static let beatBlocksCheckForUpdates = Self("BeatBlocks.CheckForUpdates")
}

struct BeatBlocksReleaseVersion: Comparable, CustomStringConvertible, Sendable {
    private let components: [Int]

    init?(_ value: String) {
        let version = value.hasPrefix("v") ? value.dropFirst() : value[...]
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part == "0" || part.first != "0",
                  part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        guard numbers.count == 3 else { return nil }
        components = numbers
    }

    var description: String { components.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

struct BeatBlocksRelease: Sendable {
    let version: BeatBlocksReleaseVersion
    let page: URL
}

enum BeatBlocksReleaseClient {
    static let endpoint = URL(string: "https://api.github.com/repos/djsoung/beatblocks-studio/releases?per_page=20")!

    private struct Payload: Decodable {
        struct Asset: Decodable { let name: String }

        let tag_name: String
        let prerelease: Bool
        let draft: Bool
        let assets: [Asset]

        var matchesEdition: Bool {
            let edition = BuildEdition.isPro ? "pro" : "lite"
            return assets.contains { asset in
                let name = asset.name.lowercased()
                return name.hasSuffix(".dmg")
                    && name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(edition[...])
            }
        }

        var versionTag: String {
            let editionSuffix = BuildEdition.isPro ? "-pro" : "-lite"
            return tag_name.hasSuffix(editionSuffix) ? String(tag_name.dropLast(editionSuffix.count)) : tag_name
        }
    }

    private enum Failure: Error {
        case invalidResponse
        case httpStatus(Int)
        case invalidRelease
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func latest(using session: URLSession? = nil) async throws -> BeatBlocksRelease? {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BeatBlocks-Studio", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await (session ?? Self.session).data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == endpoint else {
            throw Failure.invalidResponse
        }
        guard response.statusCode == 200 else { throw Failure.httpStatus(response.statusCode) }
        guard data.count <= 2_000_000,
              let payloads = try? JSONDecoder().decode([Payload].self, from: data) else {
            throw Failure.invalidRelease
        }
        return payloads.compactMap { payload -> BeatBlocksRelease? in
            guard !payload.draft, !payload.prerelease, payload.matchesEdition,
                  let version = BeatBlocksReleaseVersion(payload.versionTag),
                  let page = URL(string: "https://github.com/djsoung/beatblocks-studio/releases/tag/\(payload.tag_name)")
            else { return nil }
            return BeatBlocksRelease(version: version, page: page)
        }.max { $0.version < $1.version }
    }
}

private enum BeatBlocksUpdateNotice: Identifiable {
    case available(current: BeatBlocksReleaseVersion, latest: BeatBlocksRelease)
    case current(BeatBlocksReleaseVersion)
    case failed

    var id: String {
        switch self {
        case .available(_, let release): return "available-\(release.version)"
        case .current: return "current"
        case .failed: return "failed"
        }
    }
}

@MainActor
private final class BeatBlocksUpdateManager: ObservableObject {
    @Published var notice: BeatBlocksUpdateNotice?

    static let automaticChecksKey = "beatblocks.automaticallyChecksForUpdates"
    private let lastCheckKey = "beatblocks.releaseUpdates.lastCheck"
    private let lastNoticeKey = "beatblocks.releaseUpdates.lastNotice"
    private let interval: TimeInterval = 24 * 60 * 60
    private let preferences = UserDefaults.standard
    private var checkTask: Task<Void, Never>?
    private var manualRequested = false

    private var automaticChecks: Bool {
        preferences.object(forKey: Self.automaticChecksKey) as? Bool ?? true
    }

    func check(manual: Bool = false) {
        if manual { manualRequested = true }
        guard checkTask == nil else { return }
        let now = Date()
        if !manual {
            guard automaticChecks else { return }
            if let lastCheck = preferences.object(forKey: lastCheckKey) as? Date,
               (0..<interval).contains(now.timeIntervalSince(lastCheck)) { return }
        }
        preferences.set(now, forKey: lastCheckKey)

        checkTask = Task {
            defer { checkTask = nil; manualRequested = false }
            do {
                guard let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                      let current = BeatBlocksReleaseVersion(buildVersion) else {
                    if manualRequested { notice = .failed }
                    return
                }
                if let latest = try await BeatBlocksReleaseClient.latest(), latest.version > current {
                    let lastNotice = preferences.string(forKey: lastNoticeKey).flatMap(BeatBlocksReleaseVersion.init)
                    let isNewNotice = lastNotice.map { $0 < latest.version } ?? true
                    if manualRequested || (automaticChecks && isNewNotice) {
                        preferences.set(latest.version.description, forKey: lastNoticeKey)
                        notice = .available(current: current, latest: latest)
                    }
                } else if manualRequested {
                    notice = .current(current)
                }
            } catch {
                if manualRequested { notice = .failed }
            }
        }
    }
}

@MainActor
private struct BeatBlocksReleaseUpdates: ViewModifier {
    @StateObject private var manager = BeatBlocksUpdateManager()
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .task {
                manager.check()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3600)) }
                    catch { break }
                    manager.check()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .beatBlocksCheckForUpdates)) { _ in
                manager.check(manual: true)
            }
            .alert(item: $manager.notice, content: alert)
    }

    private func alert(_ notice: BeatBlocksUpdateNotice) -> Alert {
        switch notice {
        case .available(let current, let latest):
            return Alert(title: Text(AppText.format("有新版 %@", BuildEdition.productName)),
                         message: Text(AppText.format("目前版本 %@，最新版本 %@。", current.description, latest.version.description)),
                         primaryButton: .default(Text("前往下載頁面")) { openURL(latest.page) },
                         secondaryButton: .cancel(Text("稍後")))
        case .current(let version):
            return Alert(title: Text(AppText.label("此版本目前無更新")),
                         message: Text(AppText.format("目前版本 %@。", version.description)),
                         dismissButton: .default(Text("好")))
        case .failed:
            return Alert(title: Text("目前無法檢查更新"),
                         message: Text("請確認網路連線，稍後再試。"),
                         dismissButton: .default(Text("好")))
        }
    }
}

extension View {
    @MainActor
    @ViewBuilder
    func releaseUpdates() -> some View {
        if BuildEdition.isMacAppStore {
            self
        } else {
            modifier(BeatBlocksReleaseUpdates())
        }
    }
}
