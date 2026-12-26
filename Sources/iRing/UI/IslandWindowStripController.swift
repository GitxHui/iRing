import iRingCore
import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Window Spotlight Overlay Controller

@MainActor
private final class WindowSpotlightState: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var isDark: Bool = false
}

@MainActor
public final class WindowSpotlightOverlayController {
    private let panel: NSPanel
    private let state = WindowSpotlightState()
    private let shadowPad: CGFloat = 16
    private var hideWork: DispatchWorkItem?

    public init() {
        self.panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none

        let hosting = NSHostingView(rootView: WindowSpotlightFrameView(state: state, shadowPad: shadowPad))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
    }

    public func show(frameQuartz: CGRect, isDark: Bool) {
        guard !frameQuartz.isEmpty, frameQuartz.width >= 40, frameQuartz.height >= 40 else {
            hide(animated: false)
            return
        }
        hideWork?.cancel()
        hideWork = nil

        let primaryH = DisplayGeometry.primaryScreenHeight()
        let appKitTarget = DisplayGeometry.quartzToAppKit(frameQuartz, primaryHeight: primaryH)
        let paddedFrame = appKitTarget.insetBy(dx: -shadowPad, dy: -shadowPad).integral

        state.isDark = isDark
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(paddedFrame, display: true)
            }
            panel.contentView?.frame = NSRect(origin: .zero, size: paddedFrame.size)
        } else {
            panel.setFrame(paddedFrame, display: true)
            panel.contentView?.frame = NSRect(origin: .zero, size: paddedFrame.size)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        state.isVisible = true
    }

    public func hide(animated: Bool) {
        hideWork?.cancel()
        hideWork = nil
        state.isVisible = false
        guard panel.isVisible else { return }
        if !animated {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.isVisible else { return }
            self.panel.alphaValue = 0
            self.panel.orderOut(nil)
            self.hideWork = nil
        }
        hideWork = work
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: work)
    }
}

private struct WindowSpotlightFrameView: View {
    @ObservedObject var state: WindowSpotlightState
    let shadowPad: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let strokeColor = state.isDark
            ? Color(red: 0.24, green: 0.65, blue: 1.0)
            : Color.accentColor
        ZStack {
            shape
                .fill(strokeColor.opacity(0.07))
            shape
                .strokeBorder(strokeColor.opacity(0.90), lineWidth: 2.4)
                .shadow(color: strokeColor.opacity(0.38), radius: 10)
        }
        .padding(shadowPad)
        .opacity(state.isVisible ? 1 : 0)
        .animation(.easeOut(duration: 0.14), value: state.isVisible)
    }
}

// MARK: - Window Strip State & Panel

@MainActor
final class IslandWindowStripState: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var appearProgress: CGFloat = 0
    @Published var activeApp: StageAppItem? = nil
    @Published var windows: [AppWindowItem] = []
    @Published var hoveredWindowID: String? = nil
    @Published var keyboardSelectedWindowID: String? = nil
    @Published var isKeyboardFocused: Bool = false
    @Published var placement: WindowStripPlacement = .above
    @Published var anchorRatioX: CGFloat = 0.5
    @Published var anchorRatioY: CGFloat = 0.5
    @Published var visualSize: CGSize = CGSize(width: 200, height: 74)
    @Published var needsScroll: Bool = false
    @Published var isDraggingCard: Bool = false
}

private final class IslandWindowStripPanel: NSPanel {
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

// MARK: - Window Strip Controller

@MainActor
public final class IslandWindowStripController {
    private let coordinator: StageCoordinator
    private let state = IslandWindowStripState()
    public let panel: NSPanel
    private let spotlight = WindowSpotlightOverlayController()

    private var axWindowsByID: [String: AXUIElement] = [:]
    private var cardFramesInPanel: [String: CGRect] = [:]
    private var anchorIconRectAppKit: CGRect = .zero
    private var capsuleFrameAppKit: CGRect = .zero
    private var stripVisualFrameAppKit: CGRect = .zero
    private var screenVisibleAppKit: CGRect = .zero
    private var preferredEdge: DockEdgePosition? = nil

    private var pendingShowWork: DispatchWorkItem?
    private var pendingHideWork: DispatchWorkItem?
    private var sessionGeneration: UInt64 = 0
    public var wheelScrollAccumulator: CGFloat = 0
    private var lastWheelStepUptime: TimeInterval = 0

    public var onFocusWindow: ((StageAppItem, AppWindowItem, AXUIElement?) -> Void)?
    public var onCloseWindow: ((StageAppItem, AppWindowItem, AXUIElement?) -> Void)?
    public var onBeginWindowDrag: ((StageAppItem, AppWindowItem, AXUIElement?, CGPoint) -> Void)?
    public var onUpdateWindowDrag: ((CGPoint) -> Void)?
    public var onEndWindowDrag: ((CGPoint) -> Void)?
    public var onHoverTick: (() -> Void)?
    public var onDidHide: (() -> Void)?

