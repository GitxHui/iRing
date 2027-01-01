import iRingCore
import AppKit
import Combine
import CoreGraphics
import SwiftUI
import Vortex
import os

// MARK: - Full-Saturation Loop Theme Palette

public enum LoopThemeColors {
    /// (primary, secondary). Every theme follows the same recipe as the reference blue:
    /// `primary` is the clean, vivid slice color; `secondary` is the same hue at ~70% brightness,
    /// used for the slice's inner edge and the preview-frame gradient. All primaries are mid-tone
    /// so the slice reads on both the light ring body and the dark (graphite) one.
    public static func colors(for theme: LoopAccentTheme) -> (primary: Color, secondary: Color) {
        switch theme {
        case .ocean:
            // Measured from the reference: slice #0071EC -> #0068DB, frame #0068DC -> #004FA9.
            return (
                Color(red: 0.000, green: 0.443, blue: 0.925),
                Color(red: 0.000, green: 0.310, blue: 0.663)
            )
        case .adaptiveApp:
            return systemAccentPair()
        case .system:
            return systemAccentPair()
        case .appleGlass:
            // Frosted silver-blue: quiet, but still visible on the near-white ring body.
            return (
                Color(red: 0.52, green: 0.62, blue: 0.78),
                Color(red: 0.36, green: 0.45, blue: 0.60)
            )
        case .emerald:
            return (
                Color(red: 0.07, green: 0.68, blue: 0.47),
                Color(red: 0.03, green: 0.48, blue: 0.34)
            )
        case .sunset:
            return (
                Color(red: 0.96, green: 0.38, blue: 0.22),
                Color(red: 0.76, green: 0.22, blue: 0.16)
            )
        case .nebula:
            return (
                Color(red: 0.46, green: 0.35, blue: 0.92),
                Color(red: 0.32, green: 0.23, blue: 0.70)
            )
        case .monochrome:
            // Graphite: mid-gray so it contrasts with both the light and the dark ring.
            return (
                Color(white: 0.42),
                Color(white: 0.28)
            )
        case .custom:
            let base = color(fromHex: "#0071EC")
            return (base, deeperTone(of: base))
        }
    }

    /// Resolves primary & secondary palette colors using settings (including adaptive app icon, custom ColorPicker & ringColorDepth).
    public static func colors(
        for settings: StageSettings,
        adaptiveIcon: NSImage? = nil,
        adaptiveCacheKey: String? = nil
    ) -> (primary: Color, secondary: Color) {
        let basePrimary: Color
        let baseSecondary: Color
        if settings.radialTheme == .adaptiveApp {
            if let icon = adaptiveIcon {
                let extracted = AppIconColorExtractor.shared.palette(for: icon, cacheKey: adaptiveCacheKey)
                basePrimary = Color(red: extracted.primary.red, green: extracted.primary.green, blue: extracted.primary.blue)
                baseSecondary = Color(red: extracted.secondary.red, green: extracted.secondary.green, blue: extracted.secondary.blue)
            } else {
                let fallback = colors(for: .ocean)
                basePrimary = fallback.primary
                baseSecondary = fallback.secondary
            }
        } else if settings.radialTheme == .custom {
            basePrimary = color(fromHex: settings.customRingColorHex)
            baseSecondary = deeperTone(of: basePrimary)
        } else {
            let pair = colors(for: settings.radialTheme)
            basePrimary = pair.primary
            baseSecondary = pair.secondary
        }
        let depth = min(1.0, max(0.25, settings.ringColorDepth))
        return (
            applyDepth(basePrimary, depth: depth),
            applyDepth(baseSecondary, depth: depth)
        )
    }

    public static func color(fromHex hex: String) -> Color {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return Color(red: 0.000, green: 0.443, blue: 0.925)
        }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    public static func hexString(from color: Color) -> String {
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return "#0071EC" }
        let r = max(0, min(255, Int(round(ns.redComponent * 255.0))))
        let g = max(0, min(255, Int(round(ns.greenComponent * 255.0))))
        let b = max(0, min(255, Int(round(ns.blueComponent * 255.0))))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func deeperTone(of color: Color) -> Color {
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return color }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let deep = NSColor(hue: h, saturation: min(1.0, s * 1.06), brightness: max(0.08, b * 0.68), alpha: a)
        return Color(nsColor: deep)
    }

    private static func applyDepth(_ color: Color, depth: Double) -> Color {
        guard abs(depth - 0.85) > 0.01,
              let ns = NSColor(color).usingColorSpace(.sRGB)
        else { return color }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let satScale = CGFloat(0.42 + 0.72 * depth)
        let briScale = CGFloat(1.16 - 0.24 * depth)
        let adjusted = NSColor(
            hue: h,
            saturation: min(1.0, max(0.0, s * satScale)),
            brightness: min(1.0, max(0.08, b * briScale)),
            alpha: a
        )
        return Color(nsColor: adjusted)
    }

    /// Derives the pair from the user's accent color, keeping its full saturation instead of
    /// blending with black (which made the old blue look grey and flat).
    private static func systemAccentPair() -> (primary: Color, secondary: Color) {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
            return colors(for: .ocean)
        }
        var h: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        accent.getHue(&h, saturation: &sat, brightness: &bri, alpha: &alpha)
        if sat < 0.12 {
            // Graphite accent: keep it neutral rather than inventing a hue.
            return colors(for: .monochrome)
        }
        // Same hue for both: a clean vivid tone and a ~25% deeper one (no hue drift, no black mix).
        // Tuned so the default blue accent (#007AFF) lands on the reference: ~#0071EC / ~#0054A8.
        let primary = NSColor(hue: h, saturation: min(1, sat * 1.04), brightness: bri * 0.93, alpha: 1)
        let secondary = NSColor(hue: h, saturation: min(1, sat * 1.04), brightness: bri * 0.66, alpha: 1)
        return (Color(nsColor: primary), Color(nsColor: secondary))
    }
}

// MARK: - Shared State

public enum LoopRadialMode: Equatable, Sendable {
    case appSwitcher
    case splitLayout
}

@MainActor
public final class LoopRadialState: ObservableObject {
    @Published public var isVisible: Bool = false
    @Published public var mode: LoopRadialMode = .appSwitcher
    @Published public var selectedIndex: Int? = nil
    /// Index picked on release; drives the fly-out confirmation while the ring fades away.
    @Published public var committedIndex: Int? = nil
    @Published public var lockedSplitApp: StageAppItem? = nil
    @Published public var splitSectorIndex: Int? = nil
    @Published public var wedgeRotationDegrees: Double = 0
    @Published public var anchorScreenID: String? = nil
    @Published public var sessionApps: [StageAppItem] = []
    @Published public var layoutTarget: RadialLayoutTarget = .stage
    @Published public var previewVisible: Bool = false
    @Published public var previewTargetRectLocal: CGRect = .zero
    @Published public var previewScreenFrameAppKit: CGRect = .zero
    @Published public var splitTargetPID: pid_t? = nil
    @Published public var splitTargetFrameQuartz: CGRect? = nil
    @Published public var splitTargetIcon: NSImage? = nil
    @Published public var splitTargetColorKey: String? = nil
    @Published public var isBlankAreaFillSession: Bool = false
    @Published public var pendingFillFrameQuartz: CGRect? = nil
    @Published public var customWindowScale: CGFloat = 1.0
    @Published public var isResizeModifierActiveUI: Bool = false
    @Published public var quickQuitFlashBundleID: String? = nil
    @Published public var sessionQuitBundleIDs: Set<String> = []
    @Published public var selectedAppWindows: [AppWindowItem] = []
    @Published public var selectedAppWindowIndex: Int? = nil

    public var activeSelectedWindowItem: AppWindowItem? {
        guard let idx = selectedAppWindowIndex,
              idx >= 0, idx < selectedAppWindows.count else { return nil }
        return selectedAppWindows[idx]
    }

    public init() {}
}

/// Click-through, non-activating overlay panel used for both the Loop ring and the position preview.
final class LoopOverlayPanel: NSPanel {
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

// MARK: - Controller (gesture engine + preview placement)

@MainActor
public final class LoopRadialController {
    private enum ActiveTriggerSource: Equatable {
        case none
        case mouse(buttonNumber: Int)
        case keyboardCombo
        case splitHotkey
        case optionScrollSplit
        case optionTabSplit
        case modifierHold(key: RadialModifierKey, isSplit: Bool)
    }

    private enum TriggerStartKind {
        case none
        case appSwitcher(buttonNumber: Int)
        case splitLayout(buttonNumber: Int)
        case cursorIsland
    }

    private let coordinator: StageCoordinator
    private let state = LoopRadialState()
    private let ringPanel: LoopOverlayPanel
    private let previewPanel: LoopOverlayPanel

    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var globalMonitor: Any?
    private let eventTap = SessionEventTap()
    private let capture = OSAllocatedUnfairLock(initialState: (ring: false, dock: false, button: -1, dockKey: Int64(-1), quitKey: Int64(-1), optionTab: false, threeFingers: false))
    private var visibilityObserver: AnyCancellable?
    private var cgEventTap: CFMachPort? { eventTap.port }

    private var triggerSource: ActiveTriggerSource = .none {
        didSet { updateCapturedButton(visible: state.isVisible) }
    }
    private var isHoldingTrigger = false
    private var isKeyboardLatched = false
    private var isResizeModifierHeld = false
    private var isResizeModifierLatched = false
    private var lastResizePointerAppKit: CGPoint?
    private var lastWheelResizeUptime: TimeInterval = 0
    private var scrollLock = RingScrollLock()
    private var ringSwipe = RingSwipe()
    private var splitDoubleTapArmedKeyCode: UInt16? = nil
    private var lastSplitTapKeyCode: UInt16 = 0
    private var lastSplitTapUpUptime: TimeInterval = 0
    private var keyboardPressUptime: TimeInterval = 0
    private var activeButtonNumber: Int = -1
    private var downMouseAppKit: CGPoint = .zero
    private var swallowNextRightMouseUp = false
    private var ringCenterAppKit: CGPoint = .zero
    private var holdTimer: DispatchWorkItem?
    private var sessionGeneration: UInt64 = 0
    private var sessionOnScreenWindowFrames: [pid_t: CGRect]? = nil
    private var sessionRunningPIDByBundleID: [String: pid_t]? = nil
    private var didResolveSessionOpenSlot = false
    private var sessionOpenSlot: AXWindowController.ComplementaryFillTarget? = nil
    private var pendingFillDesktop: AXWindowController.SplitDesktop?
    private var sessionFormedSplitPIDs: Set<pid_t>? = nil
    /// Latest pointer seen this session (AppKit coords); preferred over NSEvent.mouseLocation.
    var lastPointerAppKit: CGPoint?
    private var previewHideWork: DispatchWorkItem?
    private var ringHideWork: DispatchWorkItem?
    private var sessionWatchdogTimer: Timer?
    private var scrollAccumulator: CGFloat = 0
    private var lastScrollStepUptime: TimeInterval = 0
    private let deadzoneRadius: CGFloat = 22
    private let windowSpotlight = WindowSpotlightOverlayController()
    private var selectedAppAXWindowsByID: [String: AXUIElement] = [:]
    private let windowArc: RingWindowArcController
    private var windowArcWork: DispatchWorkItem?
    private var windowArcRequest: UInt64 = 0

