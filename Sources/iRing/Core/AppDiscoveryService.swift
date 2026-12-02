import AppKit
import Darwin
import Foundation

public final class AppDiscoveryService {
    private var iconCache: [String: NSImage] = [:]
    private var appItemCache: [String: StageAppItem] = [:]

    public init() {}

    /// Scan all `.app` bundles inside `/Applications` and `~/Applications`.
    public func scanAllInstalledApps() -> [StageAppItem] {
        let searchRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        var items: [StageAppItem] = []
        var seen: Set<String> = []

        for root in searchRoots {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in contents {
                if url.pathExtension == "app" {
                    if let item = appItem(from: url), !seen.contains(item.bundleIdentifier) {
                        items.append(item)
                        seen.insert(item.bundleIdentifier)
                    }
                } else if url.lastPathComponent.hasSuffix(".localized") {
                    // Check PWA subdirectories like Chrome Apps / Edge Apps
                    if let sub = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for subURL in sub where subURL.pathExtension == "app" {
                            if let item = appItem(from: subURL), !seen.contains(item.bundleIdentifier) {
                                items.append(item)
                                seen.insert(item.bundleIdentifier)
                            }
                        }
                    }
                }
            }
        }

        return items.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func appItem(from appURL: URL) -> StageAppItem? {
        let path = appURL.path
        if let cached = appItemCache[path],
           FileManager.default.fileExists(atPath: path) {
            return cached
        }
        guard let bundle = Bundle(url: appURL),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty
        else { return nil }

        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent

        let item = StageAppItem(
            bundleIdentifier: bundleID,
            displayName: displayName,
            appPath: path
        )
        appItemCache[path] = item
        return item
    }

    /// Cached crisp Retina application icon.
    public func icon(for item: StageAppItem) -> NSImage {
        if let cached = iconCache[item.appPath] {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: item.appPath)
        img.size = NSSize(width: 64, height: 64)
        iconCache[item.appPath] = img
        return img
    }

