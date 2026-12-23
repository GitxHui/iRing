import iRingCore
import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class WindowDragSnapOverlayState: ObservableObject {
    @Published var previewVisible: Bool = false
    @Published var previewTargetRectLocal: CGRect = .zero
    @Published var previewScreenFrameAppKit: CGRect = .zero
    @Published var activeZone: DisplayGeometry.WindowSnapZone? = nil

    @Published var barVisible: Bool = false
    @Published var hoveredBarZone: DisplayGeometry.WindowSnapZone? = nil
    @Published var hoveredBarCard: Int? = nil
    /// Icon of the app being dragged, shown inside the tile it is about to land in.
    @Published var draggedAppIcon: NSImage? = nil

    // Snap Assist overlay state
    @Published var snapAssistVisible: Bool = false
    @Published var snapAssistZoneLabel: String = ""
    @Published var snapAssistTargetZone: DisplayGeometry.WindowSnapZone? = nil
    @Published var snapAssistCandidates: [AXWindowController.OpenWindowCandidate] = []
    @Published var snapAssistIcons: [pid_t: NSImage] = [:]
    @Published var snapAssistStoppedApps: [StageAppItem] = []
    @Published var snapAssistStoppedIcons: [String: NSImage] = [:]

    // Shared Split Divider Guide & Plan A Seam state
    @Published var dividerGuideVisible: Bool = false
    @Published var dividerAxis: SplitSeamAxis = .leftRight
    @Published var dividerGuideLineLocal: CGRect = .zero
    @Published var dividerSeamHovered: Bool = false
    @Published var dividerSeamDragging: Bool = false
    @Published var dividerSeamPulse: Bool = false
}

private final class WindowDragOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect, level: NSWindow.Level, ignoresMouseEvents: Bool = true) {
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
        self.hidesOnDeactivate = false
        self.worksWhenModal = false
        self.ignoresMouseEvents = ignoresMouseEvents
        self.level = level
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.animationBehavior = .none
    }
}

@MainActor
public final class WindowDragSnapController {
    private let coordinator: StageCoordinator
    private let state = WindowDragSnapOverlayState()
    var isCursorDockPoint: ((CGPoint) -> Bool)?
    var onCursorDockMotion: (() -> Void)?

    private let previewPanel: WindowDragOverlayPanel
    private let topBarPanel: WindowDragOverlayPanel
    private let snapAssistPanel: WindowDragOverlayPanel
    private let dividerHandlePanel: WindowDragOverlayPanel
    private let dividerGuidePanel: WindowDragOverlayPanel

    private let eventTap = SessionEventTap()
    private var inputGeneration: UInt64 = 0
    private var cgEventTap: CFMachPort? { eventTap.port }
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []

    // Drag session tracking
    private var candidateWindowNumber: CGWindowID = 0
    private var candidatePID: pid_t = 0
    private var candidateInitialFrame: CGRect = .zero
    private var downQuartz: CGPoint = .zero
    private var lastFrameCheckUptime: TimeInterval = 0
    private var consecutiveUnmovedChecks: Int = 0
    private var dragCheckExhausted: Bool = false
    private var isDraggingWindow: Bool = false
    private var cachedScreens: [DisplayGeometry.ScreenInfo] = []
    private var lastScrollRatioUptime: TimeInterval = 0

    // Top-center Snap Bar state
    private var barScreen: DisplayGeometry.ScreenInfo? = nil
    private var barFrameQuartz: CGRect = .zero

    // Active snap target preview state
    private let snapOuterMargin: CGFloat = 0
    private let snapSplitGap: CGFloat = 0
    private var activeZone: DisplayGeometry.WindowSnapZone? = nil
    private var activeScreen: DisplayGeometry.ScreenInfo? = nil

    // Drag-away restore cache (keyed by CGWindowID)
    private struct SnappedWindowRecord {
        let preSnapSize: CGSize
        let snappedSize: CGSize
        let zone: DisplayGeometry.WindowSnapZone
        let screenID: String
    }
    private var snappedWindowRestoreMap: [CGWindowID: SnappedWindowRecord] = [:]
    private var fullScreenRestoreSizesByWindow: [CGWindowID: CGSize] = [:]
    private var fullScreenRestoreSizesByPID: [pid_t: CGSize] = [:]

    // Snap Assist active target context
    private struct SnapAssistContext {
        let primaryWindowNumber: CGWindowID
        let primaryPID: pid_t
        let primaryBundleID: String?
        let primaryZone: DisplayGeometry.WindowSnapZone
        let compZone: DisplayGeometry.WindowSnapZone
        let compFrameQuartz: CGRect
        let screen: DisplayGeometry.ScreenInfo
        let anchorAppKit: CGPoint
    }
    private var snapAssistContext: SnapAssistContext? = nil
    private var needsLazyDragCandidateLookup: Bool = false

    // Last horizontal snapped window for auto-pairing into a shared divider
    private struct RecentHorizontalSnap {
        let windowNumber: CGWindowID
        let pid: pid_t
        let zone: DisplayGeometry.WindowSnapZone
        let frameQuartz: CGRect
        let screenID: String
        let uptime: TimeInterval
    }
    private var lastHorizontalSnap: RecentHorizontalSnap? = nil

    // Tiled windows sharing the seam that is currently hovered or dragged
    private struct ActiveSeam {
        var seam: SplitSeam
        let screen: DisplayGeometry.ScreenInfo

        func contains(_ windowNumber: CGWindowID) -> Bool {
            seam.windows.contains { $0.windowNumber == windowNumber }
        }
    }
    private var activeSeam: ActiveSeam? = nil
    private var lastDividerValidationUptime: TimeInterval = 0
    private var lastAutoPairScanUptime: TimeInterval = 0
    private var pendingDividerProbe: CGPoint?
    private var isDraggingDivider: Bool = false
    private var dividerDragSeam: SplitSeam? = nil
    private var dividerDragGrabOffset: CGFloat = 0
    private var dividerLeadingAXWindows: [AXUIElement?] = []
    private var dividerTrailingAXWindows: [AXUIElement?] = []
    private var lastLiveDividerResizeUptime: TimeInterval = 0

    // Double-click titlebar complementary fill state
    private struct PendingDoubleClickFill {
        let windowNumber: CGWindowID
        let pid: pid_t
        let preSnapFrame: CGRect
        let target: AXWindowController.ComplementaryFillTarget
        let screen: DisplayGeometry.ScreenInfo
    }
    private var pendingDoubleClickFill: PendingDoubleClickFill? = nil

    /// What a double-click would do, worked out in the background from the first click. Asking the
    /// window server and the clicked app takes too long to start on the second one.
    private final class DoubleClickPlan: @unchecked Sendable {
        enum Action {
            case none
            case restoreFullScreen(AXWindowController.FullScreenDoubleClickTarget)
            case fill(AXWindowController.DoubleClickFillResolution)
        }

        let point: CGPoint
        let screen: DisplayGeometry.ScreenInfo
        private let created = ProcessInfo.processInfo.systemUptime
        private let lock = NSLock()
        private let ready = DispatchSemaphore(value: 0)
        private var action: Action?

        init(point: CGPoint, screen: DisplayGeometry.ScreenInfo, screens: [DisplayGeometry.ScreenInfo], fills: Bool) {
            self.point = point
            self.screen = screen
            DispatchQueue.global(qos: .userInteractive).async { [self] in
                let found: Action
                if point.y <= screen.frameQuartz.minY + 84,
                   let target = AXWindowController.detectDoubleClickFullScreenRestoreAtPoint(clickQuartz: point, on: screen) {
                    found = .restoreFullScreen(target)
                } else if fills, let res = AXWindowController.detectDoubleClickComplementaryFillAtPoint(
                    clickQuartz: point, on: screen, screens: screens
                ) {
                    found = .fill(res)
                } else {
                    found = .none
                }
                lock.withLock { action = found }
                ready.signal()
            }
        }

        func matches(_ other: CGPoint) -> Bool {
            hypot(other.x - point.x, other.y - point.y) <= 8
                && ProcessInfo.processInfo.systemUptime - created <= 1.5
        }

        /// `nil` when the answer did not come in time.
        func result() -> Action? {
            if let action = lock.withLock({ action }) { return action }
            _ = ready.wait(timeout: .now() + .milliseconds(28))
            return lock.withLock { action }
        }
    }
    private var doubleClickPlan: DoubleClickPlan?
    private var swallowNextLeftMouseUp: Bool = false
    private var doubleClickReassertWork: DispatchWorkItem? = nil

    private var previewHideWork: DispatchWorkItem?
    private var topBarShowWork: DispatchWorkItem?
    private var topBarPendingScreenID: String? = nil
    private var topBarPendingDelay: TimeInterval = .infinity
    private var topBarShownUptime: TimeInterval = 0
    private var lastDragQuartz: CGPoint = .zero
    private var isSnapSuppressedForCurrentDrag: Bool = false
    private var edgeSnapShowWork: DispatchWorkItem?
    private var edgeSnapPendingScreenID: String? = nil
    private var edgeSnapPendingIsLeft: Bool? = nil
    private var edgeSnapPendingDelay: TimeInterval = .infinity
    private var edgeSnapPendingAnchorQuartz: CGPoint = .zero
    private var topBarHideWork: DispatchWorkItem?
    private var snapAssistHideWork: DispatchWorkItem?
    private var dividerHideWork: DispatchWorkItem?
    private var dividerPulseHideWork: DispatchWorkItem?
    private var isOnboardingTopBarDemoActive: Bool = false
    private var onboardingTopBarDemoWorkItems: [DispatchWorkItem] = []
    private var onboardingTopBarCalloutPanel: NSPanel?

    private let topBarPadX: CGFloat = 44
    private let topBarPadTop: CGFloat = 28
    private let topBarPadBottom: CGFloat = 48

    public init(coordinator: StageCoordinator) {
        self.coordinator = coordinator
        let barLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        let previewLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 2)
        let interactiveOverlayLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        let barSize = DisplayGeometry.topSnapBarSize