    public var isVisible: Bool { state.isVisible }
    public var isKeyboardFocused: Bool { state.isKeyboardFocused }
    public var activeBundleID: String? { state.activeApp?.bundleIdentifier }

    public init(coordinator: StageCoordinator) {
        self.coordinator = coordinator
        self.panel = IslandWindowStripPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 104))
        setupContent()
    }

    private func setupContent() {
        let rootView = IslandWindowStripView(
            coordinator: coordinator,
            state: state,
            onTapWindow: { [weak self] win in
                guard let self, let app = self.state.activeApp else { return }
                let ax = self.axWindowsByID[win.id]
                self.onFocusWindow?(app, win, ax)
            },
            onCloseWindow: { [weak self] win in
                self?.closeWindow(id: win.id)
            },
            onBeginDragWindow: { [weak self] win, mouseAppKit in
                guard let self, let app = self.state.activeApp else { return }
                let ax = self.axWindowsByID[win.id]
                self.pendingShowWork?.cancel()
                self.pendingShowWork = nil
                self.pendingHideWork?.cancel()
                self.pendingHideWork = nil
                self.spotlight.hide(animated: false)
                withAnimation(.easeOut(duration: 0.10)) {
                    self.state.isDraggingCard = true
                }
                self.onBeginWindowDrag?(app, win, ax, mouseAppKit)
            },
            onUpdateDragWindow: { [weak self] mouseAppKit in
                self?.onUpdateWindowDrag?(mouseAppKit)
            },
            onEndDragWindow: { [weak self] mouseAppKit in
                self?.onEndWindowDrag?(mouseAppKit)
            },
            onCardHoverChanged: { [weak self] winID, hovering in
                guard let self, self.state.isVisible else { return }
                if hovering {
                    self.setHoveredWindow(id: winID)
                } else if self.state.hoveredWindowID == winID {
                    self.setHoveredWindow(id: nil)
                }
            },
            onCardFramesChanged: { [weak self] frames in
                self?.cardFramesInPanel = frames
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

    /// While filling the open side of a split, any window can be pulled in, so list those on other
    /// desktops too, but not the one already placed on the other side.
    var isPickingForSplit = false
    var placedSplitWindow: CGWindowID?

    // MARK: - Show / Hide & Debounce

    public func scheduleShowIfMultiWindow(
        for item: StageAppItem,
        anchorIconRectAppKit: CGRect,
        capsuleFrameAppKit: CGRect,
        screenVisibleAppKit: CGRect,
        preferredEdge: DockEdgePosition? = nil
    ) {
        pendingHideWork?.cancel()
        pendingHideWork = nil

        self.anchorIconRectAppKit = anchorIconRectAppKit
        self.capsuleFrameAppKit = capsuleFrameAppKit
        self.screenVisibleAppKit = screenVisibleAppKit
        self.preferredEdge = preferredEdge

        if state.isVisible && state.activeApp?.bundleIdentifier == item.bundleIdentifier {
            return
        }

        if AppWindowInspector.shouldInstantSwitchWindowStrip(
            isCurrentlyVisible: state.isVisible,
            currentBundleID: state.activeApp?.bundleIdentifier,
            nextBundleID: item.bundleIdentifier
        ) {
            pendingShowWork?.cancel()
            pendingShowWork = nil
            sessionGeneration &+= 1
            let opened = openIfMultiWindow(
                for: item,
                anchorIconRectAppKit: anchorIconRectAppKit,
                capsuleFrameAppKit: capsuleFrameAppKit,
                screenVisibleAppKit: screenVisibleAppKit,
                preferredEdge: preferredEdge,
                keyboardFocused: false,
                keepWarmOpen: true
            )
            if !opened {
                scheduleHide(delay: 0.10)
            }
            return
        }

        pendingShowWork?.cancel()
        sessionGeneration &+= 1
        let gen = sessionGeneration

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessionGeneration == gen else { return }
            self.pendingShowWork = nil
            self.openIfMultiWindow(
                for: item,
                anchorIconRectAppKit: anchorIconRectAppKit,
                capsuleFrameAppKit: capsuleFrameAppKit,
                screenVisibleAppKit: screenVisibleAppKit,
                preferredEdge: preferredEdge,
                keyboardFocused: false
            )
        }
        pendingShowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
    }

    @discardableResult
    public func openImmediatelyIfMultiWindow(
        for item: StageAppItem,
        anchorIconRectAppKit: CGRect,
        capsuleFrameAppKit: CGRect,
        screenVisibleAppKit: CGRect,
        preferredEdge: DockEdgePosition? = nil
    ) -> Bool {
        pendingHideWork?.cancel()
        pendingHideWork = nil
        pendingShowWork?.cancel()
        pendingShowWork = nil
        self.preferredEdge = preferredEdge

        if state.isVisible && state.activeApp?.bundleIdentifier == item.bundleIdentifier && !state.windows.isEmpty {
            return true
        }

        return openIfMultiWindow(
            for: item,
            anchorIconRectAppKit: anchorIconRectAppKit,
            capsuleFrameAppKit: capsuleFrameAppKit,
            screenVisibleAppKit: screenVisibleAppKit,
            preferredEdge: preferredEdge,
            keyboardFocused: false
        )
    }

    @discardableResult
    public func stepSelectionByScroll(
        rawDeltaX: CGFloat,
        rawDeltaY: CGFloat,
        precise: Bool,
        isDirectionInverted: Bool,
        isMomentum: Bool,
        isBegan: Bool
    ) -> Bool {
        guard state.isVisible, !state.windows.isEmpty else { return false }
        if isMomentum { return true }

        let isHorizontal = abs(rawDeltaX) > abs(rawDeltaY)
        let raw = isHorizontal ? rawDeltaX : rawDeltaY
        if precise {
            if isBegan {
                wheelScrollAccumulator = 0
            }
            wheelScrollAccumulator += raw
            guard abs(wheelScrollAccumulator) >= 24.0 else { return true }
        } else {
            guard abs(raw) >= 0.5 else { return true }
            wheelScrollAccumulator = raw
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastWheelStepUptime >= 0.085 else { return true }

        guard let step = AppWindowInspector.scrollStepDirection(
            rawDeltaX: isHorizontal ? wheelScrollAccumulator : 0,
            rawDeltaY: isHorizontal ? 0 : wheelScrollAccumulator,
            isDirectionInverted: isDirectionInverted
        ) else { return true }
        wheelScrollAccumulator = 0
        lastWheelStepUptime = now

        let currentID = state.hoveredWindowID ?? state.keyboardSelectedWindowID
        let currentIdx = currentID.flatMap { id in state.windows.firstIndex(where: { $0.id == id }) }
        let firstIsActiveFrontmost = state.windows.first?.isFocused == true
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == state.windows.first?.pid

        guard let nextIdx = AppWindowInspector.nextWheelSelectedWindowIndex(
            currentIndex: currentIdx,
            windowCount: state.windows.count,
            delta: step,
            firstWindowIsActiveFrontmost: firstIsActiveFrontmost
        ) else { return true }

        state.keyboardSelectedWindowID = state.windows[nextIdx].id
        state.hoveredWindowID = nil
        state.isKeyboardFocused = false
        updateSpotlightForHighlightedWindow()
        onHoverTick?()
        return true
    }

    @discardableResult
    public func enterKeyboardFocus(
        for item: StageAppItem,
        anchorIconRectAppKit: CGRect,
        capsuleFrameAppKit: CGRect,
        screenVisibleAppKit: CGRect,
        preferredEdge: DockEdgePosition? = nil
    ) -> Bool {
        pendingHideWork?.cancel()
        pendingHideWork = nil
        pendingShowWork?.cancel()
        pendingShowWork = nil
        self.preferredEdge = preferredEdge

        if state.isVisible && state.activeApp?.bundleIdentifier == item.bundleIdentifier && !state.windows.isEmpty {
            state.isKeyboardFocused = true
            let targetID = state.hoveredWindowID ?? state.keyboardSelectedWindowID ?? state.windows.first?.id
            state.keyboardSelectedWindowID = targetID
            state.hoveredWindowID = nil
            updateSpotlightForHighlightedWindow()
            onHoverTick?()
            return true
        }

        return openIfMultiWindow(
            for: item,
            anchorIconRectAppKit: anchorIconRectAppKit,
            capsuleFrameAppKit: capsuleFrameAppKit,
            screenVisibleAppKit: screenVisibleAppKit,
            preferredEdge: preferredEdge,
            keyboardFocused: true
        )
    }

    public func exitKeyboardFocus(hideStrip: Bool) {
        state.isKeyboardFocused = false
        state.keyboardSelectedWindowID = nil
        if hideStrip {
            hide(animated: true)
        } else {
            updateSpotlightForHighlightedWindow()
        }
    }

    public func stepKeyboardSelection(delta: Int) {
        guard state.isVisible, !state.windows.isEmpty else { return }
        state.isKeyboardFocused = true
        let currentID = state.keyboardSelectedWindowID ?? state.hoveredWindowID
        let nextIdx: Int
        if let currentID, let curIdx = state.windows.firstIndex(where: { $0.id == currentID }) {
            nextIdx = (curIdx + delta + state.windows.count) % state.windows.count
        } else {
            nextIdx = delta >= 0 ? 0 : (state.windows.count - 1)
        }
        state.keyboardSelectedWindowID = state.windows[nextIdx].id
        state.hoveredWindowID = nil
        updateSpotlightForHighlightedWindow()
        onHoverTick?()
    }

    public func activeHighlightedWindow() -> (item: AppWindowItem, axElement: AXUIElement?)? {
        guard state.isVisible else { return nil }
        let targetID = state.hoveredWindowID ?? state.keyboardSelectedWindowID
        guard let targetID,
              let item = state.windows.first(where: { $0.id == targetID })
        else { return nil }
        return (item, axWindowsByID[item.id])
    }

    public func closeWindow(id: String) {
        guard let app = state.activeApp,
              let idx = state.windows.firstIndex(where: { $0.id == id })
        else { return }
        let target = state.windows[idx]
        let ax = axWindowsByID[id]
        onCloseWindow?(app, target, ax)

        axWindowsByID.removeValue(forKey: id)
        var remaining = state.windows
        remaining.remove(at: idx)
        coordinator.updateCachedWindowCount(bundleID: app.bundleIdentifier, count: remaining.count)

        if remaining.count <= 1 {
            hide(animated: true)
            return
        }

        if state.hoveredWindowID == id {
            state.hoveredWindowID = nil
        }
        if state.keyboardSelectedWindowID == id {
            let clamped = min(idx, remaining.count - 1)
            state.keyboardSelectedWindowID = remaining[clamped].id
        }
        applyStripLayout(windows: remaining, animated: true)
        updateSpotlightForHighlightedWindow()
    }

    public func finishCardDragAndHide() {
        state.isDraggingCard = false
        hide(animated: false, force: true)
    }

    public func scheduleHide(delay: TimeInterval = 0.16) {
        pendingShowWork?.cancel()
        pendingShowWork = nil
        guard state.isVisible, !state.isDraggingCard else { return }
        pendingHideWork?.cancel()
        let gen = sessionGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessionGeneration == gen else { return }
            self.pendingHideWork = nil
            self.hide(animated: true)
        }
        pendingHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func hide(animated: Bool, force: Bool = false) {
        if state.isDraggingCard && !force {
            return
        }
        pendingShowWork?.cancel()
        pendingShowWork = nil
        pendingHideWork?.cancel()
        pendingHideWork = nil
        sessionGeneration &+= 1

        spotlight.hide(animated: animated)

        let wasVisible = state.isVisible || panel.isVisible
        state.hoveredWindowID = nil
        state.keyboardSelectedWindowID = nil
        state.isKeyboardFocused = false

        guard wasVisible else {
            axWindowsByID.removeAll()
            state.windows = []
            state.activeApp = nil
            return
        }

        let gen = sessionGeneration
        let speed = coordinator.settings.islandAnimationSpeed
        let shouldAnimate = animated && !speed.isInstant && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if shouldAnimate {
            let fadeDuration = max(0.08, 0.12 * speed.springScale)
            withAnimation(.easeOut(duration: fadeDuration)) {
                state.appearProgress = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeDuration + 0.02) { [weak self] in
                guard let self, self.sessionGeneration == gen else { return }
                self.finalizeHide()
            }
        } else {
            state.appearProgress = 0
            finalizeHide()
        }
    }

    private func finalizeHide() {
        state.isDraggingCard = false
        state.isVisible = false
        state.activeApp = nil
        state.windows = []
        axWindowsByID.removeAll()
        cardFramesInPanel.removeAll()
        wheelScrollAccumulator = 0
        lastWheelStepUptime = 0
        panel.orderOut(nil)
        onDidHide?()
    }

    // MARK: - Geometry & Pointer Routing

    public func containsPanelPoint(_ appKitPoint: CGPoint) -> Bool {
        !state.isDraggingCard && state.isVisible && panel.isVisible && panel.frame.contains(appKitPoint)
    }

    public func containsVisualPoint(_ appKitPoint: CGPoint) -> Bool {
        !state.isDraggingCard && state.isVisible && stripVisualFrameAppKit.insetBy(dx: -8, dy: -8).contains(appKitPoint)
    }

    public func isInSafeCorridor(_ appKitPoint: CGPoint) -> Bool {
        guard state.isVisible else { return false }
        return AppWindowInspector.isPointInSafeCorridor(
            point: appKitPoint,
            anchorIconRectAppKit: anchorIconRectAppKit,
            stripVisualFrameAppKit: stripVisualFrameAppKit,
            placement: state.placement
        )
    }

    public func handlePointerMoved(mouseAppKit: CGPoint) {
        guard state.isVisible else { return }
        pendingHideWork?.cancel()
        pendingHideWork = nil

        let pFrame = panel.frame
        let localPoint = CGPoint(x: mouseAppKit.x - pFrame.minX, y: pFrame.maxY - mouseAppKit.y)
        var bestID: String?
        for (winID, rect) in cardFramesInPanel {
            if rect.insetBy(dx: -2, dy: -4).contains(localPoint) {
                bestID = winID
                break
            }
        }
        setHoveredWindow(id: bestID)
    }

    public func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard state.isVisible, event.window === panel else { return event }
        let consumed = stepSelectionByScroll(
            rawDeltaX: event.scrollingDeltaX,
            rawDeltaY: event.scrollingDeltaY,
            precise: event.hasPreciseScrollingDeltas,
            isDirectionInverted: event.isDirectionInvertedFromDevice,
            isMomentum: !event.momentumPhase.isEmpty,
            isBegan: event.phase.contains(.began)
        )
        return consumed ? nil : event
    }

    // MARK: - Private Helpers

    @discardableResult
    private func openIfMultiWindow(
        for item: StageAppItem,
        anchorIconRectAppKit: CGRect,
        capsuleFrameAppKit: CGRect,
        screenVisibleAppKit: CGRect,
        preferredEdge: DockEdgePosition? = nil,
        keyboardFocused: Bool,
        keepWarmOpen: Bool = false
    ) -> Bool {
        guard let pid = coordinator.runtimeInfo[item.bundleIdentifier]?.pid
            ?? AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier)?.processIdentifier
        else { return false }

        let inspected = AXWindowController.listAppWindows(
            for: pid,
            bundleID: item.bundleIdentifier,
            appName: item.displayName,
            includingOtherDesktops: isPickingForSplit,
            excluding: isPickingForSplit ? placedSplitWindow : nil
        )
        if !isPickingForSplit {
            coordinator.updateCachedWindowCount(bundleID: item.bundleIdentifier, count: inspected.count)
        }
        guard inspected.count >= 2 else {
            if !keepWarmOpen && state.isVisible {
                hide(animated: true)
            }
            return false
        }

        self.anchorIconRectAppKit = anchorIconRectAppKit
        self.capsuleFrameAppKit = capsuleFrameAppKit
        self.screenVisibleAppKit = screenVisibleAppKit
        self.preferredEdge = preferredEdge

        var axMap: [String: AXUIElement] = [:]
        var items: [AppWindowItem] = []
        for entry in inspected {
            axMap[entry.item.id] = entry.axElement
            items.append(entry.item)
        }
        axWindowsByID = axMap
        state.activeApp = item
        state.hoveredWindowID = nil
        state.isKeyboardFocused = keyboardFocused
        state.keyboardSelectedWindowID = keyboardFocused ? items.first?.id : nil

        let speed = coordinator.settings.islandAnimationSpeed
        let instant = speed.isInstant || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wasVisible = state.isVisible
        applyStripLayout(windows: items, animated: keepWarmOpen && wasVisible && !instant)

        state.isVisible = true
        if keepWarmOpen && wasVisible {
            state.appearProgress = 1.0
        } else if instant {
            state.appearProgress = 1.0
        } else {
            state.appearProgress = 0.0
            withAnimation(.spring(response: max(0.13, 0.20 * speed.springScale), dampingFraction: 1.0)) {
                state.appearProgress = 1.0
            }
        }

        updateSpotlightForHighlightedWindow()
        if keyboardFocused {
            onHoverTick?()
        }
        return true
    }

    private func applyStripLayout(windows: [AppWindowItem], animated: Bool) {
        let anchorCenter = CGPoint(x: anchorIconRectAppKit.midX, y: anchorIconRectAppKit.midY)
        let layout = AppWindowInspector.windowStripLayout(
            anchorIconCenterAppKit: anchorCenter,
            capsuleFrameAppKit: capsuleFrameAppKit,
            cardCount: windows.count,
            screenVisibleAppKit: screenVisibleAppKit,
            preferredEdge: preferredEdge
        )
        stripVisualFrameAppKit = layout.visualFrame
        state.placement = layout.placement
        state.anchorRatioX = AppWindowInspector.windowStripAnchorRatioX(
            anchorIconCenterX: anchorCenter.x,
            stripVisualFrame: layout.visualFrame
        )
        state.anchorRatioY = AppWindowInspector.windowStripAnchorRatioY(
            anchorIconCenterY: anchorCenter.y,
            stripVisualFrame: layout.visualFrame
        )
        state.needsScroll = layout.needsScroll

        let updateState = {
            self.state.windows = windows
            self.state.visualSize = layout.visualFrame.size
        }
        if animated {
            withAnimation(.spring(response: 0.18, dampingFraction: 1.0)) {
                updateState()
            }
        } else {
            updateState()
        }

        panel.setFrame(layout.panelFrame, display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: layout.panelFrame.size)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
    }

    private func setHoveredWindow(id: String?) {
        guard state.hoveredWindowID != id else { return }
        state.hoveredWindowID = id
        if id != nil {
            state.keyboardSelectedWindowID = nil
            state.isKeyboardFocused = false
            onHoverTick?()
        }
        updateSpotlightForHighlightedWindow()
    }

    private func updateSpotlightForHighlightedWindow() {
        guard state.isVisible,
              let targetID = state.hoveredWindowID ?? state.keyboardSelectedWindowID,
              let win = state.windows.first(where: { $0.id == targetID }),
              !win.isMinimized,
              win.frameQuartz.width > 40,
              win.frameQuartz.height > 40
        else {
            spotlight.hide(animated: true)
            return
        }
        let isDark: Bool = switch coordinator.settings.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        spotlight.show(frameQuartz: win.frameQuartz, isDark: isDark)
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) { return found }
        }
        return nil
    }
}

