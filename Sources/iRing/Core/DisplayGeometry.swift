import AppKit
import CoreGraphics

/// Deterministic multi-monitor coordinate & locked-stage geometry engine.
///
/// Coordinate conventions:
/// - **Quartz / Accessibility (`AXPosition`, `CGDisplay`)**:
///   Origin `(0, 0)` is at the **top-left** of the primary display; Y increases **downward**.
/// - **AppKit (`NSWindow.frame`, `NSScreen.frame`, `NSScreen.visibleFrame`)**:
///   Origin `(0, 0)` is at the **bottom-left** of the primary display; Y increases **upward**.
public enum DisplayGeometry {

    public enum DockPopDirection: Equatable, Sendable {
        case up
        case down
        case left
        case right
        case none
    }

    public struct ScreenInfo: Equatable, Sendable {
        public let id: String
        public let frameAppKit: CGRect
        public let visibleFrameAppKit: CGRect
        public let frameQuartz: CGRect
        public let visibleFrameQuartz: CGRect
        public let safeAreaTop: CGFloat
        public let menuBarHeight: CGFloat
        public let notchWidth: CGFloat

        public init(
            id: String,
            frameAppKit: CGRect,
            visibleFrameAppKit: CGRect,
            primaryHeight: CGFloat,
            safeAreaTop: CGFloat = 0,
            notchWidth: CGFloat? = nil
        ) {
            self.id = id
            self.frameAppKit = frameAppKit
            self.visibleFrameAppKit = visibleFrameAppKit
            self.frameQuartz = DisplayGeometry.appKitToQuartz(frameAppKit, primaryHeight: primaryHeight)
            self.visibleFrameQuartz = DisplayGeometry.appKitToQuartz(visibleFrameAppKit, primaryHeight: primaryHeight)
            self.safeAreaTop = safeAreaTop
            self.menuBarHeight = max(0, frameAppKit.maxY - visibleFrameAppKit.maxY)
            self.notchWidth = notchWidth ?? (safeAreaTop > 0 ? 186 : 0)
        }

        private init(withoutNotch other: ScreenInfo) {
            id = other.id
            frameAppKit = other.frameAppKit
            visibleFrameAppKit = other.visibleFrameAppKit
            frameQuartz = other.frameQuartz
            visibleFrameQuartz = other.visibleFrameQuartz
            menuBarHeight = other.menuBarHeight
            safeAreaTop = 0
            notchWidth = 0
        }

        var ignoringNotch: ScreenInfo { ScreenInfo(withoutNotch: self) }
    }

    public static func primaryScreenHeight(screens: [NSScreen] = NSScreen.screens) -> CGFloat {
        if let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first {
            return primary.frame.height
        }
        return 1080
    }