        self.previewPanel = WindowDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            level: previewLevel
        )
        self.topBarPanel = WindowDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: barSize.width + topBarPadX * 2, height: barSize.height + topBarPadTop + topBarPadBottom),
            level: barLevel
        )
        self.snapAssistPanel = WindowDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            level: interactiveOverlayLevel,
            ignoresMouseEvents: false
        )
        self.dividerHandlePanel = WindowDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 12, height: 240),
            level: interactiveOverlayLevel,
            ignoresMouseEvents: false
        )
        self.dividerGuidePanel = WindowDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue)
        )

        previewPanel.contentView = Self.makeHost(
            WindowDragSnapPreviewView(coordinator: coordinator, state: state)
        )
        topBarPanel.contentView = Self.makeHost(
            WindowDragTopSnapBarView(
                coordinator: coordinator,
                state: state,
                barSize: barSize,
                topPadding: topBarPadTop
            )
        )
        snapAssistPanel.contentView = Self.makeHost(
            SnapAssistOverlayView(
                coordinator: coordinator,
                state: state,
                onSelectCandidate: { [weak self] candidate in
                    self?.commitSnapAssistCandidate(candidate)
                },
                onSelectStoppedApp: { [weak self] item in
                    self?.commitSnapAssistStoppedApp(item)
                },
                onPickFromRing: { [weak self] in
                    self?.openRingForSnapAssist()
                },
                onDismiss: { [weak self] in
                    self?.hideSnapAssist()
                }
            )
        )
        dividerHandlePanel.contentView = Self.makeHost(
            SplitDividerHandleView(
                coordinator: coordinator,
                state: state,
                onDragChanged: { [weak self] in self?.handleDividerDragMoved() },
                onDragEnded: { [weak self] in self?.handleDividerDragEnded() }
            )
        )
        dividerGuidePanel.contentView = Self.makeHost(
            SplitDividerGuideView(coordinator: coordinator, state: state)
        )

        coordinator.onSplitLayoutAutoFilled = { [weak self] screenID, dividerXQuartz in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self,
                      self.coordinator.isAccessibilityTrusted,
                      !self.isDraggingWindow,
                      !self.isDraggingDivider,
                      let screen = DisplayGeometry.allScreens().first(where: { $0.id == screenID })
                else { return }
                self.flashSeam(at: CGPoint(x: dividerXQuartz, y: screen.visibleFrameQuartz.midY))
            }
        }
        coordinator.onSnapOverlaysDismissRequested = { [weak self] in
            guard let self else { return }
            self.hideSnapAssist()
            if !self.isDraggingDivider {
                self.hideDividerHandle()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let onActivate = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hideSnapAssist()
                if !self.isDraggingDivider {
                    self.hideDividerHandle()
                }
            }
        }
        let onSpaceChange = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isDraggingDivider else { return }
                self.hideDividerHandle()
            }
        }
        workspaceObservers = [onActivate, onSpaceChange]
        refreshEventTapIfTrusted()
    }

    deinit {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    private static func makeHost<V: View>(_ view: V) -> NSView {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        return hosting
    }

    func stopInputMonitoring() {
        eventTap.invalidate()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        coordinator.setSnapEventTapActive(false)
        resetInputSession()
    }

    private func resetInputSession() {
        inputGeneration &+= 1
        isDraggingWindow = false
        pendingDividerProbe = nil
        coordinator.isExternalWindowDragActive = false
        needsLazyDragCandidateLookup = false
        candidateWindowNumber = 0
        candidatePID = 0
        activeZone = nil
        activeScreen = nil
        swallowNextLeftMouseUp = false
        doubleClickReassertWork?.cancel()
        doubleClickReassertWork = nil
        pendingDoubleClickFill = nil
        doubleClickPlan = nil
        resetDragPreviewVisuals()
        hideSnapAssist()
        clearActiveSeam()
    }

    public func refreshEventTapIfTrusted() {
        guard coordinator.isAccessibilityTrusted, cgEventTap == nil, localMonitor == nil else { return }
        let eventTypes: [CGEventType] = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .mouseMoved, .scrollWheel, .keyDown
        ]
        let mask: CGEventMask = eventTypes.reduce(0) { $0 | (1 << $1.rawValue) }
        guard eventTap.install(mask: mask, route: { type, event in
            switch type {
            case .leftMouseDown: return event.getIntegerValueField(.mouseEventClickState) == 2 ? .decidePatiently : .observe
            case .rightMouseDown: return .decide
            case .rightMouseUp: return .ignore
            case .keyDown: return event.getIntegerValueField(.keyboardEventKeycode) == 53 ? .decide : .ignore
            default: return .observe
            }
        }, reset: { [weak self] in self?.resetInputSession() }, handler: { [weak self] type, event, decision in
            self?.processTapEvent(type, event, decision) ?? false
        }) else {
            coordinator.setSnapEventTapActive(false)
            coordinator.recordDiagnosticEvent(category: "snap_tap", detail: "CGEventTap unavailable")
            installFallbackMonitors()
            return
        }
        coordinator.setSnapEventTapActive(true)
    }

    private func processTapEvent(_ type: CGEventType, _ event: CGEvent, _ decision: TapDecision?) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            eventTap.disabled(type, coordinator: coordinator, setActive: coordinator.setSnapEventTapActive)
            resetInputSession()
            return false
        }
        guard coordinator.isAccessibilityTrusted else { return false }
        switch type {
        case .leftMouseDown:
            return handleLeftMouseDown(quartzPoint: event.location,
                                       clickCount: Int(event.getIntegerValueField(.mouseEventClickState)),
                                       decision: decision)
        case .leftMouseDragged:
            if coordinator.isCursorIslandVisible { onCursorDockMotion?() }
            handleLeftMouseDragged(quartzPoint: event.location)
        case .leftMouseUp:
            if !consumeSwallowNextLeftMouseUp() {
                handleLeftMouseUp(quartzPoint: event.location, clickCount: Int(event.getIntegerValueField(.mouseEventClickState)))
            }
        case .rightMouseDown:
            decision?.resolve(isDraggingWindow)
            return handleRightMouseDown(quartzPoint: event.location)
        case .mouseMoved:
            scheduleDividerProbe(at: event.location)
        case .scrollWheel:
            let delta = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            let points = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            let effective = abs(points) > abs(delta) ? points : delta
            if abs(effective) > 0.05 { handleScrollWhileDragging(delta: effective) }
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 { return handleEscapeKey() }
        default: break
        }
        return false
    }

    private func installFallbackMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleFallbackNSEvent(event)
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleFallbackNSEvent(event)
                }
            } else {
                DispatchQueue.main.async {
                    self?.handleFallbackNSEvent(event)
                }
            }
        }
    }

    private func handleFallbackNSEvent(_ event: NSEvent) {
        guard coordinator.isAccessibilityTrusted, cgEventTap == nil else { return }

        let appKit = NSEvent.mouseLocation
        let quartz = CGPoint(x: appKit.x, y: DisplayGeometry.primaryScreenHeight() - appKit.y)
        switch event.type {
        case .leftMouseDown:
            handleLeftMouseDown(quartzPoint: quartz, clickCount: event.clickCount)
        case .leftMouseDragged:
            handleLeftMouseDragged(quartzPoint: quartz)
        case .leftMouseUp:
            handleLeftMouseUp(quartzPoint: quartz, clickCount: event.clickCount)
        case .rightMouseDown:
            _ = handleRightMouseDown(quartzPoint: quartz)
        case .keyDown:
            if event.keyCode == 53 {
                _ = handleEscapeKey()
            }
        default:
            break
        }
    }

    // MARK: - Drag Session & Snap Logic

    private func appKitPoint(fromQuartz q: CGPoint) -> CGPoint {
        CGPoint(x: q.x, y: DisplayGeometry.primaryScreenHeight() - q.y)
    }

    private func handleOtherMouseOrEscapeForAssist(quartzPoint: CGPoint) {
        guard state.snapAssistVisible else { return }
        let ptAppKit = appKitPoint(fromQuartz: quartzPoint)
        if !snapAssistPanel.frame.contains(ptAppKit) {
            hideSnapAssist()
        }
    }

    private func suppressSnapForCurrentDrag() {
        let hadVisibleOrActive = (activeZone != nil || barScreen != nil || state.previewVisible || state.barVisible)
        isSnapSuppressedForCurrentDrag = true
        cancelPendingEdgeSnapShow()
        cancelPendingTopBarShow()
        activeZone = nil
        activeScreen = nil
        state.activeZone = nil
        resetDragPreviewVisuals()
        if hadVisibleOrActive {
            performHaptic(.alignment)
        }
    }

    @discardableResult
    private func handleRightMouseDown(quartzPoint: CGPoint) -> Bool {
        if isDraggingWindow {
            suppressSnapForCurrentDrag()
            return true
        }
        handleOtherMouseOrEscapeForAssist(quartzPoint: quartzPoint)
        return false
    }

    @discardableResult
    private func handleEscapeKey() -> Bool {
        if isDraggingWindow {
            let shouldSwallow = !isSnapSuppressedForCurrentDrag
                || activeZone != nil
                || barScreen != nil
                || edgeSnapShowWork != nil
                || topBarShowWork != nil
            suppressSnapForCurrentDrag()
            return shouldSwallow
        }
        if state.snapAssistVisible {
            hideSnapAssist()
        }
        return false
    }

    private func handleScrollWhileDragging(delta: Double) {
        guard isDraggingWindow,
              barScreen == nil,
              let current = activeZone,
              let next = current.scrollCycledZone,
              let screen = activeScreen
        else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollRatioUptime >= 0.22 else { return }
        lastScrollRatioUptime = now

        activeZone = next
        state.activeZone = next
        let targetFrame = DisplayGeometry.windowSnapFrameQuartz(
            for: next,
            on: screen,
            outerMargin: snapOuterMargin,
            splitGap: snapSplitGap
        )
        updatePreview(targetFrameQuartz: targetFrame, on: screen)
        performHaptic(.alignment)
    }

    private func consumeSwallowNextLeftMouseUp() -> Bool {
        let value = swallowNextLeftMouseUp
        swallowNextLeftMouseUp = false
        return value
    }

    @discardableResult
    private func handleLeftMouseDown(quartzPoint: CGPoint, clickCount: Int = 1, decision: TapDecision? = nil) -> Bool {
        let ptAppKit = appKitPoint(fromQuartz: quartzPoint)
        pendingDoubleClickFill = nil
        swallowNextLeftMouseUp = false
        doubleClickReassertWork?.cancel()
        doubleClickReassertWork = nil

        // Clicking inside interactive Snap Assist or Divider Grip stays handled by SwiftUI controls.
        if state.snapAssistVisible {
            if snapAssistPanel.isVisible && snapAssistPanel.frame.contains(ptAppKit) {
                return false
            }
            hideSnapAssist()
        }
        if dividerHandlePanel.isVisible && dividerHandlePanel.frame.contains(ptAppKit) {
            return false
        }

        hideDividerHandle()
        cancelPendingEdgeSnapShow()
        resetDragPreviewVisuals()
        isSnapSuppressedForCurrentDrag = false
        candidateWindowNumber = 0
        candidatePID = 0
        candidateInitialFrame = .zero
        needsLazyDragCandidateLookup = false
        downQuartz = quartzPoint
        lastFrameCheckUptime = 0
        consecutiveUnmovedChecks = 0
        dragCheckExhausted = false
        isDraggingWindow = false
        cachedScreens = []
        activeZone = nil
        activeScreen = nil
        coordinator.isExternalWindowDragActive = false

        guard (coordinator.settings.windowDragSnapEnabled || coordinator.settings.splitAutoFillEnabled),
              coordinator.isAccessibilityTrusted,
              !coordinator.isGlobalInterceptionPaused
        else { return false }

        let previousPlan = doubleClickPlan
        doubleClickPlan = nil
        // A Dock press cannot start a title-bar drag on the window underneath.
        guard isCursorDockPoint?(ptAppKit) != true else { return false }
        if clickCount <= 2,
           UserDefaults(suiteName: UserDefaults.globalDomain)?.string(forKey: "AppleActionOnDoubleClick") != "Minimize" {
            let screens = DisplayGeometry.allScreens()
            let plan: DoubleClickPlan? = if clickCount == 2, let previousPlan, previousPlan.matches(quartzPoint) {
                previousPlan
            } else {
                DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: screens).map {
                    DoubleClickPlan(point: quartzPoint, screen: $0, screens: screens, fills: coordinator.settings.splitAutoFillEnabled)
                }
            }
            if clickCount == 1 {
                doubleClickPlan = plan
            } else if let plan {
                switch plan.result() {
                case nil:
                    coordinator.recordDiagnosticEvent(category: "double_click", detail: "No answer in time")
                case .some(.none):
                    break
                case .restoreFullScreen(let target):
                    if let decision, !decision.resolve(true) { return false }
                    swallowNextLeftMouseUp = decision != nil
                    let generation = inputGeneration
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.inputGeneration == generation, self.coordinator.isAccessibilityTrusted else { return }
                        self.executeDoubleClickFullScreenRestore(target)
                    }
                    return swallowNextLeftMouseUp
                case .fill(let res):
                    let dcFill = PendingDoubleClickFill(
                        windowNumber: res.windowNumber,
                        pid: res.pid,
                        preSnapFrame: res.preSnapFrame,
                        target: res.target,
                        screen: plan.screen
                    )
                    if cgEventTap != nil {
                        guard decision?.resolve(true) == true else {
                            coordinator.recordDiagnosticEvent(category: "double_click", detail: "Fill decided too late")
                            return false
                        }
                        // Swallow Click 2 before WindowServer/CSD titlebar sees it and execute complementary fill asynchronously right away.
                        swallowNextLeftMouseUp = true
                        let generation = inputGeneration
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.inputGeneration == generation, self.coordinator.isAccessibilityTrusted else { return }
                            self.executeDoubleClickComplementaryFill(dcFill)
                        }
                        return true
                    }
                    candidateWindowNumber = res.windowNumber
                    candidatePID = res.pid
                    candidateInitialFrame = res.preSnapFrame
                    cachedScreens = screens
                    pendingDoubleClickFill = dcFill
                    return false
                }
            }
        }

        // Defer WindowServer window list lookup until the user actually drags >= 4pt, keeping ordinary clicks zero-overhead.
        needsLazyDragCandidateLookup = coordinator.settings.windowDragSnapEnabled
        return false
    }

    private func handleLeftMouseDragged(quartzPoint: CGPoint) {
        guard (candidateWindowNumber != 0 || needsLazyDragCandidateLookup),
              coordinator.settings.windowDragSnapEnabled,
              !coordinator.isGlobalInterceptionPaused,
              !isDraggingDivider
        else { return }

        if !isDraggingWindow {
            guard !dragCheckExhausted else { return }
            let dragDist = hypot(quartzPoint.x - downQuartz.x, quartzPoint.y - downQuartz.y)
            guard dragDist >= 4.0 else { return }

            if needsLazyDragCandidateLookup {
                needsLazyDragCandidateLookup = false
                guard let entry = AXWindowController.windowEntryAtQuartzPoint(downQuartz) else {
                    dragCheckExhausted = true
                    return
                }
                candidateWindowNumber = entry.windowNumber
                candidatePID = entry.pid
                candidateInitialFrame = entry.frameQuartz
                cachedScreens = DisplayGeometry.allScreens()
            }
            guard candidateWindowNumber != 0 else { return }

            let now = ProcessInfo.processInfo.systemUptime
            if lastFrameCheckUptime != 0 && (now - lastFrameCheckUptime) < 0.02 {
                return
            }
            lastFrameCheckUptime = now

            guard let currentFrame = AXWindowController.windowFrameQuartz(forWindowNumber: candidateWindowNumber) else {
                dragCheckExhausted = true
                return
            }

            let originMoved = hypot(
                currentFrame.origin.x - candidateInitialFrame.origin.x,
                currentFrame.origin.y - candidateInitialFrame.origin.y
            )
            let sizeChanged = abs(currentFrame.width - candidateInitialFrame.width) > 2.5
                || abs(currentFrame.height - candidateInitialFrame.height) > 2.5

            if sizeChanged {
                snappedWindowRestoreMap.removeValue(forKey: candidateWindowNumber)
                dragCheckExhausted = true
                return
            }

            if originMoved >= 3.0 {
                isDraggingWindow = true
                coordinator.isExternalWindowDragActive = true
                if isOnboardingTopBarDemoActive {
                    coordinator.stopTopSnapBarOnboardingShowcase()
                }
                if activeSeam?.contains(candidateWindowNumber) == true {
                    clearActiveSeam()
                }
            } else {
                consecutiveUnmovedChecks += 1
                if consecutiveUnmovedChecks >= 3 && dragDist >= 80.0 {
                    dragCheckExhausted = true
                }
                return
            }
        }

        let screens = cachedScreens.isEmpty ? DisplayGeometry.allScreens() : cachedScreens
        lastDragQuartz = quartzPoint

        if isSnapSuppressedForCurrentDrag {
            cancelPendingTopBarShow()
            cancelPendingEdgeSnapShow()
            if activeZone != nil || barScreen != nil {
                activeZone = nil
                activeScreen = nil
                state.activeZone = nil
                resetDragPreviewVisuals()
            }
            return
        }

        guard let cursorScreen = DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: screens) else {
            return
        }

        // Top-Center Snap Bar state machine (Plan A: push into menu bar + two-tier dwell + post-show anti-snap guard)
        var barZone: DisplayGeometry.WindowSnapZone? = nil
        var barCard: Int? = nil
        var barTargetScreen: DisplayGeometry.ScreenInfo? = nil

        if coordinator.settings.windowDragSnapTopBarEnabled {
            if barScreen == nil {
                if let requiredDelay = DisplayGeometry.topSnapBarTriggerDelay(
                    quartzPoint: quartzPoint,
                    dragStartQuartz: downQuartz,
                    on: cursorScreen
                ) {
                    if topBarShowWork == nil
                        || topBarPendingScreenID != cursorScreen.id
                        || requiredDelay + 0.005 < topBarPendingDelay {
                        cancelPendingTopBarShow()
                        topBarPendingScreenID = cursorScreen.id
                        topBarPendingDelay = requiredDelay
                        let targetScreen = cursorScreen
                        let work = DispatchWorkItem { [weak self] in
                            guard let self,
                                  self.isDraggingWindow,
                                  !self.isSnapSuppressedForCurrentDrag,
                                  self.barScreen == nil,
                                  self.coordinator.settings.windowDragSnapTopBarEnabled,
                                  DisplayGeometry.topSnapBarTriggerContains(quartzPoint: self.lastDragQuartz, on: targetScreen)
                            else { return }
                            self.showTopSnapBar(on: targetScreen)
                        }
                        topBarShowWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + requiredDelay, execute: work)
                    }
                } else {
                    cancelPendingTopBarShow()
                }
            }

            if let activeBarScreen = barScreen {
                let keepAliveExpanded = CGRect(
                    x: barFrameQuartz.minX - 28,
                    y: activeBarScreen.frameQuartz.minY,
                    width: barFrameQuartz.width + 56,
                    height: (barFrameQuartz.maxY - activeBarScreen.frameQuartz.minY) + 24
                )
                if keepAliveExpanded.contains(quartzPoint) {
                    let elapsedSinceShow = ProcessInfo.processInfo.systemUptime - topBarShownUptime
                    if elapsedSinceShow >= 0.12 {
                        let hit = DisplayGeometry.topSnapBarHitTile(quartzPoint: quartzPoint, barFrameQuartz: barFrameQuartz)
                        barZone = hit?.zone
                        barCard = hit?.cardIndex
                        barTargetScreen = activeBarScreen
                    }
                } else {
                    hideTopSnapBar()
                }
            }
        } else {
            cancelPendingTopBarShow()
            if barScreen != nil {
                hideTopSnapBar()
            }
        }

        if state.hoveredBarZone != barZone || state.hoveredBarCard != barCard {
            state.hoveredBarZone = barZone
            state.hoveredBarCard = barCard
        }

        // Resolve final snap zone (Top Bar takes precedence over Cursor-Only 200pt edge strip)
        func isLeftEdgeZone(_ zone: DisplayGeometry.WindowSnapZone) -> Bool {
            zone.isLeftSide || zone == .topLeftQuarter || zone == .bottomLeftQuarter
        }

        let resolvedZone: DisplayGeometry.WindowSnapZone?
        let resolvedScreen: DisplayGeometry.ScreenInfo?
        if let barZone, let barTargetScreen {
            cancelPendingEdgeSnapShow()
            resolvedZone = barZone
            resolvedScreen = barTargetScreen
        } else if barScreen != nil {
            cancelPendingEdgeSnapShow()
            resolvedZone = nil
            resolvedScreen = nil
        } else if let rawEdgeZone = DisplayGeometry.windowDragEdgeSnapZone(
            atQuartzPoint: quartzPoint,
            on: cursorScreen,
            currentZone: activeZone
        ) {
            let rawIsLeft = isLeftEdgeZone(rawEdgeZone)
            let sameArmedSide: Bool = {
                guard let activeZone, activeScreen?.id == cursorScreen.id else {
                    return false
                }
                return isLeftEdgeZone(activeZone) == rawIsLeft
            }()

            if sameArmedSide {
                cancelPendingEdgeSnapShow()
                resolvedZone = rawEdgeZone
                resolvedScreen = cursorScreen
            } else {
                resolvedZone = nil
                resolvedScreen = nil
                if let requiredDelay = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
                    atQuartzPoint: quartzPoint,
                    dragStartQuartz: downQuartz,
                    on: cursorScreen,
                    allScreens: screens,
                    edgeZone: rawEdgeZone
                ) {
                    let driftedWhileDwelling = requiredDelay >= 0.15
                        && hypot(
                            quartzPoint.x - edgeSnapPendingAnchorQuartz.x,
                            quartzPoint.y - edgeSnapPendingAnchorQuartz.y
                        ) > 28
                    if edgeSnapShowWork == nil
                        || edgeSnapPendingScreenID != cursorScreen.id
                        || edgeSnapPendingIsLeft != rawIsLeft
                        || requiredDelay + 0.005 < edgeSnapPendingDelay
                        || driftedWhileDwelling {
                        cancelPendingEdgeSnapShow()
                        edgeSnapPendingScreenID = cursorScreen.id
                        edgeSnapPendingIsLeft = rawIsLeft
                        edgeSnapPendingDelay = requiredDelay
                        edgeSnapPendingAnchorQuartz = quartzPoint
                        let targetScreen = cursorScreen
                        let work = DispatchWorkItem { [weak self] in
                            guard let self,
                                  self.isDraggingWindow,
                                  !self.isSnapSuppressedForCurrentDrag,
                                  self.barScreen == nil,
                                  self.coordinator.settings.windowDragSnapEnabled
                            else { return }
                            let liveScreens = self.cachedScreens.isEmpty ? DisplayGeometry.allScreens() : self.cachedScreens
                            guard DisplayGeometry.screen(containingQuartzPoint: self.lastDragQuartz, screens: liveScreens)?.id == targetScreen.id,
                                  let confirmedZone = DisplayGeometry.windowDragEdgeSnapZone(
                                      atQuartzPoint: self.lastDragQuartz,
                                      on: targetScreen,
                                      currentZone: self.activeZone
                                  ),
                                  isLeftEdgeZone(confirmedZone) == rawIsLeft
                            else { return }
                            self.cancelPendingEdgeSnapShow()
                            self.activeZone = confirmedZone
                            self.activeScreen = targetScreen
                            self.state.activeZone = confirmedZone
                            let targetFrame = DisplayGeometry.windowSnapFrameQuartz(
                                for: confirmedZone,
                                on: targetScreen,
                                outerMargin: self.snapOuterMargin,
                                splitGap: self.snapSplitGap
                            )
                            self.updatePreview(targetFrameQuartz: targetFrame, on: targetScreen)
                            self.performHaptic(.alignment)
                        }
                        edgeSnapShowWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + requiredDelay, execute: work)
                    }
                } else {
                    cancelPendingEdgeSnapShow()
                }
            }
        } else {
            cancelPendingEdgeSnapShow()
            resolvedZone = nil
            resolvedScreen = nil
        }

        if resolvedZone != activeZone || resolvedScreen?.id != activeScreen?.id {
            activeZone = resolvedZone
            activeScreen = resolvedScreen
            state.activeZone = resolvedZone

            if let resolvedZone, let resolvedScreen {
                let targetFrame = DisplayGeometry.windowSnapFrameQuartz(
                    for: resolvedZone,
                    on: resolvedScreen,
                    outerMargin: snapOuterMargin,
                    splitGap: snapSplitGap
                )
                updatePreview(targetFrameQuartz: targetFrame, on: resolvedScreen)
                performHaptic(.alignment)
            } else {
                hidePreview()
            }
        }
    }

    private final class FullScreenRestoreBox {
        var didRestore = false
    }

    private func executeDoubleClickFullScreenRestore(_ target: AXWindowController.FullScreenDoubleClickTarget) {
        guard coordinator.isAccessibilityTrusted else { return }
        _ = AXWindowController.setFullScreen(false, of: target.window)
        performHaptic(.generic)

        let savedSize = (target.windowNumber != 0 ? fullScreenRestoreSizesByWindow.removeValue(forKey: target.windowNumber) : nil)
            ?? fullScreenRestoreSizesByPID.removeValue(forKey: target.pid)

        let generation = inputGeneration
        let box = FullScreenRestoreBox()
        let delays: [TimeInterval] = [0.32, 0.52, 0.78, 1.05]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.inputGeneration == generation, self.coordinator.isAccessibilityTrusted,
                      !box.didRestore, !AXWindowController.isFullScreen(target.window) else { return }
                box.didRestore = true
                let vis = target.screen.visibleFrameQuartz
                if let savedSize {
                    let restoreW = min(vis.width, max(360, savedSize.width))
                    let restoreH = min(vis.height, max(260, savedSize.height))
                    let x = round(vis.midX - restoreW * 0.5)
                    let y = round(vis.midY - restoreH * 0.5)
                    let restoredRect = CGRect(x: x, y: y, width: restoreW, height: restoreH).integral
                    AXWindowController.setFrame(restoredRect, of: target.window, pid: target.pid)
                } else if let live = AXWindowController.frame(of: target.window),
                          live.width >= vis.width * 0.92 && live.height >= vis.height * 0.92 {
                    let fallbackW = round(vis.width * 0.76)
                    let fallbackH = round(vis.height * 0.80)
                    let x = round(vis.midX - fallbackW * 0.5)
                    let y = round(vis.midY - fallbackH * 0.5)
                    let restoredRect = CGRect(x: x, y: y, width: fallbackW, height: fallbackH).integral
                    AXWindowController.setFrame(restoredRect, of: target.window, pid: target.pid)
                }
            }
        }
    }

    private func executeDoubleClickComplementaryFill(_ dcFill: PendingDoubleClickFill) {
        guard coordinator.isAccessibilityTrusted else { return }
        coordinator.onboardingSlotFillCount &+= 1
        let fillFrame = dcFill.target.fillFrameQuartz
        let assignedZone: DisplayGeometry.WindowSnapZone = dcFill.target.anchorIsLeft ? .rightHalf : .leftHalf
        snappedWindowRestoreMap[dcFill.windowNumber] = SnappedWindowRecord(
            preSnapSize: dcFill.preSnapFrame.size,
            snappedSize: fillFrame.size,
            zone: assignedZone,
            screenID: dcFill.screen.id
        )

        let leftSnap = dcFill.target.anchorIsLeft ? dcFill.target.anchor.windowNumber : dcFill.windowNumber
        let leftPID = dcFill.target.anchorIsLeft ? dcFill.target.anchor.pid : dcFill.pid
        let leftRect = dcFill.target.anchorIsLeft ? dcFill.target.anchor.frameQuartz : fillFrame
        let rightSnap = dcFill.target.anchorIsLeft ? dcFill.windowNumber : dcFill.target.anchor.windowNumber
        let rightPID = dcFill.target.anchorIsLeft ? dcFill.pid : dcFill.target.anchor.pid
        let rightRect = dcFill.target.anchorIsLeft ? fillFrame : dcFill.target.anchor.frameQuartz

        setActiveSideBySideSeam(
            left: .init(windowNumber: leftSnap, pid: leftPID, layer: 0, frameQuartz: leftRect),
            right: .init(windowNumber: rightSnap, pid: rightPID, layer: 0, frameQuartz: rightRect),
            screen: dcFill.screen
        )
        lastDividerValidationUptime = ProcessInfo.processInfo.systemUptime
        performHaptic(.generic)

        coordinator.cancelActiveWindowAnimations()
        coordinator.applyFrameToWindow(
            pid: dcFill.pid,
            frameQuartz: fillFrame,
            screenID: dcFill.screen.id,
            preferredWindowFrameQuartz: dcFill.preSnapFrame,
            animateResize: false,
            skipActivationIfFrontmost: true
        )

        let reassert = DispatchWorkItem { [weak self] in
            guard let self, !self.isDraggingWindow, !self.isDraggingDivider else { return }
            guard let live = AXWindowController.windowFrameQuartz(forWindowNumber: dcFill.windowNumber) else { return }
            if abs(live.width - fillFrame.width) > 16 || abs(live.minX - fillFrame.minX) > 12 {
                if let win = AXWindowController.focusedOrMatchingWindow(for: dcFill.pid, matchingFrameQuartz: live) {
                    AXWindowController.setFrame(fillFrame, of: win, pid: dcFill.pid)
                }
            }
        }
        doubleClickReassertWork?.cancel()
        doubleClickReassertWork = reassert
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: reassert)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let active = self.activeSeam else { return }
            self.flashDividerSeamHint(for: active)
        }
    }

    private func handleLeftMouseUp(quartzPoint: CGPoint, clickCount: Int = 1) {
        let wasDragging = isDraggingWindow
        let pid = candidatePID
        let windowNum = candidateWindowNumber
        let initialFrame = candidateInitialFrame
        let targetZone = activeZone
        let targetScreen = activeScreen
        let dragDist = hypot(quartzPoint.x - downQuartz.x, quartzPoint.y - downQuartz.y)
        let dragScreens = cachedScreens
        let generation = inputGeneration
        let dcFill = pendingDoubleClickFill
        pendingDoubleClickFill = nil

        cancelPendingEdgeSnapShow()
        resetDragPreviewVisuals()
        isSnapSuppressedForCurrentDrag = false
        candidateWindowNumber = 0
        candidatePID = 0
        candidateInitialFrame = .zero
        needsLazyDragCandidateLookup = false
        consecutiveUnmovedChecks = 0
        dragCheckExhausted = false
        isDraggingWindow = false
        cachedScreens = []
        activeZone = nil
        activeScreen = nil
        coordinator.isExternalWindowDragActive = false

        if !wasDragging, dragDist <= 6.0, let dcFill,
           coordinator.settings.splitAutoFillEnabled,
           UserDefaults(suiteName: UserDefaults.globalDomain)?.string(forKey: "AppleActionOnDoubleClick") != "Minimize" {
            DispatchQueue.main.async { [weak self] in
                self?.executeDoubleClickComplementaryFill(dcFill)
            }
            return
        }

        guard wasDragging, pid != 0, windowNum != 0 else { return }

        if let targetZone, let targetScreen {
            if targetZone == .fullScreen {
                let preSnapSize = snappedWindowRestoreMap[windowNum]?.preSnapSize ?? initialFrame.size
                fullScreenRestoreSizesByWindow[windowNum] = preSnapSize
                fullScreenRestoreSizesByPID[pid] = preSnapSize
                snappedWindowRestoreMap.removeValue(forKey: windowNum)
                if lastHorizontalSnap?.windowNumber == windowNum {
                    lastHorizontalSnap = nil
                }
                if activeSeam?.contains(windowNum) == true {
                    clearActiveSeam()
                }
                coordinator.clearPairedSplitGroup()
                performHaptic(.generic)

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                    guard let self, self.inputGeneration == generation, self.coordinator.isAccessibilityTrusted else { return }
                    let liveFrame = AXWindowController.windowFrameQuartz(forWindowNumber: windowNum) ?? initialFrame
                    if let win = AXWindowController.window(for: pid, matchingFrameQuartz: liveFrame)
                        ?? AXWindowController.primaryWindow(for: pid) {
                        AXWindowController.unminimizeIfNeeded(win)
                        if AXWindowController.setFullScreen(true, of: win) {
                            return
                        }
                    }
                    self.coordinator.applyFrameToWindow(
                        pid: pid,
                        frameQuartz: targetScreen.visibleFrameQuartz,
                        screenID: targetScreen.id,
                        preferredWindowFrameQuartz: liveFrame,
                        animateResize: false
                    )
                }
                return
            }

            let outerMargin = snapOuterMargin
            let splitGap = snapSplitGap
            let targetFrame = DisplayGeometry.windowSnapFrameQuartz(
                for: targetZone,
                on: targetScreen,
                outerMargin: outerMargin,
                splitGap: splitGap
            )
            let compZone = targetZone.complementaryZone
            let compFrame = DisplayGeometry.windowSnapFrameQuartz(
                for: compZone,
                on: targetScreen,
                outerMargin: outerMargin,
                splitGap: splitGap
            )

            let preSnapSize = snappedWindowRestoreMap[windowNum]?.preSnapSize ?? initialFrame.size
            snappedWindowRestoreMap[windowNum] = SnappedWindowRecord(
                preSnapSize: preSnapSize,
                snappedSize: targetFrame.size,
                zone: targetZone,
                screenID: targetScreen.id
            )
            coordinator.onboardingEdgeDragSnapCount &+= 1
            performHaptic(.generic)

            if targetZone.isLeftSide || targetZone.isRightSide {
                lastHorizontalSnap = RecentHorizontalSnap(
                    windowNumber: windowNum,
                    pid: pid,
                    zone: targetZone,
                    frameQuartz: targetFrame,
                    screenID: targetScreen.id,
                    uptime: ProcessInfo.processInfo.systemUptime
                )
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self, weak coordinator] in
                guard let self, self.inputGeneration == generation,
                      let coordinator, coordinator.isAccessibilityTrusted else { return }
                let slotStatus = AXWindowController.detectComplementarySlotStatus(
                    primaryWindowNumber: windowNum,
                    primaryZone: targetZone,
                    primaryFrameQuartz: targetFrame,
                    compZone: compZone,
                    compFrameQuartz: compFrame,
                    on: targetScreen
                )
                let preferred = AXWindowController.windowFrameQuartz(forWindowNumber: windowNum)
                coordinator.applyFrameToWindow(
                    pid: pid,
                    frameQuartz: targetFrame,
                    screenID: targetScreen.id,
                    preferredWindowFrameQuartz: preferred,
                    animateResize: false
                )

                switch slotStatus {
                case .pairedHorizontal(let partner):
                    var partnerFrame = partner.frameQuartz
                    if abs(partnerFrame.width - compFrame.width) > 20 || abs(partnerFrame.minX - compFrame.minX) > 20 {
                        if let pWin = AXWindowController.window(for: partner.pid, matchingFrameQuartz: partner.frameQuartz)
                            ?? AXWindowController.primaryWindow(for: partner.pid),
                           !AXWindowController.isFullScreen(pWin) {
                            AXWindowController.setFrame(compFrame, of: pWin, pid: partner.pid)
                            partnerFrame = compFrame
                        }
                    }
                    let primary = SplitSeam.Window(windowNumber: windowNum, pid: pid, layer: 0, frameQuartz: targetFrame)
                    let other = SplitSeam.Window(windowNumber: partner.windowNumber, pid: partner.pid, layer: 0, frameQuartz: partnerFrame)
                    self.setActiveSideBySideSeam(
                        left: targetZone.isLeftSide ? primary : other,
                        right: targetZone.isLeftSide ? other : primary,
                        screen: targetScreen
                    )
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                        guard let self, let latest = self.activeSeam,
                              latest.contains(windowNum), latest.contains(partner.windowNumber)
                        else { return }
                        self.flashDividerSeamHint(for: latest)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak coordinator] in
                        coordinator?.onboardingSlotFillCount &+= 1
                    }

                case .alreadyOccupied:
                    self.flashStackedSeam(between: targetFrame, and: compFrame, zone: targetZone)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak coordinator] in
                        coordinator?.onboardingSlotFillCount &+= 1
                    }

                case .empty:
                    if coordinator.settings.opensSplitFillPicker {
                        coordinator.offerSplitFillPicker(
                            of: targetFrame,
                            bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                        )
                    } else if coordinator.settings.splitAutoFillEnabled {
                        self.presentSnapAssist(
                            primaryWindowNumber: windowNum,
                            primaryPID: pid,
                            primaryZone: targetZone,
                            screen: targetScreen
                        )
                    }
                }
            }
            return
        }

        // Drag-away restore: if user dragged a previously snapped window cleanly away into the desktop,
        // restore its original pre-snap window size under its current position.
        if let record = snappedWindowRestoreMap[windowNum], dragDist >= 48.0 {
            let sizeStillMatches = abs(initialFrame.width - record.snappedSize.width) <= 28.0
                && abs(initialFrame.height - record.snappedSize.height) <= 28.0
            snappedWindowRestoreMap.removeValue(forKey: windowNum)
            if lastHorizontalSnap?.windowNumber == windowNum {
                lastHorizontalSnap = nil
            }
            if activeSeam?.contains(windowNum) == true {
                clearActiveSeam()
            }
            guard sizeStillMatches else { return }

            let allScreens = dragScreens.isEmpty ? DisplayGeometry.allScreens() : dragScreens
            let dropScreen = DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: allScreens)
                ?? coordinator.resolvedScreen()
                ?? allScreens.first
            guard let dropScreen else { return }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self, weak coordinator] in
                guard self?.inputGeneration == generation, let coordinator, coordinator.isAccessibilityTrusted else { return }
                let latestFrame = AXWindowController.windowFrameQuartz(forWindowNumber: windowNum) ?? initialFrame
                let vis = dropScreen.visibleFrameQuartz
                let restoreW = min(vis.width, max(240, record.preSnapSize.width))
                let restoreH = min(vis.height, max(180, record.preSnapSize.height))
                let minX = vis.minX
                let maxX = max(minX, vis.maxX - restoreW)
                let minY = vis.minY
                let maxY = max(minY, vis.maxY - restoreH)
                let targetX = min(maxX, max(minX, round(latestFrame.midX - restoreW * 0.5)))
                let targetY = min(maxY, max(minY, round(latestFrame.minY)))
                let restoredRect = CGRect(x: targetX, y: targetY, width: restoreW, height: restoreH).integral

                coordinator.applyFrameToWindow(
                    pid: pid,
                    frameQuartz: restoredRect,
                    screenID: dropScreen.id,
                    preferredWindowFrameQuartz: latestFrame,
                    animateResize: false
                )
            }
        }
    }

    // MARK: - Win11 Snap Assist Overlay + Loop Ring Integration

    private func presentSnapAssist(
        primaryWindowNumber: CGWindowID,
        primaryPID: pid_t,
        primaryZone: DisplayGeometry.WindowSnapZone,
        screen: DisplayGeometry.ScreenInfo
    ) {
        coordinator.onCursorIslandDismissRequested?()
        coordinator.onRadialCancelPendingSession?()
        snapAssistHideWork?.cancel()
        snapAssistHideWork = nil

        let outerMargin = snapOuterMargin
        let splitGap = snapSplitGap
        let compZone = primaryZone.complementaryZone
        let compFrame = DisplayGeometry.windowSnapFrameQuartz(
            for: compZone,
            on: screen,
            outerMargin: outerMargin,
            splitGap: splitGap
        )

        let oppositeDocked = AXWindowController.oppositeDockedWindowNumbers(
            for: primaryZone,
            on: screen,
            excludingWindowNumber: primaryWindowNumber
        )
        let candidates = AXWindowController.listSnapAssistCandidates(
            excludingWindowNumber: primaryWindowNumber,
            excludingWindowNumbers: oppositeDocked,
            excludingPID: primaryPID,
            ignoredBundleIDs: Set(coordinator.settings.ignoredRunningBundleIDs),
            maxCount: 6
        )

        var iconMap: [pid_t: NSImage] = [:]
        for c in candidates {
            if iconMap[c.pid] == nil, let app = NSRunningApplication(processIdentifier: c.pid) {
                iconMap[c.pid] = app.icon
            }
        }

        let primaryBundleID = NSRunningApplication(processIdentifier: primaryPID)?.bundleIdentifier
        let includeStoppedApps = !coordinator.settings.isFullDockPreset
            && (coordinator.settings.isSplitIslandsPreset || coordinator.settings.cursorIslandZones.contains(.pinnedStopped))
        let stoppedApps: [StageAppItem]
        var stoppedIconMap: [String: NSImage] = [:]
        if includeStoppedApps {
            let candidateBundleIDs = Set(candidates.map(\.bundleID))
            let runningBundleIDs = Set(coordinator.runningRegularApps.map(\.bundleIdentifier))
            stoppedApps = Array(
                coordinator.apps.filter { item in
                    let isLive = runningBundleIDs.contains(item.bundleIdentifier)
                        || coordinator.runtimeInfo[item.bundleIdentifier]?.isRunning == true
                    return coordinator.isPinnedInIsland(item.bundleIdentifier)
                        && !isLive
                        && item.bundleIdentifier != primaryBundleID
                        && !candidateBundleIDs.contains(item.bundleIdentifier)
                }
                .prefix(8)
            )
            for item in stoppedApps {
                stoppedIconMap[item.bundleIdentifier] = coordinator.discovery.icon(for: item)
            }
        } else {
            stoppedApps = []
        }

        let useDualRow = (coordinator.settings.floatingIslandLayoutStyle == .dualRow) && !stoppedApps.isEmpty
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let compAppKit = DisplayGeometry.quartzToAppKit(compFrame, primaryHeight: primaryH)
        let shadowPad: CGFloat = 24
        let tooltipHeadroom: CGFloat = 34
        let iconSize: CGFloat = 40
        let iconSpacing: CGFloat = 8
        let hasCandidates = !candidates.isEmpty
        let iconsWidth = CGFloat(candidates.count) * iconSize
            + CGFloat(max(0, candidates.count - 1)) * iconSpacing
        let dividerWidth: CGFloat = hasCandidates ? (1 + iconSpacing * 2) : 0
        let baseTopRowW = iconsWidth + dividerWidth + iconSize + 24
        let pillW: CGFloat
        let pillH: CGFloat
        if useDualRow {
            let botPillSize: CGFloat = 36
            let botSpacing: CGFloat = 6
            let botRowW = CGFloat(stoppedApps.count) * botPillSize + CGFloat(max(0, stoppedApps.count - 1)) * botSpacing + 24
            pillW = min(max(220, compAppKit.width - 28), max(baseTopRowW, botRowW))
            pillH = 108
        } else {
            let stoppedInlineW: CGFloat = stoppedApps.isEmpty
                ? 0
                : (14 + CGFloat(stoppedApps.count) * 38 + CGFloat(max(0, stoppedApps.count - 1)) * 6)
            pillW = min(max(220, compAppKit.width - 24), baseTopRowW + stoppedInlineW)
            pillH = 58
        }
        let panelW = max(240, pillW + shadowPad * 2)
        let panelH = pillH + shadowPad * 2 + tooltipHeadroom

        let panelOrigin = CGPoint(
            x: round(compAppKit.midX - panelW * 0.5),
            y: round(compAppKit.midY - (shadowPad + pillH * 0.5))
        )
        let panelRect = CGRect(origin: panelOrigin, size: CGSize(width: panelW, height: panelH)).integral
        let anchorAppKit = CGPoint(x: round(compAppKit.midX), y: round(compAppKit.midY))

        snapAssistContext = SnapAssistContext(
            primaryWindowNumber: primaryWindowNumber,
            primaryPID: primaryPID,
            primaryBundleID: primaryBundleID,
            primaryZone: primaryZone,
            compZone: compZone,
            compFrameQuartz: compFrame,
            screen: screen,
            anchorAppKit: anchorAppKit
        )

        state.snapAssistZoneLabel = compZone.label
        state.snapAssistTargetZone = compZone
        state.snapAssistCandidates = candidates
        state.snapAssistIcons = iconMap
        state.snapAssistStoppedApps = stoppedApps
        state.snapAssistStoppedIcons = stoppedIconMap

        snapAssistPanel.setFrame(panelRect, display: true)
        snapAssistPanel.contentView?.frame = NSRect(origin: .zero, size: panelRect.size)
        snapAssistPanel.alphaValue = 1
        snapAssistPanel.orderFrontRegardless()

        if coordinator.settings.ringAnimationSpeed.isInstant {
            state.snapAssistVisible = true
        } else {
            state.snapAssistVisible = false
            withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                state.snapAssistVisible = true
            }
        }
    }

    private func hideSnapAssist() {
        snapAssistHideWork?.cancel()
        snapAssistHideWork = nil
        snapAssistContext = nil

        guard state.snapAssistVisible || snapAssistPanel.isVisible else { return }
        if coordinator.settings.ringAnimationSpeed.isInstant {
            state.snapAssistVisible = false
            snapAssistPanel.alphaValue = 0
            snapAssistPanel.orderOut(nil)
            return
        }
        withAnimation(.easeOut(duration: 0.12)) {
            state.snapAssistVisible = false
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.snapAssistVisible else { return }
            self.snapAssistPanel.alphaValue = 0
            self.snapAssistPanel.orderOut(nil)
        }
        snapAssistHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    private func commitSnapAssistCandidate(_ candidate: AXWindowController.OpenWindowCandidate) {
        guard let ctx = snapAssistContext else {
            hideSnapAssist()
            return
        }
        hideSnapAssist()
        performHaptic(.generic)
        coordinator.onboardingSlotFillCount &+= 1

        if candidate.windowNumber == 0 {
            if coordinator.knownApp(forBundleID: candidate.bundleID) != nil {
                coordinator.switchToApp(
                    bundleID: candidate.bundleID,
                    preferredScreenID: ctx.screen.id,
                    overrideFrameQuartz: ctx.compFrameQuartz,
                    isSplitLayout: true
                )
            } else {
                NSRunningApplication(processIdentifier: candidate.pid)?.unhide()
                coordinator.applyFrameToWindow(
                    pid: candidate.pid,
                    frameQuartz: ctx.compFrameQuartz,
                    screenID: ctx.screen.id,
                    preferredWindowFrameQuartz: nil,
                    animateResize: false
                )
            }
            return
        }

        snappedWindowRestoreMap[candidate.windowNumber] = SnappedWindowRecord(
            preSnapSize: candidate.frameQuartz.size,
            snappedSize: ctx.compFrameQuartz.size,
            zone: ctx.compZone,
            screenID: ctx.screen.id
        )

        coordinator.applyFrameToWindow(
            pid: candidate.pid,
            frameQuartz: ctx.compFrameQuartz,
            screenID: ctx.screen.id,
            preferredWindowFrameQuartz: candidate.frameQuartz,
            animateResize: false
        )

        // Register paired split group when Left + Right sides meet
        let primaryIsLeft = ctx.primaryZone.isLeftSide
        let compIsRight = ctx.compZone.isRightSide
        let primaryIsRight = ctx.primaryZone.isRightSide
        let compIsLeft = ctx.compZone.isLeftSide
        if (primaryIsLeft && compIsRight) || (primaryIsRight && compIsLeft) {
            let primaryFrame = DisplayGeometry.windowSnapFrameQuartz(
                for: ctx.primaryZone,
                on: ctx.screen,
                outerMargin: snapOuterMargin,
                splitGap: snapSplitGap
            )
            let primary = SplitSeam.Window(windowNumber: ctx.primaryWindowNumber, pid: ctx.primaryPID, layer: 0, frameQuartz: primaryFrame)
            let filled = SplitSeam.Window(windowNumber: candidate.windowNumber, pid: candidate.pid, layer: 0, frameQuartz: ctx.compFrameQuartz)
            setActiveSideBySideSeam(
                left: primaryIsLeft ? primary : filled,
                right: primaryIsLeft ? filled : primary,
                screen: ctx.screen
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, let latest = self.activeSeam,
                      latest.contains(ctx.primaryWindowNumber), latest.contains(candidate.windowNumber)
                else { return }
                self.flashDividerSeamHint(for: latest)
            }
        } else {
            flashStackedSeam(
                between: DisplayGeometry.windowSnapFrameQuartz(
                    for: ctx.primaryZone,
                    on: ctx.screen,
                    outerMargin: snapOuterMargin,
                    splitGap: snapSplitGap
                ),
                and: ctx.compFrameQuartz,
                zone: ctx.primaryZone
            )
        }
    }

    private func commitSnapAssistStoppedApp(_ item: StageAppItem) {
        guard let ctx = snapAssistContext else {
            hideSnapAssist()
            return
        }
        hideSnapAssist()
        performHaptic(.generic)
        coordinator.onboardingSlotFillCount &+= 1

        coordinator.switchToApp(
            bundleID: item.bundleIdentifier,
            preferredScreenID: ctx.screen.id,
            overrideFrameQuartz: ctx.compFrameQuartz,
            isSplitLayout: true
        )
    }

    private func openRingForSnapAssist() {
        guard let ctx = snapAssistContext else {
            hideSnapAssist()
            return
        }
        hideSnapAssist()
        coordinator.onOpenAppRingForFillFrame?(ctx.compFrameQuartz, ctx.screen.id, ctx.anchorAppKit, ctx.primaryBundleID)
    }

    // MARK: - Shared Seam Resize (side by side, stacked, one beside a stack, 2x2)

    private func setActiveSeam(_ active: ActiveSeam?) {
        activeSeam = active
        guard let active else {
            coordinator.clearPairedSplitGroup()
            return
        }
        // Only a full-height left/right pair switches focus together.
        let seam = active.seam
        let fullHeight = active.screen.visibleFrameQuartz.height * 0.78
        guard seam.axis == .leftRight,
              seam.leading.count == 1, seam.trailing.count == 1,
              let left = seam.leading.first, let right = seam.trailing.first,
              left.frameQuartz.height >= fullHeight, right.frameQuartz.height >= fullHeight
        else { return }
        coordinator.registerPairedSplitGroup(
            leftWindowNumber: left.windowNumber,
            leftPID: left.pid,
            rightWindowNumber: right.windowNumber,
            rightPID: right.pid,
            screenID: active.screen.id
        )
    }

    private func setActiveSideBySideSeam(
        left: SplitSeam.Window,
        right: SplitSeam.Window,
        screen: DisplayGeometry.ScreenInfo
    ) {
        guard let seam = SplitSeam(
            axis: .leftRight,
            leading: [left],
            trailing: [right],
            visibleFrameQuartz: screen.visibleFrameQuartz
        ) else { return }
        setActiveSeam(ActiveSeam(seam: seam, screen: screen))
    }

    private func clearActiveSeam() {
        dividerPulseHideWork?.cancel()
        dividerPulseHideWork = nil
        state.dividerSeamPulse = false
        state.dividerSeamHovered = false
        state.dividerSeamDragging = false
        endDividerDragSession()
        setActiveSeam(nil)
        hideDividerHandle()
        hideDividerGuide()
    }

    private func endDividerDragSession() {
        pointerHider.show()
        if isDraggingDivider {
            isDraggingDivider = false
            coordinator.isExternalWindowDragActive = false
        }
        dividerDragSeam = nil
        dividerLeadingAXWindows = []
        dividerTrailingAXWindows = []
    }

    private func adoptSeam(at quartzPoint: CGPoint, now: TimeInterval, bypassThrottle: Bool = false) -> ActiveSeam? {
        if !bypassThrottle && (now - lastAutoPairScanUptime) < 0.16 {
            return nil
        }
        guard let screen = DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: DisplayGeometry.allScreens()),
              screen.visibleFrameQuartz.insetBy(dx: 16, dy: 16).contains(quartzPoint)
        else { return nil }

        lastAutoPairScanUptime = now
        guard let seam = AXWindowController.detectSplitSeam(atQuartzPoint: quartzPoint, on: screen) else {
            return nil
        }
        let active = ActiveSeam(seam: seam, screen: screen)
        setActiveSeam(active)
        lastDividerValidationUptime = now
        return active
    }

    private func flashSeam(at quartzPoint: CGPoint) {
        if let active = adoptSeam(at: quartzPoint, now: ProcessInfo.processInfo.systemUptime, bypassThrottle: true) {
            flashDividerSeamHint(for: active)
        }
    }

    /// After a quarter tile lands above or below another window, shows that their shared edge can be dragged.
    private func flashStackedSeam(between a: CGRect, and b: CGRect, zone: DisplayGeometry.WindowSnapZone) {
        guard !zone.isLeftSide, !zone.isRightSide, zone != .fullScreen else { return }
        let seamY = (min(a.maxY, b.maxY) + max(a.minY, b.minY)) * 0.5
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard let self, !self.isDraggingWindow, !self.isDraggingDivider else { return }
            self.flashSeam(at: CGPoint(x: a.midX, y: seamY))
        }
    }

    private func isInHotZone(_ point: CGPoint, of seam: SplitSeam) -> Bool {
        let across = seam.axis.position(of: point)
        let along = seam.axis == .leftRight ? point.y : point.x
        return abs(across - seam.position) <= 8
            && along >= seam.extentMin + 6
            && along <= seam.extentMax - 6
    }

    // Divider detection queries WindowServer. Return the input event before doing that work.
    private func scheduleDividerProbe(at point: CGPoint) {
        let scheduled = pendingDividerProbe != nil
        pendingDividerProbe = point
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let latest = self.pendingDividerProbe else { return }
            self.pendingDividerProbe = nil
            self.handlePassiveMouseMoved(quartzPoint: latest)
        }
    }

    private func handlePassiveMouseMoved(quartzPoint: CGPoint) {
        guard !isDraggingWindow,
              !isDraggingDivider,
              !state.snapAssistVisible,
              coordinator.isAccessibilityTrusted,
              !coordinator.isGlobalInterceptionPaused
        else {
            if !isDraggingDivider && dividerHandlePanel.isVisible {
                let ptAppKit = appKitPoint(fromQuartz: quartzPoint)
                if !dividerHandlePanel.frame.insetBy(dx: -8, dy: -8).contains(ptAppKit) {
                    hideDividerHandle()
                }
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if let active = activeSeam, isInHotZone(quartzPoint, of: active.seam) {
            let handleReady = dividerHandlePanel.isVisible && !dividerHandlePanel.ignoresMouseEvents
            guard !handleReady || now - lastDividerValidationUptime >= 0.15 else { return }
            if let live = adoptSeam(at: quartzPoint, now: now, bypassThrottle: true),
               isInHotZone(quartzPoint, of: live.seam) {
                showDividerHandle(for: live, interactive: true)
            } else {
                // Covered or moved. The seam is detected again once it is reachable.
                lastDividerValidationUptime = now
                if !state.dividerSeamPulse {
                    hideDividerHandle()
                }
            }
            return
        }

        if !state.dividerSeamPulse && dividerHandlePanel.isVisible {
            hideDividerHandle()
        }
        if let detected = adoptSeam(at: quartzPoint, now: now), isInHotZone(quartzPoint, of: detected.seam) {
            showDividerHandle(for: detected, interactive: true)
        }
    }

    private func showDividerHandle(for active: ActiveSeam, interactive: Bool = true) {
        dividerHideWork?.cancel()
        dividerHideWork = nil

        let seam = active.seam
        let thickness: CGFloat = 12
        let length = max(40, seam.extentMax - seam.extentMin)
        let quartzRect = seam.axis == .leftRight
            ? CGRect(x: seam.position - thickness * 0.5, y: seam.extentMin, width: thickness, height: length)
            : CGRect(x: seam.extentMin, y: seam.position - thickness * 0.5, width: length, height: thickness)
        let panelRect = DisplayGeometry.quartzToAppKit(
            quartzRect,
            primaryHeight: DisplayGeometry.primaryScreenHeight()
        ).integral

        if state.dividerAxis != seam.axis {
            state.dividerAxis = seam.axis
        }
        dividerHandlePanel.ignoresMouseEvents = !interactive
        if dividerHandlePanel.frame != panelRect {
            dividerHandlePanel.setFrame(panelRect, display: true)
            dividerHandlePanel.contentView?.frame = NSRect(origin: .zero, size: panelRect.size)
        }
        dividerHandlePanel.alphaValue = 1
        dividerHandlePanel.orderFrontRegardless()
    }

    private func flashDividerSeamHint(for active: ActiveSeam) {
        dividerPulseHideWork?.cancel()
        dividerPulseHideWork = nil

        withAnimation(.easeInOut(duration: 0.16)) {
            state.dividerSeamPulse = true
        }
        let keepInteractive = state.dividerSeamHovered || !dividerHandlePanel.ignoresMouseEvents && dividerHandlePanel.isVisible
        showDividerHandle(for: active, interactive: keepInteractive)

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.20)) {
                self.state.dividerSeamPulse = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self,
                      !self.state.dividerSeamHovered,
                      !self.state.dividerSeamDragging,
                      !self.isDraggingDivider,
                      !self.state.dividerSeamPulse
                else { return }
                self.hideDividerHandle()
            }
        }
        dividerPulseHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    private let pointerHider = PointerHider()

    private func hideDividerHandle() {
        dividerHideWork?.cancel()
        dividerHideWork = nil
        dividerPulseHideWork?.cancel()
        dividerPulseHideWork = nil
        state.dividerSeamPulse = false
        state.dividerSeamHovered = false
        state.dividerSeamDragging = false
        guard dividerHandlePanel.isVisible else { return }
        dividerHandlePanel.alphaValue = 0
        dividerHandlePanel.orderOut(nil)
    }

    private func dividerMousePosition(for axis: SplitSeamAxis) -> CGFloat {
        let mouse = NSEvent.mouseLocation
        return axis.position(of: CGPoint(x: mouse.x, y: DisplayGeometry.primaryScreenHeight() - mouse.y))
    }

    private func handleDividerDragMoved() {
        guard let active = activeSeam else { return }
        if !isDraggingDivider {
            let seam = active.seam
            isDraggingDivider = true
            coordinator.isExternalWindowDragActive = true
            dividerPulseHideWork?.cancel()
            dividerPulseHideWork = nil
            state.dividerSeamPulse = false
            state.dividerSeamDragging = true
            lastLiveDividerResizeUptime = 0
            coordinator.cancelActiveWindowAnimations()
            dividerDragSeam = seam
            dividerDragGrabOffset = dividerMousePosition(for: seam.axis) - seam.position
            dividerLeadingAXWindows = seam.leading.map { AXWindowController.window(for: $0.pid, matchingFrameQuartz: $0.frameQuartz) }
            dividerTrailingAXWindows = seam.trailing.map { AXWindowController.window(for: $0.pid, matchingFrameQuartz: $0.frameQuartz) }
            performHaptic(.alignment)
            // The grabber on the seam stands in for the pointer.
            pointerHider.hide()
        }
        guard let seam = dividerDragSeam else { return }

        let position = seam.clamped(dividerMousePosition(for: seam.axis) - dividerDragGrabOffset)
        updateDividerGuide(for: seam, at: position, on: active.screen)

        var origin = dividerHandlePanel.frame.origin
        if seam.axis == .leftRight {
            origin.x = round(position - dividerHandlePanel.frame.width * 0.5)
        } else {
            origin.y = round(DisplayGeometry.primaryScreenHeight() - position - dividerHandlePanel.frame.height * 0.5)
        }
        dividerHandlePanel.setFrameOrigin(origin)
        dividerHandlePanel.orderFrontRegardless()

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLiveDividerResizeUptime >= 0.016 {
            lastLiveDividerResizeUptime = now
            applySeam(seam, at: position)
        }
    }

    private func updateDividerGuide(for seam: SplitSeam, at position: CGFloat, on screen: DisplayGeometry.ScreenInfo) {
        let screenAppKit = screen.frameAppKit
        let screenQuartz = screen.frameQuartz
        let length = max(40, seam.extentMax - seam.extentMin)
        if seam.axis == .leftRight {
            let x = position - screenQuartz.minX
            let top = seam.extentMin - screenQuartz.minY
            state.dividerGuideLineLocal = CGRect(x: x - 1, y: top, width: 2, height: length)
        } else {
            let y = position - screenQuartz.minY
            let left = seam.extentMin - screenQuartz.minX
            state.dividerGuideLineLocal = CGRect(x: left, y: y - 1, width: length, height: 2)
        }

        if !state.dividerGuideVisible || !dividerGuidePanel.isVisible {
            dividerGuidePanel.setFrame(screenAppKit, display: true)
            dividerGuidePanel.contentView?.frame = NSRect(origin: .zero, size: screenAppKit.size)
            dividerGuidePanel.alphaValue = 1
            dividerGuidePanel.orderFrontRegardless()
            state.dividerGuideVisible = true
        }
    }

    private func applySeam(_ seam: SplitSeam, at position: CGFloat) {
        let frames = seam.frames(at: position)
        for (index, window) in seam.leading.enumerated() {
            if let ax = dividerLeadingAXWindows[index] {
                AXWindowController.setFrame(frames.leading[index], of: ax, pid: window.pid)
            }
        }
        for (index, window) in seam.trailing.enumerated() {
            if let ax = dividerTrailingAXWindows[index] {
                AXWindowController.setFrame(frames.trailing[index], of: ax, pid: window.pid)
            }
        }
    }

    private func handleDividerDragEnded() {
        pointerHider.show()
        state.dividerSeamDragging = false
        hideDividerGuide()
        hideDividerHandle()
        defer { endDividerDragSession() }
        guard let active = activeSeam, let seam = dividerDragSeam else { return }

        let target = seam.clamped(dividerMousePosition(for: seam.axis) - dividerDragGrabOffset)
        applySeam(seam, at: target)

        func liveFrames(_ windows: [AXUIElement?], _ fallback: [CGRect]) -> [CGRect] {
            zip(windows, fallback).map { ax, frame in ax.flatMap { AXWindowController.frame(of: $0) } ?? frame }
        }
        // An app that hit its minimum size pushes the seam back instead of overlapping its neighbour.
        let wanted = seam.frames(at: target)
        let settled = seam.settledPosition(
            target,
            actualLeading: liveFrames(dividerLeadingAXWindows, wanted.leading),
            actualTrailing: liveFrames(dividerTrailingAXWindows, wanted.trailing)
        )
        if settled != target {
            applySeam(seam, at: settled)
        }

        let final = seam.frames(at: settled)
        if let updated = seam.withFrames(
            leading: liveFrames(dividerLeadingAXWindows, final.leading),
            trailing: liveFrames(dividerTrailingAXWindows, final.trailing),
            visibleFrameQuartz: active.screen.visibleFrameQuartz
        ) {
            setActiveSeam(ActiveSeam(seam: updated, screen: active.screen))
            for window in updated.windows {
                guard let record = snappedWindowRestoreMap[window.windowNumber] else { continue }
                snappedWindowRestoreMap[window.windowNumber] = SnappedWindowRecord(
                    preSnapSize: record.preSnapSize,
                    snappedSize: window.frameQuartz.size,
                    zone: record.zone,
                    screenID: record.screenID
                )
            }
        }
        lastDividerValidationUptime = ProcessInfo.processInfo.systemUptime
        performHaptic(.generic)
    }

    private func hideDividerGuide() {
        state.dividerGuideVisible = false
        guard dividerGuidePanel.isVisible else { return }
        dividerGuidePanel.alphaValue = 0
        dividerGuidePanel.orderOut(nil)
    }

    private func cancelPendingEdgeSnapShow() {
        edgeSnapShowWork?.cancel()
        edgeSnapShowWork = nil
        edgeSnapPendingScreenID = nil
        edgeSnapPendingIsLeft = nil
        edgeSnapPendingDelay = .infinity
        edgeSnapPendingAnchorQuartz = .zero
    }

    private func resetDragPreviewVisuals() {
        cancelPendingEdgeSnapShow()
        hideTopSnapBar()
        hidePreview()
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard coordinator.settings.radialHapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    // MARK: - Drag Preview & Top Bar Animations

    private func cancelPendingTopBarShow() {
        topBarShowWork?.cancel()
        topBarShowWork = nil
        topBarPendingScreenID = nil
        topBarPendingDelay = .infinity
    }

    private func showTopSnapBar(on screen: DisplayGeometry.ScreenInfo, isOnboardingDemo: Bool = false) {
        cancelPendingTopBarShow()
        topBarHideWork?.cancel()
        topBarHideWork = nil
        if !isOnboardingDemo {
            coordinator.onboardingTopBarSeenCount &+= 1
        }

        let barQ = DisplayGeometry.topSnapBarFrameQuartz(on: screen)
        barScreen = screen
        barFrameQuartz = barQ
        topBarShownUptime = ProcessInfo.processInfo.systemUptime
        state.draggedAppIcon = isOnboardingDemo ? nil : NSRunningApplication(processIdentifier: candidatePID)?.icon

        let primaryH = DisplayGeometry.primaryScreenHeight()
        let barAppKit = DisplayGeometry.quartzToAppKit(barQ, primaryHeight: primaryH)
        let panelRect = CGRect(
            x: barAppKit.minX - topBarPadX,
            y: barAppKit.minY - topBarPadBottom,
            width: barAppKit.width + topBarPadX * 2,
            height: barAppKit.height + topBarPadTop + topBarPadBottom
        ).integral

        topBarPanel.setFrame(panelRect, display: true)
        topBarPanel.contentView?.frame = NSRect(origin: .zero, size: panelRect.size)
        topBarPanel.alphaValue = 1
        topBarPanel.orderFrontRegardless()

        if coordinator.settings.ringAnimationSpeed.isInstant {
            state.barVisible = true
        } else {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.80)) {
                state.barVisible = true
            }
        }
    }

    private func hideTopSnapBar() {
        cancelPendingTopBarShow()
        topBarHideWork?.cancel()
        topBarHideWork = nil
        barScreen = nil
        barFrameQuartz = .zero
        topBarShownUptime = 0
        state.hoveredBarZone = nil
        state.hoveredBarCard = nil

        guard state.barVisible || topBarPanel.isVisible else { return }
        if coordinator.settings.ringAnimationSpeed.isInstant {
            state.barVisible = false
            topBarPanel.alphaValue = 0
            topBarPanel.orderOut(nil)
            return
        }
        withAnimation(.easeOut(duration: 0.12)) {
            state.barVisible = false
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.barVisible else { return }
            self.topBarPanel.alphaValue = 0
            self.topBarPanel.orderOut(nil)
        }
        topBarHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    // MARK: - Onboarding Live Top Snap Bar Showcase

    public func setOnboardingTopBarShowcase(active: Bool) {
        for item in onboardingTopBarDemoWorkItems {
            item.cancel()
        }
        onboardingTopBarDemoWorkItems.removeAll()
        if let callout = onboardingTopBarCalloutPanel {
            callout.alphaValue = 0
            callout.orderOut(nil)
            callout.contentView = nil
            callout.close()
        }
        onboardingTopBarCalloutPanel = nil

        guard active else {
            isOnboardingTopBarDemoActive = false
            if !isDraggingWindow {
                cancelPendingEdgeSnapShow()
                cancelPendingTopBarShow()
                topBarHideWork?.cancel()
                topBarHideWork = nil
                previewHideWork?.cancel()
                previewHideWork = nil
                barScreen = nil
                barFrameQuartz = .zero
                topBarShownUptime = 0
                state.hoveredBarZone = nil
                state.hoveredBarCard = nil
                state.barVisible = false
                topBarPanel.alphaValue = 0
                topBarPanel.orderOut(nil)
                state.activeZone = nil
                state.previewVisible = false
                previewPanel.alphaValue = 0
                previewPanel.orderOut(nil)
            }
            return
        }

        guard !isDraggingWindow else { return }

        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseAppKit = NSEvent.mouseLocation
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        let targetScreen = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens)
            ?? coordinator.resolvedScreen()
            ?? screens.first
        guard let screen = targetScreen else { return }

        isOnboardingTopBarDemoActive = true
        showTopSnapBar(on: screen, isOnboardingDemo: true)

        let barQ = DisplayGeometry.topSnapBarFrameQuartz(on: screen)
        let barAppKit = DisplayGeometry.quartzToAppKit(barQ, primaryHeight: primaryH)
        let pillSize = CGSize(width: 300, height: 50)
        let padX: CGFloat = 24
        let padTop: CGFloat = 18
        let padBottom: CGFloat = 28
        let panelSize = CGSize(width: pillSize.width + padX * 2, height: pillSize.height + padTop + padBottom)
        let visAppKit = screen.frameAppKit
        let calloutX = min(
            max(round(barAppKit.midX - panelSize.width * 0.5), visAppKit.minX + 4),
            visAppKit.maxX - panelSize.width - 4
        )
        let calloutY = round(barAppKit.minY - pillSize.height - 10 - padBottom)
        let calloutRect = CGRect(origin: CGPoint(x: calloutX, y: calloutY), size: panelSize)

        let isDark: Bool = switch coordinator.settings.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        let calloutPanel = WindowDragOverlayPanel(
            contentRect: calloutRect,
            level: NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        )
        calloutPanel.contentView = Self.makeHost(
            OnboardingTopSnapBarCalloutView(isDark: isDark, pillSize: pillSize)
                .padding(.horizontal, padX)
                .padding(.top, padTop)
                .padding(.bottom, padBottom)
                .frame(width: calloutRect.width, height: calloutRect.height)
        )
        onboardingTopBarCalloutPanel = calloutPanel
        calloutPanel.alphaValue = 0
        calloutPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            calloutPanel.animator().alphaValue = 1
        }

        for step in DragSnapDemo.stages {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isOnboardingTopBarDemoActive else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.80)) {
                    self.state.hoveredBarZone = step.zone
                    self.state.hoveredBarCard = DisplayGeometry.topSnapBarCards.firstIndex { card in
                        card.tiles.contains { $0.zone == step.zone }
                    }
                }
                self.state.activeZone = step.zone
                let targetQ = DisplayGeometry.windowSnapFrameQuartz(
                    for: step.zone,
                    on: screen,
                    outerMargin: self.snapOuterMargin,
                    splitGap: self.snapSplitGap
                )
                self.updatePreview(targetFrameQuartz: targetQ, on: screen)
            }
            onboardingTopBarDemoWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay, execute: item)
        }

        let finishItem = DispatchWorkItem { [weak self] in
            self?.coordinator.stopTopSnapBarOnboardingShowcase()
        }
        onboardingTopBarDemoWorkItems.append(finishItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + DragSnapDemo.barDuration, execute: finishItem)
    }

    private func updatePreview(targetFrameQuartz: CGRect, on screenInfo: DisplayGeometry.ScreenInfo) {
        previewHideWork?.cancel()
        previewHideWork = nil

        let screenAppKit = screenInfo.frameAppKit
        let targetAppKit = DisplayGeometry.quartzToAppKit(
            targetFrameQuartz,
            primaryHeight: DisplayGeometry.primaryScreenHeight()
        ).integral
        let localRect = CGRect(
            x: targetAppKit.minX - screenAppKit.minX,
            y: screenAppKit.maxY - targetAppKit.maxY,
            width: max(40, targetAppKit.width),
            height: max(40, targetAppKit.height)
        )
        let speed = coordinator.settings.ringAnimationSpeed
        let needsSetup = !state.previewVisible || !previewPanel.isVisible || state.previewScreenFrameAppKit != screenAppKit

        if needsSetup {
            state.previewScreenFrameAppKit = screenAppKit
            previewPanel.setFrame(screenAppKit, display: true)
            previewPanel.contentView?.frame = NSRect(origin: .zero, size: screenAppKit.size)
            if speed.isInstant {
                state.previewTargetRectLocal = localRect
                state.previewVisible = true
                previewPanel.alphaValue = 1
                previewPanel.orderFrontRegardless()
            } else {
                let initialRect: CGRect
                if let zone = state.activeZone {
                    let isLeft = zone.isLeftSide || zone == .topLeftQuarter || zone == .bottomLeftQuarter
                    let isRight = zone.isRightSide || zone == .topRightQuarter || zone == .bottomRightQuarter
                    if isLeft {
                        initialRect = CGRect(
                            x: localRect.minX,
                            y: localRect.minY + localRect.height * 0.02,
                            width: max(24, localRect.width * 0.88),
                            height: localRect.height * 0.96
                        )
                    } else if isRight {
                        let startW = max(24, localRect.width * 0.88)
                        initialRect = CGRect(
                            x: localRect.maxX - startW,
                            y: localRect.minY + localRect.height * 0.02,
                            width: startW,
                            height: localRect.height * 0.96
                        )
                    } else {
                        initialRect = localRect.insetBy(dx: localRect.width * 0.035, dy: localRect.height * 0.035)
                    }
                } else {
                    initialRect = localRect.insetBy(dx: localRect.width * 0.035, dy: localRect.height * 0.035)
                }
                state.previewTargetRectLocal = initialRect
                state.previewVisible = false
                previewPanel.alphaValue = 1
                previewPanel.orderFrontRegardless()
                withAnimation(.spring(response: max(0.12, speed.previewFrameDuration * 0.85), dampingFraction: 0.82)) {
                    state.previewTargetRectLocal = localRect
                    state.previewVisible = true
                }
            }
        } else if speed.isInstant {
            state.previewTargetRectLocal = localRect
        } else {
            withAnimation(.spring(response: max(0.11, speed.previewFrameDuration * 0.78), dampingFraction: 0.84)) {
                state.previewTargetRectLocal = localRect
            }
        }
        if state.barVisible {
            topBarPanel.orderFrontRegardless()
        }
    }

    private func hidePreview() {
        previewHideWork?.cancel()
        previewHideWork = nil
        state.activeZone = nil
        guard state.previewVisible || previewPanel.isVisible else { return }

        let speed = coordinator.settings.ringAnimationSpeed
        if speed.isInstant {
            state.previewVisible = false
            previewPanel.alphaValue = 0
            previewPanel.orderOut(nil)
            return
        }
        let fade = max(0.08, speed.fadeOutDuration)
        withAnimation(.easeOut(duration: fade)) {
            state.previewVisible = false
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.previewVisible else { return }
            self.previewPanel.alphaValue = 0
            self.previewPanel.orderOut(nil)
        }
        previewHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.02, execute: work)
    }
}