    public init(coordinator: StageCoordinator) {
        self.coordinator = coordinator
        self.ringPanel = LoopOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 368, height: 368),
            level: .popUpMenu
        )
        self.previewPanel = LoopOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            level: NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        )

        windowArc = RingWindowArcController(coordinator: coordinator)

        ringPanel.contentView = Self.makeHost(LoopRadialRingView(coordinator: coordinator, state: state))
        previewPanel.contentView = Self.makeHost(LoopPreviewView(coordinator: coordinator, state: state))

        coordinator.onRadialKeyboardTriggerPressed = { [weak self] in
            self?.handleKeyboardComboPressed()
        }
        coordinator.onRadialKeyboardTriggerReleased = { [weak self] in
            self?.handleKeyboardComboReleased()
        }
        coordinator.onSplitRingHotkeyPressed = { [weak self] in
            self?.handleSplitHotkeyPressed()
        }
        coordinator.onSplitRingHotkeyReleased = { [weak self] in
            self?.handleSplitHotkeyReleased()
        }

        let keys = coordinator.$settings.map { ($0.effectiveCursorIslandShortcut?.keyCode, $0.optionTabAction != nil, $0.usesThreeFingersOnRing) }
            .removeDuplicates { $0 == $1 }
        visibilityObserver = state.$isVisible.combineLatest(coordinator.$isCursorIslandVisible, keys)
            .sink { [weak self] ring, dock, key in
                self?.capture.withLock {
                    $0.ring = ring
                    $0.dock = dock
                    $0.dockKey = key.0.map(Int64.init) ?? -1
                    $0.optionTab = key.1
                    $0.threeFingers = key.2
                }
                ThreeFingerReader.shared.setRunning(ring && key.2)
                self?.updateCapturedButton(visible: ring)
            }
        ThreeFingerReader.shared.onMove = { [weak self] right, up, began in
            self?.handleRingSwipe(fingers: .three, right: right, up: up, began: began)
        }
        coordinator.onEdgeDockQuitKeyChanged = { [capture] code in
            capture.withLock { $0.quitKey = code.map(Int64.init) ?? -1 }
        }
        refreshEventTapIfTrusted()
    }

    deinit {
        sessionWatchdogTimer?.invalidate()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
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

    public func cancelSessionIfNeeded() {
        guard triggerSource != .none || state.isVisible else { return }
        endTriggerSession(commit: false)
    }

    /// Opens the Loop App Ring latched and pre-targeted to fill `frameQuartz` on `screenID`.
    public func openAppRingToFill(
        frameQuartz: CGRect,
        screenID: String,
        anchorAppKit: CGPoint,
        excludingBundleID: String? = nil
    ) {
        guard coordinator.isAccessibilityTrusted else { return }
        coordinator.onCursorIslandDismissRequested?()
        coordinator.onSnapOverlaysDismissRequested?()
        if triggerSource != .none || state.isVisible {
            endTriggerSession(commit: false)
        }
        prepareTriggerSnapshot()
        downMouseAppKit = anchorAppKit
        lastPointerAppKit = anchorAppKit

        var fillApps = coordinator.ringEditorApps
        if let excludingBundleID {
            let filtered = fillApps.filter { $0.bundleIdentifier != excludingBundleID }
            if !filtered.isEmpty {
                fillApps = filtered
            }
        }
        state.sessionApps = Array(fillApps.prefix(coordinator.settings.radialMaxAppCount))

        triggerSource = .keyboardCombo
        isHoldingTrigger = false
        isKeyboardLatched = true
        activeButtonNumber = -1
        state.anchorScreenID = screenID
        pendingFillDesktop = .init(screenID: screenID)
        state.pendingFillFrameQuartz = frameQuartz
        state.mode = .appSwitcher
        state.selectedIndex = nil
        revealRing(centeredNear: anchorAppKit)
        updatePreview()
    }

    func stopInputMonitoring() {
        eventTap.invalidate()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        coordinator.setLoopEventTapActive(false)
        resetInputSession()
    }

    private func resetInputSession() {
        cancelSessionIfNeeded()
        swallowNextRightMouseUp = false
        splitDoubleTapArmedKeyCode = nil
        lastSplitTapUpUptime = 0
    }

    private func updateCapturedButton(visible: Bool) {
        if visible, case .mouse(let button) = triggerSource {
            capture.withLock { $0.button = button }
        } else {
            capture.withLock { $0.button = -1 }
        }
    }

    public func refreshEventTapIfTrusted() {
        guard coordinator.isAccessibilityTrusted, cgEventTap == nil, localMonitor == nil else { return }
        let eventTypes: [CGEventType] = [
            .otherMouseDown, .otherMouseDragged, .otherMouseUp,
            .rightMouseDown, .rightMouseDragged, .rightMouseUp,
            .leftMouseDown, .mouseMoved, .flagsChanged, .scrollWheel, .keyDown, .systemSwipe
        ]
        let mask: CGEventMask = eventTypes.reduce(0) { $0 | (1 << $1.rawValue) }

        guard eventTap.install(mask: mask, route: { [capture] type, event in
            let snapshot = capture.withLock { $0 }
            switch type {
            case .rightMouseDown: return .decide
            case .keyDown:
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                let optionTab = snapshot.optionTab && code == 48 && event.flags.contains(.maskAlternate)
                // With one of ours open, a slow answer beats closing it and typing into the app below.
                if snapshot.ring || snapshot.dock || code == snapshot.quitKey { return .decidePatiently }
                return optionTab || code == snapshot.dockKey ? .decide : .observe
            case .leftMouseDown:
                // With three-finger dragging on, macOS turns the swipe into a press.
                if snapshot.ring, snapshot.threeFingers, ThreeFingerReader.shared.hasThreeFingersDown { return .consume }
                return snapshot.ring || snapshot.dock ? .decidePatiently : .observe
            case .systemSwipe:
                return snapshot.ring && snapshot.threeFingers ? .consume : .ignore
            case .scrollWheel:
                // The ring takes every scroll, so there is no answer to wait for.
                if snapshot.ring { return .consume }
                return snapshot.dock ? .decide : .observe
            case .otherMouseDragged, .rightMouseDragged:
                let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
                return snapshot.button == button ? .consume : .observe
            default: return .observe
            }
        }, reset: { [weak self] in self?.resetInputSession() }, handler: { [weak self] type, event, decision in
            self?.processTapEvent(type, event, decision) ?? false
        }) else {
            coordinator.setLoopEventTapActive(false)
            coordinator.recordDiagnosticEvent(category: "loop_tap", detail: "CGEventTap unavailable")
            installMonitors()
            return
        }
        coordinator.setLoopEventTapActive(true)
    }

    private func processTapEvent(_ type: CGEventType, _ event: CGEvent, _ decision: TapDecision?) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            eventTap.disabled(type, coordinator: coordinator, setActive: coordinator.setLoopEventTapActive)
            resetInputSession()
            return false
        }
        guard coordinator.isAccessibilityTrusted else { return false }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        switch type {
        case .otherMouseDown:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if button >= 2 { handleTapOtherMouseDown(buttonNumber: button, flags: flags) }
        case .otherMouseDragged:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if isHoldingTrigger, triggerSource == .mouse(buttonNumber: button) {
                handlePointerMoved(quartzLocation: event.location, expectedGeneration: sessionGeneration)
            }
        case .mouseMoved:
            if isHoldingTrigger || isKeyboardLatched {
                handlePointerMoved(quartzLocation: event.location, expectedGeneration: sessionGeneration)
            }
        case .otherMouseUp:
            // Always pass button-up so NSEvent.pressedMouseButtons cannot get stuck.
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if button >= 2 { handleTapOtherMouseUp(buttonNumber: button, quartzLocation: event.location, flags: flags) }
        case .rightMouseDown:
            return handleTapRightMouseDown(flags: flags, decision: decision)
        case .rightMouseDragged:
            handleTapRightMouseDragged(quartzLocation: event.location)
        case .rightMouseUp:
            handleTapRightMouseUp(quartzLocation: event.location, flags: flags)
        case .leftMouseDown:
            if !state.isVisible { coordinator.onEdgeDockInterrupted?() }
            if tapShouldConsumeLeftClick(), decision?.resolve(true) == true {
                handleLatchedLeftClick()
            } else {
                _ = tapCancelPendingModifierHoldIfNeeded()
            }
        case .flagsChanged:
            handleModifierFlagsChanged(flags: flags, keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
        case .scrollWheel:
            let scroll = Self.extractScrollEventComponents(from: event)
            if tapSessionActive() {
                handleRingScrollComponents(
                    rawDX: scroll.rawDX, rawDY: scroll.rawDY, precise: scroll.precise,
                    isDirectionInverted: scroll.isDirectionInverted, isMomentum: scroll.isMomentum,
                    hasPhase: scroll.hasPhase, isBegan: scroll.isBegan, flags: flags
                )
                return true
            }
            guard let decision else {
                _ = tapCancelPendingModifierHoldIfNeeded()
                return false
            }
            if tapHandleCursorIslandScroll(
                rawDX: scroll.rawDX, rawDY: scroll.rawDY, precise: scroll.precise,
                isDirectionInverted: scroll.isDirectionInverted, isMomentum: scroll.isMomentum,
                isBegan: scroll.isBegan, flags: flags
            ) { return true }
            if tapShouldStartOptionScrollSplit(flags: flags), decision.resolve(true) {
                let (delta, precise) = Self.extractScrollDelta(from: event)
                beginOptionScrollSplitSession(delta: delta, precise: precise)
            } else {
                _ = tapCancelPendingModifierHoldIfNeeded()
            }
        case .keyDown:
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !state.isVisible {
                if let decision, code == coordinator.settings.quickQuitCode, !repeated,
                   flags.intersection([.control, .option, .command]).isEmpty, !coordinator.isCursorIslandVisible,
                   capture.withLock({ $0.quitKey == Int64(code) }), decision.resolve(true) {
                    _ = coordinator.onEdgeDockQuitKey?()
                    return true
                }
                coordinator.onEdgeDockInterrupted?()
            }
            guard let decision else {
                _ = tapCancelPendingModifierHoldIfNeeded()
                return false
            }
            if tapHandleCursorIslandKeyDown(code: code, isAutoRepeat: repeated, flags: flags, decision: decision) {
                return true
            }
            if tapSessionActive() {
                guard code == coordinator.settings.quickQuitCode || [48, 53, 36, 49, 123, 124, 125, 126].contains(code) else { return false }
                if code == coordinator.settings.quickQuitCode {
                    guard flags.intersection([.control, .option, .command]).isEmpty,
                          tapShouldConsumeQuickQuitKey() else { return false }
                }
                guard decision.resolve(true), !(repeated && (code == coordinator.settings.quickQuitCode || code == 48)) else { return false }
                handleKey(code)
            } else if tapShouldPromotePendingHoldWithTab(keyCode: code, flags: flags) {
                if decision.resolve(true), !repeated { promotePendingModifierHoldWithTab() }
            } else if tapShouldPromotePendingHoldToCursorIsland(keyCode: code, isAutoRepeat: repeated, flags: flags, decision: decision) {
                return true
            } else if !repeated && tapShouldStartOptionTabSplit(keyCode: code, flags: flags) {
                if decision.resolve(true) { beginOptionTabSession() }
            } else {
                _ = tapCancelPendingModifierHoldIfNeeded()
            }
        default: break
        }
        return false
    }

    private func tapShouldStartOtherMouseDown(buttonNumber: Int, flags: NSEvent.ModifierFlags) -> TriggerStartKind {
        guard !coordinator.isGlobalInterceptionPaused else { return .none }
        // Check dedicated Split Mouse Trigger FIRST so e.g. ⌥ + middle-click launches Split Ring
        // instead of App Switcher when radialTrigger is plain middleClickDrag.
        switch coordinator.settings.splitMouseTrigger {
        case .optionMiddle:
            if buttonNumber == 2 && flags.contains(.option) {
                return .splitLayout(buttonNumber: 2)
            }
        case .customMouse:
            if buttonNumber == coordinator.settings.splitCustomMouseButton
                && portableModifiers(from: flags) == coordinator.settings.splitCustomMouseModifiers {
                return .splitLayout(buttonNumber: buttonNumber)
            }
        case .optionScroll, .optionRight, .disabled:
            break
        }

        if coordinator.settings.cursorIslandEnabled {
            switch coordinator.settings.cursorIslandMouseTrigger {
            case .optionMiddle:
                if buttonNumber == 2 && flags.contains(.option) {
                    return .cursorIsland
                }
            case .customMouse:
                if buttonNumber == coordinator.settings.cursorIslandCustomMouseButton
                    && portableModifiers(from: flags) == coordinator.settings.cursorIslandCustomMouseModifiers {
                    return .cursorIsland
                }
            case .optionScroll, .optionRight, .disabled:
                break
            }
        }

        switch coordinator.settings.radialTrigger {
        case .middleClickDrag:
            return buttonNumber == 2 ? .appSwitcher(buttonNumber: 2) : .none
        case .optionMiddleClick:
            return (buttonNumber == 2 && flags.contains(.option)) ? .appSwitcher(buttonNumber: 2) : .none
        case .customMouse:
            let match = buttonNumber == coordinator.settings.radialCustomMouseButton
                && portableModifiers(from: flags) == coordinator.settings.radialCustomMouseModifiers
            return match ? .appSwitcher(buttonNumber: buttonNumber) : .none
        case .optionRightDrag, .disabled:
            return .none
        }
    }

    private func tapShouldStartRightMouseDown(flags: NSEvent.ModifierFlags) -> TriggerStartKind {
        guard !coordinator.isGlobalInterceptionPaused else { return .none }
        switch coordinator.settings.splitMouseTrigger {
        case .optionRight:
            if flags.contains(.option) {
                return .splitLayout(buttonNumber: 1)
            }
        case .customMouse:
            if coordinator.settings.splitCustomMouseButton == 1
                && portableModifiers(from: flags) == coordinator.settings.splitCustomMouseModifiers {
                return .splitLayout(buttonNumber: 1)
            }
        case .optionMiddle, .optionScroll, .disabled:
            break
        }

        if coordinator.settings.cursorIslandEnabled {
            switch coordinator.settings.cursorIslandMouseTrigger {
            case .optionRight:
                if flags.contains(.option) {
                    return .cursorIsland
                }
            case .customMouse:
                if coordinator.settings.cursorIslandCustomMouseButton == 1
                    && portableModifiers(from: flags) == coordinator.settings.cursorIslandCustomMouseModifiers {
                    return .cursorIsland
                }
            case .optionMiddle, .optionScroll, .disabled:
                break
            }
        }

        switch coordinator.settings.radialTrigger {
        case .optionRightDrag:
            return flags.contains(.option) ? .appSwitcher(buttonNumber: 1) : .none
        case .customMouse:
            let match = coordinator.settings.radialCustomMouseButton == 1
                && portableModifiers(from: flags) == coordinator.settings.radialCustomMouseModifiers
            return match ? .appSwitcher(buttonNumber: 1) : .none
        case .middleClickDrag, .optionMiddleClick, .disabled:
            return .none
        }
    }

    private func preemptPendingModifierHoldForMouseTrigger() {
        if case .modifierHold = triggerSource, !state.isVisible {
            endTriggerSession(commit: false)
        }
    }

    private func switchVisibleRingToSplitMode() {
        if state.mode == .appSwitcher && state.selectedIndex == nil {
            configureSplitCursorHitTest()
            updatePreview()
        } else {
            toggleSplitRingMode()
        }
    }

    private func handleMouseChordRightClick() {
        if coordinator.settings.mouseChordAction == .cursorIsland && coordinator.settings.cursorIslandEnabled {
            endTriggerSession(commit: false)
            coordinator.onCursorIslandSummonRequested?(nil)
            return
        }
        if !state.isVisible {
            holdTimer?.cancel()
            holdTimer = nil
            downMouseAppKit = NSEvent.mouseLocation
            configureSplitCursorHitTest()
            revealRing(centeredNear: downMouseAppKit)
            updatePreview()
        } else {
            switchVisibleRingToSplitMode()
        }
    }

    private func handleTapOtherMouseDown(buttonNumber: Int, flags: NSEvent.ModifierFlags) {
        switch tapShouldStartOtherMouseDown(buttonNumber: buttonNumber, flags: flags) {
        case .splitLayout(let b):
            if case .modifierHold(_, isSplit: false) = triggerSource, state.isVisible, state.mode == .appSwitcher {
                switchVisibleRingToSplitMode()
            } else {
                preemptPendingModifierHoldForMouseTrigger()
                beginSplitMouseSession(buttonNumber: b)
            }
        case .appSwitcher(let b):
            preemptPendingModifierHoldForMouseTrigger()
            beginTriggerSession(buttonNumber: b)
        case .cursorIsland:
            preemptPendingModifierHoldForMouseTrigger()
            coordinator.onCursorIslandSummonRequested?(nil)
        case .none:
            if case .mouse = triggerSource {
                return
            }
            _ = tapCancelPendingModifierHoldIfNeeded()
        }
    }

    private func handleTapRightMouseDown(flags: NSEvent.ModifierFlags, decision: TapDecision?) -> Bool {
        // Ergonomic two-finger mouse chord: while holding Middle-Click or a side button for the Ring,
        // tapping Right-Click triggers the configured chord action (Cursor Island or Split Ring) cleanly.
        if case .mouse(let activeBtn) = triggerSource, activeBtn != 1, isHoldingTrigger,
           coordinator.settings.mouseChordAction != .disabled {
            guard decision?.resolve(true) == true else { return false }
            swallowNextRightMouseUp = true
            handleMouseChordRightClick()
            return true
        }

        switch tapShouldStartRightMouseDown(flags: flags) {
        case .splitLayout(let b):
            guard decision?.resolve(true) == true else { return false }
            swallowNextRightMouseUp = true
            if case .modifierHold(_, isSplit: false) = triggerSource, state.isVisible, state.mode == .appSwitcher {
                switchVisibleRingToSplitMode()
            } else {
                preemptPendingModifierHoldForMouseTrigger()
                beginSplitMouseSession(buttonNumber: b)
            }
            return true
        case .appSwitcher(let b):
            decision?.resolve(false)
            preemptPendingModifierHoldForMouseTrigger()
            beginTriggerSession(buttonNumber: b)
            return false
        case .cursorIsland:
            guard decision?.resolve(true) == true else { return false }
            swallowNextRightMouseUp = true
            preemptPendingModifierHoldForMouseTrigger()
            coordinator.onCursorIslandSummonRequested?(nil)
            return true
        case .none:
            _ = tapCancelPendingModifierHoldIfNeeded()
            return false
        }
    }

    private func handleTapRightMouseDragged(quartzLocation: CGPoint) {
        let activeSession = (isHoldingTrigger || isKeyboardLatched) && triggerSource != .none
        if activeSession && (swallowNextRightMouseUp || (state.isVisible && triggerSource == .mouse(buttonNumber: 1))) {
            handlePointerMoved(quartzLocation: quartzLocation, expectedGeneration: sessionGeneration)
        }
    }

    private func handleTapRightMouseUp(quartzLocation: CGPoint, flags: NSEvent.ModifierFlags) {
        if triggerSource == .mouse(buttonNumber: 1), !isResizeModifierLatched {
            lastPointerAppKit = appKitPoint(fromQuartz: quartzLocation)
            handleMouseTriggerUp(flags: flags)
        }
        swallowNextRightMouseUp = false
    }

    private func handleTapOtherMouseUp(buttonNumber: Int, quartzLocation: CGPoint, flags: NSEvent.ModifierFlags) {
        guard case .mouse(let activeBtn) = triggerSource,
              activeBtn == buttonNumber,
              !isResizeModifierLatched
        else { return }
        lastPointerAppKit = appKitPoint(fromQuartz: quartzLocation)
        handleMouseTriggerUp(flags: flags)
    }

    private nonisolated func tapShouldStartOptionScrollSplit(flags: NSEvent.ModifierFlags) -> Bool {
        false
    }

    private nonisolated func tapShouldConsumeLeftClick() -> Bool {
        MainActor.assumeIsolated {
            state.isVisible && (isKeyboardLatched || (isHoldingTrigger && state.mode == .appSwitcher))
        }
    }

    private nonisolated func tapHandleCursorIslandKeyDown(code: Int, isAutoRepeat: Bool, flags: NSEvent.ModifierFlags, decision: TapDecision? = nil) -> Bool {
        MainActor.assumeIsolated {
            guard coordinator.isCursorIslandVisible, !coordinator.isHotkeysSuspended else { return false }
            if let shortcut = coordinator.settings.effectiveCursorIslandShortcut,
               UInt32(code) == shortcut.keyCode,
               portableModifiers(from: flags) == shortcut.modifiers {
                guard decision?.resolve(true) != false else { return false }
                if !isAutoRepeat { coordinator.onCursorIslandSummonRequested?(nil) }
                return true
            }
            // These commands always consume the key, even if focusing or closing a window takes time.
            if [36, 53, 123, 124].contains(code) || (code == coordinator.settings.quickQuitCode && flags.intersection([.control, .option, .command]).isEmpty) {
                guard decision?.resolve(true) != false else { return false }
            }
            if isAutoRepeat && code == coordinator.settings.quickQuitCode { return false }
            if coordinator.onCursorIslandKeyEvent?(code, flags) == true {
                return true
            }
            return false
        }
    }

    private nonisolated func tapHandleCursorIslandScroll(
        rawDX: CGFloat,
        rawDY: CGFloat,
        precise: Bool,
        isDirectionInverted: Bool,
        isMomentum: Bool,
        isBegan: Bool,
        flags: NSEvent.ModifierFlags
    ) -> Bool {
        MainActor.assumeIsolated {
            guard coordinator.isCursorIslandVisible else { return false }
            return coordinator.onCursorIslandScrollEvent?(
                rawDX,
                rawDY,
                precise,
                isDirectionInverted,
                isMomentum,
                isBegan,
                flags
            ) ?? false
        }
    }

    private nonisolated func tapShouldConsumeQuickQuitKey() -> Bool {
        MainActor.assumeIsolated {
            state.isVisible && state.mode == .appSwitcher && state.selectedIndex != nil
        }
    }

    private nonisolated func tapShouldPromotePendingHoldToCursorIsland(keyCode: Int, isAutoRepeat: Bool, flags: NSEvent.ModifierFlags, decision: TapDecision? = nil) -> Bool {
        MainActor.assumeIsolated {
            guard !state.isVisible,
                  !coordinator.isGlobalInterceptionPaused,
                  case .modifierHold = triggerSource,
                  let shortcut = coordinator.settings.effectiveCursorIslandShortcut,
                  UInt32(keyCode) == shortcut.keyCode,
                  portableModifiers(from: flags) == shortcut.modifiers
            else { return false }
            guard decision?.resolve(true) != false else { return false }
            if !isAutoRepeat {
                let holdFlags = flags.intersection([.control, .option, .shift, .command])
                endTriggerSession(commit: false)
                coordinator.onCursorIslandSummonRequested?(holdFlags.isEmpty ? nil : holdFlags)
            }
            return true
        }
    }

    private nonisolated func tapShouldPromotePendingHoldWithTab(keyCode: Int, flags: NSEvent.ModifierFlags) -> Bool {
        MainActor.assumeIsolated {
            guard keyCode == 48,
                  !state.isVisible,
                  !coordinator.isGlobalInterceptionPaused,
                  coordinator.settings.optionTabAction != nil,
                  flags.intersection([.control, .option, .shift, .command]) == .option
            else { return false }
            // Promote Option hold + Tab into its complementary role (App Ring <-> Split Ring).
            if case .modifierHold(let modKey, _) = triggerSource {
                return modKey == .leftOption || modKey == .rightOption
            }
            return false
        }
    }

    private nonisolated func tapShouldStartOptionTabSplit(keyCode: Int, flags: NSEvent.ModifierFlags) -> Bool {
        MainActor.assumeIsolated {
            guard keyCode == 48,
                  !state.isVisible,
                  triggerSource == .none,
                  !coordinator.isGlobalInterceptionPaused,
                  coordinator.settings.optionTabAction != nil,
                  flags.intersection([.control, .option, .shift, .command]) == .option
            else { return false }
            return true
        }
    }

    private func promotePendingModifierHoldWithTab() {
        guard !state.isVisible, case .modifierHold(_, let isSplitHold) = triggerSource else { return }
        coordinator.onCursorIslandDismissRequested?()
        holdTimer?.cancel()
        holdTimer = nil
        if isSplitHold {
            state.mode = .appSwitcher
            revealRing(centeredNear: downMouseAppKit)
        } else {
            configureSplitCursorHitTest()
            revealRing(centeredNear: downMouseAppKit)
            updatePreview()
        }
    }

    private nonisolated func tapCancelPendingModifierHoldIfNeeded() -> Bool {
        MainActor.assumeIsolated {
            splitDoubleTapArmedKeyCode = nil
            lastSplitTapUpUptime = 0
            if case .modifierHold = triggerSource, !state.isVisible {
                endTriggerSession(commit: false)
                return true
            }
            return false
        }
    }

    private nonisolated func tapSessionActive() -> Bool {
        MainActor.assumeIsolated { (isHoldingTrigger || isKeyboardLatched) && state.isVisible }
    }

    private func portableModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= CustomKeyCombo.modControl }
        if flags.contains(.option) { mask |= CustomKeyCombo.modOption }
        if flags.contains(.shift) { mask |= CustomKeyCombo.modShift }
        if flags.contains(.command) { mask |= CustomKeyCombo.modCommand }
        return mask
    }

    private static func extractScrollEventComponents(from event: CGEvent) -> (rawDX: CGFloat, rawDY: CGFloat, precise: Bool, isDirectionInverted: Bool, isMomentum: Bool, isBegan: Bool, hasPhase: Bool) {
        let precise = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let dx: CGFloat
        let dy: CGFloat
        if precise {
            var d1 = CGFloat(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            if d1 == 0 {
                d1 = CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            }
            var d2 = CGFloat(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
            if d2 == 0 {
                d2 = CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
            }
            dy = d1
            dx = d2
        } else {
            var d1 = CGFloat(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            if d1 == 0 {
                d1 = CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            }
            var d2 = CGFloat(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            if d2 == 0 {
                d2 = CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
            }
            dy = d1
            dx = d2
        }
        let isMomentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let inverted = NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice ?? false
        return (dx, dy, precise, inverted, isMomentum, phase == 1, phase != 0 || isMomentum)
    }

    private static func extractScrollDelta(from event: CGEvent) -> (delta: CGFloat, precise: Bool) {
        let c = extractScrollEventComponents(from: event)
        let raw = abs(c.rawDY) >= abs(c.rawDX) ? c.rawDY : c.rawDX
        return (c.isDirectionInverted ? -raw : raw, c.precise)
    }

    private func isResizeModifierActive(flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        false
    }

    private func latchForResizeModifier() {
        isResizeModifierLatched = true
        isResizeModifierHeld = true
        state.isResizeModifierActiveUI = true
        lastResizePointerAppKit = lastPointerAppKit ?? NSEvent.mouseLocation
        isHoldingTrigger = false
        isKeyboardLatched = true
        scrollAccumulator = 0
        stopSessionWatchdog()
    }

    func handleMouseTriggerUp(flags: NSEvent.ModifierFlags) {
        guard case .mouse = triggerSource else { return }
        if state.isVisible && (isResizeModifierHeld || isResizeModifierActive(flags: flags)) {
            latchForResizeModifier()
            return
        }
        endTriggerSession(commit: true)
    }

    private func installMonitors() {
        let mask: NSEvent.EventTypeMask = [
            .otherMouseDown, .otherMouseDragged, .otherMouseUp,
            .rightMouseDown, .rightMouseDragged, .rightMouseUp,
            .leftMouseDown,
            .mouseMoved, .scrollWheel, .flagsChanged, .keyDown
        ]

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in
                self?.handleMouseEvent(event)
            }
        }
    }

    private func matchesTrigger(_ event: NSEvent) -> TriggerStartKind {
        let optHeld = event.modifierFlags.contains(.option)
        let isRight = (event.type == .rightMouseDown)
        let btn = isRight ? 1 : event.buttonNumber
        let mods = portableModifiers(from: event.modifierFlags)

        switch coordinator.settings.splitMouseTrigger {
        case .optionMiddle:
            if !isRight && btn == 2 && optHeld { return .splitLayout(buttonNumber: 2) }
        case .optionRight:
            if isRight && optHeld { return .splitLayout(buttonNumber: 1) }
        case .customMouse:
            if coordinator.settings.splitCustomMouseButton == 1 {
                if isRight && mods == coordinator.settings.splitCustomMouseModifiers {
                    return .splitLayout(buttonNumber: 1)
                }
            } else if !isRight && btn == coordinator.settings.splitCustomMouseButton && mods == coordinator.settings.splitCustomMouseModifiers {
                return .splitLayout(buttonNumber: btn)
            }
        case .optionScroll, .disabled:
            break
        }

        if coordinator.settings.cursorIslandEnabled {
            switch coordinator.settings.cursorIslandMouseTrigger {
            case .optionMiddle:
                if !isRight && btn == 2 && optHeld { return .cursorIsland }
            case .optionRight:
                if isRight && optHeld { return .cursorIsland }
            case .customMouse:
                if coordinator.settings.cursorIslandCustomMouseButton == 1 {
                    if isRight && mods == coordinator.settings.cursorIslandCustomMouseModifiers {
                        return .cursorIsland
                    }
                } else if !isRight && btn == coordinator.settings.cursorIslandCustomMouseButton && mods == coordinator.settings.cursorIslandCustomMouseModifiers {
                    return .cursorIsland
                }
            case .optionScroll, .disabled:
                break
            }
        }

        switch coordinator.settings.radialTrigger {
        case .disabled:
            return .none
        case .middleClickDrag:
            return (!isRight && btn == 2) ? .appSwitcher(buttonNumber: 2) : .none
        case .optionMiddleClick:
            return (!isRight && btn == 2 && optHeld) ? .appSwitcher(buttonNumber: 2) : .none
        case .optionRightDrag:
            return (isRight && optHeld) ? .appSwitcher(buttonNumber: 1) : .none
        case .customMouse:
            let targetBtn = coordinator.settings.radialCustomMouseButton
            let targetMods = coordinator.settings.radialCustomMouseModifiers
            let modsMatch = mods == targetMods
            if targetBtn == 1 {
                return (isRight && modsMatch) ? .appSwitcher(buttonNumber: 1) : .none
            }
            return (!isRight && btn == targetBtn && modsMatch) ? .appSwitcher(buttonNumber: targetBtn) : .none
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard coordinator.isAccessibilityTrusted else { return }
        switch event.type {
        case .otherMouseDown, .rightMouseDown:
            if cgEventTap != nil, (event.type == .rightMouseDown || event.buttonNumber >= 2) { return }
            guard !coordinator.isGlobalInterceptionPaused else { return }
            switch matchesTrigger(event) {
            case .splitLayout(let btn):
                preemptPendingModifierHoldForMouseTrigger()
                beginSplitMouseSession(buttonNumber: btn)
            case .appSwitcher(let btn):
                preemptPendingModifierHoldForMouseTrigger()
                beginTriggerSession(buttonNumber: btn)
            case .cursorIsland:
                preemptPendingModifierHoldForMouseTrigger()
                coordinator.onCursorIslandSummonRequested?(nil)
            case .none:
                break
            }

        case .otherMouseDragged, .rightMouseDragged, .mouseMoved:
            guard cgEventTap == nil, (isHoldingTrigger || isKeyboardLatched) else { return }
            let btn = (event.type == .rightMouseDragged) ? 1 : event.buttonNumber
            if event.type != .mouseMoved {
                guard case .mouse(let activeBtn) = triggerSource, btn == activeBtn else { return }
            }
            handlePointerMoved()

        case .otherMouseUp, .rightMouseUp:
            if cgEventTap != nil, (event.type == .rightMouseUp || event.buttonNumber >= 2) { return }
            guard !isResizeModifierLatched, case .mouse(let activeBtn) = triggerSource else { return }
            let btn = (event.type == .rightMouseUp) ? 1 : event.buttonNumber
            if btn == activeBtn {
                handleMouseTriggerUp(flags: event.modifierFlags)
            }

        case .leftMouseDown:
            guard cgEventTap == nil else { return }
            if state.isVisible {
                if isKeyboardLatched || (isHoldingTrigger && state.mode == .appSwitcher) {
                    handleLatchedLeftClick()
                }
            } else {
                _ = tapCancelPendingModifierHoldIfNeeded()
            }

        case .flagsChanged:
            guard cgEventTap == nil else { return }
            handleModifierFlagsChanged(flags: event.modifierFlags, keyCode: event.keyCode)

        case .keyDown:
            guard cgEventTap == nil else { return }
            let code = Int(event.keyCode)
            if tapHandleCursorIslandKeyDown(code: code, isAutoRepeat: event.isARepeat, flags: event.modifierFlags) {
                return
            }
            if state.isVisible && (isHoldingTrigger || isKeyboardLatched) {
                if code == coordinator.settings.quickQuitCode {
                    let mods = event.modifierFlags.intersection([.control, .option, .command])
                    if mods.isEmpty && !event.isARepeat && tapShouldConsumeQuickQuitKey() {
                        handleKey(code)
                    }
                    return
                }
                if !(code == 48 && event.isARepeat) {
                    handleKey(code)
                }
                return
            }
            if tapShouldPromotePendingHoldWithTab(keyCode: code, flags: event.modifierFlags) {
                if !event.isARepeat {
                    promotePendingModifierHoldWithTab()
                }
                return
            }
            if tapShouldPromotePendingHoldToCursorIsland(keyCode: code, isAutoRepeat: event.isARepeat, flags: event.modifierFlags) {
                return
            }
            if !event.isARepeat && tapShouldStartOptionTabSplit(keyCode: code, flags: event.modifierFlags) {
                beginOptionTabSession()
                return
            }
            splitDoubleTapArmedKeyCode = nil
            lastSplitTapUpUptime = 0
            if case .modifierHold = triggerSource, !state.isVisible {
                endTriggerSession(commit: false)
                return
            }

        case .scrollWheel:
            guard cgEventTap == nil else { return }
            if tapHandleCursorIslandScroll(
                rawDX: event.scrollingDeltaX,
                rawDY: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas,
                isDirectionInverted: event.isDirectionInvertedFromDevice,
                isMomentum: !event.momentumPhase.isEmpty,
                isBegan: event.phase.contains(.began),
                flags: event.modifierFlags
            ) {
                return
            }
            if (isHoldingTrigger || isKeyboardLatched), state.isVisible {
                handleRingScrollComponents(
                    rawDX: event.scrollingDeltaX,
                    rawDY: event.scrollingDeltaY,
                    precise: event.hasPreciseScrollingDeltas,
                    isDirectionInverted: event.isDirectionInvertedFromDevice,
                    isMomentum: !event.momentumPhase.isEmpty,
                    hasPhase: !event.phase.isEmpty || !event.momentumPhase.isEmpty,
                    isBegan: event.phase.contains(.began),
                    flags: event.modifierFlags
                )
            } else if tapShouldStartOptionScrollSplit(flags: event.modifierFlags) {
                let rawDelta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                    ? event.scrollingDeltaY
                    : event.scrollingDeltaX
                let delta = event.isDirectionInvertedFromDevice ? -rawDelta : rawDelta
                beginOptionScrollSplitSession(delta: delta, precise: event.hasPreciseScrollingDeltas)
            } else {
                _ = tapCancelPendingModifierHoldIfNeeded()
            }

        default:
            break
        }
    }

    private func prepareTriggerSnapshot() {
        pendingFillDesktop = nil
        holdTimer?.cancel()
        downMouseAppKit = NSEvent.mouseLocation
        scrollAccumulator = 0
        isResizeModifierHeld = false
        isResizeModifierLatched = false
        lastResizePointerAppKit = nil
        sessionOnScreenWindowFrames = nil
        sessionRunningPIDByBundleID = nil
        didResolveSessionOpenSlot = false
        sessionOpenSlot = nil
        sessionFormedSplitPIDs = nil

        let screens = DisplayGeometry.allScreens()
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: downMouseAppKit.x, y: primaryH - downMouseAppKit.y)
        state.anchorScreenID = coordinator.settings.useScreenWithCursor
            ? DisplayGeometry.screen(containingQuartzPoint: mouseQuartz, screens: screens)?.id
            : coordinator.resolvedScreen()?.id
        sessionGeneration &+= 1
        lastPointerAppKit = nil
        state.sessionApps = coordinator.radialDisplayedApps
        state.mode = .appSwitcher
        state.selectedIndex = nil
        state.committedIndex = nil
        state.lockedSplitApp = nil
        state.splitSectorIndex = nil
        state.splitTargetPID = nil
        state.splitTargetFrameQuartz = nil
        state.splitTargetIcon = nil
        state.splitTargetColorKey = nil
        state.isBlankAreaFillSession = false
        state.pendingFillFrameQuartz = nil
        state.customWindowScale = 1.0
        state.isResizeModifierActiveUI = false
        state.layoutTarget = .stage
        clearRingWindowSelection(hideSpotlight: false)
    }

    private func configureSplitCursorHitTest() {
        state.pendingFillFrameQuartz = nil
        let primaryH = DisplayGeometry.primaryScreenHeight()
        let mouseQuartz = CGPoint(x: downMouseAppKit.x, y: primaryH - downMouseAppKit.y)
        if let hit = AXWindowController.windowOwnerAtQuartzPoint(mouseQuartz) {
            state.splitTargetPID = hit.pid
            state.splitTargetFrameQuartz = hit.frameQuartz
            state.isBlankAreaFillSession = false
            let matched = hit.bundleID.flatMap { bid in
                coordinator.apps.first(where: { $0.bundleIdentifier == bid })
            }
            if let matched {
                state.splitTargetIcon = coordinator.discovery.icon(for: matched)
                state.splitTargetColorKey = matched.bundleIdentifier
            } else {
                state.splitTargetIcon = NSRunningApplication(processIdentifier: hit.pid)?.icon
                state.splitTargetColorKey = hit.bundleID ?? "pid-\(hit.pid)"
            }
            enterSplitRingMode(targetApp: matched)
        } else {
            state.splitTargetPID = nil
            state.splitTargetFrameQuartz = nil
            state.splitTargetIcon = nil
            state.splitTargetColorKey = nil
            state.isBlankAreaFillSession = true
            enterSplitRingMode(targetApp: nil)
        }
    }

    private func beginSplitMouseSession(buttonNumber: Int) {
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        coordinator.onCursorIslandDismissRequested?()
        triggerSource = .mouse(buttonNumber: buttonNumber)
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = buttonNumber
        prepareTriggerSnapshot()
        configureSplitCursorHitTest()
        revealRing(centeredNear: downMouseAppKit)
        updatePreview()
        startSessionWatchdog()
    }

    private func beginOptionTabSession() {
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        coordinator.onCursorIslandDismissRequested?()
        triggerSource = .optionTabSplit
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = -1
        prepareTriggerSnapshot()
        if coordinator.settings.optionTabAction == .loop {
            state.mode = .appSwitcher
            revealRing(centeredNear: downMouseAppKit)
        } else {
            configureSplitCursorHitTest()
            revealRing(centeredNear: downMouseAppKit)
            updatePreview()
        }
        startSessionWatchdog()
    }

    private func beginOptionScrollSplitSession(delta: CGFloat, precise: Bool) {
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        triggerSource = .optionScrollSplit
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = -1
        prepareTriggerSnapshot()
        configureSplitCursorHitTest()
        revealRing(centeredNear: downMouseAppKit)
        updatePreview()
        handleScroll(delta: delta, precise: precise, flags: .option)
    }

    private func beginTriggerSession(buttonNumber: Int) {
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        coordinator.onCursorIslandDismissRequested?()
        triggerSource = .mouse(buttonNumber: buttonNumber)
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = buttonNumber
        prepareTriggerSnapshot()

        if buttonNumber >= 3 || coordinator.settings.radialTrigger == .optionMiddleClick {
            revealRing(centeredNear: downMouseAppKit)
        } else {
            let timer = DispatchWorkItem { [weak self] in
                guard let self, self.isHoldingTrigger, !self.state.isVisible else { return }
                self.revealRing(centeredNear: self.downMouseAppKit)
            }
            holdTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: timer)
        }
        startSessionWatchdog()
    }

    private func handleKeyboardComboPressed() {
        if state.isVisible && isKeyboardLatched {
            endTriggerSession(commit: state.selectedIndex != nil)
            return
        }
        if case .modifierHold = triggerSource, !state.isVisible {
            endTriggerSession(commit: false)
        }
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        coordinator.onCursorIslandDismissRequested?()
        triggerSource = .keyboardCombo
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = -1
        keyboardPressUptime = ProcessInfo.processInfo.systemUptime
        prepareTriggerSnapshot()
        revealRing(centeredNear: downMouseAppKit)
    }

    private func handleKeyboardComboReleased() {
        guard triggerSource == .keyboardCombo else { return }
        if state.isVisible && (isResizeModifierHeld || isResizeModifierActive()) {
            latchForResizeModifier()
            return
        }
        let held = ProcessInfo.processInfo.systemUptime - keyboardPressUptime
        if state.selectedIndex != nil || held >= 0.25 {
            endTriggerSession(commit: true)
        } else if state.isVisible {
            isKeyboardLatched = true
            isHoldingTrigger = false
            stopSessionWatchdog()
        } else {
            endTriggerSession(commit: false)
        }
    }

    private func handleSplitHotkeyPressed() {
        if state.isVisible && isKeyboardLatched && state.mode == .splitLayout {
            endTriggerSession(commit: true)
            return
        }
        if case .modifierHold = triggerSource, !state.isVisible {
            endTriggerSession(commit: false)
        }
        guard triggerSource == .none, !coordinator.isGlobalInterceptionPaused else { return }
        coordinator.onCursorIslandDismissRequested?()
        triggerSource = .splitHotkey
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = -1
        keyboardPressUptime = ProcessInfo.processInfo.systemUptime
        prepareTriggerSnapshot()
        configureSplitCursorHitTest()
        revealRing(centeredNear: downMouseAppKit)
        updatePreview()
    }

    private func handleSplitHotkeyReleased() {
        guard triggerSource == .splitHotkey else { return }
        if state.isVisible && (isResizeModifierHeld || isResizeModifierActive()) {
            latchForResizeModifier()
            return
        }
        let held = ProcessInfo.processInfo.systemUptime - keyboardPressUptime
        if state.splitSectorIndex != nil || held >= 0.25 {
            endTriggerSession(commit: true)
        } else if state.isVisible {
            isKeyboardLatched = true
            isHoldingTrigger = false
            stopSessionWatchdog()
        } else {
            endTriggerSession(commit: false)
        }
    }

    private func handleLatchedLeftClick() {
        guard state.isVisible, triggerSource != .none else { return }
        if isHoldingTrigger && state.mode == .appSwitcher {
            toggleSplitRingMode()
            return
        }
        guard isKeyboardLatched else { return }
        endTriggerSession(commit: state.mode == .splitLayout || state.selectedIndex != nil)
    }

    private func frontmostStagedAppItem() -> StageAppItem? {
        guard let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        return coordinator.apps.first(where: { $0.bundleIdentifier == bid })
    }

    private func enterSplitRingMode(targetApp: StageAppItem?) {
        clearRingWindowSelection(hideSpotlight: true)
        let speed = coordinator.settings.ringAnimationSpeed
        let anim: Animation? = speed.isInstant ? nil : .spring(response: max(0.16, speed.ringSpringResponse), dampingFraction: 0.78)
        withAnimation(anim) {
            state.mode = .splitLayout
            state.lockedSplitApp = targetApp
            state.selectedIndex = nil
            state.splitSectorIndex = nil
            state.layoutTarget = .maximize
        }
        if state.isVisible {
            coordinator.onboardingSplitRingSummonCount &+= 1
        }
        updateSplitSelection(for: lastPointerAppKit ?? NSEvent.mouseLocation)
        performHaptic(.generic)
    }

    private func toggleSplitRingMode() {
        scrollLock = RingScrollLock()
        if state.mode == .appSwitcher {
            let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
            let pickedItem: StageAppItem? = state.selectedIndex.flatMap { idx in
                idx >= 0 && idx < apps.count ? apps[idx] : nil
            } ?? frontmostStagedAppItem()
            enterSplitRingMode(targetApp: pickedItem)
        } else {
            let speed = coordinator.settings.ringAnimationSpeed
            let anim: Animation? = speed.isInstant ? nil : .spring(response: max(0.16, speed.ringSpringResponse), dampingFraction: 0.78)
            withAnimation(anim) {
                state.mode = .appSwitcher
                state.lockedSplitApp = nil
                state.splitSectorIndex = nil
                state.splitTargetPID = nil
                state.splitTargetFrameQuartz = nil
                state.splitTargetIcon = nil
                state.splitTargetColorKey = nil
                state.isBlankAreaFillSession = false
                state.pendingFillFrameQuartz = nil
                state.layoutTarget = .stage
            }
            if state.isVisible {
                coordinator.onboardingAppRingSummonCount &+= 1
            }
            let primaryH = DisplayGeometry.primaryScreenHeight()
            let quartzFromLast = lastPointerAppKit.map { CGPoint(x: $0.x, y: primaryH - $0.y) }
            handlePointerMoved(quartzLocation: quartzFromLast)
            updatePreview()
        }
    }

    private func matchesModifierHoldStart(_ modKey: RadialModifierKey, flags: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
        let standard = flags.intersection([.control, .option, .shift, .command])
        switch modKey {
        case .leftOption:
            return keyCode == 58 && standard == .option
        case .leftControl:
            return keyCode == 59 && standard == .control
        case .rightOption:
            return keyCode == 61 && standard == .option
        case .rightCommand:
            return keyCode == 54 && standard == .command
        case .fnKey:
            return keyCode == 63 && flags.contains(.function) && standard.isEmpty
        case .controlOption:
            return [58, 59, 61, 62].contains(keyCode) && standard == [.control, .option]
        }
    }

    private func isModifierHoldStillActive(_ modKey: RadialModifierKey, flags: NSEvent.ModifierFlags) -> Bool {
        switch modKey {
        case .leftOption, .rightOption:
            return flags.contains(.option)
        case .leftControl:
            return flags.contains(.control)
        case .rightCommand:
            return flags.contains(.command)
        case .fnKey:
            return flags.contains(.function)
        case .controlOption:
            return flags.contains(.control) && flags.contains(.option)
        }
    }

    private func handleModifierFlagsChanged(flags: NSEvent.ModifierFlags, keyCode: UInt16) {
        let wasResizeHeld = isResizeModifierHeld
        let resizeActive = isResizeModifierActive(flags: flags)
        isResizeModifierHeld = state.isVisible && resizeActive
        state.isResizeModifierActiveUI = state.isVisible && resizeActive
        if state.isVisible && resizeActive && !wasResizeHeld {
            lastResizePointerAppKit = lastPointerAppKit ?? NSEvent.mouseLocation
        } else if !resizeActive {
            lastResizePointerAppKit = nil
        }
        if state.isVisible && resizeActive != wasResizeHeld {
            updatePreview()
        }

        if isResizeModifierLatched {
            if !resizeActive {
                endTriggerSession(commit: true)
            }
            return
        }

        if case .optionScrollSplit = triggerSource {
            if !flags.contains(.option) {
                if state.isVisible && resizeActive {
                    latchForResizeModifier()
                } else {
                    endTriggerSession(commit: true)
                }
            }
            return
        }

        if case .optionTabSplit = triggerSource {
            if !flags.contains(.option) {
                if state.isVisible && resizeActive {
                    latchForResizeModifier()
                } else {
                    endTriggerSession(commit: true)
                }
            }
            return
        }

        if case .modifierHold(let activeMod, _) = triggerSource {
            if !isModifierHoldStillActive(activeMod, flags: flags) {
                if state.isVisible && resizeActive {
                    latchForResizeModifier()
                } else {
                    endTriggerSession(commit: true)
                }
            }
            return
        }

        if let armedCode = splitDoubleTapArmedKeyCode {
            let splitKey = coordinator.settings.splitModifierKey
            if !isModifierHoldStillActive(splitKey, flags: flags) {
                lastSplitTapKeyCode = armedCode
                lastSplitTapUpUptime = ProcessInfo.processInfo.systemUptime
                splitDoubleTapArmedKeyCode = nil
            }
        }

        guard triggerSource == .none,
              !coordinator.isGlobalInterceptionPaused,
              !coordinator.isCursorIslandVisible
        else { return }

        let splitKey = coordinator.settings.splitModifierKey
        let splitHoldEnabled = coordinator.settings.splitKeyboardMode == .modifierHold
        let appHoldEnabled = coordinator.settings.radialKeyboardMode == .modifierHold
        let splitCollidesWithApp = appHoldEnabled && StageSettings.modifierKeysConflict(coordinator.settings.radialModifierKey, splitKey)

        if splitHoldEnabled && !splitCollidesWithApp && matchesModifierHoldStart(splitKey, flags: flags, keyCode: keyCode) {
            if coordinator.settings.splitModifierDoubleTap {
                let now = ProcessInfo.processInfo.systemUptime
                if lastSplitTapKeyCode == keyCode && (now - lastSplitTapUpUptime) <= 0.38 {
                    lastSplitTapUpUptime = 0
                    splitDoubleTapArmedKeyCode = nil
                    triggerSource = .modifierHold(key: splitKey, isSplit: true)
                    isHoldingTrigger = true
                    isKeyboardLatched = false
                    activeButtonNumber = -1
                    prepareTriggerSnapshot()
                    configureSplitCursorHitTest()
                    revealRing(centeredNear: downMouseAppKit)
                    updatePreview()
                    startSessionWatchdog()
                    return
                } else {
                    splitDoubleTapArmedKeyCode = keyCode
                    return
                }
            }

            triggerSource = .modifierHold(key: splitKey, isSplit: true)
            isHoldingTrigger = true
            isKeyboardLatched = false
            activeButtonNumber = -1
            prepareTriggerSnapshot()

            let timer = DispatchWorkItem { [weak self] in
                guard let self, self.isHoldingTrigger, !self.state.isVisible else { return }
                self.configureSplitCursorHitTest()
                self.revealRing(centeredNear: self.downMouseAppKit)
                self.updatePreview()
            }
            holdTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: timer)
            startSessionWatchdog()
            return
        }

        guard appHoldEnabled else { return }
        let modKey = coordinator.settings.radialModifierKey
        guard matchesModifierHoldStart(modKey, flags: flags, keyCode: keyCode) else { return }

        triggerSource = .modifierHold(key: modKey, isSplit: false)
        isHoldingTrigger = true
        isKeyboardLatched = false
        activeButtonNumber = -1
        prepareTriggerSnapshot()

        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.isHoldingTrigger, !self.state.isVisible else { return }
            self.revealRing(centeredNear: self.downMouseAppKit)
        }
        holdTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: timer)
        startSessionWatchdog()
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard coordinator.settings.radialHapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func revealRing(centeredNear anchorAppKit: CGPoint) {
        coordinator.onCursorIslandDismissRequested?()
        coordinator.onSnapOverlaysDismissRequested?()
        state.quickQuitFlashBundleID = nil
        state.sessionQuitBundleIDs.removeAll()
        ringHideWork?.cancel()
        ringHideWork = nil
        let panelSize = LoopArtworkMetrics.panelSize(for: coordinator.settings)
        let rectAppKit = DisplayGeometry.radialPanelRectAppKit(
            centeredAt: anchorAppKit,
            panelSize: panelSize,
            screens: DisplayGeometry.allScreens()
        )
        ringCenterAppKit = CGPoint(x: rectAppKit.midX, y: rectAppKit.midY)
        ringPanel.setFrame(rectAppKit, display: true)
        ringPanel.contentView?.frame = NSRect(origin: .zero, size: rectAppKit.size)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            self.ringPanel.animator().alphaValue = 1
        }
        ringPanel.alphaValue = 1
        ringPanel.orderFrontRegardless()
        if state.mode == .splitLayout {
            coordinator.onboardingSplitRingSummonCount &+= 1
        } else {
            coordinator.onboardingAppRingSummonCount &+= 1
        }
        let speed = coordinator.settings.ringAnimationSpeed
        let style = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? AppearAnimationStyle.flash
            : coordinator.settings.appearAnimationStyle
        if let anim = LoopAppearAnimationTiming.openAnimation(for: style, speed: speed) {
            withAnimation(anim) {
                state.isVisible = true
            }
        } else {
            state.isVisible = true
        }
        let resizeActive = isResizeModifierActive()
        isResizeModifierHeld = resizeActive
        state.isResizeModifierActiveUI = resizeActive
        lastResizePointerAppKit = resizeActive ? (lastPointerAppKit ?? NSEvent.mouseLocation) : nil
        performHaptic(.generic)
        let gen = sessionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.sessionGeneration == gen, self.state.isVisible,
                  self.state.mode == .appSwitcher else { return }
            self.coordinator.refreshRuntimeInfo()
        }
    }

    func appKitPoint(fromQuartz p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: DisplayGeometry.primaryScreenHeight() - p.y)
    }

    func handlePointerMoved(quartzLocation: CGPoint? = nil, expectedGeneration: UInt64? = nil) {
        guard isHoldingTrigger || isKeyboardLatched, triggerSource != .none else { return }
        if let expectedGeneration, expectedGeneration != sessionGeneration { return }

        // Events coming from our own tap are authoritative; the pressed-button poll and
        // NSEvent.mouseLocation can both be stale while the tap is swallowing the drag.
        if !isResizeModifierLatched, quartzLocation == nil, case .mouse(let btn) = triggerSource, btn >= 0 {
            let buttonMask = 1 << btn
            if (NSEvent.pressedMouseButtons & buttonMask) == 0 {
                handleMouseTriggerUp(flags: NSEvent.modifierFlags)
                return
            }
        }

        let current = quartzLocation.map(appKitPoint(fromQuartz:)) ?? NSEvent.mouseLocation
        lastPointerAppKit = current
        if state.isVisible
            && (state.mode == .splitLayout || state.selectedIndex != nil)
            && (isResizeModifierLatched || isResizeModifierHeld || isResizeModifierActive()) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastWheelResizeUptime >= 0.25 {
                if let prev = lastResizePointerAppKit {
                    let dy = current.y - prev.y
                    if abs(dy) >= 0.5 {
                        let nextScale = DisplayGeometry.adjustedWindowScale(
                            current: state.customWindowScale,
                            pointerDeltaY: dy
                        )
                        if abs(nextScale - state.customWindowScale) > 0.002 {
                            if Int(round(nextScale * 20)) != Int(round(state.customWindowScale * 20)) {
                                performHaptic(.alignment)
                            }
                            state.customWindowScale = nextScale
                            updatePreview()
                        }
                    }
                }
                lastResizePointerAppKit = current
            }
            return
        }
        if !state.isVisible {
            let moved = hypot(current.x - downMouseAppKit.x, current.y - downMouseAppKit.y)
            guard moved >= 4.0 else { return }
            holdTimer?.cancel()
            if case .modifierHold(_, true) = triggerSource {
                configureSplitCursorHitTest()
                revealRing(centeredNear: downMouseAppKit)
                updatePreview()
            } else {
                revealRing(centeredNear: downMouseAppKit)
            }
        }

        // Two fingers on a trackpad nudge the pointer too. Keep the choice until it really moves away.
        if scrollLock.holds(pointer: current, now: ProcessInfo.processInfo.systemUptime) { return }

        if state.mode == .splitLayout {
            updateSplitSelection(for: current)
            return
        }

        if windowArc.isShown, let card = windowArc.select(at: current) {
            chooseWindow(at: card)
            return
        }
        chooseWindow(at: nil)

        let count = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps.count : state.sessionApps.count
        let result = DisplayGeometry.radialSelectedIndex(
            from: ringCenterAppKit,
            to: current,
            itemCount: count,
            deadzoneRadius: deadzoneRadius
        )

        guard state.selectedIndex != result.index else { return }
        let speed = coordinator.settings.ringAnimationSpeed
        let springResp = max(0.06, speed.ringSpringResponse * 0.36)
        if let idx = result.index {
            let nextDeg = Self.shortestTargetDegrees(from: state.wedgeRotationDegrees, toIndex: idx, count: count)
            if state.selectedIndex == nil || speed.isInstant {
                state.wedgeRotationDegrees = nextDeg
            } else {
                withAnimation(.interactiveSpring(response: springResp, dampingFraction: 0.90)) {
                    state.wedgeRotationDegrees = nextDeg
                }
            }
            performHaptic(.alignment)
        }
        // Animate the wedge and affected icons, not the entire preview hierarchy.
        state.selectedIndex = result.index
        clearRingWindowSelection(hideSpotlight: true)
        updatePreview()
        scheduleWindowArc()
    }

    private func updateSplitSelection(for currentAppKit: CGPoint) {
        let res = DisplayGeometry.loopSplitTarget(
            from: ringCenterAppKit,
            to: currentAppKit,
            deadzoneRadius: deadzoneRadius,
            centerDefault: .maximize
        )
        let changedSector = state.splitSectorIndex != res.sectorIndex
        let changedTarget = state.layoutTarget != res.target

        guard changedSector || changedTarget else { return }

        let speed = coordinator.settings.ringAnimationSpeed
        let springResp = max(0.06, speed.ringSpringResponse * 0.36)
        if let sector = res.sectorIndex {
            let nextDeg = Self.shortestTargetDegrees(from: state.wedgeRotationDegrees, toIndex: sector, count: 8)
            if state.splitSectorIndex == nil || speed.isInstant {
                state.wedgeRotationDegrees = nextDeg
            } else {
                withAnimation(.interactiveSpring(response: springResp, dampingFraction: 0.90)) {
                    state.wedgeRotationDegrees = nextDeg
                }
            }
        }
        if speed.isInstant {
            state.splitSectorIndex = res.sectorIndex
            state.layoutTarget = res.target
        } else {
            withAnimation(.interactiveSpring(response: springResp, dampingFraction: 0.90)) {
                state.splitSectorIndex = res.sectorIndex
                state.layoutTarget = res.target
            }
        }
        if changedSector {
            performHaptic(.alignment)
        }
        updatePreview()
    }

    public static func shortestTargetDegrees(from current: Double, toIndex idx: Int, count: Int) -> Double {
        guard count > 0 else { return current }
        let target = 360.0 * Double(idx) / Double(count)
        var delta = (target - current).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return current + delta
    }

    private func clearRingWindowSelection(hideSpotlight: Bool = true) {
        windowArcWork?.cancel()
        windowArcWork = nil
        windowArcRequest &+= 1
        windowArc.hide()
        selectedAppAXWindowsByID.removeAll()
        if !state.selectedAppWindows.isEmpty { state.selectedAppWindows = [] }
        if state.selectedAppWindowIndex != nil { state.selectedAppWindowIndex = nil }
        if hideSpotlight {
            windowSpotlight.hide(animated: true)
        }
    }

    private func selectedAppForRing() -> StageAppItem? {
        guard state.mode == .appSwitcher, let idx = state.selectedIndex else { return nil }
        let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        guard idx >= 0, idx < apps.count else { return nil }
        return apps[idx]
    }

    // MARK: Windows of the app being pointed at

    /// Resting on an app with several windows fans them out. Sweeping past never does.
    private func scheduleWindowArc() {
        guard let item = selectedAppForRing(), coordinator.isAccessibilityTrusted,
              !state.sessionQuitBundleIDs.contains(item.bundleIdentifier),
              item.bundleIdentifier != Bundle.main.bundleIdentifier,
              let pid = coordinator.runtimeInfo[item.bundleIdentifier]?.pid
                ?? AXWindowController.runningApp(bundleIdentifier: item.bundleIdentifier)?.processIdentifier
        else { return }
        let request = windowArcRequest
        let restedAt = ProcessInfo.processInfo.systemUptime + Self.windowArcRest
        let screens = DisplayGeometry.allScreens()
        let work = DispatchWorkItem { [weak self] in
            // Asking an app for its windows can take a while, so keep it away from the ring's animation.
            DispatchQueue.global(qos: .userInteractive).async {
                let found = AXWindowController.listAppWindows(
                    for: pid, bundleID: item.bundleIdentifier, appName: item.displayName,
                    includingOtherDesktops: true, screens: screens
                )
                let elements = LoadedWindows(entries: found)
                let wait = max(0, restedAt - ProcessInfo.processInfo.systemUptime)
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    self?.showWindowArc(elements.entries, of: item, request: request)
                }
            }
        }
        windowArcWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowArcRest * 0.4, execute: work)
    }

    private static let windowArcRest: TimeInterval = 0.2

    private struct LoadedWindows: @unchecked Sendable {
        let entries: [AXWindowController.InspectedAppWindow]
    }

    private func showWindowArc(_ found: [AXWindowController.InspectedAppWindow], of item: StageAppItem, request: UInt64) {
        guard request == windowArcRequest, state.isVisible,
              selectedAppForRing()?.bundleIdentifier == item.bundleIdentifier, let index = state.selectedIndex
        else { return }
        coordinator.updateCachedWindowCount(
            bundleID: item.bundleIdentifier,
            count: found.count { !$0.item.isOnOtherDesktop }
        )
        guard found.count >= 2 else { return }
        selectedAppAXWindowsByID = Dictionary(found.map { ($0.item.id, $0.axElement) }, uniquingKeysWith: { first, _ in first })
        state.selectedAppWindows = found.map(\.item)

        let count = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps.count : state.sessionApps.count
        let metrics = LoopArtworkMetrics(settings: coordinator.settings, count: count)
        let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(index) / CGFloat(max(1, count))
        let icon = coordinator.discovery.icon(for: item)
        let pointer = lastPointerAppKit ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(ringCenterAppKit) } ?? NSScreen.main
        windowArc.present(
            windows: state.selectedAppWindows,
            icon: icon,
            palette: LoopThemeColors.colors(for: coordinator.settings, adaptiveIcon: icon, adaptiveCacheKey: item.bundleIdentifier),
            ringCenter: ringCenterAppKit,
            iconCenter: CGPoint(
                x: ringCenterAppKit.x + cos(angle) * metrics.orbit,
                y: ringCenterAppKit.y - sin(angle) * metrics.orbit
            ),
            innerRadius: metrics.orbit + metrics.iconSize * 0.64,
            pointer: pointer,
            within: (screen?.visibleFrame ?? ringPanel.frame).insetBy(dx: 8, dy: 8),
            below: ringPanel,
            animated: !coordinator.settings.ringAnimationSpeed.isInstant
        )
        performHaptic(.generic)
    }

    private func chooseWindow(at index: Int?) {
        guard state.selectedAppWindowIndex != index else { return }
        state.selectedAppWindowIndex = index
        if index != nil { performHaptic(.alignment) }
        updateRingWindowSpotlight(for: state.activeSelectedWindowItem)
        updatePreview()
    }

    private func updateRingWindowSpotlight(for win: AppWindowItem?) {
        guard let win, !win.isMinimized, !win.isOnOtherDesktop, win.frameQuartz.width > 40, win.frameQuartz.height > 40 else {
            windowSpotlight.hide(animated: true)
            return
        }
        let isDark: Bool = switch coordinator.settings.appearanceMode {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        windowSpotlight.show(frameQuartz: win.frameQuartz, isDark: isDark)
    }

    func handleRingScrollComponents(
        rawDX: CGFloat,
        rawDY: CGFloat,
        precise: Bool,
        isDirectionInverted: Bool,
        isMomentum: Bool = false,
        hasPhase: Bool = false,
        isBegan: Bool = false,
        flags: NSEvent.ModifierFlags
    ) {
        guard (isHoldingTrigger || isKeyboardLatched), state.isVisible else { return }
        if precise, hasPhase {
            handleRingSwipe(
                fingers: .two,
                right: isDirectionInverted ? rawDX : -rawDX,
                up: isDirectionInverted ? -rawDY : rawDY,
                began: isBegan,
                isMomentum: isMomentum
            )
            return
        }

        let raw = abs(rawDY) >= abs(rawDX) ? rawDY : rawDX
        let delta = isDirectionInverted ? -raw : raw
        handleScroll(delta: delta, precise: precise, flags: flags)

        if precise, coordinator.settings.ringScrollResizeEnabled { holdRingChoice() }
    }

    /// Keeps what is chosen while fingers are moving on the trackpad.
    private func holdRingChoice() {
        guard state.pendingFillFrameQuartz == nil, state.mode == .splitLayout || state.selectedIndex != nil else { return }
        scrollLock.scrolled(at: lastPointerAppKit ?? NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
    }

    private func handleRingSwipe(fingers: RingGestureFingers, right: CGFloat, up: CGFloat, began: Bool, isMomentum: Bool = false) {
        guard (isHoldingTrigger || isKeyboardLatched), state.isVisible else { return }
        let canAim = coordinator.settings.ringSplitSwipe == fingers && state.pendingFillFrameQuartz == nil
        let canResize = coordinator.settings.ringResizeSwipe == fingers
        guard canAim || canResize else { return }
        if began { ringSwipe = RingSwipe() }
        // Glide left over from a flick must not resize whatever is pointed at next, or hold the lock.
        if isMomentum && !(ringSwipe.isResizing && scrollLock.isLocked) { return }

        switch ringSwipe.moved(right: right, up: up, canAim: canAim, canResize: canResize) {
        case .wait: break
        case .aim(let direction): aimSplitRing(direction)
        case .resize(let delta): handleScroll(delta: delta, precise: true)
        }
        if !isMomentum { holdRingChoice() }
    }

    private func aimSplitRing(_ direction: CGVector) {
        if state.mode == .appSwitcher { switchVisibleRingToSplitMode() }
        guard state.mode == .splitLayout else { return }
        updateSplitSelection(for: CGPoint(
            x: ringCenterAppKit.x + direction.dx * deadzoneRadius * 2,
            y: ringCenterAppKit.y + direction.dy * deadzoneRadius * 2
        ))
    }

    func handleScroll(delta: CGFloat, precise: Bool, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard (isHoldingTrigger || isKeyboardLatched),
              state.isVisible,
              state.pendingFillFrameQuartz == nil,
              coordinator.settings.ringScrollResizeEnabled
        else { return }

        if state.mode == .appSwitcher && state.selectedIndex == nil {
            let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
            if let idx = DisplayGeometry.radialSelectedIndex(
                from: ringCenterAppKit,
                to: lastPointerAppKit ?? NSEvent.mouseLocation,
                itemCount: apps.count,
                deadzoneRadius: deadzoneRadius
            ).index {
                state.selectedIndex = idx
            } else {
                return
            }
        }

        lastWheelResizeUptime = ProcessInfo.processInfo.systemUptime
        if precise {
            guard abs(delta) > 0.1 else { return }
            let nextScale = DisplayGeometry.adjustedWindowScale(
                current: state.customWindowScale,
                scrollDelta: delta,
                precise: true
            )
            if abs(nextScale - state.customWindowScale) > 0.002 {
                if Int(round(nextScale * 20)) != Int(round(state.customWindowScale * 20)) {
                    performHaptic(.alignment)
                }
                state.customWindowScale = nextScale
                updatePreview()
            }
            return
        }

        scrollAccumulator += delta
        let threshold: CGFloat = 0.45
        guard abs(scrollAccumulator) >= threshold else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollStepUptime >= 0.045 else { return }
        lastScrollStepUptime = now
        let stepInput = scrollAccumulator
        scrollAccumulator = 0
        let nextScale = DisplayGeometry.adjustedWindowScale(
            current: state.customWindowScale,
            scrollDelta: stepInput,
            precise: false
        )
        if abs(nextScale - state.customWindowScale) > 0.005 {
            state.customWindowScale = nextScale
            performHaptic(.alignment)
            updatePreview()
        }
    }

    func handleKey(_ keyCode: Int) {
        guard (isHoldingTrigger || isKeyboardLatched), triggerSource != .none, state.isVisible else { return }
        switch keyCode {
        case _ where keyCode == coordinator.settings.quickQuitCode:
            guard state.mode == .appSwitcher, let idx = state.selectedIndex else { break }
            let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
            guard idx >= 0, idx < apps.count else { break }
            let target = apps[idx]
            let bid = target.bundleIdentifier
            guard !state.sessionQuitBundleIDs.contains(bid),
                  coordinator.runtimeInfo[bid]?.isRunning == true
                    || AXWindowController.runningApp(bundleIdentifier: bid) != nil
            else { break }

            state.sessionQuitBundleIDs.insert(bid)
            state.quickQuitFlashBundleID = bid
            clearRingWindowSelection(hideSpotlight: true)
            playRingQuickQuitFeedback()
            coordinator.quitApp(bundleID: bid)
            updatePreview()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
                if self?.state.quickQuitFlashBundleID == bid {
                    self?.state.quickQuitFlashBundleID = nil
                }
            }
            // The app may refuse to quit, for example to ask about unsaved changes.
            let gen = sessionGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.sessionGeneration == gen,
                      AXWindowController.runningApp(bundleIdentifier: bid) != nil
                else { return }
                self.state.sessionQuitBundleIDs.remove(bid)
                self.updatePreview()
            }
        case 48:
            if state.mode == .appSwitcher && state.selectedIndex == nil {
                configureSplitCursorHitTest()
                updatePreview()
            } else {
                toggleSplitRingMode()
            }
        case 53:
            endTriggerSession(commit: false)
        case 36:
            endTriggerSession(commit: state.mode == .splitLayout || state.selectedIndex != nil)
        case 123:
            if state.mode == .splitLayout {
                applySplitSector(sector: 6, layout: .leftHalf)
            } else {
                setLayout(.leftHalf)
            }
        case 124:
            if state.mode == .splitLayout {
                applySplitSector(sector: 2, layout: .rightHalf)
            } else {
                setLayout(.rightHalf)
            }
        case 126:
            if state.mode == .splitLayout {
                applySplitSector(sector: 0, layout: .maximize)
            } else {
                setLayout(.maximize)
            }
        case 125:
            if state.mode == .splitLayout {
                applySplitSector(sector: 4, layout: .bottomHalf)
            } else {
                setLayout(.stage)
            }
        case 49:
            if state.mode == .appSwitcher {
                guard coordinator.settings.cursorIslandEnabled else { break }
                let holdMods = NSEvent.modifierFlags.intersection([.control, .option, .shift, .command])
                endTriggerSession(commit: false)
                coordinator.onCursorIslandSummonRequested?(holdMods.isEmpty ? nil : holdMods)
            } else {
                state.splitSectorIndex = nil
                setLayout(.center)
            }
        default:
            break
        }
    }

    private func playRingQuickQuitFeedback() {
        if coordinator.settings.cursorIslandSoundEffects { InterfaceSound.poof() }
        if coordinator.settings.radialHapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
    }

    private func applySplitSector(sector: Int?, layout: RadialLayoutTarget) {
        if let sector {
            state.wedgeRotationDegrees = Self.shortestTargetDegrees(from: state.wedgeRotationDegrees, toIndex: sector, count: 8)
        }
        state.splitSectorIndex = sector
        setLayout(layout)
    }

    private func setLayout(_ target: RadialLayoutTarget) {
        guard target != state.layoutTarget else { return }
        let speed = coordinator.settings.ringAnimationSpeed
        if speed.isInstant {
            state.layoutTarget = target
        } else {
            withAnimation(.spring(response: max(0.14, speed.ringSpringResponse * 0.85), dampingFraction: 0.80)) {
                state.layoutTarget = target
            }
        }
        performHaptic(.levelChange)
        updatePreview()
    }

    private var isPreservingAppSwitchPreview: Bool {
        state.mode == .appSwitcher
            && state.layoutTarget == .stage
            && state.pendingFillFrameQuartz == nil
            && state.customWindowScale >= 0.999
            && !isResizeModifierHeld
            && !isResizeModifierLatched
    }

    private func pidForBundleID(_ bundleID: String) -> pid_t? {
        if sessionRunningPIDByBundleID == nil {
            var pidMap: [String: pid_t] = [:]
            for app in NSWorkspace.shared.runningApplications {
                if let bid = app.bundleIdentifier, pidMap[bid] == nil {
                    pidMap[bid] = app.processIdentifier
                }
            }
            sessionRunningPIDByBundleID = pidMap
        }
        return sessionRunningPIDByBundleID?[bundleID]
    }

    private func formedSplitPIDsOnActiveScreen() -> Set<pid_t> {
        if let cached = sessionFormedSplitPIDs {
            return cached
        }
        guard coordinator.isAccessibilityTrusted else {
            sessionFormedSplitPIDs = []
            return []
        }
        let screens = DisplayGeometry.allScreens()
        let activeScr = (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
            ?? coordinator.resolvedScreen()
        let pids: Set<pid_t> = activeScr.map { Set(AXWindowController.detectFormedSplit(on: $0).map(\.pid)) } ?? []
        sessionFormedSplitPIDs = pids
        return pids
    }

    /// When a screen already has one half/two-thirds split window and an open complementary slot,
    /// switching to another app in Loop Ring treats filling that open slot as top priority,
    /// so the ring preview tracks the complementary split slot instead of the app's old window/layout.
    private func activeAutoFillSlotForSelectedApp() -> AXWindowController.ComplementaryFillTarget? {
        guard state.mode == .appSwitcher,
              state.layoutTarget == .stage,
              state.pendingFillFrameQuartz == nil,
              coordinator.settings.splitAutoFillEnabled,
              coordinator.isAccessibilityTrusted
        else { return nil }

        if !didResolveSessionOpenSlot {
            didResolveSessionOpenSlot = true
            let screens = DisplayGeometry.allScreens()
            let activeScr = (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
                ?? coordinator.resolvedScreen()
            sessionOpenSlot = activeScr.flatMap { AXWindowController.detectOpenComplementarySlot(on: $0) }
        }
        guard let slot = sessionOpenSlot else { return nil }
        if let window = state.activeSelectedWindowItem {
            guard canShowHere(window) else { return nil }
            return window.windowNumber == slot.anchor.windowNumber ? nil : slot
        }

        let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        if let idx = state.selectedIndex, idx >= 0, idx < apps.count {
            let targetBID = apps[idx].bundleIdentifier
            if let pid = pidForBundleID(targetBID), pid == slot.anchor.pid {
                return nil
            }
        }
        return slot
    }

    private func canShowHere(_ window: AppWindowItem) -> Bool {
        AXWindowController.canShowOnThisDesktop(
            isOnVisibleSpace: !window.isOnOtherDesktop, isMinimized: window.isMinimized,
            displayCount: NSScreen.screens.count, supportsDesktopMove: AXWindowController.supportsDesktopMove
        )
    }

    private func resolvedPreviewFrameQuartz() -> CGRect? {
        if let pinned = state.pendingFillFrameQuartz {
            return pinned
        }
        if let window = state.activeSelectedWindowItem, !canShowHere(window) { return nil }
        if let autoSlot = activeAutoFillSlotForSelectedApp() {
            guard state.customWindowScale < 0.999 else {
                return autoSlot.fillFrameQuartz
            }
            return DisplayGeometry.scaledFrameQuartz(
                autoSlot.fillFrameQuartz,
                scale: state.customWindowScale,
                within: autoSlot.fillFrameQuartz,
                anchor: .stage
            )
        }
        if isPreservingAppSwitchPreview, let chosen = state.activeSelectedWindowItem {
            // Minimized windows and ones on other desktops have no place here to show.
            return chosen.isMinimized || chosen.isOnOtherDesktop || chosen.frameQuartz.isEmpty ? nil : chosen.frameQuartz
        }
        if isPreservingAppSwitchPreview {
            let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
            if let idx = state.selectedIndex, idx >= 0, idx < apps.count {
                let targetBID = apps[idx].bundleIdentifier
                let formedPIDs = formedSplitPIDsOnActiveScreen()
                let pid = pidForBundleID(targetBID)
                let isTargetInFormedSplit = pid.map { formedPIDs.contains($0) } ?? false
                let openNativelyOverFormedSplit = !formedPIDs.isEmpty && !isTargetInFormedSplit

                if let pid {
                    let screens = DisplayGeometry.allScreens()
                    let dockScreen = (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
                        ?? coordinator.resolvedScreen()
                    if sessionOnScreenWindowFrames == nil {
                        sessionOnScreenWindowFrames = AXWindowController.allOnScreenPrimaryWindowFramesQuartz(preferring: dockScreen)
                    }
                    if let existingFrame = sessionOnScreenWindowFrames?[pid], !existingFrame.isEmpty {
                        let winScreenID = DisplayGeometry.screen(containingQuartzRect: existingFrame, screens: screens)?.id
                        if openNativelyOverFormedSplit,
                           let dockScreen,
                           winScreenID == dockScreen.id {
                            return AXWindowController.detachedFloatingFrameIfStuckInSplit(
                                existingFrame,
                                visibleFrameQuartz: dockScreen.visibleFrameQuartz
                            ) ?? existingFrame
                        }
                        switch DisplayGeometry.resolveWindowSwitchAction(
                            autoFitWindowOnSwitch: coordinator.settings.autoFitWindowOnSwitch,
                            pullCrossScreenAppsToIsland: coordinator.settings.pullCrossScreenAppsToIsland,
                            existingFrameQuartz: existingFrame,
                            windowScreenID: winScreenID,
                            dockScreen: dockScreen,
                            hasExplicitOverrideFrame: false,
                            forceAlignToDockScreen: false
                        ) {
                        case .preserveExisting:
                            return existingFrame
                        case .moveToScreenPreservingSize(let movedFrame):
                            return movedFrame
                        case .fitToStage:
                            break
                        }
                    }
                }
                if openNativelyOverFormedSplit {
                    return nil
                }
            }
        }
        guard let baseFrame = coordinator.radialTargetFrameQuartz(screenID: state.anchorScreenID, layout: state.layoutTarget) else {
            return nil
        }
        guard state.customWindowScale < 0.999 else {
            return baseFrame
        }
        let screens = DisplayGeometry.allScreens()
        let scr = (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
            ?? DisplayGeometry.screen(containingQuartzRect: baseFrame, screens: screens)
        let bounds = scr?.visibleFrameQuartz ?? baseFrame
        return DisplayGeometry.scaledFrameQuartz(
            baseFrame,
            scale: state.customWindowScale,
            within: bounds,
            anchor: state.layoutTarget
        )
    }

    private func updatePreview() {
        let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        let hasAppTarget = (state.mode == .splitLayout)
            || (state.pendingFillFrameQuartz != nil)
            || (state.selectedIndex.map { $0 >= 0 && $0 < apps.count } == true)
        guard coordinator.settings.showRadialPreview,
              state.isVisible,
              hasAppTarget,
              !(state.mode == .appSwitcher && state.selectedIndex.map { idx in
                  idx >= 0 && idx < apps.count && state.sessionQuitBundleIDs.contains(apps[idx].bundleIdentifier)
              } == true),
              let frameQ = resolvedPreviewFrameQuartz()
        else {
            hidePreview()
            return
        }

        let screens = DisplayGeometry.allScreens()
        let screenInfo: DisplayGeometry.ScreenInfo?
        if isPreservingAppSwitchPreview && activeAutoFillSlotForSelectedApp() == nil {
            screenInfo = DisplayGeometry.screen(containingQuartzRect: frameQ, screens: screens)
                ?? (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
                ?? screens.first
        } else {
            screenInfo = (state.anchorScreenID.flatMap { id in screens.first(where: { $0.id == id }) })
                ?? DisplayGeometry.screen(containingQuartzRect: frameQ, screens: screens)
                ?? screens.first
        }
        guard let screenInfo else {
            hidePreview()
            return
        }

        previewHideWork?.cancel()
        previewHideWork = nil

        let screenAppKit = screenInfo.frameAppKit
        let targetAppKit = DisplayGeometry.quartzToAppKit(frameQ, primaryHeight: DisplayGeometry.primaryScreenHeight()).integral
        let localRect = CGRect(
            x: targetAppKit.minX - screenAppKit.minX,
            y: screenAppKit.maxY - targetAppKit.maxY,
            width: max(40, targetAppKit.width),
            height: max(40, targetAppKit.height)
        )
        let speed = coordinator.settings.ringAnimationSpeed

        let needsPanelSetup = !state.previewVisible || !previewPanel.isVisible || state.previewScreenFrameAppKit != screenAppKit
        guard needsPanelSetup || state.previewTargetRectLocal != localRect else { return }
        if needsPanelSetup {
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
            let anim = Animation.spring(response: max(0.14, speed.previewFrameDuration), dampingFraction: 0.80)
            withAnimation(anim) {
                state.previewTargetRectLocal = localRect
            }
        }
        if needsPanelSetup { ringPanel.orderFrontRegardless() }
    }

    private func hidePreview() {
        previewHideWork?.cancel()
        previewHideWork = nil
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

    func endTriggerSession(commit: Bool) {
        guard isHoldingTrigger || isKeyboardLatched || state.isVisible || triggerSource != .none else { return }
        holdTimer?.cancel()
        holdTimer = nil
        scrollLock = RingScrollLock()
        ringSwipe = RingSwipe()
        let wasVisible = state.isVisible
        let currentMode = state.mode
        let lockedApp = state.lockedSplitApp
        let targetPID = state.splitTargetPID
        let targetWindowFrame = state.splitTargetFrameQuartz
        let isBlankFill = state.isBlankAreaFillSession
        let pinnedFillFrame = state.pendingFillFrameQuartz
        let ordered = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        let capturedWindow: (item: AppWindowItem, axElement: AXUIElement?)? = {
            guard currentMode == .appSwitcher,
                  let wIdx = state.selectedAppWindowIndex,
                  wIdx >= 0, wIdx < state.selectedAppWindows.count
            else { return nil }
            let win = state.selectedAppWindows[wIdx]
            return (win, selectedAppAXWindowsByID[win.id])
        }()
        var picked = state.selectedIndex
        if wasVisible && commit && currentMode == .appSwitcher && picked == nil && !ordered.isEmpty {
            picked = DisplayGeometry.radialSelectedIndex(
                from: ringCenterAppKit,
                to: lastPointerAppKit ?? NSEvent.mouseLocation,
                itemCount: ordered.count,
                deadzoneRadius: deadzoneRadius
            ).index
        }
        if currentMode == .appSwitcher,
           let idx = picked,
           idx >= 0, idx < ordered.count,
           state.sessionQuitBundleIDs.contains(ordered[idx].bundleIdentifier) {
            picked = nil
        }
        let layout = state.layoutTarget
        let screenID = state.anchorScreenID
        let savedRingCenter = ringCenterAppKit
        let savedCustomScale = state.customWindowScale
        let savedPendingFill = pinnedFillFrame
        let passOverrideFrameForApp = DisplayGeometry.shouldPassOverrideFrameOnAppCommit(
            layout: layout,
            pinnedFillFrame: savedPendingFill,
            customWindowScale: savedCustomScale
        )
        let resolvedFrame: CGRect?
        if currentMode == .appSwitcher && !passOverrideFrameForApp {
            resolvedFrame = nil
        } else {
            resolvedFrame = resolvedPreviewFrameQuartz()
        }

        // Step 1 -> Step 2 transition: if Split Ring was summoned over blank desktop,
        // release pins the split preview rect and opens App Ring to let the user choose which app fills it.
        if wasVisible && commit && currentMode == .splitLayout && isBlankFill, let fillFrame = resolvedFrame {
            triggerSource = .keyboardCombo
            isHoldingTrigger = false
            isKeyboardLatched = true
            isResizeModifierHeld = false
            isResizeModifierLatched = false
            lastResizePointerAppKit = nil
            state.isResizeModifierActiveUI = false
            activeButtonNumber = -1
            scrollAccumulator = 0
            pendingFillDesktop = screenID.map { .init(screenID: $0) }
            state.pendingFillFrameQuartz = fillFrame
            state.isBlankAreaFillSession = false
            state.splitTargetPID = nil
            state.splitTargetFrameQuartz = nil
            state.splitTargetIcon = nil
            state.splitTargetColorKey = nil
            state.lockedSplitApp = nil
            state.splitSectorIndex = nil
            state.selectedIndex = nil
            let speed = coordinator.settings.ringAnimationSpeed
            let anim: Animation? = speed.isInstant ? nil : .spring(response: max(0.16, speed.ringSpringResponse), dampingFraction: 0.78)
            withAnimation(anim) {
                state.mode = .appSwitcher
            }
            state.isVisible = true
            coordinator.onboardingAppRingSummonCount &+= 1
            updatePreview()
            performHaptic(.generic)
            return
        }

        stopSessionWatchdog()
        windowSpotlight.hide(animated: true)
        clearRingWindowSelection(hideSpotlight: false)
        sessionGeneration &+= 1
        sessionOnScreenWindowFrames = nil
        sessionRunningPIDByBundleID = nil
        didResolveSessionOpenSlot = false
        sessionOpenSlot = nil
        sessionFormedSplitPIDs = nil
        triggerSource = .none
        isHoldingTrigger = false
        isKeyboardLatched = false
        isResizeModifierHeld = false
        isResizeModifierLatched = false
        lastResizePointerAppKit = nil
        state.isResizeModifierActiveUI = false
        activeButtonNumber = -1
        scrollAccumulator = 0

        guard wasVisible else {
            state.selectedIndex = nil
            state.splitSectorIndex = nil
            state.lockedSplitApp = nil
            state.splitTargetPID = nil
            state.splitTargetFrameQuartz = nil
            state.splitTargetIcon = nil
            state.splitTargetColorKey = nil
            state.isBlankAreaFillSession = false
            state.pendingFillFrameQuartz = nil
            state.customWindowScale = 1.0
            state.isResizeModifierActiveUI = false
            state.mode = .appSwitcher
            state.sessionApps = []
            state.quickQuitFlashBundleID = nil
            state.sessionQuitBundleIDs.removeAll()
            ringHideWork?.cancel()
            ringHideWork = nil
            ringPanel.alphaValue = 0
            ringPanel.orderOut(nil)
            hidePreview()
            return
        }

        let isCommitApp = (currentMode == .appSwitcher && commit && picked != nil)
        let isCommitSplit = (currentMode == .splitLayout && commit)
        let frame = (isCommitSplit || (isCommitApp && passOverrideFrameForApp)) ? (pinnedFillFrame ?? resolvedFrame) : nil

        let speed = coordinator.settings.ringAnimationSpeed
        let didCommitApp = isCommitApp && picked.map { $0 >= 0 && $0 < ordered.count } == true
        let didCommit = didCommitApp || isCommitSplit
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let effectiveStyle = reduceMotion ? AppearAnimationStyle.flash : coordinator.settings.appearAnimationStyle
        if speed.isInstant || effectiveStyle == .flash {
            ringHideWork?.cancel()
            ringHideWork = nil
            state.isVisible = false
            state.selectedIndex = nil
            state.committedIndex = nil
            state.splitSectorIndex = nil
            state.lockedSplitApp = nil
            state.splitTargetPID = nil
            state.splitTargetFrameQuartz = nil
            state.splitTargetIcon = nil
            state.splitTargetColorKey = nil
            state.isBlankAreaFillSession = false
            state.pendingFillFrameQuartz = nil
            state.customWindowScale = 1.0
            state.isResizeModifierActiveUI = false
            state.mode = .appSwitcher
            state.sessionApps = []
            state.quickQuitFlashBundleID = nil
            state.sessionQuitBundleIDs.removeAll()
            ringPanel.alphaValue = 0
            ringPanel.orderOut(nil)
        } else {
            let fade = LoopAppearAnimationTiming.closeDuration(
                for: effectiveStyle,
                speed: speed,
                didCommit: didCommit,
                reduceMotion: reduceMotion
            )
            let closeAnim = LoopAppearAnimationTiming.closeAnimation(for: effectiveStyle, duration: fade)
            withAnimation(closeAnim) {
                state.committedIndex = didCommitApp ? picked : nil
                state.selectedIndex = nil
                state.isVisible = false
            }
            let generation = sessionGeneration
            ringHideWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.ringHideWork = nil
                guard !self.state.isVisible else { return }
                self.ringPanel.alphaValue = 0
                self.ringPanel.orderOut(nil)
                if self.sessionGeneration == generation {
                    self.state.committedIndex = nil
                    self.state.splitSectorIndex = nil
                    self.state.lockedSplitApp = nil
                    self.state.splitTargetPID = nil
                    self.state.splitTargetFrameQuartz = nil
                    self.state.splitTargetIcon = nil
                    self.state.splitTargetColorKey = nil
                    self.state.isBlankAreaFillSession = false
                    self.state.pendingFillFrameQuartz = nil
                    self.state.customWindowScale = 1.0
                    self.state.isResizeModifierActiveUI = false
                    self.state.mode = .appSwitcher
                    self.state.sessionApps = []
                    self.state.quickQuitFlashBundleID = nil
                    self.state.sessionQuitBundleIDs.removeAll()
                }
            }
            ringHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.02, execute: work)
        }
        hidePreview()

        if wasVisible && commit && currentMode == .appSwitcher && ordered.isEmpty {
            coordinator.onOpenAddAppRequested?(.ring)
            return
        }

        if didCommitApp, let idx = picked {
            if savedPendingFill != nil, pendingFillDesktop?.isCurrent == false { return }
            coordinator.onboardingAppRingSwitchCount &+= 1
            if savedPendingFill != nil {
                coordinator.onboardingSlotFillCount &+= 1
            }
            let metrics = LoopArtworkMetrics(settings: coordinator.settings, count: ordered.count)
            let angle = -Double.pi / 2.0 + 2.0 * Double.pi * Double(idx) / Double(max(1, ordered.count))
            let iconSide = metrics.iconSize * 1.26
            let cx = savedRingCenter.x + CGFloat(cos(angle)) * metrics.orbit
            let cy = savedRingCenter.y - CGFloat(sin(angle)) * metrics.orbit
            let sourceRect = CGRect(x: cx - iconSide * 0.5, y: cy - iconSide * 0.5, width: iconSide, height: iconSide)
            let chosenID = ordered[idx].bundleIdentifier
            if let chosen = capturedWindow, chosen.item.bundleID == chosenID {
                if let overrideFrame = frame, passOverrideFrameForApp {
                    coordinator.applyFrameToSpecificWindow(
                        bundleID: chosenID,
                        pid: chosen.item.pid,
                        window: chosen.axElement,
                        fallbackFrameQuartz: chosen.item.frameQuartz.isEmpty ? nil : chosen.item.frameQuartz,
                        frameQuartz: overrideFrame,
                        screenID: nil,
                        isSplitLayout: true
                    )
                } else {
                    coordinator.focusSpecificWindow(
                        bundleID: chosenID,
                        pid: chosen.item.pid,
                        window: chosen.axElement,
                        fallbackFrameQuartz: chosen.item.frameQuartz,
                        preferredScreenID: screenID
                    )
                }
            } else {
                coordinator.switchToApp(
                    bundleID: chosenID,
                    preferredScreenID: screenID,
                    overrideFrameQuartz: frame,
                    sourceIconRectAppKit: sourceRect,
                    isSplitLayout: passOverrideFrameForApp
                )
            }
        } else if isCommitSplit, let targetFrame = frame {
            coordinator.onboardingSplitRingCompleteCount &+= 1
            let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if let lockedApp, lockedApp.bundleIdentifier != frontBundle && targetPID == nil {
                let metrics = LoopArtworkMetrics(settings: coordinator.settings, count: max(1, ordered.count))
                let iconSide = metrics.centerIconSize
                let sourceRect = CGRect(
                    x: savedRingCenter.x - iconSide * 0.5,
                    y: savedRingCenter.y - iconSide * 0.5,
                    width: iconSide,
                    height: iconSide
                )
                coordinator.switchToApp(
                    bundleID: lockedApp.bundleIdentifier,
                    overrideFrameQuartz: targetFrame,
                    sourceIconRectAppKit: sourceRect,
                    isSplitLayout: layout.isSplitLayout || savedCustomScale < 0.999
                )
            } else if let targetPID {
                coordinator.applyFrameToWindow(
                    pid: targetPID,
                    frameQuartz: targetFrame,
                    screenID: screenID,
                    preferredWindowFrameQuartz: targetWindowFrame
                )
            } else {
                coordinator.applySplitLayoutToFrontmostWindow(layout: layout, screenID: screenID, overrideFrameQuartz: targetFrame)
            }
            if layout.isSplitLayout, savedCustomScale >= 0.999 {
                let placed = targetPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                    ?? lockedApp?.bundleIdentifier ?? frontBundle
                coordinator.offerSplitFillPicker(of: targetFrame, bundleID: placed)
            }
        }
    }

    // MARK: - Active Session HID Watchdog

    private func startSessionWatchdog() {
        stopSessionWatchdog()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkSessionWatchdog()
            }
        }
        sessionWatchdogTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopSessionWatchdog() {
        sessionWatchdogTimer?.invalidate()
        sessionWatchdogTimer = nil
    }

    private func checkSessionWatchdog() {
        guard isHoldingTrigger else {
            stopSessionWatchdog()
            if state.isVisible && !isKeyboardLatched && triggerSource == .none {
                state.isVisible = false
                ringPanel.alphaValue = 0
                ringPanel.orderOut(nil)
                hidePreview()
            }
            return
        }

        switch triggerSource {
        case .mouse(let btn):
            if let cgBtn = CGMouseButton(rawValue: UInt32(btn)),
               !CGEventSource.buttonState(.hidSystemState, button: cgBtn) {
                endTriggerSession(commit: state.isVisible)
            }
        case .optionTabSplit, .optionScrollSplit:
            if !CGEventSource.flagsState(.hidSystemState).contains(.maskAlternate) {
                endTriggerSession(commit: state.isVisible)
            }
        case .modifierHold(let modKey, _):
            let flags = CGEventSource.flagsState(.hidSystemState)
            let stillHeld: Bool = switch modKey {
            case .leftOption, .rightOption: flags.contains(.maskAlternate)
            case .leftControl: flags.contains(.maskControl)
            case .rightCommand: flags.contains(.maskCommand)
            case .fnKey: flags.contains(.maskSecondaryFn)
            case .controlOption: flags.contains(.maskControl) && flags.contains(.maskAlternate)
            }
            if !stillHeld {
                endTriggerSession(commit: state.isVisible)
            }
        case .keyboardCombo, .splitHotkey, .none:
            break
        }
    }
}

// MARK: - Live Popup Ring Wrapper

private struct LoopRadialRingView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: LoopRadialState

    var body: some View {
        let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        let lockedRenderItem: LoopRadialRenderItem? = state.lockedSplitApp.map {
            LoopRadialRenderItem(
                id: $0.bundleIdentifier,
                name: $0.displayName,
                icon: coordinator.discovery.icon(for: $0),
                isRunning: coordinator.runtimeInfo[$0.bundleIdentifier]?.isRunning == true
            )
        }
        let selectedWindowBadge: String? = {
            guard state.mode == .appSwitcher,
                  let wIdx = state.selectedAppWindowIndex,
                  state.selectedAppWindows.count >= 2 else { return nil }
            return "\(wIdx + 1)/\(state.selectedAppWindows.count)"
        }()
        LoopRadialArtwork(
            items: apps.map {
                let isSessionQuit = state.sessionQuitBundleIDs.contains($0.bundleIdentifier)
                return LoopRadialRenderItem(
                    id: $0.bundleIdentifier,
                    name: $0.displayName,
                    icon: coordinator.discovery.icon(for: $0),
                    isRunning: !isSessionQuit && coordinator.runtimeInfo[$0.bundleIdentifier]?.isRunning == true,
                    badgeLabel: isSessionQuit ? nil : (coordinator.settings.showNotificationBadges ? coordinator.runtimeInfo[$0.bundleIdentifier]?.badgeLabel : nil),
                    isQuickQuitting: state.quickQuitFlashBundleID == $0.bundleIdentifier
                )
            },
            selectedIndex: state.selectedIndex,
            committedIndex: state.committedIndex,
            wedgeRotationDegrees: state.wedgeRotationDegrees,
            isShown: state.isVisible,
            settings: coordinator.settings,
            isAccessibilityTrusted: coordinator.isAccessibilityTrusted,
            continuousAnimation: state.isVisible,
            useBehindWindowBlur: true,
            mode: state.mode,
            layoutTarget: state.layoutTarget,
            splitSectorIndex: state.splitSectorIndex,
            lockedSplitAppItem: lockedRenderItem,
            splitTargetIcon: state.splitTargetIcon,
            splitTargetColorKey: state.splitTargetColorKey,
            selectedWindowBadge: selectedWindowBadge
        )
    }
}

// MARK: - Reusable Multi-Style Saturated Loop Artwork + 120fps Particle Engine

public struct LoopRadialRenderItem: Identifiable {
    public let id: String
    public let name: String
    public let icon: NSImage
    public let isRunning: Bool
    public let badgeLabel: String?
    public let isQuickQuitting: Bool

    public init(id: String, name: String, icon: NSImage, isRunning: Bool, badgeLabel: String? = nil, isQuickQuitting: Bool = false) {
        self.id = id
        self.name = name
        self.icon = icon
        self.isRunning = isRunning
        self.badgeLabel = badgeLabel
        self.isQuickQuitting = isQuickQuitting
    }
}

public struct LoopRadialArtwork: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let items: [LoopRadialRenderItem]
    public let selectedIndex: Int?
    public let committedIndex: Int?
    public let wedgeRotationDegrees: Double
    public let isShown: Bool
    public let settings: StageSettings
    public let isAccessibilityTrusted: Bool
    public let continuousAnimation: Bool
    public let useBehindWindowBlur: Bool
    public let mode: LoopRadialMode
    public let layoutTarget: RadialLayoutTarget
    public let splitSectorIndex: Int?
    public let lockedSplitAppItem: LoopRadialRenderItem?
    public let splitTargetIcon: NSImage?
    public let splitTargetColorKey: String?
    public let selectedWindowBadge: String?

    @State private var burstTime: TimeInterval = 0
    @State private var burstAngleRad: Double = -.pi / 2
    @State private var flourishTriggerTime: TimeInterval = 0
    @State private var flourishDelay: TimeInterval = 0
    @State private var flourishActive: Bool = false
    @State private var flourishStopWork: DispatchWorkItem?
    @State private var flourishStyle: AppearAnimationStyle = .roll

    public static func panelSize(for settings: StageSettings) -> CGFloat {
        LoopArtworkMetrics.panelSize(for: settings)
    }

    public static func previewLayoutMetrics(
        for settings: StageSettings,
        count: Int
    ) -> (panelSide: CGFloat, orbit: CGFloat, iconSize: CGFloat) {
        let m = LoopArtworkMetrics(settings: settings, count: count)
        return (LoopArtworkMetrics.panelSize(for: settings), m.orbit, m.iconSize)
    }

    public init(
        items: [LoopRadialRenderItem],
        selectedIndex: Int?,
        committedIndex: Int? = nil,
        wedgeRotationDegrees: Double,
        isShown: Bool,
        settings: StageSettings,
        isAccessibilityTrusted: Bool,
        continuousAnimation: Bool = true,
        useBehindWindowBlur: Bool = true,
        mode: LoopRadialMode = .appSwitcher,
        layoutTarget: RadialLayoutTarget = .stage,
        splitSectorIndex: Int? = nil,
        lockedSplitAppItem: LoopRadialRenderItem? = nil,
        splitTargetIcon: NSImage? = nil,
        splitTargetColorKey: String? = nil,
        selectedWindowBadge: String? = nil
    ) {
        self.items = items
        self.selectedIndex = selectedIndex
        self.committedIndex = committedIndex
        self.wedgeRotationDegrees = wedgeRotationDegrees
        self.isShown = isShown
        self.settings = settings
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.continuousAnimation = continuousAnimation
        self.useBehindWindowBlur = useBehindWindowBlur
        self.mode = mode
        self.layoutTarget = layoutTarget
        self.splitSectorIndex = splitSectorIndex
        self.lockedSplitAppItem = lockedSplitAppItem
        self.splitTargetIcon = splitTargetIcon
        self.splitTargetColorKey = splitTargetColorKey
        self.selectedWindowBadge = selectedWindowBadge
    }

    private var metrics: LoopArtworkMetrics {
        LoopArtworkMetrics(settings: settings, count: mode == .splitLayout ? 8 : items.count)
    }

    private var focusedAdaptiveSource: (icon: NSImage, key: String)? {
        if mode == .splitLayout {
            if let app = lockedSplitAppItem {
                return (app.icon, app.id)
            }
            if let icon = splitTargetIcon {
                return (icon, splitTargetColorKey ?? "split-target")
            }
            return nil
        }
        let idx = selectedIndex ?? committedIndex
        if let idx, idx >= 0, idx < items.count {
            return (items[idx].icon, items[idx].id)
        }
        return nil
    }

    private var adaptiveColorAnimationKey: String {
        guard settings.radialTheme == .adaptiveApp else {
            return settings.radialTheme.rawValue
        }
        return focusedAdaptiveSource?.key ?? "idle"
    }

    private var palette: (primary: Color, secondary: Color) {
        let source = focusedAdaptiveSource
        return LoopThemeColors.colors(
            for: settings,
            adaptiveIcon: source?.icon,
            adaptiveCacheKey: source?.key
        )
    }

    /// Reduce Motion always maps to the plain fade.
    private var appearStyle: AppearAnimationStyle {
        reduceMotion ? .flash : settings.appearAnimationStyle
    }

    public var body: some View {
        let colorAnim: Animation? = (reduceMotion || settings.ringAnimationSpeed.isInstant)
            ? nil
            : .easeInOut(duration: 0.18)
        let appearProgress: Double = isShown ? 1.0 : 0.0
        let emblemAnim: Animation? = (reduceMotion || settings.ringAnimationSpeed.isInstant || appearStyle == .flash)
            ? nil
            : .easeOut(duration: isShown ? 0.16 : 0.08)

        ZStack {
            particlesLayer
                .opacity(isShown ? 1.0 : 0.0)
            detachedBackdropLayer(metrics: metrics)
            ZStack {
                ZStack {
                    ringBody(metrics: metrics, palette: palette)
                        .animation(colorAnim, value: adaptiveColorAnimationKey)
                    if mode == .splitLayout && splitSectorIndex == nil {
                        Circle()
                            .strokeBorder(palette.primary.opacity(0.85), lineWidth: 3)
                            .frame(width: max(20, metrics.ringDiameter - metrics.thickness * 2), height: max(20, metrics.ringDiameter - metrics.thickness * 2))
                            .animation(colorAnim, value: adaptiveColorAnimationKey)
                    }
                }
                .modifier(LoopRingAppearChromeModifier(
                    progress: appearProgress,
                    style: appearStyle,
                    metrics: metrics,
                    palette: palette,
                    shadow: ringShadowStyle(palette: palette),
                    isDark: colorScheme == .dark
                ))
                centerEmblemLayer
                    .scaleEffect(isShown ? 1.0 : 0.78)
                    .opacity(isShown ? 1.0 : 0.0)
                    .animation(emblemAnim, value: isShown)
                if mode != .splitLayout {
                    satellitesLayer(metrics: metrics, accent: palette.primary)
                }
            }
            .modifier(LoopFlipSceneModifier(
                progress: appearProgress,
                style: appearStyle
            ))

            LoopAppearFlourishCanvas(
                style: flourishStyle,
                metrics: metrics,
                palette: palette,
                triggerTime: flourishTriggerTime,
                delay: flourishDelay,
                isActive: flourishActive,
                isDark: colorScheme == .dark
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isShown) { _, newValue in
            handleAppearTransition(newValue)
        }
        .onChange(of: selectedIndex) { _, newValue in
            handleSelectionChange(newValue)
        }
        .onChange(of: splitSectorIndex) { _, newValue in
            guard mode == .splitLayout, let sec = newValue else { return }
            burstAngleRad = -Double.pi / 2.0 + Double(sec) * (.pi / 4.0)
            burstTime = ProcessInfo.processInfo.systemUptime
        }
        .onDisappear {
            flourishStopWork?.cancel()
            flourishStopWork = nil
        }
    }

    private func handleAppearTransition(_ newValue: Bool) {
        flourishStopWork?.cancel()
        flourishStopWork = nil

        guard newValue,
              !reduceMotion,
              !settings.ringAnimationSpeed.isInstant,
              appearStyle != .flash else {
            flourishActive = false
            flourishTriggerTime = 0
            return
        }

        let delay = LoopAppearAnimationTiming.flourishDelay(for: appearStyle, speed: settings.ringAnimationSpeed)
        flourishStyle = appearStyle
        flourishDelay = delay
        flourishTriggerTime = ProcessInfo.processInfo.systemUptime
        flourishActive = true

        let stopAfter = delay + LoopAppearFlourishCanvas.totalLifetime + 0.08
        let work = DispatchWorkItem {
            flourishActive = false
        }
        flourishStopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stopAfter, execute: work)
    }

    private func ringShadowStyle(palette: (primary: Color, secondary: Color)) -> (color: Color, radius: CGFloat, y: CGFloat) {
        switch settings.radialStyle {
        case .classicTahoe, .solidDial:
            return (.black.opacity(colorScheme == .dark ? 0.32 : 0.16), 16, 6)
        case .minimalHalo:
            return (.black.opacity(0.18), 10, 0)
        }
    }

    /// Renders `NSVisualEffectView` outside 3D/masked appear chrome for Fan Unfold and 3D flips so the
    /// full-circle behind-window blur never sits as a stationary ghost ring behind the unfolding or flipping ring.
    @ViewBuilder
    private func detachedBackdropLayer(metrics: LoopArtworkMetrics) -> some View {
        if useBehindWindowBlur && (appearStyle == .fanUnfold || appearStyle == .roll || appearStyle == .mirrorFlip) {
            let d = metrics.ringDiameter
            let cr = metrics.cornerRadius
            let maskKind: LoopBlurView.MaskKind = {
                switch settings.radialStyle {
                case .solidDial:
                    return .circle(diameter: d)
                case .minimalHalo:
                    let thin = min(16, max(8, metrics.thickness))
                    return .donut(diameter: d, thickness: thin)
                case .classicTahoe:
                    let isCircle = cr >= d / 2 - 2
                    return isCircle
                        ? .donut(diameter: d, thickness: metrics.thickness)
                        : .squircleDonut(diameter: d, cornerRadius: cr, thickness: metrics.thickness)
                }
            }()
            let mat = nativeGlassMaterial(for: settings.glassStyle)
            let alpha = CGFloat(glass.blurAlpha)
            let openDur = LoopAppearAnimationTiming.openDuration(for: appearStyle, speed: settings.ringAnimationSpeed)
            let is3DFlip = (appearStyle == .roll || appearStyle == .mirrorFlip)
            let fadeDuration = is3DFlip ? 0.08 : 0.09
            let fadeFraction = is3DFlip ? 0.86 : 0.90
            let blurAnim: Animation? = (reduceMotion || settings.ringAnimationSpeed.isInstant || !isShown)
                ? nil
                : .easeIn(duration: fadeDuration).delay(openDur * fadeFraction)
            LoopBlurView(material: mat, mask: maskKind, blurAlpha: alpha)
                .frame(width: d, height: d)
                .opacity(isShown ? 1.0 : 0.0)
                .animation(blurAnim, value: isShown)
                .allowsHitTesting(false)
        }
    }

    private func handleSelectionChange(_ newValue: Int?) {
        guard let idx = newValue, !items.isEmpty else { return }
        let step: Double = (2.0 * Double.pi) / Double(items.count)
        burstAngleRad = -Double.pi / 2.0 + step * Double(idx)
        burstTime = ProcessInfo.processInfo.systemUptime
    }

    @ViewBuilder
    private var particlesLayer: some View {
        let pStyle = settings.effectiveParticleStyle
        let activeSelectionIndex = (mode == .splitLayout) ? splitSectorIndex : selectedIndex
        if pStyle != .off && isShown && !reduceMotion {
            if pStyle.isVortexStyle {
                LoopVortexParticleLayer(
                    style: pStyle,
                    metrics: metrics,
                    palette: palette,
                    selectedIndex: activeSelectionIndex,
                    burstTime: burstTime,
                    burstAngleRad: burstAngleRad,
                    activeTimeline: continuousAnimation,
                    frameRate: activeSelectionIndex == nil ? 60 : 120
                )
            } else {
                LoopParticleCanvas(
                    style: pStyle,
                    metrics: metrics,
                    palette: palette,
                    selectedIndex: activeSelectionIndex,
                    wedgeRotationDegrees: wedgeRotationDegrees,
                    burstTime: burstTime,
                    burstAngleRad: burstAngleRad,
                    activeTimeline: continuousAnimation,
                    frameRate: activeSelectionIndex == nil ? 60 : 120,
                    isDark: colorScheme == .dark
                )
            }
        }
    }

    private func satellitesLayer(metrics: LoopArtworkMetrics, accent: Color) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
            LoopArtworkSatellite(
                item: item,
                index: idx,
                count: items.count,
                metrics: metrics,
                selectedIndex: selectedIndex,
                committedIndex: committedIndex,
                isShown: isShown,
                accent: accent,
                appearStyle: appearStyle,
                animationSpeed: settings.ringAnimationSpeed
            )
        }
    }

    @ViewBuilder
    private var centerEmblemLayer: some View {
        if mode == .splitLayout {
            if let app = lockedSplitAppItem {
                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: min(36, metrics.centerIconSize * 0.72), height: min(36, metrics.centerIconSize * 0.72))
                    .shadow(color: .black.opacity(0.22), radius: 4)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        } else if let idx = selectedIndex, idx >= 0, idx < items.count {
            let picked = items[idx]
            Image(nsImage: picked.icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: metrics.centerIconSize, height: metrics.centerIconSize)
                .saturation(picked.isRunning ? 1.0 : 0.78)
                .overlay(alignment: .topTrailing) {
                    if let badge = picked.badgeLabel, !badge.isEmpty {
                        UnreadBadge(label: badge, iconSize: metrics.centerIconSize)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let winBadge = selectedWindowBadge, !winBadge.isEmpty {
                        Text(winBadge)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6))
                            .shadow(color: .black.opacity(0.30), radius: 2, y: 1)
                            .offset(y: 7)
                    }
                }
                .shadow(color: .black.opacity(0.24), radius: 6, y: 2)
                .transition(.scale(scale: 0.72).combined(with: .opacity))
        } else if items.isEmpty {
            VStack(spacing: 3) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L10n.t("松手添加应用", "Release to Add"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func ringBody(metrics: LoopArtworkMetrics, palette: (primary: Color, secondary: Color)) -> some View {
        switch settings.radialStyle {
        case .classicTahoe:
            saturatedTahoeRingBody(metrics: metrics, palette: palette)
        case .solidDial:
            solidDialBody(metrics: metrics, palette: palette)
        case .minimalHalo:
            minimalHaloBody(metrics: metrics, palette: palette)
        }
    }

    @ViewBuilder
    private func backdropBlurView(
        mask: LoopBlurView.MaskKind,
        diameter: CGFloat,
        cornerRadius: CGFloat,
        thickness: CGFloat,
        isCircle: Bool,
        isSolidDisc: Bool = false
    ) -> some View {
        let mat = nativeGlassMaterial(for: settings.glassStyle)
        let alpha = CGFloat(glass.blurAlpha)
        if useBehindWindowBlur {
            if appearStyle == .fanUnfold || appearStyle == .roll || appearStyle == .mirrorFlip {
                Color.clear
            } else {
                LoopBlurView(material: mat, mask: mask, blurAlpha: alpha)
                    .opacity(isShown ? 1.0 : 0.0)
                    .animation(
                        (reduceMotion || settings.ringAnimationSpeed.isInstant || appearStyle == .flash)
                            ? nil
                            : (isShown ? .easeOut(duration: 0.14).delay(0.04) : .easeOut(duration: 0.04)),
                        value: isShown
                    )
            }
        } else {
            Group {
                if isSolidDisc {
                    Circle().fill(previewSwiftUIMaterial)
                } else if isCircle {
                    Circle().strokeBorder(previewSwiftUIMaterial, lineWidth: thickness)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(previewSwiftUIMaterial, lineWidth: thickness)
                }
            }
            .opacity(glass.isClearGlass ? glass.blurAlpha : 1.0)
        }
    }

    private var previewSwiftUIMaterial: Material {
        switch settings.glassStyle {
        case .clear: return .ultraThinMaterial
        case .regular: return .regularMaterial
        case .frosted: return .thickMaterial
        }
    }

    @ViewBuilder
    private func strokeRingMask(isCircle: Bool, cornerRadius: CGFloat, thickness: CGFloat) -> some View {
        if isCircle {
            Circle().strokeBorder(.black, lineWidth: thickness)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.black, lineWidth: thickness)
        }
    }

    private var glass: StageSettings.RingGlassMetrics {
        settings.ringGlassMetrics(isDark: colorScheme == .dark, reduceTransparency: reduceTransparency)
    }

    /// Lit edges that keep a clear ring readable on any wallpaper. Matches the Dock's glass rim.
    @ViewBuilder
    private func liquidRim<S: InsettableShape>(outer: S, innerInset: CGFloat?) -> some View {
        if glass.isClearGlass {
            let isDark = colorScheme == .dark
            let rim = StageSettings.glassRimMetrics(forFrost: settings.clampedGlassOpacity, isDark: isDark)
            let bevel = iRingDesignTokens.lightGlassRimAngularGradient(peak: rim.bevelPeakAlpha, mid: rim.bevelMidAlpha)
            let specular = iRingDesignTokens.lightGlassRimAngularGradient(peak: rim.specularPeakAlpha, mid: rim.specularMidAlpha)
            let contact = Color.black.opacity(rim.outerContactAlpha * (isDark ? 0.45 : 1.0))
            ZStack {
                outer.inset(by: 1.3).stroke(bevel, lineWidth: rim.bevelWidth)
                    .blur(radius: rim.bevelBlur)
                    .clipShape(outer)
                outer.inset(by: 0.9).stroke(specular, lineWidth: 1.2)
                outer.strokeBorder(contact, lineWidth: 0.6)
                if let innerInset {
                    outer.inset(by: innerInset - 1.0).stroke(specular, lineWidth: 1.2)
                    outer.inset(by: innerInset).stroke(contact, lineWidth: 0.6)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var isAppleGlassTheme: Bool {
        settings.radialTheme == .appleGlass
    }

    private func activeWedgeOverlay(
        metrics: LoopArtworkMetrics,
        palette: (primary: Color, secondary: Color),
        sweep: Double? = nil
    ) -> some View {
        let hasSelection = (mode == .splitLayout) ? (splitSectorIndex != nil) : (selectedIndex != nil)
        let targetSweep = (mode == .splitLayout) ? 45.0 : (sweep ?? metrics.wedgeSweep)
        let spec = settings.glassSpecularIntensity
        let outerR = metrics.ringDiameter / 2
        let innerR = settings.radialStyle == .solidDial ? 0 : max(0, outerR - metrics.thickness)
        let stops: [Gradient.Stop] = (isAppleGlassTheme && colorScheme == .dark)
            ? [
                .init(color: palette.secondary.opacity(0.62), location: 0),
                .init(color: Color.white.opacity(colorScheme == .dark ? (0.30 + spec * 0.25) : (0.55 + spec * 0.35)), location: 1)
            ]
            : [
                .init(color: palette.primary.mix(with: palette.secondary, by: 0.30), location: 0),
                .init(color: palette.primary, location: 1)
            ]
        return RadialGradient(
            stops: stops,
            center: .center,
            startRadius: innerR,
            endRadius: outerR
        )
        .overlay {
            LinearGradient(
                colors: [Color.white.opacity(isAppleGlassTheme ? (0.20 + spec * 0.26) : 0.06), .clear],
                startPoint: .top,
                endPoint: .center
            )
        }
        .mask {
            LoopPieSliceShape(
                sweepDegrees: hasSelection ? targetSweep : 6
            )
            .animation(
                (reduceMotion || settings.ringAnimationSpeed.isInstant)
                    ? nil
                    : .spring(response: max(0.07, settings.ringAnimationSpeed.ringSpringResponse * 0.42), dampingFraction: 0.88),
                value: hasSelection
            )
            .rotationEffect(.degrees(wedgeRotationDegrees))
        }
        .opacity(hasSelection ? glass.wedgeAlpha : 0.0)
        .animation(.easeOut(duration: 0.07), value: hasSelection)
    }

    // 1 & 2. Saturated Loop Tahoe Ring & Squircle (NSVisualEffectView OUTSIDE .compositingGroup)
    private func saturatedTahoeRingBody(
        metrics: LoopArtworkMetrics,
        palette: (primary: Color, secondary: Color)
    ) -> some View {
        let d = metrics.ringDiameter
        let cr = metrics.cornerRadius
        let thickness = metrics.thickness
        let isCircle = cr >= d / 2 - 2
        let maskKind: LoopBlurView.MaskKind = isCircle
            ? .donut(diameter: d, thickness: thickness)
            : .squircleDonut(diameter: d, cornerRadius: cr, thickness: thickness)
        let spec = settings.glassSpecularIntensity
        let innerRimColor: Color = .white.opacity(colorScheme == .dark ? spec * (isAppleGlassTheme ? 0.56 : 0.40) : spec * (isAppleGlassTheme ? 1.0 : 0.92))
        let outerRimColor: Color = .white.opacity(colorScheme == .dark ? spec * (isAppleGlassTheme ? 0.52 : 0.36) : spec * (isAppleGlassTheme ? 1.0 : 0.88))
        // Near-opaque by default. It only turns see-through when the ring is set to follow the glass clarity.
        let ringTint: Color = (colorScheme == .dark
            ? Color(red: 0.10, green: 0.11, blue: 0.14)
            : Color(red: 0.95, green: 0.955, blue: 0.965)).opacity(glass.tintAlpha)

        return ZStack {
            backdropBlurView(mask: maskKind, diameter: d, cornerRadius: cr, thickness: thickness, isCircle: isCircle)
                .frame(width: d, height: d)

            ZStack {
                Color.clear
                    .overlay(ringTint)
                    .overlay(activeWedgeOverlay(metrics: metrics, palette: palette))
                    .mask {
                        strokeRingMask(isCircle: isCircle, cornerRadius: cr, thickness: thickness)
                    }

                Group {
                    if isCircle {
                        Circle().strokeBorder(outerRimColor, lineWidth: isAppleGlassTheme ? 1.0 : 0.85)
                        Circle()
                            .inset(by: thickness - 0.5)
                            .strokeBorder(lineWidth: 0.75)
                            .foregroundStyle(innerRimColor)
                            .mask {
                                LinearGradient(colors: [.white, .clear, .white], startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                        liquidRim(outer: Circle(), innerInset: thickness)
                    } else {
                        RoundedRectangle(cornerRadius: cr, style: .continuous)
                            .strokeBorder(outerRimColor, lineWidth: isAppleGlassTheme ? 1.0 : 0.85)
                        RoundedRectangle(cornerRadius: cr, style: .continuous)
                            .inset(by: thickness - 0.5)
                            .strokeBorder(lineWidth: 0.75)
                            .foregroundStyle(innerRimColor)
                            .mask {
                                LinearGradient(colors: [.white, .clear, .white], startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                        liquidRim(outer: RoundedRectangle(cornerRadius: cr, style: .continuous), innerInset: thickness)
                    }
                }
            }
            .compositingGroup()
        }
        .frame(width: d, height: d)
    }

    // 4. Solid VisionOS Translucent Disc + Vivid Pie Wedge
    private func solidDialBody(
        metrics: LoopArtworkMetrics,
        palette: (primary: Color, secondary: Color)
    ) -> some View {
        let d = metrics.ringDiameter
        let spec = settings.glassSpecularIntensity
        let discTint: Color = (colorScheme == .dark
            ? Color(red: 0.09, green: 0.10, blue: 0.13)
            : Color(red: 0.95, green: 0.955, blue: 0.965)).opacity(glass.tintAlpha)
        let discRim: Color = .white.opacity(colorScheme == .dark ? spec * 0.50 : spec * 0.95)

        return ZStack {
            backdropBlurView(
                mask: .circle(diameter: d),
                diameter: d,
                cornerRadius: d / 2,
                thickness: d / 2,
                isCircle: true,
                isSolidDisc: true
            )
            .frame(width: d, height: d)

            ZStack {
                Circle().fill(discTint)
                activeWedgeOverlay(metrics: metrics, palette: palette)
                    .opacity(0.94)
                    .clipShape(Circle())
                Circle()
                    .strokeBorder(discRim, lineWidth: isAppleGlassTheme ? 1.0 : 0.85)
                liquidRim(outer: Circle(), innerInset: nil)
            }
            .compositingGroup()
        }
        .frame(width: d, height: d)
    }

    // 5. Minimal Architectural Halo
    private func minimalHaloBody(
        metrics: LoopArtworkMetrics,
        palette: (primary: Color, secondary: Color)
    ) -> some View {
        let d = metrics.ringDiameter
        let thin = min(16, max(8, metrics.thickness))
        let hasSelection = (mode == .splitLayout) ? (splitSectorIndex != nil) : (selectedIndex != nil)
        let frost = settings.glassOpacity
        let spec = settings.glassSpecularIntensity
        let haloBase: Color = colorScheme == .dark
            ? Color.white.opacity(0.08 + frost * 0.34)
            : .white.opacity(frost * 0.90)

        return ZStack {
            backdropBlurView(
                mask: .donut(diameter: d, thickness: thin),
                diameter: d,
                cornerRadius: d / 2,
                thickness: thin,
                isCircle: true
            )
            .frame(width: d, height: d)

            ZStack {
                Circle()
                    .strokeBorder(haloBase, lineWidth: thin)
                Circle()
                    .strokeBorder(Color.primary.opacity(glass.isClearGlass ? 0.05 : 0.12), lineWidth: thin)

                if hasSelection {
                    activeWedgeOverlay(
                        metrics: metrics,
                        palette: palette,
                        sweep: max(36, metrics.wedgeSweep * 0.90)
                    )
                    .mask {
                        Circle().strokeBorder(.black, lineWidth: thin)
                    }
                    .shadow(color: palette.primary.opacity(0.50), radius: 7)
                }

                if isAppleGlassTheme {
                    Circle().strokeBorder(Color.white.opacity(spec * 0.90), lineWidth: 0.8)
                }
                liquidRim(outer: Circle(), innerInset: thin)
            }
            .compositingGroup()
        }
        .frame(width: d, height: d)
    }
}

// MARK: - Appear & Dismiss Timing + 4 Expressive Ring Effects (+ None)

public enum LoopAppearAnimationTiming {
    public static func openDuration(for style: AppearAnimationStyle, speed: AnimationSpeedPreset) -> Double {
        guard !speed.isInstant else { return 0.0 }
        switch style {
        case .roll:
            return max(0.28, speed.ringSpringResponse * 1.75)
        case .mirrorFlip:
            return max(0.30, speed.ringSpringResponse * 1.80)
        case .flash:
            return 0.0
        case .fanUnfold:
            return max(0.30, speed.ringSpringResponse * 1.85)
        case .irisAperture:
            return max(0.16, speed.ringSpringResponse * 1.08) * 1.35
        }
    }

    public static func flourishDelay(for style: AppearAnimationStyle, speed: AnimationSpeedPreset) -> Double {
        let open = openDuration(for: style, speed: speed)
        switch style {
        case .fanUnfold:
            return open * 0.84
        case .irisAperture:
            return open * 0.56
        case .roll, .mirrorFlip:
            return open * 0.74
        case .flash:
            return 0.0
        }
    }

    public static func openAnimation(for style: AppearAnimationStyle, speed: AnimationSpeedPreset) -> Animation? {
        guard !speed.isInstant else { return nil }
        switch style {
        case .roll:
            return .timingCurve(0.12, 0.92, 0.22, 1.0, duration: openDuration(for: .roll, speed: speed))
        case .mirrorFlip:
            return .timingCurve(0.14, 0.90, 0.22, 1.0, duration: openDuration(for: .mirrorFlip, speed: speed))
        case .flash:
            return nil
        case .fanUnfold:
            return .timingCurve(0.18, 0.94, 0.24, 1.0, duration: openDuration(for: .fanUnfold, speed: speed))
        case .irisAperture:
            return .spring(response: max(0.16, speed.ringSpringResponse * 1.08), dampingFraction: 0.78)
        }
    }

    public static func closeDuration(
        for style: AppearAnimationStyle,
        speed: AnimationSpeedPreset,
        didCommit: Bool,
        reduceMotion: Bool
    ) -> Double {
        guard !speed.isInstant, !reduceMotion, style != .flash else { return 0.0 }
        switch style {
        case .roll, .mirrorFlip, .fanUnfold, .irisAperture:
            return max(0.18, speed.fadeOutDuration * 1.75)
        case .flash:
            return 0.0
        }
    }

    public static func closeAnimation(for style: AppearAnimationStyle, duration: Double) -> Animation {
        switch style {
        case .roll, .mirrorFlip:
            return .timingCurve(0.45, 0.0, 0.88, 1.0, duration: duration)
        case .fanUnfold:
            return .timingCurve(0.42, 0.0, 0.85, 1.0, duration: duration)
        default:
            return .easeOut(duration: duration)
        }
    }
}

/// Clockwise pie-sweep mask from 12 o'clock (`-90°`) used by Fan Unfold.
private struct LoopFanSweepShape: Shape {
    var sweepFraction: Double

    var animatableData: Double {
        get { sweepFraction }
        set { sweepFraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clamped = min(1.0, max(0.0, sweepFraction))
        if clamped <= 0.001 {
            return Path()
        }
        if clamped >= 0.999 {
            return Path(rect.insetBy(dx: -80, dy: -80))
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = max(rect.width, rect.height) + 80
        var p = Path()
        p.move(to: center)
        p.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(-90),
            endAngle: .degrees(-90 + 360.0 * clamped),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// Drives 720° double-spin 3D flips (horizontal Coin Flip and vertical Mirror Flip) across ring, center emblem, and icons.
private struct LoopFlipSceneModifier: AnimatableModifier {
    var progress: Double
    let style: AppearAnimationStyle

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        switch style {
        case .roll:
            let clampedP = min(1.0, max(0.0, progress))
            let baseAngle = (1.0 - clampedP) * -720.0
            let overshoot = (clampedP > 0.86 && clampedP < 1.0)
                ? sin(((clampedP - 0.86) / 0.14) * .pi) * 6.5
                : 0.0
            let totalAngle = baseAngle + overshoot
            let tossArch = sin(clampedP * .pi) * 0.10
            let scale = max(0.2, 0.42 + 0.58 * clampedP + tossArch)
            let opacity = min(1.0, clampedP * 3.8)
            content
                .scaleEffect(scale)
                .rotation3DEffect(
                    .degrees(totalAngle),
                    axis: (x: 0.14, y: 1.0, z: 0.0),
                    anchor: .center,
                    perspective: 0.42
                )
                .opacity(opacity)
        case .mirrorFlip:
            let clampedP = min(1.0, max(0.0, progress))
            let baseAngle = (1.0 - clampedP) * 720.0
            let overshoot = (clampedP > 0.85 && clampedP < 1.0)
                ? -sin(((clampedP - 0.85) / 0.15) * .pi) * 7.0
                : 0.0
            let totalAngle = baseAngle + overshoot
            let tossArch = sin(clampedP * .pi) * 0.11
            let scale = max(0.2, 0.44 + 0.56 * clampedP + tossArch)
            let dropOffsetY = CGFloat((1.0 - clampedP) * -14.0)
            let opacity = min(1.0, clampedP * 3.8)
            content
                .scaleEffect(scale)
                .rotation3DEffect(
                    .degrees(totalAngle),
                    axis: (x: 1.0, y: 0.08, z: 0.0),
                    anchor: .center,
                    perspective: 0.38
                )
                .offset(y: dropOffsetY)
                .opacity(opacity)
        case .fanUnfold:
            let clampedP = min(1.0, max(0.0, progress))
            let pitchTilt = (1.0 - clampedP) * 11.0
            let scale = max(0.45, 0.86 + 0.14 * clampedP)
            let opacity = min(1.0, clampedP * 4.5)
            content
                .scaleEffect(scale)
                .rotation3DEffect(
                    .degrees(pitchTilt),
                    axis: (x: 1.0, y: 0.0, z: 0.0),
                    anchor: .center,
                    perspective: 0.45
                )
                .opacity(opacity)
        default:
            content
        }
    }
}

/// Animates the ring chrome (coin/mirror specular sweeps, sweep mask + 3D pleated fan ribs & light-blade, iris twist, or instant None) with proper post-mask shadow.
private struct LoopRingAppearChromeModifier: AnimatableModifier {
    var progress: Double
    let style: AppearAnimationStyle
    let metrics: LoopArtworkMetrics
    let palette: (primary: Color, secondary: Color)
    let shadow: (color: Color, radius: CGFloat, y: CGFloat)
    let isDark: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    @ViewBuilder
    private func specularOverlay(
        isVerticalBand: Bool,
        sweepOffset: CGSize,
        bandRotationDeg: Double,
        bandSize: CGSize,
        glintOpacity: Double
    ) -> some View {
        let isCircle = metrics.cornerRadius >= metrics.ringDiameter * 0.5 - 2
        if glintOpacity > 0.01 {
            ZStack {
                LinearGradient(
                    colors: [
                        .clear,
                        palette.primary.opacity(0.45),
                        Color.white.opacity(0.92),
                        palette.primary.opacity(0.45),
                        .clear
                    ],
                    startPoint: isVerticalBand ? .leading : .top,
                    endPoint: isVerticalBand ? .trailing : .bottom
                )
                .frame(width: bandSize.width, height: bandSize.height)
                .rotationEffect(.degrees(bandRotationDeg))
                .offset(sweepOffset)

                Group {
                    if isCircle {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.85), palette.primary.opacity(0.45), Color.white.opacity(0.85)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 2.2
                            )
                    } else {
                        RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.85), palette.primary.opacity(0.45), Color.white.opacity(0.85)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 2.2
                            )
                    }
                }
            }
            .frame(width: metrics.ringDiameter, height: metrics.ringDiameter)
            .mask {
                if isCircle {
                    Circle().frame(width: metrics.ringDiameter, height: metrics.ringDiameter)
                } else {
                    RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                        .frame(width: metrics.ringDiameter, height: metrics.ringDiameter)
                }
            }
            .opacity(glintOpacity)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let p = progress
        let clampedP = min(1.0, max(0.0, p))
        switch style {
        case .roll, .mirrorFlip:
            let isMirror = (style == .mirrorFlip)
            let angleRad = (1.0 - clampedP) * (isMirror ? 720.0 : -720.0) * .pi / 180.0
            let faceFacing = abs(cos(angleRad))
            let edgeFactor = abs(sin(angleRad))
            let isSpinning = clampedP > 0.02 && clampedP < 0.98
            let glintOpacity = isSpinning ? edgeFactor * (isMirror ? 0.68 : 0.65) * (1.0 - clampedP * 0.20) : 0.0
            let sweepOffset: CGSize = isMirror
                ? CGSize(width: 0, height: CGFloat(cos(angleRad)) * metrics.ringDiameter * 0.34)
                : CGSize(width: CGFloat(cos(angleRad)) * metrics.ringDiameter * 0.32, height: 0)
            let bandSize: CGSize = isMirror
                ? CGSize(width: metrics.ringDiameter * 1.4, height: max(18, metrics.ringDiameter * 0.22))
                : CGSize(width: max(18, metrics.ringDiameter * 0.24), height: metrics.ringDiameter * 1.4)
            let bandRotationDeg: Double = isMirror ? -8.0 : 18.0
            let shadowY = isMirror ? shadow.y * CGFloat(0.45 + 0.55 * faceFacing) : shadow.y
            content
                .brightness(isSpinning ? 0.06 * edgeFactor : 0.0)
                .overlay {
                    specularOverlay(
                        isVerticalBand: !isMirror,
                        sweepOffset: sweepOffset,
                        bandRotationDeg: bandRotationDeg,
                        bandSize: bandSize,
                        glintOpacity: glintOpacity
                    )
                }
                .shadow(
                    color: shadow.color.opacity(0.35 + 0.65 * faceFacing),
                    radius: shadow.radius * CGFloat(0.75 + 0.25 * faceFacing),
                    y: shadowY
                )
                .opacity(clampedP > 0.001 ? 1.0 : 0.0)
        case .flash:
            content
                .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
                .opacity(clampedP)
        case .fanUnfold:
            content
                .mask(LoopFanSweepShape(sweepFraction: clampedP))
                .shadow(
                    color: shadow.color,
                    radius: shadow.radius * CGFloat(0.84 + 0.16 * clampedP),
                    y: shadow.y * CGFloat(0.70 + 0.30 * clampedP)
                )
                .overlay {
                    if clampedP > 0.005 && clampedP < 0.995 {
                        LoopFanRibOverlay(
                            progress: clampedP,
                            metrics: metrics,
                            palette: palette,
                            isDark: isDark
                        )
                        .frame(width: metrics.ringDiameter, height: metrics.ringDiameter)
                        .allowsHitTesting(false)
                    }
                }
                .opacity(min(1.0, max(0.0, clampedP * 4.5)))
        case .irisAperture:
            content
                .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
                .scaleEffect(max(0.2, 0.36 + 0.64 * p))
                .rotationEffect(.degrees((1.0 - p) * -48.0))
                .opacity(min(1.0, max(0.0, p * 1.6)))
        }
    }
}

/// Renders cohesive accordion-like folding-fan pleats, hairline creases, and flush silk edge sheen strictly inside the ring silhouette.
private struct LoopFanRibOverlay: View {
    let progress: Double
    let metrics: LoopArtworkMetrics
    let palette: (primary: Color, secondary: Color)
    let isDark: Bool

    var body: some View {
        Canvas { ctx, size in
            let clampedP = min(1.0, max(0.0, progress))
            guard clampedP > 0.005 && clampedP < 0.995 else { return }

            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerR = metrics.ringDiameter * 0.5
            let innerR = max(6.0, outerR - metrics.thickness)
            let startDeg = -90.0
            let sweepDeg = 360.0 * clampedP
            let leadDeg = startDeg + sweepDeg
            let leadRad = leadDeg * .pi / 180.0
            let envOpacity = min(1.0, min(clampedP * 6.0, (1.0 - clampedP) * 5.5))

            // 18 accordion pleats all compressed at 12 o'clock initially and expanding together.
            let pleatCount = 18
            let foldDepth = pow(1.0 - clampedP, 0.65) * sin(min(1.0, clampedP * 4.2) * .pi * 0.5)

            if foldDepth > 0.01 {
                for i in 0..<pleatCount {
                    let a0 = startDeg + (Double(i) / Double(pleatCount)) * sweepDeg
                    let a1 = startDeg + (Double(i + 1) / Double(pleatCount)) * sweepDeg
                    guard a1 > a0 + 0.15 else { continue }

                    var pleat = Path()
                    pleat.addArc(
                        center: center,
                        radius: outerR,
                        startAngle: .degrees(a0),
                        endAngle: .degrees(a1),
                        clockwise: false
                    )
                    pleat.addArc(
                        center: center,
                        radius: innerR,
                        startAngle: .degrees(a1),
                        endAngle: .degrees(a0),
                        clockwise: true
                    )
                    pleat.closeSubpath()

                    if i % 2 == 0 {
                        ctx.fill(
                            pleat,
                            with: .color(Color.white.opacity((isDark ? 0.15 : 0.24) * foldDepth))
                        )
                    } else {
                        ctx.fill(
                            pleat,
                            with: .color(Color.black.opacity((isDark ? 0.24 : 0.12) * foldDepth))
                        )
                        ctx.fill(
                            pleat,
                            with: .color(palette.secondary.opacity(0.10 * foldDepth))
                        )
                    }
                }

                // Hairline internal fold creases moving flush with each expanding pleat.
                for i in 1..<pleatCount {
                    let creaseDeg = startDeg + (Double(i) / Double(pleatCount)) * sweepDeg
                    let rad = creaseDeg * .pi / 180.0
                    let dirX = CGFloat(cos(rad))
                    let dirY = CGFloat(sin(rad))

                    var crease = Path()
                    crease.move(to: CGPoint(x: center.x + dirX * (innerR + 0.5), y: center.y + dirY * (innerR + 0.5)))
                    crease.addLine(to: CGPoint(x: center.x + dirX * (outerR - 0.5), y: center.y + dirY * (outerR - 0.5)))

                    let isMountain = (i % 2 == 0)
                    let creaseColor: Color = isMountain
                        ? Color.white.opacity((isDark ? 0.24 : 0.36) * foldDepth)
                        : Color.black.opacity((isDark ? 0.22 : 0.12) * foldDepth)
                    ctx.stroke(crease, with: .color(creaseColor), style: StrokeStyle(lineWidth: 0.7, lineCap: .butt))
                }
            }

            // Integrated silk sweep sheen trailing behind the leading fold strictly inside [innerR, outerR].
            let wakeDeg = min(42.0, sweepDeg)
            if wakeDeg > 1.2 {
                let wakeStartDeg = leadDeg - wakeDeg
                let wakeStartRad = wakeStartDeg * .pi / 180.0
                let frac = wakeDeg / 360.0
                let midR = (innerR + outerR) * 0.5

                var wakeArc = Path()
                wakeArc.addArc(
                    center: center,
                    radius: midR,
                    startAngle: .degrees(wakeStartDeg),
                    endAngle: .degrees(leadDeg),
                    clockwise: false
                )
                let wakeGradient = Gradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: palette.primary.opacity(0.14 * envOpacity), location: frac * 0.60),
                    .init(color: Color.white.opacity(0.28 * envOpacity), location: frac),
                    .init(color: .clear, location: min(1.0, frac + 0.002))
                ])
                ctx.stroke(
                    wakeArc,
                    with: .conicGradient(wakeGradient, center: center, angle: .radians(wakeStartRad)),
                    style: StrokeStyle(lineWidth: max(2.0, outerR - innerR), lineCap: .butt)
                )
            }

            // Delicate flush anchor edge at 12 o'clock fading cleanly as the circle closes.
            let anchorAlpha = min(1.0, min(clampedP * 6.0, (1.0 - clampedP) * 4.5))
            if anchorAlpha > 0.01 {
                var anchorEdge = Path()
                anchorEdge.move(to: CGPoint(x: center.x, y: center.y - innerR))
                anchorEdge.addLine(to: CGPoint(x: center.x, y: center.y - outerR))
                ctx.stroke(
                    anchorEdge,
                    with: .color(Color.white.opacity((isDark ? 0.50 : 0.62) * anchorAlpha)),
                    style: StrokeStyle(lineWidth: 1.1, lineCap: .butt)
                )
            }

            // Crisp flush leading fold edge (1.5pt strictly inside [innerR, outerR]).
            var leadEdge = Path()
            leadEdge.move(to: CGPoint(x: center.x + CGFloat(cos(leadRad)) * innerR, y: center.y + CGFloat(sin(leadRad)) * innerR))
            leadEdge.addLine(to: CGPoint(x: center.x + CGFloat(cos(leadRad)) * outerR, y: center.y + CGFloat(sin(leadRad)) * outerR))
            ctx.stroke(
                leadEdge,
                with: .linearGradient(
                    Gradient(colors: [
                        palette.primary.opacity(0.70 * envOpacity),
                        Color.white.opacity(0.90 * envOpacity)
                    ]),
                    startPoint: CGPoint(x: center.x + CGFloat(cos(leadRad)) * innerR, y: center.y + CGFloat(sin(leadRad)) * innerR),
                    endPoint: CGPoint(x: center.x + CGFloat(cos(leadRad)) * outerR, y: center.y + CGFloat(sin(leadRad)) * outerR)
                ),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .butt)
            )
        }
    }
}

/// 120fps finishing particle scatter/splash flourish fired as the ring appear animation completes.
private struct LoopAppearFlourishCanvas: View {
    static let totalLifetime: TimeInterval = 0.50

    let style: AppearAnimationStyle
    let metrics: LoopArtworkMetrics
    let palette: (primary: Color, secondary: Color)
    let triggerTime: TimeInterval
    let delay: TimeInterval
    let isActive: Bool
    let isDark: Bool

    private static func noise(_ idx: Int, _ salt: Int) -> Double {
        let s = sin(Double(idx &* 97 &+ salt &* 131) * 12.9898) * 43758.5453
        return s - floor(s)
    }

    private static func circle(_ p: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !isActive)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            Canvas { ctx, size in
                draw(ctx: &ctx, size: size, now: now)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let elapsed = now - (triggerTime + delay)
        guard triggerTime > 0, elapsed >= 0, elapsed <= Self.totalLifetime else { return }
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let outerR = metrics.ringDiameter * 0.5
        let innerR = max(8.0, outerR - metrics.thickness)

        switch style {
        case .fanUnfold:
            drawFanSplash(ctx: &ctx, center: center, innerR: innerR, outerR: outerR, elapsed: elapsed)
        case .irisAperture:
            drawIrisScatter(ctx: &ctx, center: center, outerR: outerR, elapsed: elapsed)
        case .roll:
            drawLandingSplash(ctx: &ctx, center: center, outerR: outerR, elapsed: elapsed, polarAxisVertical: false)
        case .mirrorFlip:
            drawLandingSplash(ctx: &ctx, center: center, outerR: outerR, elapsed: elapsed, polarAxisVertical: true)
        case .flash:
            return
        }
    }

    private func drawFanSplash(
        ctx: inout GraphicsContext,
        center: CGPoint,
        innerR: CGFloat,
        outerR: CGFloat,
        elapsed: TimeInterval
    ) {
        let life: TimeInterval = 0.46
        guard elapsed < life else { return }
        let t = elapsed / life
        let fade = pow(1.0 - t, 1.65)
        let glow = palette.primary
        let accent = palette.secondary
        let core = isDark ? Color.white : palette.primary

        // a) Soft hairline vertical seam-seal glow strictly between innerR and outerR at 12 o'clock.
        if elapsed < 0.20 {
            let gt = elapsed / 0.20
            let gf = pow(1.0 - gt, 1.8)
            var seamLine = Path()
            seamLine.move(to: CGPoint(x: center.x, y: center.y - innerR))
            seamLine.addLine(to: CGPoint(x: center.x, y: center.y - outerR))

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 3.2))
                layer.stroke(
                    seamLine,
                    with: .color(glow.opacity(0.68 * gf)),
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .butt)
                )
            }
            ctx.stroke(
                seamLine,
                with: .color(Color.white.opacity(0.86 * gf)),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .butt)
            )
        }

        // b) Symmetrical rim light-waves gliding clockwise & counter-clockwise from 12 o'clock (0° -> ±62°).
        if elapsed < 0.32 {
            let wt = elapsed / 0.32
            let easedW = 1.0 - pow(1.0 - wt, 2.5)
            let wf = pow(1.0 - wt, 1.55)
            let headDeg = 62.0 * easedW
            let tailDeg = max(0.0, headDeg - 22.0 * (1.0 - wt * 0.35))
            let rimR = outerR + 0.5

            var cwArc = Path()
            cwArc.addArc(
                center: center,
                radius: rimR,
                startAngle: .degrees(-90.0 + tailDeg),
                endAngle: .degrees(-90.0 + headDeg),
                clockwise: false
            )
            var ccwArc = Path()
            ccwArc.addArc(
                center: center,
                radius: rimR,
                startAngle: .degrees(-90.0 - headDeg),
                endAngle: .degrees(-90.0 - tailDeg),
                clockwise: false
            )

            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 2.5))
                let bloomColor = glow.opacity((isDark ? 0.55 : 0.45) * wf)
                layer.stroke(cwArc, with: .color(bloomColor), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
                layer.stroke(ccwArc, with: .color(bloomColor), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
            }
            let sheenColor = (isDark ? Color.white : palette.primary).opacity(0.70 * wf)
            ctx.stroke(cwArc, with: .color(sheenColor), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            ctx.stroke(ccwArc, with: .color(sheenColor), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }

        // c) 10 delicate glistening dust motes carrying gentle clockwise tangential momentum.
        struct DustMote { let pos: CGPoint; let radius: CGFloat; let color: Color; let alpha: Double }
        var motes: [DustMote] = []
        let drag = 5.4
        for k in 0..<10 {
            let r0 = innerR + (outerR - innerR) * CGFloat(0.22 + 0.74 * Self.noise(k, 11))
            let seamAngle = -Double.pi * 0.5 + (Self.noise(k, 12) - 0.5) * 0.14
            let origin = CGPoint(x: center.x + CGFloat(cos(seamAngle)) * r0, y: center.y + CGFloat(sin(seamAngle)) * r0)
            let launchAngle = -Double.pi * 0.5 + 0.05 + Self.noise(k, 13) * 0.72
            let v0 = 24.0 + Self.noise(k, 14) * 38.0
            let dist = v0 * (1.0 - exp(-drag * elapsed)) / drag
            let pos = CGPoint(
                x: origin.x + CGFloat(cos(launchAngle) * dist),
                y: origin.y + CGFloat(sin(launchAngle) * dist)
            )
            let c: Color = (k % 3 == 0) ? core : ((k % 3 == 1) ? glow : accent)
            let twinkle = 0.75 + 0.25 * sin(elapsed * 24.0 + Double(k))
            motes.append(DustMote(
                pos: pos,
                radius: CGFloat(1.0 + Self.noise(k, 15) * 0.9) * CGFloat(1.0 - t * 0.45),
                color: c,
                alpha: fade * twinkle * 0.85
            ))
        }

        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 2.0))
            for m in motes {
                layer.fill(Self.circle(m.pos, m.radius * 1.6), with: .color(glow.opacity(0.45 * m.alpha)))
            }
        }
        for m in motes {
            ctx.fill(Self.circle(m.pos, m.radius), with: .color(m.color.opacity(m.alpha)))
        }
    }

    private func drawIrisScatter(
        ctx: inout GraphicsContext,
        center: CGPoint,
        outerR: CGFloat,
        elapsed: TimeInterval
    ) {
        let life: TimeInterval = 0.48
        guard elapsed < life else { return }
        let t = elapsed / life
        let fade = pow(1.0 - t, 1.50)
        let glow = palette.primary
        let accent = palette.secondary
        let core = isDark ? Color.white : palette.primary

        if elapsed < 0.24 {
            let ht = elapsed / 0.24
            let haloR = outerR + 1.0 + CGFloat(17.0 * (1.0 - pow(1.0 - ht, 3.0)))
            ctx.stroke(
                Self.circle(center, haloR),
                with: .color(core.opacity(0.52 * pow(1.0 - ht, 2.0))),
                style: StrokeStyle(lineWidth: 1.5)
            )
        }

        struct Streak { let tail: CGPoint; let head: CGPoint; let width: CGFloat; let color: Color }
        struct Mote { let pos: CGPoint; let radius: CGFloat; let color: Color }
        var streaks: [Streak] = []
        var motes: [Mote] = []

        let count = 18
        let drag = 6.2
        func travel(_ v0: Double, _ tt: Double) -> Double {
            v0 * (1.0 - exp(-drag * tt)) / drag
        }

        for k in 0..<count {
            let baseAngle = Double(k) / Double(count) * 2.0 * .pi + (Self.noise(k, 31) - 0.5) * 0.14
            let origin = CGPoint(x: center.x + CGFloat(cos(baseAngle)) * outerR, y: center.y + CGFloat(sin(baseAngle)) * outerR)
            let launchAngle = baseAngle + 0.52 + (Self.noise(k, 32) - 0.5) * 0.18
            let v0 = 48.0 + Self.noise(k, 33) * 57.0
            let d1 = travel(v0, elapsed)
            let pHead = CGPoint(x: origin.x + CGFloat(cos(launchAngle) * d1), y: origin.y + CGFloat(sin(launchAngle) * d1))
            let c: Color = (k % 3 == 0) ? core : ((k % 3 == 1) ? glow : accent)

            if k % 2 == 0 {
                let d0 = travel(v0, max(0.0, elapsed - 0.055))
                let pTail = CGPoint(x: origin.x + CGFloat(cos(launchAngle) * d0), y: origin.y + CGFloat(sin(launchAngle) * d0))
                streaks.append(Streak(
                    tail: pTail,
                    head: pHead,
                    width: CGFloat(1.05 + Self.noise(k, 34) * 0.95) * CGFloat(1.0 - t * 0.55),
                    color: c
                ))
            } else {
                motes.append(Mote(
                    pos: pHead,
                    radius: CGFloat(1.1 + Self.noise(k, 35) * 1.15) * CGFloat(1.0 - t * 0.45),
                    color: c
                ))
            }
        }

        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 2.5))
            for st in streaks {
                var p = Path()
                p.move(to: st.tail)
                p.addLine(to: st.head)
                layer.stroke(p, with: .color(glow.opacity(0.65 * fade)), style: StrokeStyle(lineWidth: st.width * 2.3, lineCap: .round))
            }
            for m in motes {
                layer.fill(Self.circle(m.pos, m.radius * 1.6), with: .color(glow.opacity(0.55 * fade)))
            }
        }
        for st in streaks {
            var p = Path()
            p.move(to: st.tail)
            p.addLine(to: st.head)
            ctx.stroke(p, with: .color(st.color.opacity(fade)), style: StrokeStyle(lineWidth: st.width, lineCap: .round))
        }
        for m in motes {
            ctx.fill(Self.circle(m.pos, m.radius), with: .color(m.color.opacity(fade)))
        }
    }

    private static func fourPointDiamond(_ center: CGPoint, _ radius: CGFloat) -> Path {
        var p = Path()
        let inner = radius * 0.36
        for idx in 0..<8 {
            let r = (idx % 2 == 0) ? radius : inner
            let a = Double(idx) * (.pi * 0.25)
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * r, y: center.y + CGFloat(sin(a)) * r)
            if idx == 0 {
                p.move(to: pt)
            } else {
                p.addLine(to: pt)
            }
        }
        p.closeSubpath()
        return p
    }

    private func drawLandingSplash(
        ctx: inout GraphicsContext,
        center: CGPoint,
        outerR: CGFloat,
        elapsed: TimeInterval,
        polarAxisVertical: Bool
    ) {
        let life: TimeInterval = 0.50
        guard elapsed < life else { return }
        let t = elapsed / life
        let fade = pow(1.0 - t, 1.50)
        let glow = palette.primary
        let accent = palette.secondary
        let core = isDark ? Color.white : palette.primary

        if elapsed < 0.24 {
            let ht = elapsed / 0.24
            let expand: CGFloat = polarAxisVertical ? 22.0 : 24.0
            let peakAlpha: Double = polarAxisVertical ? 0.56 : 0.58
            let shockR = outerR + expand * CGFloat(1.0 - pow(1.0 - ht, 3.0))
            ctx.stroke(
                Self.circle(center, shockR),
                with: .color(core.opacity(peakAlpha * pow(1.0 - ht, 2.0))),
                style: StrokeStyle(lineWidth: 1.6)
            )
        }

        struct Streak { let tail: CGPoint; let head: CGPoint; let width: CGFloat; let color: Color }
        struct Mote { let pos: CGPoint; let radius: CGFloat; let color: Color; let alpha: Double; let isDiamond: Bool }
        var streaks: [Streak] = []
        var motes: [Mote] = []

        let count = 18
        let streakDrag = 6.0
        let moteDrag = 5.2
        func travel(_ v0: Double, _ drag: Double, _ tt: Double) -> Double {
            v0 * (1.0 - exp(-drag * tt)) / drag
        }

        for k in 0..<count {
            let theta = Double(k) / Double(count) * 2.0 * .pi + (Self.noise(k, 41) - 0.5) * 0.20
            let axisBoost = polarAxisVertical ? abs(sin(theta)) : abs(cos(theta))
            let r0 = outerR + 1.5
            let origin = CGPoint(x: center.x + CGFloat(cos(theta)) * r0, y: center.y + CGFloat(sin(theta)) * r0)
            let c: Color = (k % 3 == 0) ? core : ((k % 3 == 1) ? glow : accent)

            if k % 3 == 0 {
                let v0 = 58.0 + Self.noise(k, 42) * 56.0 + axisBoost * 36.0
                let d1 = travel(v0, streakDrag, elapsed)
                let d0 = travel(v0, streakDrag, max(0.0, elapsed - 0.06))
                let head = CGPoint(x: origin.x + CGFloat(cos(theta) * d1), y: origin.y + CGFloat(sin(theta) * d1))
                let tail = CGPoint(x: origin.x + CGFloat(cos(theta) * d0), y: origin.y + CGFloat(sin(theta) * d0))
                streaks.append(Streak(
                    tail: tail,
                    head: head,
                    width: CGFloat(1.15 + Self.noise(k, 44) * 1.05) * CGFloat(1.0 - t * 0.55),
                    color: c
                ))
            } else {
                let v0 = 32.0 + Self.noise(k, 43) * 44.0 + axisBoost * 24.0
                let d = travel(v0, moteDrag, elapsed)
                let pos = CGPoint(x: origin.x + CGFloat(cos(theta) * d), y: origin.y + CGFloat(sin(theta) * d))
                let twinkle = 0.74 + 0.26 * sin(elapsed * 26.0 + Double(k))
                motes.append(Mote(
                    pos: pos,
                    radius: CGFloat(1.05 + Self.noise(k, 45) * 1.25) * CGFloat(1.0 - t * 0.42),
                    color: c,
                    alpha: fade * twinkle * (0.76 + 0.24 * axisBoost),
                    isDiamond: polarAxisVertical && (k % 2 == 1)
                ))
            }
        }

        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 2.5))
            for st in streaks {
                var p = Path()
                p.move(to: st.tail)
                p.addLine(to: st.head)
                layer.stroke(p, with: .color(glow.opacity(0.68 * fade)), style: StrokeStyle(lineWidth: st.width * 2.4, lineCap: .round))
            }
            for m in motes {
                layer.fill(Self.circle(m.pos, m.radius * 1.65), with: .color(glow.opacity(0.55 * m.alpha)))
            }
        }
        for st in streaks {
            var p = Path()
            p.move(to: st.tail)
            p.addLine(to: st.head)
            ctx.stroke(p, with: .color(st.color.opacity(fade)), style: StrokeStyle(lineWidth: st.width, lineCap: .round))
        }
        for m in motes {
            let path = m.isDiamond ? Self.fourPointDiamond(m.pos, m.radius * 1.55) : Self.circle(m.pos, m.radius)
            ctx.fill(path, with: .color(m.color.opacity(m.alpha)))
        }
    }
}

