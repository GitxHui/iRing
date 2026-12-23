import iRingCore
import AppKit
import Combine
import SwiftUI

// MARK: - Audio & Haptic Engine

@MainActor
private final class CursorIslandAudioFeedback {
    static let shared = CursorIslandAudioFeedback()

    private var lastHoverTickUptime: TimeInterval = 0

    private init() {}

    func playSummon(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            IslandSound.play(path: "/System/Library/Sounds/Pop.aiff", volume: 0.18, holdDuration: 0.45)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playHoverTick(soundEnabled: Bool, hapticsEnabled: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastHoverTickUptime >= 0.04 else { return }
        lastHoverTickUptime = now
        if soundEnabled {
            IslandSound.play(path: "/System/Library/Sounds/Tink.aiff", volume: 0.06, holdDuration: 0.25)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playCommit(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            IslandSound.play(path: "/System/Library/Sounds/Glass.aiff", volume: 0.20, holdDuration: 0.70)
        }
        performHaptic(.generic, enabled: hapticsEnabled)
    }

    func playQuickQuit(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            let dockPoofPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif"
            if FileManager.default.fileExists(atPath: dockPoofPath) {
                IslandSound.play(path: dockPoofPath, volume: 0.65, holdDuration: 1.0)
            } else {
                IslandSound.play(path: "/System/Library/Sounds/Blow.aiff", volume: 0.35, holdDuration: 0.8)
            }
        }
        if hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
    }

    func playDismiss(hapticsEnabled: Bool) {
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: - Observable State & Floating Panel

@MainActor
final class CursorIslandState: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var appearProgress: CGFloat = 0
    @Published var arrivalSweepActive: Bool = false
    @Published var arrivalSweepStartDate: Date = .distantPast
    @Published var anchorRatioX: CGFloat = 0.5
    @Published var hoveredBundleID: String? = nil
    @Published var keyboardSelectedBundleID: String? = nil
    @Published var capsuleSize: CGSize = CGSize(width: 320, height: 68)
    @Published var topHeadroom: CGFloat = 28
    @Published var capsuleTopInset: CGFloat = 8
    @Published var capsuleBottomInset: CGFloat = 7
    @Published var holdModeActive: Bool = false
    @Published var quickQuitFlashBundleID: String? = nil
}

private final class CursorIslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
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
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.animationBehavior = .none
    }
}

// MARK: - Controller

@MainActor
public final class CursorIslandController: NSObject {
    private let coordinator: StageCoordinator
    private let interactionState = DockInteractionState()
    private let dragController: IslandDragSplitController
    private let windowStrip: IslandWindowStripController
    private let state = CursorIslandState()
    private let panel: CursorIslandPanel

    private let onOpenAddApp: () -> Void
    private let onOpenSettings: () -> Void

    private var capsuleFrameAppKit: CGRect = .zero
    private var panelFrameAppKit: CGRect = .zero
    private var currentScreenVisibleAppKit: CGRect = .zero
    private var openUptime: TimeInterval = 0
    private var lastToggleUptime: TimeInterval = 0
    private var openMouseAppKit: CGPoint = .zero
    private var summonAnchorAppKit: CGPoint = .zero
    private var activeHoldModifier: NSEvent.ModifierFlags? = nil
    private var hasUserAimed: Bool = false
    private var isMenuTracking: Bool = false
    private var dismissGeneration: UInt64 = 0
    private var sweepEndWork: DispatchWorkItem?
    private var onboardingCursorShowcasePanel: NSPanel?
    private var onboardingCursorShowcaseDelayWork: DispatchWorkItem?
    private var onboardingCursorShowcaseEndWork: DispatchWorkItem?
    private var lastWheelSwitchUptime: TimeInterval = 0
    private var wheelSwitchAccumulator: CGFloat = 0

    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var scrollMonitor: Any?
    nonisolated(unsafe) private var menuObservers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []

