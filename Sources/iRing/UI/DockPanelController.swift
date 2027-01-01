import iRingCore
import AppKit
import QuartzCore
import SwiftUI

/// Live pointer coordinates inside the Dock panel (top-left SwiftUI space) and 120Hz spring expand progress.
@MainActor
public final class DockInteractionState: ObservableObject {
    @Published public var pointerInPanel: CGPoint? = nil
    @Published public var islandExpandProgress: CGFloat = 0.0
    @Published public var draggingBundleID: String? = nil
    @Published public var quitFlashBundleID: String? = nil
    public var isDraggingAppIcon: Bool { draggingBundleID != nil }
    // Keep the tray layout stable while the shell springs open and closed.
    var expandedSize: CGSize = .zero
    public var cellCentersInPanel: [String: CGPoint] = [:]
    public init() {}
}

/// While the island springs, the panel stays at a fixed oversized "canvas" and the island's
/// visible rect (top-left SwiftUI coordinates inside the panel) animates here instead of
/// resizing the NSWindow every frame. `nil` means the island fills the panel.
@MainActor
public final class DockCanvasState: ObservableObject {
    @Published public var islandRect: CGRect? = nil
    public init() {}
}

/// Positions the Dock content inside the (possibly oversized) panel canvas.
struct DockCanvasHost<Content: View>: View {
    @ObservedObject var canvas: DockCanvasState
    let content: Content

    var body: some View {
        // A single view structure for both states: switching between an if/else pair would
        // give DockView a new identity and reset its @State (hover, cell centers, namespace)
        // at the start and end of every animation.
        GeometryReader { geo in
            let rect = canvas.islandRect ?? CGRect(origin: .zero, size: geo.size)
            content
                .frame(width: rect.width, height: rect.height)
                .clipped()
                .position(x: rect.midX, y: rect.midY)
        }
    }
}

/// Non-activating borderless panel hosting the macOS 26 Liquid Glass Dock without stealing typing focus.
public final class StageDockPanel: NSPanel {
    public var onPointerActivity: (() -> Void)?

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.isMovableByWindowBackground = false
        self.hidesOnDeactivate = false
        self.worksWhenModal = false
        self.acceptsMouseMovedEvents = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.animationBehavior = .none
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerActivity?()
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerActivity?()
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerActivity?()
    }
}

@MainActor
public final class DockPanelController: NSObject {
    public let panel: StageDockPanel
    private let coordinator: StageCoordinator
    private let interactionState = DockInteractionState()
    private let canvasState = DockCanvasState()
    /// AppKit frame of the oversized panel canvas while a spring is running (nil when settled).
    private var canvasRect: CGRect?
    /// AppKit frame of the island as the user sees it (differs from `panel.frame` mid-animation).
    private var visibleIslandFrame: CGRect = .zero

    private var settingsWindow: NSWindow?
    private var addAppWindow: NSWindow?
    private let appManagerState = AppManagerWindowState()
    private var onboardingWindow: NSWindow?
    private var onboardingEdgeShowcasePanel: NSPanel?
    private var onboardingEdgeShowcaseDelayWork: DispatchWorkItem?
    private var islandDragController: IslandDragSplitController!
    private let windowStrip: IslandWindowStripController
    private var hoveredEdgeAppBundleID: String? = nil
    private var quitKey = EdgeDockQuitKey()
    private var quitKeyExpiry: DispatchWorkItem?
    nonisolated(unsafe) private var scrollEventMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    private var lastWheelSwitchUptime: TimeInterval = 0
    /// Scroll distance gathered toward the next app switch (precise/trackpad scrolling).
    private var wheelSwitchAccumulator: CGFloat = 0

    private var islandExpandWorkItem: DispatchWorkItem?
    private var islandCollapseWorkItem: DispatchWorkItem?
    private var autoHideRetractWorkItem: DispatchWorkItem?
    private var hoverExitWorkItem: DispatchWorkItem?
    private var screenFollowWorkItem: DispatchWorkItem?

    // 120Hz Apple Spring Physics state (AppKit coordinates)
    private var springDisplayLink: CADisplayLink?
    private var lastSpringTimestamp: CFTimeInterval?
    private var springMidX: CGFloat = 0
    private var springMidY: CGFloat = 0
    private var springW: CGFloat = 64
    private var springH: CGFloat = 30
    private var targetMidX: CGFloat = 0
    private var targetMidY: CGFloat = 0
    private var targetW: CGFloat = 64
    private var targetH: CGFloat = 30
    private var velMidX: CGFloat = 0
    private var velMidY: CGFloat = 0
    private var velW: CGFloat = 0
    private var velH: CGFloat = 0
    private var springProgress: CGFloat = 0
    private var targetProgress: CGFloat = 0
    private var velProgress: CGFloat = 0
    // Staggered springs: the axis along the docking edge leads, the perpendicular axis and
    // the content progress follow slightly behind (reversed on collapse).
    private var majorOmega: CGFloat = 20
    private var majorDamping: CGFloat = 0.82
    private var minorOmega: CGFloat = 20
    private var minorDamping: CGFloat = 0.82
    private var progressOmega: CGFloat = 20
    private var progressDamping: CGFloat = 0.88
    private var pinnedAnchorEdge: DockEdgePosition? = nil
    private var pinnedAnchorCoord: CGFloat = 0
    private var lastAnimatedEdge: DockEdgePosition
    private var lastAnimatedScreenID: String?
    private var hasInitializedSpringState = false
    /// True while one of our menus (the island "…" menu) is open; the island must not collapse
    /// underneath it, or the menu's anchor disappears and the island looks like it vanished.
    private var isMenuTracking = false
    private var onboardingCloseDelegate: OnboardingWindowCloseDelegate?
    nonisolated(unsafe) private var menuTrackingObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var screenParamsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var onboardingAppActivationObserver: NSObjectProtocol?

    public init(coordinator: StageCoordinator) {
        self.coordinator = coordinator
        self.lastAnimatedEdge = coordinator.settings.islandPosition
        self.lastAnimatedScreenID = coordinator.pinnedScreenID
        self.interactionState.islandExpandProgress = (coordinator.isDynamicIslandExpanded || coordinator.settings.dynamicIslandPinned) ? 1.0 : 0.0
        self.springProgress = self.interactionState.islandExpandProgress
        self.targetProgress = self.interactionState.islandExpandProgress

        let initialRect = NSRect(x: 16, y: 200, width: coordinator.settings.dockWidth, height: 480)
        self.panel = StageDockPanel(contentRect: initialRect)
        self.islandDragController = IslandDragSplitController(coordinator: coordinator, interactionState: interactionState, isEdgeDock: true)
        self.windowStrip = IslandWindowStripController(coordinator: coordinator)
        super.init()

        self.islandDragController.onDragFinished = { [weak self] in
            guard let self else { return }
            self.windowStrip.finishCardDragAndHide()
            self.processPointerLocation()
        }
        setupWindowStripController()
        setupGlassContent()
        bindCoordinatorCallbacks()
        bindQuitKey()
        applyWindowLevel(isTopDynamicIsland: coordinator.settings.islandCoversMenuBar)
        let attachMonitors = StageCoordinator.shouldAttachEdgeIslandMouseMonitors(
            dockShape: coordinator.settings.dockShape,
            isStageHidden: coordinator.isStageHidden,
            isDisplayAsleep: coordinator.isDisplayAsleep
        )
        setMouseTrackingMonitorsActive(coordinator.isAccessibilityTrusted && attachMonitors)
        installMenuTrackingObservers()
        installScreenParametersObserver()
    }

    private func setupWindowStripController() {
        windowStrip.onFocusWindow = { [weak self] app, win, ax in
            guard let self else { return }
            if !self.coordinator.settings.dynamicIslandPinned {
                self.coordinator.setDynamicIslandExpanded(false)
            }
            self.windowStrip.hide(animated: true, force: true)
            self.coordinator.focusSpecificWindow(
                bundleID: app.bundleIdentifier,
                pid: win.pid,
                window: ax,
                fallbackFrameQuartz: win.frameQuartz
            )
        }
        windowStrip.onCloseWindow = { [weak self] app, win, ax in
            guard let self else { return }
            self.playWindowCloseFeedback()
            self.coordinator.closeSpecificWindow(
                bundleID: app.bundleIdentifier,
                pid: win.pid,
                window: ax,
                fallbackFrameQuartz: win.frameQuartz
            )
        }
        windowStrip.onBeginWindowDrag = { [weak self] app, win, ax, mouseAppKit in
            guard let self else { return }
            self.dismissOnboardingEdgeIslandShowcaseOverlay()
            let target = IslandDragTargetWindow(
                pid: win.pid,
                axWindow: ax,
                fallbackFrameQuartz: win.frameQuartz.isEmpty ? nil : win.frameQuartz,
                title: win.displayTitle
            )
            self.islandDragController.beginDrag(
                item: app,
                startMouseAppKit: mouseAppKit,
                islandFrameAppKit: self.currentBackgroundFrame,
                panelFrameAppKit: self.currentVisibleFrame,
                islandEdge: self.coordinator.settings.islandPosition,
                targetWindow: target
            )
        }
        windowStrip.onUpdateWindowDrag = { [weak self] mouseAppKit in
            guard let self else { return }
            self.islandDragController.updateDrag(
                mouseAppKit: mouseAppKit,
                islandFrameAppKit: self.currentBackgroundFrame,
                panelFrameAppKit: self.currentVisibleFrame
            )
        }
        windowStrip.onEndWindowDrag = { [weak self] mouseAppKit in
            self?.islandDragController.endDrag(mouseAppKit: mouseAppKit)
        }
    }