// MARK: - Ring Particles: slice rim glow + burst at the pointed app (no ambient particles)

/// Smooths the wedge angle inside the particle canvas so the rim glow follows the slice's own
/// spring instead of jumping to the target. A reference type so the per-frame draw can update it.
private final class LoopGlintTracker {
    var angle: Double?
    var lastTime: TimeInterval = 0
}

/// Real-time physics particle layer powered by Vortex (MIT) around the radial ring.
private struct LoopVortexParticleLayer: View {
    let style: LoopParticleStyle
    let metrics: LoopArtworkMetrics
    let palette: (primary: Color, secondary: Color)
    let selectedIndex: Int?
    let burstTime: TimeInterval
    let burstAngleRad: Double
    let activeTimeline: Bool
    var frameRate: Int = 60

    @State private var systemVersion: Int = 0

    var body: some View {
        GeometryReader { geo in
            let side = max(120, min(geo.size.width, geo.size.height))
            let ringNorm = min(0.46, max(0.18, Double(metrics.ringDiameter * 0.54) / Double(side)))
            let system = Self.makeSystem(
                style: style,
                ringRadiusNorm: ringNorm,
                palette: palette,
                isEnergetic: activeTimeline || selectedIndex != nil
            )

            VortexViewReader { proxy in
                VortexView(system, targetFrameRate: frameRate) {
                    Circle()
                        .fill(.white)
                        .frame(width: 14, height: 14)
                        .blendMode(.plusLighter)
                        .tag("circle")
                    Image(systemName: "sparkle")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .blendMode(.plusLighter)
                        .tag("sparkle")
                }
                .id("\(style.rawValue)-\(systemVersion)")
                .allowsHitTesting(false)
                .onAppear {
                    let age = ProcessInfo.processInfo.systemUptime - burstTime
                    if burstTime > 0 && age >= 0 && age < 0.25 {
                        let r = Double(metrics.ringDiameter * 0.58)
                        let px = Double(geo.size.width) * 0.5 + cos(burstAngleRad) * r
                        let py = Double(geo.size.height) * 0.5 + sin(burstAngleRad) * r
                        proxy.move(to: CGPoint(x: px, y: py))
                        proxy.burst()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                            proxy.move(to: CGPoint(x: Double(geo.size.width) * 0.5, y: Double(geo.size.height) * 0.5))
                        }
                    }
                }
                .onChange(of: burstTime) { _, _ in
                    let r = Double(metrics.ringDiameter * 0.58)
                    let px = Double(geo.size.width) * 0.5 + cos(burstAngleRad) * r
                    let py = Double(geo.size.height) * 0.5 + sin(burstAngleRad) * r
                    proxy.move(to: CGPoint(x: px, y: py))
                    proxy.burst()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        proxy.move(to: CGPoint(x: Double(geo.size.width) * 0.5, y: Double(geo.size.height) * 0.5))
                    }
                }
                .onChange(of: style) { _, _ in
                    systemVersion &+= 1
                }
            }
        }
        .allowsHitTesting(false)
    }

    private static func vortexColor(_ color: SwiftUI.Color, opacity: Double = 1.0) -> VortexSystem.Color {
        let ns = NSColor(color).usingColorSpace(.sRGB)
            ?? NSColor.controlAccentColor.usingColorSpace(.sRGB)
            ?? NSColor.systemBlue
        return VortexSystem.Color(
            red: Double(ns.redComponent),
            green: Double(ns.greenComponent),
            blue: Double(ns.blueComponent),
            opacity: Double(ns.alphaComponent) * opacity
        )
    }

    private static func makeSystem(
        style: LoopParticleStyle,
        ringRadiusNorm: Double,
        palette: (primary: Color, secondary: Color),
        isEnergetic: Bool
    ) -> VortexSystem {
        let p1 = vortexColor(palette.primary)
        let p1Soft = vortexColor(palette.primary, opacity: 0.85)
        let p1Fade = vortexColor(palette.primary, opacity: 0)
        let p2 = vortexColor(palette.secondary)
        let p2Fade = vortexColor(palette.secondary, opacity: 0)

        switch style {
        case .vortexMagic:
            return VortexSystem(
                tags: ["sparkle"],
                shape: .ring(radius: ringRadiusNorm),
                birthRate: isEnergetic ? 52 : 24,
                burstCount: 28,
                burstCountVariation: 8,
                lifespan: 1.25,
                speed: 0.08,
                speedVariation: 0.25,
                angleRange: .degrees(360),
                angularSpeedVariation: [0, 0, 8],
                colors: .random(p1, p2, .white, p1Soft),
                size: 0.42,
                sizeVariation: 0.35,
                sizeMultiplierAtDeath: 0.01
            )

        case .vortexFireworks:
            let blueFade = VortexSystem.Color(red: 0, green: 122.0 / 255.0, blue: 1, opacity: 0)
            let orangeFade = VortexSystem.Color(red: 1, green: 149.0 / 255.0, blue: 0, opacity: 0)
            let explosion = VortexSystem(
                tags: ["circle"],
                spawnOccasion: .onDeath,
                birthRate: 60_000,
                emissionLimit: 160,
                speed: 0.46,
                speedVariation: 0.65,
                angleRange: .degrees(360),
                acceleration: [0, 0.85],
                dampingFactor: 3.4,
                colors: .randomRamp(
                    [.white, p1, p1Fade],
                    [.white, p2, p2Fade],
                    [.white, .cyan, blueFade],
                    [.white, .pink, orangeFade]
                ),
                size: 0.16,
                sizeVariation: 0.08,
                sizeMultiplierAtDeath: 0
            )
            return VortexSystem(
                tags: ["circle"],
                secondarySystems: [explosion],
                shape: .ring(radius: ringRadiusNorm),
                birthRate: isEnergetic ? 4.0 : 1.8,
                burstCount: 5,
                lifespan: 0.44,
                speed: 0.55,
                speedVariation: 0.35,
                angleRange: .degrees(360),
                dampingFactor: 2.2,
                colors: .ramp(.white, p1),
                size: 0.16,
                stretchFactor: 3.0
            )

        case .vortexSpark:
            return VortexSystem(
                tags: ["circle"],
                shape: .ring(radius: ringRadiusNorm),
                birthRate: isEnergetic ? 115 : 48,
                burstCount: 36,
                burstCountVariation: 10,
                lifespan: 0.95,
                speed: 0.85,
                speedVariation: 0.45,
                angleRange: .degrees(360),
                acceleration: [0, 1.35],
                dampingFactor: 3.2,
                colors: .ramp(.white, p1, p2Fade),
                size: 0.13,
                sizeVariation: 0.08,
                stretchFactor: 6.0
            )

        default:
            return VortexSystem(tags: ["circle"], birthRate: 0)
        }
    }
}