    /// Sample resident/physical memory usage in MB for a PID (including child helper processes if desired).
    public static func memoryUsageMB(for pid: pid_t) -> Int {
        var rusage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
            }
        }
        guard result == 0 else { return 0 }
        let bytes = rusage.ri_phys_footprint
        return Int(bytes / (1024 * 1024))
    }

    // MARK: - macOS System Dock Pinned Apps

    public struct DockPersistentEntry: Equatable, Sendable {
        public let urlString: String?
        public let bundleIdentifier: String?

        public init(urlString: String?, bundleIdentifier: String?) {
            self.urlString = urlString
            self.bundleIdentifier = bundleIdentifier
        }
    }

    /// Parses persistent app entries in exact left-to-right Dock order from raw `com.apple.dock.plist` data.
    public static func parseDockPersistentAppEntries(from plistData: Data) -> [DockPersistentEntry] {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let persistent = root["persistent-apps"] as? [[String: Any]]
        else { return [] }
        return extractDockEntries(from: persistent)
    }

    private static func extractDockEntries(from persistentApps: [[String: Any]]) -> [DockPersistentEntry] {
        var entries: [DockPersistentEntry] = []
        entries.reserveCapacity(persistentApps.count)
        for item in persistentApps {
            guard let tileData = item["tile-data"] as? [String: Any] else { continue }
            let fileData = tileData["file-data"] as? [String: Any]
            let urlString = fileData?["_CFURLString"] as? String
            let bundleID = tileData["bundle-identifier"] as? String
            if (urlString?.isEmpty == false) || (bundleID?.isEmpty == false) {
                entries.append(DockPersistentEntry(urlString: urlString, bundleIdentifier: bundleID))
            }
        }
        return entries
    }

    public struct SystemDockPreferences: Equatable, Sendable {
        public let iconSize: Double
        public let magnificationScale: Double
        public let position: DockEdgePosition
        public let pinnedExpanded: Bool

        public init(
            iconSize: Double,
            magnificationScale: Double,
            position: DockEdgePosition,
            pinnedExpanded: Bool
        ) {
            self.iconSize = iconSize
            self.magnificationScale = magnificationScale
            self.position = position
            self.pinnedExpanded = pinnedExpanded
        }
    }

    /// Parses icon size, magnification, edge orientation, and autohide state from `com.apple.dock.plist` data.
    public static func parseSystemDockPreferences(from plistData: Data) -> SystemDockPreferences? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return extractSystemDockPreferences(from: root)
    }

    private static func extractSystemDockPreferences(from dict: [String: Any]) -> SystemDockPreferences {
        let rawTileSize = (dict["tilesize"] as? NSNumber)?.doubleValue ?? 46.0
        let clampedIconSize = min(64.0, max(28.0, round(rawTileSize)))

        let magEnabled = (dict["magnification"] as? NSNumber)?.boolValue ?? false
        let magScale: Double
        if !magEnabled {
            magScale = 1.0
        } else {
            let rawLarge = (dict["largesize"] as? NSNumber)?.doubleValue ?? (rawTileSize * 1.42)
            if rawLarge > rawTileSize + 1.0 {
                let ratio = rawLarge / max(16.0, rawTileSize)
                magScale = min(1.80, max(1.15, (ratio * 50.0).rounded() / 50.0))
            } else {
                magScale = 1.42
            }
        }

        let position: DockEdgePosition = switch (dict["orientation"] as? String)?.lowercased() {
        case "left": .left
        case "right": .right
        default: .bottom
        }

        let autohide = (dict["autohide"] as? NSNumber)?.boolValue ?? false
        return SystemDockPreferences(
            iconSize: clampedIconSize,
            magnificationScale: magScale,
            position: position,
            pinnedExpanded: !autohide
        )
    }

    public func readSystemDockPreferences(plistURL: URL? = nil) -> SystemDockPreferences? {
        let targetURL = plistURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        if let data = try? Data(contentsOf: targetURL),
           let parsed = Self.parseSystemDockPreferences(from: data) {
            return parsed
        }
        if plistURL == nil,
           let domain = UserDefaults(suiteName: "com.apple.dock")?.persistentDomain(forName: "com.apple.dock") {
            return Self.extractSystemDockPreferences(from: domain)
        }
        return nil
    }

    /// Reads the user's current macOS Dock persistent apps in order (starting optionally with Finder).
    public func scanSystemDockApps(plistURL: URL? = nil, includeFinder: Bool = true) -> [StageAppItem] {
        var excluded: Set<String> = [
            "com.apple.launchpad.launcher",
            "com.apple.apps.launcher",
            "com.iring.mac"
        ]
        if let selfID = Bundle.main.bundleIdentifier, !selfID.isEmpty {
            excluded.insert(selfID)
        }

        var result: [StageAppItem] = []
        var seen: Set<String> = []

        if includeFinder,
           let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder"),
           let finderItem = appItem(from: finderURL),
           !excluded.contains(finderItem.bundleIdentifier) {
            result.append(finderItem)
            seen.insert(finderItem.bundleIdentifier)
        }

        let targetURL = plistURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist")

        let entries: [DockPersistentEntry]
        if let data = try? Data(contentsOf: targetURL) {
            entries = Self.parseDockPersistentAppEntries(from: data)
        } else if plistURL == nil,
                  let persistent = UserDefaults(suiteName: "com.apple.dock")?.array(forKey: "persistent-apps") as? [[String: Any]] {
            entries = Self.extractDockEntries(from: persistent)
        } else {
            entries = []
        }

        for entry in entries {
            var resolvedURL: URL?
            if let raw = entry.urlString,
               let parsed = URL(string: raw),
               parsed.isFileURL,
               FileManager.default.fileExists(atPath: parsed.path) {
                resolvedURL = parsed
            } else if let bid = entry.bundleIdentifier, !bid.isEmpty {
                resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
            }

            guard let appURL = resolvedURL,
                  let item = appItem(from: appURL),
                  !excluded.contains(item.bundleIdentifier),
                  seen.insert(item.bundleIdentifier).inserted
            else { continue }
            result.append(item)
        }

        return result
    }
}