    private func playWindowCloseFeedback() {
        if coordinator.settings.cursorIslandSoundEffects { InterfaceSound.poof() }
        if coordinator.settings.radialHapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private func installScreenParametersObserver() {
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.finishSpringImmediately()
                self.coordinator.syncDockFrame(animated: false)
            }
        }
    }

    private func installMenuTrackingObservers() {
        let center = NotificationCenter.default
        menuTrackingObservers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isMenuTracking = true
                self.islandCollapseWorkItem?.cancel()
                self.islandCollapseWorkItem = nil
            }
        })
        menuTrackingObservers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isMenuTracking = false
                // Re-evaluate hover now that the menu is gone (collapses if the pointer left).
                self.processPointerLocation()
            }
        })
    }

    deinit {
        springDisplayLink?.invalidate()
        for token in menuTrackingObservers {
            NotificationCenter.default.removeObserver(token)
        }
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
        }
        if let onboardingAppActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(onboardingAppActivationObserver)
        }
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func setupGlassContent() {
        let rootView = DockCanvasHost(
            canvas: canvasState,
            content: DockView(
                coordinator: coordinator,
                interactionState: interactionState,
                currentDockSize: { [weak self] in self?.currentVisibleFrame.size ?? CGSize(width: 64, height: 420) },
                currentPanelFrameAppKit: { [weak self] in self?.currentVisibleFrame ?? .zero },
                onOpenAddApp: { [weak self] in self?.showAddAppWindow(initialTab: .island) },
                onOpenSettings: { [weak self] in self?.showSettingsWindow() },
                onBeginIconDrag: { [weak self] item, mouseAppKit in
                    guard let self else { return }
                    self.dismissOnboardingEdgeIslandShowcaseOverlay()
                    let selectedWin = self.windowStrip.activeHighlightedWindow()
                    let targetWindow: IslandDragTargetWindow? = if let selectedWin,
                                                                   selectedWin.item.bundleID == item.bundleIdentifier {
                        IslandDragTargetWindow(
                            pid: selectedWin.item.pid,
                            axWindow: selectedWin.axElement,
                            fallbackFrameQuartz: selectedWin.item.frameQuartz.isEmpty ? nil : selectedWin.item.frameQuartz,
                            title: selectedWin.item.displayTitle
                        )
                    } else {
                        nil
                    }
                    self.windowStrip.hide(animated: false, force: true)
                    self.islandDragController.beginDrag(
                        item: item,
                        startMouseAppKit: mouseAppKit,
                        islandFrameAppKit: self.currentBackgroundFrame,
                        panelFrameAppKit: self.currentVisibleFrame,
                        islandEdge: self.coordinator.settings.islandPosition,
                        targetWindow: targetWindow
                    )
                },
                onUpdateIconDrag: { [weak self] mouseAppKit in
                    guard let self else { return }
                    self.islandDragController.updateDrag(
                        mouseAppKit: mouseAppKit,
                        islandFrameAppKit: self.currentBackgroundFrame,
                        panelFrameAppKit: self.currentVisibleFrame
                    )
                },
                onEndIconDrag: { [weak self] mouseAppKit in
                    self?.islandDragController.endDrag(mouseAppKit: mouseAppKit)
                },
                onSelectWindowOverride: { [weak self] item in
                    guard let self,
                          let selectedWin = self.windowStrip.activeHighlightedWindow(),
                          selectedWin.item.bundleID == item.bundleIdentifier
                    else { return false }
                    self.windowStrip.hide(animated: true, force: true)
                    if !self.coordinator.settings.dynamicIslandPinned {
                        self.coordinator.setDynamicIslandExpanded(false)
                    }
                    self.coordinator.focusSpecificWindow(
                        bundleID: item.bundleIdentifier,
                        pid: selectedWin.item.pid,
                        window: selectedWin.axElement,
                        fallbackFrameQuartz: selectedWin.item.frameQuartz
                    )
                    return true
                }
            )
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = panel.contentRect(forFrameRect: panel.frame)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.shadowOpacity = 0
        panel.onPointerActivity = { [weak self] in
            self?.processPointerLocation()
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: panel,
            userInfo: nil
        )
        hostingView.addTrackingArea(trackingArea)
        panel.contentView = hostingView
    }

    private func applyWindowLevel(isTopDynamicIsland: Bool) {
        if isTopDynamicIsland {
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        } else {
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        }
    }

    private func bindCoordinatorCallbacks() {
        coordinator.onDockWindowLevelShouldUpdate = { [weak self] isTopDynamicIsland in
            self?.applyWindowLevel(isTopDynamicIsland: isTopDynamicIsland)
        }

        coordinator.onDockFrameShouldUpdate = { [weak self] targetAppKitFrame, animated in
            self?.animateDockFrame(to: targetAppKitFrame, animated: animated)
        }

        coordinator.onDockVisibilityShouldChange = { [weak self] visible in
            guard let self = self else { return }
            if visible {
                self.panel.alphaValue = 1.0
                self.panel.orderFrontRegardless()
            } else {
                self.windowStrip.hide(animated: false, force: true)
                self.finishSpringImmediately()
                self.panel.orderOut(nil)
            }
        }

        coordinator.onEdgeIslandMonitorActiveShouldChange = { [weak self] active in
            self?.setMouseTrackingMonitorsActive(active)
        }

        coordinator.onDockZOrderShouldUpdate = { [weak self] mode in
            guard let self = self else { return }
            switch mode {
            case .floatingFront:
                guard !self.coordinator.isStageHidden && self.coordinator.settings.dockShape != .radialOnly else {
                    self.finishSpringImmediately()
                    self.panel.orderOut(nil)
                    return
                }
                self.applyWindowLevel(isTopDynamicIsland: self.coordinator.settings.islandCoversMenuBar)
                self.panel.orderFrontRegardless()
            case .normalBelow(let frontWindowNumber):
                guard !self.coordinator.isStageHidden && self.coordinator.settings.dockShape != .radialOnly else {
                    self.finishSpringImmediately()
                    self.panel.orderOut(nil)
                    return
                }
                if self.panel.level != .normal {
                    self.panel.level = .normal
                }
                if let winNum = frontWindowNumber {
                    self.panel.order(.below, relativeTo: winNum)
                }
            case .hidden:
                self.windowStrip.hide(animated: false, force: true)
                self.finishSpringImmediately()
                self.panel.orderOut(nil)
            }
        }

        coordinator.onOpenSettingsRequested = { [weak self] in
            self?.showSettingsWindow()
        }

        coordinator.onOpenAddAppRequested = { [weak self] tab in
            self?.showAddAppWindow(initialTab: tab)
        }

        coordinator.onReplayOnboardingRequested = { [weak self] in
            self?.showOnboardingWindow(force: true)
        }

        coordinator.onOnboardingEdgeIslandShowcaseChanged = { [weak self] active in
            if active {
                self?.presentOnboardingEdgeIslandShowcaseOverlay()
            } else {
                self?.dismissOnboardingEdgeIslandShowcaseOverlay()
            }
        }

        coordinator.onLanguageDidChange = { [weak self] in
            guard let self else { return }
            self.settingsWindow?.title = L10n.t("iRing 设置", "iRing Settings")
            self.addAppWindow?.title = L10n.t("应用分层管理", "Manage Apps")
            self.onboardingWindow?.title = L10n.t("欢迎使用 iRing", "Welcome to iRing")
        }
    }

    /// The island's on-screen AppKit frame: the spring rect while animating, otherwise the panel frame.
    private var currentVisibleFrame: CGRect {
        canvasRect != nil ? visibleIslandFrame : panel.frame
    }

    /// Visible background frame excluding the transparent magnification pop-out strip.
    private var currentBackgroundFrame: CGRect {
        var r = currentVisibleFrame
        guard coordinator.settings.dockShape == .dynamicIsland,
              coordinator.settings.islandExpandAxis == .alongEdge
        else { return r }
        let overflow = DisplayGeometry.magnificationOverflow(settings: coordinator.settings) * interactionState.islandExpandProgress
        guard overflow > 0.5 else { return r }
        switch coordinator.settings.islandPosition {
        case .top:
            r.origin.y += overflow
            r.size.height = max(24, r.size.height - overflow)
        case .bottom:
            r.size.height = max(24, r.size.height - overflow)
        case .left:
            r.size.width = max(24, r.size.width - overflow)
        case .right:
            r.origin.x += overflow
            r.size.width = max(24, r.size.width - overflow)
        }
        return r
    }

    private func animateDockFrame(to targetAppKitFrame: CGRect, animated: Bool) {
        let rounded = targetAppKitFrame.integral
        let edge = coordinator.settings.islandPosition
        let screenID = coordinator.pinnedScreenID
        let desiredProgress: CGFloat = (coordinator.isDynamicIslandExpanded || coordinator.settings.dynamicIslandPinned) ? 1.0 : 0.0
        if desiredProgress == 1 {
            interactionState.expandedSize = rounded.size
        } else if interactionState.expandedSize == .zero, coordinator.settings.dockShape == .dynamicIsland,
                  let screen = coordinator.resolvedScreen() {
            interactionState.expandedSize = DisplayGeometry.dynamicIslandFramesQuartz(
                on: screen, settings: coordinator.settings, expanded: true,
                desiredExpandedWidth: coordinator.estimatedDockLength()
            ).island.integral.size
        }
        let speed = coordinator.settings.islandAnimationSpeed
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if !hasInitializedSpringState {
            hasInitializedSpringState = true
            springMidX = rounded.midX
            springMidY = rounded.midY
            springW = rounded.width
            springH = rounded.height
            springProgress = desiredProgress
        }

        let current = currentVisibleFrame
        let delta = abs(current.origin.x - rounded.origin.x)
            + abs(current.origin.y - rounded.origin.y)
            + abs(current.size.width - rounded.size.width)
            + abs(current.size.height - rounded.size.height)
            + abs(interactionState.islandExpandProgress - desiredProgress) * 100.0

        let prevEdge = lastAnimatedEdge
        let prevScreenID = lastAnimatedScreenID
        lastAnimatedEdge = edge
        lastAnimatedScreenID = screenID

        if !animated || speed.isInstant || reduceMotion || delta <= 0.5 || !panel.isVisible {
            stopSpringDisplayLink()
            springMidX = rounded.midX
            springMidY = rounded.midY
            springW = rounded.width
            springH = rounded.height
            targetMidX = rounded.midX
            targetMidY = rounded.midY
            targetW = rounded.width
            targetH = rounded.height
            velMidX = 0
            velMidY = 0
            velW = 0
            velH = 0
            springProgress = desiredProgress
            targetProgress = desiredProgress
            velProgress = 0
            if interactionState.islandExpandProgress != desiredProgress {
                interactionState.islandExpandProgress = desiredProgress
            }
            settleCanvas(to: rounded)
            return
        }

        if springDisplayLink == nil {
            springMidX = current.midX
            springMidY = current.midY
            springW = max(24, current.width)
            springH = max(24, current.height)
            springProgress = interactionState.islandExpandProgress
        }

        let sameEdgeAndScreen = (edge == prevEdge && screenID == prevScreenID)
        let edgeOffset: CGFloat = switch edge {
        case .top: abs(current.maxY - rounded.maxY)
        case .bottom: abs(current.minY - rounded.minY)
        case .left: abs(current.minX - rounded.minX)
        case .right: abs(current.maxX - rounded.maxX)
        }
        // Pinning jumps the anchored side to its target, so only pin what is already there.
        // A Dock let go away from its resting place glides over instead.
        let isSameScreenInPlace = !coordinator.isDraggingDock && sameEdgeAndScreen && edgeOffset <= 1.5

        if isSameScreenInPlace {
            pinnedAnchorEdge = edge
            switch edge {
            case .top: pinnedAnchorCoord = rounded.maxY
            case .bottom: pinnedAnchorCoord = rounded.minY
            case .left: pinnedAnchorCoord = rounded.minX
            case .right: pinnedAnchorCoord = rounded.maxX
            }
        } else {
            pinnedAnchorEdge = nil
        }

        targetMidX = rounded.midX
        targetMidY = rounded.midY
        targetW = rounded.width
        targetH = rounded.height
        targetProgress = desiredProgress

        let scaleFactor: CGFloat = switch speed {
        case .instant: 0.0
        case .fast: 0.78
        case .smooth: 1.0
        case .relaxed: 1.32
        }

        // Expand: the edge-parallel axis leads with a hint of overshoot, the perpendicular
        // axis drops in ~40ms later, content fades in last. Collapse: reverse order, no overshoot.
        let majorResponse: CGFloat
        let minorResponse: CGFloat
        let progressResponse: CGFloat
        if abs(desiredProgress - springProgress) > 0.05 {
            if desiredProgress > springProgress {
                majorResponse = 0.32; majorDamping = 0.74
                minorResponse = 0.38; minorDamping = 0.84
                progressResponse = 0.36; progressDamping = 0.90
            } else {
                majorResponse = 0.30; majorDamping = 0.92
                minorResponse = 0.24; minorDamping = 0.94
                progressResponse = 0.20; progressDamping = 0.96
            }
        } else {
            majorResponse = 0.34; majorDamping = 0.84
            minorResponse = 0.34; minorDamping = 0.84
            progressResponse = 0.34; progressDamping = 0.88
        }
        majorOmega = (2.0 * .pi) / max(0.08, majorResponse * scaleFactor)
        minorOmega = (2.0 * .pi) / max(0.08, minorResponse * scaleFactor)
        progressOmega = (2.0 * .pi) / max(0.08, progressResponse * scaleFactor)

        if springDisplayLink == nil, let view = panel.contentView {
            let link = view.displayLink(target: self, selector: #selector(handleSpringDisplayLink(_:)))
            if let screen = panel.screen, screen.maximumFramesPerSecond > 0 {
                let fps = Float(screen.maximumFramesPerSecond)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
            }
            link.add(to: .main, forMode: .common)
            springDisplayLink = link
        }
    }

    private func stopSpringDisplayLink() {
        springDisplayLink?.invalidate()
        springDisplayLink = nil
        lastSpringTimestamp = nil
    }

    /// Keep a stationary pointer aligned as the Dock grows. Derive from the last screen
    /// position so skipped subpixel updates cannot accumulate into a drift.
    private var lastPointerOnScreen: CGPoint = .zero

    private func updateLocalPointer(in frame: CGRect) {
        let local = CGPoint(x: lastPointerOnScreen.x - frame.minX, y: frame.maxY - lastPointerOnScreen.y)
        if let previous = interactionState.pointerInPanel,
           hypot(previous.x - local.x, previous.y - local.y) <= 0.6 { return }
        interactionState.pointerInPanel = local
    }

    /// Ends canvas mode: the panel snaps back to exactly the island frame (one resize).
    private func settleCanvas(to frame: CGRect) {
        if interactionState.pointerInPanel != nil { updateLocalPointer(in: frame) }
        let wasCanvas = canvasRect != nil
        canvasRect = nil
        visibleIslandFrame = frame
        // Reset the inner rect before resizing, and don't force an immediate redraw when
        // leaving canvas mode: the window size and SwiftUI layout must land in the same pass,
        // otherwise one frame shows the island at its canvas offset inside the small window.
        if canvasState.islandRect != nil {
            canvasState.islandRect = nil
        }
        if panel.frame != frame {
            panel.setFrame(frame, display: !wasCanvas)
        }
    }

    /// Jumps a running spring straight to its target (used when the panel is hidden mid-flight,
    /// since a display link stops firing for an off-screen window and would leave the canvas stuck).
    private func finishSpringImmediately() {
        guard springDisplayLink != nil || canvasRect != nil else { return }
        stopSpringDisplayLink()
        let finalRect = CGRect(
            x: targetMidX - targetW / 2.0,
            y: targetMidY - targetH / 2.0,
            width: targetW,
            height: targetH
        ).integral
        springMidX = finalRect.midX
        springMidY = finalRect.midY
        springW = finalRect.width
        springH = finalRect.height
        springProgress = targetProgress
        velMidX = 0; velMidY = 0; velW = 0; velH = 0; velProgress = 0
        interactionState.islandExpandProgress = targetProgress
        settleCanvas(to: finalRect)
    }

    /// Real hardware button state. NSEvent.pressedMouseButtons follows the event stream, so any
    /// event tap that swallows a button-up (ours or another app's) can leave it stuck "pressed".
    private var anyMouseButtonPhysicallyDown: Bool {
        for button in [CGMouseButton.left, .right, .center] {
            if CGEventSource.buttonState(.hidSystemState, button: button) { return true }
        }
        for raw: UInt32 in [3, 4] {
            if let extra = CGMouseButton(rawValue: raw),
               CGEventSource.buttonState(.hidSystemState, button: extra) {
                return true
            }
        }
        return false
    }

    /// Grows the panel once to a canvas covering the start, the target and spring overshoot,
    /// clamped so it never extends past the anchored screen edge.
    private func makeCanvas(covering rect: CGRect) -> CGRect {
        let target = CGRect(x: targetMidX - targetW / 2, y: targetMidY - targetH / 2, width: targetW, height: targetH)
        let travel = abs(targetW - rect.width) + abs(targetH - rect.height)
            + abs(targetMidX - rect.midX) + abs(targetMidY - rect.midY)
        let margin = 20 + travel * 0.14
        var canvas = rect.union(target).insetBy(dx: -margin, dy: -margin)
        if let anchor = pinnedAnchorEdge {
            switch anchor {
            case .top: canvas.size.height = pinnedAnchorCoord - canvas.minY
            case .bottom:
                canvas.size.height = canvas.maxY - pinnedAnchorCoord
                canvas.origin.y = pinnedAnchorCoord
            case .left:
                canvas.size.width = canvas.maxX - pinnedAnchorCoord
                canvas.origin.x = pinnedAnchorCoord
            case .right: canvas.size.width = pinnedAnchorCoord - canvas.minX
            }
        }
        return canvas.integral
    }

    @objc private func handleSpringDisplayLink(_ link: CADisplayLink) {
        // Accumulate actual elapsed display time, including refreshes missed by the main thread.
        let rawDt = link.targetTimestamp - (lastSpringTimestamp ?? link.timestamp)
        lastSpringTimestamp = link.targetTimestamp
        let dt = CGFloat(min(1.0 / 30.0, max(1.0 / 240.0, rawDt > 0 ? rawDt : (1.0 / 60.0))))
        let subSteps = max(2, Int(ceil(dt * 240)))
        let subDt = dt / CGFloat(subSteps)
        let horizontalMajor = !coordinator.settings.islandPosition.isVertical
        let xOmega = horizontalMajor ? majorOmega : minorOmega
        let xDamping = horizontalMajor ? majorDamping : minorDamping
        let yOmega = horizontalMajor ? minorOmega : majorOmega
        let yDamping = horizontalMajor ? minorDamping : majorDamping

        for _ in 0..<subSteps {
            stepSpring(&springMidX, &velMidX, target: targetMidX, omega: xOmega, zeta: xDamping, dt: subDt)
            stepSpring(&springW, &velW, target: targetW, omega: xOmega, zeta: xDamping, dt: subDt)
            stepSpring(&springMidY, &velMidY, target: targetMidY, omega: yOmega, zeta: yDamping, dt: subDt)
            stepSpring(&springH, &velH, target: targetH, omega: yOmega, zeta: yDamping, dt: subDt)
            stepSpring(&springProgress, &velProgress, target: targetProgress, omega: progressOmega, zeta: progressDamping, dt: subDt)
        }

        let clampedW = max(24, springW)
        let clampedH = max(24, springH)
        var originX = springMidX - clampedW / 2.0
        var originY = springMidY - clampedH / 2.0

        if let anchorEdge = pinnedAnchorEdge {
            switch anchorEdge {
            case .top:
                originY = pinnedAnchorCoord - clampedH
            case .bottom:
                originY = pinnedAnchorCoord
            case .left:
                originX = pinnedAnchorCoord
            case .right:
                originX = pinnedAnchorCoord - clampedW
            }
        }

        let nextRect = CGRect(x: originX, y: originY, width: clampedW, height: clampedH)
        if interactionState.pointerInPanel != nil { updateLocalPointer(in: nextRect) }
        visibleIslandFrame = nextRect

        // Resize the window only when the island would leave the current canvas
        // (normally once per transition), then move the island inside it in SwiftUI.
        if canvasRect == nil || !(canvasRect!.insetBy(dx: -0.5, dy: -0.5).contains(nextRect)) {
            let canvas = makeCanvas(covering: nextRect)
            canvasRect = canvas
            panel.setFrame(canvas, display: false)
        }
        if let canvas = canvasRect {
            canvasState.islandRect = CGRect(
                x: nextRect.minX - canvas.minX,
                y: canvas.maxY - nextRect.maxY,
                width: nextRect.width,
                height: nextRect.height
            )
        }

        let clampedProgress = min(1.0, max(0.0, springProgress))
        if abs(interactionState.islandExpandProgress - clampedProgress) > 0.002 {
            interactionState.islandExpandProgress = clampedProgress
        }

        let distErr = abs(springMidX - targetMidX)
            + abs(springMidY - targetMidY)
            + abs(springW - targetW)
            + abs(springH - targetH)
        let velMag = abs(velMidX) + abs(velMidY) + abs(velW) + abs(velH) + abs(velProgress) * 100.0
        let progErr = abs(springProgress - targetProgress)

        // Once the motion is subpixel, avoid redrawing the entire tray for the spring tail.
        if distErr < 0.35 && progErr < 0.004 && velMag < 15.0 {
            let finalRect = CGRect(
                x: targetMidX - targetW / 2.0,
                y: targetMidY - targetH / 2.0,
                width: targetW,
                height: targetH
            ).integral
            interactionState.islandExpandProgress = targetProgress
            springMidX = finalRect.midX
            springMidY = finalRect.midY
            springW = finalRect.width
            springH = finalRect.height
            springProgress = targetProgress
            velMidX = 0; velMidY = 0; velW = 0; velH = 0; velProgress = 0
            stopSpringDisplayLink()
            settleCanvas(to: finalRect)
        }
    }

    private func stepSpring(
        _ value: inout CGFloat,
        _ velocity: inout CGFloat,
        target: CGFloat,
        omega: CGFloat,
        zeta: CGFloat,
        dt: CGFloat
    ) {
        let accel = omega * omega * (target - value) - 2.0 * zeta * omega * velocity
        velocity += accel * dt
        value += velocity * dt
    }

    // MARK: - Pointer Tracking (Wave Magnification, Dynamic Island Hover & Auto-Hide Edge Peek)

    private func setMouseTrackingMonitorsActive(_ active: Bool) {
        if active {
            if localMouseMonitor == nil {
                localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                    self?.processPointerLocation()
                    return event
                }
            }
            if globalMouseMonitor == nil {
                globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            self?.processPointerLocation()
                        }
                    } else {
                        DispatchQueue.main.async {
                            self?.processPointerLocation()
                        }
                    }
                }
            }
            if scrollEventMonitor == nil {
                installScrollWheelMonitor()
            }
        } else {
            if !coordinator.isAccessibilityTrusted { islandDragController.cancelDrag() }
            windowStrip.hide(animated: false, force: true)
            hoveredEdgeAppBundleID = nil
            refreshQuitKey()
            hoverExitWorkItem?.cancel()
            hoverExitWorkItem = nil
            islandExpandWorkItem?.cancel()
            islandExpandWorkItem = nil
            islandCollapseWorkItem?.cancel()
            islandCollapseWorkItem = nil
            screenFollowWorkItem?.cancel()
            screenFollowWorkItem = nil
            interactionState.pointerInPanel = nil
            if let monitor = localMouseMonitor {
                NSEvent.removeMonitor(monitor)
                localMouseMonitor = nil
            }
            if let monitor = globalMouseMonitor {
                NSEvent.removeMonitor(monitor)
                globalMouseMonitor = nil
            }
            if let monitor = scrollEventMonitor {
                NSEvent.removeMonitor(monitor)
                scrollEventMonitor = nil
            }
        }
    }

    private func edgeAnchorIconRectAppKit(for bundleID: String, frame: CGRect, bgFrame: CGRect) -> CGRect {
        let iconSz = CGFloat(coordinator.settings.iconSize)
        let pill = iconSz + 4
        if let center = interactionState.cellCentersInPanel[bundleID], frame.width > 1 {
            let cx = frame.minX + center.x
            let cy = frame.maxY - center.y
            return CGRect(x: cx - pill * 0.5, y: cy - pill * 0.5, width: pill, height: pill)
        }
        return CGRect(x: bgFrame.midX - pill * 0.5, y: bgFrame.midY - pill * 0.5, width: pill, height: pill)
    }

    private func edgeScreenVisibleFrameAppKit(for bgFrame: CGRect) -> CGRect {
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let bgQuartz = CGPoint(x: bgFrame.midX, y: primaryH - bgFrame.midY)
        return DisplayGeometry.screen(containingQuartzPoint: bgQuartz, screens: DisplayGeometry.allScreens())?.visibleFrameAppKit
            ?? coordinator.resolvedScreen()?.visibleFrameAppKit
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    // MARK: - Quit Key

    private func bindQuitKey() {
        coordinator.onEdgeDockQuitKey = { [weak self] in self?.quitPointedApp() ?? false }
        coordinator.onEdgeDockInterrupted = { [weak self] in
            guard let self else { return }
            self.quitKey.interrupt()
            self.publishQuitKey()
        }
    }

    /// What the quit key would act on: the window under the pointer in the strip, or the app.
    private var quitTarget: EdgeDockQuitKey.Target? {
        guard coordinator.settings.dockShape == .dynamicIsland, !coordinator.isStageHidden, panel.isVisible,
              !coordinator.isCursorIslandVisible, !coordinator.isHotkeysSuspended,
              !coordinator.isDraggingDock, !interactionState.isDraggingAppIcon, !isMenuTracking
        else { return nil }
        if let window = windowStrip.activeHighlightedWindow() {
            return .init(bundleID: window.item.bundleID, windowID: window.item.id)
        }
        guard let id = hoveredEdgeAppBundleID, id != Bundle.main.bundleIdentifier,
              coordinator.runtimeInfo[id]?.isRunning == true
        else { return nil }
        return .init(bundleID: id, windowID: nil)
    }

    private func refreshQuitKey() {
        let now = ProcessInfo.processInfo.systemUptime
        quitKey.update(target: quitTarget, pointer: NSEvent.mouseLocation, now: now)
        publishQuitKey()
    }

    private func publishQuitKey() {
        quitKeyExpiry?.cancel()
        quitKeyExpiry = nil
        let now = ProcessInfo.processInfo.systemUptime
        guard quitKey.armedTarget(now: now) != nil else {
            coordinator.onEdgeDockQuitKeyChanged?(nil)
            return
        }
        coordinator.onEdgeDockQuitKeyChanged?(coordinator.settings.quickQuitCode)
        let work = DispatchWorkItem { [weak self] in self?.publishQuitKey() }
        quitKeyExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + EdgeDockQuitKey.attention + 0.02, execute: work)
    }

    private func quitPointedApp() -> Bool {
        guard let target = quitKey.armedTarget(now: ProcessInfo.processInfo.systemUptime), target == quitTarget else { return false }
        if let windowID = target.windowID {
            windowStrip.closeWindow(id: windowID)
            return true
        }
        windowStrip.hide(animated: true, force: true)
        interactionState.quitFlashBundleID = target.bundleID
        CursorIslandAudioFeedback.shared.playQuickQuit(
            soundEnabled: coordinator.settings.cursorIslandSoundEffects,
            hapticsEnabled: coordinator.settings.radialHapticsEnabled
        )
        coordinator.quitApp(bundleID: target.bundleID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            if self?.interactionState.quitFlashBundleID == target.bundleID { self?.interactionState.quitFlashBundleID = nil }
        }
        return true
    }

    // MARK: - Icon Drag

    /// Whether a press at this point belongs to the Dock rather than to the window under it.
    func containsDragSource(_ point: CGPoint) -> Bool {
        guard coordinator.settings.dockShape == .dynamicIsland, !coordinator.isStageHidden, panel.isVisible else { return false }
        return currentBackgroundFrame.contains(point) || windowStrip.containsPanelPoint(point)
    }

    /// Same early motion path the Cursor Dock uses, so the split preview keeps up with the hand.
    func updateSplitDragIfNeeded() {
        guard interactionState.isDraggingAppIcon else { return }
        let point = NSEvent.mouseLocation
        guard islandDragController.canTrackSplit(at: point, islandFrame: currentBackgroundFrame) else { return }
        islandDragController.updateDrag(
            mouseAppKit: point, islandFrameAppKit: currentBackgroundFrame, panelFrameAppKit: currentVisibleFrame
        )
    }

    private func processPointerLocation() {
        defer { refreshQuitKey() }
        guard !coordinator.isStageHidden, panel.isVisible else {
            if interactionState.pointerInPanel != nil {
                interactionState.pointerInPanel = nil
            }
            hoveredEdgeAppBundleID = nil
            windowStrip.hide(animated: false, force: true)
            return
        }

        if coordinator.isExternalWindowDragActive {
            interactionState.pointerInPanel = nil
            hoverExitWorkItem?.cancel()
            hoverExitWorkItem = nil
            if coordinator.isDockPointerHovering {
                coordinator.setDockPointerHovering(false)
            }
            return
        }

        let mouseAppKit = NSEvent.mouseLocation
        let mouseButtonsPressed = anyMouseButtonPhysicallyDown

        // 0. Optional Pointer Screen-Follow (off by default: explicit drag moves across screens)
        if coordinator.settings.followActiveScreen && !mouseButtonsPressed && coordinator.settings.dockShape == .dynamicIsland {
            let primaryH = DisplayGeometry.primaryScreenHeight()
            let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
            let screens = DisplayGeometry.allScreens()
            if let mouseScreen = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens),
               mouseScreen.id != coordinator.pinnedScreenID {
                let atEdge: Bool = switch coordinator.settings.islandPosition {
                case .top:
                    mouseQuartz.y <= mouseScreen.frameQuartz.minY + 48
                case .bottom:
                    mouseQuartz.y >= mouseScreen.frameQuartz.maxY - 48
                case .left:
                    mouseQuartz.x <= mouseScreen.frameQuartz.minX + 48
                case .right:
                    mouseQuartz.x >= mouseScreen.frameQuartz.maxX - 48
                }
                // Away from the edges there is none to reach for, so the Dock follows after a moment.
                if atEdge && !coordinator.settings.islandFloats {
                    screenFollowWorkItem?.cancel()
                    screenFollowWorkItem = nil
                    coordinator.followToScreen(mouseScreen, animated: false)
                    if !coordinator.settings.dynamicIslandPinned {
                        coordinator.setDynamicIslandExpanded(true)
                    }
                    return
                } else if screenFollowWorkItem == nil {
                    let work = DispatchWorkItem { [weak self] in
                        self?.screenFollowWorkItem = nil
                        guard let self = self,
                              self.coordinator.settings.followActiveScreen,
                              !self.anyMouseButtonPhysicallyDown
                        else { return }
                        let nowAppKit = NSEvent.mouseLocation
                        let nowH = DisplayGeometry.primaryScreenHeight()
                        let nowQuartz = CGPoint(x: nowAppKit.x, y: nowH - nowAppKit.y)
                        let curScreens = DisplayGeometry.allScreens()
                        if let curScr = DisplayGeometry.screen(containingQuartzPoint: nowQuartz, screens: curScreens),
                           curScr.id != self.coordinator.pinnedScreenID {
                            self.coordinator.followToScreen(curScr, animated: false)
                        }
                    }
                    screenFollowWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
                }
            } else {
                screenFollowWorkItem?.cancel()
                screenFollowWorkItem = nil
            }
        }

        let frame = currentVisibleFrame
        let bgFrame = currentBackgroundFrame
        let isExpandedNow = (coordinator.settings.dockShape != .dynamicIsland) || coordinator.isDynamicIslandExpanded
        let inStripVisual = !interactionState.isDraggingAppIcon && windowStrip.containsVisualPoint(mouseAppKit)
        let inStripCorridor = !interactionState.isDraggingAppIcon && windowStrip.isInSafeCorridor(mouseAppKit)

        if inStripVisual {
            if interactionState.pointerInPanel != nil {
                interactionState.pointerInPanel = nil
            }
            hoverExitWorkItem?.cancel()
            hoverExitWorkItem = nil
            coordinator.setDockPointerHovering(true)
            windowStrip.handlePointerMoved(mouseAppKit: mouseAppKit)
        }

        // 1. Parabolic Magnification Pointer Tracking
        let inPanel = isExpandedNow
            ? bgFrame.contains(mouseAppKit)
            : DisplayGeometry.collapsedDynamicIslandContains(
                pointAppKit: mouseAppKit,
                backgroundFrameAppKit: bgFrame,
                edge: coordinator.settings.islandPosition
            )
        let inMagnificationCatchZone = isExpandedNow
            ? bgFrame.insetBy(dx: -8, dy: -8).contains(mouseAppKit)
            : inPanel

        if inPanel && !inStripVisual {
            lastPointerOnScreen = mouseAppKit
            updateLocalPointer(in: frame)
            hoverExitWorkItem?.cancel()
            hoverExitWorkItem = nil
            coordinator.setDockPointerHovering(true)
        } else if !inStripVisual {
            if interactionState.pointerInPanel != nil {
                interactionState.pointerInPanel = nil
            }
            if !inMagnificationCatchZone && !inStripCorridor && coordinator.isDockPointerHovering && !mouseButtonsPressed {
                if hoverExitWorkItem == nil {
                    let item = DispatchWorkItem { [weak self] in
                        self?.hoverExitWorkItem = nil
                        self?.coordinator.setDockPointerHovering(false)
                    }
                    hoverExitWorkItem = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: item)
                }
            } else if inMagnificationCatchZone || inStripCorridor {
                hoverExitWorkItem?.cancel()
                hoverExitWorkItem = nil
            }
        }

        // 1b. Multi-Window Strip Tracking on Expanded Edge Island
        if isExpandedNow && !interactionState.isDraggingAppIcon && !coordinator.isDraggingDock {
            if inStripVisual {
                // Keep current window strip active while pointer interacts with its cards.
            } else if inPanel {
                let localX = mouseAppKit.x - frame.minX
                let localY = frame.maxY - mouseAppKit.y
                let cellPill = CGFloat(coordinator.settings.iconSize) + 4
                let appIDs = Set(coordinator.displayedApps.map(\.bundleIdentifier))
                var bestID: String?
                var bestDist = CGFloat.greatestFiniteMagnitude
                for (bid, center) in interactionState.cellCentersInPanel where appIDs.contains(bid) {
                    let dx = abs(localX - center.x)
                    let dy = abs(localY - center.y)
                    if dx <= cellPill * 0.68 && dy <= cellPill * 0.68 {
                        let d = hypot(dx, dy)
                        if d < bestDist {
                            bestDist = d
                            bestID = bid
                        }
                    }
                }
                if let stripAppID = windowStrip.activeBundleID,
                   windowStrip.isVisible,
                   bestID != stripAppID,
                   inStripCorridor {
                    let settledOnOtherCell: Bool = {
                        guard let otherID = bestID,
                              let center = interactionState.cellCentersInPanel[otherID]
                        else { return false }
                        return hypot(localX - center.x, localY - center.y) <= cellPill * 0.34
                    }()
                    if !settledOnOtherCell {
                        bestID = stripAppID
                    }
                }
                hoveredEdgeAppBundleID = bestID
                if let hoveredID = bestID,
                   let item = coordinator.displayedApps.first(where: { $0.bundleIdentifier == hoveredID }),
                   coordinator.runtimeInfo[hoveredID]?.isRunning == true {
                    let iconRect = edgeAnchorIconRectAppKit(for: hoveredID, frame: frame, bgFrame: bgFrame)
                    let screenVis = edgeScreenVisibleFrameAppKit(for: bgFrame)
                    windowStrip.scheduleShowIfMultiWindow(
                        for: item,
                        anchorIconRectAppKit: iconRect,
                        capsuleFrameAppKit: bgFrame,
                        screenVisibleAppKit: screenVis,
                        preferredEdge: coordinator.settings.islandPosition
                    )
                } else {
                    windowStrip.scheduleHide()
                }
            } else if !inStripCorridor {
                hoveredEdgeAppBundleID = nil
                windowStrip.scheduleHide()
            }
        } else {
            hoveredEdgeAppBundleID = nil
            if windowStrip.isVisible && !interactionState.isDraggingAppIcon {
                windowStrip.scheduleHide()
            }
        }

        // 2. Dynamic Island Hover-to-Expand with Hysteresis
        if coordinator.settings.dockShape == .dynamicIsland {
            if coordinator.isDraggingDock
                || coordinator.settings.dynamicIslandPinned
                || interactionState.isDraggingAppIcon
                || coordinator.onboardingEdgeIslandHighlightActive {
                islandExpandWorkItem?.cancel()
                islandExpandWorkItem = nil
                islandCollapseWorkItem?.cancel()
                islandCollapseWorkItem = nil
                return
            }

            let expanded = coordinator.isDynamicIslandExpanded
            if !expanded {
                let isTouchingCollapsedIsland = DisplayGeometry.collapsedDynamicIslandContains(
                    pointAppKit: mouseAppKit,
                    backgroundFrameAppKit: bgFrame,
                    edge: coordinator.settings.islandPosition
                )
                if !mouseButtonsPressed && !coordinator.isCursorIslandVisible && isTouchingCollapsedIsland {
                    islandCollapseWorkItem?.cancel()
                    islandCollapseWorkItem = nil
                    islandExpandWorkItem?.cancel()
                    islandExpandWorkItem = nil
                    coordinator.setDynamicIslandExpanded(true)
                } else {
                    islandExpandWorkItem?.cancel()
                    islandExpandWorkItem = nil
                }
            } else {
                let targetSpringFrame = CGRect(
                    x: targetMidX - targetW / 2.0,
                    y: targetMidY - targetH / 2.0,
                    width: targetW,
                    height: targetH
                )
                let combinedFrame = (springDisplayLink != nil && !targetSpringFrame.isEmpty)
                    ? bgFrame.union(targetSpringFrame)
                    : bgFrame
                let keepOpenRect = combinedFrame.insetBy(dx: -16, dy: -16)
                if keepOpenRect.contains(mouseAppKit) || inStripVisual || inStripCorridor || mouseButtonsPressed || isMenuTracking {
                    islandCollapseWorkItem?.cancel()
                    islandCollapseWorkItem = nil
                } else if islandCollapseWorkItem == nil {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.islandCollapseWorkItem = nil
                        // Backup for the menu notifications: while a menu is open the main run
                        // loop sits in event-tracking mode. didEndTracking re-checks afterwards.
                        if self.isMenuTracking || RunLoop.current.currentMode == .eventTracking {
                            return
                        }
                        self.windowStrip.hide(animated: true)
                        self.coordinator.setDynamicIslandExpanded(false)
                    }
                    islandCollapseWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: work)
                }
            }
        }
    }

    // MARK: - Scroll Wheel Navigation & Horizontal Wheel Support

    private func installScrollWheelMonitor() {
        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheelEvent(event)
        }
    }

    private func handleScrollWheelEvent(_ event: NSEvent) -> NSEvent? {
        if windowStrip.isVisible && event.window === windowStrip.panel {
            return windowStrip.handleScrollWheel(event)
        }
        guard event.window === self.panel else { return event }

        let optionHeld = event.modifierFlags.contains(.option)

        if !optionHeld,
           (coordinator.isDynamicIslandExpanded || coordinator.settings.dynamicIslandPinned),
           let hoveredID = hoveredEdgeAppBundleID,
           let item = coordinator.displayedApps.first(where: { $0.bundleIdentifier == hoveredID }),
           coordinator.runtimeInfo[hoveredID]?.isRunning == true {
            let bgFrame = currentBackgroundFrame
            let iconRect = edgeAnchorIconRectAppKit(for: hoveredID, frame: currentVisibleFrame, bgFrame: bgFrame)
            let screenVis = edgeScreenVisibleFrameAppKit(for: bgFrame)
            if windowStrip.openImmediatelyIfMultiWindow(
                for: item,
                anchorIconRectAppKit: iconRect,
                capsuleFrameAppKit: bgFrame,
                screenVisibleAppKit: screenVis,
                preferredEdge: coordinator.settings.islandPosition
            ) {
                let consumed = windowStrip.stepSelectionByScroll(
                    rawDeltaX: event.scrollingDeltaX,
                    rawDeltaY: event.scrollingDeltaY,
                    precise: event.hasPreciseScrollingDeltas,
                    isDirectionInverted: event.isDirectionInvertedFromDevice,
                    isMomentum: !event.momentumPhase.isEmpty,
                    isBegan: event.phase.contains(.began)
                )
                if consumed {
                    return nil
                }
            }
        }

        if coordinator.settings.scrollWheelBehavior.switchesApp(optionHeld: optionHeld) {
            // Momentum after a trackpad flick is not intent: ignoring it means one flick can
            // never chain through several apps.
            if !event.momentumPhase.isEmpty { return nil }

            let primaryDelta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                ? event.scrollingDeltaY
                : event.scrollingDeltaX
            let now = ProcessInfo.processInfo.systemUptime

            if event.hasPreciseScrollingDeltas {
                // Trackpad / Magic Mouse: require a deliberate ~30pt of travel per switch.
                if event.phase.contains(.began) { wheelSwitchAccumulator = 0 }
                wheelSwitchAccumulator += primaryDelta
                guard abs(wheelSwitchAccumulator) >= 30 else { return nil }
            } else {
                // Notched wheel: one notch = one switch.
                guard abs(primaryDelta) >= 0.8 else { return nil }
                wheelSwitchAccumulator = primaryDelta
            }
            guard now - lastWheelSwitchUptime >= 0.18 else { return nil }
            lastWheelSwitchUptime = now

            let step = wheelSwitchAccumulator < 0 ? 1 : -1
            wheelSwitchAccumulator = 0
            coordinator.stepActiveApp(delta: step)
            return nil
        }

        let isHorizontalScrollableShape = coordinator.settings.dockShape == .dynamicIsland
            && !coordinator.settings.isExpandedIslandVertical
            && (coordinator.isDynamicIslandExpanded || coordinator.settings.dynamicIslandPinned)

        if isHorizontalScrollableShape,
           abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
           abs(event.scrollingDeltaY) > 0.1,
           let contentView = panel.contentView,
           let scrollView = firstScrollView(in: contentView),
           let docView = scrollView.documentView {
            let clipView = scrollView.contentView
            let stepMultiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            let deltaX = -event.scrollingDeltaY * stepMultiplier
            let maxX = max(0, docView.bounds.width - clipView.bounds.width)
            if maxX > 0 {
                let targetX = min(max(0, clipView.bounds.origin.x + deltaX), maxX)
                clipView.scroll(to: NSPoint(x: targetX, y: clipView.bounds.origin.y))
                scrollView.reflectScrolledClipView(clipView)
                return nil
            }
        }

        return event
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView {
            return sv
        }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) {
                return found
            }
        }
        return nil
    }

    // MARK: - Auxiliary Native Windows (Settings & Add App)

    public func showSettingsWindow() {
        coordinator.onCursorIslandDismissRequested?()
        coordinator.onRadialCancelPendingSession?()
        coordinator.onSnapOverlaysDismissRequested?()
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsView(coordinator: coordinator)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = L10n.t("iRing 设置", "iRing Settings")
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 720, height: 600))
        win.minSize = NSSize(width: 620, height: 500)
        win.center()
        win.isReleasedWhenClosed = false
        self.settingsWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func showAddAppWindow(initialTab: AppManagerTab = .island) {
        coordinator.onCursorIslandDismissRequested?()
        coordinator.onRadialCancelPendingSession?()
        coordinator.onSnapOverlaysDismissRequested?()
        appManagerState.selectedTab = initialTab
        if let existing = addAppWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = AddAppSheetView(coordinator: coordinator, windowState: appManagerState) { [weak self] in
            self?.addAppWindow?.close()
        }
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = L10n.t("应用分层管理", "Manage Apps")
        win.styleMask = [.titled, .closable, .resizable]
        win.setContentSize(NSSize(width: 480, height: 560))
        win.minSize = NSSize(width: 440, height: 480)
        win.center()
        win.isReleasedWhenClosed = false
        self.addAppWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func showOnboardingWindowIfNeeded() {
        showOnboardingWindow(force: false)
    }

    public func showOnboardingWindow(force: Bool = false) {
        if !force {
            guard !coordinator.settings.hasCompletedOnboarding else { return }
            if coordinator.isAccessibilityTrusted && !coordinator.apps.isEmpty {
                coordinator.updateSettings { $0.hasCompletedOnboarding = true }
                return
            }
        }

        let delay: TimeInterval = force ? 0 : 0.35
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if !force {
                guard !self.coordinator.settings.hasCompletedOnboarding,
                      (!self.coordinator.isAccessibilityTrusted || self.coordinator.apps.isEmpty)
                else { return }
            }

            let targetFrameForMode: (OnboardingWindowPresentationMode, NSScreen?) -> NSRect = { [weak self] mode, screen in
                let activeScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
                let size = mode.preferredSize
                guard let activeScreen else {
                    return NSRect(origin: .zero, size: size)
                }
                let vis = activeScreen.visibleFrame
                let origin: CGPoint
                switch mode {
                case .accessibilityGuide(let anchor):
                    origin = anchor ?? CGPoint(x: vis.maxX - size.width - 12, y: round(vis.midY - size.height / 2))
                case .centeredStartCard, .centeredFinaleCard:
                    origin = CGPoint(
                        x: round(vis.midX - size.width * 0.5),
                        y: round(vis.midY - size.height * 0.5)
                    )
                case .floatingCoachCapsule:
                    let hasBottomEdgeIsland = self.map {
                        $0.coordinator.settings.dockShape == .dynamicIsland
                            && $0.coordinator.settings.islandPosition == .bottom
                    } ?? false
                    let bottomLift: CGFloat = hasBottomEdgeIsland ? 92 : 24
                    origin = CGPoint(
                        x: round(vis.midX - size.width * 0.5),
                        y: round(vis.minY + bottomLift)
                    )
                }
                return NSRect(origin: origin, size: size).integral
            }

            let applyPresentationMode: (OnboardingWindowPresentationMode, Bool) -> Void = { [weak self] mode, animated in
                guard let self, let win = self.onboardingWindow else { return }
                let hostScreen = win.screen ?? NSScreen.main ?? NSScreen.screens.first
                let targetRect = targetFrameForMode(mode, hostScreen)
                win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
                win.hidesOnDeactivate = false
                win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                if animated && !reduceMotion && win.occlusionState.contains(.visible) {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.38
                        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                        ctx.allowsImplicitAnimation = true
                        win.animator().setFrame(targetRect, display: true)
                    }
                } else {
                    win.setFrame(targetRect, display: true)
                    win.contentView?.frame = NSRect(origin: .zero, size: targetRect.size)
                }
                win.orderFrontRegardless()
            }

            let installOnboardingActivationObserver: () -> Void = { [weak self] in
                guard let self else { return }
                if let existingObserver = self.onboardingAppActivationObserver {
                    NSWorkspace.shared.notificationCenter.removeObserver(existingObserver)
                    self.onboardingAppActivationObserver = nil
                }
                self.onboardingAppActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let win = self?.onboardingWindow, win.isVisible else { return }
                        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
                        win.orderFrontRegardless()
                    }
                }
            }

            let removeOnboardingActivationObserver: () -> Void = { [weak self] in
                guard let self, let observer = self.onboardingAppActivationObserver else { return }
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
                self.onboardingAppActivationObserver = nil
            }

            let rootView = OnboardingPermissionView(
                coordinator: self.coordinator,
                onPresentationModeChange: { mode in
                    applyPresentationMode(mode, true)
                },
                onOpenSettings: { [weak self] in
                    self?.showSettingsWindow()
                },
                onDismiss: { [weak self] in
                    guard let self else { return }
                    removeOnboardingActivationObserver()
                    self.coordinator.stopAllOnboardingShowcases()
                    let win = self.onboardingWindow
                    self.onboardingWindow = nil
                    win?.delegate = nil
                    self.onboardingCloseDelegate = nil
                    win?.contentViewController = nil
                    win?.close()
                }
            )

            if let existing = self.onboardingWindow {
                existing.contentViewController = NSHostingController(rootView: rootView)
                existing.contentView?.autoresizingMask = [.width, .height]
                applyPresentationMode(.centeredStartCard, false)
                installOnboardingActivationObserver()
                NSApp.activate(ignoringOtherApps: true)
                existing.makeKeyAndOrderFront(nil)
                existing.orderFrontRegardless()
                return
            }

            let hosting = NSHostingController(rootView: rootView)
            let initialRect = targetFrameForMode(.centeredStartCard, NSScreen.main ?? NSScreen.screens.first)
            let win = OnboardingCoachPanel(
                contentRect: initialRect,
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = L10n.t("欢迎使用 iRing", "Welcome to iRing")
            win.isFloatingPanel = true
            win.worksWhenModal = true
            win.becomesKeyOnlyIfNeeded = false
            win.isMovableByWindowBackground = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = true
            win.hidesOnDeactivate = false
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
            win.contentViewController = hosting
            win.contentView?.autoresizingMask = [.width, .height]
            win.setFrame(initialRect, display: true)
            win.isReleasedWhenClosed = false
            let closeDelegate = OnboardingWindowCloseDelegate { [weak self] closedWin in
                guard let self else { return }
                removeOnboardingActivationObserver()
                self.coordinator.stopAllOnboardingShowcases()
                closedWin.contentViewController = nil
                if self.onboardingWindow === closedWin {
                    self.onboardingWindow = nil
                    self.onboardingCloseDelegate = nil
                }
            }
            win.delegate = closeDelegate
            self.onboardingCloseDelegate = closeDelegate
            self.onboardingWindow = win
            installOnboardingActivationObserver()

            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
        }
    }

    // MARK: - Live Edge Island Onboarding Showcase Overlay

    private func dismissOnboardingEdgeIslandShowcaseOverlay() {
        onboardingEdgeShowcaseDelayWork?.cancel()
        onboardingEdgeShowcaseDelayWork = nil
        if let showcase = onboardingEdgeShowcasePanel {
            showcase.alphaValue = 0
            showcase.orderOut(nil)
            showcase.contentView = nil
            showcase.close()
        }
        onboardingEdgeShowcasePanel = nil
    }

    private func presentOnboardingEdgeIslandShowcaseOverlay() {
        dismissOnboardingEdgeIslandShowcaseOverlay()
        guard coordinator.settings.dockShape == .dynamicIsland else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.coordinator.onboardingEdgeIslandHighlightActive else { return }
            self.renderOnboardingEdgeIslandShowcaseOverlayNow()
        }
        onboardingEdgeShowcaseDelayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func renderOnboardingEdgeIslandShowcaseOverlayNow() {
        onboardingEdgeShowcaseDelayWork = nil
        guard coordinator.onboardingEdgeIslandHighlightActive else { return }

        let hostScreen: NSScreen? = {
            if let pinnedID = coordinator.pinnedScreenID,
               let match = NSScreen.screens.enumerated().first(where: { idx, scr in
                   let id = (scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? "screen-\(idx)"
                   return id == pinnedID
               })?.element {
                return match
            }
            return panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        }()
        guard let screen = hostScreen else { return }

        let screenFrame = screen.frame
        let edge = coordinator.settings.islandPosition

        // Prefer target spring rect (settled expanded bounds) minus magnification pop-out strip.
        var expandedBgAppKit: CGRect = {
            if targetW > 20 && targetH > 20 {
                var r = CGRect(
                    x: targetMidX - targetW * 0.5,
                    y: targetMidY - targetH * 0.5,
                    width: targetW,
                    height: targetH
                )
                if coordinator.settings.islandExpandAxis == .alongEdge {
                    let overflow = DisplayGeometry.magnificationOverflow(settings: coordinator.settings)
                    if overflow > 0.5 {
                        switch edge {
                        case .top:
                            r.origin.y += overflow
                            r.size.height = max(24, r.size.height - overflow)
                        case .bottom:
                            r.size.height = max(24, r.size.height - overflow)
                        case .left:
                            r.size.width = max(24, r.size.width - overflow)
                        case .right:
                            r.origin.x += overflow
                            r.size.width = max(24, r.size.width - overflow)
                        }
                    }
                }
                return r
            }
            return currentBackgroundFrame
        }()
        if expandedBgAppKit.isEmpty || expandedBgAppKit.width < 20 {
            expandedBgAppKit = panel.frame
        }

        func toOverlaySpace(_ appKitRect: CGRect) -> CGRect {
            CGRect(
                x: appKitRect.minX - screenFrame.minX,
                y: screenFrame.maxY - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
        }

        let islandRect = toOverlaySpace(expandedBgAppKit)
        let visibleRect = toOverlaySpace(screen.visibleFrame)

        let tileRight = (edge == .left)
        let halfWidth = max(220, visibleRect.width * 0.5 - 14)
        let splitTopInset: CGFloat = (edge == .top) ? max(12, islandRect.maxY - visibleRect.minY + 84) : 12
        let splitHeight = max(220, visibleRect.height - splitTopInset - 14)
        let splitPreviewRect = CGRect(
            x: tileRight ? (visibleRect.midX + 6) : (visibleRect.minX + 10),
            y: visibleRect.minY + splitTopInset,
            width: halfWidth,
            height: splitHeight
        )

        let demoItem = coordinator.displayedApps.first
        let demoIcon: NSImage = {
            if let demoItem {
                return coordinator.discovery.icon(for: demoItem)
            }
            return NSApp.applicationIconImage ?? NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        }()
        let demoName = demoItem?.displayName ?? "Finder"
        let splitSideLabel = tileRight
            ? L10n.t("松手即可右半屏分屏 \(demoName)", "Drop to tile \(demoName) right")
            : L10n.t("松手即可左半屏分屏 \(demoName)", "Drop to tile \(demoName) left")

        let isDark: Bool = switch coordinator.settings.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        let spec = OnboardingEdgeIslandShowcaseSpec(
            screenSize: screenFrame.size,
            islandRect: islandRect,
            visibleRect: visibleRect,
            splitPreviewRect: splitPreviewRect,
            edge: edge,
            isDark: isDark,
            demoAppIcon: demoIcon,
            splitSideLabel: splitSideLabel,
            startDate: Date()
        )

        let showcasePanel = NSPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        showcasePanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        showcasePanel.isOpaque = false
        showcasePanel.backgroundColor = .clear
        showcasePanel.hasShadow = false
        showcasePanel.ignoresMouseEvents = true
        showcasePanel.hidesOnDeactivate = false
        showcasePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        showcasePanel.contentView = NSHostingView(
            rootView: OnboardingEdgeIslandLiveOverlayView(spec: spec)
                .frame(width: screenFrame.width, height: screenFrame.height)
        )

        onboardingEdgeShowcasePanel = showcasePanel
        showcasePanel.orderFrontRegardless()
    }
}

private struct OnboardingEdgeIslandShowcaseSpec {
    let screenSize: CGSize
    let islandRect: CGRect
    let visibleRect: CGRect
    let splitPreviewRect: CGRect
    let edge: DockEdgePosition
    let isDark: Bool
    let demoAppIcon: NSImage
    let splitSideLabel: String
    let startDate: Date
}

private struct OnboardingEdgeIslandLiveOverlayView: View {
    let spec: OnboardingEdgeIslandShowcaseSpec
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accentBlue: Color {
        spec.isDark
            ? Color(red: 0.16, green: 0.59, blue: 1.0)
            : Color(red: 0.0, green: 0.40, blue: 0.80)
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = reduceMotion ? 2.8 : max(0, context.date.timeIntervalSince(spec.startDate))

            let enterP = easeOutCubic(min(1.0, elapsed / 0.35))
            let exitFade = elapsed > 4.6 ? max(0.0, 1.0 - (elapsed - 4.6) / 0.55) : 1.0
            let overallAlpha = enterP * exitFade

            // Pointer glides onto first icon of the real Edge Island (0.40s .. 1.00s)
            let reachP = easeOutCubic(min(1.0, max(0.0, (elapsed - 0.40) / 0.60)))
            // Drag from real Edge Island into real desktop half-screen zone (1.05s .. 2.45s)
            let dragRaw = min(1.0, max(0.0, (elapsed - 1.05) / 1.40))
            let dragP = easeInOutCubic(dragRaw)
            // Split preview blooms across desktop half (1.65s .. 4.35s)
            let previewIn = easeOutCubic(min(1.0, max(0.0, (elapsed - 1.65) / 0.42)))
            let previewOut = elapsed > 4.25 ? max(0.0, 1.0 - (elapsed - 4.25) / 0.45) : 1.0
            let previewAlpha = previewIn * previewOut

            let iconStart = iconOriginInsideIsland()
            let dropEnd = CGPoint(x: spec.splitPreviewRect.midX, y: spec.splitPreviewRect.midY)
            let approachStart = approachPointNearIsland(from: iconStart)

            let pointerPos: CGPoint = {
                if elapsed < 1.05 {
                    return lerpPoint(approachStart, iconStart, reachP)
                }
                return quadBezier(p0: iconStart, control: arcControlPoint(from: iconStart, to: dropEnd), p1: dropEnd, t: dragP)
            }()

            let dragIconAlpha: Double = {
                guard elapsed >= 1.02 else { return 0 }
                let fadeIn = min(1.0, (elapsed - 1.02) / 0.14)
                let fadeOut = elapsed > 4.25 ? max(0.0, 1.0 - (elapsed - 4.25) / 0.42) : 1.0
                return fadeIn * fadeOut
            }()

            ZStack(alignment: .topLeading) {
                // 1. Live Desktop Half-Screen Split Preview Box
                if previewAlpha > 0.01 {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(accentBlue.opacity(0.14))
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .opacity(0.70)
                            )
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(accentBlue.opacity(0.88), lineWidth: 2.2)

                        Text(spec.splitSideLabel)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(accentBlue.opacity(0.92), in: Capsule())
                            .shadow(color: .black.opacity(0.24), radius: 10, y: 3)
                    }
                    .frame(width: spec.splitPreviewRect.width, height: spec.splitPreviewRect.height)
                    .scaleEffect(0.96 + 0.04 * previewIn)
                    .opacity(previewAlpha)
                    .position(x: spec.splitPreviewRect.midX, y: spec.splitPreviewRect.midY)
                }

                // 2. Curved Motion Guide Trail from Real Edge Island to Drop Zone
                if dragP > 0.03 && dragIconAlpha > 0.01 {
                    Path { path in
                        path.move(to: iconStart)
                        path.addQuadCurve(to: dropEnd, control: arcControlPoint(from: iconStart, to: dropEnd))
                    }
                    .trim(from: 0, to: CGFloat(dragP))
                    .stroke(
                        accentBlue.opacity(0.55 * dragIconAlpha),
                        style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [6, 6])
                    )
                }

                // 3. Callout Beacon Anchored Right Next to the Real Edge Island
                calloutCard
                    .position(calloutCenterPoint())
                    .opacity(overallAlpha)

                // 4. Real App Icon Ghost Dragged Out of Edge Island
                if dragIconAlpha > 0.01 {
                    Image(nsImage: spec.demoAppIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
                        .scaleEffect(dragRaw > 0.85 ? 1.06 : 1.0)
                        .opacity(dragIconAlpha)
                        .position(pointerPos)
                }

                // 5. Simulated Live Cursor Dot
                if elapsed > 0.35 && overallAlpha > 0.01 {
                    ZStack {
                        if elapsed >= 0.90 && elapsed < 1.35 {
                            let tapP = (elapsed - 0.90) / 0.45
                            Circle()
                                .stroke(accentBlue.opacity((1.0 - tapP) * 0.85), lineWidth: 2)
                                .frame(width: 14 + CGFloat(tapP) * 30, height: 14 + CGFloat(tapP) * 30)
                        }
                        Circle()
                            .fill(Color.white)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(Color.black.opacity(0.50), lineWidth: 1.5))
                            .shadow(color: .black.opacity(0.30), radius: 4, y: 2)
                    }
                    .opacity(overallAlpha * (dragIconAlpha > 0.01 ? 0.95 : reachP))
                    .position(pointerPos)
                }
            }
            .frame(width: spec.screenSize.width, height: spec.screenSize.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private var calloutCard: some View {
        let bg = spec.isDark ? Color(red: 0.055, green: 0.067, blue: 0.090) : Color.white
        let border = spec.isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.12)
        let arrowIcon: String = switch spec.edge {
        case .top: "arrow.up.circle.fill"
        case .bottom: "arrow.down.circle.fill"
        case .left: "arrow.left.circle.fill"
        case .right: "arrow.right.circle.fill"
        }

        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 10) {
            Image(systemName: arrowIcon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accentBlue)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.t("边缘 Dock", "Edge Dock"))
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(spec.isDark ? Color.white : Color.primary)
                Text(L10n.t("移入展开，拖出分屏（默认关闭）", "Hover to expand, drag to split (off by default)"))
                    .font(.system(size: 11))
                    .foregroundStyle(spec.isDark ? Color.white.opacity(0.72) : Color.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: shape)
        .background(bg.opacity(spec.isDark ? 0.80 : 0.88), in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: 0.85))
        .clipShape(shape)
        .shadow(color: .black.opacity(spec.isDark ? 0.34 : 0.14), radius: 14, y: 5)
    }

    private func iconOriginInsideIsland() -> CGPoint {
        switch spec.edge {
        case .top, .bottom:
            return CGPoint(
                x: spec.islandRect.minX + min(42, spec.islandRect.width * 0.22),
                y: spec.islandRect.midY
            )
        case .left, .right:
            return CGPoint(
                x: spec.islandRect.midX,
                y: spec.islandRect.minY + min(42, spec.islandRect.height * 0.22)
            )
        }
    }

    private func approachPointNearIsland(from target: CGPoint) -> CGPoint {
        switch spec.edge {
        case .top: return CGPoint(x: target.x + 28, y: target.y + 84)
        case .bottom: return CGPoint(x: target.x + 28, y: target.y - 84)
        case .left: return CGPoint(x: target.x + 84, y: target.y + 24)
        case .right: return CGPoint(x: target.x - 84, y: target.y + 24)
        }
    }

    private func calloutCenterPoint() -> CGPoint {
        let halfW: CGFloat = 175
        let clampedX = min(max(spec.islandRect.midX, spec.visibleRect.minX + halfW + 16), spec.visibleRect.maxX - halfW - 16)
        let clampedY = min(max(spec.islandRect.midY, spec.visibleRect.minY + 46), spec.visibleRect.maxY - 46)
        switch spec.edge {
        case .top:
            return CGPoint(x: clampedX, y: spec.islandRect.maxY + 42)
        case .bottom:
            return CGPoint(x: clampedX, y: spec.islandRect.minY - 44)
        case .left:
            return CGPoint(x: spec.islandRect.maxX + 190, y: clampedY)
        case .right:
            return CGPoint(x: spec.islandRect.minX - 190, y: clampedY)
        }
    }

    private func arcControlPoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: (start.x + end.x) * 0.5 - 40, y: min(start.y, end.y) + abs(end.y - start.y) * 0.25)
    }

    private func lerpPoint(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * CGFloat(t), y: a.y + (b.y - a.y) * CGFloat(t))
    }

    private func quadBezier(p0: CGPoint, control: CGPoint, p1: CGPoint, t: Double) -> CGPoint {
        let u = CGFloat(1.0 - t)
        let tt = CGFloat(t)
        let x = u * u * p0.x + 2 * u * tt * control.x + tt * tt * p1.x
        let y = u * u * p0.y + 2 * u * tt * control.y + tt * tt * p1.y
        return CGPoint(x: x, y: y)
    }

    private func easeOutCubic(_ t: Double) -> Double {
        1.0 - pow(1.0 - t, 3.0)
    }

    private func easeInOutCubic(_ t: Double) -> Double {
        t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
    }
}

private final class OnboardingCoachPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class OnboardingWindowCloseDelegate: NSObject, NSWindowDelegate {
    private let onClose: (NSWindow) -> Void

    init(onClose: @escaping (NSWindow) -> Void) {
        self.onClose = onClose
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        win.delegate = nil
        onClose(win)
    }
}
