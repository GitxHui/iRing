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
    @Published var dividerGuideScreenAppKit: CGRect = .zero
    @Published var dividerGuideLocalX: CGFloat = 0
    @Published var dividerGuideLocalTop: CGFloat = 0
    @Published var dividerGuideLocalHeight: CGFloat = 0
    @Published var dividerGuideBadgeLocalY: CGFloat = 0
    @Published var dividerGuideRatio: CGFloat = 0.5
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

    // Active paired left+right split windows sharing a draggable divider
    private struct SplitWindowPair {
        let leftWindowNumber: CGWindowID
        let leftPID: pid_t
        let rightWindowNumber: CGWindowID
        let rightPID: pid_t
        let screen: DisplayGeometry.ScreenInfo
        var splitRatio: CGFloat
        var leftFrameQuartz: CGRect
        var rightFrameQuartz: CGRect
        var dividerXQuartz: CGFloat
        var stageMinYQuartz: CGFloat
        var stageMaxYQuartz: CGFloat
    }
    private var activeSplitPair: SplitWindowPair? = nil
    private var lastDividerValidationUptime: TimeInterval = 0
    private var lastAutoPairScanUptime: TimeInterval = 0
    private var pendingDividerProbe: CGPoint?
    private var isDraggingDivider: Bool = false
    private var dividerDragStartRatio: CGFloat = 0.5
    private var dividerLeftAXWindow: AXUIElement? = nil
    private var dividerRightAXWindow: AXUIElement? = nil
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
    private var swallowNextLeftMouseUp: Bool = false
    private var doubleClickReassertWork: DispatchWorkItem? = nil

    private var previewHideWork: DispatchWorkItem?
    private var topBarShowWork: DispatchWorkItem?
    private var topBarPendingScreenID: String? = nil
    private var topBarPendingDelay: TimeInterval = .infinity
    private var topBarShownUptime: TimeInterval = 0
    private var lastDragQuartz: CGPoint = .zero
    private var isSnapSuppressedForCurrentDrag: Bool = false
    private var swallowNextRightMouseUp: Bool = false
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

    private let topBarPadX: CGFloat = 20
    private let topBarPadTop: CGFloat = 8
    private let topBarPadBottom: CGFloat = 38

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
            contentRect: NSRect(x: 0, y: 0, width: barSize.width + 40, height: barSize.height + 46),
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
                onDragChanged: { [weak self] mouseAppKitX in
                    self?.handleDividerDragMoved(mouseAppKitX: mouseAppKitX)
                },
                onDragEnded: { [weak self] mouseAppKitX in
                    self?.handleDividerDragEnded(mouseAppKitX: mouseAppKitX)
                }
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
                let probe = CGPoint(x: dividerXQuartz, y: screen.visibleFrameQuartz.midY)
                if let pair = self.tryAdoptAdjacentSplitPair(at: probe, now: ProcessInfo.processInfo.systemUptime, bypassThrottle: true) {
                    self.flashDividerSeamHint(for: pair)
                }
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
        swallowNextRightMouseUp = false
        doubleClickReassertWork?.cancel()
        doubleClickReassertWork = nil
        pendingDoubleClickFill = nil
        dividerLeftAXWindow = nil
        dividerRightAXWindow = nil
        resetDragPreviewVisuals()
        hideSnapAssist()
        clearActiveSplitPair()
    }

    public func refreshEventTapIfTrusted() {
        guard coordinator.isAccessibilityTrusted, cgEventTap == nil, localMonitor == nil else { return }
        let eventTypes: [CGEventType] = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .mouseMoved, .scrollWheel, .keyDown
        ]
        let mask: CGEventMask = eventTypes.reduce(0) { $0 | (1 << $1.rawValue) }
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<WindowDragSnapController>.fromOpaque(refcon).takeUnretainedValue()

                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        controller.eventTap.disabled(
                            type, coordinator: controller.coordinator,
                            setActive: controller.coordinator.setSnapEventTapActive
                        )
                        controller.resetInputSession()
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard MainActor.assumeIsolated({ controller.coordinator.isAccessibilityTrusted }) else {
                    return Unmanaged.passUnretained(event)
                }

                switch type {
                case .leftMouseDown:
                    let quartz = event.location
                    let clicks = Int(event.getIntegerValueField(.mouseEventClickState))
                    let shouldSwallow = MainActor.assumeIsolated {
                        controller.handleLeftMouseDown(quartzPoint: quartz, clickCount: clicks)
                    }
                    if shouldSwallow {
                        return nil
                    }
                case .leftMouseDragged:
                    let quartz = event.location
                    MainActor.assumeIsolated {
                        controller.handleLeftMouseDragged(quartzPoint: quartz)
                    }
                case .leftMouseUp:
                    let quartz = event.location
                    let clicks = Int(event.getIntegerValueField(.mouseEventClickState))
                    let shouldSwallow = MainActor.assumeIsolated {
                        controller.consumeSwallowNextLeftMouseUp()
                    }
                    if shouldSwallow {
                        return nil
                    }
                    MainActor.assumeIsolated {
                        controller.handleLeftMouseUp(quartzPoint: quartz, clickCount: clicks)
                    }
                case .rightMouseDown:
                    let quartz = event.location
                    let shouldSwallow = MainActor.assumeIsolated {
                        controller.handleRightMouseDown(quartzPoint: quartz)
                    }
                    if shouldSwallow {
                        return nil
                    }
                case .rightMouseUp:
                    let shouldSwallow = MainActor.assumeIsolated {
                        controller.consumeSwallowNextRightMouseUp()
                    }
                    if shouldSwallow {
                        return nil
                    }
                case .mouseMoved:
                    let quartz = event.location
                    MainActor.assumeIsolated {
                        controller.scheduleDividerProbe(at: quartz)
                    }
                case .scrollWheel:
                    let delta = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
                    let ptDelta = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                    let effective = (abs(ptDelta) > abs(delta)) ? ptDelta : delta
                    if abs(effective) > 0.05 {
                        MainActor.assumeIsolated {
                            controller.handleScrollWhileDragging(delta: effective)
                        }
                    }
                case .keyDown:
                    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
                    if code == 53 {
                        let shouldSwallow = MainActor.assumeIsolated {
                            controller.handleEscapeKey()
                        }
                        if shouldSwallow {
                            return nil
                        }
                    }
                default:
                    break
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            coordinator.setSnapEventTapActive(false)
            coordinator.recordDiagnosticEvent(category: "snap_tap", detail: "CGEventTap unavailable")
            installFallbackMonitors()
            return
        }

        eventTap.install(tap)
        coordinator.setSnapEventTapActive(true)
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

    private func consumeSwallowNextRightMouseUp() -> Bool {
        let value = swallowNextRightMouseUp
        swallowNextRightMouseUp = false
        return value
    }

    @discardableResult
    private func handleRightMouseDown(quartzPoint: CGPoint) -> Bool {
        if isDraggingWindow {
            suppressSnapForCurrentDrag()
            swallowNextRightMouseUp = true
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
    private func handleLeftMouseDown(quartzPoint: CGPoint, clickCount: Int = 1) -> Bool {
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
        swallowNextRightMouseUp = false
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

        if clickCount == 2,
           UserDefaults(suiteName: UserDefaults.globalDomain)?.string(forKey: "AppleActionOnDoubleClick") != "Minimize" {
            let screens = DisplayGeometry.allScreens()
            if let screen = DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: screens) {
                if quartzPoint.y <= screen.frameQuartz.minY + 84,
                   let fsTarget = AXWindowController.detectDoubleClickFullScreenRestoreAtPoint(
                       clickQuartz: quartzPoint,
                       on: screen
                   ) {
                    if cgEventTap != nil {
                        swallowNextLeftMouseUp = true
                        DispatchQueue.main.async { [weak self] in
                            self?.executeDoubleClickFullScreenRestore(fsTarget)
                        }
                        return true
                    } else {
                        DispatchQueue.main.async { [weak self] in
                            self?.executeDoubleClickFullScreenRestore(fsTarget)
                        }
                        return false
                    }
                }

                if coordinator.settings.splitAutoFillEnabled,
                   let res = AXWindowController.detectDoubleClickComplementaryFillAtPoint(
                       clickQuartz: quartzPoint,
                       on: screen,
                       screens: screens
                   ) {
                    let dcFill = PendingDoubleClickFill(
                        windowNumber: res.windowNumber,
                        pid: res.pid,
                        preSnapFrame: res.preSnapFrame,
                        target: res.target,
                        screen: screen
                    )
                    if cgEventTap != nil {
                        // Swallow Click 2 before WindowServer/CSD titlebar sees it and execute complementary fill asynchronously right away.
                        swallowNextLeftMouseUp = true
                        DispatchQueue.main.async { [weak self] in
                            self?.executeDoubleClickComplementaryFill(dcFill)
                        }
                        return true
                    } else {
                        candidateWindowNumber = res.windowNumber
                        candidatePID = res.pid
                        candidateInitialFrame = res.preSnapFrame
                        cachedScreens = screens
                        pendingDoubleClickFill = dcFill
                        return false
                    }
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
                if let pair = activeSplitPair,
                   (pair.leftWindowNumber == candidateWindowNumber || pair.rightWindowNumber == candidateWindowNumber) {
                    clearActiveSplitPair()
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
                        barZone = DisplayGeometry.topSnapBarHitTest(quartzPoint: quartzPoint, barFrameQuartz: barFrameQuartz)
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

        if state.hoveredBarZone != barZone {
            state.hoveredBarZone = barZone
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
        let vis = dcFill.screen.visibleFrameQuartz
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

        setActiveSplitPair(SplitWindowPair(
            leftWindowNumber: leftSnap,
            leftPID: leftPID,
            rightWindowNumber: rightSnap,
            rightPID: rightPID,
            screen: dcFill.screen,
            splitRatio: dcFill.target.splitRatio,
            leftFrameQuartz: leftRect,
            rightFrameQuartz: rightRect,
            dividerXQuartz: dcFill.target.dividerXQuartz,
            stageMinYQuartz: vis.minY,
            stageMaxYQuartz: vis.maxY
        ))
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
            if let updated = AXWindowController.windowFrameQuartz(forWindowNumber: dcFill.windowNumber),
               abs(updated.width - fillFrame.width) <= 24 {
                if dcFill.target.anchorIsLeft {
                    self.activeSplitPair?.rightFrameQuartz = updated
                } else {
                    self.activeSplitPair?.leftFrameQuartz = updated
                }
            }
        }
        doubleClickReassertWork?.cancel()
        doubleClickReassertWork = reassert
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: reassert)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let pair = self.activeSplitPair else { return }
            self.flashDividerSeamHint(for: pair)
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
                if let pair = activeSplitPair,
                   pair.leftWindowNumber == windowNum || pair.rightWindowNumber == windowNum {
                    clearActiveSplitPair()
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
                    let stage = DisplayGeometry.fullStageFrameQuartz(on: targetScreen, margin: outerMargin)
                    let leftFrame = targetZone.isLeftSide ? targetFrame : partnerFrame
                    let rightFrame = targetZone.isLeftSide ? partnerFrame : targetFrame
                    let leftNum = targetZone.isLeftSide ? windowNum : partner.windowNumber
                    let leftPID = targetZone.isLeftSide ? pid : partner.pid
                    let rightNum = targetZone.isLeftSide ? partner.windowNumber : windowNum
                    let rightPID = targetZone.isLeftSide ? partner.pid : pid
                    let ratio = max(0.25, min(0.75, leftFrame.width / max(1, stage.width - splitGap)))
                    let newPair = SplitWindowPair(
                        leftWindowNumber: leftNum,
                        leftPID: leftPID,
                        rightWindowNumber: rightNum,
                        rightPID: rightPID,
                        screen: targetScreen,
                        splitRatio: ratio,
                        leftFrameQuartz: leftFrame,
                        rightFrameQuartz: rightFrame,
                        dividerXQuartz: leftFrame.maxX + max(0, splitGap) * 0.5,
                        stageMinYQuartz: stage.minY,
                        stageMaxYQuartz: stage.maxY
                    )
                    self.setActiveSplitPair(newPair)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                        guard let self, let latest = self.activeSplitPair,
                              latest.leftWindowNumber == newPair.leftWindowNumber,
                              latest.rightWindowNumber == newPair.rightWindowNumber
                        else { return }
                        self.flashDividerSeamHint(for: latest)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak coordinator] in
                        coordinator?.onboardingSlotFillCount &+= 1
                    }

                case .alreadyOccupied:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak coordinator] in
                        coordinator?.onboardingSlotFillCount &+= 1
                    }

                case .empty:
                    if coordinator.settings.splitAutoFillEnabled {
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
            if let pair = activeSplitPair,
               pair.leftWindowNumber == windowNum || pair.rightWindowNumber == windowNum {
                clearActiveSplitPair()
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
            let outerMargin = snapOuterMargin
            let splitGap = snapSplitGap
            let stage = DisplayGeometry.fullStageFrameQuartz(on: ctx.screen, margin: outerMargin)
            let primaryFrame = DisplayGeometry.windowSnapFrameQuartz(
                for: ctx.primaryZone,
                on: ctx.screen,
                outerMargin: outerMargin,
                splitGap: splitGap
            )
            let leftNum = primaryIsLeft ? ctx.primaryWindowNumber : candidate.windowNumber
            let leftPID = primaryIsLeft ? ctx.primaryPID : candidate.pid
            let rightNum = primaryIsLeft ? candidate.windowNumber : ctx.primaryWindowNumber
            let rightPID = primaryIsLeft ? candidate.pid : ctx.primaryPID
            let leftRect = primaryIsLeft ? primaryFrame : ctx.compFrameQuartz
            let rightRect = primaryIsLeft ? ctx.compFrameQuartz : primaryFrame
            let ratio: CGFloat = (ctx.primaryZone == .leftTwoThirds || ctx.compZone == .leftTwoThirds) ? 0.65 : 0.5

            let newPair = SplitWindowPair(
                leftWindowNumber: leftNum,
                leftPID: leftPID,
                rightWindowNumber: rightNum,
                rightPID: rightPID,
                screen: ctx.screen,
                splitRatio: ratio,
                leftFrameQuartz: leftRect,
                rightFrameQuartz: rightRect,
                dividerXQuartz: leftRect.maxX + max(0, splitGap) * 0.5,
                stageMinYQuartz: stage.minY,
                stageMaxYQuartz: stage.maxY
            )
            setActiveSplitPair(newPair)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, let latest = self.activeSplitPair,
                      latest.leftWindowNumber == newPair.leftWindowNumber,
                      latest.rightWindowNumber == newPair.rightWindowNumber
                else { return }
                self.flashDividerSeamHint(for: latest)
            }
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

    // MARK: - Shared Center Divider Dual-Window Resize

    private func setActiveSplitPair(_ pair: SplitWindowPair?) {
        activeSplitPair = pair
        if let pair {
            coordinator.registerPairedSplitGroup(
                leftWindowNumber: pair.leftWindowNumber,
                leftPID: pair.leftPID,
                rightWindowNumber: pair.rightWindowNumber,
                rightPID: pair.rightPID,
                screenID: pair.screen.id
            )
        } else {
            coordinator.clearPairedSplitGroup()
        }
    }

    private func clearActiveSplitPair() {
        dividerPulseHideWork?.cancel()
        dividerPulseHideWork = nil
        state.dividerSeamPulse = false
        state.dividerSeamHovered = false
        state.dividerSeamDragging = false
        if isDraggingDivider {
            isDraggingDivider = false
            coordinator.isExternalWindowDragActive = false
        }
        setActiveSplitPair(nil)
        hideDividerHandle()
        hideDividerGuide()
    }

    private func clippedVerticalOverlapQuartz(for pair: SplitWindowPair) -> (minY: CGFloat, maxY: CGFloat) {
        let minY = max(pair.stageMinYQuartz, max(pair.leftFrameQuartz.minY, pair.rightFrameQuartz.minY))
        let maxY = min(pair.stageMaxYQuartz, min(pair.leftFrameQuartz.maxY, pair.rightFrameQuartz.maxY))
        if maxY - minY >= 40 {
            return (minY, maxY)
        }
        return (pair.stageMinYQuartz, pair.stageMaxYQuartz)
    }

    private func tryAdoptAdjacentSplitPair(
        at quartzPoint: CGPoint,
        now: TimeInterval,
        bypassThrottle: Bool = false
    ) -> SplitWindowPair? {
        if !bypassThrottle && (now - lastAutoPairScanUptime) < 0.16 {
            return nil
        }
        guard let screen = DisplayGeometry.screen(containingQuartzPoint: quartzPoint, screens: DisplayGeometry.allScreens()) else {
            return nil
        }
        let vis = screen.visibleFrameQuartz
        guard quartzPoint.x >= vis.minX + vis.width * 0.18,
              quartzPoint.x <= vis.maxX - vis.width * 0.18,
              quartzPoint.y >= vis.minY + 16,
              quartzPoint.y <= vis.maxY - 16
        else { return nil }

        lastAutoPairScanUptime = now
        guard let detected = AXWindowController.detectOnScreenAdjacentSplitPair(atQuartzPoint: quartzPoint, on: screen) else {
            return nil
        }
        let newPair = SplitWindowPair(
            leftWindowNumber: detected.left.windowNumber,
            leftPID: detected.left.pid,
            rightWindowNumber: detected.right.windowNumber,
            rightPID: detected.right.pid,
            screen: screen,
            splitRatio: detected.splitRatio,
            leftFrameQuartz: detected.left.frameQuartz,
            rightFrameQuartz: detected.right.frameQuartz,
            dividerXQuartz: detected.dividerXQuartz,
            stageMinYQuartz: detected.stageMinYQuartz,
            stageMaxYQuartz: detected.stageMaxYQuartz
        )
        setActiveSplitPair(newPair)
        lastDividerValidationUptime = now
        return newPair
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
        if let pair = activeSplitPair {
            let (ovMinY, ovMaxY) = clippedVerticalOverlapQuartz(for: pair)
            let inX = abs(quartzPoint.x - pair.dividerXQuartz) <= 8.0
            let inY = quartzPoint.y >= ovMinY + 6.0 && quartzPoint.y <= ovMaxY - 6.0
            if inX && inY {
                let needsValidation = !dividerHandlePanel.isVisible || dividerHandlePanel.ignoresMouseEvents || (now - lastDividerValidationUptime >= 0.15)
                if needsValidation {
                    lastDividerValidationUptime = now
                    guard let live = AXWindowController.visibleSplitPairFramesIfUnobstructed(
                        leftWindowNumber: pair.leftWindowNumber,
                        rightWindowNumber: pair.rightWindowNumber,
                        dividerXQuartz: pair.dividerXQuartz,
                        sampleYQuartz: quartzPoint.y
                    ) else {
                        if let replacement = tryAdoptAdjacentSplitPair(at: quartzPoint, now: now, bypassThrottle: true) {
                            showDividerHandle(for: replacement, interactive: true)
                            return
                        }
                        if !state.dividerSeamPulse {
                            hideDividerHandle()
                        }
                        if let lFrame = AXWindowController.windowFrameQuartz(forWindowNumber: pair.leftWindowNumber),
                           let rFrame = AXWindowController.windowFrameQuartz(forWindowNumber: pair.rightWindowNumber),
                           abs(lFrame.maxX - pair.leftFrameQuartz.maxX) <= 48,
                           abs(rFrame.minX - pair.rightFrameQuartz.minX) <= 48,
                           abs(rFrame.minX - lFrame.maxX) <= 24 {
                            return
                        }
                        clearActiveSplitPair()
                        return
                    }
                    guard abs(live.left.maxX - pair.leftFrameQuartz.maxX) <= 48,
                          abs(live.right.minX - pair.rightFrameQuartz.minX) <= 48
                    else {
                        clearActiveSplitPair()
                        return
                    }
                    activeSplitPair?.leftFrameQuartz = live.left
                    activeSplitPair?.rightFrameQuartz = live.right
                    activeSplitPair?.dividerXQuartz = (live.left.maxX + live.right.minX) * 0.5
                }

                if !dividerHandlePanel.isVisible || dividerHandlePanel.ignoresMouseEvents {
                    showDividerHandle(for: activeSplitPair ?? pair, interactive: true)
                }
                return
            }
        }

        if !state.dividerSeamPulse && dividerHandlePanel.isVisible {
            hideDividerHandle()
        }
        if let detected = tryAdoptAdjacentSplitPair(at: quartzPoint, now: now),
           abs(quartzPoint.x - detected.dividerXQuartz) <= 8.0 {
            showDividerHandle(for: detected, interactive: true)
        }
    }

    private func showDividerHandle(for pair: SplitWindowPair, interactive: Bool = true) {
        dividerHideWork?.cancel()
        dividerHideWork = nil

        let (ovMinY, ovMaxY) = clippedVerticalOverlapQuartz(for: pair)
        let handleW: CGFloat = 12
        let handleH: CGFloat = max(40, ovMaxY - ovMinY)
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let appKitY = primaryH - ovMaxY
        let panelRect = CGRect(
            x: round(pair.dividerXQuartz - handleW * 0.5),
            y: round(appKitY),
            width: handleW,
            height: round(handleH)
        ).integral

        dividerHandlePanel.ignoresMouseEvents = !interactive
        dividerHandlePanel.setFrame(panelRect, display: true)
        dividerHandlePanel.contentView?.frame = NSRect(origin: .zero, size: panelRect.size)
        dividerHandlePanel.alphaValue = 1
        dividerHandlePanel.orderFrontRegardless()
    }

    private func flashDividerSeamHint(for pair: SplitWindowPair) {
        dividerPulseHideWork?.cancel()
        dividerPulseHideWork = nil

        withAnimation(.easeInOut(duration: 0.16)) {
            state.dividerSeamPulse = true
        }
        let keepInteractive = state.dividerSeamHovered || !dividerHandlePanel.ignoresMouseEvents && dividerHandlePanel.isVisible
        showDividerHandle(for: pair, interactive: keepInteractive)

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

    private func handleDividerDragMoved(mouseAppKitX: CGFloat) {
        guard var pair = activeSplitPair else { return }
        if !isDraggingDivider {
            isDraggingDivider = true
            coordinator.isExternalWindowDragActive = true
            dividerPulseHideWork?.cancel()
            dividerPulseHideWork = nil
            state.dividerSeamPulse = false
            state.dividerSeamDragging = true
            dividerDragStartRatio = pair.splitRatio
            lastLiveDividerResizeUptime = 0
            coordinator.cancelActiveWindowAnimations()
            dividerLeftAXWindow = AXWindowController.window(for: pair.leftPID, matchingFrameQuartz: pair.leftFrameQuartz)
            dividerRightAXWindow = AXWindowController.window(for: pair.rightPID, matchingFrameQuartz: pair.rightFrameQuartz)
            performHaptic(.alignment)
        }

        let outerMargin = snapOuterMargin
        let splitGap = snapSplitGap
        let stage = DisplayGeometry.fullStageFrameQuartz(on: pair.screen, margin: outerMargin)
        let rawRatio = (mouseAppKitX - stage.minX) / max(1, stage.width)
        let clampedRatio = min(0.75, max(0.25, rawRatio))
        let paired = DisplayGeometry.pairedSplitFramesQuartz(
            splitRatio: clampedRatio,
            on: pair.screen,
            outerMargin: outerMargin,
            splitGap: splitGap
        )

        let screenAppKit = pair.screen.frameAppKit
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let (ovMinY, ovMaxY) = clippedVerticalOverlapQuartz(for: pair)
        let clippedQ = CGRect(x: stage.minX, y: ovMinY, width: stage.width, height: max(40, ovMaxY - ovMinY))
        let clippedAppKit = DisplayGeometry.quartzToAppKit(clippedQ, primaryHeight: primaryH)
        let localTop = max(0, screenAppKit.maxY - clippedAppKit.maxY)
        let localHeight = min(screenAppKit.height - localTop, max(40, clippedAppKit.height))
        let rawCursorLocalY = screenAppKit.maxY - NSEvent.mouseLocation.y
        let badgeLocalY = min(localTop + localHeight - 34, max(localTop + 34, rawCursorLocalY))

        state.dividerGuideScreenAppKit = screenAppKit
        state.dividerGuideLocalX = paired.dividerX - screenAppKit.minX
        state.dividerGuideLocalTop = localTop
        state.dividerGuideLocalHeight = localHeight
        state.dividerGuideBadgeLocalY = badgeLocalY
        state.dividerGuideRatio = clampedRatio

        if !state.dividerGuideVisible || !dividerGuidePanel.isVisible {
            dividerGuidePanel.setFrame(screenAppKit, display: true)
            dividerGuidePanel.contentView?.frame = NSRect(origin: .zero, size: screenAppKit.size)
            dividerGuidePanel.alphaValue = 1
            dividerGuidePanel.orderFrontRegardless()
            state.dividerGuideVisible = true
        }

        var handleFrame = dividerHandlePanel.frame
        handleFrame.origin.x = round(paired.dividerX - handleFrame.width * 0.5)
        dividerHandlePanel.setFrameOrigin(handleFrame.origin)
        dividerHandlePanel.orderFrontRegardless()

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLiveDividerResizeUptime >= 0.016 {
            lastLiveDividerResizeUptime = now
            if let lWin = dividerLeftAXWindow {
                AXWindowController.setFrame(paired.left, of: lWin, pid: pair.leftPID)
            }
            if let rWin = dividerRightAXWindow {
                AXWindowController.setFrame(paired.right, of: rWin, pid: pair.rightPID)
            }
            pair.splitRatio = clampedRatio
            pair.leftFrameQuartz = paired.left
            pair.rightFrameQuartz = paired.right
            pair.dividerXQuartz = paired.dividerX
            activeSplitPair = pair
        }
    }

    private func handleDividerDragEnded(mouseAppKitX: CGFloat) {
        isDraggingDivider = false
        coordinator.isExternalWindowDragActive = false
        state.dividerSeamDragging = false
        hideDividerGuide()
        hideDividerHandle()

        guard var pair = activeSplitPair else {
            dividerLeftAXWindow = nil
            dividerRightAXWindow = nil
            return
        }
        let outerMargin = snapOuterMargin
        let splitGap = snapSplitGap
        let stage = DisplayGeometry.fullStageFrameQuartz(on: pair.screen, margin: outerMargin)
        let clampedRatio = min(0.75, max(0.25, (mouseAppKitX - stage.minX) / max(1, stage.width)))
        let paired = DisplayGeometry.pairedSplitFramesQuartz(
            splitRatio: clampedRatio,
            on: pair.screen,
            outerMargin: outerMargin,
            splitGap: splitGap
        )

        let leftWin = dividerLeftAXWindow ?? AXWindowController.window(for: pair.leftPID, matchingFrameQuartz: pair.leftFrameQuartz)
        let rightWin = dividerRightAXWindow ?? AXWindowController.window(for: pair.rightPID, matchingFrameQuartz: pair.rightFrameQuartz)
        dividerLeftAXWindow = nil
        dividerRightAXWindow = nil

        if let leftWin {
            AXWindowController.setFrame(paired.left, of: leftWin, pid: pair.leftPID)
        }
        if let rightWin {
            AXWindowController.setFrame(paired.right, of: rightWin, pid: pair.rightPID)
        }

        let actualLeft = AXWindowController.windowFrameQuartz(forWindowNumber: pair.leftWindowNumber) ?? paired.left
        let actualRight = AXWindowController.windowFrameQuartz(forWindowNumber: pair.rightWindowNumber) ?? paired.right
        pair.leftFrameQuartz = actualLeft
        pair.rightFrameQuartz = actualRight
        pair.dividerXQuartz = (actualLeft.maxX + actualRight.minX) * 0.5
        pair.splitRatio = min(0.75, max(0.25, actualLeft.width / max(1, stage.width - splitGap)))
        setActiveSplitPair(pair)
        lastDividerValidationUptime = ProcessInfo.processInfo.systemUptime

        if let existingLeft = snappedWindowRestoreMap[pair.leftWindowNumber] {
            snappedWindowRestoreMap[pair.leftWindowNumber] = SnappedWindowRecord(
                preSnapSize: existingLeft.preSnapSize,
                snappedSize: actualLeft.size,
                zone: existingLeft.zone,
                screenID: existingLeft.screenID
            )
        }
        if let existingRight = snappedWindowRestoreMap[pair.rightWindowNumber] {
            snappedWindowRestoreMap[pair.rightWindowNumber] = SnappedWindowRecord(
                preSnapSize: existingRight.preSnapSize,
                snappedSize: actualRight.size,
                zone: existingRight.zone,
                screenID: existingRight.screenID
            )
        }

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

        let stages: [(delay: TimeInterval, zone: DisplayGeometry.WindowSnapZone)] = [
            (0.55, .leftHalf),
            (1.90, .fullScreen),
            (3.35, .topRightQuarter)
        ]

        for step in stages {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isOnboardingTopBarDemoActive else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.80)) {
                    self.state.hoveredBarZone = step.zone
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.75, execute: finishItem)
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

                    if let zone = state.activeZone {
                        let isFullScreen = (zone == .fullScreen)
                        let badgeText = isFullScreen
                            ? L10n.t("100% 全屏（双击顶栏还原）", "Full Screen (Double-Click Top to Exit)")
                            : zone.label
                        let accent = isFullScreen
                            ? Color(red: 0.17, green: 0.78, blue: 0.28)
                            : palette.primary
                        HStack(spacing: 6) {
                            Image(systemName: isFullScreen ? "arrow.up.left.and.arrow.down.right" : "rectangle.split.2x2")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(accent)
                            Text(badgeText)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(accent.opacity(0.48), lineWidth: 0.9))
                        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    }

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(isDark ? 0.14 : 0.26), lineWidth: 1)

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: settings.radialTheme == .appleGlass
                                    ? [Color.white.opacity(isDark ? 0.58 : 0.90), palette.secondary.opacity(isDark ? 0.65 : 0.80)]
                                    : [palette.primary, palette.secondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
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
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState
    let barSize: CGSize
    let topPadding: CGFloat

    private var appleGreen: Color {
        Color(red: 0.17, green: 0.78, blue: 0.28)
    }

    private func captionText(for zone: DisplayGeometry.WindowSnapZone) -> String {
        if zone == .fullScreen {
            return L10n.t("100% 全屏（双击顶栏还原）", "Full Screen (Double-Click Top to Exit)")
        }
        return zone.label
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        let isObsidian = (coordinator.settings.dynamicIslandTheme == .obsidian)
        let palette = LoopThemeColors.colors(for: coordinator.settings)
        let cards = DisplayGeometry.topSnapBarCardRects(in: barSize)
        let tiles = DisplayGeometry.topSnapBarTileRects(in: barSize)
        let hoveredZone = state.hoveredBarZone
        let hoveredCardIdx = hoveredZone.flatMap { hz in tiles.first(where: { $0.zone == hz })?.cardIndex }

        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                barShell(isDark: isDark, isObsidian: isObsidian)

                ForEach(cards, id: \.cardIndex) { card in
                    let isCardHot = (hoveredCardIdx == card.cardIndex)
                    let isFullCard = (card.id == "full_screen")
                    cardBezel(
                        cardRect: card.rect,
                        isHovered: isCardHot,
                        isFullScreenCard: isFullCard,
                        isDark: isDark,
                        isObsidian: isObsidian,
                        primary: palette.primary
                    )
                }

                ForEach(Array(tiles.enumerated()), id: \.offset) { _, item in
                    tileCell(
                        item: item,
                        isHovered: hoveredZone == item.zone,
                        isDark: isDark,
                        isObsidian: isObsidian,
                        primary: palette.primary,
                        secondary: palette.secondary
                    )
                }
            }
            .frame(width: barSize.width, height: barSize.height)
            .padding(.top, topPadding)

            if let hoveredZone {
                captionPill(text: captionText(for: hoveredZone), isDark: isDark, isObsidian: isObsidian)
            }

            Spacer(minLength: 0)
        }
        .scaleEffect(state.barVisible ? 1.0 : 0.94, anchor: .top)
        .offset(y: state.barVisible ? 0 : -26)
        .opacity(state.barVisible ? 1.0 : 0.0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func barShell(isDark: Bool, isObsidian: Bool) -> some View {
        iRingRoundedGlassSurface(
            cornerRadius: 20,
            theme: isObsidian ? .obsidian : .appleGlass,
            glassOpacity: coordinator.settings.clampedGlassOpacity,
            isCompanion: false
        )
        .shadow(color: .black.opacity(isDark || isObsidian ? 0.44 : 0.18), radius: 18, y: 7)
    }

    @ViewBuilder
    private func cardBezel(
        cardRect: CGRect,
        isHovered: Bool,
        isFullScreenCard: Bool,
        isDark: Bool,
        isObsidian: Bool,
        primary: Color
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let accent = isFullScreenCard ? appleGreen : primary
        let bgFill: Color = isHovered
            ? accent.opacity((isDark || isObsidian) ? 0.16 : 0.12)
            : (isObsidian ? Color.white.opacity(0.06) : Color.primary.opacity(isDark ? 0.09 : 0.055))
        let rimColor: Color = isHovered
            ? accent.opacity(0.62)
            : Color.white.opacity((isDark || isObsidian) ? 0.12 : 0.42)

        shape
            .fill(bgFill)
            .overlay(shape.strokeBorder(rimColor, lineWidth: isHovered ? 1.1 : 0.75))
            .frame(width: cardRect.width, height: cardRect.height)
            .scaleEffect(isHovered ? 1.04 : 1.0)
            .position(x: cardRect.midX, y: cardRect.midY)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: isHovered)
    }

    @ViewBuilder
    private func tileCell(
        item: (cardIndex: Int, tileIndex: Int, zone: DisplayGeometry.WindowSnapZone, rect: CGRect),
        isHovered: Bool,
        isDark: Bool,
        isObsidian: Bool,
        primary: Color,
        secondary: Color
    ) -> some View {
        let isFull = (item.zone == .fullScreen)
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        let darkSurface = isDark || isObsidian

        ZStack {
            if isFull {
                shape.fill(
                    isHovered
                        ? LinearGradient(colors: [appleGreen.opacity(0.92), appleGreen.opacity(0.76)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        : LinearGradient(
                            colors: [
                                (darkSurface ? Color.white.opacity(0.14) : Color.primary.opacity(0.09)),
                                (darkSurface ? Color.white.opacity(0.10) : Color.primary.opacity(0.06))
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                )
                .overlay(
                    shape.strokeBorder(
                        isHovered ? Color.white.opacity(0.90) : (darkSurface ? Color.white.opacity(0.20) : Color.primary.opacity(0.14)),
                        lineWidth: isHovered ? 1.1 : 0.7
                    )
                )

                VStack(spacing: 0) {
                    HStack(spacing: 2.2) {
                        Circle().fill(isHovered ? Color.white.opacity(0.85) : Color(red: 1.0, green: 0.37, blue: 0.34).opacity(0.82)).frame(width: 3.2, height: 3.2)
                        Circle().fill(isHovered ? Color.white.opacity(0.85) : Color(red: 1.0, green: 0.74, blue: 0.18).opacity(0.82)).frame(width: 3.2, height: 3.2)
                        Circle().fill(isHovered ? Color.white.opacity(0.95) : appleGreen.opacity(0.95)).frame(width: 3.2, height: 3.2)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 4.5)
                    .padding(.top, 4)
                    Spacer(minLength: 0)
                }

                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isHovered ? Color.white : appleGreen)
                    .padding(.top, 3)
            } else {
                shape.fill(
                    isHovered
                        ? LinearGradient(colors: [primary.opacity(0.92), secondary.opacity(0.84)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        : LinearGradient(
                            colors: [
                                (darkSurface ? Color.white.opacity(0.16) : Color.primary.opacity(0.10)),
                                (darkSurface ? Color.white.opacity(0.11) : Color.primary.opacity(0.07))
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                )
                .overlay(
                    shape.strokeBorder(
                        isHovered ? Color.white.opacity(0.88) : (darkSurface ? Color.white.opacity(0.18) : Color.primary.opacity(0.14)),
                        lineWidth: isHovered ? 1.1 : 0.7
                    )
                )
            }
        }
        .frame(width: item.rect.width, height: item.rect.height)
        .scaleEffect(isHovered ? 1.05 : 1.0)
        .position(x: item.rect.midX, y: item.rect.midY)
        .animation(.spring(response: 0.16, dampingFraction: 0.78), value: isHovered)
    }

    @ViewBuilder
    private func captionPill(text: String, isDark: Bool, isObsidian: Bool) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(iRingDesignTokens.inkPrimary(dark: isObsidian || isDark))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 3.5)
            .background {
                iRingRoundedGlassSurface(
                    cornerRadius: 999,
                    theme: isObsidian ? .obsidian : .appleGlass,
                    glassOpacity: coordinator.settings.clampedGlassOpacity,
                    isCompanion: true
                )
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
            .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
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
            return L10n.t("快捷圆环", "Loop Ring")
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

private struct SplitDividerHandleView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: (CGFloat) -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var didPushCursor = false

    private func updateResizeCursor() {
        let shouldShow = isHovered || isDragging
        if shouldShow && !didPushCursor {
            NSCursor.resizeLeftRight.push()
            didPushCursor = true
        } else if !shouldShow && didPushCursor {
            NSCursor.pop()
            didPushCursor = false
        }
    }

    var body: some View {
        let palette = LoopThemeColors.colors(for: coordinator.settings)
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
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: isHovered ? 2.5 : 2.0)
                    .frame(maxHeight: .infinity)
                    .shadow(color: palette.primary.opacity(isHovered ? 0.45 : 0.28), radius: 5)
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
                    onDragChanged(NSEvent.mouseLocation.x)
                }
                .onEnded { _ in
                    isDragging = false
                    state.dividerSeamDragging = false
                    updateResizeCursor()
                    onDragEnded(NSEvent.mouseLocation.x)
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
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: WindowDragSnapOverlayState

    var body: some View {
        let isDark = (colorScheme == .dark)
        let palette = LoopThemeColors.colors(for: coordinator.settings)
        let leftPct = Int(round(state.dividerGuideRatio * 100))
        let rightPct = max(0, 100 - leftPct)

        GeometryReader { _ in
            if state.dividerGuideVisible {
                let guideCenterY = state.dividerGuideLocalTop + state.dividerGuideLocalHeight * 0.5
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
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2.0, height: max(40, state.dividerGuideLocalHeight))
                        .position(x: state.dividerGuideLocalX, y: guideCenterY)
                        .shadow(color: palette.primary.opacity(0.42), radius: 6)

                    HStack(spacing: 5) {
                        Text("\(leftPct)%")
                            .foregroundStyle(.primary)
                        Rectangle()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: 1, height: 10)
                        Text("\(rightPct)%")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(isDark ? 0.34 : 0.80),
                                        palette.primary.opacity(0.45)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                    )
                    .shadow(color: .black.opacity(isDark ? 0.38 : 0.16), radius: 10, y: 4)
                    .position(x: state.dividerGuideLocalX, y: state.dividerGuideBadgeLocalY)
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
                Text(L10n.t("顶部分屏栏", "Top Snap Bar"))
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(isDark ? Color.white : Color.primary)
                Text(L10n.t("拖窗至顶边呼出，全屏双击标题栏还原", "Drag to top edge — double-click titlebar to exit"))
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
