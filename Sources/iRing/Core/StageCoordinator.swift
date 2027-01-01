import AppKit
import ApplicationServices
import Carbon
import Combine
import Foundation
import ServiceManagement

@MainActor
public final class StageCoordinator: ObservableObject {

    // MARK: - Published State

    @Published public var apps: [StageAppItem] = []
    @Published public var ringAppOrder: [String] = []
    @Published public var runningRegularApps: [StageAppItem] = []
    @Published public var runtimeInfo: [String: AppRuntimeInfo] = [:]
    @Published public var appUsageCounts: [String: Int] = [:]
    @Published public var activeBundleID: String?
    @Published public var splitSecondaryBundleID: String?
    @Published public var launchingBundleIDs: Set<String> = []
    @Published public var isStageHidden: Bool = false {
        didSet {
            if hasStartedCoordinator && oldValue != isStageHidden {
                updatePollingAndMonitorState()
            }
        }
    }
    @Published public var isAccessibilityTrusted: Bool = false {
        didSet {
            guard oldValue != isAccessibilityTrusted else { return }
            if !isAccessibilityTrusted {
                hotkeyManager.unregisterAll()
                unavailableShortcuts = []
                cachedAXBadgeSnapshot = AXWindowController.DockBadgeSnapshot()
                setLoopEventTapActive(false)
                setSnapEventTapActive(false)
            } else if hasStartedCoordinator {
                applyHotkeys()
            }
            onAccessibilityTrustChanged?(isAccessibilityTrusted)
            if !isAccessibilityTrusted { cancelActiveWindowAnimations() }
            if hasStartedCoordinator { updatePollingAndMonitorState() }
        }
    }
    @Published public private(set) var isSecureEventInputActive: Bool = false
    @Published public private(set) var isDisplayAsleep: Bool = false
    @Published public var layoutMode: StageLayoutMode = .monocleStack
    @Published public var pinnedScreenID: String?
    @Published public private(set) var customDockOriginQuartz: CGPoint?
    @Published public var settings: StageSettings = StageSettings() {
        didSet {
            if hasStartedCoordinator && oldValue.dockShape != settings.dockShape {
                updatePollingAndMonitorState()
            }
        }
    }
    @Published public var isDynamicIslandExpanded: Bool = false
    @Published public var isAutoHideRevealed: Bool = false
    @Published public var activeDockPopDirection: DisplayGeometry.DockPopDirection = .up
    @Published public var isDockPointerHovering: Bool = false
    @Published public var isDraggingDock: Bool = false
    @Published public var dragPreviewEdge: DockEdgePosition? = nil
    @Published public var autoHideEdge: DockEdgePosition = .bottom
    @Published public var dockVisualLength: CGSize = CGSize(width: 64, height: 420)
    @Published public var lastSwitchedBundleID: String?
    @Published public var switchBounceTick: Int = 0
    @Published public var screenHasNotch: Bool = false
    @Published public var screenNotchWidth: CGFloat = 0
    @Published public var screenNotchHeight: CGFloat = 32
    @Published public var onboardingAppRingSummonCount: Int = 0
    @Published public var onboardingSplitRingSummonCount: Int = 0
    @Published public var onboardingCursorIslandSummonCount: Int = 0
    @Published public var onboardingAppRingSwitchCount: Int = 0
    @Published public var onboardingSplitRingCompleteCount: Int = 0
    @Published public var onboardingCursorIslandHoverCount: Int = 0
    @Published public var onboardingEdgeDragSnapCount: Int = 0
    @Published public var onboardingSlotFillCount: Int = 0
    @Published public var onboardingTopBarSeenCount: Int = 0
    @Published public var onboardingEdgeIslandHighlightActive: Bool = false
    @Published public var onboardingCursorIslandShowcaseActive: Bool = false
    @Published public var onboardingTopBarShowcaseActive: Bool = false

    // MARK: - Computed Display Lists (Decoupled Island & Ring Layers)

    public func knownApp(forBundleID bundleID: String) -> StageAppItem? {
        if let pinned = apps.first(where: { $0.bundleIdentifier == bundleID }) {
            return pinned
        }
        if let running = runningRegularApps.first(where: { $0.bundleIdentifier == bundleID }) {
            return running
        }
        if let wsApp = AXWindowController.runningApp(bundleIdentifier: bundleID),
           let url = wsApp.bundleURL {
            return discovery.appItem(from: url)
        }
        return nil
    }

    public func isPinnedInIsland(_ bundleID: String, list: DockAppList = .shared) -> Bool {
        if list == .customEdge { return settings.customEdgeAppIDs?.contains(bundleID) == true }
        return apps.first(where: { $0.bundleIdentifier == bundleID })?.pinInIsland ?? false
    }

    public func setEdgeDockMode(_ mode: EdgeDockMode) {
        isStageHidden = false
        guard mode != .off else {
            setDockShape(.radialOnly)
            return
        }
        setDockShape(.dynamicIsland)
        updateSettings { $0.setEdgeFilter(mode) }
    }

    public func setEdgeAppList(_ list: DockAppList) {
        guard list != settings.edgeAppList else { return }
        let pins = islandPinnedApps
        updateSettings {
            let mode = $0.edgeDockMode
            $0.edgeAppList = list
            if list == .customEdge && $0.customEdgeAppIDs == nil {
                $0.customEdgeAppIDs = pins.map(\.bundleIdentifier)
            }
            $0.setEdgeFilter(mode)
        }
    }

    public var edgePinnedApps: [StageAppItem] {
        guard settings.edgeAppList == .customEdge else { return islandPinnedApps }
        let byID = Dictionary(apps.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        return (settings.customEdgeAppIDs ?? []).compactMap { byID[$0] }
    }

    public func isPinnedInRing(_ bundleID: String) -> Bool {
        apps.first(where: { $0.bundleIdentifier == bundleID })?.pinInRing ?? false
    }

    public func isTransientApp(_ bundleID: String) -> Bool {
        !isPinnedInIsland(bundleID)
    }

    public var islandPinnedApps: [StageAppItem] {
        apps.filter(\.pinInIsland)
    }

    public var ringPinnedApps: [StageAppItem] {
        StageSettings.resolvedRingPinnedApps(pinnedApps: apps, ringAppOrder: ringAppOrder)
    }

    private func syncRingAppOrder() {
        ringAppOrder = StageSettings.resolvedRingPinnedApps(pinnedApps: apps, ringAppOrder: ringAppOrder).map(\.bundleIdentifier)
    }

    private var edgeIslandComposedSnapshot: (
        groups: [IslandZoneGroup],
        all: [StageAppItem]
    ) {
        if settings.edgeAppList == .customEdge {
            // Filtering never reorders the saved list or brings in unrelated running apps.
            let pins = edgePinnedApps
            let visible: [StageAppItem]
            switch settings.edgeDockMode {
            case .running: visible = pins.filter { isAppConsideredRunning($0.bundleIdentifier) }
            case .unlaunched: visible = pins.filter { !isAppConsideredRunning($0.bundleIdentifier) }
            case .all, .off: visible = pins
            }
            return (visible.isEmpty ? [] : [IslandZoneGroup(zone: .customEdge, apps: visible)], visible)
        }
        let runningIDs = Set(
            (apps + runningRegularApps).map(\.bundleIdentifier).filter { isAppConsideredRunning($0) }
        )
        return StageSettings.composeIslandZoneGroups(
            pinnedApps: islandPinnedApps,
            runningRegularApps: runningRegularApps,
            runningBundleIDs: runningIDs,
            ignoredRunningBundleIDs: Set(settings.ignoredRunningBundleIDs),
            zones: settings.edgeIslandZones
        )
    }

    public var edgeIslandZoneGroups: [IslandZoneGroup] {
        edgeIslandComposedSnapshot.groups
    }

    public var islandDisplayedPinnedApps: [StageAppItem] {
        edgeIslandZoneGroups.filter { $0.zone != .transientRunning }.flatMap(\.apps)
    }

    public var islandTransientRunningApps: [StageAppItem] {
        edgeIslandZoneGroups.first(where: { $0.zone == .transientRunning })?.apps ?? []
    }

    public var displayedApps: [StageAppItem] {
        edgeIslandComposedSnapshot.all
    }

    private var cursorIslandComposedSnapshot: (
        groups: [IslandZoneGroup],
        all: [StageAppItem]
    ) {
        let runningIDs = Set(
            (apps + runningRegularApps).map(\.bundleIdentifier).filter { isAppConsideredRunning($0) }
        )
        return StageSettings.composeIslandZoneGroups(
            pinnedApps: islandPinnedApps,
            runningRegularApps: runningRegularApps,
            runningBundleIDs: runningIDs,
            ignoredRunningBundleIDs: Set(settings.ignoredRunningBundleIDs),
            zones: settings.cursorIslandZones
        )
    }

    public var cursorIslandZoneGroups: [IslandZoneGroup] {
        cursorIslandComposedSnapshot.groups
    }

    public var cursorIslandDisplayedPinnedApps: [StageAppItem] {
        cursorIslandZoneGroups.filter { $0.zone != .transientRunning }.flatMap(\.apps)
    }

    public var cursorIslandTransientRunningApps: [StageAppItem] {
        cursorIslandZoneGroups.first(where: { $0.zone == .transientRunning })?.apps ?? []
    }

    public var cursorIslandDisplayedApps: [StageAppItem] {
        cursorIslandComposedSnapshot.all
    }

    public var collapsedDisplayedApps: [StageAppItem] {
        let all = displayedApps
        let runningInEdge = all.filter { isAppConsideredRunning($0.bundleIdentifier) }
        // Never fill a custom Dock with unrelated live apps or the frontmost app.
        if settings.edgeAppList == .customEdge {
            return runningInEdge.isEmpty ? all : runningInEdge
        }
        var base: [StageAppItem]
        if !runningInEdge.isEmpty {
            base = runningInEdge
        } else {
            let runningIDs = Set(
                (apps + runningRegularApps).map(\.bundleIdentifier).filter { isAppConsideredRunning($0) }
            )
            let runningCombined = StageSettings.composeIslandZoneGroups(
                pinnedApps: islandPinnedApps,
                runningRegularApps: runningRegularApps,
                runningBundleIDs: runningIDs,
                ignoredRunningBundleIDs: Set(settings.ignoredRunningBundleIDs),
                zones: [.pinnedRunning, .transientRunning]
            ).all
            base = runningCombined.isEmpty ? all : runningCombined
        }
        if let activeID = activeBundleID,
           !base.contains(where: { $0.bundleIdentifier == activeID }) {
            let fallbackItem = all.first(where: { $0.bundleIdentifier == activeID })
                ?? apps.first(where: { $0.bundleIdentifier == activeID })
                ?? runningRegularApps.first(where: { $0.bundleIdentifier == activeID })
            if let activeItem = fallbackItem {
                base.append(activeItem)
            }
        }
        return base
    }

    public var collapsedIconApps: (active: StageAppItem?, runningOthers: [StageAppItem]) {
        let list = collapsedDisplayedApps
        let active = list.first(where: { $0.bundleIdentifier == activeBundleID }) ?? list.first
        let runningOthers = list.filter { $0.bundleIdentifier != active?.bundleIdentifier }
        return (active, runningOthers)
    }

    public var numberShortcutApps: [StageAppItem] {
        (settings.dockShape == .radialOnly && settings.cursorIslandEnabled)
            ? cursorIslandDisplayedApps
            : displayedApps
    }

    public var radialDisplayedApps: [StageAppItem] {
        let runningIDs = Set(
            (apps + runningRegularApps).map(\.bundleIdentifier).filter { isAppConsideredRunning($0) }
        )
        return StageSettings.composeRadialApps(
            pinnedApps: apps,
            ringAppOrder: ringAppOrder,
            runningRegularApps: runningRegularApps,
            runningBundleIDs: runningIDs,
            ignoredRunningBundleIDs: Set(settings.ignoredRunningBundleIDs),
            contentMode: settings.radialAppContent,
            orderMode: settings.radialAppOrderMode,
            maxAppCount: settings.radialMaxAppCount,
            usageCounts: appUsageCounts,
            lastUsedTimestamps: appLastUsedTimestamps
        )
    }

    public var ringEditorApps: [StageAppItem] {
        let runningIDs = Set(
            (apps + runningRegularApps).map(\.bundleIdentifier).filter { isAppConsideredRunning($0) }
        )
        return StageSettings.composeRingEditorApps(
            pinnedApps: apps,
            ringAppOrder: ringAppOrder,
            runningBundleIDs: runningIDs,
            contentMode: settings.radialAppContent,
            orderMode: settings.radialAppOrderMode,
            usageCounts: appUsageCounts,
            lastUsedTimestamps: appLastUsedTimestamps
        )
    }

    public func isAppRunning(_ bundleID: String) -> Bool {
        isAppConsideredRunning(bundleID)
    }

    private var appLastUsedTimestamps: [String: Double] = [:]
    private var lastUsageRecordedBundleID: String?
    private var lastUsageRecordedUptime: TimeInterval = 0

    private func isAppConsideredRunning(_ bundleID: String) -> Bool {
        runtimeInfo[bundleID]?.isRunning == true || launchingBundleIDs.contains(bundleID)
    }

    private func recordAppUsage(bundleID: String) {
        guard bundleID != Bundle.main.bundleIdentifier,
              bundleID != "com.iring.mac",
              !Self.excludedBundleIDs.contains(bundleID) else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if lastUsageRecordedBundleID == bundleID && nowUptime - lastUsageRecordedUptime < 2.0 {
            return
        }
        lastUsageRecordedBundleID = bundleID
        lastUsageRecordedUptime = nowUptime
        appUsageCounts[bundleID, default: 0] += 1
        appLastUsedTimestamps[bundleID] = Date().timeIntervalSince1970
        scheduleSave()
    }

    // MARK: - Dock Overlay Bridge Callbacks

    public enum DockZOrderMode {
        case floatingFront
        case normalBelow(windowNumber: Int?)
        case hidden
    }

    public struct PairedSplitGroup: Equatable {
        public let leftBundleID: String
        public let leftPID: pid_t
        public let leftWindowNumber: CGWindowID
        public let rightBundleID: String
        public let rightPID: pid_t
        public let rightWindowNumber: CGWindowID
        public let screenID: String

        public func contains(bundleID: String) -> Bool {
            bundleID == leftBundleID || bundleID == rightBundleID
        }

        public func partnerBundleID(for bundleID: String) -> String? {
            if bundleID == leftBundleID { return rightBundleID }
            if bundleID == rightBundleID { return leftBundleID }
            return nil
        }

        public func partnerPID(for bundleID: String) -> pid_t? {
            if bundleID == leftBundleID { return rightPID }
            if bundleID == rightBundleID { return leftPID }
            return nil
        }

        public func partnerWindowNumber(for bundleID: String) -> CGWindowID? {
            if bundleID == leftBundleID { return rightWindowNumber }
            if bundleID == rightBundleID { return leftWindowNumber }
            return nil
        }
    }

    @Published public var isCursorIslandVisible: Bool = false {
        didSet {
            if hasStartedCoordinator && oldValue != isCursorIslandVisible {
                updatePollingAndMonitorState()
            }
        }
    }
    @Published public private(set) var frontmostExternalBundleID: String? = nil
    @Published public private(set) var frontmostExternalAppName: String? = nil
    @Published public private(set) var isLoopEventTapActive: Bool = false
    @Published public private(set) var isSnapEventTapActive: Bool = false
    @Published public private(set) var availableUpdate: AvailableRelease? = nil
    @Published public private(set) var updateCheckStatus: UpdateCheckStatus = .idle
    public private(set) var diagnosticEvents: [DiagnosticEvent] = []
    public var isRuntimeHealthy: Bool { isAccessibilityTrusted && isLoopEventTapActive && isSnapEventTapActive }
    public var currentAppVersionString: String { AppUpdateChecker.currentAppVersion }
    public var isCheckingForUpdates: Bool { updateCheckStatus == .checking }
    public var activePairedSplitGroup: PairedSplitGroup? = nil

    public func registerPairedSplitGroup(
        leftWindowNumber: CGWindowID,
        leftPID: pid_t,
        rightWindowNumber: CGWindowID,
        rightPID: pid_t,
        screenID: String
    ) {
        guard leftWindowNumber != 0,
              rightWindowNumber != 0,
              leftWindowNumber != rightWindowNumber,
              let leftBundle = NSRunningApplication(processIdentifier: leftPID)?.bundleIdentifier,
              let rightBundle = NSRunningApplication(processIdentifier: rightPID)?.bundleIdentifier,
              !leftBundle.isEmpty,
              !rightBundle.isEmpty,
              leftBundle != rightBundle
        else { return }
        activePairedSplitGroup = PairedSplitGroup(
            leftBundleID: leftBundle,
            leftPID: leftPID,
            leftWindowNumber: leftWindowNumber,
            rightBundleID: rightBundle,
            rightPID: rightPID,
            rightWindowNumber: rightWindowNumber,
            screenID: screenID
        )
    }

    public func clearPairedSplitGroup() {
        activePairedSplitGroup = nil
    }

    public var onDockFrameShouldUpdate: ((CGRect, Bool) -> Void)?
    public var onDockVisibilityShouldChange: ((Bool) -> Void)?
    public var onDockZOrderShouldUpdate: ((DockZOrderMode) -> Void)?
    public var onDockCornerRadiusShouldUpdate: ((CGFloat) -> Void)?
    public var onDockWindowLevelShouldUpdate: ((Bool) -> Void)?
    public var onMenuBarVisibilityShouldChange: ((Bool) -> Void)?
    public var onLanguageDidChange: (() -> Void)?
    public var onAppearanceDidChange: ((AppAppearanceMode) -> Void)?
    public var onRadialKeyboardTriggerPressed: (() -> Void)?
    public var onRadialKeyboardTriggerReleased: (() -> Void)?
    public var onRadialCancelPendingSession: (() -> Void)?
    public var onSplitRingHotkeyPressed: (() -> Void)?
    public var onSplitRingHotkeyReleased: (() -> Void)?
    public var onCursorIslandSummonRequested: ((NSEvent.ModifierFlags?) -> Void)?
    public var onCursorIslandDismissRequested: (() -> Void)?
    public var onOpenAppRingForFillFrame: ((CGRect, String, CGPoint, String?) -> Void)?
    public var onSplitLayoutAutoFilled: ((String, CGFloat) -> Void)?
    public var onSnapOverlaysDismissRequested: (() -> Void)?
    /// A split fill could not bring the window here, so nothing was switched. Passes the app's name.
    public var onSplitFillBlocked: ((String) -> Void)?
    /// Opens the Cursor Dock on the empty side of a split: the open frame, its screen, and the app already placed.
    public var onSplitFillPickerRequested: ((CGRect, String, String?) -> Void)?
    /// The key that quits the app under the pointer in the edge Dock, or `nil` while there is none to quit.
    public var onEdgeDockQuitKeyChanged: ((Int?) -> Void)?
    public var onEdgeDockQuitKey: (() -> Bool)?
    /// A click or another key: the pointer is resting on the Dock, not pointing at an app to quit.
    public var onEdgeDockInterrupted: (() -> Void)?
    public var onCursorIslandKeyEvent: ((Int, NSEvent.ModifierFlags) -> Bool)?
    public var onCursorIslandScrollEvent: ((_ rawDeltaX: CGFloat, _ rawDeltaY: CGFloat, _ precise: Bool, _ isDirectionInverted: Bool, _ isMomentum: Bool, _ isBegan: Bool, _ flags: NSEvent.ModifierFlags) -> Bool)?
    public var onOpenSettingsRequested: (() -> Void)?
    public var onOpenAddAppRequested: ((AppManagerTab) -> Void)?
    public var onReplayOnboardingRequested: (() -> Void)?
    public var onOnboardingEdgeIslandShowcaseChanged: ((Bool) -> Void)?
    public var onOnboardingCursorIslandShowcaseChanged: ((Bool) -> Void)?
    public var onOnboardingTopBarShowcaseChanged: ((Bool) -> Void)?
    public var onAccessibilityTrustChanged: ((Bool) -> Void)?
    public var onExcludedAppPauseStateChanged: ((Bool) -> Void)?
    public var onUpdateCheckFeedback: ((String, String) -> Void)?
    public var onEdgeIslandMonitorActiveShouldChange: ((Bool) -> Void)?

    // MARK: - Services

    public let discovery = AppDiscoveryService()
    private let frameAnimator = WindowFrameAnimator()
    private let persistence: PersistenceStore
    @Published public private(set) var unavailableShortcuts: Set<CustomKeyCombo> = []
    private let hotkeyManager = GlobalHotkeyManager()

    private var dragStartDockOriginQuartz: CGPoint = .zero
    private var dragStartDockSize: CGSize = .zero
    private var dragSitsCentered = false
    private var resizeInitialWidth: Double = 66
    private var resizeInitialHeight: Double = 460
    private var resizeInitialOriginQuartz: CGPoint = .zero
    private var saveWorkItem: DispatchWorkItem?
    private var onboardingEdgeShowcaseWorkItem: DispatchWorkItem?
    private var onboardingCursorShowcaseWorkItem: DispatchWorkItem?
    private var onboardingTopBarShowcaseWorkItem: DispatchWorkItem?
    private var onboardingDidTemporarilyUnhideStage: Bool = false
    private var onboardingShouldCloseEdgeIslandOnStop: Bool = false
    private var switchInFlightUntil: TimeInterval = 0
    private var windowAlignGeneration: UInt64 = 0
    private var updateCheckTask: Task<Void, Never>?
    public private(set) var isHotkeysSuspended: Bool = false
    public var isExternalWindowDragActive: Bool = false
    private var statusTimer: Timer?
    private var runningAppsObservation: NSKeyValueObservation?
    private var runtimeRefreshWork: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObserver: NSObjectProtocol?
    private var cachedLSBadgeSnapshot = AXWindowController.DockBadgeSnapshot()
    private var cachedAXBadgeSnapshot = AXWindowController.DockBadgeSnapshot()
    private var isFetchingLSBadges = false
    private var hasStartedCoordinator = false

    private static let excludedBundleIDs: Set<String> = []

    // MARK: - Init

    public init(persistence: PersistenceStore = PersistenceStore()) {
        self.persistence = persistence
        self.isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        loadInitialState()
    }

    deinit {
        statusTimer?.invalidate()
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let dist = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(dist)
        }
    }

