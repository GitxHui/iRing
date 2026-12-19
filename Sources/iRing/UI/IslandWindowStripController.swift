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
            appName: item.displayName
        )
        coordinator.updateCachedWindowCount(bundleID: item.bundleIdentifier, count: inspected.count)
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
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: IslandWindowStripState

    let onTapWindow: (AppWindowItem) -> Void
    let onCloseWindow: (AppWindowItem) -> Void
    let onBeginDragWindow: (AppWindowItem, CGPoint) -> Void
    let onUpdateDragWindow: (CGPoint) -> Void
    let onEndDragWindow: (CGPoint) -> Void
    let onCardHoverChanged: (String, Bool) -> Void
    let onCardFramesChanged: ([String: CGRect]) -> Void

    private var isAppleGlass: Bool { coordinator.settings.dynamicIslandTheme == .appleGlass }
    private var isDarkSurface: Bool { !isAppleGlass || systemColorScheme == .dark }
    private var shadowPad: CGFloat { AppWindowInspector.WindowStripMetrics.shadowPad }
    private var cornerRadius: CGFloat { 16 }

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
        .shadow(color: Color.black.opacity(isDarkSurface ? 0.42 : 0.16), radius: 14, y: 5)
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
        let row = HStack(spacing: AppWindowInspector.WindowStripMetrics.cardSpacing) {
            ForEach(state.windows) { win in
                let isHighlighted = (state.hoveredWindowID == win.id || state.keyboardSelectedWindowID == win.id)
                WindowStripCardView(
                    window: win,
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

        if state.needsScroll {
            let activeScrollID = state.hoveredWindowID ?? state.keyboardSelectedWindowID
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
    let window: AppWindowItem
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
        let cardShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let cardFill: Color = if isHighlighted {
            isDarkSurface ? Color.white.opacity(0.15) : Color.accentColor.opacity(0.12)
        } else {
            isDarkSurface ? Color.white.opacity(0.05) : Color.black.opacity(0.04)
        }
        let borderColor: Color = if isHighlighted {
            Color.accentColor.opacity(0.85)
        } else if window.isFocused {
            isDarkSurface ? Color.white.opacity(0.24) : Color.black.opacity(0.14)
        } else {
            isDarkSurface ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
        }

        ZStack(alignment: .topTrailing) {
            HStack(spacing: 8) {
                WindowWireframeGlyph(
                    normalizedRect: window.normalizedRect,
                    isMinimized: window.isMinimized,
                    isFocused: window.isFocused,
                    isHighlighted: isHighlighted,
                    isDarkSurface: isDarkSurface
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(window.displayTitle)
                        .font(.system(size: 12, weight: (isHighlighted || window.isFocused) ? .semibold : .medium))
                        .foregroundStyle(isDarkSurface ? Color.white : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let tag = window.subtitleTag {
                        Text(tag)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(
                                window.isFocused
                                    ? Color.accentColor
                                    : (isDarkSurface ? Color.white.opacity(0.58) : Color.secondary)
                            )
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 8)
            .padding(.trailing, isHighlighted ? 22 : 8)
            .frame(
                width: AppWindowInspector.WindowStripMetrics.cardWidth,
                height: AppWindowInspector.WindowStripMetrics.cardHeight
            )
            .background(cardShape.fill(cardFill))
            .overlay(cardShape.strokeBorder(borderColor, lineWidth: isHighlighted ? 1.25 : 0.75))
            .clipShape(cardShape)
            .overlay {
                WindowCardDragTarget(
                    onPressChanged: { pressed in
                        withAnimation(.spring(response: 0.14, dampingFraction: 0.72)) {
                            isPressed = pressed
                        }
                    },
                    onTap: onTap,
                    onBeginDrag: onBeginDrag,
                    onUpdateDrag: onUpdateDrag,
                    onEndDrag: onEndDrag
                )
            }

            if isHighlighted {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(isDarkSurface ? Color.white.opacity(0.86) : Color.primary.opacity(0.76))
                        .frame(width: 16, height: 16)
                        .background(
                            Circle()
                                .fill(isDarkSurface ? Color.white.opacity(0.16) : Color.black.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .padding(5)
                .help(L10n.t("关闭此窗口 (Q)", "Close Window (Q)"))
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .scaleEffect(isPressed ? 0.96 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isHighlighted)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }
}

private struct WindowWireframeGlyph: View {
    let normalizedRect: CGRect
    let isMinimized: Bool
    let isFocused: Bool
    let isHighlighted: Bool
    let isDarkSurface: Bool

    var body: some View {
        let frameW: CGFloat = 36
        let frameH: CGFloat = 24
        let screenShape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)

        ZStack(alignment: .topLeading) {
            screenShape
                .fill(isDarkSurface ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
                .overlay(
                    screenShape.strokeBorder(
                        isDarkSurface ? Color.white.opacity(0.18) : Color.black.opacity(0.14),
                        lineWidth: 0.7
                    )
                )

            if isMinimized {
                Capsule()
                    .fill(Color.secondary.opacity(0.65))
                    .frame(width: 14, height: 3)
                    .position(x: frameW * 0.5, y: frameH - 4.5)
            } else if !normalizedRect.isEmpty {
                let inset: CGFloat = 2.5
                let innerW = frameW - inset * 2
                let innerH = frameH - inset * 2
                let boxW = max(5, normalizedRect.width * innerW)
                let boxH = max(5, normalizedRect.height * innerH)
                let boxX = inset + normalizedRect.minX * innerW
                let boxY = inset + normalizedRect.minY * innerH
                let boxFill: Color = (isHighlighted || isFocused)
                    ? Color.accentColor.opacity(0.82)
                    : (isDarkSurface ? Color.white.opacity(0.55) : Color.black.opacity(0.38))

                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .fill(boxFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                            .strokeBorder(Color.white.opacity(isDarkSurface ? 0.35 : 0.50), lineWidth: 0.5)
                    )
                    .frame(width: boxW, height: boxH)
                    .offset(x: boxX, y: boxY)
            } else {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(isDarkSurface ? Color.white.opacity(0.38) : Color.black.opacity(0.28))
                    .frame(width: frameW - 8, height: frameH - 8)
                    .position(x: frameW * 0.5, y: frameH * 0.5)
            }
        }
        .frame(width: frameW, height: frameH)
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