// MARK: - SwiftUI Overlay Views

private struct WindowDragSnapPreviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState

    var body: some View {
        let isDark = (colorScheme == .dark)
        let settings = coordinator.settings
        let radius = CGFloat(settings.previewCornerRadius)
        let borderW = CGFloat(settings.previewBorderThickness)
        let targetRect = state.previewTargetRectLocal
        let palette = LoopThemeColors.colors(for: settings)

        GeometryReader { _ in
            if targetRect.width > 1 && targetRect.height > 1 {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [palette.primary.opacity(0.14), palette.secondary.opacity(0.07)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(isDark ? 0.14 : 0.26), lineWidth: 1)

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        // One colour: a gradient here is drawn into a bitmap the size of the whole preview.
                        .strokeBorder(
                            settings.radialTheme == .appleGlass
                                ? Color.white.opacity(isDark ? 0.58 : 0.90)
                                : palette.primary,
                            lineWidth: borderW
                        )
                        .shadow(color: palette.primary.opacity(isDark ? 0.22 : 0.32), radius: 14)
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .frame(width: targetRect.width, height: targetRect.height)
                .position(x: targetRect.midX, y: targetRect.midY)
                .opacity(state.previewVisible ? 1 : 0)
            }
        }
        .ignoresSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WindowDragTopSnapBarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState
    let barSize: CGSize
    let topPadding: CGFloat

    private var isDarkSurface: Bool {
        colorScheme == .dark || coordinator.settings.dynamicIslandTheme == .obsidian
    }

    private var isInstant: Bool {
        reduceMotion || coordinator.settings.ringAnimationSpeed.isInstant
    }

    private func accent(for zone: DisplayGeometry.WindowSnapZone) -> Color {
        zone == .fullScreen
            ? Color(red: 0.17, green: 0.78, blue: 0.28)
            : LoopThemeColors.colors(for: coordinator.settings).primary
    }

    var body: some View {
        let cards = DisplayGeometry.topSnapBarCardRects(in: barSize)
        let tiles = DisplayGeometry.topSnapBarTileRects(in: barSize)
        let hoveredCard = state.hoveredBarZone == nil ? nil : state.hoveredBarCard

        ZStack(alignment: .topLeading) {
            barShell

            ForEach(cards, id: \.cardIndex) { card in
                let isHot = hoveredCard == card.cardIndex
                ZStack(alignment: .topLeading) {
                    ForEach(tiles.filter { $0.cardIndex == card.cardIndex }, id: \.tileIndex) { tile in
                        tileCell(
                            zone: tile.zone,
                            rect: tile.rect.offsetBy(dx: -card.rect.minX, dy: -card.rect.minY),
                            cardSize: card.rect.size,
                            isHovered: isHot && state.hoveredBarZone == tile.zone
                        )
                    }
                }
                .frame(width: card.rect.width, height: card.rect.height, alignment: .topLeading)
                .scaleEffect(isHot && !reduceMotion ? 1.07 : 1.0)
                .opacity(hoveredCard == nil || isHot ? 1.0 : 0.62)
                .animation(isInstant ? nil : .spring(response: 0.26, dampingFraction: 0.72), value: hoveredCard)
                .scaleEffect(state.barVisible || isInstant ? 1.0 : 0.82)
                .animation(
                    isInstant ? nil : .spring(response: 0.34, dampingFraction: 0.70).delay(state.barVisible ? Double(card.cardIndex) * 0.022 : 0),
                    value: state.barVisible
                )
                .position(x: card.rect.midX, y: card.rect.midY)
                .zIndex(isHot ? 1 : 0)
            }

        }
        .frame(width: barSize.width, height: barSize.height)
        .padding(.top, topPadding)
        .scaleEffect(state.barVisible || reduceMotion ? 1.0 : 0.92, anchor: .top)
        .offset(y: state.barVisible || reduceMotion ? 0 : -30)
        .opacity(state.barVisible ? 1.0 : 0.0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var barShell: some View {
        glassSurface(radius: DisplayGeometry.topSnapBarCornerRadius, isCompanion: false)
            .background {
                iRingOuterShadow(
                    shape: RoundedRectangle(cornerRadius: DisplayGeometry.topSnapBarCornerRadius, style: .continuous),
                    color: .black.opacity(isDarkSurface ? 0.42 : 0.22),
                    radius: 20,
                    y: 8
                )
            }
    }

    private func glassSurface(radius: CGFloat, isCompanion: Bool) -> some View {
        iRingRoundedGlassSurface(
            cornerRadius: radius,
            theme: coordinator.settings.dynamicIslandTheme,
            glassOpacity: coordinator.settings.clampedGlassOpacity,
            isCompanion: isCompanion
        )
    }

    /// Corners on the outside of the miniature display follow the bar's own curve. Inner corners stay tight.
    private func tileShape(rect: CGRect, cardSize: CGSize) -> UnevenRoundedRectangle {
        let outer = DisplayGeometry.topSnapBarCardCornerRadius
        let inner: CGFloat = 4.5
        let left = rect.minX < 1, right = rect.maxX > cardSize.width - 1
        let top = rect.minY < 1, bottom = rect.maxY > cardSize.height - 1
        return UnevenRoundedRectangle(
            topLeadingRadius: left && top ? outer : inner,
            bottomLeadingRadius: left && bottom ? outer : inner,
            bottomTrailingRadius: right && bottom ? outer : inner,
            topTrailingRadius: right && top ? outer : inner,
            style: .continuous
        )
    }

    /// Tiles keep their own frosting, so the layouts stay readable when the bar is set to fully clear.
    @ViewBuilder
    private func tileBackdrop(_ shape: UnevenRoundedRectangle) -> some View {
        if coordinator.settings.dynamicIslandTheme == .appleGlass {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
    }

    private func tileCell(
        zone: DisplayGeometry.WindowSnapZone,
        rect: CGRect,
        cardSize: CGSize,
        isHovered: Bool
    ) -> some View {
        let shape = tileShape(rect: rect, cardSize: cardSize)
        let accent = accent(for: zone)
        let iconSide = min(30, min(rect.width, rect.height) - 8)

        return ZStack {
            tileBackdrop(shape)
            shape.fill(
                LinearGradient(
                    colors: isDarkSurface
                        ? [Color.white.opacity(0.26), Color.white.opacity(0.14)]
                        : [Color.white.opacity(0.66), Color.white.opacity(0.40)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            shape.fill(LinearGradient(colors: [accent.mix(with: .white, by: 0.24), accent], startPoint: .top, endPoint: .bottom))
                .opacity(isHovered ? 1 : 0)
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isHovered ? 0.85 : (isDarkSurface ? 0.40 : 0.95)),
                        Color.white.opacity(isHovered ? 0.25 : (isDarkSurface ? 0.10 : 0.35))
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.9
            )
            // Thin contact line so light tiles stay visible on clear glass over a white window.
            shape.stroke(Color.black.opacity(isDarkSurface ? 0.22 : 0.13), lineWidth: 0.6)

            if isHovered, let icon = state.draggedAppIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSide, height: iconSide)
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1.5)
                    .transition(isInstant ? .identity : .scale(scale: 0.5).combined(with: .opacity))
            } else if zone == .fullScreen {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isHovered ? Color.white : iRingDesignTokens.inkPrimary(dark: isDarkSurface).opacity(0.62))
            }
        }
        .frame(width: rect.width, height: rect.height)
        .shadow(color: accent.opacity(isHovered ? 0.55 : 0), radius: 9, y: 3)
        .position(x: rect.midX, y: rect.midY)
        .animation(isInstant ? nil : .spring(response: 0.22, dampingFraction: 0.76), value: isHovered)
    }

}