private struct LoopParticleCanvas: View {
    let style: LoopParticleStyle
    let metrics: LoopArtworkMetrics
    let palette: (primary: Color, secondary: Color)
    let selectedIndex: Int?
    let wedgeRotationDegrees: Double
    let burstTime: TimeInterval
    let burstAngleRad: Double
    let activeTimeline: Bool
    var frameRate: Double = 120
    var isDark: Bool = false

    @State private var tracker = LoopGlintTracker()

    private static func noise(_ i: Int, _ salt: Int) -> Double {
        let x = sin(Double(i * 127 + salt * 311) * 12.9898) * 43758.5453
        return x - floor(x)
    }

    private static func fourPointStar(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat, rotation: Double) -> Path {
        var path = Path()
        for idx in 0..<8 {
            let r = (idx % 2 == 0) ? outerRadius : innerRadius
            let a = rotation + Double(idx) * (.pi / 4.0)
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * r, y: center.y + CGFloat(sin(a)) * r)
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / frameRate, paused: !activeTimeline)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            Canvas { ctx, size in
                draw(ctx: &ctx, size: size, now: now)
            }
        }
        .allowsHitTesting(false)
    }

    private func smoothedSliceAngle(now: TimeInterval, hasSelection: Bool) -> Double {
        let targetRad = (wedgeRotationDegrees - 90.0) * .pi / 180.0
        let dt = min(0.05, max(0, now - tracker.lastTime))
        tracker.lastTime = now
        if let current = tracker.angle, hasSelection {
            let diff = atan2(sin(targetRad - current), cos(targetRad - current))
            tracker.angle = current + diff * (1 - exp(-dt / 0.022))
        } else {
            tracker.angle = targetRad
        }
        return tracker.angle ?? targetRad
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ringR = metrics.ringDiameter / 2
        let hasSelection = selectedIndex != nil
        let sliceRad = smoothedSliceAngle(now: now, hasSelection: hasSelection)
        let halfSweep = metrics.wedgeSweep * .pi / 360.0

        switch style {
        case .off, .vortexMagic, .vortexFireworks, .vortexSpark:
            return
        case .starlightConfetti:
            drawRimArcGlow(ctx: &ctx, center: center, ringR: ringR, sliceRad: sliceRad, halfSweep: halfSweep, hasSelection: hasSelection)
            drawStarlightConfetti(ctx: &ctx, center: center, now: now)
        }
    }

    private func drawRimArcGlow(
        ctx: inout GraphicsContext,
        center: CGPoint,
        ringR: CGFloat,
        sliceRad: Double,
        halfSweep: Double,
        hasSelection: Bool
    ) {
        guard hasSelection else { return }
        let rimR = ringR + 3
        var rim = Path()
        rim.addArc(
            center: center,
            radius: rimR,
            startAngle: .radians(sliceRad - halfSweep),
            endAngle: .radians(sliceRad + halfSweep),
            clockwise: false
        )
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 5))
            layer.stroke(
                rim,
                with: .color(palette.primary.opacity(isDark ? 0.85 : 0.70)),
                style: StrokeStyle(lineWidth: 6, lineCap: .round)
            )
        }
    }

    private func drawStarlightConfetti(ctx: inout GraphicsContext, center: CGPoint, now: TimeInterval) {
        let life: TimeInterval = 0.62
        let elapsed = now - burstTime
        guard burstTime > 0, elapsed >= 0, elapsed < life else { return }

        let glow = palette.primary
        let accent = palette.secondary
        let core = isDark ? Color.white : palette.primary
        let t = elapsed / life
        let fade = pow(1 - t, 1.45)
        let iconCenter = CGPoint(x: center.x + cos(burstAngleRad) * metrics.orbit, y: center.y + sin(burstAngleRad) * metrics.orbit)

        for idx in 0..<12 {
            let baseAngle = Double(idx) / 12.0 * 2 * .pi + (Self.noise(idx, 21) - 0.5) * 0.35
            let speed = 34 + Self.noise(idx, 23) * 48
            let drag = 4.2
            let dist = metrics.iconSize * 0.44 + speed * (1 - exp(-drag * elapsed)) / drag
            let liftY = CGFloat(-elapsed * (10 + Self.noise(idx, 27) * 14))
            let pt = CGPoint(x: iconCenter.x + CGFloat(cos(baseAngle) * dist), y: iconCenter.y + CGFloat(sin(baseAngle) * dist) + liftY)

            let scaleFade = CGFloat(1 - t * 0.55)
            let outerR = CGFloat(3.4 + Self.noise(idx, 29) * 2.8) * scaleFade
            let rot = elapsed * (idx % 2 == 0 ? 1.8 : -1.8) + Self.noise(idx, 31)
            let starPath = Self.fourPointStar(center: pt, outerRadius: outerR, innerRadius: outerR * 0.34, rotation: rot)
            let fillColor = (idx % 3 == 0) ? core : ((idx % 2 == 0) ? glow : accent)

            ctx.fill(starPath, with: .color(fillColor.opacity(fade * 0.92)))
        }
    }
}

