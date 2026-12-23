import iRingCore
import AppKit
import CoreGraphics
import Observation
import SwiftUI

// MARK: - Audio & Haptic Feedback Engine

// NSSound.play() can synchronously open the audio device. Keep that work and
// the lifetime of each overlapping sound off the input and animation thread.
enum IslandSound {
    private static let queue = DispatchQueue(label: "com.iring.island-sound", qos: .userInitiated)

    static func play(path: String, volume: Float, holdDuration: TimeInterval) {
        queue.async {
            guard let sound = NSSound(contentsOfFile: path, byReference: true) else { return }
            sound.volume = volume
            guard sound.play() else { return }
            let life = max(holdDuration, sound.duration + 0.15)
            queue.asyncAfter(deadline: .now() + life, execute: DispatchWorkItem {
                withExtendedLifetime(sound) {}
            })
        }
    }
}

@MainActor
final class IslandDragAudioFeedback {
    static let shared = IslandDragAudioFeedback()

    private init() {}

    func playPickup(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled { IslandSound.play(path: "/System/Library/Sounds/Tink.aiff", volume: 0.16, holdDuration: 0.4) }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playUnpinHover(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled { IslandSound.play(path: "/System/Library/Sounds/Pop.aiff", volume: 0.30, holdDuration: 0.5) }
        performHaptic(.levelChange, enabled: hapticsEnabled)
    }

    func playSplitZoneHover(hapticsEnabled: Bool) {
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playSplitCommit(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled { IslandSound.play(path: "/System/Library/Sounds/Glass.aiff", volume: 0.28, holdDuration: 0.8) }
        performHaptic(.generic, enabled: hapticsEnabled)
    }

    func playUnpinConfirm(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            let dockPoofPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif"
            if FileManager.default.fileExists(atPath: dockPoofPath) {
                IslandSound.play(path: dockPoofPath, volume: 0.90, holdDuration: 1.2)
            } else {
                IslandSound.play(path: "/System/Library/Sounds/Blow.aiff", volume: 0.45, holdDuration: 1.0)
            }
            IslandSound.play(path: "/System/Library/Sounds/Pop.aiff", volume: 0.28, holdDuration: 0.5)
        }

        if hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: - Observable State & Overlay Panel

public enum IslandDropZoneAction: Equatable, Sendable {
    case none
    case unpin
    case quit
}

public enum IslandDragCommitKind: Equatable, Sendable {
    case none
    case split
    case unpin
    case quit
}

public struct IslandDragTargetWindow {
    public let pid: pid_t
    public let axWindow: AXUIElement?
    public let fallbackFrameQuartz: CGRect?
    public let title: String

    public init(pid: pid_t, axWindow: AXUIElement?, fallbackFrameQuartz: CGRect?, title: String) {
        self.pid = pid
        self.axWindow = axWindow
        self.fallbackFrameQuartz = fallbackFrameQuartz
        self.title = title
    }
}

@MainActor
@Observable
final class IslandDragOverlayState {
    var draggedItem: StageAppItem? = nil
    var draggedIcon: NSImage? = nil
    var draggedWindowTitle: String? = nil
    var islandTheme: DynamicIslandTheme = .obsidian
    var glassOpacity: Double = 0.18
    var isUnpinVisible: Bool = false
    var canUnpinDraggedItem: Bool = false
    var canQuitDraggedItem: Bool = false
    var armedAction: IslandDropZoneAction = .none
    var islandEdge: DockEdgePosition = .top
    var ghostTiltDegrees: Double = 0
    var activeSplitTarget: RadialLayoutTarget? = nil
    var previewVisible: Bool = false
    var previewTargetRectLocal: CGRect = .zero
    var previewScreenFrameAppKit: CGRect = .zero

    // Poof burst state
    var poofActive: Bool = false
    var poofStartUptime: TimeInterval = 0
    var poofIcon: NSImage? = nil
    var poofPalette: AdaptiveColorPair = .neutralSlate
    var poofAction: IslandDropZoneAction = .unpin
}

private final class IslandDragOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect, level: NSWindow.Level) {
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
        self.ignoresMouseEvents = true
        self.level = level
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.animationBehavior = .none
    }
}

// MARK: - Controller

@MainActor
public final class IslandDragSplitController {
    private let coordinator: StageCoordinator
    private let interactionState: DockInteractionState
    private let state = IslandDragOverlayState()

    private let previewPanel: IslandDragOverlayPanel
    private let unpinPanel: IslandDragOverlayPanel
    private let ghostPanel: IslandDragOverlayPanel
    private let poofPanel: IslandDragOverlayPanel

    var onDragFinished: (() -> Void)?
    public var onCommitAction: ((IslandDragCommitKind) -> Void)?

    private var activeItem: StageAppItem?
    private var activeIcon: NSImage?
    private var activeTargetWindow: IslandDragTargetWindow?
    private var unpinZoneFrameAppKit: CGRect = .zero
    private var quitZoneFrameAppKit: CGRect = .zero
    private var activeSplitCommit: (screenID: String, layout: RadialLayoutTarget, frameQuartz: CGRect)?
    private var lastMouseAppKit: CGPoint = .zero
    private var lastIslandFrame: CGRect = .zero
    private var lastReorderUptime: TimeInterval = 0

    private var previewHideWork: DispatchWorkItem?
    private var unpinHideWork: DispatchWorkItem?
    private var poofHideWork: DispatchWorkItem?

    nonisolated(unsafe) private var localKeyMonitor: Any?
    nonisolated(unsafe) private var globalKeyMonitor: Any?
    nonisolated(unsafe) private var localMouseUpMonitor: Any?
    nonisolated(unsafe) private var globalMouseUpMonitor: Any?
    private var dragWatchdogTimer: Timer?

    private let ghostPanelSize = CGSize(width: 176, height: 112)
    private let unpinPanelSize = CGSize(width: 82, height: 82)
    private let poofPanelSide: CGFloat = 240

