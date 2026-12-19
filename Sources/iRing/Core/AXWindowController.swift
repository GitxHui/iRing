import AppKit
import ApplicationServices
import CoreGraphics

/// Encapsulates macOS Accessibility (`AXUIElement` & `AXObserver`) window control and observation.
public final class AXWindowController {

    public struct ObservedWindowEvent {
        public let pid: pid_t
        public let notification: String
        public let frameQuartz: CGRect?
    }

    private var activeObserver: AXObserver?
    private var observedElement: AXUIElement?
    private var observedPID: pid_t?
    private var onWindowEvent: ((ObservedWindowEvent) -> Void)?

    public init() {}

    deinit {
        stopObserving()
    }

    // MARK: - Trust

    public static func isAccessibilityTrusted(promptIfNeeded: Bool = false) -> Bool {
        // A denied preflight must not trigger synchronous window queries into other apps.
        guard promptIfNeeded else { return AXIsProcessTrusted() }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    // MARK: - macOS Dock Unread Notification Badges (AXStatusLabel)

    public struct DockBadgeSnapshot: Equatable, Sendable {
        public let byBundleID: [String: String]
        public let byAppPath: [String: String]
        public let byTitleLower: [String: String]

        public init(
            byBundleID: [String: String] = [:],
            byAppPath: [String: String] = [:],
            byTitleLower: [String: String] = [:]
        ) {
            self.byBundleID = byBundleID
            self.byAppPath = byAppPath
            self.byTitleLower = byTitleLower
        }

        public func badge(
            forBundleID bundleID: String,
            appURL: URL,
            displayName: String,
            localizedName: String? = nil
        ) -> String? {
            if let hit = byBundleID[bundleID.lowercased()] {
                return hit
            }
            let stdPath = appURL.standardizedFileURL.path
            if let hit = byAppPath[stdPath] {
                return hit
            }
            let realPath = appURL.resolvingSymlinksInPath().standardizedFileURL.path
            if let hit = byAppPath[realPath] {
                return hit
            }
            if let hit = byTitleLower[displayName.lowercased()] {
                return hit
            }
            if let loc = localizedName?.lowercased(), let hit = byTitleLower[loc] {
                return hit
            }
            let fileBase = appURL.deletingPathExtension().lastPathComponent.lowercased()
            return byTitleLower[fileBase]
        }

        public func merged(with other: DockBadgeSnapshot) -> DockBadgeSnapshot {
            DockBadgeSnapshot(
                byBundleID: byBundleID.merging(other.byBundleID) { current, new in current.isEmpty ? new : current },
                byAppPath: byAppPath.merging(other.byAppPath) { current, new in current.isEmpty ? new : current },
                byTitleLower: byTitleLower.merging(other.byTitleLower) { current, new in current.isEmpty ? new : current }
            )
        }
    }

    public static func normalizedBadgeLabel(from raw: Any?) -> String? {
        guard let raw else { return nil }
        if let dict = raw as? [String: Any] {
            return normalizedBadgeLabel(from: dict["label"])
        }
        let str: String
        if let s = raw as? String {
            str = s
        } else if let attr = raw as? NSAttributedString {
            str = attr.string
        } else if let num = raw as? NSNumber {
            if num.doubleValue <= 0 { return nil }
            str = num.stringValue
        } else {
            return nil
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "0" else { return nil }
        return trimmed
    }

    public static func parseLSAppInfoBadges(from output: String) -> [String: String] {
        var result: [String: String] = [:]
        let blocks = output.components(separatedBy: "\n---")
        for block in blocks where !block.isEmpty {
            guard let bid = extractQuotedValue(after: "\"CFBundleIdentifier\"=", in: block)?.lowercased(),
                  !bid.isEmpty
            else { continue }

            var rawLabel: String?
            if let statusRange = block.range(of: "\"StatusLabel\"") {
                let tail = String(block[statusRange.upperBound...])
                if let labelVal = extractQuotedValue(after: "\"label\"=", in: tail) {
                    rawLabel = labelVal
                } else if let directVal = extractQuotedValue(after: "=", in: tail),
                          !tail.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("={") {
                    rawLabel = directVal
                }
            }
            if let badge = normalizedBadgeLabel(from: rawLabel) {
                result[bid] = badge
            }
        }
        return result
    }

    private static func extractQuotedValue(after marker: String, in text: String) -> String? {
        guard let range = text.range(of: marker) else { return nil }
        var idx = range.upperBound
        while idx < text.endIndex && text[idx].isWhitespace {
            idx = text.index(after: idx)
        }
        guard idx < text.endIndex, text[idx] == "\"" else { return nil }
        idx = text.index(after: idx)
        var out = ""
        var escaped = false
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                return out
            } else {
                out.append(ch)
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    public static func readLaunchServicesBadges(forBundleIDs bundleIDs: [String]) -> DockBadgeSnapshot {
        let unique = Array(Set(bundleIDs.filter { !$0.isEmpty })).sorted()
        guard !unique.isEmpty else { return DockBadgeSnapshot() }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        proc.arguments = ["-all", "info", "-only", "CFBundleIdentifier,StatusLabel"] + unique
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return DockBadgeSnapshot()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8), !output.isEmpty else {
            return DockBadgeSnapshot()
        }
        let map = parseLSAppInfoBadges(from: output)
        return DockBadgeSnapshot(byBundleID: map)
    }

    public static func readDockBadges() -> DockBadgeSnapshot {
        var byBundleID: [String: String] = [:]
        var byPath: [String: String] = [:]
        var byTitle: [String: String] = [:]

        guard let dockApp = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else {
            return DockBadgeSnapshot(byBundleID: byBundleID, byAppPath: byPath, byTitleLower: byTitle)
        }

        var runningBundleByPath: [String: String] = [:]
        var runningBundleByTitle: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier?.lowercased() else { continue }
            if let url = app.bundleURL {
                runningBundleByPath[url.standardizedFileURL.path] = bid
                runningBundleByPath[url.resolvingSymlinksInPath().standardizedFileURL.path] = bid
            }
            if let name = app.localizedName?.lowercased(), !name.isEmpty {
                runningBundleByTitle[name] = bid
            }
        }

        let axDock = AXUIElementCreateApplication(dockApp.processIdentifier)
        var dockItems: [AXUIElement] = []
        collectDockBadgeElements(from: axDock, depth: 0, maxDepth: 5, into: &dockItems)

        for item in dockItems {
            var badgeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &badgeRef) == .success,
                  let badge = normalizedBadgeLabel(from: badgeRef)
            else { continue }

            var resolvedBundleID: String?
            var urlRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success,
               let url = urlRef as? URL {
                let std = url.standardizedFileURL.path
                let real = url.resolvingSymlinksInPath().standardizedFileURL.path
                byPath[std] = badge
                byPath[real] = badge
                resolvedBundleID = Bundle(url: url)?.bundleIdentifier?.lowercased()
                    ?? runningBundleByPath[std]
                    ?? runningBundleByPath[real]
            }

            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String, !title.isEmpty {
                let lower = title.lowercased()
                byTitle[lower] = badge
                if resolvedBundleID == nil {
                    resolvedBundleID = runningBundleByTitle[lower]
                }
            }

            if let resolvedBundleID {
                byBundleID[resolvedBundleID] = badge
            }
        }

        return DockBadgeSnapshot(byBundleID: byBundleID, byAppPath: byPath, byTitleLower: byTitle)
    }

    private static func collectDockBadgeElements(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        into results: inout [AXUIElement]
    ) {
        if depth > maxDepth { return }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return }