private struct LoopArtworkMetrics {
    let ringDiameter: CGFloat
    let thickness: CGFloat
    let cornerRadius: CGFloat
    let iconSize: CGFloat
    let centerIconSize: CGFloat
    let orbit: CGFloat
    let wedgeSweep: Double

    init(settings: StageSettings, count: Int) {
        let overall = CGFloat(settings.radialRingDiameter)
        ringDiameter = min(192, max(122, (overall * 0.505).rounded()))
        let rawThickness = CGFloat(settings.radialThickness)
        thickness = min(ringDiameter * 0.42, max(10, rawThickness))
        let ratio = min(1.0, max(0.22, settings.radialCornerRatio))
        cornerRadius = (ringDiameter / 2.0) * CGFloat(ratio)
        iconSize = min(76, max(24, CGFloat(settings.radialIconSize)))
        let maxCenter: CGFloat = (settings.radialStyle == .solidDial)
            ? (ringDiameter * 0.46)
            : max(32, (ringDiameter - thickness * 2) * 0.76)
        centerIconSize = min(maxCenter, max(26, (iconSize * 0.96).rounded()))
        orbit = ringDiameter / 2 + 16 + iconSize / 2
        wedgeSweep = count > 0 ? min(100, max(38, 360.0 / Double(count))) : 0
    }

