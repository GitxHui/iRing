import CoreGraphics
import Foundation

public enum WindowStripPlacement: String, Equatable, Sendable {
    case above
    case below
    case leading
    case trailing
}

public struct AppWindowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let pid: pid_t
    public let bundleID: String
    public let appName: String
    public let rawTitle: String
    public var displayTitle: String
    public let subtitleTag: String?
    public let frameQuartz: CGRect
    public let normalizedRect: CGRect
    public let screenID: String?
    public let isSecondaryScreen: Bool
    public let isMinimized: Bool
    public let isFullScreen: Bool
    public let isFocused: Bool
    public let windowNumber: CGWindowID?
    public let axIndex: Int
    /// On a desktop that is not showing now.
    public let isOnOtherDesktop: Bool

    /// The status worth spelling out. Position and focus already show in the miniature.
    public var badgeText: String? {
        if isOnOtherDesktop, !isMinimized, !isFullScreen { return L10n.t("其他桌面", "Other Desktop") }
        return (isMinimized || isFullScreen || isSecondaryScreen) ? subtitleTag : nil
    }

    public init(
        id: String,
        pid: pid_t,
        bundleID: String,
        appName: String,
        rawTitle: String,
        displayTitle: String,
        subtitleTag: String?,
        frameQuartz: CGRect,
        normalizedRect: CGRect,
        screenID: String?,
        isSecondaryScreen: Bool,
        isMinimized: Bool,
        isFullScreen: Bool,
        isFocused: Bool,
        windowNumber: CGWindowID?,
        axIndex: Int,
        isOnOtherDesktop: Bool = false
    ) {
        self.isOnOtherDesktop = isOnOtherDesktop
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.rawTitle = rawTitle
        self.displayTitle = displayTitle
        self.subtitleTag = subtitleTag
        self.frameQuartz = frameQuartz
        self.normalizedRect = normalizedRect
        self.screenID = screenID
        self.isSecondaryScreen = isSecondaryScreen
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.isFocused = isFocused
        self.windowNumber = windowNumber
        self.axIndex = axIndex
    }
}

public enum AppWindowInspector {
    public enum WindowStripMetrics {
        /// Each inner radius is the outer radius minus the padding, so every corner stays concentric.
        public static let outerRadius: CGFloat = 22
        public static let outerPadX: CGFloat = 8
        public static let outerPadY: CGFloat = 8
        public static let cardRadius: CGFloat = outerRadius - outerPadX
        public static let cardPad: CGFloat = 6
        public static let previewRadius: CGFloat = cardRadius - cardPad
        public static let previewSize = CGSize(width: 148, height: 92)
        public static let titleHeight: CGFloat = 26
        public static let cardWidth: CGFloat = previewSize.width + cardPad * 2
        public static let cardHeight: CGFloat = previewSize.height + cardPad + titleHeight
        public static let cardSpacing: CGFloat = 2
        public static let shadowPad: CGFloat = 14
        public static let maxVisibleCards: Int = 4
        public static let gapFromCapsule: CGFloat = 10
    }

    private static let commonSuffixAppNames: [String] = [
        "Visual Studio Code",
        "Google Chrome",
        "Microsoft Edge",
        "Cursor",
        "Safari",
        "Arc",
        "Firefox"
    ]