private struct SnapAssistOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState
    let onSelectCandidate: (AXWindowController.OpenWindowCandidate) -> Void
    let onSelectStoppedApp: (StageAppItem) -> Void
    let onPickFromRing: () -> Void
    let onDismiss: () -> Void

    @State private var hoveredCandidateID: String? = nil
    @State private var hoveredStoppedBundleID: String? = nil
    @State private var isRingButtonHovered: Bool = false

    private var activeHoverLabel: String? {
        if isRingButtonHovered {
            return L10n.t("快捷圆环", "Loop")
        }
        if let hoveredStoppedBundleID,
           let stopped = state.snapAssistStoppedApps.first(where: { $0.bundleIdentifier == hoveredStoppedBundleID }) {
            return stopped.displayName
        }
        guard let hoveredCandidateID,
              let candidate = state.snapAssistCandidates.first(where: { $0.id == hoveredCandidateID })
        else { return nil }
        let sameAppCount = state.snapAssistCandidates.filter { $0.pid == candidate.pid }.count
        let trimmed = candidate.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if sameAppCount > 1,
           !trimmed.isEmpty,
           trimmed.caseInsensitiveCompare(candidate.appName) != .orderedSame {
            let short = trimmed.count > 22 ? String(trimmed.prefix(21)) + "…" : trimmed
            return "\(candidate.appName) - \(short)"
        }
        return candidate.appName
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        let isObsidian = (coordinator.settings.dynamicIslandTheme == .obsidian)
        let palette = LoopThemeColors.colors(for: coordinator.settings)
        let isDualRow = (coordinator.settings.floatingIslandLayoutStyle == .dualRow) && !state.snapAssistStoppedApps.isEmpty

        VStack(spacing: 8) {
            Spacer(minLength: 0)

            if let label = activeHoverLabel {
                hoverLabelCapsule(label: label, isDark: isDark, isObsidian: isObsidian)
            }

            contentCard(isDualRow: isDualRow, isDark: isDark, isObsidian: isObsidian, primary: palette.primary, secondary: palette.secondary)
                .background(shellBackground(isDualRow: isDualRow, isDark: isDark, isObsidian: isObsidian))
                .overlay(shellBorder(isDualRow: isDualRow, isDark: isDark, isObsidian: isObsidian))
                .shadow(color: .black.opacity(isDark || isObsidian ? 0.46 : 0.19), radius: 18, y: 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .scaleEffect(state.snapAssistVisible ? 1.0 : 0.94)
        .opacity(state.snapAssistVisible ? 1.0 : 0.0)
    }

    private func indexedCandidates() -> [(candidate: AXWindowController.OpenWindowCandidate, dupIndex: Int?)] {
        let candidates = state.snapAssistCandidates
        let pidCounts = Dictionary(grouping: candidates, by: \.pid).mapValues(\.count)
        var pidIndices: [pid_t: Int] = [:]
        return candidates.map { c in
            if (pidCounts[c.pid] ?? 0) > 1 {
                let next = (pidIndices[c.pid] ?? 0) + 1
                pidIndices[c.pid] = next
                return (c, next)
            }
            return (c, nil)
        }
    }

    @ViewBuilder
    private func hoverLabelCapsule(label: String, isDark: Bool, isObsidian: Bool) -> some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(isObsidian ? Color.white.opacity(0.92) : Color.primary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isObsidian ? AnyShapeStyle(Color.black.opacity(0.84)) : AnyShapeStyle(.ultraThinMaterial))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        Color.white.opacity(isObsidian ? 0.22 : (isDark ? 0.24 : 0.72)),
                        lineWidth: 0.75
                    )
            )
            .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
            .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
    }

    @ViewBuilder
    private func contentCard(
        isDualRow: Bool,
        isDark: Bool,
        isObsidian: Bool,
        primary: Color,
        secondary: Color
    ) -> some View {
        if isDualRow {
            VStack(spacing: 0) {
                topRowView(includeInlineStopped: false, isDark: isDark, isObsidian: isObsidian, primary: primary, secondary: secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 9)
                    .padding(.bottom, 7)
                    .frame(height: 54)

                Rectangle()
                    .fill(isObsidian ? Color.white.opacity(0.14) : Color.primary.opacity(0.12))
                    .frame(height: 0.8)
                    .padding(.horizontal, 14)

                stoppedRowView(isDark: isDark, isObsidian: isObsidian, primary: primary)
                    .padding(.horizontal, 12)
                    .padding(.top, 7)
                    .padding(.bottom, 9)
                    .frame(height: 53)
            }
        } else {
            let inlineCount = state.snapAssistCandidates.count + state.snapAssistStoppedApps.count + 1
            if inlineCount > 7 {
                ScrollView(.horizontal, showsIndicators: false) {
                    topRowView(includeInlineStopped: true, isDark: isDark, isObsidian: isObsidian, primary: primary, secondary: secondary)
                        .padding(.horizontal, 12)
                }
                .padding(.vertical, 9)
                .frame(height: 58)
            } else {
                topRowView(includeInlineStopped: true, isDark: isDark, isObsidian: isObsidian, primary: primary, secondary: secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(height: 58)
            }
        }
    }

    @ViewBuilder
    private func topRowView(includeInlineStopped: Bool, isDark: Bool, isObsidian: Bool, primary: Color, secondary: Color) -> some View {
        let entries = indexedCandidates()
        let showInlineStopped = includeInlineStopped && !state.snapAssistStoppedApps.isEmpty
        HStack(spacing: 8) {
            ForEach(entries, id: \.candidate.id) { entry in
                candidateButton(candidate: entry.candidate, dupIndex: entry.dupIndex, isDark: isDark, isObsidian: isObsidian, primary: primary)
            }

            if showInlineStopped {
                if !state.snapAssistCandidates.isEmpty {
                    Rectangle()
                        .fill(isObsidian ? Color.white.opacity(0.18) : Color.primary.opacity(0.15))
                        .frame(width: 1, height: 24)
                }
                HStack(spacing: 6) {
                    ForEach(state.snapAssistStoppedApps, id: \.bundleIdentifier) { item in
                        stoppedAppButton(item: item, isInline: true, isDark: isDark, isObsidian: isObsidian, primary: primary)
                    }
                }
            }

            if !state.snapAssistCandidates.isEmpty || showInlineStopped {
                Rectangle()
                    .fill(isObsidian ? Color.white.opacity(0.18) : Color.primary.opacity(0.15))
                    .frame(width: 1, height: 24)
            }

            ringPickerButton(isDark: isDark, isObsidian: isObsidian, primary: primary, secondary: secondary)
        }
    }

    @ViewBuilder
    private func candidateButton(
        candidate: AXWindowController.OpenWindowCandidate,
        dupIndex: Int?,
        isDark: Bool,
        isObsidian: Bool,
        primary: Color
    ) -> some View {
        let isHover = (hoveredCandidateID == candidate.id)
        Button {
            onSelectCandidate(candidate)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let icon = state.snapAssistIcons[candidate.pid] {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isObsidian ? .white : .primary)
                }

                if let dupIdx = dupIndex {
                    Text("\(dupIdx)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(primary))
                        .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 0.8))
                        .offset(x: 2, y: 2)
                }
            }
            .frame(width: 40, height: 40)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isHover
                            ? (isObsidian ? Color.white.opacity(0.16) : primary.opacity(isDark ? 0.24 : 0.14))
                            : Color.clear
                    )
            )
            .scaleEffect(isHover ? 1.15 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.spring(response: 0.20, dampingFraction: 0.76)) {
                hoveredCandidateID = hovering
                    ? candidate.id
                    : (hoveredCandidateID == candidate.id ? nil : hoveredCandidateID)
            }
        }
    }

    @ViewBuilder
    private func ringPickerButton(isDark: Bool, isObsidian: Bool, primary: Color, secondary: Color) -> some View {
        Button(action: onPickFromRing) {
            ZStack {
                Circle()
                    .fill(
                        isRingButtonHovered
                            ? primary.opacity(isObsidian ? 0.30 : (isDark ? 0.26 : 0.16))
                            : (isObsidian ? Color.white.opacity(0.10) : Color.primary.opacity(isDark ? 0.12 : 0.06))
                    )
                Image(systemName: "circle.dashed")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [primary, secondary],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .frame(width: 40, height: 40)
            .scaleEffect(isRingButtonHovered ? 1.15 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.spring(response: 0.20, dampingFraction: 0.76)) {
                isRingButtonHovered = hovering
            }
        }
    }

    @ViewBuilder
    private func stoppedRowView(isDark: Bool, isObsidian: Bool, primary: Color) -> some View {
        HStack(spacing: 6) {
            ForEach(state.snapAssistStoppedApps, id: \.bundleIdentifier) { item in
                stoppedAppButton(item: item, isInline: false, isDark: isDark, isObsidian: isObsidian, primary: primary)
            }
        }
    }

    @ViewBuilder
    private func stoppedAppButton(
        item: StageAppItem,
        isInline: Bool,
        isDark: Bool,
        isObsidian: Bool,
        primary: Color
    ) -> some View {
        let isHover = (hoveredStoppedBundleID == item.bundleIdentifier)
        let iconSide: CGFloat = isInline ? 30 : 28
        let cellSide: CGFloat = isInline ? 38 : 36
        Button {
            onSelectStoppedApp(item)
        } label: {
            Group {
                if let icon = state.snapAssistStoppedIcons[item.bundleIdentifier] {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: iconSide, height: iconSide)
                        .saturation(isHover ? 1.0 : 0.24)
                        .brightness(isHover ? 0.0 : -0.11)
                        .opacity(isHover ? 1.0 : 0.58)
                        .shadow(
                            color: Color.black.opacity(isHover ? 0.34 : 0.14),
                            radius: isHover ? 7 : 3,
                            x: 0,
                            y: isHover ? 4 : 2
                        )
                } else {
                    Image(systemName: "app")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isObsidian ? .white : .primary)
                        .opacity(isHover ? 1.0 : 0.58)
                }
            }
            .frame(width: cellSide, height: cellSide)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isHover
                            ? (isObsidian ? Color.white.opacity(0.15) : primary.opacity(isDark ? 0.22 : 0.12))
                            : Color.clear
                    )
            )
            .scaleEffect(isHover ? 1.15 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.76), value: isHover)
        }
        .buttonStyle(.plain)
        .help("\(item.displayName) — " + L10n.t("点击启动并填入分屏", "Click to launch into split"))
        .onHover { hovering in
            withAnimation(.spring(response: 0.20, dampingFraction: 0.76)) {
                hoveredStoppedBundleID = hovering
                    ? item.bundleIdentifier
                    : (hoveredStoppedBundleID == item.bundleIdentifier ? nil : hoveredStoppedBundleID)
            }
        }
    }

    @ViewBuilder
    private func shellBackground(isDualRow: Bool, isDark: Bool, isObsidian: Bool) -> some View {
        if isDualRow {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            if isObsidian {
                shape.fill(Color.black.opacity(0.88))
            } else {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(isDark ? 0.10 : 0.42), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        } else {
            let shape = Capsule()
            if isObsidian {
                shape.fill(Color.black.opacity(0.88))
            } else {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(isDark ? 0.10 : 0.42), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func shellBorder(isDualRow: Bool, isDark: Bool, isObsidian: Bool) -> some View {
        let grad = LinearGradient(
            colors: isObsidian
                ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                : [Color.white.opacity(isDark ? 0.32 : 0.80), Color.white.opacity(isDark ? 0.08 : 0.18)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        if isDualRow {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(grad, lineWidth: 1.0)
        } else {
            Capsule().strokeBorder(grad, lineWidth: 1.0)
        }
    }
}

/// The slim white grabber in the middle of a seam, like the one between split apps on iPad.
private struct SeamGrabber: View {
    let axis: SplitSeamAxis
    let isPressed: Bool

    var body: some View {
        let thickness: CGFloat = isPressed ? 7 : 5
        let length: CGFloat = isPressed ? 56 : 44
        Capsule()
            .fill(Color.white)
            .overlay(Capsule().strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5))
            .frame(width: axis == .leftRight ? thickness : length, height: axis == .leftRight ? length : thickness)
            .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
            .allowsHitTesting(false)
    }
}

private struct SplitDividerHandleView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var didPushCursor = false

    private func updateResizeCursor() {
        let shouldShow = isHovered || isDragging
        if shouldShow && !didPushCursor {
            (state.dividerAxis == .leftRight ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            didPushCursor = true
        } else if !shouldShow && didPushCursor {
            NSCursor.pop()
            didPushCursor = false
        }
    }

    var body: some View {
        let palette = LoopThemeColors.colors(for: coordinator.settings)
        let isSideBySide = (state.dividerAxis == .leftRight)
        let lineWidth: CGFloat = isHovered ? 2.5 : 2.0
        let showSeamGlow = !isDragging && (isHovered || state.dividerSeamPulse)
        let lineAlpha: Double = isHovered ? 0.88 : (state.dividerSeamPulse ? 0.68 : 0.0)

        ZStack {
            if showSeamGlow {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                palette.primary.opacity(0),
                                palette.primary.opacity(lineAlpha),
                                palette.secondary.opacity(lineAlpha),
                                palette.primary.opacity(0)
                            ],
                            startPoint: isSideBySide ? .top : .leading,
                            endPoint: isSideBySide ? .bottom : .trailing
                        )
                    )
                    .frame(width: isSideBySide ? lineWidth : nil, height: isSideBySide ? nil : lineWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shadow(color: palette.primary.opacity(isHovered ? 0.45 : 0.28), radius: 5)
                    .transition(.opacity)
                SeamGrabber(axis: state.dividerAxis, isPressed: false)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
            state.dividerSeamHovered = hovering
            updateResizeCursor()
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    isDragging = true
                    state.dividerSeamDragging = true
                    updateResizeCursor()
                    onDragChanged()
                }
                .onEnded { _ in
                    isDragging = false
                    state.dividerSeamDragging = false
                    updateResizeCursor()
                    onDragEnded()
                }
        )
        .onDisappear {
            isHovered = false
            isDragging = false
            state.dividerSeamHovered = false
            state.dividerSeamDragging = false
            updateResizeCursor()
        }
    }
}

private struct SplitDividerGuideView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState

    var body: some View {
        let palette = LoopThemeColors.colors(for: coordinator.settings)

        GeometryReader { _ in
            if state.dividerGuideVisible {
                let isSideBySide = (state.dividerAxis == .leftRight)
                let line = state.dividerGuideLineLocal
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    palette.primary.opacity(0.05),
                                    palette.primary.opacity(0.85),
                                    palette.secondary.opacity(0.85),
                                    palette.primary.opacity(0.05)
                                ],
                                startPoint: isSideBySide ? .top : .leading,
                                endPoint: isSideBySide ? .bottom : .trailing
                            )
                        )
                        .frame(width: line.width, height: line.height)
                        .position(x: line.midX, y: line.midY)
                        .shadow(color: palette.primary.opacity(0.42), radius: 6)

                    SeamGrabber(axis: state.dividerAxis, isPressed: true)
                        .position(x: line.midX, y: line.midY)
                }
            }
        }
        .ignoresSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OnboardingTopSnapBarCalloutView: View {
    let isDark: Bool
    let pillSize: CGSize

    var body: some View {
        let accentBlue = isDark
            ? Color(red: 0.16, green: 0.59, blue: 1.0)
            : Color(red: 0.0, green: 0.40, blue: 0.80)
        let bg = isDark ? Color(red: 0.055, green: 0.067, blue: 0.090) : Color.white
        let border = isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.10)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        HStack(spacing: 10) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accentBlue)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.t("顶部布局栏", "Top Snap Bar"))
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(isDark ? Color.white : Color.primary)
                Text(L10n.t("拖到顶部中央，选好布局再松手。", "Drag to the top, pick a tile and release."))
                    .font(.system(size: 11))
                    .foregroundStyle(isDark ? Color.white.opacity(0.72) : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .frame(width: pillSize.width, height: pillSize.height)
        .background(.ultraThinMaterial, in: shape)
        .background(bg.opacity(isDark ? 0.78 : 0.86), in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: 0.85))
        .clipShape(shape)
        .shadow(color: .black.opacity(isDark ? 0.34 : 0.14), radius: 14, y: 5)
        .allowsHitTesting(false)
    }
}