    static func panelSize(for settings: StageSettings) -> CGFloat {
        let m = LoopArtworkMetrics(settings: settings, count: 6)
        let maxExtent = (m.orbit + 6) + (m.iconSize * 1.28 / 2.0) + 28
        return max(CGFloat(settings.radialRingDiameter) + 68, ceil(maxExtent * 2.0))
    }
}

private struct LoopSatelliteAppearModifier: AnimatableModifier {
    var progress: Double
    let style: AppearAnimationStyle
    let index: Int
    let count: Int
    let orbit: CGFloat
    let hoverOffset: CGFloat
    let baseScale: CGFloat
    let baseOpacity: Double
    let isCommitted: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let targetAngle = -Double.pi / 2.0 + 2.0 * Double.pi * Double(index) / Double(max(1, count))
        let effectiveOrbit = orbit + hoverOffset
        let p = progress
        let clampedP = min(1.0, max(0.0, p))

        let curAngle: Double
        let curRadius: CGFloat
        let curScale: CGFloat
        let curOpacity: Double

        if isCommitted {
            let cp = 1.0 - clampedP
            curAngle = targetAngle
            curRadius = effectiveOrbit + CGFloat(14.0 * cp)
            curScale = baseScale + (1.55 - baseScale) * CGFloat(cp)
            curOpacity = baseOpacity * clampedP
        } else {
            switch style {
            case .fanUnfold:
                let frac = Double(index) / Double(max(1, count))
                curAngle = -Double.pi / 2.0 + (2.0 * Double.pi * frac) * clampedP
                curRadius = effectiveOrbit * CGFloat(0.84 + 0.16 * clampedP)
                curScale = baseScale * CGFloat(0.68 + 0.32 * clampedP)
                curOpacity = baseOpacity * min(1.0, clampedP * 2.8)
            case .irisAperture:
                curAngle = targetAngle - (1.0 - p) * 0.85
                curRadius = effectiveOrbit * CGFloat(max(0.08, 0.34 + 0.66 * p))
                curScale = baseScale * CGFloat(max(0.15, 0.35 + 0.65 * p))
                curOpacity = baseOpacity * min(1.0, max(0.0, p * 1.5))
            case .roll, .mirrorFlip:
                curAngle = targetAngle
                curRadius = effectiveOrbit * CGFloat(0.72 + 0.28 * clampedP)
                curScale = baseScale * CGFloat(0.42 + 0.58 * clampedP)
                curOpacity = baseOpacity * min(1.0, max(0.0, (clampedP - 0.10) / 0.50))
            case .flash:
                curAngle = targetAngle
                curRadius = effectiveOrbit
                curScale = baseScale
                curOpacity = baseOpacity * clampedP
            }
        }