    // MARK: - Lifecycle

    public func start() {
        hasStartedCoordinator = true
        isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        refreshSecureEventInputStatus()
        syncAppearanceFromSystemDockIfEnabled()
        refreshRuntimeInfo()
        installWorkspaceObservers()
        installAccessibilityObserver()
        applyHotkeys()
        updatePollingAndMonitorState()

        // Ensure pinnedScreenID points to a valid connected display
        _ = resolvedScreen()

        if activeBundleID == nil || !apps.contains(where: { $0.bundleIdentifier == activeBundleID }) {
            activeBundleID = displayedApps.first(where: { runtimeInfo[$0.bundleIdentifier]?.isRunning == true })?.bundleIdentifier
                ?? displayedApps.first?.bundleIdentifier
        }

        isStageHidden = false
        updateGlassCornerRadius()
        if Bundle.main.bundleURL.pathExtension == "app" {
            let registered = (SMAppService.mainApp.status == .enabled)
            if settings.launchAtLogin != registered {
                settings.launchAtLogin = registered
            }
        }
        onMenuBarVisibilityShouldChange?(!settings.hideMenuBarIcon)
        onDockWindowLevelShouldUpdate?(settings.islandCoversMenuBar)
        syncDockFrame(animated: false)
        onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)

        if let front = NSWorkspace.shared.frontmostApplication {
            if let bid = front.bundleIdentifier,
               bid != Bundle.main.bundleIdentifier,
               bid != "com.iring.mac" {
                frontmostExternalBundleID = bid
                frontmostExternalAppName = AppNames.displayName(of: front) ?? bid
            }
            updateZOrderForFrontmostApp(front)
        } else {
            onDockZOrderShouldUpdate?(.floatingFront)
        }
        onExcludedAppPauseStateChanged?(isAutoPausedForExcludedApp)

