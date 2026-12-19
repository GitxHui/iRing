import CoreGraphics
import Foundation

public struct DiagnosticEvent: Equatable, Sendable {
    public let timestamp: Date
    public let category: String
    public let detail: String

    public init(timestamp: Date = Date(), category: String, detail: String) {
        self.timestamp = timestamp
        self.category = category
        self.detail = detail
    }
}

public struct DiagnosticSnapshot: Equatable, Sendable {
    public let appVersion: String
    public let macOSVersion: String
    public let isAccessibilityTrusted: Bool
    public let isSecureEventInputActive: Bool
    public let isLoopEventTapActive: Bool
    public let isSnapEventTapActive: Bool
    public let dockShape: DockShapeMode
    public let cursorIslandEnabled: Bool
    public let excludedAppsCount: Int
    public let screenSummaries: [String]
    public let recentEvents: [DiagnosticEvent]

    public init(
        appVersion: String,
        macOSVersion: String,
        isAccessibilityTrusted: Bool,
        isSecureEventInputActive: Bool = false,
        isLoopEventTapActive: Bool,
        isSnapEventTapActive: Bool,
        dockShape: DockShapeMode,
        cursorIslandEnabled: Bool,
        excludedAppsCount: Int,
        screenSummaries: [String],
        recentEvents: [DiagnosticEvent]
    ) {
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isSecureEventInputActive = isSecureEventInputActive
        self.isLoopEventTapActive = isLoopEventTapActive
        self.isSnapEventTapActive = isSnapEventTapActive
        self.dockShape = dockShape
        self.cursorIslandEnabled = cursorIslandEnabled
        self.excludedAppsCount = excludedAppsCount
        self.screenSummaries = screenSummaries
        self.recentEvents = recentEvents
    }
}

public enum DiagnosticReportBuilder {
    public static func summarizeScreens(_ screens: [DisplayGeometry.ScreenInfo]) -> [String] {
        screens.enumerated().map { idx, scr in
            let w = Int(scr.frameQuartz.width)
            let h = Int(scr.frameQuartz.height)
            let x = Int(scr.frameQuartz.minX)
            let y = Int(scr.frameQuartz.minY)
            return "Display \(idx + 1): \(w)x\(h) origin=(\(x),\(y))"
        }
    }

    public static func buildPlainText(from snapshot: DiagnosticSnapshot) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"

        var lines: [String] = [
            "iRing Diagnostics",
            "App Version: \(snapshot.appVersion)",
            "macOS: \(snapshot.macOSVersion)",
            "Accessibility: \(snapshot.isAccessibilityTrusted ? "OK" : "Missing")",
            "Secure Event Input: \(snapshot.isSecureEventInputActive ? "Active (Modifier-hold paused by macOS)" : "Inactive")",
            "Loop Event Tap: \(snapshot.isLoopEventTapActive ? "Active" : "Inactive")",
            "Snap Event Tap: \(snapshot.isSnapEventTapActive ? "Active" : "Inactive")",
            "Edge Island: \(snapshot.dockShape == .dynamicIsland ? "On" : "Off")",
            "Cursor Island: \(snapshot.cursorIslandEnabled ? "On" : "Off")",
            "Disabled Apps Count: \(snapshot.excludedAppsCount)"
        ]

        if snapshot.screenSummaries.isEmpty {
            lines.append("Displays: None")
        } else {
            lines.append("Displays:")
            for s in snapshot.screenSummaries {
                lines.append("  - \(s)")
            }
        }

        if snapshot.recentEvents.isEmpty {
            lines.append("Recent Events: None")
        } else {
            lines.append("Recent Events:")
            for ev in snapshot.recentEvents {
                lines.append("  - \(formatter.string(from: ev.timestamp)) [\(ev.category)] \(ev.detail)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
