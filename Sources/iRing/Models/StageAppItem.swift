import AppKit
import Foundation

public struct StageAppItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public var displayName: String
    public var appPath: String
    public var pinInIsland: Bool
    public var pinInRing: Bool

    public init(
        bundleIdentifier: String,
        displayName: String,
        appPath: String,
        pinInIsland: Bool = true,
        pinInRing: Bool = true
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.appPath = appPath
        self.pinInIsland = pinInIsland
        self.pinInRing = pinInRing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        self.displayName = try c.decode(String.self, forKey: .displayName)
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