        if settings.autoCheckForUpdates && Bundle.main.bundleURL.pathExtension == "app" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                self?.checkForUpdates(manual: false)
            }
        }
    }

    // MARK: - Locked Stage & Dock Geometry (Zero Shake)

    public func resolvedScreen() -> DisplayGeometry.ScreenInfo? {
        let screens = DisplayGeometry.allScreens()
        guard !screens.isEmpty else { return nil }
        if let pid = pinnedScreenID, let match = screens.first(where: { $0.id == pid }) {
            return match
        }
        // Default to the screen under the mouse cursor, or primary
        let mouseAppKit = NSEvent.mouseLocation
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        let picked = screens.first(where: { $0.frameQuartz.contains(mouseQuartz) }) ?? screens.first
        pinnedScreenID = picked?.id
        return picked
    }

    public func currentDockAndStageFramesQuartz() -> (dock: CGRect, stage: CGRect) {
        guard let scr = resolvedScreen() else {
            let dock = CGRect(x: 8, y: 200, width: settings.dockWidth, height: estimatedDockLength())
            let stage = CGRect(x: 8 + settings.dockWidth + settings.dockGap, y: 40, width: 1300, height: 860)
            return (dock, stage)
        }
        if settings.dockShape == .dynamicIsland {
            let res = DisplayGeometry.dynamicIslandFramesQuartz(
                on: scr,
                settings: settings,
                expanded: isDynamicIslandExpanded || settings.dynamicIslandPinned,
                desiredExpandedWidth: estimatedDockLength()
            )
            return (dock: res.island, stage: res.stage)
        }
        return DisplayGeometry.dockAndStageFramesQuartz(
            on: scr,
            customDockOriginQuartz: customDockOriginQuartz,
            settings: settings,
            desiredDockHeight: estimatedDockLength()
        )
    }

    public func currentLockedStageFrameQuartz() -> CGRect {
        currentDockAndStageFramesQuartz().stage
    }

    public var magnificationHeadroomPoints: CGFloat { 0 }

    public func syncDockFrame(animated: Bool) {
        let scr = resolvedScreen()
        if let scr {
            let hasNotch = scr.notchWidth > 0 && !settings.islandFloats
            let notchH: CGFloat = hasNotch ? max(30, scr.safeAreaTop) : 26
            if screenHasNotch != hasNotch {
                screenHasNotch = hasNotch
            }
            if screenNotchWidth != scr.notchWidth {
                screenNotchWidth = scr.notchWidth
            }
            if screenNotchHeight != notchH {
                screenNotchHeight = notchH
            }
        }

        let pair = currentDockAndStageFramesQuartz()
        if let scr {
            let popDir = DisplayGeometry.popDirection(
                for: pair.dock,
                on: scr,
                shape: settings.dockShape,
                islandPosition: settings.islandPosition
            )
            if activeDockPopDirection != popDir {
                activeDockPopDirection = popDir
            }
        }
        if dockVisualLength != pair.dock.size {
            dockVisualLength = pair.dock.size
        }

        let primaryH = DisplayGeometry.primaryScreenHeight()
        let dockAppKit = DisplayGeometry.quartzToAppKit(pair.dock, primaryHeight: primaryH)
        onDockFrameShouldUpdate?(dockAppKit, animated)
    }

    public func estimatedDockLength() -> CGFloat {
        let groups = edgeIslandZoneGroups
        let separatorExtra = CGFloat(max(0, groups.count - 1)) * 7
        let iconSz = CGFloat(settings.iconSize)
        let spacing = max(2, round(iconSz * 0.05))
        let pad = max(4, round(iconSz * 0.13))
        let itemCount = CGFloat(max(1, groups.reduce(0) { $0 + $1.apps.count }))
        let pillSpan = iconSz + 4
        let pitch = pillSpan + spacing
        let flare = min(12, max(9, round(iconSz * 0.25)))
        let flareExtra: CGFloat = flare * 2
        let contentLen = flareExtra + pad * 2 + (itemCount + 1) * pitch - spacing + separatorExtra

        switch settings.dockShape {
        case .dynamicIsland:
            if settings.isExpandedIslandVertical {
                return min(960, max(140, contentLen))
            } else {
                return min(1200, max(140, contentLen))
            }
        case .radialOnly:
            return CGFloat(settings.radialRingDiameter)
        }
    }

    public func cycleDockShape() {
        setDockShape(settings.dockShape.nextShape)
    }

    public func setDockShape(_ mode: DockShapeMode) {
        guard settings.dockShape != mode else { return }
        settings.dockShape = mode
        if mode == .radialOnly {
            if !settings.cursorIslandZones.contains(.pinnedStopped) {
                settings.cursorIslandZones.append(.pinnedStopped)
            }
            settings.syncLegacyIslandSourcesFromZones()
        }
        customDockOriginQuartz = nil
        isDockPointerHovering = false
        if mode != .dynamicIsland {
            isDynamicIslandExpanded = false
        }
        onDockWindowLevelShouldUpdate?(settings.islandCoversMenuBar)
        updateGlassCornerRadius()
        syncDockFrame(animated: true)
        onDockVisibilityShouldChange?(mode != .radialOnly && !isStageHidden)
        if settings.autoFitWindowOnSwitch || layoutMode == .split2 {
            realignCurrentLayout()
        }
        if mode == .dynamicIsland && !isStageHidden {
            onDockZOrderShouldUpdate?(.floatingFront)
        }
        scheduleSave()
    }

    public func setDynamicIslandExpanded(_ expanded: Bool) {
        guard settings.dockShape == .dynamicIsland else { return }
        let target = expanded || settings.dynamicIslandPinned
        guard isDynamicIslandExpanded != target else { return }
        isDynamicIslandExpanded = target
        updateGlassCornerRadius()
        syncDockFrame(animated: true)
        if target && settings.showNotificationBadges {
            // Only request badges here. The normal runtime refresh already tracks apps and windows.
            let runningIDs = runtimeInfo.compactMap { $0.value.isRunning ? $0.key : nil }
            scheduleLaunchServicesBadgeRefresh(forBundleIDs: runningIDs, readAXDock: isAccessibilityTrusted)
        }
    }

    public func playOnboardingGreetingOnIsland() {
        switchBounceTick &+= 1
        guard settings.dockShape == .dynamicIsland else { return }
        setDynamicIslandExpanded(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) { [weak self] in
            self?.setDynamicIslandExpanded(false)
        }
    }

    public func toggleDynamicIslandPinned() {
        settings.dynamicIslandPinned.toggle()
        isDynamicIslandExpanded = settings.dynamicIslandPinned
        updateGlassCornerRadius()
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func setDockPointerHovering(_ hovering: Bool) {
        guard isDockPointerHovering != hovering else { return }
        isDockPointerHovering = hovering
    }

    private func updateGlassCornerRadius() {
        let radius: CGFloat
        switch settings.dockShape {
        case .dynamicIsland:
            radius = (isDynamicIslandExpanded || settings.dynamicIslandPinned) ? 24 : 15
        case .radialOnly:
            radius = CGFloat(settings.radialRingDiameter) / 2.0
        }
        onDockCornerRadiusShouldUpdate?(radius)
    }

    // MARK: - Core Switching: Pre-Align Behind -> Atomic Raise (Zero Shake)

    public func handleIconClick(
        bundleID: String,
        isCommandPressed: Bool,
        isOptionPressed: Bool = false,
        preferredScreenID: String? = nil,
        sourceIconRectAppKit: CGRect? = nil
    ) {
        if isCommandPressed,
           let primary = activeBundleID,
           primary != bundleID {
            enterSplitMode(leftBundleID: primary, rightBundleID: bundleID)
        } else {
            switchToApp(
                bundleID: bundleID,
                preferredScreenID: preferredScreenID ?? pinnedScreenID,
                forceAlignToDockScreen: isOptionPressed,
                sourceIconRectAppKit: sourceIconRectAppKit
            )
        }
    }

    public func switchToSlot(_ index: Int) {
        if settings.followActiveScreen {
            syncPinnedScreenToMouseIfNeeded()
        }
        let ordered = numberShortcutApps
        guard index >= 0, index < ordered.count else { return }
        switchToApp(bundleID: ordered[index].bundleIdentifier)
    }

    public func stepActiveApp(delta: Int) {
        if settings.followActiveScreen {
            syncPinnedScreenToMouseIfNeeded()
        }
        let ordered = displayedApps
        guard !ordered.isEmpty, delta != 0 else { return }
        if let activeBundleID,
           let currentIdx = ordered.firstIndex(where: { $0.bundleIdentifier == activeBundleID }) {
            let nextIdx = ((currentIdx + delta) % ordered.count + ordered.count) % ordered.count
            switchToApp(bundleID: ordered[nextIdx].bundleIdentifier)
        } else {
            let idx = delta > 0 ? 0 : (ordered.count - 1)
            switchToApp(bundleID: ordered[idx].bundleIdentifier)
        }
    }

    public func switchToApp(
        bundleID: String,
        targetScreenID: String? = nil,
        preferredScreenID: String? = nil,
        overrideFrameQuartz: CGRect? = nil,
        forceAlignToDockScreen: Bool = false,
        sourceIconRectAppKit: CGRect? = nil,
        isSplitLayout: Bool = false
    ) {
        if bundleID == Bundle.main.bundleIdentifier || bundleID == "com.iring.mac" {
            onOpenSettingsRequested?()
            return
        }
        guard let item = knownApp(forBundleID: bundleID) else { return }
        recordAppUsage(bundleID: bundleID)

        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }

        cancelActiveWindowAnimations()

        if let targetScreenID, targetScreenID != pinnedScreenID {
            pinnedScreenID = targetScreenID
            customDockOriginQuartz = nil
        }

        let gen = windowAlignGeneration
        switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35

        layoutMode = .monocleStack
        splitSecondaryBundleID = nil
        activeBundleID = bundleID
        lastSwitchedBundleID = bundleID
        switchBounceTick &+= 1
        isStageHidden = false

        syncDockFrame(animated: false)
        onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)
        if settings.dockShape != .radialOnly {
            onDockZOrderShouldUpdate?(.floatingFront)
        }

        let screens = DisplayGeometry.allScreens()
        let dockScreen = resolvedScreen()
        // Use the invocation display without repinning the edge Dock.
        let activeScr: DisplayGeometry.ScreenInfo? = {
            let preferredOrTargetID = preferredScreenID ?? targetScreenID
            if let id = preferredOrTargetID,
               let s = screens.first(where: { $0.id == id }) {
                return s
            }
            let mouseAppKit = NSEvent.mouseLocation
            let mouseQuartz = CGPoint(x: mouseAppKit.x, y: DisplayGeometry.primaryScreenHeight() - mouseAppKit.y)
            return DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens) ?? dockScreen
        }()

        var effectiveOverrideFrame = overrideFrameQuartz
        var effectiveIsSplitLayout = isSplitLayout
        var autoFilledDivider: (screenID: String, dividerXQuartz: CGFloat)? = nil

        // Decide split placement and window identity from the same Space snapshot.
        let visibleWindows = isAccessibilityTrusted && !effectiveIsSplitLayout
            ? AXWindowController.onScreenWindowSnapshots() : []
        let formedSplitSnapshots: [AXWindowController.OnScreenWindowSnapshot] = {
            guard effectiveOverrideFrame == nil,
                  !effectiveIsSplitLayout,
                  !forceAlignToDockScreen,
                  isAccessibilityTrusted,
                  let activeScr else { return [] }
            return AXWindowController.resolveFormedSplitWindowSnapshots(
                in: visibleWindows, visibleFrameQuartz: activeScr.visibleFrameQuartz
            )
        }()

        let targetRunningApp = AXWindowController.runningApp(bundleIdentifier: bundleID)
        let targetIsInFormedSplit: Bool = {
            guard !formedSplitSnapshots.isEmpty, let pid = targetRunningApp?.processIdentifier else { return false }
            return formedSplitSnapshots.contains(where: { $0.pid == pid })
        }()
        let shouldOpenNativelyOverFormedSplit = !formedSplitSnapshots.isEmpty
            && !targetIsInFormedSplit
            && effectiveOverrideFrame == nil
            && !forceAlignToDockScreen
        let effectiveAutoFitOnSwitch = shouldOpenNativelyOverFormedSplit ? false : settings.autoFitWindowOnSwitch

        if effectiveOverrideFrame == nil && !effectiveIsSplitLayout && !forceAlignToDockScreen
            && settings.splitAutoFillEnabled && isAccessibilityTrusted && formedSplitSnapshots.isEmpty {
            let targetPID = targetRunningApp?.processIdentifier
            if let activeScr, let targetRunningApp,
               let slot = AXWindowController.resolveOpenComplementarySlot(
                   in: visibleWindows, visibleFrameQuartz: activeScr.visibleFrameQuartz
               ),
               slot.anchor.pid == targetRunningApp.processIdentifier,
               let anchorWindow = AXWindowController.windowForSwitch(pid: slot.anchor.pid, preferred: slot.anchor) {
                // The chosen app is the split's own window: focus that one, not a window elsewhere.
                AXWindowController.focusSpecificWindow(anchorWindow, app: targetRunningApp)
                warpCursorToCenterIfNeeded(of: slot.anchor.frameQuartz)
                scheduleSave()
                return
            }
            if let activeScr,
               let openSlot = AXWindowController.resolveOpenComplementarySlot(
                   in: visibleWindows, visibleFrameQuartz: activeScr.visibleFrameQuartz, targetAppPID: targetPID
               ) {
                clearPairedSplitGroup()
                effectiveOverrideFrame = openSlot.fillFrameQuartz
                effectiveIsSplitLayout = true
                autoFilledDivider = (activeScr.id, openSlot.dividerXQuartz)
                onboardingSlotFillCount &+= 1
            }
        }

        var matchedGroup = (autoFilledDivider == nil && !effectiveIsSplitLayout && !forceAlignToDockScreen && !shouldOpenNativelyOverFormedSplit)
            ? validatedPairedSplitGroup(for: bundleID)
            : nil

        var selection: (app: NSRunningApplication, window: AXUIElement)?
        var resolvedMoveFrame: CGRect? = nil

        // With an explicit destination, preAlignAndActivate resolves the actual
        // window (including other Spaces). Avoid probing the primary window first.
        if let running = targetRunningApp, !(effectiveIsSplitLayout && effectiveOverrideFrame != nil) {
            if running.isHidden && ((effectiveOverrideFrame == nil && !forceAlignToDockScreen
                && (!effectiveAutoFitOnSwitch || !settings.pullCrossScreenAppsToIsland)) || matchedGroup != nil) {
                running.unhide()
            }
            let pid = running.processIdentifier
            let preferred = AXWindowController.switchWindows(in: visibleWindows, on: activeScr, screens: screens)[pid]
            let win = isAccessibilityTrusted ? AXWindowController.windowForSwitch(pid: pid, preferred: preferred) : nil
            if let win { selection = (running, win) }
            if let group = matchedGroup, let win, let number = AXWindowController.windowNumber(of: win),
               number != group.leftWindowNumber && number != group.rightWindowNumber {
                matchedGroup = nil
            }
            let existingFrame = liveWindowFrameQuartz(for: pid, preferredWindow: win)
            let winScreenID = existingFrame.flatMap { DisplayGeometry.screen(containingQuartzRect: $0, screens: screens)?.id }

            // If a formed split already owns the active desktop, keep any background app's window
            // from rising back into a leftover flush split-half slot and overwriting one side.
            if shouldOpenNativelyOverFormedSplit,
               effectiveOverrideFrame == nil,
               let existingFrame,
               let activeScr,
               winScreenID == activeScr.id,
               let detachedFrame = AXWindowController.detachedFloatingFrameIfStuckInSplit(
                   existingFrame,
                   visibleFrameQuartz: activeScr.visibleFrameQuartz
               ) {
                effectiveOverrideFrame = detachedFrame
            }

            let switchAction = DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: effectiveAutoFitOnSwitch,
                pullCrossScreenAppsToIsland: settings.pullCrossScreenAppsToIsland,
                existingFrameQuartz: existingFrame,
                windowScreenID: winScreenID,
                dockScreen: activeScr,
                hasExplicitOverrideFrame: effectiveOverrideFrame != nil,
                forceAlignToDockScreen: forceAlignToDockScreen
            )

            switch switchAction {
            case .preserveExisting:
                if let matchedGroup {
                    restoreSplitPartnerIfNeeded(for: item.bundleIdentifier, group: matchedGroup)
                }
                if let win {
                    focusWhereItIs(win, app: running)
                } else if shouldOpenNativelyOverFormedSplit && isAccessibilityTrusted {
                    let reopenCfg = NSWorkspace.OpenConfiguration()
                    reopenCfg.activates = true
                    reopenCfg.hidesOthers = false
                    NSWorkspace.shared.openApplication(at: item.appURL, configuration: reopenCfg, completionHandler: nil)
                } else {
                    AXWindowController.activateApplication(running, window: win, appURL: item.appURL)
                }
                if matchedGroup != nil {
                    let targetPID = running.processIdentifier
                    let targetBID = item.bundleIdentifier
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                        guard let self,
                              self.windowAlignGeneration == gen,
                              self.activeBundleID == targetBID
                        else { return }
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier != targetPID {
                            if let win {
                                AXWindowController.raise(win)
                            }
                            running.activate()
                        }
                    }
                }
                if existingFrame == nil {
                    scheduleDeferredFocusFollowUp(
                        bundleID: item.bundleIdentifier,
                        pid: running.processIdentifier,
                        generation: gen
                    )
                }
                if let existingFrame {
                    warpCursorToCenterIfNeeded(of: existingFrame)
                }
                scheduleSave()
                return

            case .moveToScreenPreservingSize(let movedFrame):
                resolvedMoveFrame = movedFrame

            case .fitToStage:
                resolvedMoveFrame = nil
            }
        } else if !effectiveAutoFitOnSwitch && effectiveOverrideFrame == nil && !forceAlignToDockScreen {
            // Launch cleanly without forcing window resize
            launchingBundleIDs.insert(item.bundleIdentifier)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] app, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        NSLog("[iRing] Failed to launch \(item.displayName): \(error.localizedDescription)")
                    }
                    self.launchingBundleIDs.remove(item.bundleIdentifier)
                    self.refreshRuntimeInfo()
                    if let launchedPID = app?.processIdentifier
                        ?? AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier)?.processIdentifier {
                        self.scheduleDeferredFocusFollowUp(
                            bundleID: item.bundleIdentifier,
                            pid: launchedPID,
                            generation: gen
                        )
                    }
                }
            }
            scheduleSave()
            return
        }

        let stage = effectiveOverrideFrame ?? resolvedMoveFrame ?? stageFrame(on: activeScr)
        // Split / fill placements must align silently BEFORE activation in a single shot (no multi-frame AX resize lag or fullscreen flash).
        let shouldSmoothResize = (effectiveOverrideFrame == nil && resolvedMoveFrame != nil)
            && settings.smoothWindowTransitions
            && !settings.ringAnimationSpeed.isInstant
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        var pendingSplitDivider = autoFilledDivider
        if pendingSplitDivider == nil && effectiveIsSplitLayout {
            pendingSplitDivider = splitDivider(for: stage)
        }

        preAlignAndActivate(
            item: item,
            to: stage,
            generation: gen,
            smoothResize: shouldSmoothResize,
            selection: selection,
            pendingSplitDivider: pendingSplitDivider,
            isSplitPlacement: effectiveIsSplitLayout && effectiveOverrideFrame != nil
        )
        if !effectiveIsSplitLayout { warpCursorToCenterIfNeeded(of: stage) }
        scheduleSave()
    }

    /// The vertical seam next to a full-height split frame, if it has one.
    private func splitDivider(for frame: CGRect) -> (screenID: String, dividerXQuartz: CGFloat)? {
        guard let screen = DisplayGeometry.screen(containingQuartzRect: frame, screens: DisplayGeometry.allScreens()) else { return nil }
        let vis = screen.visibleFrameQuartz
        let isFullH = frame.height >= vis.height * 0.75 && abs(frame.minY - vis.minY) <= 28
        let isSplitW = frame.width >= vis.width * 0.22 && frame.width <= vis.width * 0.78
        let onLeft = abs(frame.minX - vis.minX) <= 16
        let onRight = abs(frame.maxX - vis.maxX) <= 16
        guard isFullH, isSplitW, onLeft != onRight else { return nil }
        return (screen.id, onLeft ? frame.maxX : frame.minX)
    }

    // MARK: - Split Placement

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return true
    }

    /// Brings a window into a split slot on the desktop that is showing, wherever it was before, and
    /// focuses it only once it is here: activating it any earlier makes macOS jump to its desktop.
    private func placeWindowInSplit(
        _ win: AXUIElement,
        app running: NSRunningApplication,
        frame: CGRect,
        generation: UInt64,
        divider: (screenID: String, dividerXQuartz: CGFloat)? = nil
    ) {
        let pid = running.processIdentifier
        let screens = DisplayGeometry.allScreens()
        guard let target = DisplayGeometry.screen(containingQuartzRect: frame, screens: screens) else { return }
        let desktop = AXWindowController.SplitDesktop(screenID: target.id)
        let fromCursorDock: Bool
        if #available(macOS 26, *) {
            fromCursorDock = isCursorIslandVisible
        } else {
            fromCursorDock = false
        }
        let place: @MainActor () async -> Void = { [weak self] in
            guard let self else { return }
            let isCurrent = {
                self.windowAlignGeneration == generation && self.isAccessibilityTrusted
                    && desktop.isCurrent
            }
            let isHere = { desktop.contains(win, pid: pid) }
            let blocked: () -> Void = {
                self.onSplitFillBlocked?(AppNames.displayName(of: running) ?? running.bundleIdentifier ?? "")
            }
            guard isCurrent() else { return }

            if AXWindowController.isFullScreen(win) {
                AXWindowController.setFullScreen(false, of: win)
                let exited = await self.waitUntil(2.0) { !AXWindowController.isFullScreen(win) || !isCurrent() }
                guard isCurrent() else { return }
                guard exited else { return blocked() }
            }

            // AX position and size do not change Space membership. Move the window while it
            // is still in the background, before unhiding or restoring it can switch desktops.
            if !isHere() {
                if let id = desktop.id, AXWindowController.requestDesktopMove(win, to: id) {
                    _ = await self.waitUntil(0.8) { isHere() || !isCurrent() }
                } else if let other = screens.first(where: { $0.id != target.id }),
                          let original = AXWindowController.frame(of: win) {
                    // Older systems can transfer by changing displays. Keep the original size.
                    let source = DisplayGeometry.screen(containingQuartzRect: original, screens: screens)
                    if source?.id == target.id {
                        AXWindowController.setPosition(other.visibleFrameQuartz.origin, of: win)
                        _ = await self.waitUntil(0.5) {
                            AXWindowController.isOnVisibleSpace(win, pid: pid) || !isCurrent()
                        }
                        guard isCurrent() else { return }
                    }
                    AXWindowController.setPosition(target.visibleFrameQuartz.origin, of: win)
                    _ = await self.waitUntil(0.7) { isHere() || !isCurrent() }
                    if isCurrent(), !isHere() { AXWindowController.setPosition(original.origin, of: win) }
                }
                guard isCurrent() else { return }
                guard isHere() else { return blocked() }
            }
            if running.isHidden { running.unhide() }
            AXWindowController.unminimizeIfNeeded(win)
            guard isCurrent() else { return }
            guard isHere() else { return blocked() }
            AXWindowController.setFrame(frame, of: win, pid: pid)
            if fromCursorDock { await Task.yield() }
            // A window can impose a minimum size. Verify that it actually occupies the slot.
            let landed = await self.waitUntil(0.35) {
                guard isCurrent() else { return true }
                guard let actual = AXWindowController.frame(of: win),
                      DisplayGeometry.screen(containingQuartzRect: actual, screens: screens)?.id == target.id
                else { return false }
                return AXWindowController.occupiesSplitSlot(actual, slot: frame)
            }
            guard isCurrent() else { return }
            guard landed, isHere() else { return blocked() }

            self.switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35
            AXWindowController.focusSpecificWindow(win, app: running)
            self.warpCursorToCenterIfNeeded(of: frame)
            self.scheduleFrameVerification(
                pid: pid,
                window: win,
                targetFrame: frame,
                generation: generation,
                splitDesktop: desktop,
                delays: [0.08, 0.24, 0.45]
            )
            if let divider {
                self.onSplitLayoutAutoFilled?(divider.screenID, divider.dividerXQuartz)
            }
        }
        // Submit the frame before the Dock dismissal lays out all its cells.
        // Focus and verification can wait until the mouse-up handler returns.
        if #available(macOS 26, *), fromCursorDock {
            Task.immediate { @MainActor in await place() }
        } else {
            Task { @MainActor in await place() }
        }
    }

    /// Call right after placing one window on a side. Once it has landed and the other side is still
    /// empty, opens the chosen picker there.
    public func offerSplitFillPicker(of frame: CGRect, bundleID: String?) {
        guard settings.opensSplitFillPicker, isAccessibilityTrusted,
              let screen = DisplayGeometry.screen(containingQuartzRect: frame, screens: DisplayGeometry.allScreens()),
              let open = AXWindowController.splitComplementFrame(of: frame, visibleFrameQuartz: screen.visibleFrameQuartz)
        else { return }
        let generation = windowAlignGeneration
        let desktop = AXWindowController.SplitDesktop(screenID: screen.id)
        let anchorPID = bundleID.flatMap { AXWindowController.runningApp(bundleIdentifier: $0)?.processIdentifier }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Some apps refuse the exact size, so match on where the window went rather than on its size.
            let landed = await self.waitUntil(3.0) {
                self.windowAlignGeneration != generation || !desktop.isCurrent
                    || AXWindowController.onScreenWindowSnapshots().contains {
                        $0.layer == 0 && (anchorPID == nil || $0.pid == anchorPID)
                            && abs($0.frameQuartz.minX - frame.minX) <= 24
                            && abs($0.frameQuartz.minY - frame.minY) <= 24
                            && $0.frameQuartz.width <= frame.width + 160
                    }
            }
            // Let the window finish coming forward before the picker appears.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard landed, desktop.isCurrent, self.windowAlignGeneration == generation, !self.isAutoPausedForExcludedApp,
                  !AXWindowController.isSplitSlotOccupied(open, in: AXWindowController.onScreenWindowSnapshots())
            else { return }
            self.onSplitFillPickerRequested?(open.integral, screen.id, bundleID)
        }
    }

    /// Puts the app or window picked in the Cursor Dock into the empty side of a split.
    public func fillOpenSide(
        _ frame: CGRect,
        screenID: String,
        besideBundleID: String?,
        bundleID: String,
        pid: pid_t? = nil,
        window: AXUIElement? = nil
    ) {
        onboardingSlotFillCount &+= 1
        var target = window
        let running = AXWindowController.runningApp(bundleIdentifier: bundleID)
        if target == nil, bundleID == besideBundleID, let running {
            // The same app again: use another of its windows and leave the one already placed alone.
            let screens = DisplayGeometry.allScreens()
            let screen = screens.first { $0.id == screenID }
            let placed = AXWindowController.placedSplitWindow(beside: frame, bundleID: besideBundleID)
                ?? AXWindowController.primaryWindow(for: running.processIdentifier).flatMap { AXWindowController.windowNumber(of: $0) }
            target = AXWindowController.windowForSplitFill(pid: running.processIdentifier, on: screen, excluding: placed)
            guard target != nil else {
                onSplitFillBlocked?(AppNames.displayName(of: running) ?? bundleID)
                return
            }
        }
        if let target, let pid = pid ?? running?.processIdentifier {
            clearPairedSplitGroup()
            applyFrameToSpecificWindow(
                bundleID: bundleID,
                pid: pid,
                window: target,
                fallbackFrameQuartz: nil,
                frameQuartz: frame,
                screenID: nil,
                isSplitLayout: true
            )
        } else {
            switchToApp(bundleID: bundleID, preferredScreenID: screenID, overrideFrameQuartz: frame, isSplitLayout: true)
        }
    }

    /// Applies any Loop-style radial layout directly to the currently active foreground window
    /// (works for any macOS app, whether or not it is managed by iRing) without hiding other split apps.
    public func applySplitLayoutToFrontmostWindow(layout: RadialLayoutTarget, screenID: String?, overrideFrameQuartz: CGRect? = nil) {
        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }
        guard isAccessibilityTrusted else {
            NSLog("[iRing] Split skipped: Accessibility permission not trusted")
            return
        }
        guard let targetQuartz = overrideFrameQuartz ?? radialTargetFrameQuartz(screenID: screenID, layout: layout),
              let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }

        if let bid = front.bundleIdentifier, apps.contains(where: { $0.bundleIdentifier == bid }) {
            activeBundleID = bid
            lastSwitchedBundleID = bid
        }

        cancelActiveWindowAnimations()
        let gen = windowAlignGeneration

        let pid = front.processIdentifier
        guard let win = AXWindowController.primaryWindow(for: pid),
              !AXWindowController.isFullScreen(win)
        else { return }

        AXWindowController.unminimizeIfNeeded(win)
        let smooth = settings.smoothWindowTransitions
            && !settings.ringAnimationSpeed.isInstant
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if smooth {
            let duration = max(0.14, settings.ringAnimationSpeed.previewFrameDuration)
            frameAnimator.animate(
                window: win,
                pid: pid,
                runningApp: front,
                to: targetQuartz,
                duration: duration
            ) { [weak self] finished in
                guard finished, let self, self.windowAlignGeneration == gen, self.isAccessibilityTrusted else { return }
                AXWindowController.raise(win)
                self.scheduleFrameVerification(pid: pid, targetFrame: targetQuartz, generation: gen)
            }
        } else {
            AXWindowController.setFrame(targetQuartz, of: win, pid: pid)
            AXWindowController.raise(win)
            scheduleFrameVerification(pid: pid, targetFrame: targetQuartz, generation: gen)
        }
        if layout.isSplitLayout {
            let screens = DisplayGeometry.allScreens()
            if let scr = DisplayGeometry.screen(containingQuartzRect: targetQuartz, screens: screens) {
                let vis = scr.visibleFrameQuartz
                let isFullH = targetQuartz.height >= vis.height * 0.75 && abs(targetQuartz.minY - vis.minY) <= 28
                let isSplitW = targetQuartz.width >= vis.width * 0.22 && targetQuartz.width <= vis.width * 0.78
                let onLeft = abs(targetQuartz.minX - vis.minX) <= 16
                let onRight = abs(targetQuartz.maxX - vis.maxX) <= 16
                if isFullH && isSplitW && (onLeft != onRight) {
                    let seamX = onLeft ? targetQuartz.maxX : targetQuartz.minX
                    onSplitLayoutAutoFilled?(scr.id, seamX)
                }
            }
        } else {
            clearPairedSplitGroup()
            onSnapOverlaysDismissRequested?()
        }
        warpCursorToCenterIfNeeded(of: targetQuartz)
    }

    /// Stops any in-flight animated window resize or post-commit frame verification (e.g. before live divider dragging).
    public func cancelActiveWindowAnimations() {
        // cancelAll invokes completions synchronously. Invalidate their work first.
        windowAlignGeneration &+= 1
        frameAnimator.cancelAll()
    }

    /// Moves and resizes a specific running window (found under cursor) without hiding other windows.
    public func applyFrameToWindow(
        pid: pid_t,
        frameQuartz: CGRect,
        screenID: String?,
        preferredWindowFrameQuartz: CGRect? = nil,
        animateResize: Bool = false,
        skipActivationIfFrontmost: Bool = false
    ) {
        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }
        guard isAccessibilityTrusted else {
            NSLog("[iRing] Split skipped: Accessibility permission not trusted")
            return
        }
        guard let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }

        if let bid = running.bundleIdentifier, knownApp(forBundleID: bid) != nil {
            activeBundleID = bid
            lastSwitchedBundleID = bid
        }

        cancelActiveWindowAnimations()
        let gen = windowAlignGeneration

        let matched = AXWindowController.focusedOrMatchingWindow(for: pid, matchingFrameQuartz: preferredWindowFrameQuartz)
        if matched.map({ !AXWindowController.isOnVisibleSpace($0, pid: pid) }) ?? true {
            let screen = DisplayGeometry.screen(containingQuartzRect: frameQuartz, screens: DisplayGeometry.allScreens())
            if let win = AXWindowController.windowForSplitFill(pid: pid, on: screen) ?? matched {
                placeWindowInSplit(win, app: running, frame: frameQuartz, generation: gen)
            }
            return
        }
        guard let win = matched, !AXWindowController.isFullScreen(win) else { return }

        AXWindowController.unminimizeIfNeeded(win)

        let smooth = animateResize
            && settings.smoothWindowTransitions
            && !settings.ringAnimationSpeed.isInstant
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if smooth {
            AXWindowController.activateApplication(running, window: win, appURL: running.bundleURL)
            let duration = max(0.14, settings.ringAnimationSpeed.previewFrameDuration)
            frameAnimator.animate(
                window: win,
                pid: pid,
                runningApp: running,
                to: frameQuartz,
                duration: duration
            ) { [weak self] finished in
                guard finished, let self, self.windowAlignGeneration == gen, self.isAccessibilityTrusted else { return }
                AXWindowController.raise(win)
                self.scheduleFrameVerification(
                    pid: pid,
                    window: win,
                    targetFrame: frameQuartz,
                    generation: gen,
                    delays: [0.08, 0.24, 0.45]
                )
            }
        } else {
            // Silently resize BEFORE activating so full-screen background windows never flash across the anchor split window.
            AXWindowController.setFrame(frameQuartz, of: win, pid: pid)
            let alreadyFront = skipActivationIfFrontmost
                && (running.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
            if alreadyFront {
                AXWindowController.raise(win)
            } else {
                // Only this window: raising all of them can cover the split or jump to another desktop.
                AXWindowController.focusSpecificWindow(win, app: running)
            }
            scheduleFrameVerification(
                pid: pid,
                window: win,
                targetFrame: frameQuartz,
                generation: gen,
                delays: [0.08, 0.24, 0.45]
            )
        }
        warpCursorToCenterIfNeeded(of: frameQuartz)
    }

    public func updateCachedWindowCount(bundleID: String, count: Int) {
        guard var info = runtimeInfo[bundleID], info.windowCount != count else { return }
        info.windowCount = count
        runtimeInfo[bundleID] = info
    }

    public func focusSpecificWindow(
        bundleID: String,
        pid: pid_t,
        window: AXUIElement?,
        fallbackFrameQuartz: CGRect?,
        preferredScreenID: String? = nil
    ) {
        if bundleID == Bundle.main.bundleIdentifier || bundleID == "com.iring.mac" {
            onOpenSettingsRequested?()
            return
        }
        guard let running = NSRunningApplication(processIdentifier: pid)
            ?? AXWindowController.runningApp(bundleIdentifier: bundleID)
        else { return }

        let targetWindow = window ?? AXWindowController.window(for: pid, matchingFrameQuartz: fallbackFrameQuartz)
        guard let win = targetWindow else {
            switchToApp(bundleID: bundleID, preferredScreenID: preferredScreenID)
            return
        }

        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }
        // Filling an open split slot comes first, for a chosen window as well as for a chosen app.
        if settings.splitAutoFillEnabled, isAccessibilityTrusted,
           let number = AXWindowController.windowNumber(of: win) {
            let screens = DisplayGeometry.allScreens()
            let mouse = NSEvent.mouseLocation
            let mouseQuartz = CGPoint(x: mouse.x, y: DisplayGeometry.primaryScreenHeight() - mouse.y)
            let screen = screens.first(where: { $0.id == preferredScreenID })
                ?? DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens)
                ?? resolvedScreen()
            if let screen, let slot = AXWindowController.detectOpenSlot(forWindow: number, on: screen) {
                onboardingSlotFillCount &+= 1
                clearPairedSplitGroup()
                applyFrameToSpecificWindow(
                    bundleID: bundleID,
                    pid: running.processIdentifier,
                    window: win,
                    fallbackFrameQuartz: fallbackFrameQuartz,
                    frameQuartz: slot.fillFrameQuartz,
                    screenID: nil,
                    isSplitLayout: true
                )
                return
            }
        }
        recordAppUsage(bundleID: bundleID)

        cancelActiveWindowAnimations()
        switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35

        layoutMode = .monocleStack
        splitSecondaryBundleID = nil
        activeBundleID = bundleID
        lastSwitchedBundleID = bundleID
        switchBounceTick &+= 1

        focusWhereItIs(win, app: running)
        if let frame = AXWindowController.frame(of: win), frame.width > 1, frame.height > 1 {
            warpCursorToCenterIfNeeded(of: frame)
        }
        scheduleSave()
    }

    /// Focuses this very window, going to its desktop first when it is on another one.
    private func focusWhereItIs(_ win: AXUIElement, app running: NSRunningApplication) {
        let pid = running.processIdentifier
        guard isAccessibilityTrusted, !AXWindowController.isMinimized(win), !AXWindowController.isOnVisibleSpace(win, pid: pid),
              AXWindowController.goToDesktop(of: win, app: running)
        else {
            AXWindowController.focusSpecificWindow(win, app: running)
            return
        }
        let generation = windowAlignGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Activating the app any earlier would hold macOS on this desktop. Once there it is safe, and
            // makes sure this window is in front rather than another one the app has on that desktop.
            let arrived = await self.waitUntil(1.2) {
                self.windowAlignGeneration != generation || AXWindowController.isOnVisibleSpace(win, pid: pid)
            }
            guard self.windowAlignGeneration == generation else { return }
            if !arrived { NSLog("[iRing] The desktop of pid \(pid)'s window did not come up, activating the app instead") }
            self.switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35
            AXWindowController.focusSpecificWindow(win, app: running)
        }
    }

    @discardableResult
    public func closeSpecificWindow(
        bundleID: String,
        pid: pid_t,
        window: AXUIElement?,
        fallbackFrameQuartz: CGRect?
    ) -> Bool {
        guard let win = window ?? AXWindowController.window(for: pid, matchingFrameQuartz: fallbackFrameQuartz) else {
            return false
        }
        let closed = AXWindowController.closeSpecificWindow(win)
        if closed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.refreshRuntimeInfo()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                self?.refreshRuntimeInfo()
            }
        }
        return closed
    }

    public func applyFrameToSpecificWindow(
        bundleID: String,
        pid: pid_t,
        window: AXUIElement?,
        fallbackFrameQuartz: CGRect?,
        frameQuartz: CGRect,
        screenID: String?,
        isSplitLayout: Bool
    ) {
        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }
        guard isAccessibilityTrusted else {
            NSLog("[iRing] Specific-window split skipped: Accessibility permission not trusted")
            return
        }
        guard let running = NSRunningApplication(processIdentifier: pid)
            ?? AXWindowController.runningApp(bundleIdentifier: bundleID),
              running.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }

        let targetWin = window
            ?? AXWindowController.focusedOrMatchingWindow(for: pid, matchingFrameQuartz: fallbackFrameQuartz)
        guard let win = targetWin, isSplitLayout || !AXWindowController.isFullScreen(win) else { return }

        recordAppUsage(bundleID: bundleID)

        if let screenID, screenID != pinnedScreenID {
            pinnedScreenID = screenID
            customDockOriginQuartz = nil
        }

        cancelActiveWindowAnimations()
        let gen = windowAlignGeneration
        switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35

        layoutMode = .monocleStack
        splitSecondaryBundleID = nil
        activeBundleID = bundleID
        lastSwitchedBundleID = bundleID
        switchBounceTick &+= 1

        if isSplitLayout {
            placeWindowInSplit(
                win,
                app: running,
                frame: frameQuartz,
                generation: gen,
                divider: splitDivider(for: frameQuartz)
            )
        } else {
            AXWindowController.unminimizeIfNeeded(win)
            AXWindowController.setFrame(frameQuartz, of: win, pid: pid)
            focusWhereItIs(win, app: running)
            scheduleFrameVerification(
                pid: pid,
                window: win,
                targetFrame: frameQuartz,
                generation: gen,
                delays: [0.08, 0.24, 0.45]
            )
            clearPairedSplitGroup()
            onSnapOverlaysDismissRequested?()
        }
        if !isSplitLayout { warpCursorToCenterIfNeeded(of: frameQuartz) }
        scheduleSave()
    }

    /// Square all running staged apps to the exact same locked stage rectangle in one click.
    public func alignAllRunningAppsToLockedStage() {
        guard isAccessibilityTrusted else {
            requestAccessibilityPermission()
            return
        }

        cancelActiveWindowAnimations()
        switchInFlightUntil = ProcessInfo.processInfo.systemUptime + 0.35

        layoutMode = .monocleStack
        splitSecondaryBundleID = nil

        let stage = currentLockedStageFrameQuartz()
        let managed = displayedApps
        for item in managed where item.bundleIdentifier != activeBundleID {
            if let running = AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier),
               !running.isHidden,
               let win = AXWindowController.primaryWindow(for: running.processIdentifier),
               !AXWindowController.isFullScreen(win) {
                AXWindowController.unminimizeIfNeeded(win)
                AXWindowController.setFrame(stage, of: win, pid: running.processIdentifier)
            }
        }

        if let activeID = activeBundleID,
           let activeItem = knownApp(forBundleID: activeID) {
            preAlignAndActivate(
                item: activeItem,
                to: stage
            )
        }
    }

    // MARK: - 50/50 Split Comparison Mode

    public func enterSplitMode(leftBundleID: String, rightBundleID: String) {
        guard let leftItem = knownApp(forBundleID: leftBundleID),
              let rightItem = knownApp(forBundleID: rightBundleID),
              leftBundleID != rightBundleID
        else { return }

        cancelActiveWindowAnimations()
        let gen = windowAlignGeneration

        layoutMode = .split2
        activeBundleID = leftBundleID
        splitSecondaryBundleID = rightBundleID
        isStageHidden = false

        syncDockFrame(animated: false)
        onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)
        if settings.dockShape != .radialOnly {
            onDockZOrderShouldUpdate?(.floatingFront)
        }

        let scr = resolvedScreen()
        let stage = scr.map { DisplayGeometry.fullStageFrameQuartz(on: $0, margin: 0) } ?? currentLockedStageFrameQuartz()
        let (leftFrame, rightFrame) = DisplayGeometry.splitFrames(forStage: stage, splitGap: 0)

        preAlignAndActivate(item: rightItem, to: rightFrame, generation: gen, isSplitPlacement: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, self.windowAlignGeneration == gen, self.layoutMode == .split2 else { return }
            self.preAlignAndActivate(
                item: leftItem,
                to: leftFrame,
                generation: gen,
                pendingSplitDivider: scr.map { ($0.id, leftFrame.maxX) },
                isSplitPlacement: true
            )
        }
        scheduleSave()
    }

    public func exitSplitMode() {
        guard let primary = activeBundleID else { return }
        switchToApp(bundleID: primary)
    }

    // MARK: - Global Show / Hide Stage

    public func toggleStageVisibility() {
        guard settings.dockShape != .radialOnly else { return }
        if isStageHidden {
            summonStageGroup()
        } else {
            hideStageGroup()
        }
    }

    public func hideStageGroup() {
        isStageHidden = true
        onDockVisibilityShouldChange?(false)
    }

    public func summonStageGroup() {
        if settings.followActiveScreen {
            syncPinnedScreenToMouseIfNeeded()
        }
        isStageHidden = false
        syncDockFrame(animated: false)
        onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)
        if settings.dockShape != .radialOnly {
            onDockZOrderShouldUpdate?(.floatingFront)
        }

        if layoutMode == .split2, let left = activeBundleID, let right = splitSecondaryBundleID {
            enterSplitMode(leftBundleID: left, rightBundleID: right)
            return
        }

        let targetID = activeBundleID
            ?? displayedApps.first(where: { runtimeInfo[$0.bundleIdentifier]?.isRunning == true })?.bundleIdentifier
            ?? displayedApps.first?.bundleIdentifier

        if let id = targetID, runtimeInfo[id]?.isRunning == true {
            switchToApp(bundleID: id)
        }
    }

    // MARK: - Multi-Monitor Transfer & Auto-Follow

    public func syncPinnedScreenToMouseIfNeeded(force: Bool = false) {
        guard force || settings.followActiveScreen else { return }
        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseAppKit = NSEvent.mouseLocation
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        guard let mouseScreen = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens),
              mouseScreen.id != pinnedScreenID
        else { return }
        followToScreen(mouseScreen, animated: true)
    }

    public func followToScreen(_ screen: DisplayGeometry.ScreenInfo, animated: Bool = true) {
        guard pinnedScreenID != screen.id else { return }
        pinnedScreenID = screen.id
        customDockOriginQuartz = nil
        if settings.dockShape == .dynamicIsland {
            isDynamicIslandExpanded = settings.dynamicIslandPinned
        }
        updateGlassCornerRadius()
        syncDockFrame(animated: animated)
        scheduleSave()
    }

    private func stageFrame(on screen: DisplayGeometry.ScreenInfo?) -> CGRect {
        guard let screen, screen.id != pinnedScreenID else { return currentLockedStageFrameQuartz() }
        return DisplayGeometry.fullStageFrameQuartz(on: screen, margin: CGFloat(settings.effectiveOuterMargin))
    }

    /// Frame (Quartz) where the radial switcher would place an app on the given screen, without moving the Dock.
    public func radialTargetFrameQuartz(screenID: String?, layout: RadialLayoutTarget) -> CGRect? {
        let screens = DisplayGeometry.allScreens()
        let scr: DisplayGeometry.ScreenInfo? = settings.useScreenWithCursor
            ? (screens.first(where: { $0.id == screenID }) ?? resolvedScreen())
            : resolvedScreen()
        guard let scr else { return nil }
        let base: CGRect
        if layout.isSplitLayout {
            base = DisplayGeometry.fullStageFrameQuartz(on: scr, margin: 0)
        } else {
            base = stageFrame(on: scr)
        }
        return DisplayGeometry.radialLayoutFrameQuartz(
            layout,
            base: base,
            screen: scr,
            splitGap: 0
        )
    }

    public func moveStageToNextScreen() {
        let screens = DisplayGeometry.allScreens()
        guard let next = DisplayGeometry.nextScreen(after: pinnedScreenID, screens: screens) else { return }
        pinnedScreenID = next.id
        customDockOriginQuartz = nil
        isStageHidden = false

        syncDockFrame(animated: true)
        onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)
        if settings.dockShape != .radialOnly {
            onDockZOrderShouldUpdate?(.floatingFront)
        }

        realignCurrentLayout()
        warpCursorToCenterIfNeeded(of: currentLockedStageFrameQuartz())
        scheduleSave()
    }

    private func liveWindowFrameQuartz(for pid: pid_t, preferredWindow: AXUIElement? = nil) -> CGRect? {
        if let preferredWindow, let frame = AXWindowController.frame(of: preferredWindow), !frame.isEmpty {
            return frame
        }
        if isAccessibilityTrusted,
           let win = AXWindowController.primaryWindow(for: pid),
           let frame = AXWindowController.frame(of: win),
           !frame.isEmpty {
            return frame
        }
        return AXWindowController.onScreenWindowFramesQuartz(for: pid).first(where: { !$0.isEmpty })
    }

    private func scheduleDeferredFocusFollowUp(
        bundleID: String,
        pid: pid_t,
        generation: UInt64
    ) {
        var didFollowUp = false
        for delay in [0.08, 0.22] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      !didFollowUp,
                      self.windowAlignGeneration == generation,
                      self.activeBundleID == bundleID,
                      let frame = self.liveWindowFrameQuartz(for: pid)
                else { return }
                didFollowUp = true
                self.warpCursorToCenterIfNeeded(of: frame)
            }
        }
    }

    private func warpCursorToCenterIfNeeded(of frameQuartz: CGRect) {
        guard settings.moveCursorWithWindow, !frameQuartz.isEmpty else { return }
        CGWarpMouseCursorPosition(CGPoint(x: frameQuartz.midX, y: frameQuartz.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Freely Draggable Dock & Auto-Follow Stage

    public func beginDockDrag() {
        let dock = currentDockAndStageFramesQuartz().dock
        dragStartDockOriginQuartz = dock.origin
        dragStartDockSize = dock.size
        isDraggingDock = true
        dragPreviewEdge = settings.dockShape == .dynamicIsland && !settings.islandFloats ? settings.islandPosition : nil
        dragSitsCentered = settings.islandPlacement == nil
    }

    /// Whether the Dock is drawn as a free capsule rather than growing out of an edge.
    public var isIslandAfloat: Bool {
        isDraggingDock ? dragPreviewEdge == nil : settings.islandFloats
    }

    /// The part of the dragged Dock that shows. The room kept for magnified icons does not count.
    private func visibleDock(_ frame: CGRect) -> CGRect {
        guard settings.islandExpandAxis == .alongEdge, isDynamicIslandExpanded || settings.dynamicIslandPinned else { return frame }
        let spare = DisplayGeometry.magnificationOverflow(settings: settings)
        return switch settings.islandPosition {
        case .top: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(24, frame.height - spare))
        case .bottom: CGRect(x: frame.minX, y: frame.minY + spare, width: frame.width, height: max(24, frame.height - spare))
        case .left: CGRect(x: frame.minX, y: frame.minY, width: max(24, frame.width - spare), height: frame.height)
        case .right: CGRect(x: frame.minX + spare, y: frame.minY, width: max(24, frame.width - spare), height: frame.height)
        }
    }

    public func updateDockDrag(deltaQuartz: CGPoint) {
        let proposedOrigin = CGPoint(
            x: round(dragStartDockOriginQuartz.x + deltaQuartz.x),
            y: round(dragStartDockOriginQuartz.y + deltaQuartz.y)
        )
        let proposedRect = CGRect(origin: proposedOrigin, size: dragStartDockSize)

        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseAppKit = NSEvent.mouseLocation
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)

        // Prefer the screen under the user's cursor during cross-monitor drag, then fallback to rect intersection
        let targetScreen = screens.first(where: { $0.frameQuartz.contains(mouseQuartz) })
            ?? DisplayGeometry.screen(containingQuartzRect: proposedRect, screens: screens)

        if let targetScreen = targetScreen {
            pinnedScreenID = targetScreen.id
            let bounds = targetScreen.frameQuartz
            let clampedX = min(max(proposedOrigin.x, bounds.minX), max(bounds.minX, bounds.maxX - dragStartDockSize.width))
            let clampedY = min(max(proposedOrigin.y, bounds.minY), max(bounds.minY, bounds.maxY - dragStartDockSize.height))
            let liveRect = CGRect(x: clampedX, y: clampedY, width: dragStartDockSize.width, height: dragStartDockSize.height).integral
            customDockOriginQuartz = liveRect.origin
            onDockFrameShouldUpdate?(DisplayGeometry.quartzToAppKit(liveRect, primaryHeight: primaryH), false)

            if settings.dockShape == .dynamicIsland {
                let drop = DisplayGeometry.islandDrop(
                    of: visibleDock(liveRect), pointer: mouseQuartz, on: targetScreen, from: settings.islandPosition
                )
                let edge = drop.placement?.floats == true ? nil : drop.edge
                let sitsCentered = drop.placement == nil
                if dragPreviewEdge != edge || dragSitsCentered != sitsCentered {
                    if dragPreviewEdge != edge { dragPreviewEdge = edge }
                    dragSitsCentered = sitsCentered
                    if settings.radialHapticsEnabled {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                }
            }
        } else {
            customDockOriginQuartz = proposedOrigin
            onDockFrameShouldUpdate?(DisplayGeometry.quartzToAppKit(proposedRect, primaryHeight: primaryH), false)
        }
    }

    public func endDockDrag() {
        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseAppKit = NSEvent.mouseLocation
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        if let targetScreen = screens.first(where: { $0.frameQuartz.contains(mouseQuartz) }) ?? resolvedScreen() {
            pinnedScreenID = targetScreen.id
            if settings.dockShape == .dynamicIsland {
                let dropped = CGRect(origin: customDockOriginQuartz ?? dragStartDockOriginQuartz, size: dragStartDockSize)
                let drop = DisplayGeometry.islandDrop(
                    of: visibleDock(dropped), pointer: mouseQuartz, on: targetScreen, from: settings.islandPosition
                )
                if settings.islandPosition != drop.edge { settings.islandPosition = drop.edge }
                if settings.islandPlacement != drop.placement { settings.islandPlacement = drop.placement }
                onDockWindowLevelShouldUpdate?(settings.islandCoversMenuBar)
            }
        }

        isDraggingDock = false
        dragPreviewEdge = nil
        customDockOriginQuartz = nil
        updateGlassCornerRadius()
        syncDockFrame(animated: true)
        if settings.autoFitWindowOnSwitch || layoutMode == .split2 {
            realignCurrentLayout()
        }
        scheduleSave()
    }

    public func resetCustomDockLayout() {
        customDockOriginQuartz = nil
        settings.islandPlacement = nil
        settings.iconSize = 44
        updateGlassCornerRadius()
        syncDockFrame(animated: true)
        if settings.autoFitWindowOnSwitch || layoutMode == .split2 {
            realignCurrentLayout()
        }
        scheduleSave()
    }

    private func realignCurrentLayout() {
        if !isAccessibilityTrusted {
            isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: false)
        }
        if layoutMode == .split2, let left = activeBundleID, let right = splitSecondaryBundleID {
            enterSplitMode(leftBundleID: left, rightBundleID: right)
        } else if settings.autoFitWindowOnSwitch,
                  let activeID = activeBundleID,
                  let activeItem = knownApp(forBundleID: activeID),
                  AXWindowController.runningApp(bundleIdentifier: activeID) != nil {
            preAlignAndActivate(
                item: activeItem,
                to: currentLockedStageFrameQuartz()
            )
        }
    }

    // MARK: - Manual App List Management, Decoupled Pinning & Process Controls

    public func addApp(_ item: StageAppItem, pinInIsland: Bool = true, pinInRing: Bool = true, list: DockAppList = .shared) {
        guard pinInIsland || pinInRing else { return }
        setPinState(for: item, inIsland: pinInIsland ? true : nil, inRing: pinInRing ? true : nil, list: list)
    }

    public func setPinState(
        for item: StageAppItem,
        inIsland: Bool? = nil,
        inRing: Bool? = nil,
        list: DockAppList = .shared
    ) {
        guard !Self.excludedBundleIDs.contains(item.bundleIdentifier) else { return }
        let id = item.bundleIdentifier
        let index = apps.firstIndex { $0.bundleIdentifier == id }
        var updated = index.map { apps[$0] } ?? item
        if index == nil {
            updated.pinInRing = false
            updated.pinInIsland = false
        }
        if let inRing { updated.pinInRing = inRing }
        if let inIsland {
            if list == .customEdge {
                if inIsland && !isPinnedInIsland(id, list: .customEdge) {
                    settings.customEdgeAppIDs = (settings.customEdgeAppIDs ?? []) + [id]
                } else if !inIsland {
                    settings.customEdgeAppIDs?.removeAll { $0 == id }
                }
            } else {
                updated.pinInIsland = inIsland
            }
        }
        if !updated.pinInIsland && !updated.pinInRing && !isPinnedInIsland(id, list: .customEdge) {
            if index != nil { removeApp(bundleID: id) }
            return
        }
        if let index {
            apps[index] = updated
        } else {
            apps.append(updated)
        }
        if list == .shared {
            settings.ignoredRunningBundleIDs.removeAll { $0 == id }
        }
        syncRingAppOrder()
        refreshRuntimeInfo()
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func unpinFromIsland(bundleID: String, list: DockAppList = .shared) {
        guard let item = apps.first(where: { $0.bundleIdentifier == bundleID }) else { return }
        setPinState(for: item, inIsland: false, list: list)
    }

    public func ignoreRunningApp(bundleID: String) {
        guard !settings.ignoredRunningBundleIDs.contains(bundleID) else { return }
        settings.ignoredRunningBundleIDs.append(bundleID)
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func unignoreRunningApp(bundleID: String) {
        let before = settings.ignoredRunningBundleIDs.count
        settings.ignoredRunningBundleIDs.removeAll { $0 == bundleID }
        guard settings.ignoredRunningBundleIDs.count != before else { return }
        refreshRuntimeInfo()
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func clearIgnoredRunningApps() {
        guard !settings.ignoredRunningBundleIDs.isEmpty else { return }
        settings.ignoredRunningBundleIDs.removeAll()
        refreshRuntimeInfo()
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public struct DockImportResult: Equatable, Sendable {
        public let addedOrUpdated: Int
        public let totalInDock: Int

        public init(addedOrUpdated: Int, totalInDock: Int) {
            self.addedOrUpdated = addedOrUpdated
            self.totalInDock = totalInDock
        }
    }

    @discardableResult
    public func applyImportedDockApps(_ dockItems: [StageAppItem], replaceIslandList: Bool, list: DockAppList = .shared) -> DockImportResult {
        var filteredDock: [StageAppItem] = []
        var seen: Set<String> = []
        for item in dockItems {
            let bid = item.bundleIdentifier
            guard !Self.excludedBundleIDs.contains(bid),
                  bid != Bundle.main.bundleIdentifier,
                  bid != "com.iring.mac",
                  seen.insert(bid).inserted
            else { continue }
            filteredDock.append(item)
        }
        guard !filteredDock.isEmpty else {
            return DockImportResult(addedOrUpdated: 0, totalInDock: 0)
        }

        let existingByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.bundleIdentifier, $0) })
        let existingRingOrder = ringAppOrder
        let addedOrUpdated: Int

        if list == .customEdge {
            var order = replaceIslandList ? [] : (settings.customEdgeAppIDs ?? [])
            let initialCount = order.count
            for var item in filteredDock where !order.contains(item.bundleIdentifier) {
                order.append(item.bundleIdentifier)
                if existingByID[item.bundleIdentifier] == nil {
                    item.pinInIsland = false
                    item.pinInRing = false
                    apps.append(item)
                }
            }
            settings.customEdgeAppIDs = order
            addedOrUpdated = order.count - initialCount
            if replaceIslandList {
                apps.removeAll { !$0.pinInIsland && !$0.pinInRing && !order.contains($0.bundleIdentifier) }
            }
        } else if replaceIslandList {
            let dockIDs = Set(filteredDock.map(\.bundleIdentifier))
            var rebuilt: [StageAppItem] = []
            rebuilt.reserveCapacity(filteredDock.count + apps.count)

            for var item in filteredDock {
                item.pinInIsland = true
                item.pinInRing = existingByID[item.bundleIdentifier]?.pinInRing ?? false
                rebuilt.append(item)
            }
            for var oldItem in apps where !dockIDs.contains(oldItem.bundleIdentifier)
                && (oldItem.pinInRing || isPinnedInIsland(oldItem.bundleIdentifier, list: .customEdge)) {
                oldItem.pinInIsland = false
                rebuilt.append(oldItem)
            }
            apps = rebuilt
            ringAppOrder = existingRingOrder
            settings.ignoredRunningBundleIDs.removeAll { dockIDs.contains($0) }
            addedOrUpdated = filteredDock.count
        } else {
            var added = 0
            for var item in filteredDock {
                if let idx = apps.firstIndex(where: { $0.bundleIdentifier == item.bundleIdentifier }) {
                    if !apps[idx].pinInIsland {
                        apps[idx].pinInIsland = true
                        added += 1
                    }
                } else {
                    item.pinInIsland = true
                    item.pinInRing = false
                    apps.append(item)
                    added += 1
                }
                settings.ignoredRunningBundleIDs.removeAll { $0 == item.bundleIdentifier }
            }
            addedOrUpdated = added
        }

        if activeBundleID == nil {
            activeBundleID = apps.first?.bundleIdentifier
        }
        syncRingAppOrder()
        refreshRuntimeInfo()
        syncDockFrame(animated: true)
        saveImmediately()
        return DockImportResult(addedOrUpdated: addedOrUpdated, totalInDock: filteredDock.count)
    }

    @discardableResult
    public func importSystemDockApps(replaceIslandList: Bool = false, list: DockAppList = .shared) -> DockImportResult {
        let dockItems = discovery.scanSystemDockApps()
        return applyImportedDockApps(dockItems, replaceIslandList: replaceIslandList, list: list)
    }

    @discardableResult
    public func bootstrapOnboardingAppsIfNeeded(
        dockAppsOverride: [StageAppItem]? = nil,
        usageSignalsOverride: [String: AppDiscoveryService.AppUsageSignal]? = nil
    ) -> (islandCount: Int, ringCount: Int, didSeedIsland: Bool, didSeedRing: Bool) {
        let hadIslandApps = apps.contains(where: \.pinInIsland)
        let hadRingApps = apps.contains(where: \.pinInRing)

        if !hadIslandApps {
            let dockItems = dockAppsOverride ?? discovery.scanSystemDockApps()
            _ = applyImportedDockApps(dockItems, replaceIslandList: false)
        }

        if !hadRingApps {
            var pool: [StageAppItem] = []
            var seen: Set<String> = []
            var excluded: Set<String> = Self.excludedBundleIDs
            excluded.insert("com.iring.mac")
            if let selfID = Bundle.main.bundleIdentifier, !selfID.isEmpty {
                excluded.insert(selfID)
            }

            let appendCandidate: (StageAppItem) -> Void = { candidate in
                let bid = candidate.bundleIdentifier
                guard !excluded.contains(bid), seen.insert(bid).inserted else { return }
                pool.append(candidate)
            }

            for item in apps {
                appendCandidate(item)
            }
            if usageSignalsOverride == nil {
                for item in runningRegularApps {
                    appendCandidate(item)
                }
                if pool.count < 8 {
                    for item in discovery.scanAllInstalledApps() {
                        appendCandidate(item)
                    }
                }
            }

            let dockOrderLookup = Dictionary(
                apps.enumerated().map { ($0.element.bundleIdentifier, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            var signals: [String: AppDiscoveryService.AppUsageSignal] = usageSignalsOverride ?? [:]
            if usageSignalsOverride == nil {
                for item in pool {
                    let meta = discovery.readSpotlightUsageMetadata(forAppPath: item.appPath)
                    signals[item.bundleIdentifier] = AppDiscoveryService.AppUsageSignal(
                        bundleIdentifier: item.bundleIdentifier,
                        useCount: meta.useCount,
                        lastUsedTimestamp: meta.lastUsedTimestamp,
                        isCurrentlyRunning: isAppConsideredRunning(item.bundleIdentifier),
                        dockOrderIndex: dockOrderLookup[item.bundleIdentifier]
                    )
                }
            }

            let targetCount = min(8, settings.radialMaxAppCount)
            let topRingIDs = AppDiscoveryService.rankInitialRingAppIDs(
                candidates: pool,
                signals: signals,
                maxCount: targetCount
            )

            for bid in topRingIDs {
                if let idx = apps.firstIndex(where: { $0.bundleIdentifier == bid }) {
                    apps[idx].pinInRing = true
                } else if var poolItem = pool.first(where: { $0.bundleIdentifier == bid }) {
                    poolItem.pinInIsland = false
                    poolItem.pinInRing = true
                    apps.append(poolItem)
                }
            }
            ringAppOrder = topRingIDs
            syncRingAppOrder()
            refreshRuntimeInfo()
            syncDockFrame(animated: true)
            saveImmediately()
        }

        return (
            islandCount: islandPinnedApps.count,
            ringCount: ringPinnedApps.count,
            didSeedIsland: !hadIslandApps,
            didSeedRing: !hadRingApps
        )
    }

    public func pulseEdgeIslandForOnboarding(duration: TimeInterval = 5.4, closeEdgeIslandOnStop: Bool = true) {
        onboardingEdgeShowcaseWorkItem?.cancel()
        onboardingEdgeShowcaseWorkItem = nil

        if !onboardingEdgeIslandHighlightActive {
            onboardingShouldCloseEdgeIslandOnStop = closeEdgeIslandOnStop && settings.dockShape == .radialOnly
        }

        if settings.dockShape == .radialOnly {
            settings.dockShape = .dynamicIsland
            onDockWindowLevelShouldUpdate?(settings.islandCoversMenuBar)
        }

        if isStageHidden {
            onboardingDidTemporarilyUnhideStage = true
            isStageHidden = false
        }

        onboardingEdgeIslandHighlightActive = true
        onDockVisibilityShouldChange?(true)
        onDockZOrderShouldUpdate?(.floatingFront)

        let wasExpanded = isDynamicIslandExpanded
        setDynamicIslandExpanded(true)
        if wasExpanded {
            updateGlassCornerRadius()
            syncDockFrame(animated: true)
        }

        onOnboardingEdgeIslandShowcaseChanged?(true)

        let work = DispatchWorkItem { [weak self] in
            self?.stopEdgeIslandOnboardingShowcase(collapseIfUnpinned: true)
        }
        onboardingEdgeShowcaseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    public func stopEdgeIslandOnboardingShowcase(collapseIfUnpinned: Bool = true) {
        onboardingEdgeShowcaseWorkItem?.cancel()
        onboardingEdgeShowcaseWorkItem = nil

        onboardingEdgeIslandHighlightActive = false
        onOnboardingEdgeIslandShowcaseChanged?(false)

        if onboardingShouldCloseEdgeIslandOnStop {
            onboardingShouldCloseEdgeIslandOnStop = false
            if onboardingDidTemporarilyUnhideStage { isStageHidden = true }
            onboardingDidTemporarilyUnhideStage = false
            isDynamicIslandExpanded = false
            settings.dockShape = .radialOnly
            onDockWindowLevelShouldUpdate?(false)
            onDockVisibilityShouldChange?(false)
            onDockZOrderShouldUpdate?(.hidden)
            scheduleSave()
            return
        }

        if collapseIfUnpinned
            && settings.dockShape == .dynamicIsland
            && !settings.dynamicIslandPinned {
            setDynamicIslandExpanded(false)
        }

        if onboardingDidTemporarilyUnhideStage {
            onboardingDidTemporarilyUnhideStage = false
            isStageHidden = true
            onDockVisibilityShouldChange?(false)
        }
    }

    public func previewCursorIslandDemoForOnboarding(duration: TimeInterval = 4.9) {
        onboardingCursorShowcaseWorkItem?.cancel()
        onboardingCursorShowcaseWorkItem = nil

        onboardingCursorIslandShowcaseActive = true
        onOnboardingCursorIslandShowcaseChanged?(true)

        let work = DispatchWorkItem { [weak self] in
            self?.stopCursorIslandOnboardingShowcase()
        }
        onboardingCursorShowcaseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    public func stopCursorIslandOnboardingShowcase() {
        onboardingCursorShowcaseWorkItem?.cancel()
        onboardingCursorShowcaseWorkItem = nil

        onboardingCursorIslandShowcaseActive = false
        onOnboardingCursorIslandShowcaseChanged?(false)
    }

    public func previewTopSnapBarForOnboarding(duration: TimeInterval = 5.0) {
        onboardingTopBarShowcaseWorkItem?.cancel()
        onboardingTopBarShowcaseWorkItem = nil

        onboardingTopBarShowcaseActive = true
        onOnboardingTopBarShowcaseChanged?(true)

        let work = DispatchWorkItem { [weak self] in
            self?.stopTopSnapBarOnboardingShowcase()
        }
        onboardingTopBarShowcaseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    public func stopTopSnapBarOnboardingShowcase() {
        onboardingTopBarShowcaseWorkItem?.cancel()
        onboardingTopBarShowcaseWorkItem = nil

        onboardingTopBarShowcaseActive = false
        onOnboardingTopBarShowcaseChanged?(false)
    }

    public func stopAllOnboardingShowcases() {
        stopEdgeIslandOnboardingShowcase(collapseIfUnpinned: true)
        stopCursorIslandOnboardingShowcase()
        stopTopSnapBarOnboardingShowcase()
    }

    public func syncAppearanceFromSystemDockIfEnabled(force: Bool = false) {
        guard (force || settings.syncWithSystemDock),
              let prefs = discovery.readSystemDockPreferences()
        else { return }

        // A spot the user picked outranks the system Dock's edge, unless they ask for the match.
        let kept = force ? nil : settings.islandPlacement
        let position = kept == nil ? prefs.position : settings.islandPosition
        let needsChange = abs(settings.iconSize - prefs.iconSize) > 0.5
            || abs(settings.magnificationScale - prefs.magnificationScale) > 0.01
            || settings.islandPosition != position
            || settings.islandPlacement != kept
            || settings.dynamicIslandPinned != prefs.pinnedExpanded
        guard needsChange else { return }

        updateSettings {
            $0.applySystemDockAppearance(
                iconSize: prefs.iconSize,
                magnificationScale: prefs.magnificationScale,
                position: position,
                pinnedExpanded: prefs.pinnedExpanded
            )
            $0.islandPlacement = kept
        }
    }

    @discardableResult
    public func addCurrentlyRunningRegularApps(limit: Int = 6) -> Int {
        let selfBID = Bundle.main.bundleIdentifier
        var added = 0
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard added < limit else { break }
            guard let bid = running.bundleIdentifier,
                  bid != selfBID,
                  bid != "com.iring.mac",
                  !Self.excludedBundleIDs.contains(bid),
                  !settings.ignoredRunningBundleIDs.contains(bid),
                  !apps.contains(where: { $0.bundleIdentifier == bid }),
                  let url = running.bundleURL,
                  let item = discovery.appItem(from: url)
            else { continue }
            apps.append(item)
            added += 1
        }
        if added > 0 {
            if activeBundleID == nil {
                activeBundleID = apps.first?.bundleIdentifier
            }
            syncRingAppOrder()
            refreshRuntimeInfo()
            syncDockFrame(animated: true)
            scheduleSave()
        }
        return added
    }

    public func removeApp(bundleID: String) {
        settings.customEdgeAppIDs?.removeAll { $0 == bundleID }
        apps.removeAll { $0.bundleIdentifier == bundleID }
        syncRingAppOrder()
        if activeBundleID == bundleID {
            activeBundleID = displayedApps.first?.bundleIdentifier
        }
        if splitSecondaryBundleID == bundleID {
            splitSecondaryBundleID = nil
            layoutMode = .monocleStack
        }
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func moveIslandPinnedApps(fromOffsets source: IndexSet, toOffset destination: Int) {
        let islandOnly = StageSettings.movedArray(apps.filter(\.pinInIsland), fromOffsets: source, toOffset: destination)
        var iter = islandOnly.makeIterator()
        apps = apps.map { $0.pinInIsland ? (iter.next() ?? $0) : $0 }
        syncDockFrame(animated: true)
        scheduleSave()
    }

    public func moveRingPinnedApps(fromOffsets source: IndexSet, toOffset destination: Int) {
        ringAppOrder = StageSettings.movedArray(ringPinnedApps.map(\.bundleIdentifier), fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    public func moveRingApp(fromBundleID sourceID: String, toBundleID targetID: String) {
        guard sourceID != targetID else { return }
        let currentOrder = ringEditorApps.map(\.bundleIdentifier)
        guard let fromIdx = currentOrder.firstIndex(of: sourceID),
              let toIdx = currentOrder.firstIndex(of: targetID),
              fromIdx != toIdx else { return }
        let toOffset = toIdx > fromIdx ? toIdx + 1 : toIdx
        ringAppOrder = StageSettings.movedArray(currentOrder, fromOffsets: IndexSet(integer: fromIdx), toOffset: toOffset)
        if settings.radialAppOrderMode != .addedOrder {
            settings.radialAppOrderMode = .addedOrder
        }
        scheduleSave()
    }

    public func moveApp(fromBundleID sourceID: String, toBundleID targetID: String, list: DockAppList = .shared) {
        guard sourceID != targetID else { return }
        if list == .customEdge {
            guard var order = settings.customEdgeAppIDs,
                  let from = order.firstIndex(of: sourceID),
                  let to = order.firstIndex(of: targetID) else { return }
            order.remove(at: from)
            order.insert(sourceID, at: to)
            settings.customEdgeAppIDs = order
            scheduleSave()
            return
        }

        // Dragging a transient running app onto a pinned Island app automatically pins it to the Island.
        if !isPinnedInIsland(sourceID),
           isPinnedInIsland(targetID),
           let targetIdx = apps.firstIndex(where: { $0.bundleIdentifier == targetID }) {
            if let existingIdx = apps.firstIndex(where: { $0.bundleIdentifier == sourceID }) {
                var moved = apps.remove(at: existingIdx)
                moved.pinInIsland = true
                let insertIdx = min(apps.count, existingIdx < targetIdx ? max(0, targetIdx - 1) : targetIdx)
                apps.insert(moved, at: insertIdx)
            } else if let known = knownApp(forBundleID: sourceID) {
                var pinnedItem = known
                pinnedItem.pinInIsland = true
                pinnedItem.pinInRing = false
                apps.insert(pinnedItem, at: targetIdx)
            }
            settings.ignoredRunningBundleIDs.removeAll { $0 == sourceID }
            syncDockFrame(animated: true)
            scheduleSave()
            return
        }

        guard isPinnedInIsland(sourceID),
              isPinnedInIsland(targetID),
              let fromIdx = apps.firstIndex(where: { $0.bundleIdentifier == sourceID }),
              let toIdx = apps.firstIndex(where: { $0.bundleIdentifier == targetID })
        else { return }
        let moved = apps.remove(at: fromIdx)
        apps.insert(moved, at: toIdx)
        scheduleSave()
    }

    public func quitApp(bundleID: String) {
        guard let running = AXWindowController.runningApp(bundleIdentifier: bundleID) else { return }
        running.terminate()
        if activeBundleID == bundleID {
            activeBundleID = displayedApps.first(where: {
                $0.bundleIdentifier != bundleID && runtimeInfo[$0.bundleIdentifier]?.isRunning == true
            })?.bundleIdentifier
        }
        if splitSecondaryBundleID == bundleID {
            splitSecondaryBundleID = nil
            layoutMode = .monocleStack
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.refreshRuntimeInfo()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            self?.refreshRuntimeInfo()
        }
    }

    public func relaunchApp(bundleID: String) {
        guard let item = knownApp(forBundleID: bundleID) else { return }
        recordAppUsage(bundleID: bundleID)
        if let running = AXWindowController.runningApp(bundleIdentifier: bundleID) {
            running.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.switchToApp(bundleID: item.bundleIdentifier)
            }
        } else {
            switchToApp(bundleID: item.bundleIdentifier)
        }
    }

    public func revealInFinder(bundleID: String) {
        guard let item = knownApp(forBundleID: bundleID) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.appURL])
    }

    public func updateSettings(_ mutate: (inout StageSettings) -> Void) {
        let previous = settings
        let oldLanguage = settings.language
        let oldAppearance = settings.appearanceMode
        let oldIconSize = settings.iconSize
        let oldWidth = settings.dockWidth
        let oldHorizH = settings.horizontalDockHeight
        let oldCircD = settings.circularDockDiameter
        let oldShape = settings.dockShape
        let oldIslandPos = settings.islandPosition
        let oldExpandedVertical = settings.isExpandedIslandVertical
        let oldIslandCustomW = settings.islandCustomWidth
        let oldIslandCustomH = settings.islandCustomHeight
        let oldAutoHide = settings.autoHideDock
        let oldPinned = settings.dynamicIslandPinned
        let oldHideMenuBar = settings.hideMenuBarIcon
        let oldLaunchAtLogin = settings.launchAtLogin
        let oldIncludePadding = settings.includePadding
        let oldOuterMargin = settings.outerMargin
        let oldSplitGap = settings.splitGap

        mutate(&settings)

        if abs(settings.iconSize - oldIconSize) > 0.1 {
            let newThickness = settings.effectiveDockThickness
            settings.dockWidth = newThickness
            settings.horizontalDockHeight = newThickness
        }
        if oldExpandedVertical != settings.isExpandedIslandVertical {
            settings.islandCustomWidth = 0
            settings.islandCustomHeight = 0
        }
        if settings.autoHideDock && !oldAutoHide {
            isAutoHideRevealed = false
        }
        if settings.dynamicIslandPinned != oldPinned {
            isDynamicIslandExpanded = settings.dynamicIslandPinned
        }
        if oldHideMenuBar != settings.hideMenuBarIcon {
            onMenuBarVisibilityShouldChange?(!settings.hideMenuBarIcon)
        }
        if oldLaunchAtLogin != settings.launchAtLogin {
            syncLaunchAtLogin(enabled: settings.launchAtLogin)
        }
        if oldLanguage != settings.language {
            L10n.setLanguage(settings.language)
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == frontmostExternalBundleID {
                frontmostExternalAppName = AppNames.displayName(of: front)
            }
            onLanguageDidChange?()
        }
        if oldAppearance != settings.appearanceMode {
            onAppearanceDidChange?(settings.appearanceMode)
        }

        if previous.effectiveToggleShortcut != settings.effectiveToggleShortcut
            || previous.effectiveCursorIslandShortcut != settings.effectiveCursorIslandShortcut
            || previous.effectiveMoveScreenShortcut != settings.effectiveMoveScreenShortcut
            || previous.activeRadialKeyboardShortcut != settings.activeRadialKeyboardShortcut
            || previous.activeSplitRingShortcut != settings.activeSplitRingShortcut
            || previous.effectiveNumberSwitchModifiers != settings.effectiveNumberSwitchModifiers {
            applyHotkeys()
        }
        if oldShape != settings.dockShape || oldIslandPos != settings.islandPosition
            || previous.islandPlacement != settings.islandPlacement {
            onDockWindowLevelShouldUpdate?(settings.islandCoversMenuBar)
            isDockPointerHovering = false
            isAutoHideRevealed = false
        }
        if oldShape != settings.dockShape {
            onDockVisibilityShouldChange?(settings.dockShape != .radialOnly && !isStageHidden)
        }
        if oldWidth != settings.dockWidth
            || oldHorizH != settings.horizontalDockHeight
            || oldCircD != settings.circularDockDiameter
            || oldShape != settings.dockShape
            || oldPinned != settings.dynamicIslandPinned
            || abs(oldIslandCustomW - settings.islandCustomWidth) > 0.1
            || abs(oldIslandCustomH - settings.islandCustomHeight) > 0.1 {
            updateGlassCornerRadius()
        }
        syncDockFrame(animated: true)

        let stageLayoutGeometryChanged = (oldIncludePadding != settings.includePadding)
            || (abs(oldOuterMargin - settings.outerMargin) > 0.1)
            || (abs(oldSplitGap - settings.splitGap) > 0.1)
            || (oldShape != settings.dockShape)
        if stageLayoutGeometryChanged {
            if layoutMode == .split2, let left = activeBundleID, let right = splitSecondaryBundleID {
                enterSplitMode(leftBundleID: left, rightBundleID: right)
            } else if settings.autoFitWindowOnSwitch,
                      let activeID = activeBundleID,
                      let running = AXWindowController.runningApp(bundleIdentifier: activeID),
                      isAccessibilityTrusted,
                      let win = AXWindowController.primaryWindow(for: running.processIdentifier) {
                AXWindowController.setFrame(currentLockedStageFrameQuartz(), of: win, pid: running.processIdentifier)
            }
        }

        if !settings.smartZOrder && !isStageHidden {
            onDockZOrderShouldUpdate?(.floatingFront)
        }
        scheduleSave()
    }

    public func requestAccessibilityPermission(promptIfNeeded: Bool = true) {
        isAccessibilityTrusted = AXWindowController.isAccessibilityTrusted(promptIfNeeded: promptIfNeeded)
        if !isAccessibilityTrusted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        } else {
            refreshRuntimeInfo()
        }
    }

    private func syncLaunchAtLogin(enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            let current = (SMAppService.mainApp.status == .enabled)
            if enabled && !current {
                try SMAppService.mainApp.register()
            } else if !enabled && current {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("[iRing] Launch at login update failed: \(error.localizedDescription)")
            settings.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    public func relaunchSelf() {
        saveImmediately()
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.35; open -n \"\(bundleURL.path)\""]
        try? proc.run()
        NSApp.terminate(nil)
    }

    // MARK: - Internal Pre-Align & Activation

    private func preAlignAndActivate(
        item: StageAppItem,
        to frame: CGRect,
        generation: UInt64? = nil,
        smoothResize: Bool = false,
        selection: (app: NSRunningApplication, window: AXUIElement)? = nil,
        pendingSplitDivider: (screenID: String, dividerXQuartz: CGFloat)? = nil,
        isSplitPlacement: Bool = false
    ) {
        let gen = generation ?? windowAlignGeneration
        let splitScreen = isSplitPlacement
            ? DisplayGeometry.screen(containingQuartzRect: frame, screens: DisplayGeometry.allScreens()) : nil
        let splitDesktop = splitScreen.map { AXWindowController.SplitDesktop(screenID: $0.id) }
        guard !isSplitPlacement || splitDesktop != nil else { return }
        if let running = selection?.app ?? AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier) {
            if isSplitPlacement, isAccessibilityTrusted,
               let win = AXWindowController.windowForSplitFill(pid: running.processIdentifier, on: splitScreen)
                    ?? AXWindowController.primaryWindow(for: running.processIdentifier) {
                placeWindowInSplit(
                    win,
                    app: running,
                    frame: frame,
                    generation: gen,
                    divider: pendingSplitDivider
                )
                return
            }
            let wasHidden = running.isHidden
            if wasHidden && !isSplitPlacement {
                running.unhide()
            }
            if isAccessibilityTrusted {
                if !isSplitPlacement, let win = selection?.window ?? AXWindowController.primaryWindow(for: running.processIdentifier) {
                    applyAndVerifyFrame(
                        item: item,
                        running: running,
                        win: win,
                        to: frame,
                        wasHidden: wasHidden,
                        generation: gen,
                        smoothResize: smoothResize && !wasHidden
                    )
                    if let d = pendingSplitDivider {
                        onSplitLayoutAutoFilled?(d.screenID, d.dividerXQuartz)
                    }
                    return
                } else {
                    // App is running with no primary window (e.g., closed with Cmd+W): reopen via NSWorkspace
                    // and poll until the newly created window appears, then align and notify split divider.
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = !isSplitPlacement
                    cfg.hidesOthers = false
                    NSWorkspace.shared.openApplication(at: item.appURL, configuration: cfg) { [weak self] _, _ in
                        Task { @MainActor in
                            guard let self else { return }
                            await self.pollUntilWindowReady(
                                generation: gen,
                                bundleID: item.bundleIdentifier,
                                pidHint: running.processIdentifier,
                                targetFrame: frame,
                                pendingSplitDivider: pendingSplitDivider,
                                splitDesktop: splitDesktop
                            )
                        }
                    }
                    return
                }
            }
            AXWindowController.activateApplication(running, window: nil, appURL: item.appURL)
            if let d = pendingSplitDivider {
                onSplitLayoutAutoFilled?(d.screenID, d.dividerXQuartz)
            }
            return
        }

        launchAndWaitForWindow(
            generation: gen,
            item: item,
            targetFrame: frame,
            pendingSplitDivider: pendingSplitDivider,
            splitDesktop: splitDesktop
        )
    }

    private func applyAndVerifyFrame(
        item: StageAppItem,
        running: NSRunningApplication,
        win: AXUIElement,
        to frame: CGRect,
        wasHidden: Bool = false,
        generation: UInt64,
        smoothResize: Bool = false
    ) {
        let wasMinimized = !AXWindowController.isFullScreen(win) && AXWindowController.isMinimized(win)
        let needsExtendedVerify = wasHidden || wasMinimized
        if smoothResize && !wasMinimized && !AXWindowController.isFullScreen(win)
            && AXWindowController.isOnVisibleSpace(win, pid: running.processIdentifier) {
            AXWindowController.focusSpecificWindow(win, app: running)
            let pid = running.processIdentifier
            let animDuration = max(0.14, settings.ringAnimationSpeed.previewFrameDuration)
            frameAnimator.animate(
                window: win,
                pid: pid,
                runningApp: running,
                to: frame,
                duration: animDuration
            ) { [weak self] finished in
                guard finished, let self, self.isAccessibilityTrusted,
                      self.windowAlignGeneration == generation,
                      self.activeBundleID == item.bundleIdentifier
                else { return }
                AXWindowController.raise(win)
                self.scheduleFrameVerification(
                    pid: pid,
                    window: win,
                    targetFrame: frame,
                    generation: generation,
                    delays: needsExtendedVerify ? [0.06, 0.18, 0.38, 0.60] : [0.08, 0.24, 0.45]
                )
            }
            return
        }

        if !AXWindowController.isFullScreen(win) {
            AXWindowController.unminimizeIfNeeded(win)
            // 1. Align silently behind the current frontmost window FIRST (zero shake)
            AXWindowController.setFrame(frame, of: win, pid: running.processIdentifier)
        }
        // 2. Atomically raise & activate
        AXWindowController.focusSpecificWindow(win, app: running)

        // 3. Post-activation confirmations for cross-display, hidden/minimized unhide, or Electron/Chromium windows
        let pid = running.processIdentifier
        let delays = needsExtendedVerify ? [0.06, 0.16, 0.34, 0.55] : [0.06, 0.18, 0.38]
        scheduleFrameVerification(
            pid: pid, window: win, targetFrame: frame, generation: generation,
            activeBundleID: item.bundleIdentifier, delays: delays
        )
    }

    private func scheduleFrameVerification(
        pid: pid_t,
        window targetWindow: AXUIElement? = nil,
        targetFrame: CGRect,
        generation: UInt64,
        activeBundleID: String? = nil,
        splitDesktop: AXWindowController.SplitDesktop? = nil,
        delays: [TimeInterval] = [0.08, 0.22]
    ) {
        let rounded = targetFrame.integral
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.windowAlignGeneration == generation,
                      self.isAccessibilityTrusted,
                      activeBundleID == nil || self.activeBundleID == activeBundleID,
                      let currentWin = targetWindow ?? AXWindowController.primaryWindow(for: pid),
                      !AXWindowController.isFullScreen(currentWin)
                else { return }
                if let splitDesktop {
                    guard splitDesktop.isCurrent, splitDesktop.contains(currentWin, pid: pid) else { return }
                }
                if let currentF = AXWindowController.frame(of: currentWin) {
                    let d = abs(currentF.origin.x - rounded.origin.x)
                        + abs(currentF.origin.y - rounded.origin.y)
                        + abs(currentF.width - rounded.width)
                        + abs(currentF.height - rounded.height)
                    if d > 4.0 {
                        AXWindowController.setFrame(rounded, of: currentWin, pid: pid)
                        AXWindowController.raise(currentWin)
                    }
                }
            }
        }
    }

    private func validatedPairedSplitGroup(for bundleID: String) -> PairedSplitGroup? {
        if let group = activePairedSplitGroup, group.contains(bundleID: bundleID) {
            let leftLive = NSRunningApplication(processIdentifier: group.leftPID)?.isTerminated == false
            let rightLive = NSRunningApplication(processIdentifier: group.rightPID)?.isTerminated == false
            if leftLive && rightLive,
               let lFrame = AXWindowController.windowFrameQuartz(forWindowNumber: group.leftWindowNumber),
               let rFrame = AXWindowController.windowFrameQuartz(forWindowNumber: group.rightWindowNumber),
               lFrame.height >= 120, rFrame.height >= 120,
               lFrame.minX < rFrame.minX, lFrame.maxX < rFrame.maxX,
               abs(rFrame.minX - lFrame.maxX) <= 32 {
                return group
            }
            activePairedSplitGroup = nil
        }

        if let running = AXWindowController.runningApp(bundleIdentifier: bundleID),
           !running.isHidden {
            let screens = DisplayGeometry.allScreens()
            let winFrame = liveWindowFrameQuartz(for: running.processIdentifier)
            if let scr = winFrame.flatMap({ DisplayGeometry.screen(containingQuartzRect: $0, screens: screens) }) ?? resolvedScreen(),
               let pair = AXWindowController.detectLivePairedPartner(forPID: running.processIdentifier, on: scr) {
                let leftSnap = pair.isPrimaryLeft ? pair.primary : pair.partner
                let rightSnap = pair.isPrimaryLeft ? pair.partner : pair.primary
                registerPairedSplitGroup(
                    leftWindowNumber: leftSnap.windowNumber,
                    leftPID: leftSnap.pid,
                    rightWindowNumber: rightSnap.windowNumber,
                    rightPID: rightSnap.pid,
                    screenID: scr.id
                )
                if let created = activePairedSplitGroup, created.contains(bundleID: bundleID) {
                    return created
                }
            }
        }
        return nil
    }

    private func restoreSplitPartnerIfNeeded(for activeBundleID: String, group: PairedSplitGroup) {
        let partnerPID = group.partnerPID(for: activeBundleID)
        let partnerBundle = group.partnerBundleID(for: activeBundleID)
        let partnerApp = partnerPID.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? partnerBundle.flatMap { AXWindowController.runningApp(bundleIdentifier: $0) }
        guard let partnerApp, !partnerApp.isTerminated else { return }

        if partnerApp.isHidden {
            partnerApp.unhide()
        }
        if isAccessibilityTrusted {
            let targetWinNum = group.partnerWindowNumber(for: activeBundleID)
            let targetFrame = targetWinNum.flatMap { AXWindowController.windowFrameQuartz(forWindowNumber: $0) }
            let partnerWin = targetFrame.flatMap { AXWindowController.window(for: partnerApp.processIdentifier, matchingFrameQuartz: $0) }
                ?? AXWindowController.primaryWindow(for: partnerApp.processIdentifier)
            if let partnerWin {
                AXWindowController.unminimizeIfNeeded(partnerWin)
                AXWindowController.raise(partnerWin)
            }
        }
        partnerApp.activate()
    }

    private func launchAndWaitForWindow(
        generation: UInt64,
        item: StageAppItem,
        targetFrame: CGRect,
        pendingSplitDivider: (screenID: String, dividerXQuartz: CGFloat)? = nil,
        splitDesktop: AXWindowController.SplitDesktop?
    ) {
        launchingBundleIDs.insert(item.bundleIdentifier)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = splitDesktop == nil

        NSWorkspace.shared.openApplication(at: item.appURL, configuration: config) { [weak self] app, error in
            Task { @MainActor in
                guard let self = self else { return }
                if let error = error {
                    NSLog("[iRing] Failed to launch \(item.displayName): \(error.localizedDescription)")
                    self.launchingBundleIDs.remove(item.bundleIdentifier)
                    return
                }
                let pid = app?.processIdentifier
                await self.pollUntilWindowReady(
                    generation: generation,
                    bundleID: item.bundleIdentifier,
                    pidHint: pid,
                    targetFrame: targetFrame,
                    pendingSplitDivider: pendingSplitDivider,
                    splitDesktop: splitDesktop
                )
                self.launchingBundleIDs.remove(item.bundleIdentifier)
                self.refreshRuntimeInfo()
            }
        }
    }

    private func pollUntilWindowReady(
        generation: UInt64,
        bundleID: String,
        pidHint: pid_t?,
        targetFrame: CGRect,
        pendingSplitDivider: (screenID: String, dividerXQuartz: CGFloat)? = nil,
        splitDesktop: AXWindowController.SplitDesktop?
    ) async {
        guard generation == windowAlignGeneration, isAccessibilityTrusted else { return }
        for idx in 0..<70 {
            let intervalNs: UInt64 = (idx < 25) ? 20_000_000 : 80_000_000
            do {
                try await Task.sleep(nanoseconds: intervalNs)
            } catch { return }
            guard generation == windowAlignGeneration, isAccessibilityTrusted else { return }
            let running = AXWindowController.runningApp(bundleIdentifier: bundleID)
            let pid = running?.processIdentifier ?? pidHint
            if let splitDesktop {
                guard splitDesktop.isCurrent else { return }
                guard let running, let win = AXWindowController.primaryWindow(for: running.processIdentifier) else { continue }
                placeWindowInSplit(
                    win,
                    app: running,
                    frame: targetFrame,
                    generation: generation,
                    divider: pendingSplitDivider
                )
                return
            }
            if let pid = pid, let win = AXWindowController.primaryWindow(for: pid) {
                AXWindowController.unminimizeIfNeeded(win)
                AXWindowController.setFrame(targetFrame, of: win, pid: pid)
                if let running = running {
                    AXWindowController.activateApplication(
                        running,
                        window: win,
                        appURL: knownApp(forBundleID: bundleID)?.appURL
                    )
                } else {
                    AXWindowController.raise(win)
                }
                if let d = pendingSplitDivider {
                    onSplitLayoutAutoFilled?(d.screenID, d.dividerXQuartz)
                }
                syncDockFrame(animated: false)
                if settings.dockShape != .radialOnly {
                    onDockZOrderShouldUpdate?(.floatingFront)
                }
                return
            }
        }
    }

    // MARK: - Smart Z-Order & System Observers

    private func installAccessibilityObserver() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccessibilityTrust() }
            // TCC may still be publishing its new value when the notification arrives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.refreshRuntimeInfo()
            }
        }
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let actToken = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                self?.handleFrontmostAppChanged(app)
            }
        }

        let launchToken = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRuntimeInfo()
            }
        }

        let termToken = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                if let bid = app?.bundleIdentifier {
                    if bid == self?.splitSecondaryBundleID {
                        self?.splitSecondaryBundleID = nil
                        self?.layoutMode = .monocleStack
                    }
                    self?.refreshRuntimeInfo()
                }
            }
        }

        let sleepToken = nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isDisplayAsleep = true
                self?.updatePollingAndMonitorState()
            }
        }

        let wakeToken = nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isDisplayAsleep = false
                self.refreshSecureEventInputStatus()
                self.refreshRuntimeInfo()
                self.updatePollingAndMonitorState()
            }
        }

        workspaceObservers = [actToken, launchToken, termToken, sleepToken, wakeToken]

        // Launch notifications skip background-type apps; this list covers every app.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleRuntimeRefresh(after: 0.15) }
        }
    }

    private func scheduleRuntimeRefresh(after delay: TimeInterval) {
        guard runtimeRefreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.runtimeRefreshWork = nil
            self?.refreshRuntimeInfo()
        }
        runtimeRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleFrontmostAppChanged(_ app: NSRunningApplication?) {
        refreshSecureEventInputStatus()
        refreshAccessibilityTrust()
        guard let app = app, let bid = app.bundleIdentifier else { return }

        let isSelf = (bid == Bundle.main.bundleIdentifier || bid == "com.iring.mac")
        if !isSelf {
            frontmostExternalBundleID = bid
            frontmostExternalAppName = AppNames.displayName(of: app) ?? bid
            let paused = isAutoPausedForExcludedApp
            onExcludedAppPauseStateChanged?(paused)
            if paused {
                onRadialCancelPendingSession?()
                onCursorIslandDismissRequested?()
                onSnapOverlaysDismissRequested?()
            }
        }

        if ProcessInfo.processInfo.systemUptime < switchInFlightUntil && bid != activeBundleID {
            return
        }

        if !isSelf,
           app.activationPolicy == .regular,
           !Self.excludedBundleIDs.contains(bid),
           !runningRegularApps.contains(where: { $0.bundleIdentifier == bid }),
           let url = app.bundleURL,
           let discovered = discovery.appItem(from: url) {
            runningRegularApps.append(discovered)
            syncDockFrame(animated: true)
        }
        if !isSelf, runtimeInfo[bid]?.isRunning != true, knownApp(forBundleID: bid) != nil {
            refreshRuntimeInfo()
        }

        let isManaged = apps.contains(where: { $0.bundleIdentifier == bid })
            || displayedApps.contains(where: { $0.bundleIdentifier == bid })
            || radialDisplayedApps.contains(where: { $0.bundleIdentifier == bid })

        if !isSelf && app.activationPolicy == .regular && !Self.excludedBundleIDs.contains(bid) {
            recordAppUsage(bundleID: bid)
        }

        if isManaged {
            if !isStageHidden {
                onDockVisibilityShouldChange?(settings.dockShape != .radialOnly)
            }

            if bid != activeBundleID && bid != splitSecondaryBundleID {
                splitSecondaryBundleID = nil
                layoutMode = .monocleStack
                activeBundleID = bid
            }
            if !isStageHidden {
                onDockZOrderShouldUpdate?(.floatingFront)
            }
            if settings.showNotificationBadges {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.refreshRuntimeInfo()
                }
            }
            return
        }

        updateZOrderForFrontmostApp(app)
    }

    private func updateZOrderForFrontmostApp(_ app: NSRunningApplication?) {
        guard !isStageHidden else {
            onDockZOrderShouldUpdate?(.hidden)
            return
        }
        guard let app = app, let bid = app.bundleIdentifier else { return }

        if bid == Bundle.main.bundleIdentifier || apps.contains(where: { $0.bundleIdentifier == bid }) || settings.dockShape == .dynamicIsland {
            onDockZOrderShouldUpdate?(.floatingFront)
        } else if settings.smartZOrder {
            let frontWinNum = AXWindowController.topmostWindowNumber(for: app.processIdentifier)
            onDockZOrderShouldUpdate?(.normalBelow(windowNumber: frontWinNum))
        } else {
            onDockZOrderShouldUpdate?(.floatingFront)
        }
    }

    // MARK: - Runtime Sampling & Dock Badges

    private func allCandidateAppItems() -> [StageAppItem] {
        var seen = Set<String>()
        var combined: [StageAppItem] = []
        for item in apps where seen.insert(item.bundleIdentifier).inserted {
            combined.append(item)
        }
        for item in runningRegularApps where seen.insert(item.bundleIdentifier).inserted {
            combined.append(item)
        }
        return combined
    }

    public func refreshAccessibilityTrust() {
        let trusted = AXWindowController.isAccessibilityTrusted()
        if trusted != isAccessibilityTrusted { isAccessibilityTrusted = trusted }
    }

    public func refreshRuntimeInfo() {
        refreshSecureEventInputStatus()
        refreshAccessibilityTrust()
        let trustedNow = isAccessibilityTrusted

        let selfBID = Bundle.main.bundleIdentifier
        var liveRunningItems: [String: (app: NSRunningApplication, item: StageAppItem)] = [:]
        var newlySeenOrder: [String] = []
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard let bid = running.bundleIdentifier,
                  bid != selfBID,
                  bid != "com.iring.mac",
                  !Self.excludedBundleIDs.contains(bid),
                  liveRunningItems[bid] == nil,
                  let url = running.bundleURL,
                  let item = discovery.appItem(from: url)
            else { continue }
            liveRunningItems[bid] = (running, item)
            newlySeenOrder.append(bid)
        }

        // macOS can drop an app from its list while the process is still shutting down.
        // It has quit only when the process is gone.
        var hasLingeringProcess = false
        func lingeringPID(of item: StageAppItem) -> pid_t? {
            guard let info = runtimeInfo[item.bundleIdentifier], info.isRunning, let pid = info.pid,
                  AXWindowController.isProcessAlive(pid, bundlePath: item.appPath)
            else { return nil }
            hasLingeringProcess = true
            return pid
        }

        var nextRunningRegular: [StageAppItem] = []
        var preservedIDs = Set<String>()
        for existing in runningRegularApps {
            if let live = liveRunningItems[existing.bundleIdentifier] {
                nextRunningRegular.append(live.item)
                preservedIDs.insert(existing.bundleIdentifier)
            } else if AXWindowController.runningApp(bundleIdentifier: existing.bundleIdentifier) == nil,
                      lingeringPID(of: existing) != nil {
                nextRunningRegular.append(existing)
                preservedIDs.insert(existing.bundleIdentifier)
            }
        }
        for bid in newlySeenOrder where !preservedIDs.contains(bid) {
            if let live = liveRunningItems[bid] {
                nextRunningRegular.append(live.item)
            }
        }

        let runningListChanged = nextRunningRegular.map(\.bundleIdentifier) != runningRegularApps.map(\.bundleIdentifier)
        if runningListChanged {
            runningRegularApps = nextRunningRegular
        }

        let badgeSnapshot: AXWindowController.DockBadgeSnapshot?
        if settings.showNotificationBadges {
            badgeSnapshot = cachedLSBadgeSnapshot.merged(with: cachedAXBadgeSnapshot)
        } else {
            cachedLSBadgeSnapshot = AXWindowController.DockBadgeSnapshot()
            cachedAXBadgeSnapshot = AXWindowController.DockBadgeSnapshot()
            badgeSnapshot = nil
        }

        let visibleCounts = AXWindowController.visibleStandardWindowCountsByPID()
        let candidates = allCandidateAppItems()
        var next: [String: AppRuntimeInfo] = [:]
        var runningBundleIDs: [String] = []
        for item in candidates {
            let running = liveRunningItems[item.bundleIdentifier]?.app
                ?? AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier)
            let badge = badgeSnapshot?.badge(
                forBundleID: item.bundleIdentifier,
                appURL: item.appURL,
                displayName: item.displayName,
                localizedName: running?.localizedName
            )

            if let pid = running?.processIdentifier ?? lingeringPID(of: item) {
                runningBundleIDs.append(item.bundleIdentifier)
                let mem = AppDiscoveryService.memoryUsageMB(for: pid)
                let prevMem = runtimeInfo[item.bundleIdentifier]?.memoryMB ?? 0
                let stableMem = (prevMem > 0 && abs(mem - prevMem) < 32) ? prevMem : mem
                let cgCount = visibleCounts[pid, default: 0]
                let winCount = isCursorIslandVisible
                    ? max(cgCount, runtimeInfo[item.bundleIdentifier]?.windowCount ?? 0)
                    : cgCount
                next[item.bundleIdentifier] = AppRuntimeInfo(
                    isRunning: true,
                    pid: pid,
                    memoryMB: stableMem,
                    windowTitle: "",
                    badgeLabel: badge,
                    windowCount: winCount
                )
            } else {
                next[item.bundleIdentifier] = AppRuntimeInfo(
                    isRunning: false,
                    badgeLabel: badge,
                    windowCount: 0
                )
            }
        }
        if runtimeInfo != next {
            runtimeInfo = next
        }
        if hasLingeringProcess { scheduleRuntimeRefresh(after: 1.0) }

        if runningListChanged {
            syncDockFrame(animated: true)
        }

        if settings.showNotificationBadges, (!runningBundleIDs.isEmpty || trustedNow) {
            scheduleLaunchServicesBadgeRefresh(forBundleIDs: runningBundleIDs, readAXDock: trustedNow)
        }
    }

    private func scheduleLaunchServicesBadgeRefresh(forBundleIDs bundleIDs: [String], readAXDock: Bool) {
        guard !isFetchingLSBadges else { return }
        isFetchingLSBadges = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let freshLS = bundleIDs.isEmpty
                ? AXWindowController.DockBadgeSnapshot()
                : AXWindowController.readLaunchServicesBadges(forBundleIDs: bundleIDs)
            // Permissions may have changed while waiting for lsappinfo.
            let dockSnapshot = readAXDock && AXWindowController.isAccessibilityTrusted()
                ? AXWindowController.readDockBadges()
                : AXWindowController.DockBadgeSnapshot()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isFetchingLSBadges = false
                guard self.settings.showNotificationBadges else { return }
                let freshAX = self.isAccessibilityTrusted ? dockSnapshot : AXWindowController.DockBadgeSnapshot()
                guard freshLS.byBundleID != self.cachedLSBadgeSnapshot.byBundleID
                    || freshAX != self.cachedAXBadgeSnapshot
                else { return }
                self.cachedLSBadgeSnapshot = freshLS
                self.cachedAXBadgeSnapshot = freshAX
                let merged = freshLS.merged(with: freshAX)
                var updated = self.runtimeInfo
                var changed = false
                for item in self.allCandidateAppItems() {
                    let running = AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier)
                    let badge = merged.badge(
                        forBundleID: item.bundleIdentifier,
                        appURL: item.appURL,
                        displayName: item.displayName,
                        localizedName: running?.localizedName
                    )
                    if var info = updated[item.bundleIdentifier], info.badgeLabel != badge {
                        info.badgeLabel = badge
                        updated[item.bundleIdentifier] = info
                        changed = true
                    }
                }
                if changed {
                    self.runtimeInfo = updated
                }
            }
        }
    }

    private func loadInitialState() {
        if let saved = persistence.load() {
            self.settings = saved.settings
            let didMigrateSettings = self.settings.migrateIfNeeded()
            if self.settings.isExpandedIslandVertical {
                self.settings.islandCustomWidth = 0
            } else {
                self.settings.islandCustomHeight = 0
            }
            L10n.setLanguage(self.settings.language)
            let filtered = saved.apps.filter {
                $0.existsOnDisk && !Self.excludedBundleIDs.contains($0.bundleIdentifier)
            }
            self.apps = filtered
            if let order = settings.customEdgeAppIDs {
                var remaining = Set(filtered.map(\.bundleIdentifier))
                settings.customEdgeAppIDs = order.filter { remaining.remove($0) != nil }
            }
            self.ringAppOrder = saved.ringAppOrder
            self.syncRingAppOrder()
            self.appUsageCounts = saved.appUsageCounts
            self.appLastUsedTimestamps = saved.appLastUsedTimestamps
            self.pinnedScreenID = saved.pinnedScreenID
            self.customDockOriginQuartz = saved.customDockOriginQuartz?.cgPoint
            if let lastID = saved.lastActiveBundleID, !Self.excludedBundleIDs.contains(lastID) {
                self.activeBundleID = lastID
            } else {
                self.activeBundleID = nil
            }
            if didMigrateSettings || filtered.count != saved.apps.count {
                scheduleSave()
            }
        } else {
            // Manual curation: start clean and let user pick the exact apps they want
            L10n.setLanguage(self.settings.language)
            self.apps = []
            self.ringAppOrder = []
            scheduleSave()
        }
    }

    public var currentFrontmostExternalApp: (bundleID: String, name: String)? {
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           !bid.isEmpty,
           bid != Bundle.main.bundleIdentifier,
           bid != "com.iring.mac" {
            return (bid, AppNames.displayName(of: front) ?? bid)
        }
        if let cachedBID = frontmostExternalBundleID, !cachedBID.isEmpty {
            return (cachedBID, frontmostExternalAppName ?? cachedBID)
        }
        return nil
    }

    public var isAutoPausedForExcludedApp: Bool {
        // Asked on every mouse move, so skip looking up the frontmost app when nothing is excluded.
        guard !settings.excludedAppBundleIDs.isEmpty else { return false }
        return StageSettings.isAppExcluded(
            bundleID: currentFrontmostExternalApp?.bundleID,
            excludedBundleIDs: settings.excludedAppBundleIDs
        )
    }

    public var isGlobalInterceptionPaused: Bool {
        !isAccessibilityTrusted || isHotkeysSuspended || isAutoPausedForExcludedApp
    }

    public func isAppExcluded(_ bundleID: String) -> Bool {
        StageSettings.isAppExcluded(bundleID: bundleID, excludedBundleIDs: settings.excludedAppBundleIDs)
    }

    public func setAppExcluded(_ excluded: Bool, bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "com.iring.mac", trimmed != Bundle.main.bundleIdentifier else { return }
        let lowered = trimmed.lowercased()
        updateSettings { s in
            var next = s.excludedAppBundleIDs.filter {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != lowered
            }
            if excluded {
                next.append(trimmed)
            }
            s.excludedAppBundleIDs = next
        }
        let paused = isAutoPausedForExcludedApp
        if paused {
            onRadialCancelPendingSession?()
            onCursorIslandDismissRequested?()
            onSnapOverlaysDismissRequested?()
        }
        onExcludedAppPauseStateChanged?(paused)
    }

    public func toggleAppExcluded(_ bundleID: String) {
        setAppExcluded(!isAppExcluded(bundleID), bundleID: bundleID)
    }

    public func setLoopEventTapActive(_ active: Bool) {
        if isLoopEventTapActive && !active && isAccessibilityTrusted {
            recordDiagnosticEvent(category: "loop_tap", detail: "Event tap became inactive")
        }
        if isLoopEventTapActive != active {
            isLoopEventTapActive = active
        }
    }

    public func setSnapEventTapActive(_ active: Bool) {
        if isSnapEventTapActive && !active && isAccessibilityTrusted {
            recordDiagnosticEvent(category: "snap_tap", detail: "Event tap became inactive")
        }
        if isSnapEventTapActive != active {
            isSnapEventTapActive = active
        }
    }

    public func recordDiagnosticEvent(category: String, detail: String) {
        diagnosticEvents.append(DiagnosticEvent(category: category, detail: detail))
        if diagnosticEvents.count > 12 {
            diagnosticEvents.removeFirst(diagnosticEvents.count - 12)
        }
    }

    public func buildDiagnosticReportText() -> String {
        let shortVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let buildNum = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        let appVersion = "\(shortVer) (\(buildNum))"
        let macVer = ProcessInfo.processInfo.operatingSystemVersionString
        let screens = DiagnosticReportBuilder.summarizeScreens(DisplayGeometry.allScreens())

        let snapshot = DiagnosticSnapshot(
            appVersion: appVersion,
            macOSVersion: macVer,
            isAccessibilityTrusted: isAccessibilityTrusted,
            isSecureEventInputActive: isSecureEventInputActive,
            isLoopEventTapActive: isLoopEventTapActive,
            isSnapEventTapActive: isSnapEventTapActive,
            dockShape: settings.dockShape,
            cursorIslandEnabled: settings.cursorIslandEnabled,
            excludedAppsCount: settings.excludedAppBundleIDs.count,
            screenSummaries: screens,
            recentEvents: diagnosticEvents
        )
        return DiagnosticReportBuilder.buildPlainText(from: snapshot)
    }

    public func checkForUpdates(manual: Bool) {
        guard updateCheckStatus != .checking else { return }
        updateCheckStatus = .checking
        let currentVersion = AppUpdateChecker.currentAppVersion
        updateCheckTask?.cancel()
        updateCheckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let update = try await AppUpdateChecker.fetchLatestUpdate(currentVersion: currentVersion)
                guard !Task.isCancelled else { return }
                if let update {
                    self.availableUpdate = update
                    self.updateCheckStatus = .updateAvailable(update)
                    self.recordDiagnosticEvent(category: "update", detail: "Update available: v\(update.displayVersion)")
                    if manual {
                        self.onUpdateCheckFeedback?(
                            "arrow.down.circle.fill",
                            L10n.t("发现新版本 v\(update.displayVersion)", "Update available: v\(update.displayVersion)")
                        )
                    }
                } else {
                    self.availableUpdate = nil
                    self.updateCheckStatus = .upToDate(Date())
                    if manual {
                        self.onUpdateCheckFeedback?(
                            "checkmark.circle.fill",
                            L10n.t("已是最新版本（v\(currentVersion)）", "Up to date (v\(currentVersion))")
                        )
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateCheckStatus = .failed(
                    L10n.isEnglish ? "Couldn’t reach the update server" : error.localizedDescription
                )
                self.recordDiagnosticEvent(category: "update", detail: "Check failed: \(error.localizedDescription)")
                if manual {
                    self.onUpdateCheckFeedback?(
                        "exclamationmark.triangle.fill",
                        L10n.t("检查更新失败，请检查网络后重试", "Update check failed")
                    )
                }
            }
        }
    }

    public func openAvailableUpdateDownload() {
        guard let url = availableUpdate?.downloadURL ?? availableUpdate?.releasePageURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func setHotkeysSuspended(_ suspended: Bool) {
        guard suspended != isHotkeysSuspended else { return }
        isHotkeysSuspended = suspended
        if suspended {
            onRadialCancelPendingSession?()
            hotkeyManager.unregisterAll()
        } else {
            applyHotkeys()
        }
    }

    private func applyHotkeys() {
        guard isAccessibilityTrusted, !isHotkeysSuspended else { return }
        hotkeyManager.configure(
            toggleShortcut: settings.effectiveToggleShortcut,
            cursorIslandShortcut: settings.effectiveCursorIslandShortcut,
            moveScreenShortcut: settings.effectiveMoveScreenShortcut,
            radialShortcut: settings.activeRadialKeyboardShortcut,
            splitRingShortcut: settings.activeSplitRingShortcut,
            numberModifiers: settings.effectiveNumberSwitchModifiers
        ) { [weak self] action in
            Task { @MainActor in
                guard let self = self, !self.isGlobalInterceptionPaused else { return }
                switch action {
                case .toggleStage:
                    self.onRadialCancelPendingSession?()
                    if self.settings.dockShape == .radialOnly {
                        self.isStageHidden = false
                        self.setDockShape(.dynamicIsland)
                    } else {
                        self.toggleStageVisibility()
                    }
                case .cursorIslandToggle:
                    self.onRadialCancelPendingSession?()
                    let mods = NSEvent.modifierFlags.intersection([.control, .option, .shift, .command])
                    self.onCursorIslandSummonRequested?(mods.isEmpty ? nil : mods)
                case .moveToNextScreen:
                    self.onRadialCancelPendingSession?()
                    self.moveStageToNextScreen()
                case .radialTriggerPressed:
                    self.onRadialKeyboardTriggerPressed?()
                case .radialTriggerReleased:
                    self.onRadialKeyboardTriggerReleased?()
                case .splitRingPressed:
                    self.onSplitRingHotkeyPressed?()
                case .splitRingReleased:
                    self.onSplitRingHotkeyReleased?()
                case .switchToSlot(let idx):
                    self.onRadialCancelPendingSession?()
                    self.switchToSlot(idx)
                }
            }
        }
        unavailableShortcuts = hotkeyManager.unavailable
    }

    nonisolated public static func shouldRunPeriodicRuntimePolling(
        dockShape: DockShapeMode,
        isStageHidden: Bool,
        isCursorIslandVisible: Bool,
        isDisplayAsleep: Bool
    ) -> Bool {
        guard !isDisplayAsleep else { return false }
        let edgeActive = (dockShape != .radialOnly) && !isStageHidden
        return edgeActive || isCursorIslandVisible
    }

    nonisolated public static func shouldAttachEdgeIslandMouseMonitors(
        dockShape: DockShapeMode,
        isStageHidden: Bool,
        isDisplayAsleep: Bool
    ) -> Bool {
        !isDisplayAsleep && (dockShape != .radialOnly) && !isStageHidden
    }

    public func refreshSecureEventInputStatus() {
        let active = IsSecureEventInputEnabled()
        if active != isSecureEventInputActive {
            isSecureEventInputActive = active
            if active {
                recordDiagnosticEvent(category: "secure_input", detail: "macOS Secure Event Input active")
            }
        }
    }

    private func updatePollingAndMonitorState() {
        let wantMonitors = Self.shouldAttachEdgeIslandMouseMonitors(
            dockShape: settings.dockShape,
            isStageHidden: isStageHidden,
            isDisplayAsleep: isDisplayAsleep
        )
        onEdgeIslandMonitorActiveShouldChange?(isAccessibilityTrusted && wantMonitors)

        let wantTimer = Self.shouldRunPeriodicRuntimePolling(
            dockShape: settings.dockShape,
            isStageHidden: isStageHidden,
            isCursorIslandVisible: isCursorIslandVisible,
            isDisplayAsleep: isDisplayAsleep
        )
        if wantTimer {
            if statusTimer == nil {
                let timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.refreshRuntimeInfo()
                    }
                }
                timer.tolerance = 0.6
                statusTimer = timer
            }
        } else {
            statusTimer?.invalidate()
            statusTimer = nil
        }
    }

    public func saveImmediately() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let config = buildPersistedConfig()
        persistence.save(config)
    }

    private func buildPersistedConfig() -> PersistedStageConfig {
        PersistedStageConfig(
            apps: apps,
            ringAppOrder: ringAppOrder,
            pinnedScreenID: pinnedScreenID,
            customDockOriginQuartz: customDockOriginQuartz.map { CodablePoint($0) },
            lastActiveBundleID: activeBundleID,
            settings: settings,
            appUsageCounts: appUsageCounts,
            appLastUsedTimestamps: appLastUsedTimestamps
        )
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.persistence.save(self.buildPersistedConfig())
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }
}
