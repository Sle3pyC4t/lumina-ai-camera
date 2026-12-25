import Combine
import Foundation
@preconcurrency import UIKit

/// Metadata describing a newer Lumina release published via GitHub Releases / SideStore AltSource feed.
public struct AvailableAppUpdate: Equatable, Sendable {
    public let version: String
    public let buildVersion: String
    public let releaseNotes: String
    public let downloadURL: URL?
    public let publishedDate: String?
    public let sizeBytes: Int?

    public init(
        version: String,
        buildVersion: String,
        releaseNotes: String,
        downloadURL: URL? = nil,
        publishedDate: String? = nil,
        sizeBytes: Int? = nil
    ) {
        self.version = version
        self.buildVersion = buildVersion
        self.releaseNotes = releaseNotes
        self.downloadURL = downloadURL
        self.publishedDate = publishedDate
        self.sizeBytes = sizeBytes
    }
}

/// Zero-dollar SideStore one-tap update checker backed by GitHub Releases (`sidestore-source.json`).
///
/// Cold-start safe: never blocks app launch; runs silently in the background and degrades quietly when offline.
@MainActor
public final class AppUpdateChecker: ObservableObject {

    public static let sourceFeedURLString =
        "https://github.com/Sle3pyC4t/lumina-ai-camera/releases/latest/download/sidestore-source.json"

    public static let sideStoreDeepLinkString =
        "sidestore://source?url=https%3A%2F%2Fgithub.com%2FSle3pyC4t%2Flumina-ai-camera%2Freleases%2Flatest%2Fdownload%2Fsidestore-source.json"

    public static let releasesPageURLString =
        "https://github.com/Sle3pyC4t/lumina-ai-camera/releases/latest"

    @Published public private(set) var availableUpdate: AvailableAppUpdate?
    @Published public private(set) var isChecking: Bool = false
    @Published public private(set) var lastCheckMessage: String?

    public let currentVersion: String
    public let currentBuild: String

    public var currentVersionDisplay: String {
        "v\(currentVersion) (\(currentBuild))"
    }

    private let session: URLSession

    public init(bundle: Bundle = .main, session: URLSession = .shared) {
        self.currentVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.2.0"
        self.currentBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "22"
        self.session = session
    }

    /// Checks the public SideStore JSON feed for a newer build.
    /// - Parameter silent: When `true`, network/offline failures stay silent and do not pollute `lastCheckMessage`.
    public func checkForUpdates(silent: Bool = true) async {
        guard !isChecking else { return }
        guard let url = URL(string: Self.sourceFeedURLString) else { return }

        isChecking = true
        if !silent {
            lastCheckMessage = nil
        }
        defer { isChecking = false }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = silent ? 8.0 : 12.0

        do {
            let (data, response) = try await Self.fetch(request, using: session)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                if !silent {
                    lastCheckMessage = "暂无法获取更新信息，请稍后重试"
                }
                return
            }

            let feed = try JSONDecoder().decode(SideStoreFeedPayload.self, from: data)
            guard let app = feed.apps.first(where: { $0.bundleIdentifier == "com.lumina.camera" }) ?? feed.apps.first,
                  let latest = app.versions.first else {
                if !silent {
                    lastCheckMessage = "已是最新版本 \(currentVersionDisplay)"
                }
                return
            }

            let latestBuild = latest.buildVersion ?? "0"
            if Self.isRemoteNewer(
                remoteVersion: latest.version,
                remoteBuild: latestBuild,
                localVersion: currentVersion,
                localBuild: currentBuild
            ) {
                availableUpdate = AvailableAppUpdate(
                    version: latest.version,
                    buildVersion: latestBuild,
                    releaseNotes: latest.localizedDescription ?? "包含体验优化与问题修复",
                    downloadURL: latest.downloadURL.flatMap { URL(string: $0) },
                    publishedDate: latest.date,
                    sizeBytes: latest.size
                )
                lastCheckMessage = "发现新版本 v\(latest.version)"
            } else {
                availableUpdate = nil
                if !silent {
                    lastCheckMessage = "已是最新版本 \(currentVersionDisplay)"
                }
            }
        } catch {
            if !silent {
                lastCheckMessage = "网络连接失败，请检查网络后重试"
            }
        }
    }

    /// Opens SideStore directly to Lumina's live source feed for one-tap update/install;
    /// falls back cleanly to the GitHub Releases page when SideStore is not installed yet.
    public func openSideStoreUpdate() {
        let app = UIApplication.shared
        if let sideStoreURL = URL(string: Self.sideStoreDeepLinkString), app.canOpenURL(sideStoreURL) {
            app.open(sideStoreURL, options: [:], completionHandler: nil)
            return
        }
        if let fallbackURL = URL(string: Self.releasesPageURLString) {
            app.open(fallbackURL, options: [:], completionHandler: nil)
        }
    }

    /// Semantic version comparator (numeric segments first, numeric buildVersion tiebreaker when equal).
    public nonisolated static func isRemoteNewer(
        remoteVersion: String,
        remoteBuild: String,
        localVersion: String,
        localBuild: String
    ) -> Bool {
        let rParts = parseNumericSegments(remoteVersion)
        let lParts = parseNumericSegments(localVersion)
        let count = max(rParts.count, lParts.count)
        for index in 0..<count {
            let r = index < rParts.count ? rParts[index] : 0
            let l = index < lParts.count ? lParts[index] : 0
            if r != l {
                return r > l
            }
        }
        let rBuild = Int(remoteBuild.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let lBuild = Int(localBuild.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return rBuild > lBuild
    }

    private nonisolated static func fetch(
        _ request: URLRequest,
        using session: URLSession
    ) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    private nonisolated static func parseNumericSegments(_ version: String) -> [Int] {
        let cleaned = version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "v", with: "", options: [.anchored, .caseInsensitive])
        return cleaned.split(separator: ".").map { segment in
            let digits = segment.prefix(while: { $0.isNumber })
            return Int(digits) ?? 0
        }
    }
}

// MARK: - AltSource / SideStore Wire Schema

private struct SideStoreFeedPayload: Decodable, Sendable {
    let apps: [SideStoreAppEntry]
}

private struct SideStoreAppEntry: Decodable, Sendable {
    let bundleIdentifier: String
    let versions: [SideStoreVersionEntry]
}

private struct SideStoreVersionEntry: Decodable, Sendable {
    let version: String
    let buildVersion: String?
    let date: String?
    let localizedDescription: String?
    let downloadURL: String?
    let size: Int?
}