    public static func allScreens() -> [ScreenInfo] {
        let screens = NSScreen.screens
        let primaryH = primaryScreenHeight(screens: screens)
        return screens.enumerated().map { idx, screen in
            let screenID: String
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                screenID = num.stringValue
            } else {
                screenID = "screen-\(idx)"
            }
            let safeTop: CGFloat
            let notchW: CGFloat
            if #available(macOS 12.0, *) {
                safeTop = screen.safeAreaInsets.top
                if let left = screen.auxiliaryTopLeftArea,
                   let right = screen.auxiliaryTopRightArea,
                   left.width > 0, right.width > 0 {
                    notchW = max(0, round(screen.frame.width - left.width - right.width))
                } else {
                    notchW = safeTop > 0 ? 186 : 0
                }
            } else {
                safeTop = 0
                notchW = 0
            }
            return ScreenInfo(
                id: screenID,
                frameAppKit: screen.frame,
                visibleFrameAppKit: screen.visibleFrame,
                primaryHeight: primaryH,
                safeAreaTop: safeTop,
                notchWidth: notchW
            )
        }
    }

    public static func appKitToQuartz(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    public static func quartzToAppKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    public static func screen(containingQuartzPoint point: CGPoint, screens: [ScreenInfo]) -> ScreenInfo? {
        guard !screens.isEmpty else { return nil }
        if let exact = screens.first(where: { $0.frameQuartz.contains(point) }) {
            return exact
        }
        return screens.min { a, b in
            hypot(a.frameQuartz.midX - point.x, a.frameQuartz.midY - point.y)
                < hypot(b.frameQuartz.midX - point.x, b.frameQuartz.midY - point.y)
        }
    }

    public static func screen(containingQuartzRect rect: CGRect, screens: [ScreenInfo]) -> ScreenInfo? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)

        if let exact = screens.first(where: { $0.frameQuartz.contains(center) }) {
            return exact
        }

        let bestIntersect = screens.max { a, b in
            let ia = a.frameQuartz.intersection(rect)
            let ib = b.frameQuartz.intersection(rect)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        }
        if let best = bestIntersect {
            let inter = best.frameQuartz.intersection(rect)
            if !inter.isNull && inter.width * inter.height > 0 {
                return best
            }
        }

        return screens.min { a, b in
            hypot(a.frameQuartz.midX - center.x, a.frameQuartz.midY - center.y)
                < hypot(b.frameQuartz.midX - center.x, b.frameQuartz.midY - center.y)
        }
    }

    /// Keep the drag source beside System Settings. On narrow screens overlap the sidebar first.
    public static func accessibilityGuideFrame(settings: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let gap: CGFloat = 12
        let left = settings.minX - gap - size.width
        let right = settings.maxX + gap
        let x = right + size.width <= visible.maxX - gap ? right : left
        return CGRect(
            x: round(max(visible.minX + gap, min(x, visible.maxX - size.width - gap))),
            y: round(max(visible.minY + gap, min(settings.midY - size.height / 2, visible.maxY - size.height - gap))),
            width: size.width, height: size.height
        )
    }

    public static func nextScreen(after currentScreenID: String?, screens: [ScreenInfo]) -> ScreenInfo? {
        guard !screens.isEmpty else { return nil }
        let ordered = screens.sorted {
            if $0.frameQuartz.minX != $1.frameQuartz.minX {
                return $0.frameQuartz.minX < $1.frameQuartz.minX
            }
            return $0.frameQuartz.minY < $1.frameQuartz.minY
        }
        guard let currentID = currentScreenID,
              let idx = ordered.firstIndex(where: { $0.id == currentID })
        else {
            return ordered.first
        }
        return ordered[(idx + 1) % ordered.count]
    }

    public static func nearestEdge(forQuartzPoint point: CGPoint, on screen: ScreenInfo) -> DockEdgePosition {
        let vis = screen.visibleFrameQuartz
        guard vis.width > 0, vis.height > 0 else { return .top }
        let dTop = max(0, point.y - vis.minY) / vis.height
        let dBottom = max(0, vis.maxY - point.y) / vis.height
        let dLeft = max(0, point.x - vis.minX) / vis.width
        let dRight = max(0, vis.maxX - point.x) / vis.width

        var bestEdge: DockEdgePosition = .top
        var bestDist = dTop
        if dBottom < bestDist {
            bestDist = dBottom
            bestEdge = .bottom
        }
        if dLeft < bestDist {
            bestDist = dLeft
            bestEdge = .left
        }
        if dRight < bestDist {
            bestEdge = .right
        }
        return bestEdge
    }

    // MARK: - Strictly Locked Stage & Multi-Shape Draggable/Resizable Dock Geometry

    public static func fullStageFrameQuartz(on screen: ScreenInfo, margin: CGFloat) -> CGRect {
        let vis = screen.visibleFrameQuartz
        return CGRect(
            x: vis.minX + margin,
            y: vis.minY + margin,
            width: max(480, vis.width - margin * 2),
            height: max(360, vis.height - margin * 2)
        ).integral
    }

    /// Top inset of the expanded island when there is no camera notch to clear.
    public static let islandHeaderInset: CGFloat = 4

    /// Outer breathing room between the running-indicator dot and the island rim.
    public static let islandIndicatorOuterPadding: CGFloat = 3.5
    /// Gap between the icon tile (`iconSize + 4`) and the indicator slot on horizontal islands.
    public static let horizontalIndicatorGap: CGFloat = 0.5
    /// Gap between the icon tile (`iconSize + 4`) and the indicator slot on vertical islands.
    public static let verticalIndicatorGap: CGFloat = 1.5

    /// Symmetric inset (above and below the icon tile) for horizontal expanded islands without a notch.
    public static func horizontalIslandEdgeInset(for settings: StageSettings) -> CGFloat {
        let iconSz = CGFloat(settings.iconSize)
        let showDot = settings.indicatorStyle != .hidden
        guard showDot else {
            return max(4, round(iconSz * 0.14))
        }
        let dotH = max(4, CGFloat(settings.effectiveIndicatorSize))
        return ceil(horizontalIndicatorGap + dotH + islandIndicatorOuterPadding)
    }

    /// Symmetric inset (left and right of the icon tile) for vertical expanded islands.
    public static func verticalIslandEdgeInset(for settings: StageSettings) -> CGFloat {
        let iconSz = CGFloat(settings.iconSize)
        let showDot = settings.indicatorStyle != .hidden
        guard showDot else {
            return max(4, round(iconSz * 0.14))
        }
        let dotW = max(4, CGFloat(settings.effectiveIndicatorSize))
        return ceil(verticalIndicatorGap + dotW + islandIndicatorOuterPadding)
    }

    public static func magnificationOverflow(settings: StageSettings) -> CGFloat {
        guard settings.magnificationScale > 1.01 else { return 0 }
        return ceil(CGFloat(settings.iconSize) * CGFloat(settings.magnificationScale - 1.0) * 0.65)
    }

    public static func minExpandedIslandDepth(
        settings: StageSettings,
        topBand: CGFloat,
        isVerticalTray: Bool
    ) -> CGFloat {
        let iconSz = CGFloat(settings.iconSize)
        let pillSpan = iconSz + 4
        if isVerticalTray {
            let sideInset = verticalIslandEdgeInset(for: settings)
            return ceil(sideInset + pillSpan + sideInset)
        }
        let edgeInset = horizontalIslandEdgeInset(for: settings)
        let effectiveTop = max(topBand, edgeInset)
        return ceil(effectiveTop + pillSpan + edgeInset)
    }

    /// The edge Dock's frame where the user put it.
    public static func dynamicIslandFramesQuartz(
        on screen: ScreenInfo,
        settings: StageSettings,
        expanded: Bool,
        desiredExpandedWidth: CGFloat
    ) -> (island: CGRect, stage: CGRect) {
        let centered = centeredIslandFramesQuartz(
            on: settings.islandFloats ? screen.ignoringNotch : screen,
            settings: settings,
            expanded: expanded,
            desiredExpandedWidth: desiredExpandedWidth
        )
        guard let placement = settings.islandPlacement else { return centered }
        let vis = screen.visibleFrameQuartz
        let spot = CGPoint(x: vis.minX + vis.width * placement.x, y: vis.minY + vis.height * placement.y)
        var island = centered.island
        if placement.floats {
            if !expanded { island.size = floatingIslandSize }
            island.origin.x = spot.x - island.width / 2
            island.origin.y = settings.islandPosition == .bottom ? spot.y - island.height : spot.y
            island.origin.y = min(max(island.minY, vis.minY + floatingIslandMargin), vis.maxY - floatingIslandMargin - island.height)
        } else if settings.islandPosition.isVertical {
            island.origin.y = min(max(spot.y - island.height / 2, vis.minY + floatingIslandMargin), vis.maxY - floatingIslandMargin - island.height)
            return (island.integral, centered.stage)
        } else if settings.islandPosition == .top, screen.notchWidth > 0 {
            // The notch is where it is.
            return centered
        } else {
            island.origin.x = spot.x - island.width / 2
        }
        island.origin.x = min(max(island.minX, vis.minX + floatingIslandMargin), vis.maxX - floatingIslandMargin - island.width)
        return (island.integral, centered.stage)
    }

    public static let floatingIslandSize = CGSize(width: 192, height: 34)
    private static let floatingIslandMargin: CGFloat = 8

    /// Where a dragged Dock ends up: on an edge when the pointer takes it there, otherwise right where it is.
    /// - Parameter dock: The visible Dock while it is being dragged.
    public static func islandDrop(
        of dock: CGRect,
        pointer: CGPoint,
        on screen: ScreenInfo,
        from current: DockEdgePosition
    ) -> (edge: DockEdgePosition, placement: IslandPlacement?) {
        let vis = screen.visibleFrameQuartz
        func share(_ p: CGPoint) -> (x: Double, y: Double) {
            (Double((p.x - vis.minX) / max(1, vis.width)), Double((p.y - vis.minY) / max(1, vis.height)))
        }
        let catches: CGFloat = 26
        let touching: [(edge: DockEdgePosition, distance: CGFloat)] = [
            (.top, min(pointer.y - vis.minY, current.isVertical ? .infinity : dock.minY - vis.minY + catches - 6)),
            (.bottom, min(vis.maxY - pointer.y, current.isVertical ? .infinity : vis.maxY - dock.maxY + catches - 6)),
            (.left, min(pointer.x - vis.minX, current.isVertical ? dock.minX - vis.minX + catches - 6 : .infinity)),
            (.right, min(vis.maxX - pointer.x, current.isVertical ? vis.maxX - dock.maxX + catches - 6 : .infinity))
        ].filter { $0.distance <= catches }

        if let edge = touching.min(by: { $0.distance < $1.distance })?.edge {
            // A Dock turning to run along another edge has no middle to keep yet, so the pointer sets it.
            let middle = edge.isVertical == current.isVertical ? CGPoint(x: dock.midX, y: dock.midY) : pointer
            let offCenter = edge.isVertical ? middle.y - vis.midY : middle.x - vis.midX
            if abs(offCenter) <= 44 || (edge == .top && screen.notchWidth > 0) { return (edge, nil) }
            let spot = share(middle)
            return (edge, IslandPlacement(x: spot.x, y: spot.y, floats: false))
        }

        let opensDown = dock.midY < vis.midY
        let anchor = current.isVertical
            ? CGPoint(x: pointer.x, y: pointer.y + (opensDown ? -floatingIslandSize.height : floatingIslandSize.height) / 2)
            : CGPoint(x: dock.midX, y: opensDown ? dock.minY : dock.maxY)
        let spot = share(anchor)
        return (opensDown ? .top : .bottom, IslandPlacement(x: spot.x, y: spot.y, floats: true))
    }

    private static func centeredIslandFramesQuartz(
        on screen: ScreenInfo,
        settings: StageSettings,
        expanded: Bool,
        desiredExpandedWidth: CGFloat
    ) -> (island: CGRect, stage: CGRect) {
        let vis = screen.visibleFrameQuartz
        let margin = CGFloat(settings.effectiveOuterMargin)
        let stage = fullStageFrameQuartz(on: screen, margin: margin)
        let edge = settings.islandPosition

        let magOverflow = magnificationOverflow(settings: settings)
        let isPerp = (settings.islandExpandAxis == .perpendicular)

        switch edge {
        case .top:
            if !expanded {
                let height: CGFloat
                let width: CGFloat
                if screen.notchWidth > 0 {
                    height = max(30, min(42, screen.safeAreaTop))
                    let wingWidth: CGFloat = 58
                    width = round(screen.notchWidth + 6 + wingWidth * 2 + 20)
                } else {
                    height = max(26, min(32, screen.menuBarHeight > 0 ? screen.menuBarHeight : 28))
                    width = 224
                }
                let island = CGRect(
                    x: screen.frameQuartz.midX - width / 2,
                    y: screen.frameQuartz.minY,
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            let topNotchBand: CGFloat = screen.notchWidth > 0 ? max(32, screen.safeAreaTop) : islandHeaderInset
            if isPerp {
                let minSafeW = max(screen.notchWidth > 0 ? round(screen.notchWidth + 16) : 44, minExpandedIslandDepth(settings: settings, topBand: 0, isVerticalTray: true))
                let autoWidth = minSafeW + magOverflow
                let maxW = min(260, vis.width - 48)
                let width = settings.islandCustomWidth > 1
                    ? min(maxW, max(minSafeW, round(CGFloat(settings.islandCustomWidth))))
                    : autoWidth
                let maxH = max(200, vis.height - 48)
                let autoHeight = min(max(140, desiredExpandedWidth + topNotchBand), maxH)
                let height = settings.islandCustomHeight > 1
                    ? min(maxH, max(140, round(CGFloat(settings.islandCustomHeight))))
                    : autoHeight
                let island = CGRect(
                    x: round(screen.frameQuartz.midX - width / 2),
                    y: screen.frameQuartz.minY,
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            let minSafeTopH = minExpandedIslandDepth(settings: settings, topBand: topNotchBand, isVerticalTray: false)
            let autoHeight = minSafeTopH + magOverflow
            let maxCustomH = max(minSafeTopH, min(260, vis.height - 48))
            let height = settings.islandCustomHeight > 1
                ? min(maxCustomH, max(minSafeTopH, round(CGFloat(settings.islandCustomHeight))))
                : autoHeight
            let minExpandedW: CGFloat = screen.notchWidth > 0 ? max(220, screen.notchWidth + 40) : 140
            let maxW = max(minExpandedW, vis.width - 40)
            let autoWidth = min(max(minExpandedW, desiredExpandedWidth), maxW)
            let minCustomW: CGFloat = screen.notchWidth > 0 ? max(220, round(screen.notchWidth + 40)) : 140
            let width = settings.islandCustomWidth > 1
                ? min(maxW, max(minCustomW, round(CGFloat(settings.islandCustomWidth))))
                : autoWidth
            let island = CGRect(
                x: round(screen.frameQuartz.midX - width / 2),
                y: screen.frameQuartz.minY,
                width: width,
                height: height
            ).integral
            return (island, stage)

        case .bottom:
            if !expanded {
                let height: CGFloat = 30
                let width: CGFloat = 224
                let island = CGRect(
                    x: round(vis.midX - width / 2),
                    y: vis.maxY - height,
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            if isPerp {
                let minSafeW = minExpandedIslandDepth(settings: settings, topBand: 0, isVerticalTray: true)
                let autoWidth = minSafeW + magOverflow
                let maxW = min(260, vis.width - 48)
                let width = settings.islandCustomWidth > 1
                    ? min(maxW, max(minSafeW, round(CGFloat(settings.islandCustomWidth))))
                    : autoWidth
                let maxH = max(200, vis.height - 48)
                let autoHeight = min(max(140, desiredExpandedWidth), maxH)
                let height = settings.islandCustomHeight > 1
                    ? min(maxH, max(140, round(CGFloat(settings.islandCustomHeight))))
                    : autoHeight
                let island = CGRect(
                    x: round(vis.midX - width / 2),
                    y: vis.maxY - height,
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            let minSafeBotH = minExpandedIslandDepth(settings: settings, topBand: islandHeaderInset, isVerticalTray: false)
            let autoHeight = minSafeBotH + magOverflow
            let maxCustomH = max(minSafeBotH, min(260, vis.height - 48))
            let height = settings.islandCustomHeight > 1
                ? min(maxCustomH, max(minSafeBotH, round(CGFloat(settings.islandCustomHeight))))
                : autoHeight
            let maxW = max(140, vis.width - 40)
            let autoWidth = min(max(140, desiredExpandedWidth), maxW)
            let width = settings.islandCustomWidth > 1
                ? min(maxW, max(140, round(CGFloat(settings.islandCustomWidth))))
                : autoWidth
            let island = CGRect(
                x: round(vis.midX - width / 2),
                y: vis.maxY - height,
                width: width,
                height: height
            ).integral
            return (island, stage)

        case .left:
            if !expanded {
                let width: CGFloat = 34
                let height: CGFloat = 168
                let island = CGRect(
                    x: vis.minX,
                    y: round(vis.midY - height / 2),
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            if isPerp {
                let minSafeLeftH = minExpandedIslandDepth(settings: settings, topBand: islandHeaderInset, isVerticalTray: false)
                let autoHeight = minSafeLeftH + magOverflow
                let maxCustomH = max(minSafeLeftH, min(260, vis.height - 48))
                let height = settings.islandCustomHeight > 1
                    ? min(maxCustomH, max(minSafeLeftH, round(CGFloat(settings.islandCustomHeight))))
                    : autoHeight
                let maxW = max(140, vis.width - 48)
                let autoWidth = min(max(140, desiredExpandedWidth), maxW)
                let width = settings.islandCustomWidth > 1
                    ? min(maxW, max(140, round(CGFloat(settings.islandCustomWidth))))
                    : autoWidth
                let island = CGRect(
                    x: vis.minX,
                    y: round(vis.midY - height / 2),
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            let minSafeLeftW = minExpandedIslandDepth(settings: settings, topBand: 0, isVerticalTray: true)
            let autoWidth = minSafeLeftW + magOverflow
            let maxW = min(260, vis.width - 48)
            let width = settings.islandCustomWidth > 1
                ? min(maxW, max(minSafeLeftW, round(CGFloat(settings.islandCustomWidth))))
                : autoWidth
            let maxH = max(200, vis.height - 48)
            let autoHeight = min(max(140, desiredExpandedWidth), maxH)
            let height = settings.islandCustomHeight > 1
                ? min(maxH, max(140, round(CGFloat(settings.islandCustomHeight))))
                : autoHeight
            let island = CGRect(
                x: vis.minX,
                y: round(vis.midY - height / 2),
                width: width,
                height: height
            ).integral
            return (island, stage)

        case .right:
            if !expanded {
                let width: CGFloat = 34
                let height: CGFloat = 168
                let island = CGRect(
                    x: vis.maxX - width,
                    y: round(vis.midY - height / 2),
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            if isPerp {
                let minSafeRightH = minExpandedIslandDepth(settings: settings, topBand: islandHeaderInset, isVerticalTray: false)
                let autoHeight = minSafeRightH + magOverflow
                let maxCustomH = max(minSafeRightH, min(260, vis.height - 48))
                let height = settings.islandCustomHeight > 1
                    ? min(maxCustomH, max(minSafeRightH, round(CGFloat(settings.islandCustomHeight))))
                    : autoHeight
                let maxW = max(140, vis.width - 48)
                let autoWidth = min(max(140, desiredExpandedWidth), maxW)
                let width = settings.islandCustomWidth > 1
                    ? min(maxW, max(140, round(CGFloat(settings.islandCustomWidth))))
                    : autoWidth
                let island = CGRect(
                    x: vis.maxX - width,
                    y: round(vis.midY - height / 2),
                    width: width,
                    height: height
                ).integral
                return (island, stage)
            }

            let minSafeRightW = minExpandedIslandDepth(settings: settings, topBand: 0, isVerticalTray: true)
            let autoWidth = minSafeRightW + magOverflow
            let maxW = min(260, vis.width - 48)
            let width = settings.islandCustomWidth > 1
                ? min(maxW, max(minSafeRightW, round(CGFloat(settings.islandCustomWidth))))
                : autoWidth
            let maxH = max(200, vis.height - 48)
            let autoHeight = min(max(140, desiredExpandedWidth), maxH)
            let height = settings.islandCustomHeight > 1
                ? min(maxH, max(140, round(CGFloat(settings.islandCustomHeight))))
                : autoHeight
            let island = CGRect(
                x: vis.maxX - width,
                y: round(vis.midY - height / 2),
                width: width,
                height: height
            ).integral
            return (island, stage)
        }
    }

    public static func dockAndStageFramesQuartz(
        on screen: ScreenInfo,
        customDockOriginQuartz: CGPoint?,
        settings: StageSettings,
        desiredDockHeight: CGFloat
    ) -> (dock: CGRect, stage: CGRect) {
        let vis = screen.visibleFrameQuartz
        let margin = CGFloat(settings.effectiveOuterMargin)
        let fullStage = fullStageFrameQuartz(on: screen, margin: margin)

        switch settings.dockShape {
        case .dynamicIsland:
            let res = dynamicIslandFramesQuartz(
                on: screen,
                settings: settings,
                expanded: settings.dynamicIslandPinned,
                desiredExpandedWidth: desiredDockHeight
            )
            return (dock: res.island, stage: res.stage)

        case .radialOnly:
            let diameter = min(360, max(200, CGFloat(settings.radialRingDiameter)))
            let dock = CGRect(
                x: vis.midX - diameter / 2,
                y: vis.midY - diameter / 2,
                width: diameter,
                height: diameter
            ).integral
            return (dock, fullStage)
        }
    }

    public static func popDirection(
        for dock: CGRect,
        on screen: ScreenInfo,
        shape: DockShapeMode,
        islandPosition: DockEdgePosition = .top
    ) -> DockPopDirection {
        switch shape {
        case .dynamicIsland:
            switch islandPosition {
            case .top: return .down
            case .bottom: return .up
            case .left: return .right
            case .right: return .left
            }
        case .radialOnly:
            return .none
        }
    }

    // MARK: - Loop-Style Radial Menu Sector Math & Screen Clamping

    public static func radialSelectedIndex(
        from anchorAppKit: CGPoint,
        to currentAppKit: CGPoint,
        itemCount: Int,
        deadzoneRadius: CGFloat = 24
    ) -> (index: Int?, angleRadians: CGFloat, distance: CGFloat) {
        let dx = currentAppKit.x - anchorAppKit.x
        let dyDown = -(currentAppKit.y - anchorAppKit.y)
        let distance = hypot(dx, dyDown)
        let angle = atan2(dyDown, dx)

        guard itemCount > 0, distance >= deadzoneRadius else {
            return (nil, angle, distance)
        }

        let twoPi = CGFloat.pi * 2.0
        let step = twoPi / CGFloat(itemCount)
        var relative = angle - (-.pi / 2.0) + step / 2.0
        relative = relative.truncatingRemainder(dividingBy: twoPi)
        if relative < 0 { relative += twoPi }

        let idx = min(itemCount - 1, max(0, Int(floor(relative / step))))
        return (idx, angle, distance)
    }

    /// Target window frame (Quartz) for a Loop-style radial layout choice inside a base stage rect.
    public static func radialLayoutFrameQuartz(
        _ layout: RadialLayoutTarget,
        base: CGRect,
        screen: ScreenInfo,
        splitGap: CGFloat
    ) -> CGRect {
        let gap = max(0, splitGap)
        switch layout {
        case .stage:
            return base.integral

        case .leftHalf:
            return splitFrames(forStage: base, splitGap: gap).left

        case .rightHalf:
            return splitFrames(forStage: base, splitGap: gap).right

        case .topHalf:
            let topH = floor((base.height - gap) / 2)
            return CGRect(x: base.minX, y: base.minY, width: base.width, height: max(220, topH)).integral

        case .bottomHalf:
            let topH = floor((base.height - gap) / 2)
            let botH = base.height - gap - topH
            return CGRect(x: base.minX, y: base.minY + topH + gap, width: base.width, height: max(220, botH)).integral

        case .topLeftQuarter:
            let lr = splitFrames(forStage: base, splitGap: gap).left
            let topH = floor((base.height - gap) / 2)
            return CGRect(x: lr.minX, y: base.minY, width: lr.width, height: max(220, topH)).integral

        case .topRightQuarter:
            let rr = splitFrames(forStage: base, splitGap: gap).right
            let topH = floor((base.height - gap) / 2)
            return CGRect(x: rr.minX, y: base.minY, width: rr.width, height: max(220, topH)).integral

        case .bottomLeftQuarter:
            let lr = splitFrames(forStage: base, splitGap: gap).left
            let topH = floor((base.height - gap) / 2)
            let botH = base.height - gap - topH
            return CGRect(x: lr.minX, y: base.minY + topH + gap, width: lr.width, height: max(220, botH)).integral

        case .bottomRightQuarter:
            let rr = splitFrames(forStage: base, splitGap: gap).right
            let topH = floor((base.height - gap) / 2)
            let botH = base.height - gap - topH
            return CGRect(x: rr.minX, y: base.minY + topH + gap, width: rr.width, height: max(220, botH)).integral

        case .maximize:
            return screen.visibleFrameQuartz.integral

        case .center:
            let w = min(base.width, max(480, base.width * 0.72))
            let h = min(base.height, max(360, base.height * 0.78))
            return CGRect(x: base.midX - w / 2, y: base.midY - h / 2, width: w, height: h).integral
        }
    }

    /// Scales a layout rect anchored to its split edge (used by Ring + Modifier + Scroll resize).
    public static func scaledFrameQuartz(
        _ rect: CGRect,
        scale: CGFloat,
        within bounds: CGRect,
        anchor: RadialLayoutTarget
    ) -> CGRect {
        let s = min(1.0, max(0.45, scale))
        guard s < 0.999 else { return rect.integral }

        let targetW = max(320, round(rect.width * s))
        let targetH = max(240, round(rect.height * s))

        let x: CGFloat
        switch anchor {
        case .leftHalf, .topLeftQuarter, .bottomLeftQuarter:
            x = rect.minX
        case .rightHalf, .topRightQuarter, .bottomRightQuarter:
            x = rect.maxX - targetW
        default:
            x = rect.midX - targetW * 0.5
        }

        let y: CGFloat
        switch anchor {
        case .topHalf, .topLeftQuarter, .topRightQuarter:
            y = rect.minY
        case .bottomHalf, .bottomLeftQuarter, .bottomRightQuarter:
            y = rect.maxY - targetH
        default:
            y = rect.midY - targetH * 0.5
        }

        let clampedX = min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - targetW))
        let clampedY = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - targetH))
        return CGRect(x: clampedX, y: clampedY, width: targetW, height: targetH).integral
    }

    public static func adjustedWindowScale(
        current: CGFloat,
        pointerDeltaY: CGFloat
    ) -> CGFloat {
        let next = current + pointerDeltaY / 240.0
        return min(1.0, max(0.45, next))
    }

    public static func adjustedWindowScale(
        current: CGFloat,
        scrollDelta: CGFloat,
        precise: Bool
    ) -> CGFloat {
        let step: CGFloat = precise ? (scrollDelta / 180.0) : (scrollDelta > 0 ? 0.05 : -0.05)
        return min(1.0, max(0.45, current + step))
    }

    /// Loop-style 8-direction compass (4 halves + 4 quarters) + center deadzone.
    public static func loopSplitTarget(
        from anchorAppKit: CGPoint,
        to currentAppKit: CGPoint,
        deadzoneRadius: CGFloat = 24,
        centerDefault: RadialLayoutTarget = .maximize
    ) -> (target: RadialLayoutTarget, sectorIndex: Int?, angleDegrees: Double, isOuterRing: Bool) {
        let dx = currentAppKit.x - anchorAppKit.x
        let dyDown = -(currentAppKit.y - anchorAppKit.y)
        let distance = hypot(dx, dyDown)
        guard distance >= deadzoneRadius else {
            return (centerDefault, nil, 0, false)
        }

        let angle = atan2(dyDown, dx)
        let twoPi = CGFloat.pi * 2.0
        let step = twoPi / 8.0
        var relative = angle - (-.pi / 2.0) + step / 2.0
        relative = relative.truncatingRemainder(dividingBy: twoPi)
        if relative < 0 { relative += twoPi }

        let sector = min(7, max(0, Int(floor(relative / step))))
        let wedgeDeg = Double(sector) * 45.0

        let target: RadialLayoutTarget
        switch sector {
        case 0: target = .topHalf
        case 1: target = .topRightQuarter
        case 2: target = .rightHalf
        case 3: target = .bottomRightQuarter
        case 4: target = .bottomHalf
        case 5: target = .bottomLeftQuarter
        case 6: target = .leftHalf
        case 7: target = .topLeftQuarter
        default: target = centerDefault
        }
        return (target, sector, wedgeDeg, false)
    }

    public static func radialPanelRectAppKit(
        centeredAt anchorAppKit: CGPoint,
        panelSize: CGFloat,
        screens: [ScreenInfo]
    ) -> CGRect {
        let primaryH = screens.first(where: { $0.frameAppKit.origin == .zero })?.frameAppKit.height
            ?? screens.first?.frameAppKit.height
            ?? 1080
        let anchorQuartz = CGPoint(x: anchorAppKit.x, y: primaryH - anchorAppKit.y)
        let scr = screen(containingQuartzPoint: anchorQuartz, screens: screens)
        let vis = scr?.visibleFrameAppKit ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pad: CGFloat = 8
        let half = panelSize / 2.0
        let minCenterX = vis.minX + pad + half
        let maxCenterX = max(minCenterX, vis.maxX - pad - half)
        let minCenterY = vis.minY + pad + half
        let maxCenterY = max(minCenterY, vis.maxY - pad - half)

        let cx = min(max(anchorAppKit.x, minCenterX), maxCenterX)
        let cy = min(max(anchorAppKit.y, minCenterY), maxCenterY)
        return CGRect(x: cx - half, y: cy - half, width: panelSize, height: panelSize).integral
    }

    public static func expandRect(
        _ rect: CGRect,
        toward direction: DockPopDirection,
        by amount: CGFloat
    ) -> CGRect {
        guard amount > 0 else { return rect }
        switch direction {
        case .up:
            return CGRect(x: rect.minX, y: rect.minY - amount, width: rect.width, height: rect.height + amount)
        case .down:
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + amount)
        case .left:
            return CGRect(x: rect.minX - amount, y: rect.minY, width: rect.width + amount, height: rect.height)
        case .right:
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width + amount, height: rect.height)
        case .none:
            return rect
        }
    }

    public static func lockedStageFrameQuartz(on screen: ScreenInfo, settings: StageSettings) -> CGRect {
        dockAndStageFramesQuartz(
            on: screen,
            customDockOriginQuartz: nil,
            settings: settings,
            desiredDockHeight: 460
        ).stage
    }

    public static func lockedDockFrameQuartz(
        on screen: ScreenInfo,
        settings: StageSettings,
        desiredHeight: CGFloat
    ) -> CGRect {
        dockAndStageFramesQuartz(
            on: screen,
            customDockOriginQuartz: nil,
            settings: settings,
            desiredDockHeight: desiredHeight
        ).dock
    }

    // MARK: - 50/50 Split & Stage-Manager Card-Grid Tiling

    public static func splitFrames(forStage stage: CGRect, splitGap: CGFloat) -> (left: CGRect, right: CGRect) {
        let halfW = floor((stage.width - splitGap) / 2)
        let rightW = stage.width - splitGap - halfW
        let left = CGRect(
            x: stage.minX,
            y: stage.minY,
            width: max(320, halfW),
            height: stage.height
        ).integral
        let right = CGRect(
            x: left.maxX + splitGap,
            y: stage.minY,
            width: max(320, rightW),
            height: stage.height
        ).integral
        return (left, right)
    }

    public enum WindowSwitchAction: Equatable, Sendable {
        case preserveExisting
        case moveToScreenPreservingSize(CGRect)
        case fitToStage
    }

    public static func resolveWindowSwitchAction(
        autoFitWindowOnSwitch: Bool,
        pullCrossScreenAppsToIsland: Bool,
        existingFrameQuartz: CGRect?,
        windowScreenID: String?,
        dockScreen: ScreenInfo?,
        hasExplicitOverrideFrame: Bool,
        forceAlignToDockScreen: Bool
    ) -> WindowSwitchAction {
        if hasExplicitOverrideFrame || forceAlignToDockScreen {
            return .fitToStage
        }
        guard let frame = existingFrameQuartz, !frame.isEmpty else {
            return autoFitWindowOnSwitch ? .fitToStage : .preserveExisting
        }
        let isOnOtherScreen = (windowScreenID != nil && dockScreen != nil && windowScreenID != dockScreen!.id)
        if isOnOtherScreen {
            if !pullCrossScreenAppsToIsland {
                return .preserveExisting
            }
            if autoFitWindowOnSwitch {
                return .fitToStage
            }
            let vis = dockScreen!.visibleFrameQuartz
            let w = min(frame.width, vis.width)
            let h = min(frame.height, vis.height)
            let moved = CGRect(
                x: vis.midX - w / 2.0,
                y: vis.midY - h / 2.0,
                width: w,
                height: h
            ).integral
            return .moveToScreenPreservingSize(moved)
        }
        return autoFitWindowOnSwitch ? .fitToStage : .preserveExisting
    }

    public static func shouldPreserveExistingWindowFrame(
        policy: MultiScreenAppPolicy,
        windowScreenID: String?,
        dockScreenID: String?,
        hasExplicitOverrideFrame: Bool,
        forceAlignToDockScreen: Bool
    ) -> Bool {
        guard !hasExplicitOverrideFrame, !forceAlignToDockScreen else { return false }
        guard let windowScreenID else { return false }
        switch policy {
        case .followDockScreen:
            return false
        case .keepOriginalScreen:
            return true
        case .smartKeepOtherScreen:
            guard let dockScreenID else { return false }
            return windowScreenID != dockScreenID
        }
    }

    /// Returns `true` only when committing an app from the radial ring should apply an explicit
    /// resize/split/pinned fill frame instead of preserving the app's own screen and window geometry.
    public static func shouldPassOverrideFrameOnAppCommit(
        layout: RadialLayoutTarget,
        pinnedFillFrame: CGRect?,
        customWindowScale: CGFloat
    ) -> Bool {
        layout != .stage || pinnedFillFrame != nil || customWindowScale < 0.999
    }

    // MARK: - Dynamic Island Drag-to-Split & Unpin Drop Zone Geometry

    /// Maps a desktop drag pointer (Quartz coords) on `screen` to one of 9 split/tile targets
    /// (4 corners -> quarters, left/right strips -> halves, top/bottom middle -> halves, center -> maximize).
    public static func islandDragSplitTarget(atQuartzPoint point: CGPoint, on screen: ScreenInfo) -> RadialLayoutTarget {
        let vis = screen.visibleFrameQuartz
        guard vis.width > 1, vis.height > 1 else { return .maximize }
        let nx = min(1.0, max(0.0, (point.x - vis.minX) / vis.width))
        let ny = min(1.0, max(0.0, (point.y - vis.minY) / vis.height))

        let inLeftEdge = nx < 0.22
        let inRightEdge = nx > 0.78
        let inTopEdge = ny < 0.28
        let inBottomEdge = ny > 0.72

        if inLeftEdge && inTopEdge { return .topLeftQuarter }
        if inRightEdge && inTopEdge { return .topRightQuarter }
        if inLeftEdge && inBottomEdge { return .bottomLeftQuarter }
        if inRightEdge && inBottomEdge { return .bottomRightQuarter }

        if nx < 0.34 { return .leftHalf }
        if nx > 0.66 { return .rightHalf }

        if ny < 0.24 { return .topHalf }
        if ny > 0.76 { return .bottomHalf }

        return .maximize
    }

    /// Computes the floating Plan A Unpin Drop Zone frame (AppKit coords) anchored along the island's free edge.
    public static func islandUnpinZoneRectAppKit(
        forIslandFrameAppKit islandFrame: CGRect,
        edge: DockEdgePosition,
        screen: ScreenInfo,
        zoneSize: CGSize = CGSize(width: 46, height: 46),
        gap: CGFloat = 14
    ) -> CGRect {
        var origin: CGPoint
        switch edge {
        case .top:
            origin = CGPoint(
                x: islandFrame.midX - zoneSize.width * 0.5,
                y: islandFrame.minY - gap - zoneSize.height
            )
        case .bottom:
            origin = CGPoint(
                x: islandFrame.midX - zoneSize.width * 0.5,
                y: islandFrame.maxY + gap
            )
        case .left:
            origin = CGPoint(
                x: islandFrame.maxX + gap,
                y: islandFrame.midY - zoneSize.height * 0.5
            )
        case .right:
            origin = CGPoint(
                x: islandFrame.minX - gap - zoneSize.width,
                y: islandFrame.midY - zoneSize.height * 0.5
            )
        }

        let safe = screen.visibleFrameAppKit.insetBy(dx: 8, dy: 8)
        let maxX = max(safe.minX, safe.maxX - zoneSize.width)
        let maxY = max(safe.minY, safe.maxY - zoneSize.height)
        origin.x = min(max(origin.x, safe.minX), maxX)
        origin.y = min(max(origin.y, safe.minY), maxY)
        return CGRect(origin: origin, size: zoneSize).integral
    }

    /// Computes the non-activating floating panel frame, inner capsule frame, and normalized cursor anchor X ratio
    /// for Cursor Island summoned around `anchorAppKit` on `screen`.
    public static func cursorIslandFrameAppKit(
        anchorAppKit: CGPoint,
        islandSize: CGSize,
        topHeadroom: CGFloat,
        screen: ScreenInfo,
        margin: CGFloat = 12
    ) -> (panel: CGRect, capsule: CGRect, anchorRatioX: CGFloat) {
        let vis = screen.visibleFrameAppKit
        let maxAvailW = max(120, vis.width - margin * 2)
        let maxAvailH = max(44, vis.height - margin * 2 - topHeadroom)
        let clampedW = min(max(120, islandSize.width), maxAvailW)
        let clampedH = min(max(44, islandSize.height), maxAvailH)

        let minX = vis.minX + margin
        let maxX = max(minX, vis.maxX - margin - clampedW)
        let minY = vis.minY + margin
        let maxY = max(minY, vis.maxY - margin - clampedH - topHeadroom)

        let rawX = anchorAppKit.x - clampedW * 0.5
        let rawY = anchorAppKit.y - clampedH * 0.5
        let capsuleX = min(max(rawX, minX), maxX)
        let capsuleY = min(max(rawY, minY), maxY)

        let capsule = CGRect(x: capsuleX, y: capsuleY, width: clampedW, height: clampedH).integral
        let panel = CGRect(x: capsule.minX, y: capsule.minY, width: capsule.width, height: capsule.height + topHeadroom).integral
        let anchorRatioX = min(0.92, max(0.08, (anchorAppKit.x - capsule.minX) / max(1, capsule.width)))
        return (panel: panel, capsule: capsule, anchorRatioX: anchorRatioX)
    }

    /// Returns true only when `pointAppKit` physically touches the visible collapsed Dynamic Island body,
    /// excluding concave outer flare wings so adjacent menu-bar items never trigger expansion by accident.
    public static func collapsedDynamicIslandContains(
        pointAppKit: CGPoint,
        backgroundFrameAppKit: CGRect,
        edge: DockEdgePosition,
        topFlare: CGFloat = 9
    ) -> Bool {
        guard backgroundFrameAppKit.contains(pointAppKit) else { return false }
        let span = edge.isVertical ? backgroundFrameAppKit.height : backgroundFrameAppKit.width
        let flare = min(topFlare, span * 0.14)
        if edge.isVertical {
            return pointAppKit.y >= backgroundFrameAppKit.minY + flare
                && pointAppKit.y <= backgroundFrameAppKit.maxY - flare
        } else {
            return pointAppKit.x >= backgroundFrameAppKit.minX + flare
                && pointAppKit.x <= backgroundFrameAppKit.maxX - flare
        }
    }

    // MARK: - Keyless Window Drag Snap Geometry

    public enum WindowSnapZone: String, CaseIterable, Equatable, Hashable, Sendable {
        case leftHalf = "left_half"
        case rightHalf = "right_half"
        case topLeftQuarter = "top_left_quarter"
        case topRightQuarter = "top_right_quarter"
        case bottomLeftQuarter = "bottom_left_quarter"
        case bottomRightQuarter = "bottom_right_quarter"
        case leftTwoThirds = "left_two_thirds"
        case rightOneThird = "right_one_third"
        case fullScreen = "full_screen"

        public var label: String {
            switch self {
            case .leftHalf: return L10n.t("左半屏", "Left Half")
            case .rightHalf: return L10n.t("右半屏", "Right Half")
            case .topLeftQuarter: return L10n.t("左上 1/4", "Top-Left")
            case .topRightQuarter: return L10n.t("右上 1/4", "Top-Right")
            case .bottomLeftQuarter: return L10n.t("左下 1/4", "Bottom-Left")
            case .bottomRightQuarter: return L10n.t("右下 1/4", "Bottom-Right")
            case .leftTwoThirds: return L10n.t("左 2/3", "Left 2/3")
            case .rightOneThird: return L10n.t("右 1/3", "Right 1/3")
            case .fullScreen: return L10n.t("100% 全屏", "Full Screen")
            }
        }

        public var complementaryZone: WindowSnapZone {
            switch self {
            case .leftHalf: return .rightHalf
            case .rightHalf: return .leftHalf
            case .leftTwoThirds: return .rightOneThird
            case .rightOneThird: return .leftTwoThirds
            case .topLeftQuarter: return .bottomLeftQuarter
            case .bottomLeftQuarter: return .topLeftQuarter
            case .topRightQuarter: return .bottomRightQuarter
            case .bottomRightQuarter: return .topRightQuarter
            case .fullScreen: return .fullScreen
            }
        }

        public var isLeftSide: Bool {
            self == .leftHalf || self == .leftTwoThirds
        }

        public var isRightSide: Bool {
            self == .rightHalf || self == .rightOneThird
        }

        public var scrollCycledZone: WindowSnapZone? {
            switch self {
            case .leftHalf: return .leftTwoThirds
            case .leftTwoThirds: return .leftHalf
            case .rightHalf: return .rightOneThird
            case .rightOneThird: return .rightHalf
            default: return nil
            }
        }
    }

    public struct TopSnapBarTile: Equatable, Sendable {
        public let zone: WindowSnapZone
        /// Normalized frame inside the card (0...1, top-left origin).
        public let normalizedRect: CGRect

        public init(zone: WindowSnapZone, normalizedRect: CGRect) {
            self.zone = zone
            self.normalizedRect = normalizedRect
        }
    }

    public struct TopSnapBarLayoutCard: Equatable, Sendable {
        public let id: String
        public let tiles: [TopSnapBarTile]

        public init(id: String, tiles: [TopSnapBarTile]) {
            self.id = id
            self.tiles = tiles
        }
    }

    public static let topSnapBarCards: [TopSnapBarLayoutCard] = [
        TopSnapBarLayoutCard(
            id: "halves",
            tiles: [
                TopSnapBarTile(zone: .leftHalf, normalizedRect: CGRect(x: 0, y: 0, width: 0.5, height: 1.0)),
                TopSnapBarTile(zone: .rightHalf, normalizedRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1.0))
            ]
        ),
        TopSnapBarLayoutCard(
            id: "two_one",
            tiles: [
                TopSnapBarTile(zone: .leftTwoThirds, normalizedRect: CGRect(x: 0, y: 0, width: 0.64, height: 1.0)),
                TopSnapBarTile(zone: .rightOneThird, normalizedRect: CGRect(x: 0.64, y: 0, width: 0.36, height: 1.0))
            ]
        ),
        TopSnapBarLayoutCard(
            id: "full_screen",
            tiles: [
                TopSnapBarTile(zone: .fullScreen, normalizedRect: CGRect(x: 0, y: 0, width: 1.0, height: 1.0))
            ]
        ),
        TopSnapBarLayoutCard(
            id: "left_and_right_stack",
            tiles: [
                TopSnapBarTile(zone: .leftHalf, normalizedRect: CGRect(x: 0, y: 0, width: 0.5, height: 1.0)),
                TopSnapBarTile(zone: .topRightQuarter, normalizedRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
                TopSnapBarTile(zone: .bottomRightQuarter, normalizedRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
            ]
        ),
        TopSnapBarLayoutCard(
            id: "quarters",
            tiles: [
                TopSnapBarTile(zone: .topLeftQuarter, normalizedRect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)),
                TopSnapBarTile(zone: .topRightQuarter, normalizedRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
                TopSnapBarTile(zone: .bottomLeftQuarter, normalizedRect: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)),
                TopSnapBarTile(zone: .bottomRightQuarter, normalizedRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
            ]
        )
    ]

    /// Detects screen-edge/corner snap zones during a keyless window drag (strictly Cursor-Only).
    /// Triggers when the pointer enters the outer `edgeStrip` band (default 200pt, with 14pt pullback hysteresis).
    /// Window-body overflow is intentionally ignored so wide windows placed near center never snap accidentally.
    /// Top/bottom 25% of each edge map to 1/4 quarters; the middle 50% maps to 1/2 half.
    /// Deliberately excludes top-center maximize to respect macOS double-click zoom and Spaces gesture.
    public static func windowDragEdgeSnapZone(
        atQuartzPoint point: CGPoint,
        on screen: ScreenInfo,
        edgeStrip: CGFloat = 200,
        edgeWidthFraction: CGFloat = 0,
        cornerFraction: CGFloat = 0.25,
        currentZone: WindowSnapZone? = nil,
        windowFrameQuartz: CGRect? = nil
    ) -> WindowSnapZone? {
        _ = windowFrameQuartz
        let vis = screen.visibleFrameQuartz
        guard vis.width > 1, vis.height > 1 else { return nil }
        let cornerH = vis.height * cornerFraction
        let hysteresis: CGFloat = 14
        let effectiveEdgeStrip = max(edgeStrip, vis.width * edgeWidthFraction)
        let wasLeftEdge = currentZone.map { $0.isLeftSide || $0 == .topLeftQuarter || $0 == .bottomLeftQuarter } ?? false
        let wasRightEdge = currentZone.map { $0.isRightSide || $0 == .topRightQuarter || $0 == .bottomRightQuarter } ?? false

        let leftThreshold = vis.minX + effectiveEdgeStrip + (wasLeftEdge ? hysteresis : 0)
        let rightThreshold = vis.maxX - effectiveEdgeStrip - (wasRightEdge ? hysteresis : 0)

        if point.x <= leftThreshold {
            if point.y <= vis.minY + cornerH {
                return .topLeftQuarter
            }
            if point.y >= vis.maxY - cornerH {
                return .bottomLeftQuarter
            }
            if let currentZone, currentZone.isLeftSide {
                return currentZone
            }
            return .leftHalf
        }
        if point.x >= rightThreshold {
            if point.y <= vis.minY + cornerH {
                return .topRightQuarter
            }
            if point.y >= vis.maxY - cornerH {
                return .bottomRightQuarter
            }
            if let currentZone, currentZone.isRightSide {
                return currentZone
            }
            return .rightHalf
        }
        return nil
    }

    /// Returns true when another display shares the given left or right vertical boundary of `screen`.
    public static func screenEdgeHasAdjacentDisplay(
        isLeftEdge: Bool,
        on screen: ScreenInfo,
        allScreens: [ScreenInfo]
    ) -> Bool {
        let full = screen.frameQuartz
        for other in allScreens where other.id != screen.id {
            let otherFull = other.frameQuartz
            let verticalOverlap = min(full.maxY, otherFull.maxY) - max(full.minY, otherFull.minY)
            guard verticalOverlap > 24 else { continue }
            if isLeftEdge {
                if abs(otherFull.maxX - full.minX) <= 8 { return true }
            } else {
                if abs(otherFull.minX - full.maxX) <= 8 { return true }
            }
        }
        return false
    }

    /// Trigger delay for left/right screen-edge window snap:
    /// - Rejects drags that started near the same edge unless the user pushes outward >= 4pt or hits the physical bezel.
    /// - Shared multi-monitor seam: `0.18s` dwell so cross-monitor drags pass silently.
    /// - Outer screen physical bezel (`<= 6pt`): `0.035s`; outer near-edge comfort band: `0.055s`.
    public static func windowDragEdgeSnapTriggerDelay(
        atQuartzPoint point: CGPoint,
        dragStartQuartz: CGPoint,
        on screen: ScreenInfo,
        allScreens: [ScreenInfo],
        edgeZone: WindowSnapZone,
        edgeStrip: CGFloat = 200
    ) -> TimeInterval? {
        let vis = screen.visibleFrameQuartz
        let full = screen.frameQuartz
        let isLeft = edgeZone.isLeftSide || edgeZone == .topLeftQuarter || edgeZone == .bottomLeftQuarter
        let nearStartBand = max(18, edgeStrip + 4)

        let isAtPhysicalBezel: Bool
        if isLeft {
            isAtPhysicalBezel = point.x <= full.minX + 6
            let startedNearEdge = full.contains(dragStartQuartz) && dragStartQuartz.x <= vis.minX + nearStartBand
            let pushedOutward = (dragStartQuartz.x - point.x) >= 4
            if startedNearEdge && !pushedOutward && !isAtPhysicalBezel {
                return nil
            }
        } else {
            isAtPhysicalBezel = point.x >= full.maxX - 6
            let startedNearEdge = full.contains(dragStartQuartz) && dragStartQuartz.x >= vis.maxX - nearStartBand
            let pushedOutward = (point.x - dragStartQuartz.x) >= 4
            if startedNearEdge && !pushedOutward && !isAtPhysicalBezel {
                return nil
            }
        }

        let hasAdjacent = screenEdgeHasAdjacentDisplay(isLeftEdge: isLeft, on: screen, allScreens: allScreens)
        if hasAdjacent {
            return 0.18
        }
        return isAtPhysicalBezel ? 0.035 : 0.055
    }

    public static func windowSnapFrameQuartz(
        for zone: WindowSnapZone,
        on screen: ScreenInfo,
        outerMargin: CGFloat,
        splitGap: CGFloat
    ) -> CGRect {
        let stage = fullStageFrameQuartz(on: screen, margin: outerMargin)
        let gap = max(0, splitGap)
        let halfW = floor((stage.width - gap) * 0.5)
        let halfH = floor((stage.height - gap) * 0.5)
        let rightX = stage.minX + halfW + gap
        let rightW = stage.maxX - rightX
        let bottomY = stage.minY + halfH + gap
        let bottomH = stage.maxY - bottomY

        let leftTwoW = floor((stage.width - gap) * 0.65)
        let rightOneX = stage.minX + leftTwoW + gap
        let rightOneW = stage.maxX - rightOneX

        switch zone {
        case .leftHalf:
            return CGRect(x: stage.minX, y: stage.minY, width: halfW, height: stage.height).integral
        case .rightHalf:
            return CGRect(x: rightX, y: stage.minY, width: rightW, height: stage.height).integral
        case .topLeftQuarter:
            return CGRect(x: stage.minX, y: stage.minY, width: halfW, height: halfH).integral
        case .topRightQuarter:
            return CGRect(x: rightX, y: stage.minY, width: rightW, height: halfH).integral
        case .bottomLeftQuarter:
            return CGRect(x: stage.minX, y: bottomY, width: halfW, height: bottomH).integral
        case .bottomRightQuarter:
            return CGRect(x: rightX, y: bottomY, width: rightW, height: bottomH).integral
        case .leftTwoThirds:
            return CGRect(x: stage.minX, y: stage.minY, width: leftTwoW, height: stage.height).integral
        case .rightOneThird:
            return CGRect(x: rightOneX, y: stage.minY, width: rightOneW, height: stage.height).integral
        case .fullScreen:
            return screen.frameQuartz.integral
        }
    }

    public static func pairedSplitFramesQuartz(
        splitRatio: CGFloat,
        on screen: ScreenInfo,
        outerMargin: CGFloat,
        splitGap: CGFloat
    ) -> (left: CGRect, right: CGRect, dividerX: CGFloat) {
        let stage = fullStageFrameQuartz(on: screen, margin: outerMargin)
        let gap = max(0, splitGap)
        let clampedRatio = min(0.75, max(0.25, splitRatio))
        let leftW = floor((stage.width - gap) * clampedRatio)
        let rightX = stage.minX + leftW + gap
        let rightW = max(120, stage.maxX - rightX)
        let leftRect = CGRect(x: stage.minX, y: stage.minY, width: leftW, height: stage.height).integral
        let rightRect = CGRect(x: rightX, y: stage.minY, width: rightW, height: stage.height).integral
        let dividerX = leftRect.maxX + gap * 0.5
        return (leftRect, rightRect, dividerX)
    }

    public static let topSnapBarSize = CGSize(width: 648, height: 100)
    public static let topSnapBarCornerRadius: CGFloat = 30
    public static let topSnapBarPadding: CGFloat = 16
    /// Concentric with the bar: outer radius minus the padding between them.
    public static let topSnapBarCardCornerRadius: CGFloat = topSnapBarCornerRadius - topSnapBarPadding

    public static func topSnapBarFrameQuartz(on screen: ScreenInfo) -> CGRect {
        let vis = screen.visibleFrameQuartz
        let barSize = topSnapBarSize
        let x = round(vis.midX - barSize.width * 0.5)
        let y = round(vis.minY + 8)
        return CGRect(origin: CGPoint(x: x, y: y), size: barSize)
    }

    public static func topSnapBarTriggerContains(quartzPoint point: CGPoint, on screen: ScreenInfo) -> Bool {
        let vis = screen.visibleFrameQuartz
        let triggerBottomY = max(vis.minY + 2, screen.frameQuartz.minY + 8)
        return abs(point.x - vis.midX) <= 220
            && point.y >= screen.frameQuartz.minY
            && point.y <= triggerBottomY
    }

    /// Two-tier trigger timing for Top Snap Bar (Plan A):
    /// - Rejects normal upward window nudges below the menu bar (`point.y > triggerBottomY`) and
    ///   horizontal slides along the top edge without upward push.
    /// - Physical top 4pt edge: near-instant `0.04s` trigger.
    /// - Menu-bar lower band: gentle `0.14s` dwell to prevent accidental brush triggers.
    public static func topSnapBarTriggerDelay(
        quartzPoint point: CGPoint,
        dragStartQuartz: CGPoint,
        on screen: ScreenInfo
    ) -> TimeInterval? {
        guard topSnapBarTriggerContains(quartzPoint: point, on: screen) else { return nil }
        let vis = screen.visibleFrameQuartz
        let isAtPhysicalTop = point.y <= screen.frameQuartz.minY + 4
        let startedBelowBarEdge = dragStartQuartz.y > max(vis.minY + 10, screen.frameQuartz.minY + 16)
        let movedUpwardIntoEdge = (dragStartQuartz.y - point.y) >= 8
        guard startedBelowBarEdge || movedUpwardIntoEdge || isAtPhysicalTop else {
            return nil
        }
        return isAtPhysicalTop ? 0.04 : 0.14
    }

    /// Computes each miniature display card inside `barSize` (`~16:10` Apple notebook display proportion).
    public static func topSnapBarCardRects(in barSize: CGSize) -> [(cardIndex: Int, id: String, rect: CGRect)] {
        let cards = topSnapBarCards
        guard !cards.isEmpty else { return [] }
        let padX = topSnapBarPadding
        let padY = topSnapBarPadding
        let cardGap: CGFloat = 16
        let availW = max(1, barSize.width - padX * 2 - cardGap * CGFloat(cards.count - 1))
        let cardW = availW / CGFloat(cards.count)
        let cardH = max(1, barSize.height - padY * 2)

        return cards.enumerated().map { idx, card in
            let x = padX + CGFloat(idx) * (cardW + cardGap)
            return (idx, card.id, CGRect(x: x, y: padY, width: cardW, height: cardH))
        }
    }

    /// Computes exact top-left local tile rectangles inside each miniature card so SwiftUI drawing and hit-testing align 1:1.
    public static func topSnapBarTileRects(in barSize: CGSize) -> [(cardIndex: Int, tileIndex: Int, zone: WindowSnapZone, rect: CGRect)] {
        let cards = topSnapBarCards
        let cardRects = topSnapBarCardRects(in: barSize)
        guard !cards.isEmpty, cards.count == cardRects.count else { return [] }
        let tileGap: CGFloat = 4

        var result: [(cardIndex: Int, tileIndex: Int, zone: WindowSnapZone, rect: CGRect)] = []
        for (cardIdx, card) in cards.enumerated() {
            let inner = cardRects[cardIdx].rect
            for (tileIdx, tile) in card.tiles.enumerated() {
                let n = tile.normalizedRect
                let insetLeft: CGFloat = n.minX > 0.001 ? tileGap * 0.5 : 0
                let insetRight: CGFloat = n.maxX < 0.999 ? tileGap * 0.5 : 0
                let insetTop: CGFloat = n.minY > 0.001 ? tileGap * 0.5 : 0
                let insetBottom: CGFloat = n.maxY < 0.999 ? tileGap * 0.5 : 0
                let rect = CGRect(
                    x: inner.minX + n.minX * inner.width + insetLeft,
                    y: inner.minY + n.minY * inner.height + insetTop,
                    width: max(4, n.width * inner.width - insetLeft - insetRight),
                    height: max(4, n.height * inner.height - insetTop - insetBottom)
                )
                result.append((cardIdx, tileIdx, tile.zone, rect))
            }
        }
        return result
    }

    public static func topSnapBarHitTile(
        quartzPoint point: CGPoint,
        barFrameQuartz: CGRect
    ) -> (cardIndex: Int, zone: WindowSnapZone)? {
        guard barFrameQuartz.contains(point) else { return nil }
        let local = CGPoint(x: point.x - barFrameQuartz.minX, y: point.y - barFrameQuartz.minY)
        for item in topSnapBarTileRects(in: barFrameQuartz.size) {
            if item.rect.insetBy(dx: -2, dy: -2).contains(local) {
                return (item.cardIndex, item.zone)
            }
        }
        return nil
    }
}