    public init(coordinator: StageCoordinator, interactionState: DockInteractionState) {
        self.coordinator = coordinator
        self.interactionState = interactionState

        let popMenuRaw = NSWindow.Level.popUpMenu.rawValue
        let statusLevelRaw = Int(CGWindowLevelForKey(.statusWindow))
        self.previewPanel = IslandDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            level: NSWindow.Level(rawValue: statusLevelRaw)
        )
        self.unpinPanel = IslandDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 82, height: 82),
            level: .popUpMenu
        )
        self.ghostPanel = IslandDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 176, height: 112),
            level: NSWindow.Level(rawValue: popMenuRaw + 1)
        )
        self.poofPanel = IslandDragOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 240),
            level: NSWindow.Level(rawValue: popMenuRaw + 2)
        )

        previewPanel.contentView = Self.makeHost(IslandDragSplitPreviewView(coordinator: coordinator, state: state))
        unpinPanel.contentView = Self.makeHost(IslandUnpinDropZoneView(state: state))
        ghostPanel.contentView = Self.makeHost(IslandDragGhostView(state: state))
        poofPanel.contentView = Self.makeHost(IslandUnpinPoofView(state: state))
    }

    deinit {
        dragWatchdogTimer?.invalidate()
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localMouseUpMonitor { NSEvent.removeMonitor(localMouseUpMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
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

    public func beginDrag(
        item: StageAppItem,
        startMouseAppKit: CGPoint,
        islandFrameAppKit: CGRect,
        panelFrameAppKit: CGRect,
        islandEdge: DockEdgePosition,
        targetWindow: IslandDragTargetWindow? = nil
    ) {
        guard coordinator.isAccessibilityTrusted else { return }
        if activeItem != nil {
            cleanupActiveDragOverlays(animated: false)
        }

        previewHideWork?.cancel()
        previewHideWork = nil
        unpinHideWork?.cancel()
        unpinHideWork = nil

        let icon = coordinator.discovery.icon(for: item)
        let isSingleWindowDrag = (targetWindow != nil)
        let canUnpin = !isSingleWindowDrag && coordinator.isPinnedInIsland(item.bundleIdentifier)
        let canQuit = !isSingleWindowDrag && (
            coordinator.runtimeInfo[item.bundleIdentifier]?.isRunning == true
                || AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier) != nil
        )

        activeItem = item
        activeIcon = icon
        activeTargetWindow = targetWindow
        activeSplitCommit = nil
        lastMouseAppKit = startMouseAppKit
        lastReorderUptime = 0

        interactionState.draggingBundleID = item.bundleIdentifier

        state.draggedItem = item
        state.draggedIcon = icon
        state.draggedWindowTitle = targetWindow?.title
        state.islandTheme = coordinator.settings.dynamicIslandTheme
        state.glassOpacity = coordinator.settings.clampedGlassOpacity
        state.islandEdge = islandEdge
        state.canUnpinDraggedItem = canUnpin
        state.canQuitDraggedItem = canQuit
        state.armedAction = .none
        state.ghostTiltDegrees = 0
        state.activeSplitTarget = nil

        positionGhostPanel(centeredAt: startMouseAppKit)
        ghostPanel.alphaValue = 1
        ghostPanel.orderFrontRegardless()

        if canUnpin || canQuit {
            positionUnpinPanel(forIslandFrame: islandFrameAppKit, edge: islandEdge, nearMouseAppKit: startMouseAppKit)
            unpinPanel.alphaValue = 1
            unpinPanel.orderFrontRegardless()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.76)) {
                state.isUnpinVisible = true
            }
        } else {
            unpinZoneFrameAppKit = .zero
            quitZoneFrameAppKit = .zero
            state.isUnpinVisible = false
        }

        installEscapeMonitor()
        IslandDragAudioFeedback.shared.playPickup(soundEnabled: !coordinator.settings.isMuted, hapticsEnabled: coordinator.settings.radialHapticsEnabled)
        updateDrag(mouseAppKit: startMouseAppKit, islandFrameAppKit: islandFrameAppKit, panelFrameAppKit: panelFrameAppKit)
    }

    // Only accelerate motion outside the Dock. Arming actions, reordering,
    // cancellation and release remain owned by the source view and monitors.
    func canTrackSplit(at point: CGPoint, islandFrame: CGRect) -> Bool {
        activeItem != nil && state.armedAction == .none &&
        !islandFrame.insetBy(dx: -6, dy: -8).contains(point) &&
        dropAction(at: point, islandFrameAppKit: islandFrame) == .none
    }

    public func updateDrag(
        mouseAppKit: CGPoint,
        islandFrameAppKit: CGRect,
        panelFrameAppKit: CGRect
    ) {
        guard let item = activeItem else { return }

        if activeSplitCommit != nil, mouseAppKit == lastMouseAppKit, islandFrameAppKit == lastIslandFrame { return }
        lastIslandFrame = islandFrameAppKit
        let dx = mouseAppKit.x - lastMouseAppKit.x
        lastMouseAppKit = mouseAppKit
        let targetTilt = max(-12.0, min(12.0, Double(dx) * 0.45))
        if state.ghostTiltDegrees != targetTilt {
            withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.78)) {
                state.ghostTiltDegrees = targetTilt
            }
        }
        positionGhostPanel(centeredAt: mouseAppKit)
        positionUnpinPanel(forIslandFrame: islandFrameAppKit, edge: state.islandEdge, nearMouseAppKit: mouseAppKit)
        if (state.canUnpinDraggedItem || state.canQuitDraggedItem) && !state.isUnpinVisible {
            unpinPanel.alphaValue = 1
            unpinPanel.orderFrontRegardless()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.76)) {
                state.isUnpinVisible = true
            }
        }

        // 1. Check floating Unpin / Quit Drop Zones
        let hitAction = dropAction(at: mouseAppKit, islandFrameAppKit: islandFrameAppKit)
        if hitAction != .none {
            if state.armedAction != hitAction {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.72)) {
                    state.armedAction = hitAction
                    state.activeSplitTarget = nil
                }
                IslandDragAudioFeedback.shared.playUnpinHover(soundEnabled: !coordinator.settings.isMuted, hapticsEnabled: coordinator.settings.radialHapticsEnabled)
            }
            activeSplitCommit = nil
            hidePreview()
            return
        } else if state.armedAction != .none {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.78)) {
                state.armedAction = .none
            }
        }

        // 2. Inside Dynamic Island -> Reorder icons (and drag-to-pin for transient apps)
        let islandHitRect = islandFrameAppKit.insetBy(dx: -6, dy: -8)
        if islandHitRect.contains(mouseAppKit) {
            activeSplitCommit = nil
            if state.activeSplitTarget != nil {
                state.activeSplitTarget = nil
            }
            hidePreview()
            if activeTargetWindow == nil {
                attemptReorderIfNeeded(draggingBundleID: item.bundleIdentifier, mouseAppKit: mouseAppKit, panelFrameAppKit: panelFrameAppKit)
            }
            return
        }

        // 3. Outside Island & Drop Zones -> Live Split Preview on cursor's display
        guard let (targetScreen, layout, targetFrameQuartz) = splitTarget(at: mouseAppKit) else {
            activeSplitCommit = nil
            state.activeSplitTarget = nil
            hidePreview()
            return
        }

        let prevTarget = activeSplitCommit
        activeSplitCommit = (screenID: targetScreen.id, layout: layout, frameQuartz: targetFrameQuartz)
        if state.activeSplitTarget != layout {
            state.activeSplitTarget = layout
        }
        if prevTarget == nil || prevTarget?.layout != layout || prevTarget?.screenID != targetScreen.id {
            IslandDragAudioFeedback.shared.playSplitZoneHover(hapticsEnabled: coordinator.settings.radialHapticsEnabled)
        }

        updateSplitPreview(targetFrameQuartz: targetFrameQuartz, on: targetScreen)
    }

    private func dropAction(at mouseAppKit: CGPoint, islandFrameAppKit: CGRect) -> IslandDropZoneAction {
        let dualMode = state.canUnpinDraggedItem && state.canQuitDraggedItem
        let padding: CGFloat = dualMode ? -5 : -10
        let mouseInsideIsland = islandFrameAppKit.contains(mouseAppKit)
        if !unpinZoneFrameAppKit.isEmpty,
           !(mouseInsideIsland && unpinZoneFrameAppKit.intersects(islandFrameAppKit)),
           unpinZoneFrameAppKit.insetBy(dx: padding, dy: padding).contains(mouseAppKit) {
            return .unpin
        }
        if !quitZoneFrameAppKit.isEmpty,
           !(mouseInsideIsland && quitZoneFrameAppKit.intersects(islandFrameAppKit)),
           quitZoneFrameAppKit.insetBy(dx: padding, dy: padding).contains(mouseAppKit) {
            return .quit
        }
        return .none
    }

    private func splitTarget(at mouseAppKit: CGPoint) -> (DisplayGeometry.ScreenInfo, RadialLayoutTarget, CGRect)? {
        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: mouseAppKit.x, y: primaryH - mouseAppKit.y)
        guard let targetScreen = DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens) else {
            return nil
        }

        let layout = DisplayGeometry.islandDragSplitTarget(atQuartzPoint: mouseQuartz, on: targetScreen)
        let baseFrame: CGRect
        if layout.isSplitLayout {
            baseFrame = DisplayGeometry.fullStageFrameQuartz(on: targetScreen, margin: 0)
        } else {
            baseFrame = (targetScreen.id == coordinator.pinnedScreenID)
                ? coordinator.currentLockedStageFrameQuartz()
                : DisplayGeometry.fullStageFrameQuartz(on: targetScreen, margin: CGFloat(coordinator.settings.effectiveOuterMargin))
        }
        let targetFrameQuartz = DisplayGeometry.radialLayoutFrameQuartz(
            layout,
            base: baseFrame,
            screen: targetScreen,
            splitGap: 0
        )
        return (targetScreen, layout, targetFrameQuartz)
    }

    public func endDrag(mouseAppKit: CGPoint) {
        // The local mouse-up monitor and the source view both see the same release.
        guard let item = activeItem else { return }

        var committedAction = state.armedAction
        var committedSplit = activeSplitCommit
        // A fast reversal can coalesce the last drag event. Use the release point
        // without playing a hover animation or arming a new quit/unpin action.
        if mouseAppKit != lastMouseAppKit {
            let action = dropAction(at: mouseAppKit, islandFrameAppKit: lastIslandFrame)
            if action != committedAction { committedAction = .none }
            if action == .none, !lastIslandFrame.insetBy(dx: -6, dy: -8).contains(mouseAppKit),
               let (screen, layout, frame) = splitTarget(at: mouseAppKit) {
                committedSplit = (screen.id, layout, frame)
            } else {
                committedSplit = nil
            }
        }
        let savedIcon = activeIcon ?? coordinator.discovery.icon(for: item)
        let unpinCenterAppKit = CGPoint(x: unpinZoneFrameAppKit.midX, y: unpinZoneFrameAppKit.midY)
        let quitCenterAppKit = CGPoint(x: quitZoneFrameAppKit.midX, y: quitZoneFrameAppKit.midY)

        if committedAction == .unpin {
            cleanupActiveDragOverlays(animated: false)
            IslandDragAudioFeedback.shared.playUnpinConfirm(soundEnabled: !coordinator.settings.isMuted, hapticsEnabled: coordinator.settings.radialHapticsEnabled)
            showUnpinPoofEffect(atAppKitPoint: unpinCenterAppKit, item: item, icon: savedIcon, action: .unpin)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                coordinator.unpinFromIsland(bundleID: item.bundleIdentifier)
            }
            interactionState.draggingBundleID = nil
            onCommitAction?(.unpin)
            onDragFinished?()
        } else if committedAction == .quit {
            cleanupActiveDragOverlays(animated: false)
            IslandDragAudioFeedback.shared.playUnpinConfirm(soundEnabled: !coordinator.settings.isMuted, hapticsEnabled: coordinator.settings.radialHapticsEnabled)
            showUnpinPoofEffect(atAppKitPoint: quitCenterAppKit, item: item, icon: savedIcon, action: .quit)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                coordinator.quitApp(bundleID: item.bundleIdentifier)
            }
            interactionState.draggingBundleID = nil
            onCommitAction?(.quit)
            onDragFinished?()
        } else if let split = committedSplit {
            let targetWin = activeTargetWindow
            cleanupActiveDragOverlays(animated: true)
            IslandDragAudioFeedback.shared.playSplitCommit(soundEnabled: !coordinator.settings.isMuted, hapticsEnabled: coordinator.settings.radialHapticsEnabled)
            coordinator.onboardingSplitRingSummonCount &+= 1
            if let targetWin {
                coordinator.applyFrameToSpecificWindow(
                    bundleID: item.bundleIdentifier,
                    pid: targetWin.pid,
                    window: targetWin.axWindow,
                    fallbackFrameQuartz: targetWin.fallbackFrameQuartz,
                    frameQuartz: split.frameQuartz,
                    screenID: split.screenID,
                    isSplitLayout: split.layout.isSplitLayout
                )
            } else {
                coordinator.switchToApp(
                    bundleID: item.bundleIdentifier,
                    targetScreenID: split.screenID,
                    overrideFrameQuartz: split.frameQuartz,
                    isSplitLayout: split.layout.isSplitLayout
                )
            }
            interactionState.draggingBundleID = nil
            onCommitAction?(.split)
            onDragFinished?()
            if split.layout.isSplitLayout {
                coordinator.offerSplitFillPicker(of: split.frameQuartz, bundleID: item.bundleIdentifier)
            }
        } else {
            cleanupActiveDragOverlays(animated: true)
            interactionState.draggingBundleID = nil
            onCommitAction?(.none)
            onDragFinished?()
        }
    }

    public func cancelDrag() {
        guard activeItem != nil || interactionState.draggingBundleID != nil else { return }
        NSCursor.arrow.set()
        cleanupActiveDragOverlays(animated: true)
        interactionState.draggingBundleID = nil
        onDragFinished?()
    }

    // MARK: - Private Helpers

    private func attemptReorderIfNeeded(
        draggingBundleID: String,
        mouseAppKit: CGPoint,
        panelFrameAppKit: CGRect
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastReorderUptime >= 0.14 else { return }

        let centers = interactionState.cellCentersInPanel
        guard !centers.isEmpty else { return }

        let hitThreshold = max(18, CGFloat(coordinator.settings.iconSize) * 0.54)
        var bestTargetID: String?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (bid, localCenter) in centers where bid != draggingBundleID {
            let appKitCenter = CGPoint(
                x: panelFrameAppKit.minX + localCenter.x,
                y: panelFrameAppKit.maxY - localCenter.y
            )
            let d = hypot(mouseAppKit.x - appKitCenter.x, mouseAppKit.y - appKitCenter.y)
            if d <= hitThreshold && d < bestDist {
                bestDist = d
                bestTargetID = bid
            }
        }

        guard let targetID = bestTargetID else { return }
        lastReorderUptime = now
        let wasTransient = !coordinator.isPinnedInIsland(draggingBundleID)
        withAnimation(.spring(response: 0.25, dampingFraction: 0.80)) {
            coordinator.moveApp(fromBundleID: draggingBundleID, toBundleID: targetID)
        }
        if wasTransient && coordinator.isPinnedInIsland(draggingBundleID) {
            state.canUnpinDraggedItem = true
        }
        if coordinator.settings.radialHapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    private func positionGhostPanel(centeredAt mouseAppKit: CGPoint) {
        // Integralizing the entire rect can resize the panel on fractional points.
        ghostPanel.setFrameOrigin(CGPoint(
            x: (mouseAppKit.x - ghostPanelSize.width * 0.5).rounded(),
            y: (mouseAppKit.y - ghostPanelSize.height * 0.5).rounded()
        ))
    }

    private func positionUnpinPanel(
        forIslandFrame islandFrameAppKit: CGRect,
        edge: DockEdgePosition,
        nearMouseAppKit mouseAppKit: CGPoint
    ) {
        let canUnpin = state.canUnpinDraggedItem
        let canQuit = state.canQuitDraggedItem
        guard canUnpin || canQuit else {
            unpinZoneFrameAppKit = .zero
            quitZoneFrameAppKit = .zero
            return
        }

        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let islandMidQuartz = CGPoint(x: islandFrameAppKit.midX, y: primaryH - islandFrameAppKit.midY)
        let scr = DisplayGeometry.screen(containingQuartzPoint: islandMidQuartz, screens: screens)
            ?? coordinator.resolvedScreen()
            ?? screens.first
        guard let scr else { return }

        let orbSide: CGFloat = 46
        let orbGap: CGFloat = 12
        let dualSpan: CGFloat = orbSide * 2 + orbGap
        let dualMode = canUnpin && canQuit
        let zoneSize: CGSize = if dualMode {
            edge.isVertical
                ? CGSize(width: orbSide, height: dualSpan)
                : CGSize(width: dualSpan, height: orbSide)
        } else {
            CGSize(width: orbSide, height: orbSide)
        }

        let zoneRect = DisplayGeometry.islandUnpinZoneRectAppKit(
            forIslandFrameAppKit: islandFrameAppKit,
            edge: edge,
            screen: scr,
            zoneSize: zoneSize,
            gap: 14
        )

        if dualMode {
            if edge.isVertical {
                // AppKit Y increases upward: top orb (unpin) sits at higher Y.
                unpinZoneFrameAppKit = CGRect(x: zoneRect.minX, y: zoneRect.maxY - orbSide, width: orbSide, height: orbSide)
                quitZoneFrameAppKit = CGRect(x: zoneRect.minX, y: zoneRect.minY, width: orbSide, height: orbSide)
            } else {
                unpinZoneFrameAppKit = CGRect(x: zoneRect.minX, y: zoneRect.minY, width: orbSide, height: orbSide)
                quitZoneFrameAppKit = CGRect(x: zoneRect.minX + orbSide + orbGap, y: zoneRect.minY, width: orbSide, height: orbSide)
            }
        } else if canUnpin {
            unpinZoneFrameAppKit = zoneRect
            quitZoneFrameAppKit = .zero
        } else {
            unpinZoneFrameAppKit = .zero
            quitZoneFrameAppKit = zoneRect
        }

        let padX: CGFloat = 18
        let padY: CGFloat = 18
        let panelRect = CGRect(
            x: zoneRect.minX - padX,
            y: zoneRect.minY - padY,
            width: zoneRect.width + padX * 2,
            height: zoneRect.height + padY * 2
        ).integral
        guard unpinPanel.frame != panelRect else { return }
        unpinPanel.setFrame(panelRect, display: true)
        unpinPanel.contentView?.frame = NSRect(origin: .zero, size: panelRect.size)
    }

    private func updateSplitPreview(targetFrameQuartz: CGRect, on screenInfo: DisplayGeometry.ScreenInfo) {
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

        guard needsSetup || state.previewTargetRectLocal != localRect else { return }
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
                state.previewTargetRectLocal = localRect.insetBy(dx: localRect.width * 0.035, dy: localRect.height * 0.035)
                state.previewVisible = false
                previewPanel.alphaValue = 1
                previewPanel.orderFrontRegardless()
                let anim = Animation.spring(response: max(0.14, speed.previewFrameDuration), dampingFraction: 0.80)
                withAnimation(anim) {
                    state.previewTargetRectLocal = localRect
                    state.previewVisible = true
                }
            }
        } else if speed.isInstant {
            state.previewTargetRectLocal = localRect
        } else {
            // Start the same spring slightly into its slow leading edge on a
            // zone change. Keep initial appearance, damping and fade untouched.
            let response = max(0.14, speed.previewFrameDuration)
            let spring = Animation.spring(response: response, dampingFraction: 0.80)
            let anim = coordinator.isCursorIslandVisible ? spring.delay(-min(response / 15, 1.0 / 60)) : spring
            withAnimation(anim) {
                state.previewTargetRectLocal = localRect
            }
        }
        if needsSetup {
            if state.isUnpinVisible { unpinPanel.orderFrontRegardless() }
            ghostPanel.orderFrontRegardless()
        }
    }

    private func hidePreview(animated: Bool = true) {
        previewHideWork?.cancel()
        previewHideWork = nil
        guard state.previewVisible || previewPanel.isVisible else { return }
        let speed = coordinator.settings.ringAnimationSpeed
        if !animated || speed.isInstant {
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
            self.previewHideWork = nil
        }
        previewHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.02, execute: work)
    }

    private func cleanupActiveDragOverlays(animated: Bool) {
        removeEscapeMonitor()
        activeItem = nil
        activeIcon = nil
        activeTargetWindow = nil
        activeSplitCommit = nil
        unpinZoneFrameAppKit = .zero
        quitZoneFrameAppKit = .zero
        state.canUnpinDraggedItem = false
        state.canQuitDraggedItem = false
        state.armedAction = .none
        state.activeSplitTarget = nil
        state.ghostTiltDegrees = 0

        ghostPanel.alphaValue = 0
        ghostPanel.orderOut(nil)
        state.draggedItem = nil
        state.draggedIcon = nil
        state.draggedWindowTitle = nil

        hidePreview(animated: animated)

        unpinHideWork?.cancel()
        if animated && unpinPanel.isVisible {
            withAnimation(.easeOut(duration: 0.14)) {
                state.isUnpinVisible = false
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.state.isUnpinVisible else { return }
                self.unpinPanel.alphaValue = 0
                self.unpinPanel.orderOut(nil)
            }
            unpinHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        } else {
            state.isUnpinVisible = false
            unpinPanel.alphaValue = 0
            unpinPanel.orderOut(nil)
        }
    }

    private func showUnpinPoofEffect(atAppKitPoint center: CGPoint, item: StageAppItem, icon: NSImage, action: IslandDropZoneAction) {
        poofHideWork?.cancel()
        poofHideWork = nil

        let half = poofPanelSide * 0.5
        let rect = CGRect(x: center.x - half, y: center.y - half, width: poofPanelSide, height: poofPanelSide).integral
        poofPanel.setFrame(rect, display: true)
        poofPanel.contentView?.frame = NSRect(origin: .zero, size: rect.size)

        state.poofAction = action
        state.poofIcon = icon
        state.poofPalette = AppIconColorExtractor.shared.palette(for: icon, cacheKey: item.bundleIdentifier)
        state.poofStartUptime = ProcessInfo.processInfo.systemUptime
        state.poofActive = true

        poofPanel.alphaValue = 1
        poofPanel.orderFrontRegardless()

        let duration: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.36 : 0.80
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.state.poofActive = false
            self.state.poofIcon = nil
            self.poofPanel.alphaValue = 0
            self.poofPanel.orderOut(nil)
        }
        poofHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancelDrag()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in
                    self?.cancelDrag()
                }
            }
        }
        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            if let self, self.activeItem != nil {
                self.endDrag(mouseAppKit: NSEvent.mouseLocation)
                NSCursor.arrow.set()
            }
            return event
        }
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor in
                if let self, self.activeItem != nil {
                    self.endDrag(mouseAppKit: NSEvent.mouseLocation)
                    NSCursor.arrow.set()
                }
            }
        }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeItem != nil else { return }
                if !CGEventSource.buttonState(.hidSystemState, button: .left) {
                    self.endDrag(mouseAppKit: NSEvent.mouseLocation)
                    NSCursor.arrow.set()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatchdogTimer = timer
    }

    private func removeEscapeMonitor() {
        dragWatchdogTimer?.invalidate()
        dragWatchdogTimer = nil
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        if let localMouseUpMonitor {
            NSEvent.removeMonitor(localMouseUpMonitor)
            self.localMouseUpMonitor = nil
        }
        if let globalMouseUpMonitor {
            NSEvent.removeMonitor(globalMouseUpMonitor)
            self.globalMouseUpMonitor = nil
        }
    }
}