    public static func cleanWindowTitle(_ rawTitle: String, appName: String, fallbackIndex: Int) -> String {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = [" — ", " – ", " - ", " | "]

        var candidateSuffixes: [String] = []
        let trimmedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedApp.isEmpty {
            candidateSuffixes.append(trimmedApp)
        }
        for known in commonSuffixAppNames where !candidateSuffixes.contains(known) {
            if trimmedApp.localizedCaseInsensitiveContains(known) || known.localizedCaseInsensitiveContains(trimmedApp) || trimmedApp.isEmpty {
                candidateSuffixes.append(known)
            }
        }
        // Also allow common browser/editor suffixes unconditionally when trailing
        for known in commonSuffixAppNames where !candidateSuffixes.contains(known) {
            candidateSuffixes.append(known)
        }

        if !title.isEmpty {
            var didStrip = true
            while didStrip {
                didStrip = false
                for suffix in candidateSuffixes {
                    for sep in separators {
                        let tail = sep + suffix
                        if title.count > tail.count, title.hasSuffix(tail) {
                            title = String(title.dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                            didStrip = true
                            break
                        }
                        let head = suffix + sep
                        if title.count > head.count, title.hasPrefix(head) {
                            title = String(title.dropFirst(head.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                            didStrip = true
                            break
                        }
                    }
                    if didStrip { break }
                }
            }
        }

        if title.isEmpty {
            return L10n.t("窗口 \(fallbackIndex + 1)", "Window \(fallbackIndex + 1)")
        }
        return title
    }

    public static func disambiguateTitles(_ items: [AppWindowItem]) -> [AppWindowItem] {
        var counts: [String: Int] = [:]
        for item in items {
            counts[item.displayTitle, default: 0] += 1
        }
        var seen: [String: Int] = [:]
        return items.map { item in
            let total = counts[item.displayTitle, default: 1]
            guard total > 1 else { return item }
            let index = (seen[item.displayTitle] ?? 0) + 1
            seen[item.displayTitle] = index
            var copy = item
            copy.displayTitle = "\(item.displayTitle) (\(index))"
            return copy
        }
    }

    public static func normalizedWindowRect(
        frameQuartz: CGRect,
        on screen: DisplayGeometry.ScreenInfo?,
        isFullScreen: Bool
    ) -> CGRect {
        guard let screen, !frameQuartz.isEmpty, frameQuartz.width > 1, frameQuartz.height > 1 else {
            return .zero
        }
        let ref = isFullScreen ? screen.frameQuartz : screen.visibleFrameQuartz
        guard ref.width > 1, ref.height > 1 else { return .zero }

        let rawW = max(0.14, min(1.0, frameQuartz.width / ref.width))
        let rawH = max(0.14, min(1.0, frameQuartz.height / ref.height))
        let rawX = max(0.0, min(1.0 - rawW, (frameQuartz.minX - ref.minX) / ref.width))
        let rawY = max(0.0, min(1.0 - rawH, (frameQuartz.minY - ref.minY) / ref.height))
        return CGRect(x: rawX, y: rawY, width: rawW, height: rawH)
    }

    public static func spatialStatusTag(
        frameQuartz: CGRect,
        screen: DisplayGeometry.ScreenInfo?,
        allScreens: [DisplayGeometry.ScreenInfo],
        isMinimized: Bool,
        isFullScreen: Bool,
        isFocused: Bool
    ) -> String? {
        if isMinimized {
            return L10n.t("最小化", "Minimized")
        }
        if isFullScreen {
            return L10n.t("全屏", "Full Screen")
        }
        if allScreens.count > 1,
           let screen,
           let idx = allScreens.firstIndex(where: { $0.id == screen.id }),
           idx > 0 {
            return L10n.t("副屏 \(idx + 1)", "Display \(idx + 1)")
        }
        if let screen, !frameQuartz.isEmpty {
            let vis = screen.visibleFrameQuartz
            if vis.width > 100 && vis.height > 100 {
                let isFullHeight = frameQuartz.height >= vis.height * 0.78
                let ratioW = frameQuartz.width / vis.width
                if isFullHeight && ratioW >= 0.38 && ratioW <= 0.62 {
                    if abs(frameQuartz.minX - vis.minX) <= 24 {
                        return L10n.t("左半屏", "Left Half")
                    }
                    if abs(frameQuartz.maxX - vis.maxX) <= 24 {
                        return L10n.t("右半屏", "Right Half")
                    }
                }
            }
        }
        if isFocused {
            return L10n.t("当前", "Active")
        }
        return nil
    }

    public static func windowStripLayout(
        anchorIconCenterAppKit: CGPoint,
        capsuleFrameAppKit: CGRect,
        cardCount: Int,
        screenVisibleAppKit: CGRect,
        preferredEdge: DockEdgePosition? = nil
    ) -> (panelFrame: CGRect, visualFrame: CGRect, placement: WindowStripPlacement, needsScroll: Bool) {
        let count = max(1, cardCount)
        let visibleCards = min(count, WindowStripMetrics.maxVisibleCards)
        let maxAllowedW = max(WindowStripMetrics.cardWidth + WindowStripMetrics.outerPadX * 2, screenVisibleAppKit.width - 32)
        let idealVisibleW = WindowStripMetrics.outerPadX * 2
            + CGFloat(visibleCards) * WindowStripMetrics.cardWidth
            + CGFloat(max(0, visibleCards - 1)) * WindowStripMetrics.cardSpacing
        let visualW = min(maxAllowedW, idealVisibleW)
        let visualH = WindowStripMetrics.outerPadY * 2 + WindowStripMetrics.cardHeight

        let totalContentW = WindowStripMetrics.outerPadX * 2
            + CGFloat(count) * WindowStripMetrics.cardWidth
            + CGFloat(max(0, count - 1)) * WindowStripMetrics.cardSpacing
        let needsScroll = count > WindowStripMetrics.maxVisibleCards || totalContentW > visualW + 1

        let placement: WindowStripPlacement
        let visualX: CGFloat
        let visualY: CGFloat

        switch preferredEdge {
        case .left:
            let trailingX = capsuleFrameAppKit.maxX + WindowStripMetrics.gapFromCapsule
            if trailingX + visualW <= screenVisibleAppKit.maxX - 8 {
                placement = .trailing
                visualX = trailingX
            } else {
                placement = .leading
                visualX = max(screenVisibleAppKit.minX + 8, capsuleFrameAppKit.minX - WindowStripMetrics.gapFromCapsule - visualW)
            }
            let minY = screenVisibleAppKit.minY + 12
            let maxY = max(minY, screenVisibleAppKit.maxY - 12 - visualH)
            visualY = min(max(anchorIconCenterAppKit.y - visualH * 0.5, minY), maxY)

        case .right:
            let leadingX = capsuleFrameAppKit.minX - WindowStripMetrics.gapFromCapsule - visualW
            if leadingX >= screenVisibleAppKit.minX + 8 {
                placement = .leading
                visualX = leadingX
            } else {
                placement = .trailing
                visualX = min(screenVisibleAppKit.maxX - 8 - visualW, capsuleFrameAppKit.maxX + WindowStripMetrics.gapFromCapsule)
            }
            let minY = screenVisibleAppKit.minY + 12
            let maxY = max(minY, screenVisibleAppKit.maxY - 12 - visualH)
            visualY = min(max(anchorIconCenterAppKit.y - visualH * 0.5, minY), maxY)

        case .top:
            let minX = screenVisibleAppKit.minX + 16
            let maxX = max(minX, screenVisibleAppKit.maxX - 16 - visualW)
            visualX = min(max(anchorIconCenterAppKit.x - visualW * 0.5, minX), maxX)
            let belowY = capsuleFrameAppKit.minY - WindowStripMetrics.gapFromCapsule - visualH
            if belowY >= screenVisibleAppKit.minY + 8 {
                placement = .below
                visualY = belowY
            } else {
                placement = .above
                visualY = min(screenVisibleAppKit.maxY - 8 - visualH, capsuleFrameAppKit.maxY + WindowStripMetrics.gapFromCapsule)
            }

        case .bottom, .none:
            let minX = screenVisibleAppKit.minX + 16
            let maxX = max(minX, screenVisibleAppKit.maxX - 16 - visualW)
            visualX = min(max(anchorIconCenterAppKit.x - visualW * 0.5, minX), maxX)
            let aboveY = capsuleFrameAppKit.maxY + WindowStripMetrics.gapFromCapsule
            if aboveY + visualH <= screenVisibleAppKit.maxY - 8 {
                placement = .above
                visualY = aboveY
            } else {
                placement = .below
                visualY = max(screenVisibleAppKit.minY + 8, capsuleFrameAppKit.minY - WindowStripMetrics.gapFromCapsule - visualH)
            }
        }

        let visualFrame = CGRect(x: visualX, y: visualY, width: visualW, height: visualH)
        let panelFrame = visualFrame.insetBy(dx: -WindowStripMetrics.shadowPad, dy: -WindowStripMetrics.shadowPad).integral
        return (panelFrame, visualFrame, placement, needsScroll)
    }

    public static func isPointInSafeCorridor(
        point: CGPoint,
        anchorIconRectAppKit: CGRect,
        stripVisualFrameAppKit: CGRect,
        placement: WindowStripPlacement
    ) -> Bool {
        if stripVisualFrameAppKit.insetBy(dx: -8, dy: -8).contains(point) {
            return true
        }
        if anchorIconRectAppKit.insetBy(dx: -6, dy: -6).contains(point) {
            return true
        }

        switch placement {
        case .above, .below:
            let iconEdgeY: CGFloat
            let stripEdgeY: CGFloat
            if placement == .above {
                iconEdgeY = anchorIconRectAppKit.maxY
                stripEdgeY = stripVisualFrameAppKit.minY
                guard point.y >= iconEdgeY - 4 && point.y <= stripEdgeY + 4 else { return false }
            } else {
                iconEdgeY = anchorIconRectAppKit.minY
                stripEdgeY = stripVisualFrameAppKit.maxY
                guard point.y <= iconEdgeY + 4 && point.y >= stripEdgeY - 4 else { return false }
            }

            let spanY = abs(stripEdgeY - iconEdgeY)
            let t: CGFloat = spanY > 1 ? min(1, max(0, abs(point.y - iconEdgeY) / spanY)) : 0.5
            let iconLeft = anchorIconRectAppKit.minX - 10
            let iconRight = anchorIconRectAppKit.maxX + 10
            let stripLeft = stripVisualFrameAppKit.minX - 8
            let stripRight = stripVisualFrameAppKit.maxX + 8
            let interpLeft = iconLeft + (stripLeft - iconLeft) * t
            let interpRight = iconRight + (stripRight - iconRight) * t
            return point.x >= min(interpLeft, interpRight) && point.x <= max(interpLeft, interpRight)

        case .trailing, .leading:
            let iconEdgeX: CGFloat
            let stripEdgeX: CGFloat
            if placement == .trailing {
                iconEdgeX = anchorIconRectAppKit.maxX
                stripEdgeX = stripVisualFrameAppKit.minX
                guard point.x >= iconEdgeX - 4 && point.x <= stripEdgeX + 4 else { return false }
            } else {
                iconEdgeX = anchorIconRectAppKit.minX
                stripEdgeX = stripVisualFrameAppKit.maxX
                guard point.x <= iconEdgeX + 4 && point.x >= stripEdgeX - 4 else { return false }
            }

            let spanX = abs(stripEdgeX - iconEdgeX)
            let t: CGFloat = spanX > 1 ? min(1, max(0, abs(point.x - iconEdgeX) / spanX)) : 0.5
            let iconBottom = anchorIconRectAppKit.minY - 10
            let iconTop = anchorIconRectAppKit.maxY + 10
            let stripBottom = stripVisualFrameAppKit.minY - 8
            let stripTop = stripVisualFrameAppKit.maxY + 8
            let interpBottom = iconBottom + (stripBottom - iconBottom) * t
            let interpTop = iconTop + (stripTop - iconTop) * t
            return point.y >= min(interpBottom, interpTop) && point.y <= max(interpBottom, interpTop)
        }
    }

    public static func nextWheelSelectedWindowIndex(
        currentIndex: Int?,
        windowCount: Int,
        delta: Int,
        firstWindowIsActiveFrontmost: Bool
    ) -> Int? {
        guard windowCount > 0, delta != 0 else { return currentIndex }
        let step = delta > 0 ? 1 : -1
        if let cur = currentIndex {
            return ((cur + step) % windowCount + windowCount) % windowCount
        }
        if step > 0 {
            return (firstWindowIsActiveFrontmost && windowCount >= 2) ? 1 : 0
        }
        return windowCount - 1
    }

    public static func scrollStepDirection(
        rawDeltaX: CGFloat,
        rawDeltaY: CGFloat,
        isDirectionInverted: Bool
    ) -> Int? {
        if abs(rawDeltaY) >= abs(rawDeltaX) {
            guard abs(rawDeltaY) > 0.0001 else { return nil }
            return rawDeltaY < 0 ? 1 : -1
        } else {
            guard abs(rawDeltaX) > 0.0001 else { return nil }
            let physicalX = isDirectionInverted ? rawDeltaX : -rawDeltaX
            return physicalX > 0 ? 1 : -1
        }
    }

    /// Horizontal anchor ratio in `[0.08, 0.92]` so the window strip scales directly out of and back into the hovered App icon.
    public static func windowStripAnchorRatioX(
        anchorIconCenterX: CGFloat,
        stripVisualFrame: CGRect
    ) -> CGFloat {
        guard stripVisualFrame.width > 1 else { return 0.5 }
        let raw = (anchorIconCenterX - stripVisualFrame.minX) / stripVisualFrame.width
        return min(0.92, max(0.08, raw))
    }

    /// Vertical anchor ratio in `[0.08, 0.92]` (SwiftUI top-left space) for horizontal Edge Islands.
    public static func windowStripAnchorRatioY(
        anchorIconCenterY: CGFloat,
        stripVisualFrame: CGRect
    ) -> CGFloat {
        guard stripVisualFrame.height > 1 else { return 0.5 }
        let fromTop = (stripVisualFrame.maxY - anchorIconCenterY) / stripVisualFrame.height
        return min(0.92, max(0.08, fromTop))
    }

    /// Warm-popover rule: once the window strip is already visible for one app,
    /// gliding to an adjacent app skips the 110ms cold-hover debounce.
    public static func shouldInstantSwitchWindowStrip(
        isCurrentlyVisible: Bool,
        currentBundleID: String?,
        nextBundleID: String
    ) -> Bool {
        guard isCurrentlyVisible, let currentBundleID, !currentBundleID.isEmpty, !nextBundleID.isEmpty else {
            return false
        }
        return currentBundleID != nextBundleID
    }
}