        return content
            .scaleEffect(curScale)
            .opacity(curOpacity)
            .offset(x: cos(curAngle) * curRadius, y: sin(curAngle) * curRadius)
    }
}

private struct LoopArtworkSatellite: View {
    let item: LoopRadialRenderItem
    let index: Int
    let count: Int
    let metrics: LoopArtworkMetrics
    let selectedIndex: Int?
    var committedIndex: Int? = nil
    let isShown: Bool
    let accent: Color
    var appearStyle: AppearAnimationStyle = .roll
    var animationSpeed: AnimationSpeedPreset = .fast

    var body: some View {
        let isCommitted = !isShown && committedIndex == index
        let isSelected = selectedIndex == index || isCommitted
        let anySelected = selectedIndex != nil
        let hoverOffset: CGFloat = isSelected ? 5 : 0
        let baseScale: CGFloat = item.isQuickQuitting ? 0.84 : (isSelected ? 1.26 : (anySelected ? 0.92 : 1.0))
        let iconSaturation: Double = item.isRunning ? 1.0 : (isSelected ? 0.95 : 0.28)
        let baseOpacity: Double = item.isQuickQuitting
            ? 0.42
            : (item.isRunning
                ? (isSelected || !anySelected ? 1.0 : 0.88)
                : (isSelected ? 0.98 : (anySelected ? 0.42 : 0.54)))

        let showAnimation: Animation? = {
            if animationSpeed.isInstant || appearStyle == .flash { return nil }
            if isShown {
                return LoopAppearAnimationTiming.openAnimation(for: appearStyle, speed: animationSpeed)
            } else {
                let dur = LoopAppearAnimationTiming.closeDuration(
                    for: appearStyle,
                    speed: animationSpeed,
                    didCommit: isCommitted,
                    reduceMotion: false
                )
                return LoopAppearAnimationTiming.closeAnimation(for: appearStyle, duration: dur)
            }
        }()
        let hoverAnimation: Animation? = animationSpeed.isInstant
            ? nil
            : .interactiveSpring(response: max(0.06, animationSpeed.ringSpringResponse * 0.38), dampingFraction: 0.88)

        Image(nsImage: item.icon)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: metrics.iconSize, height: metrics.iconSize)
            .saturation(iconSaturation)
            .background {
                // Always in the tree so the glow fades instead of popping in/out.
                RoundedRectangle(cornerRadius: metrics.iconSize * 0.28, style: .continuous)
                    .fill(accent.opacity(isSelected ? 0.30 : 0))
                    .blur(radius: 8)
            }
            .overlay(alignment: .topTrailing) {
                if let badge = item.badgeLabel, !badge.isEmpty {
                    UnreadBadge(label: badge, iconSize: metrics.iconSize)
                }
            }
            .overlay {
                if item.isQuickQuitting {
                    RoundedRectangle(cornerRadius: metrics.iconSize * 0.28, style: .continuous)
                        .strokeBorder(Color(red: 1.0, green: 0.50, blue: 0.22), lineWidth: 2.2)
                        .frame(width: metrics.iconSize + 4, height: metrics.iconSize + 4)
                        .transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(isSelected ? 0.30 : 0.16), radius: isSelected ? 7 : 3, y: 2)
            .modifier(LoopSatelliteAppearModifier(
                progress: isShown ? 1.0 : 0.0,
                style: appearStyle,
                index: index,
                count: count,
                orbit: metrics.orbit,
                hoverOffset: hoverOffset,
                baseScale: baseScale,
                baseOpacity: baseOpacity,
                isCommitted: isCommitted
            ))
            .animation(showAnimation, value: isShown)
            .animation(hoverAnimation, value: isSelected)
            .animation(hoverAnimation, value: anySelected)
    }
}