// MARK: - Overlay SwiftUI Views

private struct IslandDragGhostView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: IslandDragOverlayState

    var body: some View {
        ZStack {
            if let icon = state.draggedIcon {
                let isArmed = state.armedAction != .none
                let isQuitArmed = state.armedAction == .quit
                let dangerColor = isQuitArmed
                    ? Color(red: 0.90, green: 0.16, blue: 0.24)
                    : Color(red: 0.96, green: 0.45, blue: 0.15)
                let scale: CGFloat = isArmed ? 0.78 : 1.08
                let tilt: Double = isArmed ? -8.0 : state.ghostTiltDegrees
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 50, height: 50)
                        .saturation(isArmed ? 0.68 : 1.0)
                        .overlay {
                            if isArmed {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(dangerColor.opacity(0.26))
                            }
                        }
                        .shadow(
                            color: isArmed
                                ? dangerColor.opacity(0.45)
                                : Color.black.opacity(0.32),
                            radius: isArmed ? 10 : 8,
                            y: 4
                        )

                    if isArmed {
                        Image(systemName: isQuitArmed ? "power.circle.fill" : "minus.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white, dangerColor)
                            .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                            .offset(x: 4, y: 4)
                            .transition(.scale.combined(with: .opacity))
                    } else if let split = state.activeSplitTarget {
                        Image(systemName: split.symbolName)
                            // Replace only the glyph immediately. The badge and preview still spring.
                            .transaction { $0.animation = nil }
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4.5)
                            .background(Circle().fill(Color.accentColor))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .offset(x: 4, y: 4)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .scaleEffect(scale)
                .rotationEffect(.degrees(tilt))
                .animation(.spring(response: 0.20, dampingFraction: 0.72), value: state.armedAction)
                .animation(.spring(response: 0.18, dampingFraction: 0.78), value: state.activeSplitTarget)
                .overlay {
                    if let title = state.draggedWindowTitle, !title.isEmpty {
                        let isDarkPill = state.islandTheme != .appleGlass || colorScheme == .dark
                        Text(title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(iRingDesignTokens.inkPrimary(dark: isDarkPill))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background {
                                iRingRoundedGlassSurface(
                                    cornerRadius: 999,
                                    theme: state.islandTheme,
                                    glassOpacity: state.glassOpacity,
                                    isCompanion: true
                                )
                            }
                            .clipShape(Capsule(style: .continuous))
                            .shadow(color: .black.opacity(isDarkPill ? 0.30 : 0.14), radius: 4, y: 2)
                            .frame(maxWidth: 158)
                            .offset(y: 38)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct IslandUnpinDropZoneView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: IslandDragOverlayState

    private let orbSide: CGFloat = 46
    private let orbGap: CGFloat = 12

    @ViewBuilder
    private func actionOrb(
        symbol: String,
        armedSymbol: String,
        idleSymbolColor: Color,
        armedTopColor: Color,
        armedBottomColor: Color,
        isDarkSurface: Bool,
        armed: Bool
    ) -> some View {
        ZStack {
            if armed {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [armedTopColor, armedBottomColor],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.78),
                                        Color.white.opacity(0.28)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.25
                            )
                    )
            } else {
                iRingRoundedGlassSurface(
                    cornerRadius: 999,
                    theme: state.islandTheme,
                    glassOpacity: state.glassOpacity,
                    isCompanion: false
                )
                Circle()
                    .fill(isDarkSurface ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                    .padding(5)
            }

            Image(systemName: armed ? armedSymbol : symbol)
                .font(.system(size: armed ? 17.5 : 16.5, weight: armed ? .bold : .semibold))
                .foregroundStyle(armed ? Color.white : idleSymbolColor)
                .symbolEffect(.bounce, value: armed)
        }
        .frame(width: orbSide, height: orbSide)
        .shadow(
            color: armed
                ? armedBottomColor.opacity(isDarkSurface ? 0.52 : 0.44)
                : Color.black.opacity(isDarkSurface ? 0.38 : 0.16),
            radius: armed ? 13 : 9,
            y: armed ? 4 : 3
        )
        .scaleEffect(armed ? 1.14 : 1.0)
        .animation(.spring(response: 0.20, dampingFraction: 0.74), value: armed)
    }

    var body: some View {
        let canUnpin = state.canUnpinDraggedItem
        let canQuit = state.canQuitDraggedItem
        let dualMode = canUnpin && canQuit
        let unpinArmed = state.armedAction == .unpin
        let quitArmed = state.armedAction == .quit
        let isDarkSurface = (state.islandTheme == .obsidian) || (colorScheme == .dark)

        let unpinIdleInk = iRingDesignTokens.inkPrimary(dark: isDarkSurface).opacity(0.84)
        let quitIdleInk = Color(red: 0.95, green: 0.27, blue: 0.30).opacity(isDarkSurface ? 0.92 : 0.84)

        let unpinTop = Color(red: 1.00, green: 0.58, blue: 0.16)
        let unpinBot = Color(red: 0.94, green: 0.36, blue: 0.14)
        let quitTop = Color(red: 1.00, green: 0.31, blue: 0.35)
        let quitBot = Color(red: 0.86, green: 0.14, blue: 0.24)

        ZStack {
            if dualMode {
                Group {
                    if state.islandEdge.isVertical {
                        VStack(spacing: orbGap) {
                            actionOrb(
                                symbol: "pin.slash",
                                armedSymbol: "pin.slash.fill",
                                idleSymbolColor: unpinIdleInk,
                                armedTopColor: unpinTop,
                                armedBottomColor: unpinBot,
                                isDarkSurface: isDarkSurface,
                                armed: unpinArmed
                            )
                            actionOrb(
                                symbol: "power",
                                armedSymbol: "power",
                                idleSymbolColor: quitIdleInk,
                                armedTopColor: quitTop,
                                armedBottomColor: quitBot,
                                isDarkSurface: isDarkSurface,
                                armed: quitArmed
                            )
                        }
                    } else {
                        HStack(spacing: orbGap) {
                            actionOrb(
                                symbol: "pin.slash",
                                armedSymbol: "pin.slash.fill",
                                idleSymbolColor: unpinIdleInk,
                                armedTopColor: unpinTop,
                                armedBottomColor: unpinBot,
                                isDarkSurface: isDarkSurface,
                                armed: unpinArmed
                            )
                            actionOrb(
                                symbol: "power",
                                armedSymbol: "power",
                                idleSymbolColor: quitIdleInk,
                                armedTopColor: quitTop,
                                armedBottomColor: quitBot,
                                isDarkSurface: isDarkSurface,
                                armed: quitArmed
                            )
                        }
                    }
                }
                .scaleEffect(state.isUnpinVisible ? 1.0 : 0.72)
                .opacity(state.isUnpinVisible ? 1.0 : 0.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.80), value: state.isUnpinVisible)
            } else if canUnpin {
                actionOrb(
                    symbol: "pin.slash",
                    armedSymbol: "pin.slash.fill",
                    idleSymbolColor: unpinIdleInk,
                    armedTopColor: unpinTop,
                    armedBottomColor: unpinBot,
                    isDarkSurface: isDarkSurface,
                    armed: unpinArmed
                )
                .scaleEffect(state.isUnpinVisible ? 1.0 : 0.72)
                .opacity(state.isUnpinVisible ? 1.0 : 0.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.80), value: state.isUnpinVisible)
            } else if canQuit {
                actionOrb(
                    symbol: "power",
                    armedSymbol: "power",
                    idleSymbolColor: quitIdleInk,
                    armedTopColor: quitTop,
                    armedBottomColor: quitBot,
                    isDarkSurface: isDarkSurface,
                    armed: quitArmed
                )
                .scaleEffect(state.isUnpinVisible ? 1.0 : 0.72)
                .opacity(state.isUnpinVisible ? 1.0 : 0.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.80), value: state.isUnpinVisible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct IslandDragSplitPreviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    let state: IslandDragOverlayState

    private var previewMaterial: Material {
        switch coordinator.settings.glassStyle {
        case .clear: return .ultraThinMaterial
        case .regular: return .regularMaterial
        case .frosted: return .thickMaterial
        }
    }

    var body: some View {
        let palette = LoopThemeColors.colors(
            for: coordinator.settings,
            adaptiveIcon: state.draggedIcon,
            adaptiveCacheKey: state.draggedItem?.bundleIdentifier
        )
        let radius = CGFloat(coordinator.settings.previewCornerRadius)
        let borderW = CGFloat(coordinator.settings.previewBorderThickness)
        let targetRect = state.previewTargetRectLocal

        GeometryReader { _ in
            let isDark = (colorScheme == .dark)
            if targetRect.width > 12, targetRect.height > 12 {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(previewMaterial)
                        .overlay(
                            Group {
                                if isDark {
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(Color.black.opacity(0.32))
                                }
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [palette.primary.opacity(0.14), palette.secondary.opacity(0.07)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        )

                    if let item = state.draggedItem, let icon = state.draggedIcon {
                        VStack(spacing: 10) {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 60, height: 60)
                                .shadow(color: .black.opacity(0.24), radius: 8, y: 3)

                            Text(item.displayName)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                        }
                        .padding(16)
                    }

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.white.opacity(isDark ? 0.14 : 0.26), lineWidth: 1)

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        // One colour: a gradient here is drawn into a bitmap the size of the whole preview.
                        .strokeBorder(
                            coordinator.settings.radialTheme == .appleGlass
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

private struct IslandUnpinPoofView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: IslandDragOverlayState

    private static func noise(_ i: Int, _ salt: Int) -> Double {
        let x = sin(Double(i * 173 + salt * 317) * 12.9898) * 43758.5453
        return x - floor(x)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !state.poofActive)) { _ in
            let elapsed = max(0.0, ProcessInfo.processInfo.systemUptime - state.poofStartUptime)
            let brandPrimary = Color(
                red: state.poofPalette.primary.red,
                green: state.poofPalette.primary.green,
                blue: state.poofPalette.primary.blue
            )
            let brandSecondary = Color(
                red: state.poofPalette.secondary.red,
                green: state.poofPalette.secondary.green,
                blue: state.poofPalette.secondary.blue
            )
            let coral = Color(red: 1.0, green: 0.34, blue: 0.28)

            ZStack {
                if state.poofActive {
                    if !reduceMotion {
                        Canvas { ctx, size in
                            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

                            // 1. Dual expanding shockwave rings (0.04s .. 0.58s)
                            let ringLife = 0.54
                            let ringElapsed = elapsed - 0.04
                            if ringElapsed >= 0 && ringElapsed < ringLife {
                                let t = ringElapsed / ringLife
                                let eased = 1.0 - pow(1.0 - t, 3.0)
                                let fade = pow(1.0 - t, 1.5)
                                let r1 = CGFloat(14.0 + 78.0 * eased)
                                let path1 = Path(ellipseIn: CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2))
                                ctx.stroke(path1, with: .color(coral.opacity(0.75 * fade)), style: StrokeStyle(lineWidth: CGFloat(2.8 * (1.0 - t * 0.6))))

                                let r2 = CGFloat(10.0 + 58.0 * pow(eased, 0.85))
                                let path2 = Path(ellipseIn: CGRect(x: center.x - r2, y: center.y - r2, width: r2 * 2, height: r2 * 2))
                                ctx.stroke(path2, with: .color(Color.white.opacity(0.65 * fade)), style: StrokeStyle(lineWidth: CGFloat(1.6 * (1.0 - t * 0.7))))
                            }

                            // 2. 9 macOS-style soft poof smoke puffs (0.05s .. 0.64s)
                            let puffLife = 0.59
                            let puffElapsed = elapsed - 0.05
                            if puffElapsed >= 0 && puffElapsed < puffLife {
                                let t = puffElapsed / puffLife
                                let eased = 1.0 - pow(1.0 - t, 2.6)
                                let fade = pow(1.0 - t, 1.35)
                                ctx.drawLayer { layer in
                                    layer.addFilter(.blur(radius: 4.5 + CGFloat(t * 4.5)))
                                    for idx in 0..<9 {
                                        let baseAngle = Double(idx) / 9.0 * 2.0 * .pi + (Self.noise(idx, 1) - 0.5) * 0.35
                                        let dist = (14.0 + Self.noise(idx, 2) * 34.0) * eased
                                        let rise = CGFloat(-10.0 * t * (0.6 + Self.noise(idx, 3)))
                                        let px = center.x + CGFloat(cos(baseAngle) * dist)
                                        let py = center.y + CGFloat(sin(baseAngle) * dist) + rise
                                        let r = CGFloat((10.0 + Self.noise(idx, 4) * 9.0) * (0.70 + 0.55 * eased))
                                        let puffRect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
                                        let tint = (idx % 3 == 0) ? coral : ((idx % 2 == 0) ? Color.white : brandPrimary)
                                        layer.fill(Path(ellipseIn: puffRect), with: .color(tint.opacity(0.46 * fade)))
                                    }
                                }
                            }

                            // 3. 18 brand-colored + coral sparkles & shards (0.04s .. 0.66s)
                            let sparkLife = 0.62
                            let sparkElapsed = elapsed - 0.04
                            if sparkElapsed >= 0 && sparkElapsed < sparkLife {
                                let t = sparkElapsed / sparkLife
                                let fade = pow(1.0 - t, 1.45)
                                for idx in 0..<18 {
                                    let angle = Double(idx) / 18.0 * 2.0 * .pi + (Self.noise(idx, 11) - 0.5) * 0.28
                                    let speed = 64.0 + Self.noise(idx, 13) * 86.0
                                    let drag = 5.4
                                    let dist = 10.0 + speed * (1.0 - exp(-drag * sparkElapsed)) / drag
                                    let gravity = CGFloat(14.0 * sparkElapsed * sparkElapsed)
                                    let pt = CGPoint(
                                        x: center.x + CGFloat(cos(angle) * dist),
                                        y: center.y + CGFloat(sin(angle) * dist) + gravity
                                    )
                                    let sz = CGFloat((2.6 + Self.noise(idx, 17) * 3.0) * (1.0 - t * 0.55))
                                    let fill: Color = switch idx % 4 {
                                    case 0: brandPrimary
                                    case 1: coral
                                    case 2: brandSecondary
                                    default: .white
                                    }
                                    if idx % 2 == 0 {
                                        ctx.fill(
                                            Path(ellipseIn: CGRect(x: pt.x - sz, y: pt.y - sz, width: sz * 2, height: sz * 2)),
                                            with: .color(fill.opacity(0.92 * fade))
                                        )
                                    } else {
                                        var diamond = Path()
                                        diamond.move(to: CGPoint(x: pt.x, y: pt.y - sz * 1.4))
                                        diamond.addLine(to: CGPoint(x: pt.x + sz * 1.1, y: pt.y))
                                        diamond.addLine(to: CGPoint(x: pt.x, y: pt.y + sz * 1.4))
                                        diamond.addLine(to: CGPoint(x: pt.x - sz * 1.1, y: pt.y))
                                        diamond.closeSubpath()
                                        ctx.fill(diamond, with: .color(fill.opacity(0.92 * fade)))
                                    }
                                }
                            }
                        }

                        // 4. Icon quick pop + implode spin (0.00s .. 0.16s)
                        if let icon = state.poofIcon, elapsed < 0.17 {
                            let t = min(1.0, elapsed / 0.16)
                            let scale: CGFloat = t < 0.28
                                ? CGFloat(0.84 + 0.28 * (t / 0.28))
                                : CGFloat(max(0.08, 1.12 * (1.0 - (t - 0.28) / 0.72)))
                            let opacity = t < 0.28 ? 1.0 : max(0.0, 1.0 - (t - 0.28) / 0.72)
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 44, height: 44)
                                .scaleEffect(scale)
                                .rotationEffect(.degrees(t * 36.0))
                                .opacity(opacity)
                        }
                    }

                    // 5. Confirmation toast pill springing upward (0.08s .. 0.76s)
                    let pillLife = reduceMotion ? 0.34 : 0.68
                    let pillStart = reduceMotion ? 0.0 : 0.08
                    let pillElapsed = elapsed - pillStart
                    if pillElapsed >= 0 && pillElapsed < pillLife {
                        let t = pillElapsed / pillLife
                        let enter = min(1.0, t / 0.22)
                        let exit = t > 0.68 ? max(0.0, 1.0 - (t - 0.68) / 0.32) : 1.0
                        let rise = reduceMotion ? 0.0 : (-18.0 - 20.0 * (1.0 - pow(1.0 - min(1.0, t * 1.5), 2.5)))

                        HStack(spacing: 5) {
                            Image(systemName: state.poofAction == .quit ? "power.circle.fill" : "pin.slash.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(coral)
                            Text(state.poofAction == .quit ? L10n.t("已退出应用", "App Quit") : L10n.t("已取消固定", "Unpinned"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(coral.opacity(0.45), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        .scaleEffect(0.84 + 0.16 * enter)
                        .opacity(enter * exit)
                        .offset(y: CGFloat(rise))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