// MARK: - Window Strip SwiftUI Views

private struct WindowStripCardFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct IslandWindowStripView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: IslandWindowStripState

    let onTapWindow: (AppWindowItem) -> Void
    let onCloseWindow: (AppWindowItem) -> Void
    let onBeginDragWindow: (AppWindowItem, CGPoint) -> Void
    let onUpdateDragWindow: (CGPoint) -> Void
    let onEndDragWindow: (CGPoint) -> Void
    let onCardHoverChanged: (String, Bool) -> Void
    let onCardFramesChanged: ([String: CGRect]) -> Void

    @Namespace private var selectionNamespace

    private var isAppleGlass: Bool { coordinator.settings.dynamicIslandTheme == .appleGlass }
    private var isDarkSurface: Bool { !isAppleGlass || systemColorScheme == .dark }
    private var shadowPad: CGFloat { AppWindowInspector.WindowStripMetrics.shadowPad }
    private var cornerRadius: CGFloat { AppWindowInspector.WindowStripMetrics.outerRadius }

    var body: some View {
        let p = min(1.0, max(0.0, state.appearProgress))
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let visualW = state.visualSize.width
        let visualH = state.visualSize.height
        let offsetX: CGFloat = switch state.placement {
        case .trailing: -(1.0 - p) * 6.0
        case .leading: (1.0 - p) * 6.0
        case .above, .below: 0.0
        }
        let offsetY: CGFloat = switch state.placement {
        case .above: (1.0 - p) * 6.0
        case .below: -(1.0 - p) * 6.0
        case .leading, .trailing: 0.0
        }
        let scaleAnchor: UnitPoint = switch state.placement {
        case .above: UnitPoint(x: state.anchorRatioX, y: 1.0)
        case .below: UnitPoint(x: state.anchorRatioX, y: 0.0)
        case .trailing: UnitPoint(x: 0.0, y: state.anchorRatioY)
        case .leading: UnitPoint(x: 1.0, y: state.anchorRatioY)
        }

        ZStack {
            if state.isVisible {
                iRingRoundedGlassSurface(
                    cornerRadius: cornerRadius,
                    theme: coordinator.settings.dynamicIslandTheme,
                    glassOpacity: coordinator.settings.clampedGlassOpacity,
                    isCompanion: true
                )
                .frame(width: visualW, height: visualH)
                cardsTray(visualW: visualW, visualH: visualH)
            }
        }
        .frame(width: visualW, height: visualH)
        .clipShape(shape)
        .shadow(color: Color.black.opacity(isDarkSurface ? 0.34 : 0.16), radius: 9, y: 3)
        .padding(shadowPad)
        .scaleEffect(0.92 + 0.08 * p, anchor: scaleAnchor)
        .offset(x: offsetX, y: offsetY)
        .opacity(state.isDraggingCard ? 0 : Double(p))
        .coordinateSpace(name: "windowStripPanel")
        .onPreferenceChange(WindowStripCardFramesKey.self) { updated in
            onCardFramesChanged(updated)
        }
        .environment(\.colorScheme, isAppleGlass ? systemColorScheme : .dark)
    }

    @ViewBuilder
    private func cardsTray(visualW: CGFloat, visualH: CGFloat) -> some View {
        let highlightedID = state.hoveredWindowID ?? state.keyboardSelectedWindowID
        let appIcon = state.activeApp.map { coordinator.discovery.icon(for: $0) }
        let row = HStack(spacing: AppWindowInspector.WindowStripMetrics.cardSpacing) {
            ForEach(state.windows) { win in
                let isHighlighted = (state.hoveredWindowID == win.id || state.keyboardSelectedWindowID == win.id)
                WindowStripCardView(
                    window: win,
                    appIcon: appIcon,
                    wallpaper: DesktopWallpaper.thumbnail(forScreenID: win.screenID),
                    isHighlighted: isHighlighted,
                    isDarkSurface: isDarkSurface,
                    onTap: { onTapWindow(win) },
                    onClose: { onCloseWindow(win) },
                    onBeginDrag: { pt in onBeginDragWindow(win, pt) },
                    onUpdateDrag: onUpdateDragWindow,
                    onEndDrag: onEndDragWindow,
                    onHoverChanged: { hovering in onCardHoverChanged(win.id, hovering) }
                )
                .id(win.id)
                .background {
                    // One highlight that glides between cards instead of blinking from card to card.
                    if isHighlighted {
                        RoundedRectangle(cornerRadius: AppWindowInspector.WindowStripMetrics.cardRadius, style: .continuous)
                            .fill(isDarkSurface ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                            .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                    }
                }
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: WindowStripCardFramesKey.self,
                            value: [win.id: geo.frame(in: .named("windowStripPanel"))]
                        )
                    }
                }
            }
        }
        .padding(.horizontal, AppWindowInspector.WindowStripMetrics.outerPadX)
        .padding(.vertical, AppWindowInspector.WindowStripMetrics.outerPadY)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: highlightedID)

        if state.needsScroll {
            let activeScrollID = highlightedID
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    row
                }
                .frame(width: visualW, height: visualH)
                .onChange(of: activeScrollID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        } else {
            row
                .frame(width: visualW, height: visualH)
        }
    }
}