// MARK: - Loop Preview View (120Hz Screen-Space Morphing Frosted Glass Card)

private struct LoopPreviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var state: LoopRadialState

    private var previewMaterial: Material {
        switch coordinator.settings.glassStyle {
        case .clear: return .ultraThinMaterial
        case .regular: return .regularMaterial
        case .frosted: return .thickMaterial
        }
    }

    var body: some View {
        let radius = CGFloat(coordinator.settings.previewCornerRadius)
        let borderW = CGFloat(coordinator.settings.previewBorderThickness)
        let apps = state.sessionApps.isEmpty ? coordinator.radialDisplayedApps : state.sessionApps
        let isPureSplitPreview = (state.mode == .splitLayout) || (state.pendingFillFrameQuartz != nil)
        let activeItem: StageAppItem? = isPureSplitPreview
            ? nil
            : state.selectedIndex.flatMap { $0 >= 0 && $0 < apps.count ? apps[$0] : nil }
        let focusedAppItem: StageAppItem? = {
            if state.mode == .splitLayout {
                return state.lockedSplitApp
            }
            return activeItem ?? state.committedIndex.flatMap { $0 >= 0 && $0 < apps.count ? apps[$0] : nil }
        }()
        let adaptiveIcon: NSImage? = {
            if let focusedAppItem {
                return coordinator.discovery.icon(for: focusedAppItem)
            }
            if state.mode == .splitLayout {
                return state.splitTargetIcon
            }
            return nil
        }()
        let adaptiveKey: String? = {
            if let focusedAppItem {
                return focusedAppItem.bundleIdentifier
            }
            if state.mode == .splitLayout {
                return state.splitTargetColorKey
            }
            return nil
        }()
        let palette = LoopThemeColors.colors(
            for: coordinator.settings,
            adaptiveIcon: adaptiveIcon,
            adaptiveCacheKey: adaptiveKey
        )
        let colorAnimKey = coordinator.settings.radialTheme == .adaptiveApp
            ? (adaptiveKey ?? "idle")
            : coordinator.settings.radialTheme.rawValue
        let targetRect = state.previewTargetRectLocal

        GeometryReader { _ in
            let isDark = (colorScheme == .dark)
            if targetRect.width > 12, targetRect.height > 12 {
                ZStack {
                    // This surface can fill the display and changes size on every spring tick.
                    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                    shape.fill(previewMaterial)
                    shape.fill(palette.primary.opacity(isDark ? 0.14 : 0.10))

                    if let item = activeItem {
                        let isRunning = coordinator.runtimeInfo[item.bundleIdentifier]?.isRunning == true
                        VStack(spacing: 10) {
                            Image(nsImage: coordinator.discovery.icon(for: item))
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 64, height: 64)
                                .saturation(isRunning ? 1.0 : 0.78)
                                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)

                            Text(item.displayName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if let win = state.activeSelectedWindowItem,
                               let wIdx = state.selectedAppWindowIndex,
                               state.selectedAppWindows.count >= 2 {
                                Text("\(wIdx + 1)/\(state.selectedAppWindows.count)  \(win.displayTitle)")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: max(140, targetRect.width - 48))
                            }
                        }
                        .padding(16)
                    }

                    if state.customWindowScale < 0.999 || state.isResizeModifierActiveUI {
                        VStack {
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("\(Int(round(state.customWindowScale * 100)))%")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                            .padding(.bottom, 14)
                        }
                    }

                    shape.strokeBorder(palette.primary.opacity(isDark ? 0.85 : 0.75), lineWidth: borderW)
                }
                .frame(width: targetRect.width, height: targetRect.height)
                .position(x: targetRect.midX, y: targetRect.midY)
                .opacity(state.previewVisible ? 1 : 0)
                .animation(
                    coordinator.settings.ringAnimationSpeed.isInstant ? nil : .easeInOut(duration: 0.18),
                    value: colorAnimKey
                )
            }
        }
        .ignoresSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Geometric Shapes & Blur Helpers

/// Pie wedge pointing straight up (-90°); callers rotate it with `.rotationEffect`.
private struct LoopPieSliceShape: Shape {
    var sweepDegrees: Double
    private let centerAngleDegrees: Double = -90.0

    init(sweepDegrees: Double) {
        self.sweepDegrees = sweepDegrees
    }

    var animatableData: Double {
        get { sweepDegrees }
        set { sweepDegrees = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = max(rect.width, rect.height)
        var p = Path()
        p.move(to: c)
        p.addArc(
            center: c,
            radius: r,
            startAngle: .degrees(centerAngleDegrees - sweepDegrees / 2.0),
            endAngle: .degrees(centerAngleDegrees + sweepDegrees / 2.0),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

private func nativeGlassMaterial(for style: AppleGlassStyle) -> NSVisualEffectView.Material {
    switch style {
    case .clear: return .underWindowBackground
    case .regular: return .hudWindow
    case .frosted: return .menu
    }
}

private struct LoopBlurView: NSViewRepresentable {
    enum MaskKind: Equatable {
        case donut(diameter: CGFloat, thickness: CGFloat)
        case squircleDonut(diameter: CGFloat, cornerRadius: CGFloat, thickness: CGFloat)
        case circle(diameter: CGFloat)
        case roundedRect(radius: CGFloat)
        case full
    }

    let material: NSVisualEffectView.Material
    let mask: MaskKind
    var blurAlpha: CGFloat = 1.0

    final class Coordinator {
        var lastMask: MaskKind?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.alphaValue = blurAlpha
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.alphaValue = blurAlpha
        guard context.coordinator.lastMask != mask else { return }
        context.coordinator.lastMask = mask
        switch mask {
        case .full:
            view.maskImage = nil
        case .donut(let diameter, let thickness):
            view.maskImage = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
                let path = NSBezierPath(ovalIn: rect)
                let inner = rect.insetBy(dx: thickness, dy: thickness)
                if inner.width > 0, inner.height > 0 {
                    path.append(NSBezierPath(ovalIn: inner))
                }
                path.windingRule = .evenOdd
                NSColor.black.setFill()
                path.fill()
                return true
            }
        case .squircleDonut(let diameter, let cornerRadius, let thickness):
            view.maskImage = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
                let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
                let inner = rect.insetBy(dx: thickness, dy: thickness)
                if inner.width > 0, inner.height > 0 {
                    let innerCR = max(2, cornerRadius - thickness)
                    path.append(NSBezierPath(roundedRect: inner, xRadius: innerCR, yRadius: innerCR))
                }
                path.windingRule = .evenOdd
                NSColor.black.setFill()
                path.fill()
                return true
            }
        case .circle(let diameter):
            view.maskImage = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(ovalIn: rect).fill()
                return true
            }
        case .roundedRect(let radius):
            let side = radius * 2 + 1
            let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            image.resizingMode = .stretch
            view.maskImage = image
        }
    }
}
