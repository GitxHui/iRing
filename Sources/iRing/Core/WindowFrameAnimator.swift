import AppKit
import ApplicationServices
import Foundation

/// Smoothly interpolates `AXUIElement` window frames on the main thread (Rectangle / Loop style)
/// with per-PID cancellation and Electron / Chromium `AXEnhancedUserInterface` mitigation.
@MainActor
public final class WindowFrameAnimator {
    private struct ActiveAnimation {
        let timer: DispatchSourceTimer
        let pid: pid_t
        let restoredEnhancedUI: Bool
        let completion: ((Bool) -> Void)?
    }

    private var activeAnimations: [pid_t: ActiveAnimation] = [:]

    public init() {}

    /// Cubic ease-out frame interpolation between `start` and `end`.
    nonisolated public static func interpolatedFrame(from start: CGRect, to end: CGRect, progress rawProgress: Double) -> CGRect {
        let t = min(1.0, max(0.0, rawProgress))
        let eased = 1.0 - pow(1.0 - t, 3.0)
        return CGRect(
            x: start.origin.x + (end.origin.x - start.origin.x) * eased,
            y: start.origin.y + (end.origin.y - start.origin.y) * eased,
            width: start.size.width + (end.size.width - start.size.width) * eased,
            height: start.size.height + (end.size.height - start.size.height) * eased
        )
    }

    /// Detects Chromium / Electron apps whose accessibility bridge stalls under 60Hz AX updates.
    nonisolated public static func isChromiumOrElectron(app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        if let bid = app.bundleIdentifier?.lowercased() {
            let knownPrefixesOrTokens = [
                "com.google.chrome",
                "company.thebrowser.browser",
                "com.microsoft.edgemac",
                "com.brave.browser",
                "com.operasoftware",
                "com.vivaldi.vivaldi",
                "com.microsoft.vscode",
                "com.exafunction.windsurf",
                "com.todesktop.",
                "com.electron.",
                "com.figma.desktop",
                "com.tinyspeck.slackmacgap",
                "com.hnc.discord",
                "md.obsidian",
                "com.openai.chat",
                "com.openai.codex",
                "com.anthropic.claudefordesktop",
                "com.google.antigravity",
                "com.anysphere.",
                "dsh-tauri",
                "com.follow.clash",
                "notion.id",
                "com.cursor."
            ]
            if knownPrefixesOrTokens.contains(where: { bid.contains($0) }) {
                return true
            }
        }
        if let url = app.bundleURL {
            let electronFramework = url
                .appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
            if FileManager.default.fileExists(atPath: electronFramework.path) {
                return true
            }
        }
        return false
    }

    public func cancel(pid: pid_t) {
        guard let active = activeAnimations.removeValue(forKey: pid) else { return }
        active.timer.cancel()
        if active.restoredEnhancedUI {
            let axApp = AXWindowController.applicationElement(for: pid)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        active.completion?(false)
    }

    public func cancelAll() {
        for pid in Array(activeAnimations.keys) {
            cancel(pid: pid)
        }
    }

    /// Smoothly animates `window` to `targetFrameQuartz` when on the same display and delta >= 6pt.
    /// Automatically degrades to direct snap for cross-display moves, tiny deltas, or zero duration.
    public func animate(
        window: AXUIElement,
        pid: pid_t,
        runningApp: NSRunningApplication?,
        to targetFrameQuartz: CGRect,
        duration: Double,
        completion: ((Bool) -> Void)? = nil
    ) {
        cancel(pid: pid)

        AXUIElementSetMessagingTimeout(window, 0.04)
        let targetRounded = targetFrameQuartz.integral
        guard duration > 0.02, let startFrame = AXWindowController.frame(of: window) else {
            let placed = AXWindowController.setFrame(targetRounded, of: window, pid: pid)
            completion?(placed)
            return
        }

        let delta = max(
            abs(startFrame.origin.x - targetRounded.origin.x),
            abs(startFrame.origin.y - targetRounded.origin.y),
            abs(startFrame.size.width - targetRounded.size.width),
            abs(startFrame.size.height - targetRounded.size.height)
        )
        if delta < 6.0 {
            let placed = AXWindowController.setFrame(targetRounded, of: window, pid: pid)
            completion?(placed)
            return
        }

        let screens = DisplayGeometry.allScreens()
        let srcScreenID = DisplayGeometry.screen(containingQuartzRect: startFrame, screens: screens)?.id
        let dstScreenID = DisplayGeometry.screen(containingQuartzRect: targetRounded, screens: screens)?.id
        if let srcScreenID, let dstScreenID, srcScreenID != dstScreenID {
            let placed = AXWindowController.setFrame(targetRounded, of: window, pid: pid)
            completion?(placed)
            return
        }

        let axApp = AXWindowController.applicationElement(for: pid)
        var enhancedRef: CFTypeRef?
        var disabledEnhanced = false
        if AXUIElementCopyAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, &enhancedRef) == .success,
           let enabled = enhancedRef as? Bool, enabled {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            disabledEnhanced = true
        }

        let isChromium = Self.isChromiumOrElectron(app: runningApp)
        let interval = isChromium ? (1.0 / 30.0) : (1.0 / 60.0)
        let startTime = ProcessInfo.processInfo.systemUptime

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - startTime
            let progress = min(1.0, elapsed / duration)
            let currentTarget = Self.interpolatedFrame(from: startFrame, to: targetRounded, progress: progress).integral

            if progress >= 1.0 {
                self.finish(pid: pid, window: window, finalFrame: targetRounded)
                return
            }

            if !Self.applyDirectAXFrame(currentTarget, to: window) {
                self.cancel(pid: pid)
            }
        }

        activeAnimations[pid] = ActiveAnimation(
            timer: timer,
            pid: pid,
            restoredEnhancedUI: disabledEnhanced,
            completion: completion
        )
        timer.resume()
    }

    private func finish(pid: pid_t, window: AXUIElement, finalFrame: CGRect) {
        guard let active = activeAnimations.removeValue(forKey: pid) else { return }
        active.timer.cancel()
        let placed = AXWindowController.setFrame(finalFrame, of: window, pid: nil)
        if active.restoredEnhancedUI {
            let axApp = AXWindowController.applicationElement(for: pid)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        active.completion?(placed)
    }

    private static func applyDirectAXFrame(_ frame: CGRect, to window: AXUIElement) -> Bool {
        var sz = frame.size
        var pt = frame.origin
        guard let axSize = AXValueCreate(.cgSize, &sz),
              let axPos = AXValueCreate(.cgPoint, &pt) else { return false }

        // A fixed-size window may still move. Stop immediately when the app stops responding.
        func canContinue(_ error: AXError) -> Bool {
            error != .cannotComplete && error != .apiDisabled && error != .invalidUIElement
        }
        let size = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
        guard canContinue(size) else { return false }
        let position = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axPos)
        guard canContinue(position) else { return false }
        let finalSize = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
        return canContinue(finalSize) && (position == .success || size == .success || finalSize == .success)
    }
}