private struct WindowStripCardView: View {
    typealias Metrics = AppWindowInspector.WindowStripMetrics

    let window: AppWindowItem
    let appIcon: NSImage?
    let wallpaper: DesktopWallpaper
    let isHighlighted: Bool
    let isDarkSurface: Bool
    let onTap: () -> Void
    let onClose: () -> Void
    let onBeginDrag: (CGPoint) -> Void
    let onUpdateDrag: (CGPoint) -> Void
    let onEndDrag: (CGPoint) -> Void
    let onHoverChanged: (Bool) -> Void

    @State private var isPressed = false

    var body: some View {
        VStack(spacing: 0) {
            WindowMiniatureView(
                window: window,
                appIcon: appIcon,
                wallpaper: wallpaper,
                isHighlighted: isHighlighted,
                isDarkSurface: isDarkSurface
            )
            .padding(.top, Metrics.cardPad)

            HStack(spacing: 5) {
                if window.isFocused {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                }
                Text(window.displayTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, Metrics.cardPad + 2)
            .frame(height: Metrics.titleHeight)
        }
        .frame(width: Metrics.cardWidth, height: Metrics.cardHeight)
        .overlay {
            WindowCardDragTarget(
                onPressChanged: { pressed in
                    withAnimation(.spring(response: 0.16, dampingFraction: 0.78)) {
                        isPressed = pressed
                    }
                },
                onTap: onTap,
                onBeginDrag: onBeginDrag,
                onUpdateDrag: onUpdateDrag,
                onEndDrag: onEndDrag
            )
        }
        .overlay(alignment: .topLeading) {
            if isHighlighted {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.black.opacity(0.58)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(Metrics.cardPad + 5)
                .help(L10n.t("关闭此窗口", "Close Window"))
                .accessibilityLabel(L10n.t("关闭此窗口", "Close Window"))
                .transition(.opacity)
            }
        }
        .scaleEffect(isPressed ? 0.97 : 1.0)
        .help(window.displayTitle)
        .accessibilityElement(children: .contain)
        .accessibilityLabel([window.displayTitle, window.subtitleTag].compactMap { $0 }.joined(separator: ", "))
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }

    private var titleColor: Color {
        let base = isDarkSurface ? Color.white : Color.primary
        return (isHighlighted || window.isFocused) ? base : base.opacity(0.72)
    }
}

/// A small copy of the window's desktop: the real wallpaper with the window drawn where it really is.
struct WindowMiniatureView: View {
    typealias Metrics = AppWindowInspector.WindowStripMetrics