        for child in children {
            var roleRef: CFTypeRef?
            let hasRole = AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success
            if hasRole, (roleRef as? String) == "AXDockItem" {
                results.append(child)
            } else {
                collectDockBadgeElements(from: child, depth: depth + 1, maxDepth: maxDepth, into: &results)
            }
        }
    }

    // MARK: - Running App Lookup

    public static func runningApp(bundleIdentifier: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleIdentifier && $0.activationPolicy == .regular
        } ?? NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }
    }

    // MARK: - Window Inspection & Control

    // Bound each synchronous request on interactive paths, including the returned window proxies.
    static func applicationElement(for pid: pid_t, timeout: Float = 0.04) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    public static func primaryWindow(for pid: pid_t) -> AXUIElement? {
        let axApp = applicationElement(for: pid)

        // 1. Prefer focused or main window if it looks like a real standard window (and isn't fullscreen/minimized)
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let win = copyElementAttribute(axApp, attr as CFString),
               isCandidateMainWindow(win),
               !isFullScreen(win),
               !isMinimized(win) {
                return win
            }
        }

        // 2. Fallback to the largest standard window in kAXWindowsAttribute, preferring active visible windows
        guard let windows = copyWindows(axApp), !windows.isEmpty else {
            return nil
        }

        let standardCandidates = windows.filter { isCandidateMainWindow($0) }
        if let active = standardCandidates
            .filter({ !isFullScreen($0) && !isMinimized($0) })
            .max(by: { windowArea($0) < windowArea($1) }) {
            return active
        }
        if let nonFullScreen = standardCandidates
            .filter({ !isFullScreen($0) })
            .max(by: { windowArea($0) < windowArea($1) }) {
            return nonFullScreen
        }
        if let largest = standardCandidates.max(by: { windowArea($0) < windowArea($1) }) {
            return largest
        }

        // 3. Final fallback: any visible window with reasonable size
        return windows.first {
            if let frame = frame(of: $0) {
                return frame.width >= 260 && frame.height >= 200
            }
            return false
        } ?? windows.first
    }

    public static func focusedOrMatchingWindow(for pid: pid_t, matchingFrameQuartz expectedFrame: CGRect?) -> AXUIElement? {
        let axApp = applicationElement(for: pid)
        if let focused = copyElementAttribute(axApp, kAXFocusedWindowAttribute as CFString),
           !isMinimized(focused),
           isCandidateMainWindow(focused) {
            if let expectedFrame, let f = frame(of: focused) {
                let score = abs(f.origin.x - expectedFrame.origin.x)
                    + abs(f.origin.y - expectedFrame.origin.y)
                    + abs(f.width - expectedFrame.width)
                    + abs(f.height - expectedFrame.height)
                if score <= 60 {
                    return focused
                }
            } else {
                return focused
            }
        }
        return window(for: pid, matchingFrameQuartz: expectedFrame)
    }

    public static func window(for pid: pid_t, matchingFrameQuartz expectedFrame: CGRect?) -> AXUIElement? {
        guard let expectedFrame else { return primaryWindow(for: pid) }
        let axApp = applicationElement(for: pid)
        guard let windows = copyWindows(axApp), !windows.isEmpty else {
            return primaryWindow(for: pid)
        }
        var bestWin: AXUIElement?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for win in windows where !isMinimized(win) {
            guard let f = frame(of: win), f.width >= 120, f.height >= 120 else { continue }
            let score = abs(f.origin.x - expectedFrame.origin.x)
                + abs(f.origin.y - expectedFrame.origin.y)
                + abs(f.width - expectedFrame.width)
                + abs(f.height - expectedFrame.height)
            if score < bestScore {
                bestScore = score
                bestWin = win
            }
        }
        if let bestWin, bestScore <= 60 {
            return bestWin
        }
        return primaryWindow(for: pid)
    }

    public static func windowTitle(of window: AXUIElement) -> String {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &val) == .success,
           let title = val as? String {
            return title
        }
        return ""
    }

    public static func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
        else { return nil }

        return CGRect(origin: pt, size: sz)
    }

    public static func isMinimized(_ window: AXUIElement) -> Bool {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &val) == .success,
           let b = val as? Bool {
            return b
        }
        return false
    }

    public static func isFullScreen(_ window: AXUIElement) -> Bool {
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &val) == .success,
           let b = val as? Bool {
            return b
        }
        return false
    }

    @discardableResult
    public static func setFullScreen(_ enabled: Bool, of window: AXUIElement) -> Bool {
        if isFullScreen(window) == enabled {
            return true
        }
        if AXUIElementSetAttributeValue(
            window,
            "AXFullScreen" as CFString,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        ) == .success {
            return true
        }
        var btnRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXFullScreenButtonAttribute as CFString, &btnRef) == .success,
           let btn = btnRef,
           CFGetTypeID(btn) == AXUIElementGetTypeID() {
            return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
        }
        return false
    }

    public static func unminimizeIfNeeded(_ window: AXUIElement) {
        if isMinimized(window) {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    /// Set only position (used during 60Hz live dock-drag for minimal overhead).
    @discardableResult
    public static func setPosition(_ origin: CGPoint, of window: AXUIElement) -> Bool {
        var pt = CGPoint(x: round(origin.x), y: round(origin.y))
        guard let axPos = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos) == .success
    }

    /// Set frame with AeroSpace-style `AXEnhancedUserInterface` bypass and safe cross-display transfer.
    @discardableResult
    public static func setFrame(
        _ target: CGRect,
        of window: AXUIElement,
        pid: pid_t? = nil,
        tolerance: CGFloat = 1.5
    ) -> Bool {
        let rounded = target.integral
        let current = frame(of: window)
        if let current = current {
            let sameOrigin = abs(current.origin.x - rounded.origin.x) <= tolerance
                && abs(current.origin.y - rounded.origin.y) <= tolerance
            let sameSize = abs(current.size.width - rounded.size.width) <= tolerance
                && abs(current.size.height - rounded.size.height) <= tolerance
            if sameOrigin && sameSize {
                return true
            }
        }

        // AeroSpace technique: temporarily disable AXEnhancedUserInterface on Chromium/Electron apps
        // so the OS snaps position & size in a single instant frame instead of animating/stuttering.
        var axApp: AXUIElement?
        var wasEnhanced = false
        if let pid = pid {
            let appEl = applicationElement(for: pid)
            var enhancedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, &enhancedRef) == .success,
               let enabled = enhancedRef as? Bool, enabled {
                axApp = appEl
                wasEnhanced = true
                AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            }
        }
        defer {
            if wasEnhanced, let axApp = axApp {
                AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }

        var pt = rounded.origin
        var sz = rounded.size
        guard let axPos = AXValueCreate(.cgPoint, &pt),
              let axSize = AXValueCreate(.cgSize, &sz)
        else { return false }

        let screens = DisplayGeometry.allScreens()
        let srcScreenID = current.flatMap { DisplayGeometry.screen(containingQuartzRect: $0, screens: screens)?.id }
        let dstScreen = DisplayGeometry.screen(containingQuartzRect: rounded, screens: screens)
        let dstScreenID = dstScreen?.id
        let isCrossDisplay = (srcScreenID != nil && dstScreenID != nil && srcScreenID != dstScreenID)

        let posErr: AXError
        let sizeErr: AXError

        if isCrossDisplay, let current = current {
            // Cross-display transfer: shrink first so the window fits cleanly inside BOTH displays,
            // move origin to the target display, then expand to target size.
            var safeSz = CGSize(
                width: max(320, min(current.width, rounded.width) - 4),
                height: max(240, min(current.height, rounded.height) - 4)
            )
            if let axSafeSize = AXValueCreate(.cgSize, &safeSz) {
                _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSafeSize)
            }
            posErr = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
            sizeErr = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)

            // Two-step bounce fallback if macOS clamped the window at the previous monitor's boundary
            if let dstScreen = dstScreen, let midCheck = frame(of: window) {
                let midCenter = CGPoint(x: midCheck.midX, y: midCheck.midY)
                if !dstScreen.frameQuartz.contains(midCenter) {
                    var interiorPt = CGPoint(
                        x: dstScreen.visibleFrameQuartz.minX + 40,
                        y: dstScreen.visibleFrameQuartz.minY + 40
                    )
                    if let axInterior = AXValueCreate(.cgPoint, &interiorPt) {
                        _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axInterior)
                    }
                    _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
                    _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
                }
            }
        } else {
            let movingOriginFirst = current.map { rounded.minX < $0.minX || rounded.minY < $0.minY } ?? true
            if movingOriginFirst {
                posErr = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
                sizeErr = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
            } else {
                sizeErr = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
                posErr = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
            }
        }

        if let after = frame(of: window),
           abs(after.origin.x - rounded.origin.x) > tolerance
            || abs(after.origin.y - rounded.origin.y) > tolerance
            || abs(after.size.width - rounded.size.width) > tolerance
            || abs(after.size.height - rounded.size.height) > tolerance {
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
            _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
        }

        return posErr == .success || sizeErr == .success
    }

    public static func raise(_ window: AXUIElement) {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    /// Activate an application while bringing ONLY the specified window to the front (prevents `.activateAllWindows`
    /// from re-raising an older window on top in multi-window / Electron apps).
    @MainActor
    public static func focusSpecificWindow(_ window: AXUIElement, app: NSRunningApplication) {
        if app.isHidden {
            app.unhide()
        }
        unminimizeIfNeeded(window)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        raise(window)

        let axApp = applicationElement(for: app.processIdentifier)
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSApplication.shared.yieldActivation(to: app)
        app.activate(options: [])

        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        raise(window)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            raise(window)
        }
    }

    @discardableResult
    public static func closeSpecificWindow(_ window: AXUIElement) -> Bool {
        var btnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &btnRef) == .success,
              let btn = btnRef,
              CFGetTypeID(btn) == AXUIElementGetTypeID()
        else { return false }
        return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
    }

    /// Reliably bring a target application and its primary window to the foreground on macOS 14–26.
    @MainActor
    public static func activateApplication(_ app: NSRunningApplication, window: AXUIElement? = nil, appURL: URL? = nil) {
        if app.isHidden {
            app.unhide()
        }
        if let window = window {
            unminimizeIfNeeded(window)
            raise(window)
        }
        let axApp = applicationElement(for: app.processIdentifier)
        let axErr = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

        NSApplication.shared.yieldActivation(to: app)
        let ok = app.activate(options: [.activateAllWindows])

        if (!ok || axErr != .success || !app.isActive), let url = appURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.hidesOthers = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
        }
    }

    /// Find the topmost on-screen CGWindowNumber belonging to `pid` (used for Smart Z-Order ordering).
    public static func topmostWindowNumber(for pid: pid_t) -> Int? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let winNum = info[kCGWindowNumber as String] as? Int
            else { continue }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let w = bounds["Width"] as? Double,
               let h = bounds["Height"] as? Double,
               w >= 120 && h >= 120 {
                return winNum
            }
        }
        return nil
    }

    /// Return Quartz frames for all standard on-screen windows belonging to `pid` across all monitors.
    public static func onScreenWindowFramesQuartz(for pid: pid_t) -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var frames: [CGRect] = []
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let x = bounds["X"] as? Double,
               let y = bounds["Y"] as? Double,
               let w = bounds["Width"] as? Double,
               let h = bounds["Height"] as? Double,
               w >= 120 && h >= 120 {
                frames.append(CGRect(x: x, y: y, width: w, height: h))
            }
        }
        return frames
    }

    /// Single WindowServer query returning the frontmost visible layer-0 window frame (Quartz) per PID.
    public static func allOnScreenPrimaryWindowFramesQuartz() -> [pid_t: CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var framesByPID: [pid_t: CGRect] = [:]
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  framesByPID[ownerPID] == nil,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let x = bounds["X"] as? Double,
               let y = bounds["Y"] as? Double,
               let w = bounds["Width"] as? Double,
               let h = bounds["Height"] as? Double,
               w >= 120 && h >= 120 {
                framesByPID[ownerPID] = CGRect(x: x, y: y, width: w, height: h)
            }
        }
        return framesByPID
    }

    /// Walks front-to-back on-screen windows to find the top real application window under `point` (Quartz).
    /// Returns `nil` when the cursor is over empty desktop / Finder wallpaper.
    public static func windowOwnerAtQuartzPoint(
        _ point: CGPoint,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (pid: pid_t, bundleID: String?, frameQuartz: CGRect)? {
        guard let hit = findTopWindowEntry(atQuartzPoint: point, excludingPID: excludingPID, stopOnOwnProcess: false) else {
            return nil
        }
        return (pid: hit.pid, bundleID: hit.bundleID, frameQuartz: hit.frameQuartz)
    }

    /// Returns the topmost movable third-party application window under `point`, aborting with `nil`
    /// if the cursor directly hits one of iRing's own windows.
    public static func windowEntryAtQuartzPoint(
        _ point: CGPoint
    ) -> (windowNumber: CGWindowID, pid: pid_t, bundleID: String?, frameQuartz: CGRect)? {
        findTopWindowEntry(
            atQuartzPoint: point,
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            stopOnOwnProcess: true
        )
    }

    /// Fast single-window WindowServer frame lookup in Quartz coordinates.
    public static func windowFrameQuartz(forWindowNumber windowNumber: CGWindowID) -> CGRect? {
        guard windowNumber != 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowNumber) as? [[String: Any]],
              let info = list.first,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let x = bounds["X"] as? Double,
              let y = bounds["Y"] as? Double,
              let w = bounds["Width"] as? Double,
              let h = bounds["Height"] as? Double
        else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public struct OnScreenWindowSnapshot: Equatable, Sendable {
        public let windowNumber: CGWindowID
        public let pid: pid_t
        public let layer: Int
        public let frameQuartz: CGRect

        public init(windowNumber: CGWindowID, pid: pid_t, layer: Int, frameQuartz: CGRect) {
            self.windowNumber = windowNumber
            self.pid = pid
            self.layer = layer
            self.frameQuartz = frameQuartz
        }
    }

    public enum ComplementarySlotStatus: Equatable, Sendable {
        case empty
        case pairedHorizontal(partner: OnScreenWindowSnapshot)
        case alreadyOccupied
    }

    public static func resolveUnobstructedSplitPair(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        leftWindowNumber: CGWindowID,
        rightWindowNumber: CGWindowID,
        dividerXQuartz: CGFloat,
        sampleYQuartz: CGFloat,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (left: CGRect, right: CGRect)? {
        let leftProbe = CGPoint(x: dividerXQuartz - 14, y: sampleYQuartz)
        let seamProbe = CGPoint(x: dividerXQuartz, y: sampleYQuartz)
        let rightProbe = CGPoint(x: dividerXQuartz + 14, y: sampleYQuartz)

        var foundLeft: CGRect? = nil
        var foundRight: CGRect? = nil

        for w in frontToBackWindows {
            if w.pid == excludingPID { continue }
            if w.windowNumber == leftWindowNumber {
                guard w.layer == 0 else { continue }
                if foundRight == nil && w.frameQuartz.contains(rightProbe) {
                    return nil
                }
                foundLeft = w.frameQuartz
            } else if w.windowNumber == rightWindowNumber {
                guard w.layer == 0 else { continue }
                if foundLeft == nil && w.frameQuartz.contains(leftProbe) {
                    return nil
                }
                foundRight = w.frameQuartz
            } else if w.layer >= 0 && w.layer <= 10 {
                if foundLeft == nil && (w.frameQuartz.contains(leftProbe) || w.frameQuartz.contains(seamProbe)) {
                    return nil
                }
                if foundRight == nil && (w.frameQuartz.contains(rightProbe) || w.frameQuartz.contains(seamProbe)) {
                    return nil
                }
            }

            if let l = foundLeft, let r = foundRight {
                guard abs(r.minX - l.maxX) <= 24,
                      l.minX < r.minX,
                      l.maxX < r.maxX,
                      sampleYQuartz >= l.minY, sampleYQuartz <= l.maxY,
                      sampleYQuartz >= r.minY, sampleYQuartz <= r.maxY
                else {
                    return nil
                }
                return (left: l, right: r)
            }
        }
        return nil
    }

    public struct DetectedSplitPair {
        public let left: OnScreenWindowSnapshot
        public let right: OnScreenWindowSnapshot
        public let dividerXQuartz: CGFloat
        public let splitRatio: CGFloat
        public let stageMinYQuartz: CGFloat
        public let stageMaxYQuartz: CGFloat
    }

    public struct ComplementaryFillTarget: Equatable, Sendable {
        public let anchor: OnScreenWindowSnapshot
        public let anchorIsLeft: Bool
        public let fillFrameQuartz: CGRect
        public let dividerXQuartz: CGFloat
        public let splitRatio: CGFloat
    }

    public struct DoubleClickFillResolution: Equatable, Sendable {
        public let windowNumber: CGWindowID
        public let pid: pid_t
        public let preSnapFrame: CGRect
        public let target: ComplementaryFillTarget

        public init(
            windowNumber: CGWindowID,
            pid: pid_t,
            preSnapFrame: CGRect,
            target: ComplementaryFillTarget
        ) {
            self.windowNumber = windowNumber
            self.pid = pid
            self.preSnapFrame = preSnapFrame
            self.target = target
        }
    }

    private static func onScreenWindowSnapshots() -> [OnScreenWindowSnapshot] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.systemuiserver",
            "com.apple.notificationcenterui",
            "com.apple.WindowManager",
            "com.iring.mac"
        ]

        var snapshots: [OnScreenWindowSnapshot] = []
        snapshots.reserveCapacity(list.count)
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  layer >= 0 && layer <= 10,
                  let pidVal = info[kCGWindowOwnerPID as String] as? Int32,
                  let windowNum = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            if pidVal == ownPID { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 120 && h >= 120
            else { continue }
            if let bundle = NSRunningApplication(processIdentifier: pidVal)?.bundleIdentifier,
               excludedBundles.contains(bundle) {
                continue
            }
            snapshots.append(
                OnScreenWindowSnapshot(
                    windowNumber: windowNum,
                    pid: pidVal,
                    layer: layer,
                    frameQuartz: CGRect(x: x, y: y, width: w, height: h)
                )
            )
        }
        return snapshots
    }

    public static func visibleSplitPairFramesIfUnobstructed(
        leftWindowNumber: CGWindowID,
        rightWindowNumber: CGWindowID,
        dividerXQuartz: CGFloat,
        sampleYQuartz: CGFloat
    ) -> (left: CGRect, right: CGRect)? {
        guard leftWindowNumber != 0, rightWindowNumber != 0 else { return nil }
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return nil }

        return resolveUnobstructedSplitPair(
            in: snapshots,
            leftWindowNumber: leftWindowNumber,
            rightWindowNumber: rightWindowNumber,
            dividerXQuartz: dividerXQuartz,
            sampleYQuartz: sampleYQuartz
        )
    }

    public static func resolveAdjacentSplitPairAtCursor(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        cursorQuartz: CGPoint,
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> DetectedSplitPair? {
        guard vis.width > 1, vis.height > 1 else { return nil }
        let leftProbe = CGPoint(x: cursorQuartz.x - 24, y: cursorQuartz.y)
        let rightProbe = CGPoint(x: cursorQuartz.x + 24, y: cursorQuartz.y)

        var topLeft: OnScreenWindowSnapshot? = nil
        var topRight: OnScreenWindowSnapshot? = nil

        for w in frontToBackWindows {
            if w.pid == excludingPID { continue }
            if topLeft == nil && w.frameQuartz.contains(leftProbe) {
                topLeft = w
            }
            if topRight == nil && w.frameQuartz.contains(rightProbe) {
                topRight = w
            }
            if topLeft != nil && topRight != nil { break }
        }

        guard let lSnap = topLeft,
              let rSnap = topRight,
              lSnap.layer == 0,
              rSnap.layer == 0,
              lSnap.windowNumber != rSnap.windowNumber
        else { return nil }

        let l = lSnap.frameQuartz
        let r = rSnap.frameQuartz
        guard l.minX < r.minX,
              l.maxX < r.maxX,
              abs(r.minX - l.maxX) <= 24
        else { return nil }

        let seamX = (l.maxX + r.minX) * 0.5
        guard abs(cursorQuartz.x - seamX) <= 18,
              cursorQuartz.y >= l.minY + 16, cursorQuartz.y <= l.maxY - 16,
              cursorQuartz.y >= r.minY + 16, cursorQuartz.y <= r.maxY - 16,
              l.height >= vis.height * 0.78,
              r.height >= vis.height * 0.78,
              abs(l.minY - r.minY) <= 28,
              abs(l.maxY - r.maxY) <= 28,
              abs(l.minX - vis.minX) <= 28,
              abs(r.maxX - vis.maxX) <= 28
        else { return nil }

        let ratio = l.width / max(1, vis.width)
        guard ratio >= 0.20 && ratio <= 0.80 else { return nil }

        guard resolveUnobstructedSplitPair(
            in: frontToBackWindows,
            leftWindowNumber: lSnap.windowNumber,
            rightWindowNumber: rSnap.windowNumber,
            dividerXQuartz: seamX,
            sampleYQuartz: cursorQuartz.y,
            excludingPID: excludingPID
        ) != nil else { return nil }

        return DetectedSplitPair(
            left: lSnap,
            right: rSnap,
            dividerXQuartz: seamX,
            splitRatio: min(0.75, max(0.25, ratio)),
            stageMinYQuartz: min(l.minY, r.minY),
            stageMaxYQuartz: max(l.maxY, r.maxY)
        )
    }

    public static func detectOnScreenAdjacentSplitPair(
        atQuartzPoint cursorQuartz: CGPoint,
        on screen: DisplayGeometry.ScreenInfo
    ) -> DetectedSplitPair? {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return nil }
        return resolveAdjacentSplitPairAtCursor(
            in: snapshots,
            cursorQuartz: cursorQuartz,
            visibleFrameQuartz: screen.visibleFrameQuartz
        )
    }

    public static func resolvePairedPartner(
        forPID pid: pid_t,
        in frontToBackWindows: [OnScreenWindowSnapshot],
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (primary: OnScreenWindowSnapshot, partner: OnScreenWindowSnapshot, isPrimaryLeft: Bool)? {
        guard pid != 0, vis.width > 1, vis.height > 1 else { return nil }

        var primarySnap: OnScreenWindowSnapshot? = nil
        var primaryIsLeft = false

        for w in frontToBackWindows {
            if w.pid == excludingPID { continue }
            guard w.layer == 0, w.pid == pid else { continue }
            let f = w.frameQuartz
            guard f.midX >= vis.minX, f.midX <= vis.maxX,
                  f.midY >= vis.minY, f.midY <= vis.maxY,
                  f.height >= vis.height * 0.78,
                  abs(f.minY - vis.minY) <= 28,
                  f.width >= vis.width * 0.24,
                  f.width <= vis.width * 0.76
            else { continue }

            let isLeft = abs(f.minX - vis.minX) <= 28
            let isRight = abs(f.maxX - vis.maxX) <= 28
            if isLeft || isRight {
                primarySnap = w
                primaryIsLeft = isLeft
                break
            }
        }

        guard let primary = primarySnap else { return nil }
        let pFrame = primary.frameQuartz

        for w in frontToBackWindows {
            if w.pid == excludingPID || w.pid == pid || w.windowNumber == primary.windowNumber { continue }
            guard w.layer == 0 else { continue }
            let f = w.frameQuartz
            guard f.height >= vis.height * 0.78,
                  abs(f.minY - pFrame.minY) <= 28,
                  abs(f.maxY - pFrame.maxY) <= 28
            else { continue }

            if primaryIsLeft {
                guard abs(f.minX - pFrame.maxX) <= 28,
                      abs(f.maxX - vis.maxX) <= 28
                else { continue }
                return (primary: primary, partner: w, isPrimaryLeft: true)
            } else {
                guard abs(pFrame.minX - f.maxX) <= 28,
                      abs(f.minX - vis.minX) <= 28
                else { continue }
                return (primary: primary, partner: w, isPrimaryLeft: false)
            }
        }
        return nil
    }

    public static func detectLivePairedPartner(
        forPID pid: pid_t,
        on screen: DisplayGeometry.ScreenInfo
    ) -> (primary: OnScreenWindowSnapshot, partner: OnScreenWindowSnapshot, isPrimaryLeft: Bool)? {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return nil }
        return resolvePairedPartner(
            forPID: pid,
            in: snapshots,
            visibleFrameQuartz: screen.visibleFrameQuartz
        )
    }

    /// Detects whether a complete multi-pane split (`1/2+1/2`, `2/3+1/3`, `1+2`, or `2x2`)
    /// is already visibly formed on `vis`. Used to avoid overwriting or auto-filling formed splits.
    public static func resolveFormedSplitWindowSnapshots(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        ignoreWindowNumber: CGWindowID = 0
    ) -> [OnScreenWindowSnapshot] {
        guard vis.width > 200, vis.height > 200 else { return [] }

        func isCoveredByAbove(_ target: CGRect, above: [CGRect]) -> Bool {
            let area = max(1, target.width * target.height)
            for rect in above {
                let inter = rect.intersection(target)
                if !inter.isNull && (inter.width * inter.height) / area >= 0.78 {
                    return true
                }
            }
            return false
        }

        var leftFull: [OnScreenWindowSnapshot] = []
        var rightFull: [OnScreenWindowSnapshot] = []
        var topLeft: OnScreenWindowSnapshot? = nil
        var bottomLeft: OnScreenWindowSnapshot? = nil
        var topRight: OnScreenWindowSnapshot? = nil
        var bottomRight: OnScreenWindowSnapshot? = nil
        var windowsAbove: [CGRect] = []
        var foundAnyCandidate = false

        for w in frontToBackWindows {
            if w.pid == excludingPID || w.windowNumber == ignoreWindowNumber { continue }
            guard w.layer == 0 else { continue }
            let f = w.frameQuartz
            guard f.width >= 160, f.height >= 120 else { continue }
            guard f.midX >= vis.minX - 8, f.midX <= vis.maxX + 8,
                  f.midY >= vis.minY - 8, f.midY <= vis.maxY + 8
            else { continue }

            // If an unsnapped full-stage/maximized window sits cleanly on top before any split pane,
            // do not treat buried background splits as currently formed on the desktop.
            if f.width >= vis.width * 0.82 && f.height >= vis.height * 0.75 {
                if !foundAnyCandidate {
                    return []
                }
                break
            }

            if !isCoveredByAbove(f, above: windowsAbove) {
                let isSplitW = f.width >= vis.width * 0.22 && f.width <= vis.width * 0.78
                if isSplitW {
                    let flushLeft = abs(f.minX - vis.minX) <= 36
                    let flushRight = abs(f.maxX - vis.maxX) <= 36
                    let isFullH = f.height >= vis.height * 0.70 && abs(f.minY - vis.minY) <= 36
                    let isQuarterH = f.height >= vis.height * 0.32 && f.height <= vis.height * 0.66

                    if isFullH {
                        if flushLeft {
                            leftFull.append(w)
                            foundAnyCandidate = true
                        } else if flushRight {
                            rightFull.append(w)
                            foundAnyCandidate = true
                        }
                    } else if isQuarterH {
                        let flushTop = abs(f.minY - vis.minY) <= 36
                        let flushBottom = abs(f.maxY - vis.maxY) <= 36
                        if flushRight {
                            if flushTop && topRight == nil { topRight = w; foundAnyCandidate = true }
                            else if flushBottom && bottomRight == nil { bottomRight = w; foundAnyCandidate = true }
                        } else if flushLeft {
                            if flushTop && topLeft == nil { topLeft = w; foundAnyCandidate = true }
                            else if flushBottom && bottomLeft == nil { bottomLeft = w; foundAnyCandidate = true }
                        }
                    }
                }
            }

            windowsAbove.append(f)
        }

        // 1. Horizontal 2-pane split (1/2+1/2, 2/3+1/3, 1/3+2/3, or custom divider)
        for l in leftFull {
            for r in rightFull {
                guard l.windowNumber != r.windowNumber || l.pid != r.pid else { continue }
                let lf = l.frameQuartz
                let rf = r.frameQuartz
                if rf.minX >= lf.maxX - 28 && (lf.width + rf.width) >= vis.width * 0.78 {
                    return [l, r]
                }
            }
        }

        // 2. 1+2 three-pane split
        for l in leftFull {
            if let tr = topRight, let br = bottomRight,
               tr.frameQuartz.minX >= l.frameQuartz.maxX - 28,
               br.frameQuartz.minX >= l.frameQuartz.maxX - 28,
               br.frameQuartz.minY >= tr.frameQuartz.maxY - 28 {
                return [l, tr, br]
            }
        }
        for r in rightFull {
            if let tl = topLeft, let bl = bottomLeft,
               r.frameQuartz.minX >= tl.frameQuartz.maxX - 28,
               r.frameQuartz.minX >= bl.frameQuartz.maxX - 28,
               bl.frameQuartz.minY >= tl.frameQuartz.maxY - 28 {
                return [r, tl, bl]
            }
        }

        // 3. 2x2 four-quarter grid split
        if let tl = topLeft, let bl = bottomLeft, let tr = topRight, let br = bottomRight,
           tr.frameQuartz.minX >= tl.frameQuartz.maxX - 28,
           br.frameQuartz.minX >= bl.frameQuartz.maxX - 28,
           bl.frameQuartz.minY >= tl.frameQuartz.maxY - 28,
           br.frameQuartz.minY >= tr.frameQuartz.maxY - 28 {
            return [tl, bl, tr, br]
        }

        return []
    }

    /// If an app's existing window is stuck in a leftover flush split-pane geometry on `vis`,
    /// returns a comfortable centered floating frame so raising it does not clobber an active split.
    public static func detachedFloatingFrameIfStuckInSplit(
        _ existingFrame: CGRect,
        visibleFrameQuartz vis: CGRect
    ) -> CGRect? {
        guard vis.width > 200, vis.height > 200 else { return nil }
        let isStuckInOldSplitSlot =
            (abs(existingFrame.minX - vis.minX) <= 28 || abs(existingFrame.maxX - vis.maxX) <= 28)
            && existingFrame.width >= vis.width * 0.22
            && existingFrame.width <= vis.width * 0.78
            && (existingFrame.height >= vis.height * 0.70
                || abs(existingFrame.minY - vis.minY) <= 28
                || abs(existingFrame.maxY - vis.maxY) <= 28)
        guard isStuckInOldSplitSlot else { return nil }
        let floatW = min(max(round(vis.width * 0.62), 720), max(360, vis.width - 80))
        let floatH = min(max(round(vis.height * 0.72), 500), max(280, vis.height - 72))
        return CGRect(
            x: round(vis.minX + (vis.width - floatW) * 0.5),
            y: round(vis.minY + (vis.height - floatH) * 0.5),
            width: floatW,
            height: floatH
        )
    }

    public static func detectFormedSplit(
        on screen: DisplayGeometry.ScreenInfo,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        ignoreWindowNumber: CGWindowID = 0
    ) -> [OnScreenWindowSnapshot] {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return [] }
        return resolveFormedSplitWindowSnapshots(
            in: snapshots,
            visibleFrameQuartz: screen.visibleFrameQuartz,
            excludingPID: excludingPID,
            ignoreWindowNumber: ignoreWindowNumber
        )
    }

    public static func resolveOpenComplementarySlot(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        ignoreWindowNumber: CGWindowID = 0,
        targetAppPID: pid_t? = nil,
        coveringWindowFrame: CGRect? = nil
    ) -> ComplementaryFillTarget? {
        guard vis.width > 1, vis.height > 1 else { return nil }
        if !resolveFormedSplitWindowSnapshots(
            in: frontToBackWindows,
            visibleFrameQuartz: vis,
            excludingPID: excludingPID,
            ignoreWindowNumber: ignoreWindowNumber
        ).isEmpty {
            return nil
        }

        var firstLeft: OnScreenWindowSnapshot? = nil
        var firstRight: OnScreenWindowSnapshot? = nil
        var windowsAboveLeft: [CGRect] = []
        var windowsAboveRight: [CGRect] = []
        var firstTopLeft: OnScreenWindowSnapshot? = nil
        var firstBottomLeft: OnScreenWindowSnapshot? = nil
        var firstTopRight: OnScreenWindowSnapshot? = nil
        var firstBottomRight: OnScreenWindowSnapshot? = nil
        var windowsAbove: [CGRect] = []

        for w in frontToBackWindows {
            if w.pid == excludingPID || w.windowNumber == ignoreWindowNumber { continue }
            guard w.layer == 0 else { continue }
            let f = w.frameQuartz
            guard f.midX >= vis.minX, f.midX <= vis.maxX,
                  f.midY >= vis.minY, f.midY <= vis.maxY
            else { continue }

            // A full-width window occludes everything behind it: if no split anchor appeared above it,
            // we are not in a split workspace; if an anchor already appeared above it, stop scanning
            // so buried windows underneath it are never mistaken for an exposed opposite partner.
            if f.width >= vis.width * 0.82 && f.height >= vis.height * 0.75 {
                if firstLeft == nil && firstRight == nil {
                    return nil
                }
                break
            }

            let isSplitW = f.width >= vis.width * 0.24 && f.width <= vis.width * 0.76
            let isFullH = f.height >= vis.height * 0.78 && abs(f.minY - vis.minY) <= 28
            let isHalfH = f.height >= vis.height * 0.35 && f.height <= vis.height * 0.62

            if isSplitW {
                let flushLeft = abs(f.minX - vis.minX) <= 28
                let flushRight = abs(f.maxX - vis.maxX) <= 28

                if isFullH {
                    if flushLeft && firstLeft == nil && firstTopLeft == nil && firstBottomLeft == nil {
                        if let r = firstRight {
                            // Only treat `w` as an already-paired left partner if it does not overlap `r`
                            // (ignoring an old buried 1/2 window underneath a newer 2/3 right window).
                            if f.maxX <= r.frameQuartz.minX + 28 {
                                firstLeft = w
                                windowsAboveLeft = windowsAbove
                            }
                        } else {
                            firstLeft = w
                            windowsAboveLeft = windowsAbove
                        }
                    } else if flushRight && firstRight == nil && firstTopRight == nil && firstBottomRight == nil {
                        if let l = firstLeft {
                            if f.minX >= l.frameQuartz.maxX - 28 {
                                firstRight = w
                                windowsAboveRight = windowsAbove
                            }
                        } else {
                            firstRight = w
                            windowsAboveRight = windowsAbove
                        }
                    }
                } else if isHalfH {
                    let flushTop = abs(f.minY - vis.minY) <= 28
                    let flushBottom = abs(f.maxY - vis.maxY) <= 28
                    if flushRight {
                        if flushTop && firstTopRight == nil { firstTopRight = w }
                        else if flushBottom && firstBottomRight == nil { firstBottomRight = w }
                    } else if flushLeft {
                        if flushTop && firstTopLeft == nil { firstTopLeft = w }
                        else if flushBottom && firstBottomLeft == nil { firstBottomLeft = w }
                    }
                }
            }

            windowsAbove.append(f)

            if firstLeft != nil && firstRight != nil {
                break
            }
            if firstLeft != nil && firstTopRight != nil && firstBottomRight != nil {
                break
            }
            if firstRight != nil && firstTopLeft != nil && firstBottomLeft != nil {
                break
            }
        }

        if let l = firstLeft, let r = firstRight,
           abs(r.frameQuartz.minX - l.frameQuartz.maxX) <= 28 {
            return nil
        }

        let anchor: OnScreenWindowSnapshot
        let anchorIsLeft: Bool
        let anchorAboveWindows: [CGRect]
        if let l = firstLeft, firstRight == nil {
            anchor = l
            anchorIsLeft = true
            anchorAboveWindows = windowsAboveLeft
        } else if let r = firstRight, firstLeft == nil {
            anchor = r
            anchorIsLeft = false
            anchorAboveWindows = windowsAboveRight
        } else {
            return nil
        }

        if let targetAppPID, anchor.pid == targetAppPID {
            return nil
        }

        let anchorArea = max(1, anchor.frameQuartz.width * anchor.frameQuartz.height)
        for aboveFrame in anchorAboveWindows {
            let inter = aboveFrame.intersection(anchor.frameQuartz)
            if !inter.isNull && (inter.width * inter.height) / anchorArea >= 0.80 {
                return nil
            }
        }

        if let cover = coveringWindowFrame {
            let inter = cover.intersection(anchor.frameQuartz)
            if !inter.isNull && (inter.width * inter.height) / anchorArea >= 0.85 {
                return nil
            }
        }

        let fill: CGRect
        let dividerX: CGFloat
        let ratio: CGFloat
        if anchorIsLeft {
            let gapRight = vis.maxX - anchor.frameQuartz.maxX
            let topQuarter = firstTopRight.flatMap {
                $0.frameQuartz.minX >= anchor.frameQuartz.maxX - 28 ? $0 : nil
            }
            let bottomQuarter = firstBottomRight.flatMap {
                $0.frameQuartz.minX >= anchor.frameQuartz.maxX - 28 ? $0 : nil
            }
            if topQuarter != nil && bottomQuarter != nil {
                return nil
            } else if let topQ = topQuarter {
                fill = CGRect(
                    x: anchor.frameQuartz.maxX,
                    y: topQ.frameQuartz.maxY,
                    width: gapRight,
                    height: vis.maxY - topQ.frameQuartz.maxY
                ).integral
                guard fill.height >= vis.height * 0.24 else { return nil }
            } else if let botQ = bottomQuarter {
                fill = CGRect(
                    x: anchor.frameQuartz.maxX,
                    y: vis.minY,
                    width: gapRight,
                    height: botQ.frameQuartz.minY - vis.minY
                ).integral
                guard fill.height >= vis.height * 0.24 else { return nil }
            } else {
                fill = CGRect(
                    x: anchor.frameQuartz.maxX,
                    y: vis.minY,
                    width: gapRight,
                    height: vis.height
                ).integral
            }
            dividerX = anchor.frameQuartz.maxX
            ratio = min(0.75, max(0.25, anchor.frameQuartz.width / max(1, vis.width)))
        } else {
            let gapLeft = anchor.frameQuartz.minX - vis.minX
            let topQuarter = firstTopLeft.flatMap {
                $0.frameQuartz.maxX <= anchor.frameQuartz.minX + 28 ? $0 : nil
            }
            let bottomQuarter = firstBottomLeft.flatMap {
                $0.frameQuartz.maxX <= anchor.frameQuartz.minX + 28 ? $0 : nil
            }
            if topQuarter != nil && bottomQuarter != nil {
                return nil
            } else if let topQ = topQuarter {
                fill = CGRect(
                    x: vis.minX,
                    y: topQ.frameQuartz.maxY,
                    width: gapLeft,
                    height: vis.maxY - topQ.frameQuartz.maxY
                ).integral
                guard fill.height >= vis.height * 0.24 else { return nil }
            } else if let botQ = bottomQuarter {
                fill = CGRect(
                    x: vis.minX,
                    y: vis.minY,
                    width: gapLeft,
                    height: botQ.frameQuartz.minY - vis.minY
                ).integral
                guard fill.height >= vis.height * 0.24 else { return nil }
            } else {
                fill = CGRect(
                    x: vis.minX,
                    y: vis.minY,
                    width: gapLeft,
                    height: vis.height
                ).integral
            }
            dividerX = anchor.frameQuartz.minX
            ratio = min(0.75, max(0.25, gapLeft / max(1, vis.width)))
        }

        guard fill.width >= vis.width * 0.24 else { return nil }

        let fillArea = max(1, fill.width * fill.height)
        for w in frontToBackWindows {
            if w.pid == excludingPID || w.windowNumber == ignoreWindowNumber || w.windowNumber == anchor.windowNumber {
                continue
            }
            guard w.layer == 0 else { continue }
            let wf = w.frameQuartz
            guard wf.midX >= vis.minX, wf.midX <= vis.maxX,
                  wf.midY >= vis.minY, wf.midY <= vis.maxY else { continue }
            if wf.width >= vis.width * 0.82 && wf.height >= vis.height * 0.75 {
                break
            }
            let wArea = max(1, wf.width * wf.height)
            let anchorOverlap = wf.intersection(anchor.frameQuartz)
            if !anchorOverlap.isNull && (anchorOverlap.width * anchorOverlap.height) / wArea > 0.15 {
                continue
            }
            let fillOverlap = wf.intersection(fill)
            if !fillOverlap.isNull && (fillOverlap.width * fillOverlap.height) / fillArea >= 0.60 {
                return nil
            }
        }

        return ComplementaryFillTarget(
            anchor: anchor,
            anchorIsLeft: anchorIsLeft,
            fillFrameQuartz: fill,
            dividerXQuartz: dividerX,
            splitRatio: ratio
        )
    }

    public static func detectOpenComplementarySlot(
        on screen: DisplayGeometry.ScreenInfo,
        targetAppPID: pid_t? = nil
    ) -> ComplementaryFillTarget? {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return nil }
        return resolveOpenComplementarySlot(
            in: snapshots,
            visibleFrameQuartz: screen.visibleFrameQuartz,
            targetAppPID: targetAppPID
        )
    }

    public static func resolveComplementaryFillForDoubleClick(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        clickedWindow: OnScreenWindowSnapshot,
        clickQuartz: CGPoint,
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> ComplementaryFillTarget? {
        guard vis.width > 1, vis.height > 1 else { return nil }
        let c = clickedWindow.frameQuartz
        // Titlebar band check (avoiding top-left traffic light buttons)
        guard clickQuartz.y >= c.minY, clickQuartz.y <= c.minY + 60,
              clickQuartz.x >= c.minX + 70, clickQuartz.x <= c.maxX - 12
        else { return nil }

        // Preserve macOS native double-click zoom if the clicked window is already maximized or docked
        if c.width >= vis.width * 0.85 && c.height >= vis.height * 0.78 {
            return nil
        }
        let clickedFullH = c.height >= vis.height * 0.78 && abs(c.minY - vis.minY) <= 28
        let clickedSplitW = c.width >= vis.width * 0.24 && c.width <= vis.width * 0.76
        if clickedFullH && clickedSplitW && (abs(c.minX - vis.minX) <= 28 || abs(c.maxX - vis.maxX) <= 28) {
            return nil
        }

        return resolveOpenComplementarySlot(
            in: frontToBackWindows,
            visibleFrameQuartz: vis,
            excludingPID: excludingPID,
            ignoreWindowNumber: clickedWindow.windowNumber,
            targetAppPID: nil,
            coveringWindowFrame: c
        )
    }

    private static func isInteractiveToolbarControlAtQuartzPoint(_ point: CGPoint, pid: pid_t) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.025)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitElement) == .success,
              var current = hitElement
        else { return false }

        let interactiveRoles: Set<String> = [
            "AXButton", "AXTextField", "AXComboBox", "AXSearchField",
            "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTabButton", "AXMenuButton"
        ]
        AXUIElementSetMessagingTimeout(current, 0.025)
        for _ in 0..<3 {
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               interactiveRoles.contains(role) {
                return true
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { break }
            current = (parent as! AXUIElement)
            AXUIElementSetMessagingTimeout(current, 0.025)
        }
        return false
    }

    public static func resolveDoubleClickFillFromSnapshots(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        clickQuartz: CGPoint,
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        stopOnOwnProcess: Bool = true,
        isRegularMovableWindow: (OnScreenWindowSnapshot) -> Bool = { _ in true }
    ) -> DoubleClickFillResolution? {
        guard vis.width > 1, vis.height > 1 else { return nil }
        var clicked: OnScreenWindowSnapshot? = nil
        for w in frontToBackWindows {
            if w.pid == excludingPID {
                if stopOnOwnProcess && w.frameQuartz.contains(clickQuartz) {
                    return nil
                }
                continue
            }
            guard w.layer == 0,
                  w.frameQuartz.width >= 120,
                  w.frameQuartz.height >= 120,
                  w.frameQuartz.contains(clickQuartz),
                  isRegularMovableWindow(w)
            else { continue }
            clicked = w
            break
        }
        guard let clicked,
              let target = resolveComplementaryFillForDoubleClick(
                  in: frontToBackWindows,
                  clickedWindow: clicked,
                  clickQuartz: clickQuartz,
                  visibleFrameQuartz: vis,
                  excludingPID: excludingPID
              )
        else { return nil }

        return DoubleClickFillResolution(
            windowNumber: clicked.windowNumber,
            pid: clicked.pid,
            preSnapFrame: clicked.frameQuartz,
            target: target
        )
    }

    public static func detectDoubleClickComplementaryFillAtPoint(
        clickQuartz: CGPoint,
        on screen: DisplayGeometry.ScreenInfo,
        screens: [DisplayGeometry.ScreenInfo]
    ) -> DoubleClickFillResolution? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.systemuiserver",
            "com.apple.notificationcenterui",
            "com.apple.WindowManager",
            "com.iring.mac"
        ]

        var snapshots: [OnScreenWindowSnapshot] = []
        snapshots.reserveCapacity(list.count)
        var bundleByPID: [pid_t: String?] = [:]
        var regularByPID: [pid_t: Bool] = [:]

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let pidVal = info[kCGWindowOwnerPID as String] as? Int32,
                  let windowNum = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double
            else { continue }
            let rect = CGRect(x: x, y: y, width: w, height: h)

            if pidVal == ownPID {
                if snapshots.isEmpty && rect.contains(clickQuartz) {
                    return nil
                }
                continue
            }

            guard layer >= 0 && layer <= 10, w >= 120 && h >= 120 else { continue }
            let cachedBundle: String?
            if let existing = bundleByPID[pidVal] {
                cachedBundle = existing
            } else {
                let app = NSRunningApplication(processIdentifier: pidVal)
                let bid = app?.bundleIdentifier
                bundleByPID[pidVal] = bid
                regularByPID[pidVal] = (app?.activationPolicy == .regular)
                cachedBundle = bid
            }
            if let cachedBundle, excludedBundles.contains(cachedBundle) {
                continue
            }
            snapshots.append(
                OnScreenWindowSnapshot(
                    windowNumber: windowNum,
                    pid: pidVal,
                    layer: layer,
                    frameQuartz: rect
                )
            )
        }

        guard !snapshots.isEmpty else { return nil }
        guard let res = resolveDoubleClickFillFromSnapshots(
            in: snapshots,
            clickQuartz: clickQuartz,
            visibleFrameQuartz: screen.visibleFrameQuartz,
            excludingPID: ownPID,
            stopOnOwnProcess: false,
            isRegularMovableWindow: { w in
                guard regularByPID[w.pid] == true else { return false }
                if let bid = bundleByPID[w.pid] ?? nil, bid == "com.apple.finder" {
                    let matchingScreen = DisplayGeometry.screen(containingQuartzPoint: clickQuartz, screens: screens)
                    if let scr = matchingScreen,
                       w.frameQuartz.width >= scr.frameQuartz.width - 2 && w.frameQuartz.height >= scr.frameQuartz.height - 2 {
                        return false
                    }
                }
                return true
            }
        ) else {
            return nil
        }

        if isInteractiveToolbarControlAtQuartzPoint(clickQuartz, pid: res.pid) {
            return nil
        }
        return res
    }

    public struct FullScreenDoubleClickTarget {
        public let window: AXUIElement
        public let windowNumber: CGWindowID
        public let pid: pid_t
        public let screen: DisplayGeometry.ScreenInfo
    }

    public static func shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint,
        screenFrameQuartz s: CGRect,
        hitElementPID: pid_t?,
        frontmostPID: pid_t,
        ancestorRoles: [String],
        ancestorSubroles: [String]
    ) -> Bool {
        guard s.width > 1, s.height > 1,
              clickQuartz.y >= s.minY, clickQuartz.y <= s.minY + 84,
              clickQuartz.x >= s.minX + 78, clickQuartz.x <= s.maxX - 12
        else { return false }

        if let hitElementPID, hitElementPID != frontmostPID {
            return false
        }

        let blockedRoles: Set<String> = [
            "AXButton", "AXTextField", "AXComboBox", "AXSearchField",
            "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTabButton",
            "AXMenuButton", "AXTabGroup", "AXMenuBar", "AXMenuBarItem",
            "AXMenu", "AXMenuItem", "AXSegmentedControl", "AXSlider", "AXLink"
        ]
        if ancestorRoles.contains(where: { blockedRoles.contains($0) }) {
            return false
        }

        let blockedSubroles: Set<String> = [
            "AXCloseButton", "AXFullScreenButton", "AXMinimizeButton", "AXZoomButton", "AXTabButton"
        ]
        if ancestorSubroles.contains(where: { blockedSubroles.contains($0) }) {
            return false
        }

        return true
    }

    public static func detectDoubleClickFullScreenRestoreAtPoint(
        clickQuartz: CGPoint,
        on screen: DisplayGeometry.ScreenInfo
    ) -> FullScreenDoubleClickTarget? {
        let s = screen.frameQuartz
        guard s.width > 1, s.height > 1,
              clickQuartz.y >= s.minY, clickQuartz.y <= s.minY + 84,
              clickQuartz.x >= s.minX + 78, clickQuartz.x <= s.maxX - 12
        else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.activationPolicy == .regular
        else { return nil }
        let pid = front.processIdentifier
        guard pid != ownPID else { return nil }

        let axApp = applicationElement(for: pid, timeout: 0.03)
        var candidates: [AXUIElement] = []
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let win = copyElementAttribute(axApp, attr as CFString) {
                candidates.append(win)
            }
        }
        if let wins = copyWindows(axApp) {
            candidates.append(contentsOf: wins)
        }

        let expandedScreen = s.insetBy(dx: -40, dy: -40)
        var fsWindow: AXUIElement? = nil
        for win in candidates where isFullScreen(win) {
            if let f = frame(of: win), !expandedScreen.contains(CGPoint(x: f.midX, y: f.midY)) {
                continue
            }
            fsWindow = win
            break
        }
        guard let fsWindow else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.025)
        var hitElement: AXUIElement?
        var hitPID: pid_t? = nil
        var roles: [String] = []
        var subroles: [String] = []

        if AXUIElementCopyElementAtPosition(systemWide, Float(clickQuartz.x), Float(clickQuartz.y), &hitElement) == .success,
           var current = hitElement {
            var rawPID: pid_t = 0
            if AXUIElementGetPid(current, &rawPID) == .success, rawPID != 0 {
                hitPID = rawPID
            }
            AXUIElementSetMessagingTimeout(current, 0.025)
            for _ in 0..<6 {
                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success,
                   let r = roleRef as? String, !r.isEmpty {
                    roles.append(r)
                }
                var subroleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(current, kAXSubroleAttribute as CFString, &subroleRef) == .success,
                   let sr = subroleRef as? String, !sr.isEmpty {
                    subroles.append(sr)
                }
                var parentRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                      let parent = parentRef,
                      CFGetTypeID(parent) == AXUIElementGetTypeID()
                else { break }
                current = (parent as! AXUIElement)
                AXUIElementSetMessagingTimeout(current, 0.025)
            }
        }

        guard shouldAllowFullScreenTitlebarDoubleClick(
            clickQuartz: clickQuartz,
            screenFrameQuartz: s,
            hitElementPID: hitPID,
            frontmostPID: pid,
            ancestorRoles: roles,
            ancestorSubroles: subroles
        ) else { return nil }

        let winNum = topmostWindowNumber(for: pid).map { CGWindowID($0) } ?? 0
        return FullScreenDoubleClickTarget(window: fsWindow, windowNumber: winNum, pid: pid, screen: screen)
    }

    public static func detectComplementaryFillForDoubleClick(
        clickedWindowNumber: CGWindowID,
        clickedPID: pid_t,
        clickedFrameQuartz: CGRect,
        clickQuartz: CGPoint,
        on screen: DisplayGeometry.ScreenInfo
    ) -> ComplementaryFillTarget? {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return nil }
        let clicked = OnScreenWindowSnapshot(
            windowNumber: clickedWindowNumber,
            pid: clickedPID,
            layer: 0,
            frameQuartz: clickedFrameQuartz
        )
        guard let target = resolveComplementaryFillForDoubleClick(
            in: snapshots,
            clickedWindow: clicked,
            clickQuartz: clickQuartz,
            visibleFrameQuartz: screen.visibleFrameQuartz
        ) else {
            return nil
        }
        if isInteractiveToolbarControlAtQuartzPoint(clickQuartz, pid: clickedPID) {
            return nil
        }
        return target
    }

    public static func resolveComplementarySlotStatus(
        in frontToBackWindows: [OnScreenWindowSnapshot],
        primaryWindowNumber: CGWindowID,
        primaryZone: DisplayGeometry.WindowSnapZone,
        primaryFrameQuartz: CGRect,
        compZone: DisplayGeometry.WindowSnapZone,
        compFrameQuartz: CGRect,
        visibleFrameQuartz vis: CGRect,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> ComplementarySlotStatus {
        guard vis.width > 1, vis.height > 1 else { return .empty }
        let isHorizontal = (primaryZone.isLeftSide && compZone.isRightSide)
            || (primaryZone.isRightSide && compZone.isLeftSide)
        let compArea = max(1, compFrameQuartz.width * compFrameQuartz.height)

        var oppositeQuarters: [OnScreenWindowSnapshot] = []
        var compOccludedByFloating = false

        for w in frontToBackWindows {
            if w.pid == excludingPID || w.windowNumber == primaryWindowNumber { continue }
            guard w.layer == 0 else { continue }
            let f = w.frameQuartz
            guard f.midX >= vis.minX, f.midX <= vis.maxX,
                  f.midY >= vis.minY, f.midY <= vis.maxY
            else { continue }

            // Unsnapped full-width window above any split candidate means the complementary side is not an exposed split partner.
            if f.width >= vis.width * 0.82 && f.height >= vis.height * 0.75 {
                return .empty
            }

            if compOccludedByFloating {
                continue
            }

            if isHorizontal {
                let onCompOuterEdge = compZone.isRightSide
                    ? abs(f.maxX - vis.maxX) <= 32
                    : abs(f.minX - vis.minX) <= 32
                let isSplitWidth = f.width >= vis.width * 0.22 && f.width <= vis.width * 0.78
                let isFullSplitHeight = f.height >= vis.height * 0.75 && abs(f.minY - vis.minY) <= 32

                if onCompOuterEdge && isSplitWidth && isFullSplitHeight {
                    return .pairedHorizontal(partner: w)
                }

                // Check stacked quarters (e.g. 1+2 layout: opposite side has top + bottom quarters)
                let isQuarterHeight = f.height >= vis.height * 0.34 && f.height <= vis.height * 0.62
                if onCompOuterEdge && isSplitWidth && isQuarterHeight {
                    oppositeQuarters.append(w)
                    let hasTop = oppositeQuarters.contains { abs($0.frameQuartz.minY - vis.minY) <= 32 }
                    let hasBottom = oppositeQuarters.contains { abs($0.frameQuartz.maxY - vis.maxY) <= 32 }
                    if hasTop && hasBottom {
                        let minY = oppositeQuarters.map(\.frameQuartz.minY).min() ?? vis.minY
                        let maxY = oppositeQuarters.map(\.frameQuartz.maxY).max() ?? vis.maxY
                        if (maxY - minY) >= vis.height * 0.75 {
                            return .alreadyOccupied
                        }
                    }
                    continue
                }
            } else {
                // Quarter snap (compZone is the vertical quarter mate on the same side)
                let inter = f.intersection(compFrameQuartz)
                if !inter.isNull {
                    let interArea = inter.width * inter.height
                    let wArea = max(1, f.width * f.height)
                    if f.width <= vis.width * 0.78 && f.height <= vis.height * 0.72
                        && (interArea / compArea) >= 0.65
                        && (interArea / wArea) >= 0.65 {
                        return .alreadyOccupied
                    }
                    if f.width <= vis.width * 0.78 && f.height >= vis.height * 0.75
                        && (interArea / compArea) >= 0.65 {
                        return .alreadyOccupied
                    }
                }
            }

            let interComp = f.intersection(compFrameQuartz)
            if !interComp.isNull && (interComp.width * interComp.height) / compArea >= 0.65 {
                compOccludedByFloating = true
            }
        }
        return .empty
    }

    public static func detectComplementarySlotStatus(
        primaryWindowNumber: CGWindowID,
        primaryZone: DisplayGeometry.WindowSnapZone,
        primaryFrameQuartz: CGRect,
        compZone: DisplayGeometry.WindowSnapZone,
        compFrameQuartz: CGRect,
        on screen: DisplayGeometry.ScreenInfo
    ) -> ComplementarySlotStatus {
        let snapshots = onScreenWindowSnapshots()
        guard !snapshots.isEmpty else { return .empty }
        return resolveComplementarySlotStatus(
            in: snapshots,
            primaryWindowNumber: primaryWindowNumber,
            primaryZone: primaryZone,
            primaryFrameQuartz: primaryFrameQuartz,
            compZone: compZone,
            compFrameQuartz: compFrameQuartz,
            visibleFrameQuartz: screen.visibleFrameQuartz
        )
    }

    /// Returns window IDs cleanly docked on the opposite side of `screen` relative to `zone` so quarter Snap Assist avoids stealing them.
    public static func oppositeDockedWindowNumbers(
        for zone: DisplayGeometry.WindowSnapZone,
        on screen: DisplayGeometry.ScreenInfo,
        excludingWindowNumber: CGWindowID
    ) -> Set<CGWindowID> {
        guard !zone.isLeftSide && !zone.isRightSide else { return [] }
        let vis = screen.visibleFrameQuartz
        let snapshots = onScreenWindowSnapshots()
        let zoneIsLeft = (zone == .topLeftQuarter || zone == .bottomLeftQuarter)
        var docked: Set<CGWindowID> = []
        for w in snapshots {
            if w.windowNumber == excludingWindowNumber || w.layer != 0 { continue }
            let f = w.frameQuartz
            guard f.midX >= vis.minX, f.midX <= vis.maxX,
                  f.midY >= vis.minY, f.midY <= vis.maxY,
                  f.width >= vis.width * 0.22, f.width <= vis.width * 0.78,
                  f.height >= vis.height * 0.34
            else { continue }
            let onOppositeOuterEdge = zoneIsLeft
                ? abs(f.maxX - vis.maxX) <= 32
                : abs(f.minX - vis.minX) <= 32
            if onOppositeOuterEdge {
                docked.insert(w.windowNumber)
            }
        }
        return docked
    }

    private static func findTopWindowEntry(
        atQuartzPoint point: CGPoint,
        excludingPID: pid_t,
        stopOnOwnProcess: Bool
    ) -> (windowNumber: CGWindowID, pid: pid_t, bundleID: String?, frameQuartz: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let excludedBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.systemuiserver",
            "com.apple.notificationcenterui",
            "com.apple.WindowManager",
            "com.iring.mac"
        ]
        let screens = DisplayGeometry.allScreens()

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidVal = info[kCGWindowOwnerPID as String] as? Int32,
                  let windowNum = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }

            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 120 && h >= 120
            else { continue }

            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard rect.contains(point) else { continue }

            if pidVal == excludingPID {
                if stopOnOwnProcess { return nil }
                continue
            }

            guard let app = NSRunningApplication(processIdentifier: pidVal),
                  app.activationPolicy == .regular
            else { continue }

            let bid = app.bundleIdentifier
            if let bid, excludedBundles.contains(bid) {
                continue
            }
            // Skip Finder's full-screen desktop canvas window when user points at blank desktop
            if bid == "com.apple.finder" {
                let matchingScreen = DisplayGeometry.screen(containingQuartzPoint: point, screens: screens)
                if let scr = matchingScreen, rect.width >= scr.frameQuartz.width - 2 && rect.height >= scr.frameQuartz.height - 2 {
                    continue
                }
            }

            return (windowNumber: windowNum, pid: pidVal, bundleID: bid, frameQuartz: rect)
        }
        return nil
    }

    public struct OpenWindowCandidate: Identifiable, Equatable, Sendable {
        public let windowNumber: CGWindowID
        public let pid: pid_t
        public let bundleID: String
        public let appName: String
        public let windowTitle: String
        public let frameQuartz: CGRect

        public init(
            windowNumber: CGWindowID,
            pid: pid_t,
            bundleID: String,
            appName: String,
            windowTitle: String,
            frameQuartz: CGRect
        ) {
            self.windowNumber = windowNumber
            self.pid = pid
            self.bundleID = bundleID
            self.appName = appName
            self.windowTitle = windowTitle
            self.frameQuartz = frameQuartz
        }

        public var id: String {
            windowNumber != 0 ? "win-\(windowNumber)" : "app-\(pid)-\(bundleID)"
        }
    }

    /// Returns on-screen visible application windows in MRU front-to-back order for Snap Assist pairing,
    /// falling back to hidden or windowless regular running apps when fewer than `maxCount` on-screen candidates exist.
    public static func listSnapAssistCandidates(
        excludingWindowNumber: CGWindowID,
        excludingWindowNumbers: Set<CGWindowID> = [],
        excludingPID: pid_t = 0,
        ignoredBundleIDs: Set<String> = [],
        maxCount: Int = 8
    ) -> [OpenWindowCandidate] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.systemuiserver",
            "com.apple.notificationcenterui",
            "com.apple.WindowManager",
            "com.iring.mac"
        ]
        let screens = DisplayGeometry.allScreens()
        var results: [OpenWindowCandidate] = []
        var perPIDCount: [pid_t: Int] = [:]
        var seenBundleIDs: Set<String> = []
        var seenPIDs: Set<pid_t> = []

        for info in list {
            guard results.count < maxCount else { break }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidVal = info[kCGWindowOwnerPID as String] as? Int32,
                  pidVal != ownPID,
                  pidVal != excludingPID,
                  let windowNum = info[kCGWindowNumber as String] as? CGWindowID,
                  windowNum != excludingWindowNumber,
                  !excludingWindowNumbers.contains(windowNum)
            else { continue }

            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 160 && h >= 120
            else { continue }

            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard let app = NSRunningApplication(processIdentifier: pidVal),
                  app.activationPolicy == .regular
            else { continue }

            let bid = app.bundleIdentifier ?? "pid-\(pidVal)"
            if excludedBundles.contains(bid) || ignoredBundleIDs.contains(bid) { continue }

            if bid == "com.apple.finder" {
                let mid = CGPoint(x: rect.midX, y: rect.midY)
                if let scr = DisplayGeometry.screen(containingQuartzPoint: mid, screens: screens),
                   rect.width >= scr.frameQuartz.width - 2 && rect.height >= scr.frameQuartz.height - 2 {
                    continue
                }
            }

            let usedCount = perPIDCount[pidVal, default: 0]
            guard usedCount == 0, !seenBundleIDs.contains(bid) else { continue }
            perPIDCount[pidVal] = usedCount + 1
            seenBundleIDs.insert(bid)
            seenPIDs.insert(pidVal)

            let appName = app.localizedName ?? (info[kCGWindowOwnerName as String] as? String) ?? bid
            let rawTitle = (info[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let windowTitle = rawTitle.isEmpty ? appName : rawTitle

            results.append(OpenWindowCandidate(
                windowNumber: windowNum,
                pid: pidVal,
                bundleID: bid,
                appName: appName,
                windowTitle: windowTitle,
                frameQuartz: rect
            ))
        }

        if results.count < maxCount {
            for app in NSWorkspace.shared.runningApplications {
                guard results.count < maxCount else { break }
                guard app.activationPolicy == .regular,
                      !app.isTerminated,
                      app.processIdentifier != ownPID,
                      app.processIdentifier != excludingPID,
                      let bid = app.bundleIdentifier,
                      !excludedBundles.contains(bid),
                      !ignoredBundleIDs.contains(bid),
                      !seenBundleIDs.contains(bid),
                      !seenPIDs.contains(app.processIdentifier)
                else { continue }
                seenBundleIDs.insert(bid)
                seenPIDs.insert(app.processIdentifier)
                let appName = app.localizedName ?? bid
                results.append(OpenWindowCandidate(
                    windowNumber: 0,
                    pid: app.processIdentifier,
                    bundleID: bid,
                    appName: appName,
                    windowTitle: appName,
                    frameQuartz: .zero
                ))
            }
        }
        return results
    }

    // MARK: - Multi-Window App Inspection

    public struct InspectedAppWindow {
        public let item: AppWindowItem
        public let axElement: AXUIElement

        public init(item: AppWindowItem, axElement: AXUIElement) {
            self.item = item
            self.axElement = axElement
        }
    }

    public static func visibleStandardWindowCountsByPID() -> [pid_t: Int] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return [:]
        }

        let screens = DisplayGeometry.allScreens()
        var counts: [pid_t: Int] = [:]
        var finderPIDs: Set<pid_t> = []
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.finder" {
            finderPIDs.insert(app.processIdentifier)
        }

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidVal = info[kCGWindowOwnerPID as String] as? Int32
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double,
                  w >= 200 && h >= 140
            else { continue }

            if finderPIDs.contains(pidVal) {
                let rect = CGRect(x: x, y: y, width: w, height: h)
                let mid = CGPoint(x: rect.midX, y: rect.midY)
                if let scr = DisplayGeometry.screen(containingQuartzPoint: mid, screens: screens),
                   rect.width >= scr.frameQuartz.width - 2 && rect.height >= scr.frameQuartz.height - 2 {
                    continue
                }
            }

            counts[pidVal, default: 0] += 1
        }
        return counts
    }

    public static func standardWindowCountViaAX(for pid: pid_t, bundleID: String) -> Int {
        let axApp = applicationElement(for: pid, timeout: 0.03)
        guard let windows = copyWindows(axApp), !windows.isEmpty else {
            return 0
        }
        let screens = DisplayGeometry.allScreens()
        var count = 0
        for win in windows where isInspectableStandardWindow(win, bundleID: bundleID, screens: screens) {
            count += 1
        }
        return count
    }

    public static func listAppWindows(for pid: pid_t, bundleID: String, appName: String) -> [InspectedAppWindow] {
        let axApp = applicationElement(for: pid)
        guard let rawWindows = copyWindows(axApp), !rawWindows.isEmpty else {
            return []
        }

        let screens = DisplayGeometry.allScreens()
        let focusedWin = copyElementAttribute(axApp, kAXFocusedWindowAttribute as CFString)
        let mainWin = copyElementAttribute(axApp, kAXMainWindowAttribute as CFString)
        let isAppFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid

        // Gather on-screen CGWindowList z-order for matching PID
        var cgEntries: [(windowNumber: CGWindowID, frame: CGRect, rank: Int)] = []
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            var rank = 0
            for info in list {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32,
                      ownerPID == pid,
                      let layer = info[kCGWindowLayer as String] as? Int,
                      layer == 0,
                      let winNum = info[kCGWindowNumber as String] as? CGWindowID,
                      let bounds = info[kCGWindowBounds as String] as? [String: Any],
                      let x = bounds["X"] as? Double,
                      let y = bounds["Y"] as? Double,
                      let w = bounds["Width"] as? Double,
                      let h = bounds["Height"] as? Double,
                      w >= 140 && h >= 100
                else { continue }
                if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                    continue
                }
                let rect = CGRect(x: x, y: y, width: w, height: h)
                if bundleID == "com.apple.finder" {
                    let mid = CGPoint(x: rect.midX, y: rect.midY)
                    if let scr = DisplayGeometry.screen(containingQuartzPoint: mid, screens: screens),
                       rect.width >= scr.frameQuartz.width - 2 && rect.height >= scr.frameQuartz.height - 2 {
                        continue
                    }
                }
                cgEntries.append((windowNumber: winNum, frame: rect, rank: rank))
                rank += 1
            }
        }

        struct CandidateRecord {
            let axElement: AXUIElement
            let item: AppWindowItem
            let zOrderRank: Int
        }

        var usedCGIndices = Set<Int>()
        var records: [CandidateRecord] = []

        for (axIdx, win) in rawWindows.enumerated() {
            guard isInspectableStandardWindow(win, bundleID: bundleID, screens: screens) else { continue }
            let minimized = isMinimized(win)
            let fullScreen = isFullScreen(win)
            let frameQuartz = frame(of: win) ?? .zero
            let rawTitle = windowTitle(of: win)

            var matchedWindowNumber: CGWindowID? = nil
            var zRank = Int.max
            if !minimized && !frameQuartz.isEmpty {
                var bestIdx: Int?
                var bestScore = CGFloat.greatestFiniteMagnitude
                for (cgIdx, entry) in cgEntries.enumerated() where !usedCGIndices.contains(cgIdx) {
                    let score = abs(entry.frame.origin.x - frameQuartz.origin.x)
                        + abs(entry.frame.origin.y - frameQuartz.origin.y)
                        + abs(entry.frame.width - frameQuartz.width)
                        + abs(entry.frame.height - frameQuartz.height)
                    if score <= 40 && score < bestScore {
                        bestScore = score
                        bestIdx = cgIdx
                    }
                }
                if let bestIdx {
                    usedCGIndices.insert(bestIdx)
                    matchedWindowNumber = cgEntries[bestIdx].windowNumber
                    zRank = cgEntries[bestIdx].rank
                }
            }

            let isFocusedByAX = (focusedWin != nil && CFEqual(win, focusedWin!))
                || (mainWin != nil && CFEqual(win, mainWin!))
            let isFocused = !minimized && (isFocusedByAX || (isAppFrontmost && zRank == 0))

            let matchedScreen: DisplayGeometry.ScreenInfo? = {
                guard !frameQuartz.isEmpty else { return nil }
                return DisplayGeometry.screen(containingQuartzRect: frameQuartz, screens: screens)
                    ?? DisplayGeometry.screen(containingQuartzPoint: CGPoint(x: frameQuartz.midX, y: frameQuartz.midY), screens: screens)
            }()
            let isSecondary: Bool = {
                guard screens.count > 1, let matchedScreen,
                      let idx = screens.firstIndex(where: { $0.id == matchedScreen.id })
                else { return false }
                return idx > 0
            }()

            let displayTitle = AppWindowInspector.cleanWindowTitle(rawTitle, appName: appName, fallbackIndex: records.count)
            let normalizedRect = AppWindowInspector.normalizedWindowRect(
                frameQuartz: frameQuartz,
                on: matchedScreen,
                isFullScreen: fullScreen
            )
            let statusTag = AppWindowInspector.spatialStatusTag(
                frameQuartz: frameQuartz,
                screen: matchedScreen,
                allScreens: screens,
                isMinimized: minimized,
                isFullScreen: fullScreen,
                isFocused: isFocused
            )
            let stableID = matchedWindowNumber.map { "cg-\($0)" } ?? "ax-\(pid)-\(axIdx)"

            let item = AppWindowItem(
                id: stableID,
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                rawTitle: rawTitle,
                displayTitle: displayTitle,
                subtitleTag: statusTag,
                frameQuartz: frameQuartz,
                normalizedRect: normalizedRect,
                screenID: matchedScreen?.id,
                isSecondaryScreen: isSecondary,
                isMinimized: minimized,
                isFullScreen: fullScreen,
                isFocused: isFocused,
                windowNumber: matchedWindowNumber,
                axIndex: axIdx
            )
            records.append(CandidateRecord(axElement: win, item: item, zOrderRank: zRank))
        }

        records.sort { lhs, rhs in
            if lhs.item.isFocused != rhs.item.isFocused {
                return lhs.item.isFocused && !rhs.item.isFocused
            }
            if lhs.item.isMinimized != rhs.item.isMinimized {
                return !lhs.item.isMinimized && rhs.item.isMinimized
            }
            if lhs.zOrderRank != rhs.zOrderRank {
                return lhs.zOrderRank < rhs.zOrderRank
            }
            return lhs.item.axIndex < rhs.item.axIndex
        }

        let disambiguated = AppWindowInspector.disambiguateTitles(records.map(\.item))
        return zip(records, disambiguated).map { record, updatedItem in
            InspectedAppWindow(item: updatedItem, axElement: record.axElement)
        }
    }

    private static func isInspectableStandardWindow(
        _ window: AXUIElement,
        bundleID: String,
        screens: [DisplayGeometry.ScreenInfo]
    ) -> Bool {
        var roleRef: CFTypeRef?
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subroleRef)

        let role = roleRef as? String ?? ""
        let subrole = subroleRef as? String ?? ""
        guard role == kAXWindowRole as String else { return false }
        if !subrole.isEmpty && subrole != kAXStandardWindowSubrole as String {
            return false
        }

        if isMinimized(window) {
            return true
        }
        guard let f = frame(of: window), f.width >= 200, f.height >= 140 else {
            return false
        }
        if bundleID == "com.apple.finder" {
            let mid = CGPoint(x: f.midX, y: f.midY)
            if let scr = DisplayGeometry.screen(containingQuartzPoint: mid, screens: screens),
               f.width >= scr.frameQuartz.width - 2 && f.height >= scr.frameQuartz.height - 2 {
                return false
            }
        }
        return true
    }

    // MARK: - AXObserver (Bidirectional Sync)

    public func observe(pid: pid_t, window: AXUIElement, handler: @escaping (ObservedWindowEvent) -> Void) {
        stopObserving()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon = refcon else { return }
            let controller = Unmanaged<AXWindowController>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            let currentFrame = AXWindowController.frame(of: element)
            let targetPID = controller.observedPID ?? 0
            DispatchQueue.main.async {
                controller.onWindowEvent?(ObservedWindowEvent(
                    pid: targetPID,
                    notification: notifName,
                    frameQuartz: currentFrame
                ))
            }
        }

        guard AXObserverCreate(pid, callback, &observer) == .success, let obs = observer else {
            return
        }

        self.activeObserver = obs
        self.observedElement = window
        self.observedPID = pid
        self.onWindowEvent = handler

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let notifications = [
            kAXMovedNotification,
            kAXResizedNotification,
            kAXUIElementDestroyedNotification
        ]
        for notif in notifications {
            AXObserverAddNotification(obs, window, notif as CFString, refcon)
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    }

    public func stopObserving() {
        if let obs = activeObserver {
            if let elem = observedElement {
                AXObserverRemoveNotification(obs, elem, kAXMovedNotification as CFString)
                AXObserverRemoveNotification(obs, elem, kAXResizedNotification as CFString)
                AXObserverRemoveNotification(obs, elem, kAXUIElementDestroyedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
        activeObserver = nil
        observedElement = nil
        observedPID = nil
        onWindowEvent = nil
    }

    // MARK: - Private Helpers

    private static func copyElementAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success,
              let unwrapped = val, CFGetTypeID(unwrapped) == AXUIElementGetTypeID()
        else { return nil }
        let window = unwrapped as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.04)
        return window
    }

    private static func copyWindows(_ appElement: AXUIElement) -> [AXUIElement]? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &val) == .success,
              let wins = val as? [AXUIElement]
        else { return nil }
        for window in wins { AXUIElementSetMessagingTimeout(window, 0.04) }
        return wins
    }

    private static func isCandidateMainWindow(_ window: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subroleRef)

        let role = roleRef as? String ?? ""
        let subrole = subroleRef as? String ?? ""
        if role != kAXWindowRole as String {
            return false
        }
        if !subrole.isEmpty && subrole != kAXStandardWindowSubrole as String {
            return false
        }
        if let f = frame(of: window) {
            return f.width >= 300 && f.height >= 200
        }
        return true
    }

    private static func windowArea(_ window: AXUIElement) -> CGFloat {
        guard let f = frame(of: window) else { return 0 }
        return f.width * f.height
    }
}
