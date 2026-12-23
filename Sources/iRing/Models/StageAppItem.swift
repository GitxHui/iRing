import AppKit
import Foundation

public struct StageAppItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    /// The app's English name in the English interface, otherwise the name it was added with.
    public var displayName: String {
        L10n.isEnglish ? (AppNames.english(atPath: appPath) ?? storedName) : storedName
    }
    private let storedName: String
    public var appPath: String
    public var pinInIsland: Bool
    public var pinInRing: Bool

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier, appPath, pinInIsland, pinInRing
        case storedName = "displayName"
    }

    public init(
        bundleIdentifier: String,
        displayName: String,
        appPath: String,
        pinInIsland: Bool = true,
        pinInRing: Bool = true
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.storedName = displayName
        self.appPath = appPath
        self.pinInIsland = pinInIsland
        self.pinInRing = pinInRing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        self.storedName = try c.decode(String.self, forKey: .storedName)
        self.appPath = try c.decode(String.self, forKey: .appPath)
        self.pinInIsland = try c.decodeIfPresent(Bool.self, forKey: .pinInIsland) ?? true
        self.pinInRing = try c.decodeIfPresent(Bool.self, forKey: .pinInRing) ?? true
    }

    public var appURL: URL {
        URL(fileURLWithPath: appPath)
    }

    public var existsOnDisk: Bool {
        FileManager.default.fileExists(atPath: appPath)
    }
}

public struct AppRuntimeInfo: Equatable, Sendable {
    public var isRunning: Bool = false
    public var pid: pid_t? = nil
    public var memoryMB: Int = 0
    public var windowTitle: String = ""
    public var badgeLabel: String? = nil
    public var windowCount: Int = 0

    public init(
        isRunning: Bool = false,
        pid: pid_t? = nil,
        memoryMB: Int = 0,
        windowTitle: String = "",
        badgeLabel: String? = nil,
        windowCount: Int = 0
    ) {
        self.isRunning = isRunning
        self.pid = pid
        self.memoryMB = memoryMB
        self.windowTitle = windowTitle
        self.badgeLabel = badgeLabel
        self.windowCount = windowCount
    }
}

/// App names in English, whatever language macOS runs in.
public enum AppNames {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:]

    public static func english(atPath path: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[path] { return cached }
        let name = lookUp(path)
        cache[path] = .some(name)
        return name
    }

    /// The name to show for a running app in the current interface language.
    public static func displayName(of app: NSRunningApplication) -> String? {
        if L10n.isEnglish, let path = app.bundleURL?.path, let name = english(atPath: path) { return name }
        return app.localizedName
    }

    private static func lookUp(_ path: String) -> String? {
        let resources = URL(fileURLWithPath: path).appendingPathComponent("Contents/Resources", isDirectory: true)
        var tables: [[String: Any]] = []
        if let all = plist(resources.appendingPathComponent("InfoPlist.loctable")), let en = all["en"] as? [String: Any] {
            tables.append(en)
        }
        for folder in ["en.lproj", "English.lproj", "en_US.lproj", "en-US.lproj", "en_GB.lproj", "en-GB.lproj"] {
            if let strings = plist(resources.appendingPathComponent("\(folder)/InfoPlist.strings")) { tables.append(strings) }
        }
        if let info = plist(URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")) { tables.append(info) }

        var candidates = tables.flatMap { table in
            ["CFBundleDisplayName", "CFBundleName"].compactMap { table[$0] as? String }
        }
        candidates.append(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        candidates += tables.compactMap { $0["CFBundleExecutable"] as? String }
        return candidates.first { !$0.isEmpty && !containsHan($0) }
    }

    private static func plist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func containsHan(_ text: String) -> Bool {
        text.range(of: "\\p{Han}", options: .regularExpression) != nil
    }
}