    public init(
        coordinator: StageCoordinator,
        onOpenAddApp: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.dragController = IslandDragSplitController(coordinator: coordinator, interactionState: interactionState)
        self.windowStrip = IslandWindowStripController(coordinator: coordinator)
        self.onOpenAddApp = onOpenAddApp
        self.onOpenSettings = onOpenSettings
        self.panel = CursorIslandPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 112))
        super.init()

        setupDragController()
        setupWindowStripController()
        setupContent()
        setupMenuObservers()
        setupLiveAppsObservers()
    }

    deinit {
        removeSessionMonitors()
        for token in menuObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func setupDragController() {
        dragController.onCommitAction = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .split:
                self.dismiss(animated: true, committed: true)
            case .unpin, .quit:
                self.relayoutIfVisible()
            case .none:
                break
            }
        }
        dragController.onDragFinished = { [weak self] in
            guard let self else { return }
            self.windowStrip.finishCardDragAndHide()
            guard self.coordinator.isCursorIslandVisible else { return }
            self.updateHoverFromCurrentPointer(mouseAppKit: NSEvent.mouseLocation)
        }
    }

    private func setupWindowStripController() {
        windowStrip.onFocusWindow = { [weak self] app, win, ax in
            guard let self else { return }
            CursorIslandAudioFeedback.shared.playCommit(
                soundEnabled: self.coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: self.coordinator.settings.radialHapticsEnabled
            )
            self.dismiss(animated: true, committed: true)
            if self.fillOpenSide(bundleID: app.bundleIdentifier, pid: win.pid, window: ax) { return }
            self.coordinator.focusSpecificWindow(
                bundleID: app.bundleIdentifier,
                pid: win.pid,
                window: ax,
                fallbackFrameQuartz: win.frameQuartz
            )
        }
        windowStrip.onCloseWindow = { [weak self] app, win, ax in
            guard let self else { return }
            CursorIslandAudioFeedback.shared.playQuickQuit(
                soundEnabled: self.coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: self.coordinator.settings.radialHapticsEnabled
            )
            self.coordinator.closeSpecificWindow(
                bundleID: app.bundleIdentifier,
                pid: win.pid,
                window: ax,
                fallbackFrameQuartz: win.frameQuartz
            )
        }
        windowStrip.onBeginWindowDrag = { [weak self] app, win, ax, mouseAppKit in
            guard let self else { return }
            if self.coordinator.onboardingCursorIslandShowcaseActive {
                self.coordinator.stopCursorIslandOnboardingShowcase()
            }
            let edge: DockEdgePosition = (self.capsuleFrameAppKit.midY > self.currentScreenVisibleAppKit.midY) ? .bottom : .top
            self.activeHoldModifier = nil
            self.state.holdModeActive = false
            let target = IslandDragTargetWindow(
                pid: win.pid,
                axWindow: ax,
                fallbackFrameQuartz: win.frameQuartz.isEmpty ? nil : win.frameQuartz,
                title: win.displayTitle
            )
            self.dragController.beginDrag(
                item: app,
                startMouseAppKit: mouseAppKit,
                islandFrameAppKit: self.capsuleFrameAppKit,
                panelFrameAppKit: self.panel.frame,
                islandEdge: edge,
                targetWindow: target
            )
        }
        windowStrip.onUpdateWindowDrag = { [weak self] mouseAppKit in
            guard let self else { return }
            self.dragController.updateDrag(
                mouseAppKit: mouseAppKit,
                islandFrameAppKit: self.capsuleFrameAppKit,
                panelFrameAppKit: self.panel.frame
            )
        }
        windowStrip.onEndWindowDrag = { [weak self] mouseAppKit in
            self?.dragController.endDrag(mouseAppKit: mouseAppKit)
        }
        windowStrip.onHoverTick = { [weak self] in
            guard let self else { return }
            if self.hasUserAimed || self.state.holdModeActive {
                CursorIslandAudioFeedback.shared.playHoverTick(
                    soundEnabled: self.coordinator.settings.cursorIslandSoundEffects,
                    hapticsEnabled: self.coordinator.settings.radialHapticsEnabled
                )
            }
        }
    }

    private func setupMenuObservers() {
        let nc = NotificationCenter.default
        menuObservers.append(
            nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isMenuTracking = true
                }
            }
        )
        menuObservers.append(
            nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isMenuTracking = false
                }
            }
        )
    }

    private func setupLiveAppsObservers() {
        coordinator.$apps
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.relayoutIfVisible()
            }
            .store(in: &cancellables)

        coordinator.$runningRegularApps
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.relayoutIfVisible()
            }
            .store(in: &cancellables)
    }

    private func setupContent() {
        let rootView = CursorIslandView(
            coordinator: coordinator,
            state: state,
            interactionState: interactionState,
            currentPanelFrameAppKit: { [weak self] in self?.panel.frame ?? .zero },
            onSelectApp: { [weak self] item, isCmd, isOpt, sourceRect in
                guard let self else { return }
                if !isCmd, !isOpt,
                   let selectedWin = self.windowStrip.activeHighlightedWindow(),
                   selectedWin.item.bundleID == item.bundleIdentifier {
                    CursorIslandAudioFeedback.shared.playCommit(
                        soundEnabled: self.coordinator.settings.cursorIslandSoundEffects,
                        hapticsEnabled: self.coordinator.settings.radialHapticsEnabled
                    )
                    self.dismiss(animated: true, committed: true)
                    if self.fillOpenSide(bundleID: item.bundleIdentifier, pid: selectedWin.item.pid, window: selectedWin.axElement) { return }
                    self.coordinator.focusSpecificWindow(
                        bundleID: item.bundleIdentifier,
                        pid: selectedWin.item.pid,
                        window: selectedWin.axElement,
                        fallbackFrameQuartz: selectedWin.item.frameQuartz
                    )
                    return
                }
                CursorIslandAudioFeedback.shared.playCommit(
                    soundEnabled: self.coordinator.settings.cursorIslandSoundEffects,
                    hapticsEnabled: self.coordinator.settings.radialHapticsEnabled
                )
                if !isCmd, !isOpt, self.fillOpenSide(bundleID: item.bundleIdentifier) {
                    self.dismiss(animated: true, committed: true)
                    return
                }
                self.coordinator.handleIconClick(
                    bundleID: item.bundleIdentifier,
                    isCommandPressed: isCmd,
                    isOptionPressed: isOpt,
                    sourceIconRectAppKit: sourceRect
                )
                self.dismiss(animated: true, committed: true)
            },
            onOpenAddApp: { [weak self] in
                guard let self else { return }
                self.dismiss(animated: false, committed: true)
                self.onOpenAddApp()
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.dismiss(animated: false, committed: true)
                self.onOpenSettings()
            },
            onBeginIconDrag: { [weak self] item, mouseAppKit in
                guard let self else { return }
                if self.coordinator.onboardingCursorIslandShowcaseActive {
                    self.coordinator.stopCursorIslandOnboardingShowcase()
                }
                let edge: DockEdgePosition = (self.capsuleFrameAppKit.midY > self.currentScreenVisibleAppKit.midY) ? .bottom : .top
                self.activeHoldModifier = nil
                self.state.holdModeActive = false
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
                self.dragController.beginDrag(
                    item: item,
                    startMouseAppKit: mouseAppKit,
                    islandFrameAppKit: self.capsuleFrameAppKit,
                    panelFrameAppKit: self.panel.frame,
                    islandEdge: edge,
                    targetWindow: targetWindow
                )
            },
            onUpdateIconDrag: { [weak self] mouseAppKit in
                guard let self else { return }
                self.dragController.updateDrag(
                    mouseAppKit: mouseAppKit,
                    islandFrameAppKit: self.capsuleFrameAppKit,
                    panelFrameAppKit: self.panel.frame
                )
            },
            onEndIconDrag: { [weak self] mouseAppKit in
                self?.dragController.endDrag(mouseAppKit: mouseAppKit)
            },
            onDismissRequested: { [weak self] in
                self?.dismiss(animated: true, committed: false)
            },
            onCellCentersUpdated: { [weak self] in
                guard let self,
                      self.coordinator.isCursorIslandVisible,
                      !self.interactionState.isDraggingAppIcon
                else { return }
                self.updateHoverFromCurrentPointer(mouseAppKit: NSEvent.mouseLocation)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = panel.contentRect(forFrameRect: panel.frame)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.shadowOpacity = 0
        panel.contentView = hosting
    }

    // MARK: - Summon & Dismiss

    func containsDragSource(_ point: CGPoint) -> Bool {
        coordinator.isCursorIslandVisible && (panel.frame.contains(point) || windowStrip.containsPanelPoint(point))
    }

    // The existing passive tap sees motion before AppKit delivers coalesced drags.
    // Read the live point in both paths so a queued event cannot rewind the icon.
    func updateSplitDragIfNeeded() {
        guard interactionState.isDraggingAppIcon else { return }
        let point = NSEvent.mouseLocation
        guard dragController.canTrackSplit(at: point, islandFrame: capsuleFrameAppKit) else { return }
        dragController.updateDrag(mouseAppKit: point, islandFrameAppKit: capsuleFrameAppKit, panelFrameAppKit: panel.frame)
    }

    public func toggleOrSummon(holdModifier: NSEvent.ModifierFlags?) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleUptime >= 0.12 else { return }
        lastToggleUptime = now
        if coordinator.isCursorIslandVisible {
            dismiss(animated: true, committed: false)
            return
        }
        summon(holdModifier: holdModifier)
    }

    /// The empty side of a split that the next pick should fill.
    private var openSide: (frameQuartz: CGRect, screenID: String, besideBundleID: String?)? {
        didSet {
            windowStrip.isPickingForSplit = openSide != nil
            if openSide == nil { windowStrip.placedSplitWindow = nil }
        }
    }

    /// Opens in the middle of the empty side of a split; whatever is picked goes there.
    public func summonToFill(frameQuartz: CGRect, screenID: String, besideBundleID: String?) {
        let center = CGPoint(x: frameQuartz.midX, y: DisplayGeometry.primaryScreenHeight() - frameQuartz.midY)
        summon(anchorAppKit: center)
        guard coordinator.isCursorIslandVisible else { return }
        openSide = (frameQuartz, screenID, besideBundleID)
        windowStrip.placedSplitWindow = AXWindowController.placedSplitWindow(beside: frameQuartz, bundleID: besideBundleID)
    }

    /// Sends a committed pick to the empty side, if the Dock was opened for one.
    private func fillOpenSide(bundleID: String, pid: pid_t? = nil, window: AXUIElement? = nil) -> Bool {
        guard let side = openSide else { return false }
        openSide = nil
        coordinator.fillOpenSide(
            side.frameQuartz,
            screenID: side.screenID,
            besideBundleID: side.besideBundleID,
            bundleID: bundleID,
            pid: pid,
            window: window
        )
        return true
    }

    public func summon(holdModifier: NSEvent.ModifierFlags? = nil, anchorAppKit: CGPoint? = nil) {
        openSide = nil
        coordinator.onRadialCancelPendingSession?()
        coordinator.onSnapOverlaysDismissRequested?()
        dismissGeneration &+= 1
        // Show what is running now, not what was running at the last system notification.
        coordinator.refreshRuntimeInfo()

        let mouseAppKit = NSEvent.mouseLocation
        let anchor = anchorAppKit ?? mouseAppKit
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: anchor.x, y: primaryH - anchor.y)
        let screens = DisplayGeometry.allScreens()
        guard let scr = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens)
            ?? coordinator.resolvedScreen()
            ?? screens.first
        else { return }

        currentScreenVisibleAppKit = scr.visibleFrameAppKit
        summonAnchorAppKit = anchor
        let layout = computeLayout(anchorAppKit: anchor, on: scr)
        capsuleFrameAppKit = layout.capsule
        panelFrameAppKit = layout.panel

        openUptime = ProcessInfo.processInfo.systemUptime
        openMouseAppKit = mouseAppKit
        let cleanedHold = holdModifier?.intersection([.control, .option, .shift, .command]) ?? []
        activeHoldModifier = cleanedHold.isEmpty ? nil : cleanedHold
        hasUserAimed = false

        state.anchorRatioX = layout.anchorRatioX
        state.capsuleSize = layout.capsule.size
        state.topHeadroom = layout.topHeadroom
        state.capsuleTopInset = layout.topInset
        state.capsuleBottomInset = layout.bottomInset
        state.holdModeActive = (activeHoldModifier != nil)
        state.hoveredBundleID = nil
        state.keyboardSelectedBundleID = nil
        state.quickQuitFlashBundleID = nil

        panel.setFrame(layout.panel, display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: layout.panel.size)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        coordinator.isCursorIslandVisible = true
        coordinator.onboardingCursorIslandSummonCount &+= 1
        state.isVisible = true
        state.arrivalSweepStartDate = Date()
        state.arrivalSweepActive = !(coordinator.settings.isCleanModePreset || coordinator.settings.islandAnimationSpeed.isInstant || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

        sweepEndWork?.cancel()
        if state.arrivalSweepActive {
            let work = DispatchWorkItem { [weak self] in
                self?.state.arrivalSweepActive = false
            }
            sweepEndWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        let speed = coordinator.settings.islandAnimationSpeed
        let instant = speed.isInstant || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if instant {
            state.appearProgress = 1.0
        } else {
            state.appearProgress = 0.0
            withAnimation(.spring(response: max(0.13, 0.20 * speed.springScale), dampingFraction: 0.94)) {
                state.appearProgress = 1.0
            }
        }

        let currentGen = dismissGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self,
                  self.dismissGeneration == currentGen,
                  self.coordinator.isCursorIslandVisible
            else { return }
            self.coordinator.refreshAccessibilityTrust()
            guard self.coordinator.isAccessibilityTrusted else { return }
            let targets: [(bundleID: String, pid: pid_t)] = self.coordinator.cursorIslandDisplayedApps.compactMap { app in
                guard let info = self.coordinator.runtimeInfo[app.bundleIdentifier],
                      info.isRunning,
                      let pid = info.pid
                else { return nil }
                return (app.bundleIdentifier, pid)
            }
            guard !targets.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var counts: [String: Int] = [:]
                for entry in targets {
                    counts[entry.bundleID] = AXWindowController.standardWindowCountViaAX(
                        for: entry.pid,
                        bundleID: entry.bundleID
                    )
                }
                DispatchQueue.main.async {
                    guard let self,
                          self.dismissGeneration == currentGen,
                          self.coordinator.isCursorIslandVisible
                    else { return }
                    for (bid, cnt) in counts {
                        self.coordinator.updateCachedWindowCount(bundleID: bid, count: cnt)
                    }
                }
            }
        }

        CursorIslandAudioFeedback.shared.playSummon(
            soundEnabled: coordinator.settings.cursorIslandSoundEffects,
            hapticsEnabled: coordinator.settings.radialHapticsEnabled
        )

        installSessionMonitors()
        if let holdMod = activeHoldModifier,
           NSEvent.modifierFlags.intersection(holdMod).isEmpty {
            activeHoldModifier = nil
            state.holdModeActive = false
        }
        updateHoverFromCurrentPointer(mouseAppKit: mouseAppKit)
    }

    public func dismiss(animated: Bool, committed: Bool = false) {
        dismissOnboardingCursorIslandShowcaseOverlay()
        if coordinator.onboardingCursorIslandShowcaseActive {
            coordinator.stopCursorIslandOnboardingShowcase()
        }
        guard coordinator.isCursorIslandVisible || state.isVisible else { return }
        let wasActive = coordinator.isCursorIslandVisible
        dismissGeneration &+= 1
        let gen = dismissGeneration
        if !committed { openSide = nil }

        removeSessionMonitors()
        sweepEndWork?.cancel()
        sweepEndWork = nil
        windowStrip.hide(animated: animated, force: true)
        dragController.cancelDrag()

        coordinator.isCursorIslandVisible = false
        activeHoldModifier = nil
        state.holdModeActive = false
        interactionState.pointerInPanel = nil
        state.hoveredBundleID = nil
        state.keyboardSelectedBundleID = nil
        state.arrivalSweepActive = false

        if !committed && wasActive {
            CursorIslandAudioFeedback.shared.playDismiss(hapticsEnabled: coordinator.settings.radialHapticsEnabled)
        }

        let speed = coordinator.settings.islandAnimationSpeed
        let shouldAnimate = animated && !speed.isInstant && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate {
            let fadeDuration = max(0.08, 0.12 * speed.springScale)
            withAnimation(.easeOut(duration: fadeDuration)) {
                state.appearProgress = 0.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeDuration + 0.02) { [weak self] in
                guard let self, self.dismissGeneration == gen, !self.coordinator.isCursorIslandVisible else { return }
                self.state.isVisible = false
                self.panel.orderOut(nil)
            }
        } else {
            state.appearProgress = 0.0
            state.isVisible = false
            panel.orderOut(nil)
        }
    }

    private func relayoutIfVisible() {
        guard coordinator.isCursorIslandVisible else { return }
        windowStrip.hide(animated: false)
        let validIDs = Set(coordinator.cursorIslandDisplayedApps.map(\.bundleIdentifier))
        if let hovered = state.hoveredBundleID, !validIDs.contains(hovered) {
            state.hoveredBundleID = nil
        }
        if let selected = state.keyboardSelectedBundleID, !validIDs.contains(selected) {
            state.keyboardSelectedBundleID = nil
        }
        let screens = DisplayGeometry.allScreens()
        let fallbackAnchor = CGPoint(x: capsuleFrameAppKit.midX, y: capsuleFrameAppKit.midY)
        let anchor = (summonAnchorAppKit == .zero) ? fallbackAnchor : summonAnchorAppKit
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let anchorQuartz = CGPoint(x: anchor.x, y: primaryH - anchor.y)
        guard let scr = DisplayGeometry.screen(containingQuartzPoint: anchorQuartz, screens: screens)
            ?? coordinator.resolvedScreen()
            ?? screens.first
        else { return }

        currentScreenVisibleAppKit = scr.visibleFrameAppKit
        let layout = computeLayout(anchorAppKit: anchor, on: scr)
        capsuleFrameAppKit = layout.capsule
        panelFrameAppKit = layout.panel

        let anim: Animation? = coordinator.settings.islandAnimationSpeed.isInstant
            ? nil
            : .spring(response: 0.24, dampingFraction: 0.80)
        withAnimation(anim) {
            state.capsuleSize = layout.capsule.size
            state.topHeadroom = layout.topHeadroom
            state.capsuleTopInset = layout.topInset
            state.capsuleBottomInset = layout.bottomInset
            state.anchorRatioX = layout.anchorRatioX
        }
        panel.setFrame(layout.panel, display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: layout.panel.size)
        if !interactionState.isDraggingAppIcon {
            updateHoverFromCurrentPointer(mouseAppKit: NSEvent.mouseLocation)
        }
    }

    fileprivate static func partitionZoneGroups(
        _ groups: [IslandZoneGroup],
        layoutStyle: FloatingIslandLayoutStyle = .dualRow
    ) -> (
        runningGroups: [IslandZoneGroup],
        runningApps: [StageAppItem],
        stoppedApps: [StageAppItem],
        isDualRow: Bool
    ) {
        let runningGroups = groups.filter { $0.zone != .pinnedStopped }
        let runningApps = runningGroups.flatMap(\.apps)
        let stoppedApps = groups.filter { $0.zone == .pinnedStopped }.flatMap(\.apps)
        let isDualRow = (layoutStyle == .dualRow) && !runningApps.isEmpty && !stoppedApps.isEmpty
        return (runningGroups, runningApps, stoppedApps, isDualRow)
    }

    private func computeLayout(
        anchorAppKit: CGPoint,
        on screen: DisplayGeometry.ScreenInfo
    ) -> (panel: CGRect, capsule: CGRect, anchorRatioX: CGFloat, topHeadroom: CGFloat, topInset: CGFloat, bottomInset: CGFloat) {
        let iconSz = CGFloat(coordinator.settings.iconSize)
        let pillW = iconSz + 4
        let pillH = iconSz + 4
        let iconSpacing = max(2, round(iconSz * 0.05))
        let hPad = max(12, round(iconSz * 0.26))
        let groups = coordinator.cursorIslandZoneGroups
        let partitioned = Self.partitionZoneGroups(groups, layoutStyle: coordinator.settings.floatingIslandLayoutStyle)
        let magHorizBuffer: CGFloat = (coordinator.settings.magnificationScale > 1.01)
            ? round(iconSz * (CGFloat(coordinator.settings.magnificationScale) - 1.0) * 1.2)
            : 0
        let showDot = coordinator.settings.indicatorStyle != .hidden
        let dotFootprint: CGFloat = showDot ? max(4, CGFloat(coordinator.settings.effectiveIndicatorSize)) : 0
        let dotSpacing: CGFloat = showDot ? DisplayGeometry.horizontalIndicatorGap : 0
        let topInset = DisplayGeometry.horizontalIslandEdgeInset(for: coordinator.settings)
        let bottomInset = showDot ? DisplayGeometry.islandIndicatorOuterPadding : topInset
        let topHeadroom = DisplayGeometry.magnificationOverflow(settings: coordinator.settings) + 4

        let contentW: CGFloat
        let capsuleH: CGFloat
        let effectiveAnchor: CGPoint

        if partitioned.isDualRow {
            let topSepCount = max(0, partitioned.runningGroups.count - 1)
            let topSepWidth: CGFloat = CGFloat(topSepCount) * 9
            let topRowW = CGFloat(partitioned.runningApps.count + 1) * (pillW + iconSpacing) - iconSpacing + topSepWidth

            let stoppedIconSz = min(38, max(26, round(iconSz * 0.76)))
            let botPillW = stoppedIconSz + 4
            let botPillH = stoppedIconSz + 4
            let botSpacing = max(2, round(stoppedIconSz * 0.05))
            let botRowW = CGFloat(partitioned.stoppedApps.count) * (botPillW + botSpacing) - botSpacing

            contentW = hPad * 2 + max(topRowW, botRowW) + magHorizBuffer
            let topRowH = pillH + dotFootprint + dotSpacing
            let dividerBlockH: CGFloat = 11
            let botRowH = botPillH + 4
            capsuleH = topInset + topRowH + dividerBlockH + botRowH + bottomInset
            // Keep the primary running-apps row aligned to the summon cursor while the secondary Dock row expands underneath.
            effectiveAnchor = CGPoint(x: anchorAppKit.x, y: anchorAppKit.y - (dividerBlockH + botRowH) * 0.5)
        } else {
            let separatorCount = max(0, groups.count - 1)
            let isEmptyApps = coordinator.cursorIslandDisplayedApps.isEmpty
            let totalItems = max(1, coordinator.cursorIslandDisplayedApps.count)
            let sepWidth: CGFloat = CGFloat(separatorCount) * 9
            let baseTrayW: CGFloat = isEmptyApps
                ? (max(pillW, 112) + 1 * (pillW + iconSpacing))
                : (CGFloat(totalItems + 1) * (pillW + iconSpacing) - iconSpacing + sepWidth)
            contentW = hPad * 2 + baseTrayW + magHorizBuffer
            capsuleH = topInset + pillH + dotFootprint + dotSpacing + bottomInset
            effectiveAnchor = anchorAppKit
        }

        let geom = DisplayGeometry.cursorIslandFrameAppKit(
            anchorAppKit: effectiveAnchor,
            islandSize: CGSize(width: contentW, height: capsuleH),
            topHeadroom: topHeadroom,
            screen: screen
        )
        return (geom.panel, geom.capsule, geom.anchorRatioX, topHeadroom, topInset, bottomInset)
    }

    // MARK: - Pointer, Hover, Hold-Release & Keyboard Handling

    private func installSessionMonitors() {
        removeSessionMonitors()
        let localMask: NSEvent.EventTypeMask = [.mouseMoved, .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .mouseMoved:
                self.handlePointerMoved(mouseAppKit: NSEvent.mouseLocation)
                return event
            case .flagsChanged:
                self.handleFlagsChanged(flags: event.modifierFlags)
                return event
            case .keyDown:
                if self.handleKeyEvent(keyCode: Int(event.keyCode), flags: event.modifierFlags) {
                    return nil
                }
                return event
            case .leftMouseDown, .rightMouseDown:
                let loc = NSEvent.mouseLocation
                if !self.interactionState.isDraggingAppIcon
                    && !self.isMenuTracking
                    && RunLoop.current.currentMode != .eventTracking
                    && !self.panel.frame.contains(loc)
                    && !self.windowStrip.containsPanelPoint(loc) {
                    self.dismiss(animated: true, committed: false)
                }
                return event
            default:
                return event
            }
        }

        let globalMask: NSEvent.EventTypeMask = [.mouseMoved, .flagsChanged, .leftMouseDown, .rightMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalMask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.coordinator.isCursorIslandVisible else { return }
                switch event.type {
                case .mouseMoved:
                    self.handlePointerMoved(mouseAppKit: NSEvent.mouseLocation)
                case .flagsChanged:
                    self.handleFlagsChanged(flags: event.modifierFlags)
                case .leftMouseDown, .rightMouseDown:
                    let loc = NSEvent.mouseLocation
                    if !self.interactionState.isDraggingAppIcon
                        && !self.isMenuTracking
                        && RunLoop.current.currentMode != .eventTracking
                        && !self.panel.frame.contains(loc)
                        && !self.windowStrip.containsPanelPoint(loc) {
                        self.dismiss(animated: true, committed: false)
                    }
                default:
                    break
                }
            }
        }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheel(event)
        }
    }

    nonisolated private func removeSessionMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }

    private func handlePointerMoved(mouseAppKit: CGPoint) {
        guard coordinator.isCursorIslandVisible else { return }
        if !hasUserAimed && hypot(mouseAppKit.x - openMouseAppKit.x, mouseAppKit.y - openMouseAppKit.y) >= 8.0 {
            hasUserAimed = true
        }
        updateHoverFromCurrentPointer(mouseAppKit: mouseAppKit)
    }

    private func anchorIconRectAppKit(for bundleID: String, isStoppedRow: Bool) -> CGRect {
        let pFrame = panel.frame
        let iconSz = CGFloat(coordinator.settings.iconSize)
        let pill = (isStoppedRow ? min(38, max(26, round(iconSz * 0.76))) : iconSz) + 4
        if let center = interactionState.cellCentersInPanel[bundleID], pFrame.width > 1 {
            let cx = pFrame.minX + center.x
            let cy = pFrame.maxY - center.y
            return CGRect(x: cx - pill * 0.5, y: cy - pill * 0.5, width: pill, height: pill)
        }
        return CGRect(x: capsuleFrameAppKit.midX - pill * 0.5, y: capsuleFrameAppKit.midY - pill * 0.5, width: pill, height: pill)
    }

    private func updateHoverFromCurrentPointer(mouseAppKit: CGPoint) {
        if !interactionState.isDraggingAppIcon && windowStrip.containsVisualPoint(mouseAppKit) {
            interactionState.pointerInPanel = nil
            if let stripAppID = windowStrip.activeBundleID, state.hoveredBundleID != stripAppID {
                state.hoveredBundleID = stripAppID
            }
            windowStrip.handlePointerMoved(mouseAppKit: mouseAppKit)
            return
        }

        let pFrame = panel.frame
        let inHitBand = capsuleFrameAppKit.insetBy(dx: -8, dy: -10).contains(mouseAppKit)
        if inHitBand && !interactionState.isDraggingAppIcon {
            let local = CGPoint(x: mouseAppKit.x - pFrame.minX, y: pFrame.maxY - mouseAppKit.y)
            interactionState.pointerInPanel = local
        } else {
            interactionState.pointerInPanel = nil
        }

        if !interactionState.isDraggingAppIcon && !inHitBand && windowStrip.isInSafeCorridor(mouseAppKit) {
            if let stripAppID = windowStrip.activeBundleID, state.hoveredBundleID != stripAppID {
                state.hoveredBundleID = stripAppID
            }
            return
        }

        guard inHitBand, !interactionState.isDraggingAppIcon else {
            if state.hoveredBundleID != nil {
                state.hoveredBundleID = nil
            }
            windowStrip.scheduleHide()
            return
        }

        let localX = mouseAppKit.x - pFrame.minX
        let localY = pFrame.maxY - mouseAppKit.y
        let iconSz = CGFloat(coordinator.settings.iconSize)
        let topPillW = iconSz + 4
        let botPillW = min(38, max(26, round(iconSz * 0.76))) + 4
        let partitioned = Self.partitionZoneGroups(
            coordinator.cursorIslandZoneGroups,
            layoutStyle: coordinator.settings.floatingIslandLayoutStyle
        )
        let stoppedIDs = Set(partitioned.stoppedApps.map(\.bundleIdentifier))
        let appIDs = Set(coordinator.cursorIslandDisplayedApps.map(\.bundleIdentifier))
        var bestID: String?
        var bestDist = CGFloat.greatestFiniteMagnitude

        for (bid, center) in interactionState.cellCentersInPanel where appIDs.contains(bid) {
            let cellPill = (partitioned.isDualRow && stoppedIDs.contains(bid)) ? botPillW : topPillW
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

        // Preserve open strip while cursor glides diagonally across the corridor unless settled tightly near another cell's center.
        if let stripAppID = windowStrip.activeBundleID,
           windowStrip.isVisible,
           bestID != stripAppID,
           windowStrip.isInSafeCorridor(mouseAppKit) {
            let settledOnOtherCell: Bool = {
                guard let otherID = bestID,
                      let center = interactionState.cellCentersInPanel[otherID]
                else { return false }
                let cellPill = (partitioned.isDualRow && stoppedIDs.contains(otherID)) ? botPillW : topPillW
                return hypot(localX - center.x, localY - center.y) <= cellPill * 0.34
            }()
            if !settledOnOtherCell {
                bestID = stripAppID
            }
        }

        if bestID != state.hoveredBundleID {
            state.hoveredBundleID = bestID
            if bestID != nil {
                state.keyboardSelectedBundleID = nil
                coordinator.onboardingCursorIslandHoverCount &+= 1
                if hasUserAimed || state.holdModeActive {
                    CursorIslandAudioFeedback.shared.playHoverTick(
                        soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                        hapticsEnabled: coordinator.settings.radialHapticsEnabled
                    )
                }
            }
        }

        if let hoveredID = bestID,
           let item = coordinator.cursorIslandDisplayedApps.first(where: { $0.bundleIdentifier == hoveredID }),
           coordinator.runtimeInfo[hoveredID]?.isRunning == true {
            let iconRect = anchorIconRectAppKit(
                for: hoveredID,
                isStoppedRow: partitioned.isDualRow && stoppedIDs.contains(hoveredID)
            )
            windowStrip.scheduleShowIfMultiWindow(
                for: item,
                anchorIconRectAppKit: iconRect,
                capsuleFrameAppKit: capsuleFrameAppKit,
                screenVisibleAppKit: currentScreenVisibleAppKit
            )
        } else {
            windowStrip.scheduleHide()
        }
    }

    private func handleFlagsChanged(flags: NSEvent.ModifierFlags) {
        guard coordinator.isCursorIslandVisible, let holdMod = activeHoldModifier else { return }
        guard flags.intersection(holdMod).isEmpty else { return }

        activeHoldModifier = nil
        state.holdModeActive = false
        let elapsed = ProcessInfo.processInfo.systemUptime - openUptime

        if let targetWin = windowStrip.activeHighlightedWindow() {
            CursorIslandAudioFeedback.shared.playCommit(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            dismiss(animated: true, committed: true)
            if fillOpenSide(bundleID: targetWin.item.bundleID, pid: targetWin.item.pid, window: targetWin.axElement) { return }
            coordinator.focusSpecificWindow(
                bundleID: targetWin.item.bundleID,
                pid: targetWin.item.pid,
                window: targetWin.axElement,
                fallbackFrameQuartz: targetWin.item.frameQuartz
            )
        } else if hasUserAimed, let targetID = state.hoveredBundleID {
            CursorIslandAudioFeedback.shared.playCommit(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            dismiss(animated: true, committed: true)
            if fillOpenSide(bundleID: targetID) { return }
            coordinator.switchToApp(bundleID: targetID)
        } else if hasUserAimed && state.hoveredBundleID == nil && elapsed >= 0.28 {
            dismiss(animated: true, committed: false)
        }
    }

    public func handleKeyEvent(keyCode: Int, flags: NSEvent.ModifierFlags) -> Bool {
        guard coordinator.isCursorIslandVisible else { return false }
        let stdMods = flags.intersection([.control, .option, .command])

        switch keyCode {
        case 53: // Esc
            if interactionState.isDraggingAppIcon {
                dragController.cancelDrag()
            } else if windowStrip.isKeyboardFocused {
                windowStrip.exitKeyboardFocus(hideStrip: true)
            } else {
                dismiss(animated: true, committed: false)
            }
            return true

        case _ where keyCode == coordinator.settings.quickQuitCode:
            guard stdMods.isEmpty else { return false }
            if coordinator.onboardingCursorIslandShowcaseActive {
                coordinator.stopCursorIslandOnboardingShowcase()
            }
            if let targetWin = windowStrip.activeHighlightedWindow() {
                windowStrip.closeWindow(id: targetWin.item.id)
                return true
            }
            guard let targetID = state.hoveredBundleID ?? state.keyboardSelectedBundleID,
                  coordinator.runtimeInfo[targetID]?.isRunning == true
            else { return true }
            state.quickQuitFlashBundleID = targetID
            CursorIslandAudioFeedback.shared.playQuickQuit(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            coordinator.quitApp(bundleID: targetID)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                if self?.state.quickQuitFlashBundleID == targetID {
                    self?.state.quickQuitFlashBundleID = nil
                }
            }
            return true

        case 123, 124: // Left / Right arrow selection
            let delta = (keyCode == 124) ? 1 : -1
            if windowStrip.isKeyboardFocused {
                windowStrip.stepKeyboardSelection(delta: delta)
                return true
            }
            windowStrip.hide(animated: false)
            let partitioned = Self.partitionZoneGroups(
                coordinator.cursorIslandZoneGroups,
                layoutStyle: coordinator.settings.floatingIslandLayoutStyle
            )
            let apps = partitioned.isDualRow
                ? (partitioned.runningApps + partitioned.stoppedApps)
                : coordinator.cursorIslandDisplayedApps
            guard !apps.isEmpty else { return true }
            let currentID = state.keyboardSelectedBundleID ?? state.hoveredBundleID
            let nextIdx: Int
            if let currentID, let curIdx = apps.firstIndex(where: { $0.bundleIdentifier == currentID }) {
                nextIdx = (curIdx + delta + apps.count) % apps.count
            } else {
                nextIdx = (delta > 0) ? 0 : (apps.count - 1)
            }
            let picked = apps[nextIdx].bundleIdentifier
            state.keyboardSelectedBundleID = picked
            state.hoveredBundleID = nil
            coordinator.onboardingCursorIslandHoverCount &+= 1
            CursorIslandAudioFeedback.shared.playHoverTick(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            return true

        case 125, 126: // Up enters multi-window strip; Down exits strip; falls back to dual-row navigation
            if keyCode == 126,
               !windowStrip.isKeyboardFocused,
               let targetID = state.keyboardSelectedBundleID ?? state.hoveredBundleID,
               let item = coordinator.cursorIslandDisplayedApps.first(where: { $0.bundleIdentifier == targetID }),
               coordinator.runtimeInfo[targetID]?.isRunning == true {
                let partitioned = Self.partitionZoneGroups(
                    coordinator.cursorIslandZoneGroups,
                    layoutStyle: coordinator.settings.floatingIslandLayoutStyle
                )
                let isStopped = partitioned.isDualRow && partitioned.stoppedApps.contains(where: { $0.bundleIdentifier == targetID })
                let iconRect = anchorIconRectAppKit(for: targetID, isStoppedRow: isStopped)
                if windowStrip.enterKeyboardFocus(
                    for: item,
                    anchorIconRectAppKit: iconRect,
                    capsuleFrameAppKit: capsuleFrameAppKit,
                    screenVisibleAppKit: currentScreenVisibleAppKit
                ) {
                    return true
                }
            }
            if keyCode == 125 && windowStrip.isKeyboardFocused {
                windowStrip.exitKeyboardFocus(hideStrip: true)
                return true
            }

            let partitioned = Self.partitionZoneGroups(
                coordinator.cursorIslandZoneGroups,
                layoutStyle: coordinator.settings.floatingIslandLayoutStyle
            )
            guard partitioned.isDualRow else { return false }
            let currentID = state.keyboardSelectedBundleID ?? state.hoveredBundleID
            let inStopped = currentID.map { id in partitioned.stoppedApps.contains(where: { $0.bundleIdentifier == id }) } ?? false
            let targetRow = (keyCode == 125)
                ? (inStopped ? partitioned.runningApps : partitioned.stoppedApps)
                : (inStopped ? partitioned.runningApps : partitioned.stoppedApps)
            guard let picked = targetRow.first?.bundleIdentifier else { return true }
            state.keyboardSelectedBundleID = picked
            state.hoveredBundleID = nil
            coordinator.onboardingCursorIslandHoverCount &+= 1
            CursorIslandAudioFeedback.shared.playHoverTick(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            return true

        case 36: // Return -> commit highlighted window or app
            if let targetWin = windowStrip.activeHighlightedWindow() {
                CursorIslandAudioFeedback.shared.playCommit(
                    soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                    hapticsEnabled: coordinator.settings.radialHapticsEnabled
                )
                dismiss(animated: true, committed: true)
                if fillOpenSide(bundleID: targetWin.item.bundleID, pid: targetWin.item.pid, window: targetWin.axElement) { return true }
                coordinator.focusSpecificWindow(
                    bundleID: targetWin.item.bundleID,
                    pid: targetWin.item.pid,
                    window: targetWin.axElement,
                    fallbackFrameQuartz: targetWin.item.frameQuartz
                )
                return true
            }
            guard let targetID = state.keyboardSelectedBundleID ?? state.hoveredBundleID else {
                dismiss(animated: true, committed: false)
                return true
            }
            CursorIslandAudioFeedback.shared.playCommit(
                soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                hapticsEnabled: coordinator.settings.radialHapticsEnabled
            )
            dismiss(animated: true, committed: true)
            if fillOpenSide(bundleID: targetID) { return true }
            coordinator.switchToApp(bundleID: targetID)
            return true

        default:
            return false
        }
    }

    public func handleGlobalScrollEvent(
        rawDeltaX: CGFloat,
        rawDeltaY: CGFloat,
        precise: Bool,
        isDirectionInverted: Bool,
        isMomentum: Bool,
        isBegan: Bool,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        guard coordinator.isCursorIslandVisible, !interactionState.isDraggingAppIcon else { return false }
        let mouseAppKit = NSEvent.mouseLocation

        if windowStrip.isVisible,
           windowStrip.containsVisualPoint(mouseAppKit)
            || windowStrip.isInSafeCorridor(mouseAppKit)
            || (state.hoveredBundleID != nil && state.hoveredBundleID == windowStrip.activeBundleID) {
            return windowStrip.stepSelectionByScroll(
                rawDeltaX: rawDeltaX,
                rawDeltaY: rawDeltaY,
                precise: precise,
                isDirectionInverted: isDirectionInverted,
                isMomentum: isMomentum,
                isBegan: isBegan
            )
        }

        if let hoveredID = state.hoveredBundleID,
           coordinator.runtimeInfo[hoveredID]?.isRunning == true,
           let item = coordinator.cursorIslandDisplayedApps.first(where: { $0.bundleIdentifier == hoveredID }) {
            let partitioned = Self.partitionZoneGroups(
                coordinator.cursorIslandZoneGroups,
                layoutStyle: coordinator.settings.floatingIslandLayoutStyle
            )
            let isStopped = partitioned.isDualRow && partitioned.stoppedApps.contains(where: { $0.bundleIdentifier == hoveredID })
            let iconRect = anchorIconRectAppKit(for: hoveredID, isStoppedRow: isStopped)
            if windowStrip.openImmediatelyIfMultiWindow(
                for: item,
                anchorIconRectAppKit: iconRect,
                capsuleFrameAppKit: capsuleFrameAppKit,
                screenVisibleAppKit: currentScreenVisibleAppKit
            ) {
                return windowStrip.stepSelectionByScroll(
                    rawDeltaX: rawDeltaX,
                    rawDeltaY: rawDeltaY,
                    precise: precise,
                    isDirectionInverted: isDirectionInverted,
                    isMomentum: isMomentum,
                    isBegan: isBegan
                )
            }
        }
        return false
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        if event.window === panel || event.window === windowStrip.panel {
            if handleGlobalScrollEvent(
                rawDeltaX: event.scrollingDeltaX,
                rawDeltaY: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas,
                isDirectionInverted: event.isDirectionInvertedFromDevice,
                isMomentum: !event.momentumPhase.isEmpty,
                isBegan: event.phase.contains(.began),
                flags: event.modifierFlags
            ) {
                return nil
            }
        }
        if windowStrip.isVisible && event.window === windowStrip.panel {
            return windowStrip.handleScrollWheel(event)
        }
        guard coordinator.isCursorIslandVisible, event.window === panel else { return event }

        let optionHeld = event.modifierFlags.contains(.option)
        if coordinator.settings.scrollWheelBehavior.switchesApp(optionHeld: optionHeld) {
            if !event.momentumPhase.isEmpty { return nil }
            let primaryDelta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                ? event.scrollingDeltaY
                : event.scrollingDeltaX
            let now = ProcessInfo.processInfo.systemUptime
            if event.hasPreciseScrollingDeltas {
                if event.phase.contains(.began) { wheelSwitchAccumulator = 0 }
                wheelSwitchAccumulator += primaryDelta
                guard abs(wheelSwitchAccumulator) >= 30 else { return nil }
            } else {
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

        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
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
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) { return found }
        }
        return nil
    }

    // MARK: - Onboarding Live Cursor Island Drag + Q-Quit Showcase

    private func dismissOnboardingCursorIslandShowcaseOverlay() {
        onboardingCursorShowcaseDelayWork?.cancel()
        onboardingCursorShowcaseDelayWork = nil
        onboardingCursorShowcaseEndWork?.cancel()
        onboardingCursorShowcaseEndWork = nil
        if let showcase = onboardingCursorShowcasePanel {
            showcase.alphaValue = 0
            showcase.orderOut(nil)
            showcase.contentView = nil
            showcase.close()
        }
        onboardingCursorShowcasePanel = nil
    }

    public func setOnboardingCursorIslandShowcase(active: Bool) {
        dismissOnboardingCursorIslandShowcaseOverlay()
        guard active else { return }

        if !coordinator.isCursorIslandVisible || !state.isVisible || capsuleFrameAppKit.isEmpty {
            toggleOrSummon(holdModifier: nil)
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.coordinator.onboardingCursorIslandShowcaseActive,
                  self.coordinator.isCursorIslandVisible,
                  !self.capsuleFrameAppKit.isEmpty
            else { return }
            self.renderOnboardingCursorIslandShowcaseNow()
        }
        onboardingCursorShowcaseDelayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: work)

        let hardStop = DispatchWorkItem { [weak self] in
            self?.coordinator.stopCursorIslandOnboardingShowcase()
        }
        onboardingCursorShowcaseEndWork = hardStop
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.95, execute: hardStop)
    }

    private func renderOnboardingCursorIslandShowcaseNow() {
        onboardingCursorShowcaseDelayWork = nil
        guard coordinator.onboardingCursorIslandShowcaseActive,
              !capsuleFrameAppKit.isEmpty
        else { return }

        let primaryH = DisplayGeometry.primaryScreenHeight()
        let capsuleCenterQuartz = CGPoint(x: capsuleFrameAppKit.midX, y: primaryH - capsuleFrameAppKit.midY)
        let matchedScreen: NSScreen? = {
            let screens = DisplayGeometry.allScreens()
            if let info = DisplayGeometry.screen(containingQuartzPoint: capsuleCenterQuartz, screens: screens),
               let ns = NSScreen.screens.enumerated().first(where: { idx, s in
                   let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? "screen-\(idx)"
                   return id == info.id
               })?.element {
                return ns
            }
            return panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        }()
        guard let screen = matchedScreen else { return }

        let screenFrame = screen.frame
        func toOverlay(_ appKitRect: CGRect) -> CGRect {
            CGRect(
                x: appKitRect.minX - screenFrame.minX,
                y: screenFrame.maxY - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
        }

        let capsuleRect = toOverlay(capsuleFrameAppKit)
        let visibleRect = toOverlay(screen.visibleFrame)

        // Choose whichever desktop half lies opposite the Cursor Island so the split preview never overlaps it.
        let tileRight = (capsuleRect.midX <= visibleRect.midX)
        let halfW = max(220, visibleRect.width * 0.46)
        let splitRect = CGRect(
            x: tileRight ? (visibleRect.maxX - halfW - 14) : (visibleRect.minX + 14),
            y: visibleRect.minY + 14,
            width: halfW,
            height: max(220, visibleRect.height - 28)
        )

        let partitioned = Self.partitionZoneGroups(
            coordinator.cursorIslandZoneGroups,
            layoutStyle: coordinator.settings.floatingIslandLayoutStyle
        )
        let allApps = coordinator.cursorIslandDisplayedApps
        let dragApp = partitioned.runningApps.first ?? allApps.first
        let quitApp = partitioned.runningApps.dropFirst().first ?? partitioned.runningApps.first ?? dragApp

        let fallbackIcon = NSApp.applicationIconImage ?? NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        let dragIcon = dragApp.map { coordinator.discovery.icon(for: $0) } ?? fallbackIcon
        let dragName = dragApp?.displayName ?? "Finder"
        let quitName = quitApp?.displayName ?? dragName

        let isDark: Bool = switch coordinator.settings.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        let spec = OnboardingCursorIslandShowcaseSpec(
            screenSize: screenFrame.size,
            capsuleRect: capsuleRect,
            visibleRect: visibleRect,
            splitPreviewRect: splitRect,
            tileRight: tileRight,
            isDualRow: partitioned.isDualRow,
            isDark: isDark,
            dragAppIcon: dragIcon,
            dragAppName: dragName,
            quitAppName: quitName,
            quitKey: coordinator.settings.quickQuitKey,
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
            rootView: OnboardingCursorIslandLiveOverlayView(spec: spec)
                .frame(width: screenFrame.width, height: screenFrame.height)
        )
        onboardingCursorShowcasePanel = showcasePanel
        showcasePanel.orderFrontRegardless()
    }
}

private struct OnboardingCursorIslandShowcaseSpec {
    let screenSize: CGSize
    let capsuleRect: CGRect
    let visibleRect: CGRect
    let splitPreviewRect: CGRect
    let tileRight: Bool
    let isDualRow: Bool
    let isDark: Bool
    let dragAppIcon: NSImage
    let dragAppName: String
    let quitAppName: String
    let quitKey: String
    let startDate: Date
}

private struct OnboardingCursorIslandLiveOverlayView: View {
    let spec: OnboardingCursorIslandShowcaseSpec
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accentBlue: Color {
        spec.isDark
            ? Color(red: 0.16, green: 0.59, blue: 1.0)
            : Color(red: 0.0, green: 0.40, blue: 0.80)
    }

    private var warnOrange: Color {
        spec.isDark
            ? Color(red: 1.0, green: 0.52, blue: 0.24)
            : Color(red: 0.90, green: 0.36, blue: 0.10)
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = reduceMotion ? 1.6 : max(0, context.date.timeIntervalSince(spec.startDate))

            let enterP = easeOutCubic(min(1.0, elapsed / 0.25))
            let exitFade = elapsed > 4.30 ? max(0.0, 1.0 - (elapsed - 4.30) / 0.42) : 1.0
            let overallAlpha = enterP * exitFade

            // Phase 1: Drag icon out of Cursor Island into half-screen preview (0.30s .. 2.15s)
            let dragRaw = min(1.0, max(0.0, (elapsed - 0.35) / 1.25))
            let dragP = easeInOutCubic(dragRaw)
            let dragPreviewIn = easeOutCubic(min(1.0, max(0.0, (elapsed - 0.78) / 0.36)))
            let dragPreviewOut = elapsed > 2.05 ? max(0.0, 1.0 - (elapsed - 2.05) / 0.32) : 1.0
            let dragAlpha = dragPreviewIn * dragPreviewOut

            // Phase 2: Highlight running icon + tactile Q press + poof ring (2.30s .. 4.30s)
            let qPhaseActive = !spec.quitKey.isEmpty && elapsed >= 2.28 && elapsed <= 4.35
            let qEnter = easeOutCubic(min(1.0, max(0.0, (elapsed - 2.28) / 0.28)))
            let qPress = (elapsed >= 2.95 && elapsed <= 3.35)
            let qPoofP = min(1.0, max(0.0, (elapsed - 3.12) / 0.75))

            let dragOrigin = CGPoint(
                x: spec.capsuleRect.minX + min(42, spec.capsuleRect.width * 0.22),
                y: spec.capsuleRect.minY + (spec.isDualRow ? spec.capsuleRect.height * 0.28 : spec.capsuleRect.height * 0.50)
            )
            let dropEnd = CGPoint(x: spec.splitPreviewRect.midX, y: spec.splitPreviewRect.midY)
            let dragPos = quadBezier(p0: dragOrigin, control: arcControl(from: dragOrigin, to: dropEnd), p1: dropEnd, t: dragP)
            let quitTarget = CGPoint(
                x: spec.capsuleRect.minX + min(92, max(42, spec.capsuleRect.width * 0.42)),
                y: spec.capsuleRect.minY + (spec.isDualRow ? spec.capsuleRect.height * 0.28 : spec.capsuleRect.height * 0.50)
            )

            ZStack(alignment: .topLeading) {
                // Phase 1: Half-screen split preview
                if dragAlpha > 0.01 {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(accentBlue.opacity(0.14))
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial).opacity(0.72))
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(accentBlue.opacity(0.88), lineWidth: 2.2)

                        Text(
                            spec.tileRight
                                ? L10n.t("拖到右半屏放置 \(spec.dragAppName)", "Drop to tile \(spec.dragAppName) right")
                                : L10n.t("拖到左半屏放置 \(spec.dragAppName)", "Drop to tile \(spec.dragAppName) left")
                        )
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(accentBlue.opacity(0.92), in: Capsule())
                        .shadow(color: .black.opacity(0.24), radius: 10, y: 3)
                    }
                    .frame(width: spec.splitPreviewRect.width, height: spec.splitPreviewRect.height)
                    .scaleEffect(0.96 + 0.04 * dragPreviewIn)
                    .opacity(dragAlpha * overallAlpha)
                    .position(x: spec.splitPreviewRect.midX, y: spec.splitPreviewRect.midY)
                }

                // Curved trajectory trail
                if dragP > 0.03 && elapsed < 2.25 {
                    let ghostFade = elapsed > 1.95 ? max(0.0, 1.0 - (elapsed - 1.95) / 0.30) : 1.0
                    Path { p in
                        p.move(to: dragOrigin)
                        p.addQuadCurve(to: dropEnd, control: arcControl(from: dragOrigin, to: dropEnd))
                    }
                    .trim(from: 0, to: CGFloat(dragP))
                    .stroke(
                        accentBlue.opacity(0.55 * ghostFade * overallAlpha),
                        style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [6, 6])
                    )

                    Image(nsImage: spec.dragAppIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
                        .opacity(ghostFade * overallAlpha)
                        .position(dragPos)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 1.5))
                        .opacity(ghostFade * overallAlpha)
                        .position(dragPos)
                }

                // Phase 2: Floating Q keycap & poof ring over running icon in Cursor Island
                if qPhaseActive {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(warnOrange.opacity(0.9 * qEnter), lineWidth: 2.2)
                            .frame(width: 46, height: 46)

                        if qPoofP > 0 && qPoofP < 1 {
                            Circle()
                                .stroke(warnOrange.opacity((1.0 - qPoofP) * 0.88), lineWidth: 2.6 * (1.0 - qPoofP * 0.5))
                                .frame(width: 24 + CGFloat(qPoofP) * 56, height: 24 + CGFloat(qPoofP) * 56)
                        }
                    }
                    .opacity(overallAlpha)
                    .position(quitTarget)

                    HStack(spacing: 8) {
                        Text(spec.quitKey)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(qPress ? .white : .primary)
                            .frame(width: 28, height: 28)
                            .background(
                                qPress ? warnOrange : (spec.isDark ? Color(red: 0.14, green: 0.16, blue: 0.21) : Color.white),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(qPress ? warnOrange : Color.primary.opacity(0.22), lineWidth: 1)
                            )
                            .scaleEffect(qPress ? 0.88 : 1.0)
                            .animation(.easeOut(duration: 0.12), value: qPress)

                        Text(L10n.t("按 \(spec.quitKey) 退出 \(spec.quitAppName)", "Press \(spec.quitKey) to quit \(spec.quitAppName)"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(spec.isDark ? Color.white : Color.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .background(
                        (spec.isDark ? Color(red: 0.055, green: 0.067, blue: 0.090) : Color.white).opacity(0.84),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(warnOrange.opacity(0.45), lineWidth: 0.9))
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: .black.opacity(spec.isDark ? 0.34 : 0.14), radius: 14, y: 5)
                    .opacity(qEnter * overallAlpha)
                    .position(x: quitTarget.x, y: max(spec.visibleRect.minY + 34, spec.capsuleRect.minY - 34))
                }

                // Callout Anchor Pill below or above the Cursor Island
                calloutBanner(isQPhase: qPhaseActive)
                    .position(calloutPosition())
                    .opacity(overallAlpha)
            }
            .frame(width: spec.screenSize.width, height: spec.screenSize.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private func calloutBanner(isQPhase: Bool) -> some View {
        let bg = spec.isDark ? Color(red: 0.055, green: 0.067, blue: 0.090) : Color.white
        let border = spec.isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.10)
        return HStack(spacing: 8) {
            Image(systemName: isQPhase ? "bolt.circle.fill" : "hand.draw.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isQPhase ? warnOrange : accentBlue)
            Text(
                isQPhase
                    ? L10n.t("悬停按 \(spec.quitKey) 退出应用", "Hover & press \(spec.quitKey) to quit")
                    : L10n.t("拖出图标即可分屏", "Drag icon to split")
            )
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(spec.isDark ? Color.white : Color.primary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(bg.opacity(0.84), in: Capsule())
        .overlay(Capsule().strokeBorder(border, lineWidth: 0.85))
        .clipShape(Capsule())
        .shadow(color: .black.opacity(spec.isDark ? 0.34 : 0.14), radius: 14, y: 5)
    }

    private func calloutPosition() -> CGPoint {
        let clampedX = min(max(spec.capsuleRect.midX, spec.visibleRect.minX + 180), spec.visibleRect.maxX - 180)
        let belowY = spec.capsuleRect.maxY + 30
        if belowY + 26 <= spec.visibleRect.maxY - 190 {
            return CGPoint(x: clampedX, y: belowY)
        }
        return CGPoint(x: clampedX, y: max(spec.visibleRect.minY + 30, spec.capsuleRect.minY - 34))
    }

    private func arcControl(from start: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: (start.x + end.x) * 0.5, y: min(start.y, end.y) - 42)
    }

    private func quadBezier(p0: CGPoint, control: CGPoint, p1: CGPoint, t: Double) -> CGPoint {
        let u = CGFloat(1.0 - t)
        let tt = CGFloat(t)
        return CGPoint(
            x: u * u * p0.x + 2 * u * tt * control.x + tt * tt * p1.x,
            y: u * u * p0.y + 2 * u * tt * control.y + tt * tt * p1.y
        )
    }

    private func easeOutCubic(_ t: Double) -> Double {
        1.0 - pow(1.0 - t, 3.0)
    }

    private func easeInOutCubic(_ t: Double) -> Double {
        t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
    }
}

// MARK: - SwiftUI Cursor Island View

private struct CursorIslandView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: CursorIslandState
    @ObservedObject var interactionState: DockInteractionState

    let currentPanelFrameAppKit: () -> CGRect
    let onSelectApp: (StageAppItem, Bool, Bool, CGRect?) -> Void
    let onOpenAddApp: () -> Void
    let onOpenSettings: () -> Void
    let onBeginIconDrag: (StageAppItem, CGPoint) -> Void
    let onUpdateIconDrag: (CGPoint) -> Void
    let onEndIconDrag: (CGPoint) -> Void
    let onDismissRequested: () -> Void
    let onCellCentersUpdated: () -> Void

    @Namespace private var glassSelectionNS
    @State private var cellCenters: [String: CGPoint] = [:]

    private var iconSize: CGFloat { CGFloat(coordinator.settings.iconSize) }
    private var iconSpacing: CGFloat { max(2, round(iconSize * 0.05)) }
    private var hPad: CGFloat { max(12, round(iconSize * 0.26)) }
    private var adaptiveIndicatorSize: CGFloat { CGFloat(coordinator.settings.effectiveIndicatorSize) }
    private var pillWidth: CGFloat { iconSize + 4 }
    private var pillHeight: CGFloat { iconSize + 4 }
    private var pillCornerRadius: CGFloat { min(16, max(8, iconSize * 0.28)) }
    private var capsuleCornerRadius: CGFloat {
        if CursorIslandController.partitionZoneGroups(
            coordinator.cursorIslandZoneGroups,
            layoutStyle: coordinator.settings.floatingIslandLayoutStyle
        ).isDualRow {
            return 20
        }
        return min(22, max(16, round(state.capsuleSize.height * 0.32)))
    }
    private var actionButtonSize: CGFloat { max(20, min(44, round(iconSize * 0.78))) }
    private var isAppleGlass: Bool { coordinator.settings.dynamicIslandTheme == .appleGlass }

    private var focusedID: String? {
        state.hoveredBundleID ?? state.keyboardSelectedBundleID
    }

    var body: some View {
        let _ = coordinator.settings.language
        let p = min(1.0, max(0.0, state.appearProgress))
        let capsuleW = state.capsuleSize.width
        let capsuleH = state.capsuleSize.height
        let showDot = coordinator.settings.indicatorStyle != .hidden
        let dotFootprint: CGFloat = showDot ? max(4, adaptiveIndicatorSize) : 0
        let dotSpacing: CGFloat = showDot ? DisplayGeometry.horizontalIndicatorGap : 0
        let actionBotPad: CGFloat = showDot ? (dotFootprint + dotSpacing) : 0
        let capsuleShape = RoundedRectangle(cornerRadius: capsuleCornerRadius, style: .continuous)

        ZStack(alignment: .bottom) {
            if state.isVisible {
                capsuleBackground(shape: capsuleShape, width: capsuleW, height: capsuleH)
                    .frame(width: capsuleW, height: capsuleH)

                trayContent(
                    capsuleW: capsuleW,
                    capsuleH: capsuleH,
                    actionBotPad: actionBotPad,
                    topInset: state.capsuleTopInset,
                    bottomInset: state.capsuleBottomInset
                )
                .frame(width: capsuleW, height: capsuleH + state.topHeadroom, alignment: .bottom)
            }
        }
        .frame(width: capsuleW, height: capsuleH + state.topHeadroom, alignment: .bottom)
        .scaleEffect(
            x: 0.52 + 0.48 * p,
            y: 0.84 + 0.16 * p,
            anchor: UnitPoint(x: state.anchorRatioX, y: 0.86)
        )
        .blur(radius: max(0, (1.0 - p) * 4.0))
        .opacity(Double(p))
        .coordinateSpace(name: "dockPanel")
        .onPreferenceChange(DockCellCentersKey.self) { updated in
            var changed = updated.count != cellCenters.count
            if !changed {
                for (k, v) in updated {
                    guard let prev = cellCenters[k], hypot(prev.x - v.x, prev.y - v.y) <= 1.5 else {
                        changed = true
                        break
                    }
                }
            }
            if changed {
                cellCenters = updated
                interactionState.cellCentersInPanel = updated
                onCellCentersUpdated()
            }
        }
        .environment(\.colorScheme, isAppleGlass ? systemColorScheme : .dark)
    }

    // MARK: - Capsule Visual Shell (Shared Liquid Glass / Obsidian Parity)

    @ViewBuilder
    private func capsuleBackground(shape: RoundedRectangle, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            iRingRoundedGlassSurface(
                cornerRadius: capsuleCornerRadius,
                theme: coordinator.settings.dynamicIslandTheme,
                glassOpacity: coordinator.settings.clampedGlassOpacity,
                isCompanion: false
            )

            // One-shot diagonal specular glint sweeping across the rim on teleport arrival
            if state.arrivalSweepActive {
                let sweepPeakAlpha = (systemColorScheme == .dark || !isAppleGlass) ? 0.32 : 0.55
                TimelineView(.animation(paused: false)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(state.arrivalSweepStartDate))
                    let progress = min(1.0, elapsed / 0.38)
                    let xOffset = -width * 0.7 + CGFloat(progress) * (width * 1.4)
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0),
                                    Color.white.opacity(sweepPeakAlpha * (1.0 - progress)),
                                    Color.white.opacity(0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: 1.4
                        )
                        .offset(x: xOffset)
                        .clipShape(shape)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
    }

    // MARK: - App Icon Tray

    @ViewBuilder
    private func trayContent(
        capsuleW: CGFloat,
        capsuleH: CGFloat,
        actionBotPad: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> some View {
        let groups = coordinator.cursorIslandZoneGroups
        let partitioned = CursorIslandController.partitionZoneGroups(
            groups,
            layoutStyle: coordinator.settings.floatingIslandLayoutStyle
        )
        let slotLookup = Dictionary(
            coordinator.numberShortcutApps.enumerated().map { ($0.element.bundleIdentifier, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        if partitioned.isDualRow {
            let innerMaxW = max(40, capsuleW - hPad * 2)
            let topGroups = partitioned.runningGroups
            let topCount = CGFloat(max(1, partitioned.runningApps.count))
            let topSepW: CGFloat = CGFloat(max(0, topGroups.count - 1)) * 9
            let topEstW = (topCount + 1) * (pillWidth + iconSpacing) - iconSpacing + topSepW
            let topNeedsScroll = topEstW > innerMaxW + 1

            let botIconSz = min(38, max(26, round(iconSize * 0.76)))
            let botPillW = botIconSz + 4
            let botPillH = botIconSz + 4
            let botSpacing = max(2, round(botIconSz * 0.05))
            let botEstW = CGFloat(partitioned.stoppedApps.count) * (botPillW + botSpacing) - botSpacing
            let botNeedsScroll = botEstW > innerMaxW + 1

            let topRow = HStack(alignment: .bottom, spacing: iconSpacing) {
                ForEach(Array(topGroups.enumerated()), id: \.element.zone) { groupIndex, group in
                    if groupIndex > 0 {
                        Capsule()
                            .fill(Color.primary.opacity(0.24))
                            .frame(width: 1.2, height: max(20, iconSize * 0.68))
                            .padding(.horizontal, 2)
                            .padding(.bottom, actionBotPad)
                            .frame(height: pillHeight + actionBotPad)
                    }
                    ForEach(group.apps, id: \.bundleIdentifier) { item in
                        makeCell(
                            item: item,
                            shortcutSlotIndex: slotLookup[item.bundleIdentifier],
                            isTransient: group.zone == .transientRunning
                        )
                    }
                }

                IslandSettingsButton(
                    tint: isAppleGlass ? .primary : .white,
                    size: actionButtonSize,
                    animationSpeed: coordinator.settings.islandAnimationSpeed,
                    action: onOpenSettings
                )
                .frame(width: pillWidth, height: pillHeight)
                .padding(.bottom, actionBotPad)
            }

            let bottomRow = HStack(alignment: .center, spacing: botSpacing) {
                ForEach(partitioned.stoppedApps, id: \.bundleIdentifier) { item in
                    makeCell(
                        item: item,
                        shortcutSlotIndex: slotLookup[item.bundleIdentifier],
                        isTransient: false,
                        customIconSize: botIconSz,
                        hideIndicatorSlot: true
                    )
                }
            }
            .frame(height: botPillH + 4)

            VStack(alignment: .center, spacing: 0) {
                if topNeedsScroll {
                    ScrollView(.horizontal, showsIndicators: false) {
                        topRow
                            .frame(minWidth: innerMaxW, alignment: .center)
                    }
                    .frame(width: innerMaxW, alignment: .center)
                } else {
                    topRow
                }

                Rectangle()
                    .fill(isAppleGlass ? Color.primary.opacity(0.14) : Color.white.opacity(0.16))
                    .frame(height: 0.8)
                    .padding(.vertical, 5)

                if botNeedsScroll {
                    ScrollView(.horizontal, showsIndicators: false) {
                        bottomRow
                            .frame(minWidth: innerMaxW, alignment: .center)
                    }
                    .frame(width: innerMaxW, alignment: .center)
                } else {
                    bottomRow
                }
            }
            .padding(.horizontal, hPad)
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)
        } else {
            let isEmptyApps = coordinator.cursorIslandDisplayedApps.isEmpty
            let totalCount = CGFloat(max(1, coordinator.cursorIslandDisplayedApps.count))
            let sepW: CGFloat = CGFloat(max(0, groups.count - 1)) * 9
            let estimatedTrayW: CGFloat = isEmptyApps
                ? (max(pillWidth, 112) + 1 * (pillWidth + iconSpacing))
                : ((totalCount + 1) * (pillWidth + iconSpacing) - iconSpacing + sepW)
            let estimatedW = hPad * 2 + estimatedTrayW
            let needsHScroll = estimatedW > capsuleW + 1

            let hStack = HStack(alignment: .bottom, spacing: iconSpacing) {
                if isEmptyApps {
                    Button {
                        onOpenAddApp()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                            Text(L10n.t("添加应用", "Add Apps"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(isAppleGlass ? Color.primary : Color.white)
                        .padding(.horizontal, 10)
                        .frame(height: pillHeight)
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(Array(groups.enumerated()), id: \.element.zone) { groupIndex, group in
                        if groupIndex > 0 {
                            Capsule()
                                .fill(Color.primary.opacity(0.24))
                                .frame(width: 1.2, height: max(20, iconSize * 0.68))
                                .padding(.horizontal, 2)
                                .padding(.bottom, actionBotPad)
                                .frame(height: pillHeight + actionBotPad)
                        }
                        ForEach(group.apps, id: \.bundleIdentifier) { item in
                            makeCell(
                                item: item,
                                shortcutSlotIndex: slotLookup[item.bundleIdentifier],
                                isTransient: group.zone == .transientRunning
                            )
                        }
                    }
                }

                IslandSettingsButton(
                    tint: isAppleGlass ? .primary : .white,
                    size: actionButtonSize,
                    animationSpeed: coordinator.settings.islandAnimationSpeed,
                    action: onOpenSettings
                )
                .frame(width: pillWidth, height: pillHeight)
                .padding(.bottom, actionBotPad)
            }
            .padding(.horizontal, hPad)
            .padding(.top, topInset)
            .padding(.bottom, bottomInset)

            if needsHScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    hStack
                        .frame(minHeight: capsuleH + state.topHeadroom, alignment: .bottom)
                }
                .frame(width: capsuleW, height: capsuleH + state.topHeadroom, alignment: .bottom)
            } else {
                hStack
            }
        }
    }

    private func makeCell(
        item: StageAppItem,
        shortcutSlotIndex: Int?,
        isTransient: Bool,
        customIconSize: CGFloat? = nil,
        hideIndicatorSlot: Bool = false,
        idleOpacity: Double = 1.0
    ) -> some View {
        let cellIconSz = customIconSize ?? iconSize
        let cellPillW = cellIconSz + 4
        let cellPillH = cellIconSz + 4
        let cellCornerR = min(16, max(8, cellIconSz * 0.28))
        let magScale: CGFloat = {
            guard coordinator.settings.magnificationScale > 1.01,
                  !interactionState.isDraggingAppIcon,
                  let pointer = interactionState.pointerInPanel,
                  let center = cellCenters[item.bundleIdentifier],
                  abs(pointer.y - center.y) <= cellPillH * 0.68
            else { return 1.0 }
            return StageSettings.magnificationFactor(
                distance: abs(pointer.x - center.x),
                iconSize: cellIconSz,
                maxScale: CGFloat(coordinator.settings.magnificationScale)
            )
        }()
        let isFocused = (focusedID == item.bundleIdentifier)
        let effectiveScale = isFocused ? max(magScale, 1.10) : magScale
        let isHovered = (focusedID == item.bundleIdentifier)
        let showDot = !hideIndicatorSlot && (coordinator.settings.indicatorStyle != .hidden)
        let dotFootprint: CGFloat = showDot ? max(4, adaptiveIndicatorSize) : 0
        let dotSpacing: CGFloat = showDot ? DisplayGeometry.horizontalIndicatorGap : 0
        let slotW = cellPillW + (effectiveScale - 1.0) * cellIconSz * 0.48
        let slotH = cellPillH + dotFootprint + dotSpacing
        let isFlashingQuit = (state.quickQuitFlashBundleID == item.bundleIdentifier)

        return DockAppIconCell(
            item: item,
            shortcutSlotIndex: shortcutSlotIndex,
            iconImage: coordinator.discovery.icon(for: item),
            runtime: coordinator.runtimeInfo[item.bundleIdentifier] ?? AppRuntimeInfo(),
            settings: coordinator.settings,
            iconSize: cellIconSz,
            adaptiveIndicatorSize: adaptiveIndicatorSize,
            pillWidth: cellPillW,
            pillHeight: cellPillH,
            pillCornerRadius: cellCornerR,
            waveScale: effectiveScale,
            islandEdge: .bottom,
            isVerticalLayout: false,
            isPrimaryActive: coordinator.activeBundleID == item.bundleIdentifier,
            isSplitSecondary: coordinator.splitSecondaryBundleID == item.bundleIdentifier,
            isSplitMode: coordinator.layoutMode == .split2,
            isLaunching: coordinator.launchingBundleIDs.contains(item.bundleIdentifier),
            isHovered: isHovered,
            isBeingDragged: interactionState.draggingBundleID == item.bundleIdentifier || isFlashingQuit,
            isTransient: isTransient,
            isPinnedInIsland: coordinator.isPinnedInIsland(item.bundleIdentifier),
            isPinnedInRing: coordinator.isPinnedInRing(item.bundleIdentifier),
            isInAppsList: coordinator.apps.contains(where: { $0.bundleIdentifier == item.bundleIdentifier }),
            bounceTrigger: (coordinator.lastSwitchedBundleID == item.bundleIdentifier) ? coordinator.switchBounceTick : 0,
            glassNamespace: glassSelectionNS,
            hideIndicatorSlot: hideIndicatorSlot,
            dormantWhenStopped: true,
            splitDragActive: interactionState.isDraggingAppIcon,
            onClick: { isCmd, isOpt in
                let sourceIconRect: CGRect? = {
                    let panelFrame = currentPanelFrameAppKit()
                    guard panelFrame.width > 1,
                          let localCenter = cellCenters[item.bundleIdentifier]
                    else { return nil }
                    let appKitCenterX = panelFrame.minX + localCenter.x
                    let appKitCenterY = panelFrame.maxY - localCenter.y
                    let side = cellIconSz * effectiveScale
                    return CGRect(
                        x: appKitCenterX - side * 0.5,
                        y: appKitCenterY - side * 0.5,
                        width: side,
                        height: side
                    )
                }()
                onSelectApp(item, isCmd, isOpt, sourceIconRect)
            },
            onBeginDrag: { startMouseAppKit in
                onBeginIconDrag(item, startMouseAppKit)
            },
            onUpdateDrag: onUpdateIconDrag,
            onEndDrag: onEndIconDrag,
            onPullToCurrentScreen: {
                coordinator.switchToApp(bundleID: item.bundleIdentifier, forceAlignToDockScreen: true)
                onDismissRequested()
            },
            onSplitWithCurrent: {
                if let current = coordinator.activeBundleID, current != item.bundleIdentifier {
                    coordinator.enterSplitMode(leftBundleID: current, rightBundleID: item.bundleIdentifier)
                } else {
                    coordinator.switchToApp(bundleID: item.bundleIdentifier)
                }
                onDismissRequested()
            },
            onExitSplit: {
                coordinator.exitSplitMode()
                onDismissRequested()
            },
            onRelaunch: {
                coordinator.relaunchApp(bundleID: item.bundleIdentifier)
                onDismissRequested()
            },
            onQuit: {
                CursorIslandAudioFeedback.shared.playQuickQuit(
                    soundEnabled: coordinator.settings.cursorIslandSoundEffects,
                    hapticsEnabled: coordinator.settings.radialHapticsEnabled
                )
                coordinator.quitApp(bundleID: item.bundleIdentifier)
            },
            onTogglePinIsland: {
                coordinator.setPinState(for: item, inIsland: !coordinator.isPinnedInIsland(item.bundleIdentifier))
            },
            onTogglePinRing: {
                coordinator.setPinState(for: item, inRing: !coordinator.isPinnedInRing(item.bundleIdentifier))
            },
            onIgnoreTransient: {
                coordinator.ignoreRunningApp(bundleID: item.bundleIdentifier)
            },
            onReveal: {
                coordinator.revealInFinder(bundleID: item.bundleIdentifier)
                onDismissRequested()
            },
            onRemove: {
                coordinator.removeApp(bundleID: item.bundleIdentifier)
            }
        )
        .frame(width: slotW, height: slotH, alignment: hideIndicatorSlot ? .center : .bottom)
        .opacity(isFocused ? 1.0 : idleOpacity)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .zIndex(Double(effectiveScale))
        .background {
            GeometryReader { geo in
                let frame = geo.frame(in: .named("dockPanel"))
                Color.clear.preference(
                    key: DockCellCentersKey.self,
                    value: [item.bundleIdentifier: CGPoint(x: frame.midX, y: frame.midY)]
                )
            }
        }
        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.78), value: effectiveScale)
    }
}
