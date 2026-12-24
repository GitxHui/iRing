import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return base
        }
        return "\(base)-\(prerelease.joined(separator: "."))"
    }

    public init?(_ raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return nil }

        // Strip optional SemVer build metadata (+...)
        let withoutBuild = cleaned.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? cleaned
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreString = String(parts[0])

        let coreSegments = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard coreSegments.count == 2 || coreSegments.count == 3 else { return nil }
        guard let maj = Int(coreSegments[0]), maj >= 0,
              let min = Int(coreSegments[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if coreSegments.count == 3 {
            guard let parsedPatch = Int(coreSegments[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }

        let pre: [String]
        if parts.count == 2 {
            let preString = String(parts[1])
            let segs = preString.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !segs.isEmpty, !segs.contains(where: \.isEmpty) else { return nil }
            pre = segs
        } else {
            pre = []
        }

        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = pre
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty {
            return !lhs.prerelease.isEmpty
        }
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
            return false
        }

        for (lSeg, rSeg) in zip(lhs.prerelease, rhs.prerelease) {
            if lSeg == rSeg { continue }
            let lNum = Int(lSeg)
            let rNum = Int(rSeg)
            switch (lNum, rNum) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                // Numeric identifiers always have lower precedence than non-numeric identifiers
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lSeg < rSeg
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

public struct AvailableRelease: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let displayVersion: String
    public let releasePageURL: URL
    public let downloadURL: URL
    public let isPrerelease: Bool
    public let publishedAt: String?
    public let notesSummary: String

    public init(
        tagName: String,
        version: SemanticVersion,
        releasePageURL: URL,
        downloadURL: URL,
        isPrerelease: Bool,
        publishedAt: String?,
        notesSummary: String
    ) {
        self.tagName = tagName
        self.version = version
        self.displayVersion = version.description
        self.releasePageURL = releasePageURL
        self.downloadURL = downloadURL
        self.isPrerelease = isPrerelease
        self.publishedAt = publishedAt
        self.notesSummary = notesSummary
    }
}

public enum UpdateCheckStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(Date)
    case updateAvailable(AvailableRelease)
    case failed(String)
}

public enum AppUpdateCheckError: LocalizedError, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return L10n.t("服务器返回格式异常", "Unexpected server response")
        case .rateLimited:
            return L10n.t("请求过于频繁，请稍后再试", "GitHub rate limit reached")
        case .httpStatus(let code):
            return L10n.t("网络错误（\(code)）", "Network error (\(code))")
        }
    }
}

public enum AppUpdateChecker {
    public static let releasesEndpointURL = URL(string: "https://api.github.com/repos/GitxHui/iRing/releases?per_page=10")!

    public static var currentAppVersion: String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "0.1.0-beta.11" : trimmed
    }

    public static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private struct GitHubAssetDTO: Decodable {
        let name: String
        let browser_download_url: String
    }

    private struct GitHubReleaseDTO: Decodable {
        let tag_name: String
        let html_url: String
        let draft: Bool
        let prerelease: Bool
        let published_at: String?
        let body: String?
        let assets: [GitHubAssetDTO]?
    }

    public static func parseLatestUpdate(
        from data: Data,
        currentVersion: String,
        includePrereleases: Bool? = nil,
        preferredArch: String = currentArchitecture
    ) -> AvailableRelease? {
        guard let current = SemanticVersion(currentVersion),
              let releases = try? JSONDecoder().decode([GitHubReleaseDTO].self, from: data)
        else {
            return nil
        }

        let allowPrerelease = includePrereleases ?? current.isPrerelease
        let archNeedle = preferredArch.lowercased()

        var best: AvailableRelease?
        for release in releases {
            guard !release.draft,
                  let version = SemanticVersion(release.tag_name),
                  let pageURL = URL(string: release.html_url)
            else { continue }

            let isPre = release.prerelease || version.isPrerelease
            if !allowPrerelease && isPre { continue }
            guard version > current else { continue }

            if let existing = best, version <= existing.version {
                continue
            }

            let assets = release.assets ?? []
            let dmgArch = assets.first {
                let n = $0.name.lowercased()
                return n.hasSuffix(".dmg") && n.contains(archNeedle)
            }
            let dmgAny = assets.first { $0.name.lowercased().hasSuffix(".dmg") }
            let zipArch = assets.first {
                let n = $0.name.lowercased()
                return n.hasSuffix(".zip") && n.contains(archNeedle)
            }
            let zipAny = assets.first { $0.name.lowercased().hasSuffix(".zip") }

            let chosenAsset = dmgArch ?? dmgAny ?? zipArch ?? zipAny
            let downloadURL = chosenAsset.flatMap { URL(string: $0.browser_download_url) } ?? pageURL

            best = AvailableRelease(
                tagName: release.tag_name,
                version: version,
                releasePageURL: pageURL,
                downloadURL: downloadURL,
                isPrerelease: isPre,
                publishedAt: release.published_at,
                notesSummary: summarizeReleaseNotes(release.body)
            )
        }

        return best
    }

    public static func fetchLatestUpdate(
        currentVersion: String = currentAppVersion,
        includePrereleases: Bool? = nil,
        preferredArch: String = currentArchitecture,
        session: URLSession = .shared
    ) async throws -> AvailableRelease? {
        var request = URLRequest(url: releasesEndpointURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("iRing/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateCheckError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 403 || http.statusCode == 429 {
                throw AppUpdateCheckError.rateLimited
            }
            throw AppUpdateCheckError.httpStatus(http.statusCode)
        }

        return parseLatestUpdate(
            from: data,
            currentVersion: currentVersion,
            includePrereleases: includePrereleases,
            preferredArch: preferredArch
        )
    }

    private static func summarizeReleaseNotes(_ body: String?) -> String {
        guard let body, !body.isEmpty else { return "" }
        let lines = body.components(separatedBy: .newlines)
        var inCodeBlock = false
        for rawLine in lines {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock || line.isEmpty || line.hasPrefix("#") || line.hasPrefix("---") {
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }
            if line.count > 120 {
                return String(line.prefix(117)) + "..."
            }
            return line
        }
        return ""
    }
}