    let window: AppWindowItem
    let appIcon: NSImage?
    @ObservedObject var wallpaper: DesktopWallpaper
    let isHighlighted: Bool
    let isDarkSurface: Bool
    var size: CGSize = Metrics.previewSize
    var cornerRadius: CGFloat = Metrics.previewRadius
    var showsBadge = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack(alignment: .topLeading) {
            desktop

            if window.isMinimized {
                Color.black.opacity(0.30)
                icon(side: 34)
                    .opacity(0.92)
                    .position(x: size.width * 0.5, y: size.height * 0.5 - 6)
            } else {
                let rect = windowRect
                miniWindow(rect.size)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomTrailing) {
            if showsBadge, let badge = window.badgeText {
                Text(badge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .background(Capsule().fill(Color.black.opacity(0.52)))
                    .padding(5)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                isHighlighted
                    ? Color.accentColor
                    : (isDarkSurface ? Color.white.opacity(0.16) : Color.black.opacity(0.12)),
                lineWidth: isHighlighted ? 2 : 0.7
            )
        }
    }

    @ViewBuilder
    private var desktop: some View {
        if let image = wallpaper.image {
            Color.clear.overlay {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
        } else {
            LinearGradient(
                colors: [Color(red: 0.36, green: 0.52, blue: 0.78), Color(red: 0.52, green: 0.44, blue: 0.72)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    /// The window's real position, with a small floor so tiny windows stay readable.
    private var windowRect: CGRect {
        if window.isFullScreen { return CGRect(origin: .zero, size: size) }
        let inset: CGFloat = 5
        let area = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let source = window.normalizedRect.isEmpty
            ? CGRect(x: 0.14, y: 0.12, width: 0.72, height: 0.76)
            : window.normalizedRect
        let w = min(area.width, max(40, source.width * area.width))
        let h = min(area.height, max(30, source.height * area.height))
        return CGRect(
            x: min(area.maxX - w, area.minX + source.minX * area.width),
            y: min(area.maxY - h, area.minY + source.minY * area.height),
            width: w,
            height: h
        )
    }

    private func miniWindow(_ windowSize: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: window.isFullScreen ? 0 : 5, style: .continuous)
        let base = isDarkSurface ? Color(white: 0.16) : Color.white
        let barHeight: CGFloat = 9
        let iconSide = min(30, windowSize.width * 0.55, (windowSize.height - barHeight) * 0.68)

        return VStack(spacing: 0) {
            HStack(spacing: 2.5) {
                ForEach([Color.red, .yellow, .green], id: \.self) { light in
                    Circle().fill(light.opacity(0.85)).frame(width: 3, height: 3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(height: barHeight)
            .background((isDarkSurface ? Color.white : Color.black).opacity(0.06))

            icon(side: iconSide)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(base.opacity(0.88))
        .clipShape(shape)
        .overlay(shape.strokeBorder((isDarkSurface ? Color.white : Color.black).opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.30), radius: 4, y: 2)
    }

    @ViewBuilder
    private func icon(side: CGFloat) -> some View {
        if let appIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: side, height: side)
        }
    }
}

private struct WindowCardDragTarget: NSViewRepresentable {
    let onPressChanged: (Bool) -> Void
    let onTap: () -> Void
    let onBeginDrag: (CGPoint) -> Void
    let onUpdateDrag: (CGPoint) -> Void
    let onEndDrag: (CGPoint) -> Void

    func makeNSView(context: Context) -> WindowCardDragNSView {
        let view = WindowCardDragNSView()
        view.onPressChanged = onPressChanged
        view.onTap = onTap
        view.onBeginDrag = onBeginDrag
        view.onUpdateDrag = onUpdateDrag
        view.onEndDrag = onEndDrag
        return view
    }

    func updateNSView(_ nsView: WindowCardDragNSView, context: Context) {
        nsView.onPressChanged = onPressChanged
        nsView.onTap = onTap
        nsView.onBeginDrag = onBeginDrag
        nsView.onUpdateDrag = onUpdateDrag
        nsView.onEndDrag = onEndDrag
    }
}

private final class WindowCardDragNSView: NSView {
    var onPressChanged: ((Bool) -> Void)?
    var onTap: (() -> Void)?
    var onBeginDrag: ((CGPoint) -> Void)?
    var onUpdateDrag: ((CGPoint) -> Void)?
    var onEndDrag: ((CGPoint) -> Void)?

    private var downMouseAppKit: NSPoint?
    private var hasStartedDrag = false

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downMouseAppKit = NSEvent.mouseLocation
        hasStartedDrag = false
        onPressChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downMouseAppKit else { return }
        let current = NSEvent.mouseLocation
        if !hasStartedDrag {
            guard hypot(current.x - start.x, current.y - start.y) >= 6.0 else { return }
            hasStartedDrag = true
            onPressChanged?(false)
            NSCursor.closedHand.set()
            onBeginDrag?(current)
            return
        }
        onUpdateDrag?(current)
    }

    override func mouseUp(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        let didDrag = hasStartedDrag
        downMouseAppKit = nil
        hasStartedDrag = false
        onPressChanged?(false)
        if didDrag {
            NSCursor.arrow.set()
            onEndDrag?(current)
        } else {
            onTap?()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && hasStartedDrag {
            downMouseAppKit = nil
            hasStartedDrag = false
            onPressChanged?(false)
            NSCursor.arrow.set()
            onEndDrag?(NSEvent.mouseLocation)
        }
    }
}
